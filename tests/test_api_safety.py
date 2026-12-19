"""Sync cannot wipe or mis-attach data (P10, P2/P3), playback and cover races
(P11-P14), cover URL fetching (P15) and LAN access limits (S15)."""

from __future__ import annotations

import io
import json
import threading
import time

import httpx
import pytest
from fastapi.testclient import TestClient
from PIL import Image

from ost_tracker.db import ost_repo, people_repo, rating_repo, rounds_repo
from ost_tracker.services import coverart, link_resolver, safe_fetch
from ost_tracker.services.playback import ResolvedStream

TABLES = ("people", "osts", "ratings", "notes", "ost_history", "app_settings", "retired_rounds")
WAIT_SECONDS = 5


@pytest.fixture()
def api(fresh_db, monkeypatch):
    from backend import api as module

    monkeypatch.setattr(module.playback_cache, "cache_audio", lambda *a, **k: None)
    module._set_player(module.PlaybackState(status="idle"))
    return module


@pytest.fixture()
def client(api):
    return TestClient(api.app, headers={"X-OST-Token": api.TOKEN}, raise_server_exceptions=False)


def _wait_for(predicate) -> None:
    deadline = time.monotonic() + WAIT_SECONDS
    while not predicate():
        assert time.monotonic() < deadline, "condition never became true"
        time.sleep(0.01)


def _png() -> bytes:
    buffer = io.BytesIO()
    Image.new("RGB", (16, 16), (200, 40, 40)).save(buffer, format="PNG")
    return buffer.getvalue()


# --- P10 / sync ---------------------------------------------------------------


def _empty_snapshot() -> dict:
    return {"version": 1, "tables": {name: [] for name in TABLES}}


def test_all_empty_snapshot_does_not_wipe_a_library(client):
    person = people_repo.add_person("Keep")
    ost_repo.add_ost("Song", submitter_id=person.id)

    response = client.put("/sync/state", json=_empty_snapshot())

    assert response.status_code == 409
    assert people_repo.count_people() == 1 and ost_repo.count_osts() == 1


def test_snapshot_with_only_settings_is_still_empty(client):
    people_repo.add_person("Keep")
    snapshot = _empty_snapshot()
    snapshot["tables"]["app_settings"] = [{"key": "batch_count", "value": "3"}]

    assert client.put("/sync/state", json=snapshot).status_code == 409


def test_empty_snapshot_can_be_forced(client):
    people_repo.add_person("Gone")

    assert client.put("/sync/state?allow_empty=true", json=_empty_snapshot()).status_code == 200
    assert people_repo.count_people() == 0


def test_empty_snapshot_onto_an_empty_library_is_fine(client):
    assert client.put("/sync/state", json=_empty_snapshot()).status_code == 200


def test_synced_ost_reusing_an_id_does_not_take_the_retired_art(client):
    ost_id = ost_repo.add_ost("Old Song")
    path = coverart.cover_path_for(ost_id)
    path.write_bytes(b"OLD-ART")
    ost_repo.set_cover(ost_id, str(path), "#111111")
    rounds_repo.retire_round()
    snapshot = client.get("/sync/state").json()
    snapshot["tables"]["osts"] = [
        {"id": ost_id, "title": "Different Song", "created_at": "2030-01-01T00:00:00Z"}
    ]

    assert client.put("/sync/state", json=snapshot).status_code == 200

    assert ost_repo.get_ost(ost_id).cover_image_path is None
    payload = json.loads(rounds_repo.get_round_archive(1)["payload_json"])
    assert payload["osts"][0]["cover_image_path"] == str(path)


def test_renamed_ost_keeps_its_cover_through_sync(client):
    ost_id = ost_repo.add_ost("Song")
    path = coverart.cover_path_for(ost_id)
    path.write_bytes(b"ART")
    ost_repo.set_cover(ost_id, str(path), "#111111")
    snapshot = client.get("/sync/state").json()
    snapshot["tables"]["osts"][0]["title"] = "Renamed on the phone"

    client.put("/sync/state", json=snapshot)

    assert ost_repo.get_ost(ost_id).cover_image_path == str(path)


