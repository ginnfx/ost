"""OST and people ids are never handed out twice.

Retired rounds, cover file names and the Collector undo journal all refer to
rows by id after the row is gone. ``id_floors`` holds the highest id ever seen
per table; triggers in schema.sql keep it current and
:func:`reserve_known_ids` rebuilds it for databases that predate it.

The tables themselves are left as they are (no AUTOINCREMENT rebuild), so an
existing database is migrated without rewriting any user row.
"""

from __future__ import annotations

import sqlite3
from pathlib import Path

from ost_tracker.db import round_payload
from ost_tracker.db.cover_refs import COVER_NAME

_TABLES = ("osts", "people")


def next_id(conn: sqlite3.Connection, table: str) -> int:
    if table not in _TABLES:
        raise ValueError(f"No id floor is kept for {table}")
    return conn.execute(
        f"SELECT max(0, coalesce((SELECT last_id FROM id_floors WHERE table_name = ?), 0),"
        f" coalesce((SELECT max(id) FROM {table}), 0)) + 1",
        (table,),
    ).fetchone()[0]


def _raise_floor(conn: sqlite3.Connection, table: str, value: int) -> None:
    conn.execute(
        "INSERT INTO id_floors (table_name, last_id) VALUES (?, ?) "
        "ON CONFLICT(table_name) DO UPDATE SET last_id = max(last_id, excluded.last_id)",
        (table, value),
    )


def _journal_ids(conn: sqlite3.Connection) -> tuple[set[int], set[int]]:
    osts: set[int] = set()
    people: set[int] = set()
    for row in conn.execute("SELECT original_values FROM collector_imports").fetchall():
        wrapped = round_payload.load_payload(f'{{"items": {row[0]}}}') or {}
        for item in round_payload.rows(wrapped, "items"):
            if isinstance(item.get("ost_id"), int):
                osts.add(item["ost_id"])
            if isinstance(item.get("person_id"), int):
                people.add(item["person_id"])
    return osts, people


def reserve_known_ids(conn: sqlite3.Connection, covers: Path) -> None:
    """Raise the floors to cover every id still referred to anywhere."""
    osts, people = _journal_ids(conn)
    for table, found in (("osts", osts), ("people", people)):
        highest = conn.execute(f"SELECT max(id) FROM {table}").fetchone()[0]
        if highest is not None:
            found.add(highest)
    for row in conn.execute("SELECT payload FROM retired_rounds").fetchall():
        payload = round_payload.load_payload(row[0])
        if payload:
            osts |= round_payload.ost_ids(payload)
            people |= round_payload.people_ids(payload)
    if covers.is_dir():
        osts |= {int(m.group(1)) for p in covers.iterdir() if (m := COVER_NAME.match(p.name))}
    for table, found in (("osts", osts), ("people", people)):
        if found:
            _raise_floor(conn, table, max(found))
