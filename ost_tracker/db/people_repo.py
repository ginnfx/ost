"""CRUD for the ``people`` table."""

from __future__ import annotations

import sqlite3
import json
import re
from typing import Optional

from ost_tracker.db.connection import get_db
from ost_tracker.db.id_floors import next_id
from ost_tracker.db.models import Person
from ost_tracker.db.person_identity import keep_identity
from ost_tracker.db.round_people import follow_rename, remember_people


def _row_to_person(row: sqlite3.Row) -> Person:
    return Person(id=row["id"], name=row["name"], instagram_username=row["instagram_username"], instagram_aliases=tuple(json.loads(row["instagram_aliases"] or "[]")))


def list_people() -> list[Person]:
    rows = get_db().query("SELECT id, name, instagram_username, instagram_aliases FROM people ORDER BY name COLLATE NOCASE")
    return [_row_to_person(r) for r in rows]


def get_person(person_id: int) -> Optional[Person]:
    row = get_db().query_one("SELECT id, name, instagram_username, instagram_aliases FROM people WHERE id = ?", (person_id,))
    return _row_to_person(row) if row else None


def add_person(name: str) -> Person:
    name = name.strip()
    if not name:
        raise ValueError("Person name cannot be empty")
    with get_db().transaction() as conn:
        new_id = next_id(conn, "people")
        conn.execute("INSERT INTO people (id, name) VALUES (?, ?)", (new_id, name))
    return Person(id=new_id, name=name)


def rename_person(person_id: int, name: str) -> None:
    name = name.strip()
    if not name:
        raise ValueError("Person name cannot be empty")
    with get_db().transaction() as conn:
        follow_rename(conn, person_id, name)
        conn.execute("UPDATE people SET name = ? WHERE id = ?", (name, person_id))


def delete_person(person_id: int) -> None:
    """Delete a person. Their OSTs' submitter becomes NULL and their ratings
    cascade away (see schema foreign keys). Retired rounds keep their name so
    they can still be restored."""
    with get_db().transaction() as conn:
        remember_people(conn)
        row = conn.execute(
            "SELECT name, instagram_username, instagram_aliases FROM people WHERE id = ?", (person_id,)
        ).fetchone()
        if row:
            keep_identity(conn, row[0], row[1], row[2])
        conn.execute("DELETE FROM people WHERE id = ?", (person_id,))


def count_people() -> int:
    return int(get_db().scalar("SELECT COUNT(*) FROM people") or 0)


def update_instagram_identity(person_id: int, username: str | None, aliases: list[str]) -> Person:
    if get_person(person_id) is None:
        raise ValueError("Participant not found")
    def clean(value: str) -> str:
        value = value.strip().lower().lstrip("@")
        if not re.fullmatch(r"[a-z0-9._]{1,30}", value):
            raise ValueError("Instagram usernames use 1–30 letters, digits, underscores or periods")
        return value
    username = clean(username) if username and username.strip() else None
    aliases = list(dict.fromkeys(clean(value) for value in aliases if value.strip()))
    if len(aliases) > 20:
        raise ValueError("Use at most 20 aliases")
    assigned = set(aliases) | ({username} if username else set())
    for person in list_people():
        if person.id != person_id and assigned.intersection(set(person.instagram_aliases) | ({person.instagram_username} if person.instagram_username else set())):
            raise ValueError("An Instagram username is already assigned to another participant")
    get_db().execute("UPDATE people SET instagram_username = ?, instagram_aliases = ? WHERE id = ?", (username, json.dumps(aliases), person_id))
    return get_person(person_id)
