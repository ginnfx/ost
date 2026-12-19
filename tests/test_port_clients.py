"""Tests for the ported native clients' shared logic. Everything imported
here lives in clients/linux/ost_tracker_gtk and is deliberately GTK-free so
CI (and the Windows/Mac devs) can run it with plain pytest."""

from __future__ import annotations

import importlib
import sys
import threading
import time
import types
from pathlib import Path
from unittest.mock import MagicMock

import httpx
import pytest

ROOT = Path(__file__).resolve().parent.parent
CLIENT_PKG = ROOT / "clients" / "linux"
sys.path.insert(0, str(CLIENT_PKG))

from ost_tracker_gtk import client as gclient  # noqa: E402
from ost_tracker_gtk import lyrics, models, validation  # noqa: E402


# --- validation rules (mirror of Swift AddOstRules) -----------------------------


def test_cannot_submit_without_roster_submitter():
    assert not validation.can_submit("Song", 999, [1, 2])
    assert validation.can_submit("Song", 2, [1, 2])


def test_title_must_not_be_blank():
    assert not validation.can_submit("   ", 1, [1])


def test_conflict_blocks_submit():
    assert not validation.can_submit("Song", 1, [1], has_history_conflict=True)


def test_history_conflict_matches_title_and_source():
    history = [("Neon Skyline", "KOI-1 OST")]
    assert validation.history_conflict("neon skyline", "KOI-1 OST", history)
    # blank source on either side still counts as the same track
    assert validation.history_conflict("neon skyline", "", [("Neon Skyline", "")])


def test_history_conflict_rejects_different_sources():
    history = [("Neon Skyline", "KOI-1 OST")]
    assert validation.history_conflict("Neon Skyline", "Something Else", history) is None


# --- lyrics parsing (mirror of Swift LyricsService) -----------------------------


def test_parse_lrc_sorted_with_multi_timestamps():
    raw = "[00:12.00]second\n[00:05.00]first\n[00:05.50][00:40.00]echo"
    lines = lyrics.parse_lrc(raw)
    assert [l.text for l in lines] == ["first", "echo", "second", "echo"]
    assert lines[0].time == pytest.approx(5.0)
    assert lines[3].time == pytest.approx(40.0)


def test_plain_lyrics_rejects_credit_sheets_and_short_text():
    credits = "Engineer: a\nProducer: b\nGuitar: c\nMixing: d"
    assert lyrics.clean_plain(credits) is None
    assert lyrics.clean_plain("too short") is None
    assert lyrics.clean_plain("Real song lyric line one\n" * 5) is not None


def test_fetch_prefers_synced_and_rejects_credits(monkeypatch):
    tracks = [
        {"trackName": "Song", "syncedLyrics": "[00:01.00]hey\n[00:02.00]ho\n[00:03.00]let's go\n[00:04.00]now",
         "plainLyrics": "", "artistName": "Artist"},
    ]
    class FakeHttp:
        def get(self, url, **kwargs):
            return httpx.Response(200, json=tracks, request=httpx.Request("GET", url))
    result = lyrics.fetch_for("Song", "Album", client=FakeHttp())
    assert result is not None and result.synced and result.synced[0].text == "hey"
    assert result.plain is None


def test_fetch_falls_back_to_plain_then_ovh(monkeypatch):
    # LRCLIB returns nothing synced but does name an artist; then lyrics.ovh.
    class FakeHttp:
        def __init__(self):
            self._ovh_called = False

        def get(self, url, **kwargs):
            if "lrclib" in url:
                return httpx.Response(200, json=[{"trackName": "Song", "syncedLyrics": "",
                                                  "plainLyrics": None, "artistName": "Artist"}],
                                      request=httpx.Request("GET", url))
            return httpx.Response(200, json={"lyrics": "A full plain lyric body that definitely passes the length gate. " * 3},
                                  request=httpx.Request("GET", url))
    result = lyrics.fetch_for("Song", None, client=FakeHttp())
    assert result is not None and result.plain and result.synced is None


# --- HTTP contract client (params + wire shapes) --------------------------------


class FakeTransport(httpx.BaseTransport):
    """Asserts the requests a page-level action must issue, then answers."""

    def __init__(self, handler):
        self.handler = handler

    def handle_request(self, request: httpx.Request) -> httpx.Response:
        return self.handler(request)


