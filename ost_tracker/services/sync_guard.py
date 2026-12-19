"""What ``PUT /sync/state`` has to protect on the receiving device.

A snapshot replaces the shared tables, but some things exist only locally
(artwork paths) or must not be lost by accident (the whole library).
"""

from __future__ import annotations

import sqlite3
from typing import Optional

from ost_tracker.db import round_payload
from ost_tracker.db.round_people import merge_names

_LIBRARY_TABLES = ("people", "osts", "ratings", "notes", "ost_history", "retired_rounds")


def would_wipe_library(conn: sqlite3.Connection, tables: dict) -> bool:
    """True when the snapshot holds no data at all but this device does.
    Settings are ignored: they exist on every install."""
    if any(tables.get(name) for name in _LIBRARY_TABLES):
        return False
    return any(conn.execute(f"SELECT 1 FROM {name} LIMIT 1").fetchone() for name in _LIBRARY_TABLES)


def _stamp(value) -> str:
    return str(value or "").replace("T", " ", 1).removesuffix("Z").removesuffix("+00:00")


def _same_ost(local: dict, incoming: dict) -> bool:
    """An id alone is not proof: another device can reuse one. A rename keeps
    ``created_at``; a matching title covers copies that reformatted it."""
    if local.get("id") != incoming.get("id"):
        return False
    created = _stamp(local.get("created_at"))
    if created and created == _stamp(incoming.get("created_at")):
        return True
    return (local.get("title") or "").casefold() == str(incoming.get("title") or "").casefold()


class LocalState:
    """Device-only data captured before the tables are replaced."""

    def __init__(self, conn: sqlite3.Connection) -> None:
        self._active = [
            dict(row) for row in conn.execute(
                "SELECT id, title, CAST(created_at AS TEXT) AS created_at, cover_image_path FROM osts"
            ).fetchall()
        ]
        self._archives = {}
        for row in conn.execute("SELECT id, payload FROM retired_rounds").fetchall():
            payload = round_payload.load_payload(row[1])
            if payload is not None:
                self._archives[row[0]] = payload

    def cover_for(self, ost: dict, archive_id: Optional[int] = None) -> Optional[str]:
        """This device's artwork for an incoming OST, if it has any."""
        own = self._archives.get(archive_id)
        groups = [own] if own else []
        candidates = [o for p in groups for o in round_payload.rows(p, "osts")]
        candidates += self._active
        candidates += [o for p in self._archives.values() for o in round_payload.rows(p, "osts")]
        return next(
            (c["cover_image_path"] for c in candidates
             if c.get("cover_image_path") and _same_ost(c, ost)),
            None,
        )

    def localize_archive(self, archive_id, raw):
        """An incoming payload with this device's cover paths and any names the
        local copy of the round knew."""
        payload = round_payload.load_payload(raw)
        if payload is None:
            return raw
        osts = []
        for ost in round_payload.rows(payload, "osts"):
            path = self.cover_for(ost, archive_id)
            osts.append({**ost, "cover_image_path": path} if path else ost)
        localized = {**payload, "osts": osts}
        earlier = self._archives.get(archive_id)
        if earlier is not None:
            localized = merge_names(localized, earlier)
        return round_payload.dump_payload(localized)
