"""Rankings marked as demos: shown in History, never counted.

Stored as ``app_settings`` "demo_batch:<trimmed batch label>" = "1", so the mark
syncs, older clients keep it, and the schema is unchanged.
"""

from __future__ import annotations

import sqlite3
from typing import Iterable

from ost_tracker.db import settings_repo
from ost_tracker.db.connection import get_db

PREFIX = "demo_batch:"


def _key(label: str) -> str:
    return PREFIX + label.strip()


def demo_labels() -> set[str]:
    rows = get_db().query(
        "SELECT key FROM app_settings WHERE substr(key, 1, ?) = ? AND value = '1'", (len(PREFIX), PREFIX)
    )
    return {row[0][len(PREFIX):] for row in rows}


def _is_marked(conn: sqlite3.Connection, label: str) -> bool:
    return conn.execute(
        "SELECT 1 FROM app_settings WHERE key = ? AND value = '1'", (_key(label),)
    ).fetchone() is not None


def _mark(conn: sqlite3.Connection, label: str) -> None:
    conn.execute("INSERT OR REPLACE INTO app_settings (key, value) VALUES (?, '1')", (_key(label),))


def clear(conn: sqlite3.Connection, label: str) -> None:
    conn.execute("DELETE FROM app_settings WHERE key = ?", (_key(label),))


def relabel(conn: sqlite3.Connection, old_labels: Iterable[str], new_label: str) -> None:
    """After entries move to ``new_label``, it is a demo exactly when one of the
    labels they came from was."""
    old = list(old_labels)
    if not old:
        return
    marked = any(_is_marked(conn, label) for label in old)
    for label in [*old, new_label]:
        clear(conn, label)
    if marked:
        _mark(conn, new_label)


def _exists(conn: sqlite3.Connection, label: str) -> bool:
    """A label with history entries, or the live round's (possibly still empty)."""
    from ost_tracker.db.ost_repo import current_ranking_label  # ost_repo imports history, which imports this

    state = settings_repo.get_setting(settings_repo.ROUND_STATE)
    if state != "retired" and label == current_ranking_label().strip():
        return True
    return conn.execute(
        "SELECT 1 FROM ost_history WHERE TRIM(batch_label) = ? LIMIT 1", (label,)
    ).fetchone() is not None


def set_demo(label: str, demo: bool) -> dict:
    label = label.strip()
    if not label:
        raise ValueError("Choose a ranking.")
    with get_db().transaction() as conn:
        if not demo:
            clear(conn, label)
        elif _exists(conn, label):
            _mark(conn, label)
        else:
            raise ValueError("That history ranking was not found.")
    return {"label": label, "demo": demo}
