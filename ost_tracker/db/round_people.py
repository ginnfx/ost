"""People referred to by retired rounds.

A snapshot stores ``people: [{id, name}]`` so that deleting someone later
neither blocks a restore nor lets their scores land on somebody else. Only id
and name are recorded: snapshots are synced, Instagram identities are private.
"""

from __future__ import annotations

import sqlite3
from collections import Counter
from typing import Iterator, Optional

from ost_tracker.db import round_payload
from ost_tracker.db.person_identity import id_by_handle, removed_name, restore_identity


def _name_of(conn: sqlite3.Connection, person_id: int) -> Optional[str]:
    row = conn.execute("SELECT name FROM people WHERE id = ?", (person_id,)).fetchone()
    return row[0] if row else None


def _id_named(conn: sqlite3.Connection, name: str) -> Optional[int]:
    """The person with this name: exact, else the only one ignoring case
    (cloud sync merges names that differ only in case)."""
    everyone = conn.execute("SELECT id, name FROM people").fetchall()
    exact = [row[0] for row in everyone if row[1] == name]
    folded = [row[0] for row in everyone if row[1].casefold() == name.casefold()]
    matches = exact or folded
    return matches[0] if len(matches) == 1 else None


def _id_for(conn: sqlite3.Connection, sender: str) -> Optional[int]:
    """Who a name or history sender means. "@..." is read as a handle first."""
    if sender.startswith("@"):
        return id_by_handle(conn, sender) or _id_named(conn, sender)
    return _id_named(conn, sender) or id_by_handle(conn, sender)


def _name_for(conn: sqlite3.Connection, sender: str) -> str:
    """The person's name behind ``sender``, or ``sender`` if nobody has it."""
    holder = _id_for(conn, sender)
    if holder is not None:
        return _name_of(conn, holder)
    return removed_name(conn, sender) or sender


def current_people(conn: sqlite3.Connection, ids: set[int]) -> list[dict]:
    found = ((person_id, _name_of(conn, person_id)) for person_id in sorted(ids))
    return [{"id": person_id, "name": name} for person_id, name in found if name]


def _key(title, source) -> tuple[str, str]:
    return (title or "").strip().casefold(), (source or "").strip().casefold()


def _history_senders(conn: sqlite3.Connection, payload: dict) -> dict[int, str]:
    """Submitter names as history recorded them for this round. For snapshots
    without names this is the only trace of who an id belonged to."""
    senders = {}
    for key in ("changed_history", "created_history"):
        for history_id in payload.get(key) or []:
            row = conn.execute(
                "SELECT title, source, sender FROM ost_history WHERE id = ?", (history_id,)
            ).fetchone()
            if row and row[2]:
                senders[_key(row[0], row[1])] = row[2]
    votes: dict[int, Counter] = {}
    for ost in round_payload.rows(payload, "osts"):
        sender = senders.get(_key(ost.get("title"), ost.get("source")))
        if sender and isinstance(ost.get("submitter_id"), int):
            votes.setdefault(ost["submitter_id"], Counter())[_name_for(conn, sender)] += 1
    return {person_id: counts.most_common(1)[0][0] for person_id, counts in votes.items()}


def _recorded_name(conn: sqlite3.Connection, person_id: int, sender: Optional[str]) -> Optional[str]:
    """A live person keeps their name unless somebody else answers to the
    history sender, which proves the id was reused."""
    live = _name_of(conn, person_id)
    if live is None:
        return sender
    if sender and _id_for(conn, sender) not in (None, person_id):
        return sender
    return live


def with_names(conn: sqlite3.Connection, payload: dict) -> dict:
    """``payload`` with any missing names filled in (same object if none)."""
    missing = round_payload.people_ids(payload) - round_payload.people_names(payload).keys()
    if not missing:
        return payload
    senders = _history_senders(conn, payload)
    found = ((pid, _recorded_name(conn, pid, senders.get(pid))) for pid in sorted(missing))
    added = [{"id": pid, "name": name} for pid, name in found if name]
    if not added:
        return payload
    return {**payload, "people": round_payload.rows(payload, "people") + added}


def merge_names(payload: dict, earlier: dict) -> dict:
    """Keep names a local copy of the same round knew and ``payload`` lacks."""
    if round_payload.ost_ids(payload) != round_payload.ost_ids(earlier):
        return payload
    known = round_payload.people_names(payload)
    added = [p for p in round_payload.rows(earlier, "people") if p.get("id") not in known]
    if not added:
        return payload
    return {**payload, "people": round_payload.rows(payload, "people") + added}


def _restorable(conn: sqlite3.Connection) -> Iterator[tuple[int, dict]]:
    """(archive id, snapshot) for every round that can still be restored."""
    archives = conn.execute(
        "SELECT id, payload FROM retired_rounds WHERE restored_at IS NULL"
    ).fetchall()
    for archive in archives:
        payload = round_payload.load_payload(archive[1])
        if payload is not None:
            yield archive[0], payload


def _save(conn: sqlite3.Connection, archive_id: int, payload: dict) -> None:
    conn.execute(
        "UPDATE retired_rounds SET payload = ? WHERE id = ?",
        (round_payload.dump_payload(payload), archive_id),
    )


def remember_people(conn: sqlite3.Connection) -> None:
    """Fill in names for every round that can still be restored. Idempotent;
    must run before a person is deleted."""
    for archive_id, payload in _restorable(conn):
        named = with_names(conn, payload)
        if named is not payload:
            _save(conn, archive_id, named)


def follow_rename(conn: sqlite3.Connection, person_id: int, new_name: str) -> None:
    """Keep retired rounds in step with a rename, so that someone else may take
    the old name. Must run before the rename."""
    remember_people(conn)
    old_name = _name_of(conn, person_id)
    if old_name is None:
        return
    for archive_id, payload in _restorable(conn):
        people = [
            {**person, "name": new_name}
            if person.get("id") == person_id and str(person.get("name")).casefold() == old_name.casefold()
            else person
            for person in round_payload.rows(payload, "people")
        ]
        if people != round_payload.rows(payload, "people"):
            _save(conn, archive_id, {**payload, "people": people})


def _live_targets(conn: sqlite3.Connection, ids: list[int], names: dict[int, str]) -> dict[int, int]:
    """Where each snapshot id that is still in use goes. It moves only when
    somebody else answers to the recorded name; otherwise it was renamed."""
    targets = {}
    for old_id in ids:
        current = _name_of(conn, old_id)
        if current is None:
            continue
        name = names.get(old_id)
        same = name is None or current.casefold() == name.casefold()
        holder = None if same else _id_for(conn, name)
        targets[old_id] = old_id if holder is None else holder
    if len(set(targets.values())) < len(targets):
        return {old_id: old_id for old_id in targets}  # two people cannot be one
    return targets


def restore_people(conn: sqlite3.Connection, payload: dict) -> dict[int, int]:
    """Make sure everyone in a snapshot exists and return old id -> live id.

    A live id keeps its data unless it was provably reused. A missing person is
    found by name or handle, else recreated under their old id.
    """
    names = round_payload.people_names(with_names(conn, payload))
    ids = sorted(round_payload.people_ids(payload))
    mapping = _live_targets(conn, ids, names)
    for old_id in ids:
        if old_id in mapping:
            continue
        label = _name_for(conn, names.get(old_id) or f"Removed participant {old_id}")
        known_id = _id_for(conn, label)
        if known_id is None:
            conn.execute("INSERT INTO people (id, name) VALUES (?, ?)", (old_id, label))
            restore_identity(conn, old_id, label)
        mapping[old_id] = old_id if known_id is None else known_id
    return mapping
