"""Course selection and local selection assistant routes."""
from __future__ import annotations

from typing import Any

from fastapi import APIRouter, Depends, HTTPException, Query, Request, Response

from .. import course_selection, db, selection_assistant
from ..core import http
from ..schemas.selection import (
    AssistantClaimIn,
    AssistantEventIn,
    AssistantFinishIn,
    AssistantPendingIn,
    AssistantPlanIn,
    SelectionCurlIn,
    SelectionPlanIn,
)
from ..security import csrf_protected, current_session

router = APIRouter()


def _assistant_user(request: Request) -> int:
    scheme, _, token = request.headers.get("Authorization", "").partition(" ")
    if scheme.lower() != "bearer":
        raise HTTPException(401, "缺少本地助手配对令牌")
    return selection_assistant.authenticate(token)


@router.get("/api/course-selection/turns")
async def selection_turns(sess: Any = Depends(current_session)) -> dict[str, Any]:
    return await http.upstream_call(lambda: course_selection.turns(sess["id"]))


@router.get("/api/course-selection/turns/{turn_id}/lessons")
async def selection_lessons(
    turn_id: int,
    student_id: int = Query(ge=1),
    scope: str | None = Query(default=None, max_length=20),
    sess: Any = Depends(current_session),
) -> dict[str, Any]:
    return await http.upstream_call(
        lambda: course_selection.lessons(sess["id"], student_id, turn_id, scope=scope)
    )


@router.get("/api/course-selection/lesson-counts")
async def selection_lesson_counts(
    lesson_ids: str = Query(min_length=1, max_length=4000),
    sess: Any = Depends(current_session),
) -> dict[str, Any]:
    try:
        ids = [int(value) for value in lesson_ids.split(",")]
    except ValueError:
        raise HTTPException(422, "课程人数查询参数不正确") from None
    return await http.upstream_call(lambda: course_selection.lesson_counts(sess["id"], ids))


@router.get("/api/course-selection/plans")
def selection_plan_list(sess: Any = Depends(current_session)) -> dict[str, Any]:
    return {"plans": course_selection.plans(sess["id"]), "server_time": db.now()}


@router.put("/api/course-selection/plans")
async def selection_plan_save(body: SelectionPlanIn, sess: Any = Depends(csrf_protected)) -> dict[str, Any]:
    if any(x < 1 for x in body.lesson_ids):
        raise HTTPException(422, "课程参数不正确")
    return await http.upstream_call(
        lambda: course_selection.save_plan(
            sess["id"],
            body.student_id,
            body.turn_id,
            body.lesson_ids,
            body.mode,
            body.monitor_first,
            body.auto_drop,
        )
    )


@router.post("/api/course-selection/plans/{plan_id}/cancel")
def selection_plan_cancel(plan_id: int, sess: Any = Depends(csrf_protected)) -> dict[str, bool]:
    course_selection.cancel_plan(sess["id"], plan_id)
    return {"ok": True}


@router.post("/api/course-selection/plans/{plan_id}/run")
def selection_plan_run(plan_id: int, sess: Any = Depends(csrf_protected)) -> dict[str, Any]:
    result = course_selection.enqueue(plan_id, sess["id"], manual=True)
    if not result:
        raise HTTPException(409, "计划正在执行或当前状态不可执行")
    return result


@router.post("/api/course-selection/curl")
async def selection_lesson_curl(
    body: SelectionCurlIn,
    response: Response,
    sess: Any = Depends(csrf_protected),
) -> dict[str, Any]:
    response.headers["Cache-Control"] = "no-store"
    return await http.upstream_call(
        lambda: course_selection.add_request_curl(
            sess["id"],
            body.student_id,
            body.turn_id,
            body.lesson_id,
            schedule_group_id=body.schedule_group_id,
            course_pack=body.course_pack,
        )
    )


@router.get("/api/course-selection/assistant")
def selection_assistant_status(sess: Any = Depends(current_session)) -> dict[str, Any]:
    return selection_assistant.status(sess["id"])


@router.post("/api/course-selection/assistant/package/{platform}")
def selection_assistant_package(platform: str, sess: Any = Depends(csrf_protected)) -> Response:
    content = selection_assistant.package(sess["id"], platform)
    return Response(
        content=content,
        media_type="application/zip",
        headers={
            "Content-Disposition": f'attachment; filename="nufe-selection-helper-{platform}.zip"',
            "Cache-Control": "no-store",
        },
    )


@router.post("/api/course-selection/assistant/revoke")
def selection_assistant_revoke(sess: Any = Depends(csrf_protected)) -> dict[str, bool]:
    selection_assistant.revoke(sess["id"])
    return {"ok": True}


@router.post("/api/course-selection/assistant/sync")
def selection_assistant_sync(sess: Any = Depends(csrf_protected)) -> dict[str, Any]:
    return selection_assistant.request_sync(sess["id"])


@router.get("/assistant/ping")
def assistant_ping(request: Request) -> dict[str, Any]:
    uid = _assistant_user(request)
    return {"ok": True, "server_time": db.now(), "status": selection_assistant.status(uid)}


@router.post("/assistant/claim")
def assistant_claim(body: AssistantClaimIn, request: Request) -> dict[str, Any]:
    uid = _assistant_user(request)
    if any(len(feature) > 30 for feature in body.features):
        raise HTTPException(422, "助手能力参数不正确")
    return selection_assistant.claim(uid, body.features)


@router.post("/assistant/sync")
def assistant_sync(body: AssistantClaimIn, request: Request) -> dict[str, Any]:
    uid = _assistant_user(request)
    if any(len(feature) > 30 for feature in body.features):
        raise HTTPException(422, "助手能力参数不正确")
    return selection_assistant.sync(uid, body.features)


@router.post("/assistant/heartbeat")
def assistant_heartbeat(body: AssistantPlanIn, request: Request) -> dict[str, Any]:
    uid = _assistant_user(request)
    return selection_assistant.heartbeat(uid, body.plan_id)


@router.post("/assistant/pending")
def assistant_pending(body: AssistantPendingIn, request: Request) -> dict[str, bool]:
    uid = _assistant_user(request)
    selection_assistant.pending(uid, body.plan_id, body.lesson_id, body.request_id, body.operation)
    return {"ok": True}


@router.post("/assistant/pending/clear")
def assistant_clear_pending(body: AssistantPlanIn, request: Request) -> dict[str, bool]:
    uid = _assistant_user(request)
    selection_assistant.clear_pending(uid, body.plan_id)
    return {"ok": True}


@router.post("/assistant/event")
def assistant_event(body: AssistantEventIn, request: Request) -> dict[str, bool]:
    uid = _assistant_user(request)
    selection_assistant.event(
        uid,
        body.plan_id,
        body.lesson_id,
        body.stage,
        body.outcome,
        body.message,
        body.request_id,
    )
    return {"ok": True}


@router.post("/assistant/finish")
def assistant_finish(body: AssistantFinishIn, request: Request) -> dict[str, Any]:
    uid = _assistant_user(request)
    return selection_assistant.finish(
        uid,
        body.plan_id,
        body.outcome,
        body.lesson_id,
        body.message,
        body.request_id,
    )
