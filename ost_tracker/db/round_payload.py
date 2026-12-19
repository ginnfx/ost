"""Reading the JSON snapshot stored in ``retired_rounds.payload``."""

from __future__ import annotations

import json
from typing import Any, Optional


def load_payload(raw: Any) -> Optional[dict]:
    """The decoded snapshot, or None when it is missing or unreadable."""
    try:
        payload = json.loads(raw)
    except (TypeError, ValueError):
        return None
    return payload if isinstance(payload, dict) else None


def dump_payload(payload: dict) -> str:
    return json.dumps(payload, separators=(",", ":"), sort_keys=True)


def rows(payload: dict, key: str) -> list[dict]:
    value = payload.get(key)
    return [row for row in value if isinstance(row, dict)] if isinstance(value, list) else []


def _ids(values) -> set[int]:
    return {value for value in values if isinstance(value, int)}


def ost_ids(payload: dict) -> set[int]:
    return _ids(
        [ost.get("id") for ost in rows(payload, "osts")]
        + [rating.get("ost_id") for rating in rows(payload, "ratings")]
    )


def people_ids(payload: dict) -> set[int]:
    return _ids(
        [ost.get("submitter_id") for ost in rows(payload, "osts")]
        + [rating.get("rater_id") for rating in rows(payload, "ratings")]
    )


def people_names(payload: dict) -> dict[int, str]:
    """Names recorded in the snapshot, by the id they had at the time."""
    return {
        person["id"]: person["name"]
        for person in rows(payload, "people")
        if isinstance(person.get("id"), int) and person.get("name")
    }
