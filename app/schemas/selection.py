"""Course selection and local selection assistant request schemas."""
from __future__ import annotations

from pydantic import BaseModel, Field


class SelectionPlanIn(BaseModel):
    student_id: int = Field(ge=1)
    turn_id: int = Field(ge=1)
    lesson_ids: list[int] = Field(min_length=1, max_length=10)
    mode: str = Field(default="single", max_length=20)
    monitor_first: bool = False
    auto_drop: bool = False


class SelectionCurlIn(BaseModel):
    student_id: int = Field(ge=1)
    turn_id: int = Field(ge=1)
    lesson_id: int = Field(ge=1)
    schedule_group_id: int | None = Field(default=None, ge=1)
    course_pack: int | None = Field(default=None, ge=1)


class AssistantClaimIn(BaseModel):
    features: list[str] = Field(default_factory=list, max_length=9)


class AssistantPlanIn(BaseModel):
    plan_id: int = Field(ge=1)


class AssistantPendingIn(AssistantPlanIn):
    lesson_id: int = Field(ge=1)
    request_id: str = Field(min_length=1, max_length=256)
    operation: str = Field(default="add", max_length=20)


class AssistantClearPendingIn(AssistantPlanIn):
    lesson_id: int | None = Field(default=None, ge=1)
    request_id: str | None = Field(default=None, min_length=1, max_length=256)


class AssistantEventIn(AssistantPlanIn):
    lesson_id: int | None = Field(default=None, ge=1)
    stage: str = Field(max_length=20)
    outcome: str = Field(max_length=20)
    message: str = Field(default="", max_length=500)
    request_id: str | None = Field(default=None, max_length=256)


class AssistantFinishIn(AssistantPlanIn):
    outcome: str = Field(max_length=20)
    turn_full: bool = False
    uncertain_submission: bool = False
    lesson_id: int | None = Field(default=None, ge=1)
    message: str = Field(default="", max_length=500)
    request_id: str | None = Field(default=None, max_length=256)
