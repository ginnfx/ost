"""Ids are never handed out twice (P2), deleted people do not break or hijack a
retired round (P3), and Collector import works over existing scores (P6)."""

from __future__ import annotations

import json
import sqlite3
import uuid

from fastapi.testclient import TestClient

from ost_tracker.db import connection, ost_repo, people_repo, rating_repo, rounds_repo
from ost_tracker.services import coverart


def _client():
    from backend import api

    return TestClient(api.app, raise_server_exceptions=False), {"X-OST-Token": api.TOKEN}


def _cover(ost_id: int, data: bytes) -> str:
    path = coverart.cover_path_for(ost_id)
    path.write_bytes(data)
    ost_repo.set_cover(ost_id, str(path), "#111111")
    return str(path)


def _reopen() -> None:
    connection.get_db().close()
    connection.set_db(None)
    connection.get_db()


def _archive_payload(round_id: int) -> dict:
    return json.loads(rounds_repo.get_round_archive(round_id)["payload_json"])


def test_ost_ids_are_not_reused_after_retiring(fresh_db):
    old = ost_repo.add_ost("Old Song")
    rounds_repo.retire_round()
    rounds_repo.start_round("Season 2")

    assert ost_repo.add_ost("New Song") > old


def test_person_ids_are_not_reused_after_deleting(fresh_db):
    bob = people_repo.add_person("Bob")
    people_repo.delete_person(bob.id)

    assert people_repo.add_person("Carol").id > bob.id


def test_ids_known_only_to_a_retired_payload_are_reserved_on_open(fresh_db):
    """An existing database: the id high-water mark has to be rebuilt."""
    payload = {
        "osts": [{"id": 50, "title": "Old", "submitter_id": 9}],
        "ratings": [{"id": 1, "ost_id": 50, "rater_id": 12, "score": 4}],
        "settings": [], "changed_history": [], "created_history": [],
    }
    fresh_db.close()
    connection.set_db(None)
    raw = sqlite3.connect(fresh_db.path)
    raw.executescript("DROP TRIGGER IF EXISTS osts_id_floor;"
                      "DROP TRIGGER IF EXISTS people_id_floor;"
                      "DROP TABLE IF EXISTS id_floors;")
    raw.execute("INSERT INTO retired_rounds (ost_count, payload) VALUES (1, ?)", (json.dumps(payload),))
    raw.commit()
    raw.close()

    assert people_repo.add_person("New").id == 13
    rounds_repo.start_round("Next")
    assert ost_repo.add_ost("New Song") == 51


def test_new_cover_never_overwrites_a_retired_rounds_art(fresh_db):
    """Databases from before the fix already have live ids that collide."""
    ost_id = ost_repo.add_ost("Old Song")
    old_path = _cover(ost_id, b"OLD-ART")
    rounds_repo.retire_round()
    fresh_db.execute(
        "INSERT INTO osts (id, title) VALUES (?, 'Colliding Song')", (ost_id,)
    )

    new_path = _cover(ost_id, b"NEW-ART")

    assert new_path != old_path
    assert open(old_path, "rb").read() == b"OLD-ART"
    client, headers = _client()
    assert client.get(f"/covers/{ost_id}", headers=headers).content == b"NEW-ART"


def test_replacing_a_live_cover_reuses_its_file(fresh_db):
    ost_id = ost_repo.add_ost("Song")

    assert _cover(ost_id, b"ONE") == _cover(ost_id, b"TWO")


def _round_with_two_people():
    alice = people_repo.add_person("Alice")
    bob = people_repo.add_person("Bob")
    ost_id = ost_repo.add_ost("Song", submitter_id=alice.id)
    rating_repo.upsert_rating(ost_id, bob.id, 3)
    return alice, bob, ost_id, rounds_repo.retire_round()["id"]


def _scores(ost_id: int) -> dict[str, float]:
    return {r.rater_name: r.score for r in rating_repo.ratings_for_ost(ost_id)}


def test_round_restores_after_a_person_was_deleted(fresh_db):
    alice, bob, ost_id, round_id = _round_with_two_people()
    client, headers = _client()
    assert client.delete(f"/people/{alice.id}", headers=headers).status_code == 204
    assert client.delete(f"/people/{bob.id}", headers=headers).status_code == 204

    assert client.post(f"/rounds/{round_id}/restore", headers=headers).status_code == 200

    assert _scores(ost_id) == {"Alice": 10, "Bob": 3}
    assert ost_repo.get_ost(ost_id).submitter_name == "Alice"