def test_sync_reserves_ids_that_arrive_inside_retired_payloads(client):
    ost_id = ost_repo.add_ost("Song")
    rounds_repo.retire_round()
    snapshot = client.get("/sync/state").json()
    payload = json.loads(snapshot["tables"]["retired_rounds"][0]["payload"])
    payload["osts"][0]["id"] = 400
    snapshot["tables"]["retired_rounds"][0]["payload"] = json.dumps(payload)

    client.put("/sync/state", json=snapshot)
    rounds_repo.start_round("Next")

    assert ost_repo.add_ost("Another") > max(400, ost_id)


def test_sync_keeps_archived_names_an_older_copy_lacks(client):
    alice = people_repo.add_person("Alice")
    ost_id = ost_repo.add_ost("Song", submitter_id=alice.id)
    round_id = rounds_repo.retire_round()["id"]
    snapshot = client.get("/sync/state").json()
    payload = json.loads(snapshot["tables"]["retired_rounds"][0]["payload"])
    payload.pop("people")
    snapshot["tables"]["retired_rounds"][0]["payload"] = json.dumps(payload)
    snapshot["tables"]["people"] = []
    snapshot["tables"]["notes"] = [{"id": 1, "title": "n", "note": "", "created_at": "2026-01-01T00:00:00Z"}]

    assert client.put("/sync/state", json=snapshot).status_code == 200
    rounds_repo.restore_round(round_id)

    assert [r.rater_name for r in rating_repo.ratings_for_ost(ost_id)] == ["Alice"]


# --- P11 late resolution --------------------------------------------------------


@pytest.fixture()
def gates(api, monkeypatch):
    """Resolution that only finishes when the test opens the title's gate."""
    events: dict[str, threading.Event] = {}
    finished: list[str] = []

    def slow(title, *_):
        events.setdefault(title, threading.Event()).wait(WAIT_SECONDS)
        return link_resolver.Resolution(f"https://media.invalid/{title}", {}, f"w/{title}", None)

    original = api._resolve_worker

    def tracked(ost, play, *args):
        original(ost, play, *args)
        finished.append(ost.title)

    monkeypatch.setattr(api, "resolve_playback", slow)
    monkeypatch.setattr(api, "_resolve_worker", tracked)

    def release(title):
        events.setdefault(title, threading.Event()).set()
        _wait_for(lambda: title in finished)

    return release


def test_an_older_resolution_does_not_replace_a_newer_play(api, client, gates):
    first, second = ost_repo.add_ost("SlowA"), ost_repo.add_ost("FastB")
    client.post("/player/play", json={"ost_id": first})
    client.post("/player/play", json={"ost_id": second})

    gates("FastB")
    gates("SlowA")

    assert (api._player.ost_id, api._player.status) == (second, "playing")


def test_stop_is_not_undone_by_a_late_resolution(api, client, gates):
    ost_id = ost_repo.add_ost("SlowA")
    client.post("/player/play", json={"ost_id": ost_id})
    client.post("/player/stop")

    gates("SlowA")

    assert (api._player.status, api._player.ost_id) == ("idle", None)


def test_pause_while_resolving_stays_paused_with_the_stream(api, client, gates):
    ost_id = ost_repo.add_ost("SlowA")
    client.post("/player/play", json={"ost_id": ost_id})
    client.post("/player/pause")

    gates("SlowA")

    assert api._player.status == "paused"
    assert api._player.stream_url


# --- P12 corrected link -----------------------------------------------------------

WRONG = "https://www.youtube.com/watch?v=WRONGvideo1"
RIGHT = "https://www.youtube.com/watch?v=RIGHTvideo1"


@pytest.fixture()
def fake_streams(monkeypatch):
    monkeypatch.setattr(link_resolver, "resolve_stream",
                        lambda url: ResolvedStream(f"https://media.invalid/{url[-11:]}", {}))


def test_correcting_the_link_changes_what_plays(api, client, fake_streams):
    ost_id = ost_repo.add_ost("Song", external_link=WRONG)
    api._resolve_worker(ost_repo.get_ost(ost_id), True)
    client.patch(f"/osts/{ost_id}", json={"external_link": RIGHT})

    api._resolve_worker(ost_repo.get_ost(ost_id), True)

    assert api._player.watch_url == RIGHT


def test_editing_the_title_forgets_the_searched_page(client):
    ost_id = ost_repo.add_ost("Sogn")
    ost_repo.set_playback_watch_url(ost_id, WRONG)

    client.patch(f"/osts/{ost_id}", json={"title": "Song"})

    assert ost_repo.get_playback_watch_url(ost_id) is None


