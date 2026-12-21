"""Email notification request schemas."""
from __future__ import annotations

from pydantic import BaseModel, Field


class EmailIn(BaseModel):
    email: str = Field(min_length=3, max_length=254)


class EmailCodeIn(BaseModel):
    code: str = Field(min_length=4, max_length=10)


class EmailPrefsIn(BaseModel):
    notify_status: bool
    notify_changes: bool
