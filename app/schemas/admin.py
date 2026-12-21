"""Administrator panel request schemas."""
from __future__ import annotations

from pydantic import BaseModel, Field


class AdminLoginIn(BaseModel):
    password: str = Field(min_length=1, max_length=256)


class AdminRefreshIn(BaseModel):
    uid: int = Field(ge=1)
