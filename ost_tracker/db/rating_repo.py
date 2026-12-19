"""CRUD and aggregate queries for the ``ratings`` table.

Every write path is an upsert keyed on ``(ost_id, rater_id)``. Re-entering a
score for the same pair corrects the existing row instead of erroring on the
UNIQUE constraint or creating a duplicate. Both the bulk-entry and matrix-entry
screens call :func:`upsert_rating` — there is exactly one write path.
"""

from __future__ import annotations

from typing import Optional

from ost_tracker.config import MAX_SCORE, MIN_SCORE, SELF_RATING_SCORE
from ost_tracker.db.connection import get_db
from ost_tracker.db.models import Rating


def upsert_rating(ost_id: int, rater_id: int, score: float) -> None:
    """Insert or correct a single (ost, rater) score.

    Scores are any value between MIN_SCORE and MAX_SCORE (e.g. 7, 6.7, 8.66),
    stored rounded to 2 decimals. Raises ValueError if the score is out of
    range so callers fail fast rather than tripping the CHECK constraint with
    an opaque sqlite error. Whole scores are stored as integers so pre-existing
    rows and new ones stay uniform.
    """
    if not (MIN_SCORE <= score <= MAX_SCORE):
        raise ValueError(f"Score must be between {MIN_SCORE} and {MAX_SCORE}, got {score}")
    rounded = round(float(score), 2)
    normalized = int(rounded) if rounded.is_integer() else rounded
    get_db().execute(
        """
        INSERT INTO ratings (ost_id, rater_id, score, updated_at)
        VALUES (?, ?, ?, CURRENT_TIMESTAMP)
        ON CONFLICT(ost_id, rater_id)
        DO UPDATE SET score = excluded.score, updated_at = CURRENT_TIMESTAMP
        """,
        (ost_id, rater_id, normalized),
    )


def ensure_self_rating(ost_id: int, submitter_id: Optional[int]) -> bool:
    """Seed the submitter's own rating (``SELF_RATING_SCORE``) if they have none
    yet for this OST. Idempotent and non-destructive: an existing rating for the
    pair (including one the operator has since corrected) is left untouched, so
    this is safe to call on create, on submitter change, and from the backfill.

    Returns True if a self-rating was newly inserted. Does nothing (returns
    False) when the OST has no submitter — you can't rate on nobody's behalf.
    """
    if submitter_id is None:
        return False
    if get_score(ost_id, submitter_id) is not None:
        return False
    upsert_rating(ost_id, submitter_id, SELF_RATING_SCORE)
    return True


def delete_rating(ost_id: int, rater_id: int) -> None:
    """Clear a single score (e.g. an entry cell was emptied)."""
    get_db().execute(
        "DELETE FROM ratings WHERE ost_id = ? AND rater_id = ?", (ost_id, rater_id)
    )


def get_score(ost_id: int, rater_id: int) -> Optional[float]:
    val = get_db().scalar(
        "SELECT score FROM ratings WHERE ost_id = ? AND rater_id = ?",
        (ost_id, rater_id),
    )
    return float(val) if val is not None else None


def ratings_for_ost(ost_id: int) -> list[Rating]:
    rows = get_db().query(
        """
        SELECT r.ost_id, r.rater_id, p.name AS rater_name, r.score, r.updated_at
        FROM ratings r
        JOIN people p ON p.id = r.rater_id
        WHERE r.ost_id = ?
        ORDER BY p.name COLLATE NOCASE
        """,
        (ost_id,),
    )
    return [_row_to_rating(row) for row in rows]


def all_ratings() -> list[Rating]:
    """Every rating in one joined query (avoids the per-OST N+1)."""
    rows = get_db().query(
        """
        SELECT r.ost_id, r.rater_id, p.name AS rater_name, r.score, r.updated_at
        FROM ratings r
        JOIN people p ON p.id = r.rater_id
        ORDER BY r.ost_id, p.name COLLATE NOCASE
        """
    )
    return [_row_to_rating(row) for row in rows]