def make_client(handler) -> gclient.Client:
    return gclient.Client(1234, "tok", transport=FakeTransport(handler))


def test_add_ost_posts_expected_body():
    seen = {}

    def handler(request: httpx.Request) -> httpx.Response:
        seen["method"] = request.method
        seen["path"] = request.url.path
        seen["token"] = request.headers.get("X-OST-Token")
        return httpx.Response(201, json={
            "id": 7, "title": "New OST", "source": None, "submitter_id": 3,
            "submitter_name": None, "cover_image_path": None,
            "cover_accent_hex": None, "external_link": None, "created_at": ""})

    client = make_client(handler)
    ost = client.add_ost("New OST", 3)
    assert seen["method"] == "POST" and seen["path"] == "/osts"
    assert seen["token"] == "tok"
    assert isinstance(ost, models.Ost) and ost.id == 7


def test_add_ost_sends_wire_fields():
    seen_fields = {}

    def handler(request: httpx.Request) -> httpx.Response:
        seen_fields["body"] = request.read()
        return httpx.Response(201, json={
            "id": 1, "title": "T", "source": "S", "submitter_id": 2,
            "submitter_name": None, "cover_image_path": None, "cover_accent_hex": None,
            "external_link": None, "created_at": ""})

    client = make_client(handler)
    client.add_ost("T", 2, source="S", external_link="http://x")
    import json as _json
    sent = _json.loads(seen_fields["body"])
    assert sent == {"title": "T", "submitter_id": 2, "source": "S", "external_link": "http://x"}


def test_delete_ost_uses_delete_without_body():
    def handler(request: httpx.Request) -> httpx.Response:
        assert request.method == "DELETE" and request.url.path == "/osts/9"
        return httpx.Response(204)

    make_client(handler).delete_ost(9)


def test_player_controls_and_error_detail():
    calls = []

    def handler(request: httpx.Request) -> httpx.Response:
        calls.append((request.method, request.url.path))
        if request.url.path == "/player/pause":
            return httpx.Response(200, json={"status": "paused"})
        return httpx.Response(404, json={"detail": "nope"})

    client = make_client(handler)
    client.pause()
    assert calls[-1] == ("POST", "/player/pause")
    try:
        client.delete_ost(4)
        raise AssertionError("expected ApiError")
    except gclient.ApiError as exc:
        assert exc.status == 404 and exc.detail == "nope"


# --- GTK modules under a stubbed toolkit ----------------------------------------

_GTK_MODULES = ("app", "attract", "covers", "detail", "pages", "particle",
                "playback", "theme", "visualizer")


class _WidgetMeta(type):
    def __getattr__(cls, name):
        return MagicMock()


class _Widget(metaclass=_WidgetMeta):
    def __init__(self, *args, **kwargs):
        pass

    def __getattr__(self, name):
        return MagicMock()


class _Namespace:
    """Capitalised names are subclassable widget classes, the rest are mocks."""

    def __init__(self):
        self._cache = {}

    def __getattr__(self, name):
        if name not in self._cache:
            self._cache[name] = (_WidgetMeta(name, (_Widget,), {})
                                 if name[:1].isupper() else MagicMock())
        return self._cache[name]


@pytest.fixture()
def gtk(monkeypatch):
    """Import ost_tracker_gtk modules without PyGObject; ``Gst`` is one mock."""
    repository = types.ModuleType("gi.repository")
    for name in ("Gtk", "GLib", "GdkPixbuf", "Gdk", "Graphene"):
        setattr(repository, name, _Namespace())
    repository.Gst = MagicMock()
    fake_gi = types.ModuleType("gi")
    fake_gi.require_version = lambda *args: None
    fake_gi.repository = repository
    monkeypatch.setitem(sys.modules, "gi", fake_gi)
    monkeypatch.setitem(sys.modules, "gi.repository", repository)
    package = importlib.import_module("ost_tracker_gtk")

    def forget():
        for name in _GTK_MODULES:
            sys.modules.pop(f"ost_tracker_gtk.{name}", None)
            package.__dict__.pop(name, None)

    forget()
    yield types.SimpleNamespace(
        load=lambda name: importlib.import_module(f"ost_tracker_gtk.{name}"),
        Gst=repository.Gst)
    forget()


# --- contract against the real backend (P7) -------------------------------------


