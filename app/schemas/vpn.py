"""Official campus WebVPN request schemas."""
from __future__ import annotations

from pydantic import BaseModel, Field

from .auth import FlowIn


class WebVpnLoginIn(BaseModel):
    username: str = Field(min_length=4, max_length=20)
    password: str = Field(min_length=1, max_length=128)


class WebVpnPreferenceIn(BaseModel):
    enabled: bool


class WebVpnSmsIn(FlowIn):
    code: str = Field(min_length=4, max_length=10)


class MobileVpnLoginIn(BaseModel):
    password: str = Field(min_length=1, max_length=128)


class MobileVpnPreferenceIn(BaseModel):
    enabled: bool


class MobileLocalSubscriptionIn(BaseModel):
    source_url: str = Field(min_length=10, max_length=2048)
    target: str = "mihomo"