def ratings_for_rater(rater_id: int) -> list[Rating]:
    """Every rating for one rater, single joined query (entry screens fetch
    only the person they're entering for)."""
    rows = get_db().query(
        """
        SELECT r.ost_id, r.rater_id, p.name AS rater_name, r.score, r.updated_at
        FROM ratings r
        JOIN people p ON p.id = r.rater_id
        WHERE r.rater_id = ?
        ORDER BY r.ost_id
        """,
        (rater_id,),
    )
    return [_row_to_rating(row) for row in rows]


def bulk_apply(updates: list[tuple[int, int, float]], clears: list[tuple[int, int]]) -> int:
    """Apply many upserts/clears in one transaction (bulk entry on the entry
    screens). Scores are validated and normalized exactly like ``upsert_rating``;
    raises ValueError on the first out-of-range score."""
    normalized: list[tuple[int, int, object]] = []
    for ost_id, rater_id, score in updates:
        if not (MIN_SCORE <= score <= MAX_SCORE):
            raise ValueError(f"Score must be between {MIN_SCORE} and {MAX_SCORE}, got {score}")
        rounded = round(float(score), 2)
        normalized.append((ost_id, rater_id, int(rounded) if rounded.is_integer() else rounded))
    with get_db().transaction() as conn:
        if normalized:
            conn.executemany(
                """
                INSERT INTO ratings (ost_id, rater_id, score, updated_at)
                VALUES (?, ?, ?, CURRENT_TIMESTAMP)
                ON CONFLICT(ost_id, rater_id)
                DO UPDATE SET score = excluded.score, updated_at = CURRENT_TIMESTAMP
                """,
                normalized,
            )
        if clears:
            conn.executemany("DELETE FROM ratings WHERE ost_id = ? AND rater_id = ?", clears)
    return len(normalized) + len(clears)


def _row_to_rating(row) -> Rating:
    return Rating(
        ost_id=row["ost_id"],
        rater_id=row["rater_id"],
        rater_name=row["rater_name"],
        score=row["score"],
        updated_at=row["updated_at"],
    )


def scores_for_ost(ost_id: int) -> list[float]:
    rows = get_db().query("SELECT score FROM ratings WHERE ost_id = ?", (ost_id,))
    return [r["score"] for r in rows]


def rated_ost_ids_for_rater(rater_id: int) -> set[int]:
    rows = get_db().query("SELECT ost_id FROM ratings WHERE rater_id = ?", (rater_id,))
    return {r["ost_id"] for r in rows}


def scores_by_rater(rater_id: int) -> list[float]:
    rows = get_db().query("SELECT score FROM ratings WHERE rater_id = ?", (rater_id,))
    return [r["score"] for r in rows]


def total_ratings() -> int:
    return int(get_db().scalar("SELECT COUNT(*) FROM ratings") or 0)


def completion_pairs() -> set[tuple[int, int]]:
    """Every (ost_id, rater_id) pair that currently has a score. Used by the
    completion overview heatmap and the locked-reveal condition."""
    rows = get_db().query("SELECT ost_id, rater_id FROM ratings")
    return {(r["ost_id"], r["rater_id"]) for r in rows}


