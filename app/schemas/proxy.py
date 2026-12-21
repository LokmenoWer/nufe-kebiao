"""Local VPN and smart proxy subscription request schemas."""
from __future__ import annotations

from pydantic import BaseModel, Field


class ProxySubscriptionCreateIn(BaseModel):
    source_url: str = Field(min_length=10, max_length=2048)
    target: str = "mihomo"
    platform: str


class ProxySubscriptionDeviceIn(BaseModel):
    device_id: str = Field(min_length=8, max_length=64)


class LocalVpnPairIn(BaseModel):
    code: str = Field(min_length=16, max_length=128)
    platform: str


class LocalVpnHeartbeatIn(BaseModel):
    port: int = Field(ge=1, le=65535)
    server_ips: list[str] = Field(default_factory=list, max_length=8)
    error: str = Field("", max_length=160)
