"""Authentication, login flow, and timetable refresh schemas."""
from __future__ import annotations

from pydantic import BaseModel, Field


class FlowIn(BaseModel):
    flow_id: str = Field(max_length=64)


class LoginIn(BaseModel):
    student_id: str = Field(min_length=4, max_length=20)
    password: str = Field(min_length=1, max_length=128)
    remember_password: bool = False
    keep_login: bool = False
    agree_terms: bool


class QrStartIn(BaseModel):
    agree_terms: bool
    keep_login: bool = False


class CaptchaIn(FlowIn):
    captcha: str = Field(min_length=1, max_length=16)


class SliderTrackPoint(BaseModel):
    a: float = Field(ge=-2000, le=2000)
    b: float = Field(ge=-2000, le=2000)
    c: int = Field(ge=0, le=120_000)


class SliderIn(FlowIn):
    canvas_length: int = Field(ge=200, le=400)
    move_length: float = Field(ge=0, le=400)
    tracks: list[SliderTrackPoint] = Field(min_length=2, max_length=600)


class SmsVerifyIn(FlowIn):
    code: str = Field(min_length=4, max_length=10)
    trust_device: bool = True


class RefreshIn(BaseModel):
    semester_id: int | None = Field(None, ge=1, le=2_000_000)