@pytest.fixture()
def live_client(fresh_db):
    """The Linux client wired to the real FastAPI app over an in-process transport."""
    from fastapi.testclient import TestClient

    from backend import api
    from ost_tracker.db import history_repo, migrations, notes_repo, ost_repo, people_repo, rating_repo

    migrations.run_pending()
    person = people_repo.add_person("Ana")
    ost = ost_repo.add_ost("Song", submitter_id=person.id)
    rating_repo.upsert_rating(ost, person.id, 8.0)
    notes_repo.add_note("Idea", "later", "Album", "Band", "http://example.invalid")
    history_repo.import_competition_history(
        "round-1", "Round 1", [{"title": "Old Song", "source": "Old", "rank": 1, "mean_score": 9.0}])
    transport = TestClient(api.app)._transport
    client = gclient.Client(1, api.TOKEN, transport=transport)
    yield client
    client.close()


def test_client_reads_current_backend_shapes(live_client):
    assert live_client.get_people()[0].instagram_aliases == []
    assert live_client.get_notes()[0].artist == "Band"
    imported = next(h for h in live_client.get_history() if h.title == "Old Song")
    assert imported.batch_label == "Round 1"
    for board in (live_client.get_elimination(), live_client.put_threshold(4)):
        assert board.slices[0].label
        assert board.slices[0].tallies[0].name == "Ana"
        assert all(s.name for s in board.survivors)


def test_client_ignores_wire_fields_it_does_not_know():
    def handler(request):
        return httpx.Response(200, json=[{"id": 1, "name": "A", "added_later": True}])

    assert make_client(handler).get_people()[0].name == "A"


@pytest.mark.parametrize("page", ["PeoplePage", "StatsPage", "BatchesPage", "SlicesPage",
                                  "RevealPage", "HistoryPage", "NotesPage", "SettingsPage"])
def test_linux_page_refresh_succeeds(gtk, live_client, page):
    screen = MagicMock()
    screen.app.client = live_client
    screen.app.port = 1

    getattr(gtk.load("pages"), page).refresh(screen)

    if page == "SettingsPage":
        assert "Sidecar port" in screen._info.set_text.call_args.args[0]
        return
    screen._fill_list.assert_called_once()  # skipped when refresh hits its except branch
    if page == "StatsPage":
        assert "Song" in screen._fill_list.call_args.args[1][0]


def test_add_ost_page_loads_history_for_the_duplicate_hint(gtk, live_client):
    screen = MagicMock()
    screen.app.client = live_client

    gtk.load("pages").AddOstPage.refresh(screen)

    assert "Old Song" in [h.title for h in screen._history]


def test_roster_reload_keeps_the_submitter_filter_model(gtk, live_client):
    screen = MagicMock()
    screen.app.client = live_client
    screen._filter_names = []
    roster = gtk.load("pages").RosterPage

    roster.refresh(screen)
    roster.refresh(screen)

    assert screen._filter.set_model.call_count == 1


# --- playback follows the sidecar state (P8) ------------------------------------


def _playback_app(gtk):
    app_module = gtk.load("app")
    app = app_module.OstApp.__new__(app_module.OstApp)
    app.playback = app_module.Playback()
    app.playing = False
    app._bar_play, app._bar_status, app._bar_title = MagicMock(), MagicMock(), MagicMock()
    playbin = MagicMock()
    gtk.Gst.ElementFactory.make.side_effect = lambda kind: playbin if kind == "playbin" else None
    return app, playbin


def _state(status, url=None):
    return {"status": status, "ost_id": 1, "stream_url": url, "watch_url": None, "position": 0}


def test_playing_event_starts_the_stream_once(gtk):
    app, playbin = _playback_app(gtk)

    app._apply_playback_state(_state("playing", "http://127.0.0.1:1/a"))
    app._apply_playback_state(_state("playing", "http://127.0.0.1:1/a"))  # seek echo

    uri_calls = [c for c in playbin.set_property.call_args_list if c.args[0] == "uri"]
    assert [c.args[1] for c in uri_calls] == ["http://127.0.0.1:1/a"]


def test_pause_and_new_resolution_reach_the_local_sink(gtk):
    app, playbin = _playback_app(gtk)
    app._apply_playback_state(_state("playing", "u"))

    app._apply_playback_state(_state("paused", "u"))
    playbin.set_state.assert_called_with(gtk.Gst.State.PAUSED)
    app._apply_playback_state(_state("resolving"))
    playbin.set_state.assert_called_with(gtk.Gst.State.NULL)
    assert app.playback.stream_url is None


