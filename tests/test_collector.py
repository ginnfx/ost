import uuid
import pytest
from ost_tracker.db import ost_repo, people_repo, rating_repo


def fixture(fresh_db):
    owner = people_repo.add_person("Owner")
    voter = people_repo.add_person("Voter")
    ost = ost_repo.add_ost("Fixture OST", "Fixture Game", owner.id)
    return ost, voter.id


def update(ost, person, score=8, expected=None):
    return {"ost_id": ost, "person_id": person, "score": score, "expected": expected, "title": "Fixture OST"}


def test_identity_validation_and_uniqueness(fresh_db):
    first = people_repo.add_person("First")
    second = people_repo.add_person("Second")
    result = people_repo.update_instagram_identity(first.id, "@Gura123", ["gura_alt"])
    assert result.instagram_username == "gura123"
    assert result.instagram_aliases == ("gura_alt",)
    with pytest.raises(ValueError):
        people_repo.update_instagram_identity(second.id, "gura123", [])
    with pytest.raises(ValueError):
        people_repo.update_instagram_identity(first.id, "not a username", [])


def test_approved_import_idempotence_and_rollback(fresh_db):
    ost, voter = fixture(fresh_db)
    token = str(uuid.uuid4())
    request = [update(ost, voter)]
    assert rating_repo.collector_apply(token, ost_repo.current_ranking_label(), request)["applied"] == 1
    assert rating_repo.get_score(ost, voter) == 8
    assert rating_repo.collector_apply(token, ost_repo.current_ranking_label(), request)["status"] == "already_applied"
    rating_repo.collector_rollback(token)
    assert rating_repo.get_score(ost, voter) is None


def test_manual_rating_conflict_is_atomic(fresh_db):
    ost, voter = fixture(fresh_db)
    rating_repo.upsert_rating(ost, voter, 6)
    with pytest.raises(ValueError, match="conflict"):
        rating_repo.collector_apply(str(uuid.uuid4()), ost_repo.current_ranking_label(), [update(ost, voter)])
    assert rating_repo.get_score(ost, voter) == 6


def test_rollback_preserves_later_edits_even_same_score_same_second(fresh_db):
    ost, voter = fixture(fresh_db)
    token = str(uuid.uuid4())
    rating_repo.collector_apply(token, ost_repo.current_ranking_label(), [update(ost, voter)])
    rating_repo.upsert_rating(ost, voter, 8)
    with pytest.raises(ValueError, match="changed after import"):
        rating_repo.collector_rollback(token)
    assert rating_repo.get_score(ost, voter) == 8


def test_duplicate_votes_and_wrong_ranking_rejected(fresh_db):
    ost, voter = fixture(fresh_db)
    with pytest.raises(ValueError, match="Multiple"):
        rating_repo.collector_apply(str(uuid.uuid4()), ost_repo.current_ranking_label(), [update(ost, voter), update(ost, voter)])
    assert rating_repo.get_score(ost, voter) is None
    with pytest.raises(ValueError, match="ranking changed"):
        rating_repo.collector_apply(str(uuid.uuid4()), "Another ranking", [update(ost, voter)])
