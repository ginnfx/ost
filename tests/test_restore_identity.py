"""Restoring a retired round keeps scores on the same people: renames are not
new people, and history sender handles resolve through Instagram identities."""

from __future__ import annotations

import json

from ost_tracker.db import history_repo, ost_repo, people_repo, rating_repo, rounds_repo


def _retired_round():
    """Brajan and Samir each submit one OST and rate the other's."""
    brajan = people_repo.add_person("Brajan")
    samir = people_repo.add_person("Samir")
    people_repo.update_instagram_identity(brajan.id, "ginnfx", [])
    people_repo.update_instagram_identity(samir.id, "samir.main", ["sovanju"])
    first = ost_repo.add_ost("First", submitter_id=brajan.id)
    second = ost_repo.add_ost("Second", submitter_id=samir.id)
    rating_repo.upsert_rating(first, samir.id, 3)
    rating_repo.upsert_rating(second, brajan.id, 4)
    return brajan, samir, rounds_repo.retire_round()["id"]


def _make_legacy(db, senders: dict[str, str]) -> None:
    """Drop the recorded names, as the old code wrote archives, and set the
    history senders by OST title."""
    payload = json.loads(db.scalar("SELECT payload FROM retired_rounds"))
    payload.pop("people")
    db.execute("UPDATE retired_rounds SET payload = ?", (json.dumps(payload),))
    for title, sender in senders.items():
        db.execute("UPDATE ost_history SET sender = ? WHERE title = ?", (sender, title))


def _record_names(db, names: dict[int, str]) -> None:
    payload = json.loads(db.scalar("SELECT payload FROM retired_rounds"))
    payload["people"] = [{"id": pid, "name": name} for pid, name in names.items()]
    db.execute("UPDATE retired_rounds SET payload = ?", (json.dumps(payload),))


def _people() -> dict[int, str]:
    return {p.id: p.name for p in people_repo.list_people()}


def _scores() -> dict[tuple[str, int], float]:
    return {(o.title, r.rater_id): r.score for o in ost_repo.list_osts()
            for r in rating_repo.ratings_for_ost(o.id)}


def _submitters() -> dict[str, int]:
    return {o.title: o.submitter_id for o in ost_repo.list_osts()}


def _assert_untouched(brajan, samir, names=("Brajan", "Samir")) -> None:
    assert _people() == {brajan.id: names[0], samir.id: names[1]}
    assert _submitters() == {"First": brajan.id, "Second": samir.id}
    assert _scores() == {("First", brajan.id): 10, ("First", samir.id): 3,
                         ("Second", samir.id): 10, ("Second", brajan.id): 4}


def test_renaming_a_person_after_retiring_does_not_duplicate_them(fresh_db):
    brajan, samir, round_id = _retired_round()
    # A rename arriving by sync never goes through rename_person.
    fresh_db.execute("UPDATE people SET name = 'Brajan Z' WHERE id = ?", (brajan.id,))

    rounds_repo.restore_round(round_id)

    _assert_untouched(brajan, samir, ("Brajan Z", "Samir"))


def test_a_new_person_taking_the_old_name_does_not_take_the_scores(fresh_db):
    brajan, samir, round_id = _retired_round()
    people_repo.rename_person(brajan.id, "Brajan Z")
    newcomer = people_repo.add_person("Brajan")

    rounds_repo.restore_round(round_id)

    assert _submitters()["First"] == brajan.id
    assert newcomer.id not in {rater for _, rater in _scores()}


def test_handle_senders_resolve_by_username_or_alias_in_any_case(fresh_db):
    brajan, samir, round_id = _retired_round()
    _make_legacy(fresh_db, {"First": "@GinnFX", "Second": "@sovanju"})

    rounds_repo.restore_round(round_id)

    _assert_untouched(brajan, samir)


def test_a_handle_nobody_owns_does_not_replace_a_live_person(fresh_db):
    brajan, samir, round_id = _retired_round()
    _make_legacy(fresh_db, {"First": "@stranger", "Second": "@unknown"})

    rounds_repo.restore_round(round_id)

    _assert_untouched(brajan, samir)


