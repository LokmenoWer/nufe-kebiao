"""Mobile app, widget, heartbeat, and assist relay request schemas."""
from __future__ import annotations

from typing import Any

from pydantic import BaseModel, Field

from .. import service


class WidgetFetchIn(BaseModel):
    enabled: bool


class MobilePairIn(BaseModel):
    code: str = Field(max_length=128)
    public_key: str = Field(max_length=512)
    name: str = Field("", max_length=128)


class AppHeartbeatIn(BaseModel):
    install_id: str = Field(min_length=16, max_length=64)
    version: str | None = Field(None, max_length=40)
    version_code: int | None = Field(None, ge=0, le=10_000_000)
    sdk: int | None = Field(None, ge=1, le=1000)
    has_timetable: bool = False
    assist: bool = False


class AssistClaimIn(BaseModel):
    install_id: str = Field(min_length=16, max_length=64)


class AppEnrollIn(BaseModel):
    cookies: list[dict[str, Any]] = Field(max_length=service.APP_COOKIE_MAX)
    public_key: str = Field(max_length=512)
    name: str = Field("", max_length=128)
    keep_session: bool = True
