"""Which cover files are referred to, and keeping stored paths valid.

``cover_image_path`` is an absolute local path, both on live OSTs and inside
retired-round snapshots.
"""

from __future__ import annotations

import os
import re
import sqlite3
from pathlib import Path
from typing import Optional

from ost_tracker.db import round_payload

COVER_NAME = re.compile(r"^cover_(-?\d+)(?:-\d+)?\.jpg$")


def file_name(stored: str) -> str:
    """Last component of a path written on any platform."""
    return re.split(r"[\\/]", stored)[-1]


def is_cover_of(path: str, ost_id: int, covers: Path) -> bool:
    """True when ``path`` is a cover file of this OST inside ``covers``."""
    candidate = Path(path)
    match = COVER_NAME.match(candidate.name)
    return candidate.parent == covers and match is not None and int(match.group(1)) == ost_id


def names_held_by_others(conn: sqlite3.Connection, ost_id: int) -> set[str]:
    """Cover file names that writing a new cover for ``ost_id`` must not touch:
    those of other live OSTs and of rounds that can still be restored."""
    paths = [
        row[0] for row in conn.execute(
            "SELECT cover_image_path FROM osts WHERE id <> ? AND cover_image_path IS NOT NULL",
            (ost_id,),
        ).fetchall()
    ]
    for row in conn.execute("SELECT payload FROM retired_rounds WHERE restored_at IS NULL").fetchall():
        payload = round_payload.load_payload(row[0]) or {}
        paths.extend(ost.get("cover_image_path") for ost in round_payload.rows(payload, "osts"))
    return {file_name(path) for path in paths if isinstance(path, str) and path}


def _relocated(stored, covers: Path, imported: Optional[set[str]]) -> Optional[str]:
    """The path ``stored`` should become, or None to leave it alone."""
    if not isinstance(stored, str) or not stored:
        return None
    name = file_name(stored)
    target = covers / name
    if str(target) == stored:
        return None
    if imported is not None:
        return str(target) if name in imported else None
    return str(target) if not os.path.isfile(stored) and target.is_file() else None


def rebase_cover_paths(
    conn: sqlite3.Connection, covers: Path, imported: Optional[set[str]] = None
) -> None:
    """Point cover paths written on another machine at this machine's folder.

    With ``imported`` (file names in a bundle being applied) every path to one
    of those names moves. Without it, only paths whose file is missing while a
    file of the same name exists locally.
    """
    for row in conn.execute("SELECT id, cover_image_path FROM osts").fetchall():
        moved = _relocated(row[1], covers, imported)
        if moved:
            conn.execute("UPDATE osts SET cover_image_path = ? WHERE id = ?", (moved, row[0]))
    # A bundle from an older version may not have this table yet.
    if not conn.execute("SELECT 1 FROM sqlite_master WHERE name = 'retired_rounds'").fetchone():
        return
    for row in conn.execute("SELECT id, payload FROM retired_rounds").fetchall():
        payload = round_payload.load_payload(row[1])
        if payload is None:
            continue
        changed = False
        osts = []
        for ost in round_payload.rows(payload, "osts"):
            moved = _relocated(ost.get("cover_image_path"), covers, imported)
            changed = changed or moved is not None
            osts.append({**ost, "cover_image_path": moved} if moved else ost)
        if changed:
            conn.execute(
                "UPDATE retired_rounds SET payload = ? WHERE id = ?",
                (round_payload.dump_payload({**payload, "osts": osts}), row[0]),
            )
