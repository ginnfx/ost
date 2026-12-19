"""Portable import must never lose data: the backup keeps WAL-only rows (P1),
bad bundles are never applied (P4) and covers survive a machine move (P5)."""

from __future__ import annotations

import json
import shutil
import sqlite3
import zipfile
from pathlib import Path

import pytest
from fastapi.testclient import TestClient

from ost_tracker.db import connection, migrations, ost_repo, people_repo, rounds_repo
from ost_tracker.services import portable


def _switch_home(monkeypatch, home: Path) -> None:
    connection.get_db().close()
    connection.set_db(None)
    home.mkdir(parents=True, exist_ok=True)
    monkeypatch.setenv("OST_TRACKER_HOME", str(home))


def _names(db_path: Path) -> list[str]:
    conn = sqlite3.connect(f"file:{db_path}?mode=ro&immutable=1", uri=True)
    try:
        return [row[0] for row in conn.execute("SELECT name FROM people ORDER BY name")]
    finally:
        conn.close()


def _bundle_with(path: Path, members: dict[str, bytes]) -> Path:
    with zipfile.ZipFile(path, "w") as zf:
        for name, data in members.items():
            zf.writestr(name, data)
    return path


def _upload(data: bytes):
    from backend import api

    client = TestClient(api.app, raise_server_exceptions=False)
    return client.post(
        "/import/portable",
        headers={"X-OST-Token": api.TOKEN},
        files={"bundle": ("bundle.zip", data)},
    )


def _leave_wal_behind(tmp_path: Path) -> Path:
    """A database as a killed sidecar leaves it: rows only in the -wal."""
    source = tmp_path / "writer"
    source.mkdir()
    db = connection.Database(source / "ost.db")
    db.execute("PRAGMA wal_checkpoint(TRUNCATE)")
    db.execute("INSERT INTO people (name) VALUES ('OnlyInWal')")
    crashed = tmp_path / "crashed"
    crashed.mkdir()
    shutil.copy(source / "ost.db", crashed / "ost.db")
    shutil.copy(source / "ost.db-wal", crashed / "ost.db-wal")
    db.close()
    return crashed


def test_prior_backup_contains_rows_that_were_only_in_the_wal(fresh_db, tmp_path, monkeypatch):
    people_repo.add_person("FromBundle")
    bundle = portable.export_bundle()
    home = _leave_wal_behind(tmp_path)
    _switch_home(monkeypatch, home)

    portable.stage_import(bundle)
    assert portable.apply_staged_import() is True

    assert _names(home / "ost.db.prior") == ["OnlyInWal"]
    assert _names(home / "ost.db") == ["FromBundle"]
    bundle.unlink()


def test_unreadable_current_database_is_kept_with_its_sidecars(fresh_db, tmp_path, monkeypatch):
    people_repo.add_person("FromBundle")
    bundle = portable.export_bundle()
    home = tmp_path / "broken"
    _switch_home(monkeypatch, home)
    (home / "ost.db").write_bytes(b"corrupt" * 1000)
    (home / "ost.db-wal").write_bytes(b"wal-bytes")

    portable.stage_import(bundle)
    assert portable.apply_staged_import() is True

    assert (home / "ost.db.prior").read_bytes() == b"corrupt" * 1000
    assert (home / "ost.db.prior-wal").read_bytes() == b"wal-bytes"
    bundle.unlink()


def test_replaced_covers_are_kept_next_to_the_prior_database(fresh_db, tmp_path):
    covers = fresh_db.path.parent / "covers"
    covers.mkdir(exist_ok=True)
    (covers / "cover_1.jpg").write_bytes(b"BUNDLED")
    bundle = portable.export_bundle()
    (covers / "cover_1.jpg").write_bytes(b"LOCAL")
    fresh_db.close()
    connection.set_db(None)

    portable.stage_import(bundle)
    portable.apply_staged_import()

    assert (covers / "cover_1.jpg").read_bytes() == b"BUNDLED"
    assert (fresh_db.path.parent / "covers.prior" / "cover_1.jpg").read_bytes() == b"LOCAL"
    bundle.unlink()


def test_upload_of_a_non_sqlite_database_is_refused(fresh_db, tmp_path):
    bundle = _bundle_with(tmp_path / "bad.zip", {"ost.db": b"not a database" * 100})

    assert _upload(bundle.read_bytes()).status_code == 400
    assert portable.apply_staged_import() is False


def test_upload_of_an_unrelated_sqlite_database_is_refused(fresh_db, tmp_path):
    other = tmp_path / "other.db"
    conn = sqlite3.connect(other)
    conn.execute("CREATE TABLE x (y)")
    conn.commit()
    conn.close()
    bundle = _bundle_with(tmp_path / "other.zip", {"ost.db": other.read_bytes()})

    assert _upload(bundle.read_bytes()).status_code == 400
    assert portable.apply_staged_import() is False