def test_a_legacy_archive_survives_a_rename(fresh_db):
    brajan, samir, round_id = _retired_round()
    _make_legacy(fresh_db, {"First": "Brajan", "Second": "Samir"})
    fresh_db.execute("UPDATE people SET name = 'Brajan Z' WHERE id = ?", (brajan.id,))

    rounds_repo.restore_round(round_id)

    _assert_untouched(brajan, samir, ("Brajan Z", "Samir"))


def test_a_handle_already_recorded_as_a_name_is_still_that_person(fresh_db):
    """An archive repaired before handles were understood."""
    brajan, samir, round_id = _retired_round()
    _record_names(fresh_db, {brajan.id: "@ginnfx", samir.id: "@sovanju"})

    rounds_repo.restore_round(round_id)

    _assert_untouched(brajan, samir)


def test_a_handle_proves_a_reused_id_when_its_owner_is_elsewhere(fresh_db):
    brajan, samir, round_id = _retired_round()
    _make_legacy(fresh_db, {"First": "@ginnfx", "Second": "@sovanju"})
    fresh_db.execute(
        "UPDATE people SET name = 'Carol', instagram_username = NULL WHERE id = ?", (brajan.id,)
    )
    again = people_repo.add_person("Brajan")
    people_repo.update_instagram_identity(again.id, "ginnfx", [])

    rounds_repo.restore_round(round_id)

    assert _submitters() == {"First": again.id, "Second": samir.id}
    assert _scores()[("Second", again.id)] == 4
    assert _people() == {brajan.id: "Carol", samir.id: "Samir", again.id: "Brajan"}


def test_history_that_names_one_person_twice_moves_nothing(fresh_db):
    """Two people in one snapshot cannot both be the same live person."""
    brajan, samir, round_id = _retired_round()
    _make_legacy(fresh_db, {"First": "Samir", "Second": "Samir"})

    rounds_repo.restore_round(round_id)

    _assert_untouched(brajan, samir)


def test_a_recreated_person_keeps_their_instagram_identity(fresh_db):
    brajan, samir, round_id = _retired_round()
    people_repo.delete_person(samir.id)

    rounds_repo.restore_round(round_id)

    restored = people_repo.get_person(samir.id)
    assert (restored.name, restored.instagram_username, restored.instagram_aliases) == (
        "Samir", "samir.main", ("sovanju",))
    _assert_untouched(brajan, samir)


def test_a_reassigned_handle_is_not_given_back(fresh_db):
    _, samir, round_id = _retired_round()
    people_repo.delete_person(samir.id)
    other = people_repo.add_person("Other")
    people_repo.update_instagram_identity(other.id, "sovanju", [])

    rounds_repo.restore_round(round_id)

    restored = people_repo.get_person(samir.id)
    assert (restored.instagram_username, restored.instagram_aliases) == ("samir.main", ())


def test_a_deleted_person_named_only_by_handle_is_recovered(fresh_db):
    brajan, samir, round_id = _retired_round()
    people_repo.delete_person(samir.id)
    _make_legacy(fresh_db, {"First": "@ginnfx", "Second": "@sovanju"})

    rounds_repo.restore_round(round_id)

    _assert_untouched(brajan, samir)


def test_instagram_identities_of_deleted_people_are_not_synced(fresh_db):
    from backend import api

    _, samir, _ = _retired_round()
    people_repo.delete_person(samir.id)

    assert "sovanju" not in json.dumps(api._sync_snapshot(), default=str)
    assert history_repo.count_history() == 2


def test_a_person_removed_by_sync_keeps_their_identity(fresh_db):
    from backend import api

    brajan, samir, round_id = _retired_round()
    snapshot = json.loads(json.dumps(api._sync_snapshot(), default=str))
    snapshot["tables"]["people"] = [p for p in snapshot["tables"]["people"] if p["id"] != samir.id]

    api.put_sync_state(snapshot)
    rounds_repo.restore_round(round_id)

    assert people_repo.get_person(samir.id).instagram_aliases == ("sovanju",)
    _assert_untouched(brajan, samir)
