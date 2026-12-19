"""One-time data migrations.

The schema itself is idempotent (``CREATE TABLE IF NOT EXISTS`` in schema.sql),
but some changes need to *transform existing rows* once. Each such step is
recorded in ``app_settings`` under a unique key so it runs exactly once per
database, even across app restarts. ``run_pending`` is called at startup.
"""

from __future__ import annotations

from ost_tracker.config import SELF_RATING_SCORE, covers_dir
from ost_tracker.db import history_repo, ost_repo, rating_repo, settings_repo
from ost_tracker.db.connection import get_db
from ost_tracker.db.cover_refs import rebase_cover_paths
from ost_tracker.db.history_seed_data import SEED_ENTRIES
from ost_tracker.db.models import HistoryEntry
from ost_tracker.db.ost_repo import CURRENT_RANKING_LABEL
from ost_tracker.db.round_people import remember_people

# app_settings flag marking the self-rating backfill as done.
_SELF_RATINGS_BACKFILLED = "migration_self_ratings_backfilled"
# app_settings flag marking the cover-accent backfill as done.
_COVER_ACCENTS_BACKFILLED = "migration_cover_accents_backfilled"
# app_settings flag marking the past-rankings history seed as done.
_HISTORY_SEEDED = "migration_history_seeded"
# app_settings flag marking the current-roster history backfill as done.
_HISTORY_BACKFILLED_FROM_OSTS = "migration_history_backfilled_from_osts"


def run_pending() -> None:
    """Apply any migrations that haven't run yet on this database."""
    if not settings_repo.get_bool(_SELF_RATINGS_BACKFILLED):
        backfill_self_ratings()
        settings_repo.set_bool(_SELF_RATINGS_BACKFILLED, True)
    if not settings_repo.get_bool(_COVER_ACCENTS_BACKFILLED):
        backfill_cover_accents()
        settings_repo.set_bool(_COVER_ACCENTS_BACKFILLED, True)
    if not settings_repo.get_bool(_HISTORY_SEEDED):
        seed_history_from_batches()
        settings_repo.set_bool(_HISTORY_SEEDED, True)
    if not settings_repo.get_bool("migration_history_published_scores_v1"):
        seed_published_history()
        settings_repo.set_bool("migration_history_published_scores_v1", True)
    if not settings_repo.get_bool(_HISTORY_BACKFILLED_FROM_OSTS):
        backfill_history_from_current_osts()
        settings_repo.set_bool(_HISTORY_BACKFILLED_FROM_OSTS, True)
    repair_references()


def repair_references() -> None:
    """Idempotent upkeep on every start: cover paths left pointing at another
    machine, and names missing from retired rounds."""
    with get_db().transaction() as conn:
        rebase_cover_paths(conn, covers_dir())
        remember_people(conn)


def backfill_self_ratings() -> int:
    """Seed a self-rating for every existing OST whose submitter doesn't already
    have one. Safe to run repeatedly (only fills gaps). Returns how many were
    inserted, so a standalone run can report what it did."""
    added = 0
    for ost in ost_repo.list_osts():
        if rating_repo.ensure_self_rating(ost.id, ost.submitter_id):
            added += 1
    return added


def backfill_cover_accents() -> int:
    """Extract an accent for every cached cover that predates the
    ``cover_accent_hex`` column. New covers get their accent at write time
    (see ``ost_repo.set_cover``); this catches the covers already on disk.
    Returns how many accents were stored."""
    from ost_tracker.services import accent

    filled = 0
    for ost in ost_repo.list_osts():
        if not ost.cover_image_path or ost.cover_accent_hex is not None:
            continue
        accent_hex = accent.extract_accent(ost.cover_image_path)
        if accent_hex is not None:
            get_db().execute(
                "UPDATE osts SET cover_accent_hex = ? WHERE id = ?",
                (accent_hex, ost.id),
            )
            filled += 1
    return filled


def _norm_title(value) -> str:
    return (value or "").strip().lower()


def _stage(existing: list[HistoryEntry], existing_index: dict, title: str, source, batch_label, sender):
    """Append a not-yet-committed row to a bulk-insert batch, checking against
    both what's already in the DB and what's already staged this run (so
    duplicates within the batch itself are caught too), then return the
    normalized DB row tuple. ``existing_index`` maps normalized title -> entries
    so the duplicate check is O(1) instead of a linear scan per candidate.
    """
    if _has_duplicate(existing_index, title, source):
        return None
    title_norm = title.strip()
    source_norm = (source or "").strip() or None
    batch_norm = (batch_label or "").strip() or None
    sender_norm = (sender or "").strip() or None
    entry = HistoryEntry(id=-1, title=title_norm, source=source_norm, batch_label=batch_norm,
                         sender=sender_norm, created_at="")
    existing.append(entry)
    existing_index.setdefault(_norm_title(title_norm), []).append(entry)
    return (title_norm, source_norm, batch_norm, sender_norm)