def test_the_users_link_wins_over_a_stale_cached_page(fresh_db, fake_streams):
    result = link_resolver.resolve_playback("Song", None, RIGHT, cached_watch_url=WRONG)

    assert result.watch_url == RIGHT


def test_a_cached_page_that_is_not_youtube_is_never_fetched(monkeypatch):
    seen: list[str] = []
    monkeypatch.setattr(link_resolver, "resolve_stream", lambda url: seen.append(url))
    monkeypatch.setattr(link_resolver, "_parallel_search", lambda *a: None)

    link_resolver.resolve_playback("Song", None, None, cached_watch_url="http://192.168.1.1/admin")

    assert seen == []


def test_an_edit_during_resolution_is_not_recached(api, client, monkeypatch):
    ost_id = ost_repo.add_ost("Song", external_link=WRONG)
    stale = ost_repo.get_ost(ost_id)

    def resolve(*_):
        client.patch(f"/osts/{ost_id}", json={"external_link": RIGHT})
        return link_resolver.Resolution("https://media.invalid/x", {}, WRONG, None)

    monkeypatch.setattr(api, "resolve_playback", resolve)
    api._resolve_worker(stale, False)

    assert ost_repo.get_playback_watch_url(ost_id) is None


# --- P13 leaderboard broadcast ------------------------------------------------------


def test_a_change_made_during_recompute_is_still_broadcast(api, client, monkeypatch):
    person = people_repo.add_person("A")
    ost_id = ost_repo.add_ost("Song", submitter_id=person.id)
    time.sleep(0.4)  # let earlier broadcasters drain
    sent: list[list] = []
    computing, release = threading.Event(), threading.Event()
    real = ost_repo.list_osts_with_stats

    def slow_stats():
        result = real()
        computing.set()
        release.wait(WAIT_SECONDS)
        return result

    monkeypatch.setattr(api.hub, "broadcast",
                        lambda kind, payload: sent.append(payload) if kind == "leaderboardResorted" else None)
    monkeypatch.setattr(api.ost_repo, "list_osts_with_stats", slow_stats)

    client.put("/ratings", json={"ost_id": ost_id, "rater_id": person.id, "score": 1})
    assert computing.wait(WAIT_SECONDS)
    client.put("/ratings", json={"ost_id": ost_id, "rater_id": person.id, "score": 2})
    release.set()

    _wait_for(lambda: sent and sent[-1][0]["average"] == 2)


# --- P14 manual cover ----------------------------------------------------------------


def _fake_result(dest, data: bytes, accent: str):
    dest.write_bytes(data)
    return coverart.CoverResult(dest, coverart.CoverSource.ITUNES, accent)


@pytest.mark.parametrize("finish_auto_first", [False, True])
def test_the_manual_pick_wins_over_the_automatic_fetch(api, client, monkeypatch, finish_auto_first):
    release, done = threading.Event(), threading.Event()
    original = api._cover_worker

    def auto(ost_id, title, source=None, dest=None):
        release.wait(WAIT_SECONDS)
        return _fake_result(dest or coverart.cover_path_for(ost_id), b"AUTO", "#000000")

    def manual(ost_id, url, dest=None):
        return _fake_result(dest or coverart.cover_path_for(ost_id), b"MANUAL", "#ffffff")

    def worker(*args):
        original(*args)
        done.set()

    monkeypatch.setattr(api.coverart, "fetch_cover", auto)
    monkeypatch.setattr(api.coverart, "import_cover_from_url", manual)
    monkeypatch.setattr(api, "_cover_worker", worker)
    ost_id = client.post("/osts", json={"title": "Cov"}).json()["id"]

    if finish_auto_first:
        release.set()
        assert done.wait(WAIT_SECONDS)
    client.post(f"/osts/{ost_id}/cover", json={"image_url": "https://example.com/a.jpg"})
    release.set()
    assert done.wait(WAIT_SECONDS)

    ost = ost_repo.get_ost(ost_id)
    assert open(ost.cover_image_path, "rb").read() == b"MANUAL"
    assert ost.cover_accent_hex == "#ffffff"
    leftovers = sorted(p.name for p in coverart.cover_path_for(ost_id).parent.iterdir())
    assert leftovers == [f"cover_{ost_id}.jpg"]


# --- P15 cover URL fetching ------------------------------------------------------------


def _mock(handler) -> httpx.Client:
    return httpx.Client(transport=httpx.MockTransport(handler))


