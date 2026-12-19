"""Portable competition bundle.

Export/import of a whole competition (``ost.db`` + ``covers/``) as a zip so a
competition can move between machines or platforms — the supplement for the
multi-platform split (each platform keeps its own data dir; the bundle is how
you carry a competition across).

Import is staged into ``<data>/.import`` and applied on the next launch
(``apply_staged_import`` runs before the DB is opened), so the running app
never fights the open connection for the file. A bundle is only staged once it
has been fully extracted and checked, and applying it leaves the previous data
in ``ost.db.prior`` (plus ``covers.prior/`` for any cover it replaces).
"""
from __future__ import annotations

import logging
import os
import shutil
import sqlite3
import tempfile
import zipfile
import zlib
from pathlib import Path

from .. import config
from ..db.cover_refs import rebase_cover_paths

logger = logging.getLogger("ost_tracker.portable")

_STAGING = ".import"
_BUILDING = ".import.tmp"
_REJECTED = ".import.rejected"
_READY = ".ready"  # written last: the staged bundle is complete and verified
_REQUIRED_TABLES = {"people", "osts", "ratings"}
_DB_SUFFIXES = ("", "-wal", "-shm")


def export_bundle() -> Path:
    """Zip a consistent snapshot (sqlite backup API) of ost.db + covers/."""
    db = config.database_path()
    if not db.exists():
        raise FileNotFoundError("no competition data yet")

    fd, tmp = tempfile.mkstemp(prefix="ost-portable-", suffix=".zip")
    os.close(fd)
    try:
        with zipfile.ZipFile(tmp, "w", zipfile.ZIP_DEFLATED) as zf:
            with tempfile.NamedTemporaryFile(suffix=".db", delete=False) as f:
                backup_path = Path(f.name)
            try:
                src = sqlite3.connect(db)
                dst = sqlite3.connect(backup_path)
                try:
                    with dst:
                        src.backup(dst)
                finally:
                    src.close()
                    dst.close()
                zf.write(backup_path, "ost.db")
            finally:
                backup_path.unlink(missing_ok=True)

            covers = config.covers_dir()
            if covers.is_dir():
                for cover in sorted(covers.iterdir()):
                    if cover.is_file():
                        zf.write(cover, f"covers/{cover.name}")
    except Exception:
        Path(tmp).unlink(missing_ok=True)
        raise
    return Path(tmp)


# --- staging -----------------------------------------------------------------


def _check_database(path: Path) -> None:
    """Raise ValueError unless ``path`` is a sound OST Tracker database."""
    try:
        conn = sqlite3.connect(path)
        try:
            if conn.execute("PRAGMA quick_check").fetchone()[0] != "ok":
                raise ValueError("the database in the bundle is damaged")
            tables = {row[0] for row in conn.execute("SELECT name FROM sqlite_master WHERE type = 'table'")}
        finally:
            conn.close()
    except sqlite3.DatabaseError as exc:
        raise ValueError("the bundle's ost.db is not a readable database") from exc
    if not _REQUIRED_TABLES <= tables:
        raise ValueError("the bundle's ost.db is not an OST Tracker database")


def _wanted_members(names: list[str]) -> list[str]:
    """``ost.db`` and the files directly under ``covers/``."""
    wanted = []
    for name in names:
        parts = name.replace("\\", "/").split("/")
        if ".." in parts or parts[0] == "" or ":" in parts[0]:
            raise ValueError(f"unsafe member in bundle: {name}")
        if name == "ost.db" or (len(parts) == 2 and parts[0] == "covers" and parts[1]):
            wanted.append(name)
    return wanted


def stage_import(bundle: Path) -> None:
    """Validate a portable zip and stage it under ``<data>/.import``.

    The new files are applied by ``apply_staged_import()`` on next launch.
    Raises ValueError for a bad bundle, leaving nothing staged.
    """
    if not bundle.is_file():
        raise FileNotFoundError("bundle not found")

    base = config.app_support_dir()
    staging, building = base / _STAGING, base / _BUILDING
    shutil.rmtree(staging, ignore_errors=True)
    shutil.rmtree(building, ignore_errors=True)
    try:
        with zipfile.ZipFile(bundle) as zf:
            members = _wanted_members(zf.namelist())
            if "ost.db" not in members:
                raise ValueError("bundle has no ost.db")
            building.mkdir(parents=True)
            zf.extractall(building, members)  # verifies each member's CRC
        _check_database(building / "ost.db")
        (building / _READY).touch()
        os.replace(building, staging)
    except (zipfile.BadZipFile, zlib.error, EOFError, NotImplementedError, RuntimeError) as exc:
        raise ValueError(f"the bundle is not a usable zip file: {exc}") from exc
    finally:
        shutil.rmtree(building, ignore_errors=True)