def test_upload_that_is_not_a_zip_is_refused(fresh_db):
    assert _upload(b"plain text").status_code == 400


def test_upload_with_a_corrupt_member_leaves_nothing_to_apply(fresh_db):
    people_repo.add_person("FromBundle")
    covers = fresh_db.path.parent / "covers"
    covers.mkdir(exist_ok=True)
    (covers / "cover_9.jpg").write_bytes(b"Q" * 400)
    bundle = portable.export_bundle()
    raw = bytearray(bundle.read_bytes())
    with zipfile.ZipFile(bundle) as zf:
        info = zf.getinfo("covers/cover_9.jpg")
    raw[info.header_offset + 30 + len(info.filename) + 2] ^= 0xFF
    bundle.unlink()

    assert _upload(bytes(raw)).status_code == 400
    assert portable.apply_staged_import() is False
    assert not (fresh_db.path.parent / ".import").exists()


def test_unfinished_staging_is_set_aside_instead_of_applied(fresh_db):
    """A partly extracted folder (crash, or one left by an older build)."""
    people_repo.add_person("Keep")
    staging = fresh_db.path.parent / ".import"
    staging.mkdir()
    (staging / "ost.db").write_bytes(b"half a database")
    fresh_db.close()
    connection.set_db(None)

    assert portable.apply_staged_import() is False
    assert [p.name for p in people_repo.list_people()] == ["Keep"]
    assert not staging.exists()


def test_import_on_another_machine_keeps_covers(fresh_db, tmp_path, monkeypatch):
    person = people_repo.add_person("A")
    ost_id = ost_repo.add_ost("Song", submitter_id=person.id)
    covers = fresh_db.path.parent / "covers"
    covers.mkdir(exist_ok=True)
    (covers / "cover_1.jpg").write_bytes(b"ART")
    ost_repo.set_cover(ost_id, str(covers / "cover_1.jpg"), "#111111")
    rounds_repo.retire_round()
    rounds_repo.start_round("Season 2")
    live_id = ost_repo.add_ost("Live Song", submitter_id=person.id)
    (covers / "cover_live.jpg").write_bytes(b"LIVE")
    ost_repo.set_cover(live_id, str(covers / "cover_live.jpg"), "#222222")
    bundle = portable.export_bundle()

    other = tmp_path / "machineB"
    _switch_home(monkeypatch, other)
    shutil.rmtree(covers)
    portable.stage_import(bundle)
    portable.apply_staged_import()

    assert ost_repo.get_ost(live_id).cover_image_path == str(other / "covers" / "cover_live.jpg")
    payload = json.loads(connection.get_db().scalar("SELECT payload FROM retired_rounds"))
    assert payload["osts"][0]["cover_image_path"] == str(other / "covers" / "cover_1.jpg")
    bundle.unlink()


@pytest.mark.parametrize("stored", ["/Users/someone/covers/cover_1.jpg", r"C:\Users\x\covers\cover_1.jpg"])
def test_startup_repairs_paths_left_by_an_earlier_import(fresh_db, stored):
    covers = fresh_db.path.parent / "covers"
    covers.mkdir(exist_ok=True)
    (covers / "cover_1.jpg").write_bytes(b"ART")
    ost_id = ost_repo.add_ost("Song")
    fresh_db.execute("UPDATE osts SET cover_image_path = ? WHERE id = ?", (stored, ost_id))

    migrations.run_pending()

    assert ost_repo.get_ost(ost_id).cover_image_path == str(covers / "cover_1.jpg")


def test_a_bundle_from_an_older_version_still_applies(fresh_db, tmp_path):
    old = tmp_path / "old.db"
    conn = sqlite3.connect(old)
    conn.executescript(
        "CREATE TABLE people (id INTEGER PRIMARY KEY, name TEXT NOT NULL UNIQUE);"
        "CREATE TABLE osts (id INTEGER PRIMARY KEY, title TEXT NOT NULL, source TEXT,"
        " submitter_id INTEGER, cover_image_path TEXT, external_link TEXT, created_at TIMESTAMP);"
        "CREATE TABLE ratings (id INTEGER PRIMARY KEY, ost_id INTEGER, rater_id INTEGER,"
        " score INTEGER, updated_at TIMESTAMP);"
        "INSERT INTO people VALUES (1, 'Veteran');"
    )
    conn.commit()
    conn.close()
    bundle = _bundle_with(tmp_path / "old.zip", {"ost.db": old.read_bytes()})
    fresh_db.close()
    connection.set_db(None)

    portable.stage_import(bundle)

    assert portable.apply_staged_import() is True
    assert [p.name for p in people_repo.list_people()] == ["Veteran"]
