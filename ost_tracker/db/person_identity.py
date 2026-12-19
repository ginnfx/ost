"""Instagram handles of people, including deleted ones.

``ost_history.sender`` is often a handle ("@ginnfx") where ``people.name`` is a
first name. Identities are private, so ``removed_identities`` stays on this
device and is never part of a sync snapshot.
"""

from __future__ import annotations

import json
import sqlite3
from typing import Iterable, Optional


def _handle(value: str) -> str:
    return value.strip().lstrip("@").casefold()


def _aliases(raw: Optional[str]) -> list[str]:
    try:
        values = json.loads(raw or "[]")
    except ValueError:
        return []
    return [v for v in values if isinstance(v, str)] if isinstance(values, list) else []


def _handles(username: Optional[str], aliases: Optional[str]) -> set[str]:
    return {_handle(v) for v in [username or "", *_aliases(aliases)] if _handle(v)}


def _only_owner(rows: Iterable, sender: str):
    """The single (key, username, aliases) row that answers to ``sender``."""
    wanted = _handle(sender)
    owners = [row[0] for row in rows if wanted in _handles(row[1], row[2])]
    return owners[0] if len(owners) == 1 else None


def id_by_handle(conn: sqlite3.Connection, sender: str) -> Optional[int]:
    rows = conn.execute("SELECT id, instagram_username, instagram_aliases FROM people").fetchall()
    return _only_owner(rows, sender)


def removed_name(conn: sqlite3.Connection, sender: str) -> Optional[str]:
    """The name of the deleted person who had this handle."""
    rows = conn.execute(
        "SELECT name, instagram_username, instagram_aliases FROM removed_identities"
    ).fetchall()
    return _only_owner(rows, sender)


def keep_identity(conn: sqlite3.Connection, name: str, username: Optional[str], aliases: Optional[str]) -> None:
    if not _handles(username, aliases):
        return
    conn.execute(
        "INSERT OR REPLACE INTO removed_identities (name, instagram_username, instagram_aliases) "
        "VALUES (?,?,?)",
        (name, username, aliases or "[]"),
    )


def restore_identity(conn: sqlite3.Connection, person_id: int, name: str) -> None:
    """Give a recreated person their handles back, except any taken since."""
    row = conn.execute(
        "SELECT instagram_username, instagram_aliases FROM removed_identities WHERE name = ?", (name,)
    ).fetchone()
    if row is None:
        return
    others = conn.execute(
        "SELECT instagram_username, instagram_aliases FROM people WHERE id <> ?", (person_id,)
    ).fetchall()
    taken = set().union(*(_handles(other[0], other[1]) for other in others))
    username = row[0] if row[0] and _handle(row[0]) not in taken else None
    aliases = [alias for alias in _aliases(row[1]) if _handle(alias) not in taken]
    conn.execute(
        "UPDATE people SET instagram_username = ?, instagram_aliases = ? WHERE id = ?",
        (username, json.dumps(aliases), person_id),
    )
    conn.execute("DELETE FROM removed_identities WHERE name = ?", (name,))