def test_browser_fallback_skips_paused_and_replaced_streams(gtk, monkeypatch):
    module = gtk.load("playback")
    opened = []
    monkeypatch.setattr(module.webbrowser, "open", opened.append)
    player = module.Playback()
    gtk.Gst.ElementFactory.make.side_effect = lambda kind: MagicMock() if kind == "playbin" else None

    player.play("a", "watch-a")
    first = player._bin
    player.pause()
    player._fallback("watch-a", first)
    player.play("b", "watch-b")
    player._fallback("watch-a", first)
    assert opened == []

    player._fallback("watch-b", player._bin)
    assert opened == ["watch-b"]


# --- sidecar pipes and handshake (P9) -------------------------------------------


def _fake_sidecar(tmp_path, body):
    from ost_tracker_gtk.sidecar import Sidecar, SidecarConfig

    script = tmp_path / "fake_sidecar.py"
    script.write_text("import os, sys, time\n" + body)
    return Sidecar(SidecarConfig(sys.executable, str(script), str(tmp_path)))


def test_sidecar_output_is_drained_after_the_handshake(tmp_path):
    done = tmp_path / "done"
    sidecar = _fake_sidecar(tmp_path, (
        "print('OSTTRACKER_READY port=5 token=t', flush=True)\n"
        "for _ in range(512):\n"
        "    sys.stdout.write('o' * 1024 + '\\n'); sys.stderr.write('e' * 1024 + '\\n')\n"
        "sys.stdout.flush(); sys.stderr.flush()\n"
        f"open({str(done)!r}, 'w').close()\n"
        "time.sleep(30)\n"))
    try:
        assert sidecar.start(timeout=10) == (5, "t")
        deadline = time.monotonic() + 5
        while not done.exists() and time.monotonic() < deadline:
            time.sleep(0.05)
        assert done.exists(), "sidecar blocked on a full pipe"
    finally:
        sidecar.stop()


def test_silent_sidecar_times_out_and_is_killed(tmp_path):
    sidecar = _fake_sidecar(tmp_path, "time.sleep(30)\n")
    outcome = []

    def start():
        try:
            sidecar.start(timeout=1)
        except Exception as exc:
            outcome.append(exc)

    thread = threading.Thread(target=start, daemon=True)
    thread.start()
    thread.join(8)
    hung = thread.is_alive()
    process = sidecar._proc
    sidecar.stop()
    assert not hung and isinstance(outcome[0], TimeoutError)
    assert process is None or process.poll() is not None


def test_sidecar_that_exits_early_reports_it(tmp_path):
    sidecar = _fake_sidecar(tmp_path, "sys.exit(3)\n")
    with pytest.raises(RuntimeError, match="code 3"):
        sidecar.start(timeout=10)


# --- Windows uninstaller (X5) ---------------------------------------------------


def test_uninstall_list_removes_only_shipped_files(tmp_path):
    sys.path.insert(0, str(ROOT / "clients" / "windows" / "packaging"))
    from uninstall_list import uninstall_script

    app = tmp_path / "app"
    (app / "backend").mkdir(parents=True)
    (app / "backend" / "api.py").write_text("")
    (app / "OSTTracker.exe").write_text("")
    (app / "cost$.dll").write_text("")

    lines = uninstall_script(app).splitlines()

    assert 'Delete "$INSTDIR\\backend\\api.py"' in lines
    assert 'Delete "$INSTDIR\\cost$$.dll"' in lines
    assert lines.index('RMDir /r "$INSTDIR\\backend\\__pycache__"') < lines.index('RMDir "$INSTDIR\\backend"')
    assert [l for l in lines if l.startswith("RMDir /r") and "__pycache__" not in l] == []
    installer = (ROOT / "clients" / "windows" / "packaging" / "installer.nsi").read_text()
    assert 'RMDir /r "$INSTDIR"' not in installer


def test_uninstall_list_refuses_an_empty_build(tmp_path):
    sys.path.insert(0, str(ROOT / "clients" / "windows" / "packaging"))
    from uninstall_list import uninstall_script

    with pytest.raises(ValueError):
        uninstall_script(tmp_path)
