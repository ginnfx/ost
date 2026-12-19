"""A demo ranking stays visible in History but does not count."""

from __future__ import annotations

import pytest
from fastapi.testclient import TestClient

from ost_tracker.db import history_repo, migrations, ost_repo, rounds_repo, settings_repo

KEY = "demo_batch:"


@pytest.fixture()
def client(fresh_db):
    from backend import api

    with_token = TestClient(api.app, raise_server_exceptions=False)
    with_token.headers["X-OST-Token"] = api.TOKEN
    return with_token


def _mark(client, label: str, demo: bool = True):
    return client.patch("/history/demo", json={"label": label, "demo": demo})


def _demo_flags(client) -> dict[str, bool]:
    return {e["title"]: e["demo"] for e in client.get("/history").json()}


def test_marking_and_unmarking_a_ranking(client):
    history_repo.add_entry("Song", batch_label="Trial")
    history_repo.add_entry("Other", batch_label="Real")

    response = _mark(client, "  Trial ")

    assert response.status_code == 200, response.text
    assert response.json() == {"label": "Trial", "demo": True}
    assert settings_repo.get_setting(KEY + "Trial") == "1"
    assert _demo_flags(client) == {"Song": True, "Other": False}

    assert _mark(client, "Trial", False).status_code == 200
    assert settings_repo.get_setting(KEY + "Trial") is None
    assert _demo_flags(client) == {"Song": False, "Other": False}


def test_only_known_rankings_can_be_marked(client):
    assert _mark(client, "Nope").status_code == 400
    assert _mark(client, "   ").status_code == 400
    assert _mark(client, "Nope", False).status_code == 200


def test_the_active_ranking_can_be_marked_before_it_has_osts(client):
    rounds_repo.start_round("Practice")

    assert _mark(client, "Practice").status_code == 200
    ost_repo.add_ost("Song")

    assert _demo_flags(client) == {"Song": True}


def test_demo_entries_do_not_block_a_track(client):
    history_repo.add_entry("Song", "Game", batch_label="Trial")
    _mark(client, "Trial")

    assert client.get("/history/matches", params={"title": "Song"}).json() == []
    ost_repo.add_ost("Song", source="Game")

    _mark(client, "Trial", False)
    assert len(history_repo.find_matches("Song")) == 2


def test_editing_and_deleting_still_follow_a_demo_rounds_history(client):
    rounds_repo.start_round("Practice")
    _mark(client, "Practice")
    ost_id = ost_repo.add_ost("Song")

    ost_repo.update_ost(ost_id, title="Renamed", source=None, submitter_id=None, external_link=None)
    assert [e.title for e in history_repo.list_history()] == ["Renamed"]

    ost_repo.delete_ost(ost_id)
    assert history_repo.list_history() == []


def test_competition_import_ignores_demo_entries(client):
    history_repo.add_entry("Song", batch_label="Trial")
    _mark(client, "Trial")

    result = history_repo.import_competition_history("id-1", "Cup", [{"title": "Song"}])

    assert result == {"imported": True, "added": 1}


def test_roster_backfill_ignores_demo_entries(client):
    history_repo.add_entry("Song", batch_label="Trial")
    _mark(client, "Trial")
    client_db = history_repo.get_db()
    client_db.execute("INSERT INTO osts (id, title) VALUES (1, 'Song')")

    assert migrations.backfill_history_from_current_osts() == 1
    assert migrations.backfill_history_from_current_osts() == 0


def test_renaming_a_ranking_moves_the_mark(client):
    history_repo.add_entry("Song", batch_label="Trial")
    _mark(client, "Trial")

    body = {"old_label": "Trial", "new_label": "Dry Run"}
    assert client.patch("/history/label", json=body).status_code == 200

    assert settings_repo.get_setting(KEY + "Trial") is None
    assert settings_repo.get_setting(KEY + "Dry Run") == "1"


def test_renaming_onto_a_leftover_mark_does_not_inherit_it(client):
    settings_repo.set_setting(KEY + "Old Name", "1")
    history_repo.add_entry("Song", batch_label="Real")

    rounds_repo.rename_history_label("Real", "Old Name")

    assert settings_repo.get_setting(KEY + "Old Name") is None


def test_a_new_ranking_does_not_inherit_a_leftover_mark(client):
    settings_repo.set_setting(KEY + "Season 9", "1")

    rounds_repo.start_round("Season 9")

    assert settings_repo.get_setting(KEY + "Season 9") is None


def test_the_mark_follows_an_unnamed_round_through_retire_and_restore(client):
    ost_repo.add_ost("Song")
    _mark(client, "Current Ranking")

    round_id = rounds_repo.retire_round()["id"]
    [entry] = history_repo.list_history()
    assert entry.batch_label.startswith("Retired ") and entry.demo
    assert settings_repo.get_setting(KEY + "Current Ranking") is None

    rounds_repo.restore_round(round_id)
    [entry] = history_repo.list_history()
    assert entry.batch_label == "Current Ranking" and entry.demo
    assert settings_repo.get_setting(KEY + "Current Ranking") == "1"


def test_the_sync_snapshot_carries_the_mark(client):
    history_repo.add_entry("Song", batch_label="Trial")
    _mark(client, "Trial")
    snapshot = client.get("/sync/state").json()
    assert {"key": KEY + "Trial", "value": "1"} in snapshot["tables"]["app_settings"]

    _mark(client, "Trial", False)
    assert client.put("/sync/state", json=snapshot).status_code == 200

    assert _demo_flags(client) == {"Song": True}


def test_an_unnamed_empty_round_can_be_marked(client):
    assert _mark(client, "Current Ranking").status_code == 200
