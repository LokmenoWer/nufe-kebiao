"""Academic assistant request schemas."""
from __future__ import annotations

from pydantic import BaseModel, Field


class FreeRoomIn(BaseModel):
    date: str | None = None
    units: list[int] = Field(default_factory=list, max_length=12)
    weeks: list[int] = Field(default_factory=list, max_length=60)
    weekdays: list[int] = Field(default_factory=list, max_length=7)
    start_time: str | None = None
    end_time: str | None = None
    campus_id: int = 2
    min_seats: int | None = Field(None, ge=0, le=10000)
    room_type: int | None = Field(None, ge=1)
