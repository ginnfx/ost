"""DTOs for the Python sidecar (snake_case wire keys)."""
from __future__ import annotations

from dataclasses import dataclass, field, fields
from typing import Optional, TypeVar

_Model = TypeVar("_Model")


def from_wire(cls: type[_Model], data: dict) -> _Model:
    """Build a DTO from a response, skipping fields this client does not know
    so that the backend can add to a shape without breaking the screens."""
    known = {f.name for f in fields(cls)}
    return cls(**{key: value for key, value in data.items() if key in known})


@dataclass
class Person:
    id: int
    name: str
    instagram_username: Optional[str] = None
    instagram_aliases: list[str] = field(default_factory=list)


@dataclass
class Ost:
    id: int
    title: str
    source: Optional[str] = None
    submitter_id: Optional[int] = None
    submitter_name: Optional[str] = None
    cover_image_path: Optional[str] = None
    cover_accent_hex: Optional[str] = None
    external_link: Optional[str] = None
    created_at: str = ""


@dataclass
class Rating:
    ost_id: int
    rater_id: int
    rater_name: str
    score: float
    updated_at: str = ""


@dataclass
class Note:
    id: int
    title: str
    note: Optional[str] = None
    created_at: str = ""
    source: Optional[str] = None
    artist: Optional[str] = None
    external_link: Optional[str] = None


@dataclass
class RankEntry:
    ost: Ost
    rating_count: int = 0
    average: Optional[float] = None
    minimum: Optional[float] = None
    maximum: Optional[float] = None
    stddev: Optional[float] = None
    rank: Optional[int] = None


@dataclass
class PlaybackState:
    status: str = "idle"
    ost_id: Optional[int] = None
    stream_url: Optional[str] = None
    watch_url: Optional[str] = None
    position: float = 0.0


@dataclass
class BatchSlot:
    slot: int
    ost: Ost
    pinned: bool = False


@dataclass
class BatchGroup:
    index: int
    day: int
    slots: list[BatchSlot] = field(default_factory=list)


@dataclass
class Batches:
    generated_at: Optional[str] = None
    batches: list[BatchGroup] = field(default_factory=list)


@dataclass
class SliceTally:
    person_id: int
    name: str
    out_here: int
    total_out: int
    remaining: int
    eliminated_here: bool = False


@dataclass
class RankSlice:
    index: int
    bottom_rank: int
    top_rank: int
    label: str
    ost_ids: list[int] = field(default_factory=list)
    tallies: list[SliceTally] = field(default_factory=list)


@dataclass
class Elimination:
    person_id: int
    name: str
    place: int
    slice_index: int
    out_at_rank: int
    total_out: int


@dataclass
class Survivor:
    person_id: int
    name: str
    total_out: int
    remaining: int


@dataclass
class EliminationBoard:
    threshold: int = 5
    slice_size: int = 10
    ranked_count: int = 0
    slices: list[RankSlice] = field(default_factory=list)
    eliminated: list[Elimination] = field(default_factory=list)
    survivors: list[Survivor] = field(default_factory=list)


@dataclass
class HistoryEntry:
    id: int
    title: str
    source: Optional[str] = None
    batch_label: Optional[str] = None
    sender: Optional[str] = None
    created_at: str = ""
    rank: Optional[int] = None
    score: Optional[float] = None


@dataclass
class CoverCandidate:
    image_url: str
    thumb_url: Optional[str] = None
    label: str = ""
    source_name: str = ""