def collector_apply(import_id: str, ranking: str, updates: list[dict]) -> dict:
    """Compare-and-set approved values and their undo journal in one transaction."""
    import json
    import uuid
    from ost_tracker.db.ost_repo import current_ranking_label
    uuid.UUID(import_id)
    if not updates or len(updates) > 2000:
        raise ValueError("Approve between 1 and 2000 ratings")
    canonical = json.dumps(updates, sort_keys=True, separators=(",", ":"))
    with get_db().transaction() as conn:
        journal = conn.execute("SELECT * FROM collector_imports WHERE import_id = ?", (import_id,)).fetchone()
        if journal:
            if journal["ranking"] != ranking or journal["payload"] != canonical or journal["rolled_back"]:
                raise ValueError("Import identifier is already used by a different or rolled-back batch")
            return {"import_id": import_id, "applied": len(updates), "status": "already_applied"}
        if current_ranking_label() != ranking:
            raise ValueError("The active ranking changed; no ratings were imported")
        originals = []
        seen = set()
        normalized = []
        for item in updates:
            ost_id, rater_id, score = item["ost_id"], item["person_id"], item["score"]
            if (ost_id, rater_id) in seen:
                raise ValueError("Multiple approved responses for the same participant and OST")
            seen.add((ost_id, rater_id))
            if not (MIN_SCORE <= score <= MAX_SCORE):
                raise ValueError("Score must be between 0 and 10")
            ost = conn.execute("SELECT title FROM osts WHERE id = ?", (ost_id,)).fetchone()
            if not ost or ost["title"] != item["title"]:
                raise ValueError("OST identity changed; review the posted-order snapshot")
            if not conn.execute("SELECT 1 FROM people WHERE id = ?", (rater_id,)).fetchone():
                raise ValueError("Participant no longer exists")
            # CAST keeps the stored text: a datetime cannot go into the JSON journal.
            row = conn.execute("SELECT score, CAST(updated_at AS TEXT) AS updated_at FROM ratings WHERE ost_id = ? AND rater_id = ?", (ost_id, rater_id)).fetchone()
            previous = float(row["score"]) if row else None
            if previous != item.get("expected"):
                raise ValueError(f"Rating conflict for OST {ost_id}, participant {rater_id}; no values were overwritten")
            rounded = round(float(score), 2)
            normalized.append((ost_id, rater_id, int(rounded) if rounded.is_integer() else rounded))
            originals.append({"ost_id": ost_id, "person_id": rater_id, "score": previous,
                              "updated_at": row["updated_at"] if row else None, "title": ost["title"], "imported": rounded})
        conn.executemany("""INSERT INTO ratings (ost_id, rater_id, score, updated_at) VALUES (?, ?, ?, CURRENT_TIMESTAMP)
            ON CONFLICT(ost_id, rater_id) DO UPDATE SET score=excluded.score, updated_at=CURRENT_TIMESTAMP""", normalized)
        # Retain the exact committed revision, so rollback never erases a subsequent edit.
        for original in originals:
            original["imported_at"] = conn.execute("SELECT edit_revision FROM ratings WHERE ost_id=? AND rater_id=?", (original["ost_id"], original["person_id"])).fetchone()[0]
        conn.execute("INSERT INTO collector_imports (import_id, ranking, payload, original_values) VALUES (?, ?, ?, ?)",
                     (import_id, ranking, canonical, json.dumps(originals)))
    return {"import_id": import_id, "applied": len(updates), "status": "applied"}


def collector_rollback(import_id: str) -> dict:
    import json
    from ost_tracker.db.ost_repo import current_ranking_label
    with get_db().transaction() as conn:
        journal = conn.execute("SELECT * FROM collector_imports WHERE import_id=?", (import_id,)).fetchone()
        if not journal:
            raise ValueError("Import journal not found")
        if journal["rolled_back"]:
            return {"import_id": import_id, "applied": 0, "status": "already_rolled_back"}
        if journal["ranking"] != current_ranking_label():
            raise ValueError("Cannot roll back into a different active ranking")
        originals = json.loads(journal["original_values"])
        for item in originals:
            row = conn.execute("SELECT r.score, r.edit_revision, o.title FROM ratings r JOIN osts o ON o.id=r.ost_id WHERE ost_id=? AND rater_id=?", (item["ost_id"], item["person_id"])).fetchone()
            if not row or row["score"] != item["imported"] or row["title"] != item["title"] or row["edit_revision"] != item["imported_at"]:
                raise ValueError("A rating changed after import. Rollback stopped without overwriting later edits")
        for item in originals:
            if item["score"] is None:
                conn.execute("DELETE FROM ratings WHERE ost_id=? AND rater_id=?", (item["ost_id"], item["person_id"]))
            else:
                conn.execute("UPDATE ratings SET score=?, updated_at=? WHERE ost_id=? AND rater_id=?", (item["score"], item["updated_at"], item["ost_id"], item["person_id"]))
        conn.execute("UPDATE collector_imports SET rolled_back=1 WHERE import_id=?", (import_id,))
    return {"import_id": import_id, "applied": len(originals), "status": "rolled_back"}
