"""Course selection and local selection assistant routes."""
from __future__ import annotations

import asyncio
import json
import logging
from typing import Any

import anyio
from fastapi import APIRouter, Depends, HTTPException, Query, Response, WebSocket, WebSocketDisconnect
from pydantic import ValidationError
from starlette.requests import HTTPConnection

from .. import course_selection, db, reloader, selection_assistant
from ..config import FORCE_HTTPS
from ..core import http
from ..core.errors import AppError
from ..schemas.selection import (
    AssistantClaimIn,
    AssistantClearPendingIn,
    AssistantEventIn,
    AssistantFinishIn,
    AssistantPendingIn,
    AssistantPlanIn,
    SelectionCurlIn,
    SelectionPlanIn,
)
from ..security import csrf_protected, current_session

router = APIRouter()
log = logging.getLogger(__name__)
_WS_MAX_BYTES = 32 * 1024
_WS_INFLIGHT = 32


def _assistant_user(request: HTTPConnection) -> int:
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
def assistant_ping(uid: int = Depends(_assistant_user)) -> dict[str, Any]:
    return {"ok": True, "server_time": db.now(), "status": selection_assistant.status(uid)}


@router.post("/assistant/claim")
def assistant_claim(body: AssistantClaimIn, uid: int = Depends(_assistant_user)) -> dict[str, Any]:
    if any(len(feature) > 30 for feature in body.features):
        raise HTTPException(422, "助手能力参数不正确")
    return selection_assistant.claim(uid, body.features)


@router.post("/assistant/sync")
def assistant_sync(body: AssistantClaimIn, uid: int = Depends(_assistant_user)) -> dict[str, Any]:
    if any(len(feature) > 30 for feature in body.features):
        raise HTTPException(422, "助手能力参数不正确")
    return selection_assistant.sync(uid, body.features)


@router.post("/assistant/heartbeat")
def assistant_heartbeat(body: AssistantPlanIn, uid: int = Depends(_assistant_user)) -> dict[str, Any]:
    return selection_assistant.heartbeat(uid, body.plan_id)


@router.post("/assistant/pending")
def assistant_pending(body: AssistantPendingIn, uid: int = Depends(_assistant_user)) -> dict[str, bool]:
    selection_assistant.pending(uid, body.plan_id, body.lesson_id, body.request_id, body.operation)
    return {"ok": True}


@router.post("/assistant/pending/clear")
def assistant_clear_pending(body: AssistantClearPendingIn, uid: int = Depends(_assistant_user)) -> dict[str, bool]:
    selection_assistant.clear_pending(uid, body.plan_id, body.lesson_id, body.request_id)
    return {"ok": True}


@router.post("/assistant/event")
def assistant_event(body: AssistantEventIn, uid: int = Depends(_assistant_user)) -> dict[str, bool]:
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
def assistant_finish(body: AssistantFinishIn, uid: int = Depends(_assistant_user)) -> dict[str, Any]:
    return selection_assistant.finish(
        uid,
        body.plan_id,
        body.outcome,
        body.lesson_id,
        body.message,
        body.request_id,
        turn_full=body.turn_full,
        uncertain_submission=body.uncertain_submission,
    )


def _dispatch_assistant_rpc(uid: int, path: str, body: dict[str, Any]) -> dict[str, Any]:
    # Only the paired helper's HTTP operations are available over this socket.
    match path:
        case "ping":
            return assistant_ping(uid)
        case "claim":
            return assistant_claim(AssistantClaimIn.model_validate(body), uid)
        case "sync":
            return assistant_sync(AssistantClaimIn.model_validate(body), uid)
        case "heartbeat":
            return assistant_heartbeat(AssistantPlanIn.model_validate(body), uid)
        case "pending":
            return assistant_pending(AssistantPendingIn.model_validate(body), uid)
        case "pending/clear":
            return assistant_clear_pending(AssistantClearPendingIn.model_validate(body), uid)
        case "event":
            return assistant_event(AssistantEventIn.model_validate(body), uid)
        case "finish":
            return assistant_finish(AssistantFinishIn.model_validate(body), uid)
        case _:
            raise HTTPException(404, "未知的助手请求")


def _assistant_rpc(socket: WebSocket, raw: bytes) -> dict[str, Any]:
    # Keep the reload barrier around one operation, never around an idle connection.
    reloader.wait_if_swapping()
    token_ctx = reloader.enter_request()
    rpc_id = 0
    try:
        try:
            message = json.loads(raw)
        except (ValueError, RecursionError):
            message = None
        if not isinstance(message, dict):
            message = {}
        value = message.get("id")
        if type(value) is int and 0 < value < 2**64:
            rpc_id = value
        uid = _assistant_user(socket)
        path, body = message.get("path"), message.get("body", {})
        if not rpc_id or not isinstance(path, str) or not isinstance(body, dict):
            raise HTTPException(422, "请求参数不正确")
        result = _dispatch_assistant_rpc(uid, path, body)
        return {"id": rpc_id, "status": 200, "body": result}
    except ValidationError:
        status, detail = 422, "请求参数不正确"
    except HTTPException as exc:
        status, detail = exc.status_code, exc.detail
    except AppError as exc:
        status, detail = exc.status, str(exc)
    except Exception as exc:
        log.error("unhandled error on /assistant/ws: %s", type(exc).__name__)
        status, detail = 500, "服务内部错误，请稍后重试"
    finally:
        reloader.exit_request(token_ctx)
    return {"id": rpc_id, "status": status, "body": {"detail": detail}}


@router.websocket("/assistant/ws")
async def assistant_ws(socket: WebSocket) -> None:
    try:
        if FORCE_HTTPS and socket.scope.get("scheme") != "wss":
            raise HTTPException(403)
        await asyncio.to_thread(_assistant_user, socket)
    except (HTTPException, AppError):
        # Closing before accept makes the ASGI server deny the HTTP upgrade with 403.
        await socket.close(code=1008)
        return

    await socket.accept()
    send_lock = asyncio.Lock()
    slots = asyncio.Semaphore(_WS_INFLIGHT)
    async with anyio.create_task_group() as tasks:
        async def reply(raw: bytes) -> None:
            try:
                response = await asyncio.to_thread(_assistant_rpc, socket, raw)
                async with send_lock:
                    await socket.send_json(response)
                    if response["status"] == 401:
                        await socket.close(code=1008)
                        tasks.cancel_scope.cancel()
            except (WebSocketDisconnect, OSError):
                tasks.cancel_scope.cancel()
            finally:
                slots.release()

        while True:
            message = await socket.receive()
            if message["type"] == "websocket.disconnect":
                tasks.cancel_scope.cancel()
                break
            raw = message.get("bytes") or (message.get("text") or "").encode()
            if len(raw) > _WS_MAX_BYTES:
                async with send_lock:
                    await socket.close(code=1009)
                tasks.cancel_scope.cancel()
                break
            # Apply backpressure to the socket instead of queuing unbounded work.
            await slots.acquire()
            tasks.start_soon(reply, raw)