def _serve_png(seen: list):
    def handler(request: httpx.Request) -> httpx.Response:
        seen.append(request)
        return httpx.Response(200, content=_png())

    return handler


@pytest.mark.parametrize("url", [
    "http://127.0.0.1:8000/secret.png",
    "http://[::1]/secret.png",
    "http://192.168.1.1/secret.png",
    "http://10.0.0.5/secret.png",
    "http://169.254.169.254/latest/meta-data",
    "http://100.64.0.1/x.png",
    "http://[::ffff:127.0.0.1]/x.png",
    "http://0.0.0.0/x.png",
    "file:///etc/passwd",
    "ftp://example.com/x.png",
])
def test_cover_url_cannot_reach_private_addresses(fresh_db, url):
    seen: list = []
    with _mock(_serve_png(seen)) as client:
        result = coverart.import_cover_from_url(1, url, client=client)

    assert not result.found and seen == []


def test_cover_host_resolving_to_loopback_is_refused(fresh_db, monkeypatch):
    monkeypatch.setattr(safe_fetch, "_resolve_addresses", lambda host, port: ["93.184.216.34", "127.0.0.1"])
    seen: list = []
    with _mock(_serve_png(seen)) as client:
        assert not coverart.import_cover_from_url(1, "http://rebind.test/x.png", client=client).found

    assert seen == []


def test_cover_redirect_to_loopback_is_refused(fresh_db, monkeypatch):
    monkeypatch.setattr(safe_fetch, "_resolve_addresses",
                        lambda host, port: ["127.0.0.1"] if host == "127.0.0.1" else ["93.184.216.34"])
    seen: list = []

    def handler(request):
        seen.append(request)
        return httpx.Response(302, headers={"location": "http://127.0.0.1/x.png"})

    with _mock(handler) as client:
        assert not coverart.import_cover_from_url(1, "http://public.test/x.png", client=client).found

    assert len(seen) == 1


def test_public_cover_url_connects_to_the_checked_address(fresh_db, monkeypatch):
    """Connecting to the vetted IP closes the DNS-rebinding window."""
    monkeypatch.setattr(safe_fetch, "_resolve_addresses", lambda host, port: ["93.184.216.34"])
    seen: list = []
    with _mock(_serve_png(seen)) as client:
        assert coverart.import_cover_from_url(1, "https://public.test/x.png", client=client).found

    assert seen[0].url.host == "93.184.216.34"
    assert seen[0].headers["host"] == "public.test"
    assert seen[0].extensions["sni_hostname"] == "public.test"


def test_oversized_cover_is_refused(fresh_db, monkeypatch):
    monkeypatch.setattr(safe_fetch, "_resolve_addresses", lambda host, port: ["93.184.216.34"])
    monkeypatch.setattr(coverart, "MAX_COVER_BYTES", 32)
    with _mock(_serve_png([])) as client:
        assert not coverart.import_cover_from_url(1, "https://public.test/x.png", client=client).found


# --- S15 LAN access -----------------------------------------------------------------------


def _from(api, address: str) -> TestClient:
    return TestClient(api.app, headers={"X-OST-Token": api.TOKEN},
                      client=(address, 50000), raise_server_exceptions=False)


def test_lan_clients_can_read_and_control_playback_only(api, monkeypatch):
    monkeypatch.setattr(api, "LAN_ENABLED", True)
    person = people_repo.add_person("A")
    phone = _from(api, "192.168.1.20")

    assert phone.get("/health").status_code == 200
    assert phone.get("/sync/state").status_code == 200
    assert phone.post("/player/stop").status_code == 200
    assert phone.put("/sync/state", json=_empty_snapshot()).status_code == 403
    assert phone.delete(f"/people/{person.id}").status_code == 403
    assert phone.get("/export/portable").status_code == 403
    assert phone.post("/import/portable", files={"bundle": ("a.zip", b"x")}).status_code == 403
    assert people_repo.count_people() == 1


def test_the_mac_itself_keeps_full_access(api, monkeypatch):
    monkeypatch.setattr(api, "LAN_ENABLED", True)

    assert _from(api, "127.0.0.1").post("/people", json={"name": "A"}).status_code == 201


def test_a_crafted_host_header_does_not_skip_the_token(api):
    anonymous = TestClient(api.app)

    response = anonymous.get("/sync/state", headers={"Host": "x/player/audio/?"})

    assert response.status_code == 401