# --- applying ----------------------------------------------------------------


def _preserve_current(db: Path) -> None:
    """Copy the live database, including rows still in its WAL, to
    ``ost.db.prior``. Afterwards the main file is complete, so its sidecars can
    be removed. Raises if another process is using it."""
    prior = db.with_name("ost.db.prior")
    with tempfile.TemporaryDirectory(prefix=".prior-", dir=db.parent) as folder:
        # SQLite may discard a WAL it cannot use, so keep the bytes as found.
        raw = {s: Path(folder) / f"db{s}" for s in ("", "-wal") if Path(f"{db}{s}").exists()}
        for suffix, copy_path in raw.items():
            shutil.copy2(f"{db}{suffix}", copy_path)
        try:
            _backup_database(db, prior)
        except sqlite3.OperationalError:
            raise  # busy or unwritable: keep the import staged and try next launch
        except sqlite3.DatabaseError:
            # Unreadable: keep every byte, under names SQLite still pairs up.
            for suffix in _DB_SUFFIXES:
                Path(f"{prior}{suffix}").unlink(missing_ok=True)
            for suffix, copy_path in raw.items():
                os.replace(copy_path, f"{prior}{suffix}")


def _backup_database(db: Path, prior: Path) -> None:
    conn = sqlite3.connect(db)
    try:
        if conn.execute("PRAGMA wal_checkpoint(TRUNCATE)").fetchone()[0]:
            raise sqlite3.OperationalError("the database is in use")
        partial = Path(f"{prior}.tmp")
        partial.unlink(missing_ok=True)
        copy = sqlite3.connect(partial)
        try:
            conn.backup(copy)
        finally:
            copy.close()
        for suffix in _DB_SUFFIXES[1:]:
            Path(f"{prior}{suffix}").unlink(missing_ok=True)
        os.replace(partial, prior)
    finally:
        conn.close()


def _rebase_staged_paths(staged_db: Path, covers: Path, names: set[str]) -> None:
    conn = sqlite3.connect(staged_db)
    try:
        with conn:
            rebase_cover_paths(conn, covers, names)
    finally:
        conn.close()


def _move_covers(staged: Path, covers: Path) -> None:
    prior = covers.with_name("covers.prior")
    shutil.rmtree(prior, ignore_errors=True)
    for member in staged.iterdir() if staged.is_dir() else ():
        target = covers / member.name
        if target.is_file():
            prior.mkdir(exist_ok=True)
            shutil.copy2(target, prior / member.name)
        os.replace(member, target)


def apply_staged_import() -> bool:
    """Swap a staged import into place. Called at startup, before the DB
    opens. Returns True if an import was applied."""
    base = config.app_support_dir()
    staging = base / _STAGING
    staged_db = staging / "ost.db"
    if not staged_db.is_file():
        return False
    try:
        if not (staging / _READY).is_file():
            raise ValueError("the import was never finished")
        _check_database(staged_db)
    except ValueError as exc:
        rejected = base / _REJECTED
        shutil.rmtree(rejected, ignore_errors=True)
        os.replace(staging, rejected)
        logger.warning("staged import not applied (%s); moved to %s", exc, rejected)
        return False

    covers = config.covers_dir()
    staged_covers = staging / "covers"
    names = {p.name for p in staged_covers.iterdir()} if staged_covers.is_dir() else set()
    _rebase_staged_paths(staged_db, covers, names)

    db = config.database_path()
    if db.exists():
        _preserve_current(db)
    # A leftover -wal/-shm pair would be replayed onto the new file.
    for suffix in _DB_SUFFIXES[1:]:
        Path(f"{db}{suffix}").unlink(missing_ok=True)
    os.replace(staged_db, db)
    _move_covers(staged_covers, covers)

    shutil.rmtree(staging, ignore_errors=True)
    return True