def _has_duplicate(existing_index: dict, title: str, source) -> bool:
    for entry in existing_index.get(_norm_title(title), ()):
        if history_repo.entry_matches(entry, title, source):
            return True
    return False


def seed_history_from_batches() -> int:
    """Insert every past-ranking OST in the checked-in seed data into
    ``ost_history`` in one bulk insert. Skips any (title, source) already
    present as a safety net;
    the ``run_pending`` guard flag normally makes this run exactly once.
    Returns how many rows were added."""
    existing = history_repo.list_history()
    existing_index: dict = {}
    for entry in existing:
        existing_index.setdefault(_norm_title(entry.title), []).append(entry)
    rows = [
        row
        for entry in SEED_ENTRIES
        if (row := _stage(existing, existing_index, entry["title"], entry.get("source"),
                           entry.get("batch_label"), entry.get("sender")))
        is not None
    ]
    if rows:
        get_db().executemany(
            "INSERT INTO ost_history (title, source, batch_label, sender) VALUES (?, ?, ?, ?)",
            rows,
        )
    return len(rows)


def backfill_history_from_current_osts() -> int:
    """Record every OST currently in the live roster into ``ost_history`` in
    one bulk insert so it can never be re-submitted in a future ranking.
    Skips any (title, source) already present. Returns how many rows were
    added."""
    existing = history_repo.counted_entries(CURRENT_RANKING_LABEL)
    existing_index: dict = {}
    for entry in existing:
        existing_index.setdefault(_norm_title(entry.title), []).append(entry)
    rows = [
        row
        for ost in ost_repo.list_osts()
        if (row := _stage(existing, existing_index, ost.title, ost.source, CURRENT_RANKING_LABEL, ost.submitter_name))
        is not None
    ]
    if rows:
        get_db().executemany(
            "INSERT INTO ost_history (title, source, batch_label, sender) VALUES (?, ?, ?, ?)",
            rows,
        )
    return len(rows)


__all__ = [
    "run_pending",
    "backfill_self_ratings",
    "backfill_cover_accents",
    "seed_history_from_batches",
    "backfill_history_from_current_osts",
    "SELF_RATING_SCORE",
]


def _recorded_anywhere(conn, entry: dict) -> bool:
    """True when the track is already in history under any label: a series the
    user renamed, or a track backfilled from the roster before it was published."""
    return conn.execute(
        "SELECT 1 FROM ost_history WHERE lower(trim(title)) = lower(trim(?)) "
        "AND lower(trim(coalesce(source, ''))) = lower(trim(?)) LIMIT 1",
        (entry['title'], entry['source'] or ''),
    ).fetchone() is not None


def seed_published_history() -> None:
    """Attach published scores to matching seed rows and add missing series.

    Match within a series so the same track can appear in multiple rankings.
    Keep existing edits and IDs, and leave unrelated history untouched. A
    series that already exists is never re-filled: a seed entry missing from
    it was deleted or edited by the user and must not come back.
    """
    with get_db().transaction() as conn:
        existing_labels = {
            row["batch_label"]
            for row in conn.execute("SELECT DISTINCT batch_label FROM ost_history")
        }
        for entry in SEED_ENTRIES:
            match = conn.execute(
                "SELECT id FROM ost_history WHERE batch_label = ? AND lower(trim(title)) = lower(trim(?)) AND lower(trim(coalesce(source, ''))) = lower(trim(?)) LIMIT 1",
                (entry['batch_label'], entry['title'], entry['source'] or ''),
            ).fetchone()
            if match:
                conn.execute("UPDATE ost_history SET rank = ?, score = ? WHERE id = ? AND rank IS NULL AND score IS NULL",
                             (entry['rank'], entry['score'], match['id']))
            elif entry['batch_label'] not in existing_labels and not _recorded_anywhere(conn, entry):
                conn.execute("INSERT INTO ost_history (title, source, batch_label, sender, rank, score) VALUES (?, ?, ?, ?, ?, ?)",
                             (entry['title'], entry['source'], entry['batch_label'], entry['sender'], entry['rank'], entry['score']))