def test_restored_scores_follow_the_name_when_the_person_was_re_added(fresh_db):
    _, bob, ost_id, round_id = _round_with_two_people()
    people_repo.delete_person(bob.id)
    people_repo.add_person("Carol")
    people_repo.add_person("Bob")

    rounds_repo.restore_round(round_id)

    assert _scores(ost_id) == {"Alice": 10, "Bob": 3}


def test_archive_without_names_is_backfilled_before_a_delete(fresh_db):
    """Archives written by the old code have no 'people' list."""
    alice, bob, ost_id, round_id = _round_with_two_people()
    payload = _archive_payload(round_id)
    payload.pop("people")
    fresh_db.execute("UPDATE retired_rounds SET payload = ?", (json.dumps(payload),))

    people_repo.delete_person(bob.id)
    rounds_repo.restore_round(round_id)

    assert _scores(ost_id) == {"Alice": 10, "Bob": 3}


def test_old_archive_whose_person_id_was_already_reused(fresh_db):
    """Old bug: Alice was deleted, her id went to Carol before the upgrade, and
    Alice was added again. Without that last step it looks like a rename."""
    alice, bob, ost_id, round_id = _round_with_two_people()
    payload = _archive_payload(round_id)
    payload.pop("people")
    fresh_db.execute("UPDATE retired_rounds SET payload = ?", (json.dumps(payload),))
    fresh_db.execute("UPDATE people SET name = 'Carol' WHERE id = ?", (alice.id,))
    people_repo.add_person("Alice")

    rounds_repo.restore_round(round_id)

    assert _scores(ost_id) == {"Alice": 10, "Bob": 3}
    assert ost_repo.get_ost(ost_id).submitter_name == "Alice"


def test_old_archive_with_an_unknown_deleted_rater_keeps_the_score(fresh_db):
    _, bob, ost_id, round_id = _round_with_two_people()
    payload = _archive_payload(round_id)
    payload.pop("people")
    fresh_db.execute("UPDATE retired_rounds SET payload = ?", (json.dumps(payload),))
    fresh_db.execute("DELETE FROM people WHERE id = ?", (bob.id,))

    rounds_repo.restore_round(round_id)

    assert _scores(ost_id) == {"Alice": 10, f"Removed participant {bob.id}": 3}


def test_collector_import_over_an_existing_score_and_rollback(fresh_db):
    alice = people_repo.add_person("Alice")
    bob = people_repo.add_person("Bob")
    ost_id = ost_repo.add_ost("Song", submitter_id=alice.id)
    rating_repo.upsert_rating(ost_id, bob.id, 3)
    before = fresh_db.scalar("SELECT CAST(updated_at AS TEXT) FROM ratings WHERE rater_id = ?", (bob.id,))
    client, headers = _client()
    import_id = str(uuid.uuid4())
    body = {"import_id": import_id, "ranking": "Current Ranking", "updates": [
        {"ost_id": ost_id, "person_id": bob.id, "score": 8, "expected": 3, "title": "Song"}]}

    response = client.post("/collector/import", json=body, headers=headers)

    assert response.status_code == 200, response.text
    assert rating_repo.get_score(ost_id, bob.id) == 8
    assert client.post(f"/collector/import/{import_id}/rollback", headers=headers).status_code == 200
    assert rating_repo.get_score(ost_id, bob.id) == 3
    assert fresh_db.scalar("SELECT CAST(updated_at AS TEXT) FROM ratings WHERE rater_id = ?", (bob.id,)) == before


def test_a_name_differing_only_in_case_is_the_same_person(fresh_db):
    """Cloud merge folds 'bob' and 'Bob' into one id; history still says 'bob'."""
    _, bob, ost_id, round_id = _round_with_two_people()
    payload = _archive_payload(round_id)
    payload["people"] = [{"id": bob.id, "name": "BOB"}]
    fresh_db.execute("UPDATE retired_rounds SET payload = ?", (json.dumps(payload),))

    rounds_repo.restore_round(round_id)

    assert _scores(ost_id) == {"Alice": 10, "Bob": 3}
    assert people_repo.count_people() == 2
