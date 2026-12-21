"""Profile, timetable, refresh, refresh log, and ICS calendar subscription routes."""
from __future__ import annotations

import json
import logging
from typing import Any

from fastapi import APIRouter, Depends, HTTPException, Query, Request, Response
from fastapi.responses import PlainTextResponse

from .. import ics, notify, presence, service, vpn
from ..core import http, tokens
from ..schemas.auth import RefreshIn
from ..security import csrf_protected, current_session, device_hint_uid, renew_session, set_device_hint

log = logging.getLogger("kebiao.web.timetable")
router = APIRouter()


def touch_use(uid: int) -> None:
    """Record active usage without letting local bookkeeping failures break requests."""
    try:
        service.touch(uid)
    except Exception as exc:
        log.warning("record use failed for user %s: %s", uid, type(exc).__name__)


def queue_if_stale(uid: int, row: Any = None) -> bool:
    """Enqueue background refresh when stored data exceeds target interval."""
    try:
        return service.request_if_stale(uid, row=row)
    except Exception as exc:
        log.warning("record use failed for user %s: %s", uid, type(exc).__name__)
        return False


def record_use(uid: int) -> None:
    touch_use(uid)
    queue_if_stale(uid)


def _json_list(raw: str | None) -> list[Any]:
    try:
        value = json.loads(raw or "[]")
    except (TypeError, ValueError):
        return []
    return value if isinstance(value, list) else []


@router.get("/api/me")
def me(request: Request, response: Response, sess: Any = Depends(current_session)) -> dict[str, Any]:
    uid = sess["id"]
    renew_session(request, response, sess)
    touch_use(uid)
    row = tokens.get_user_me_extra(uid, service._SIGNAL_COLS)
    queued = queue_if_stale(uid, row=row)
    outlook = service.refresh_outlook(uid, row=None if queued else row)
    if device_hint_uid(request) != uid:
        set_device_hint(response, uid)
    return {
        "student_id": sess["student_id"],
        "name": sess["name"],
        "csrf": sess["csrf"],
        "cred_mode": sess["cred_mode"],
        "status": sess["status"],
        "last_error": sess["last_error"],
        "fail_count": sess["fail_count"],
        "last_refresh_at": sess["last_refresh_at"],
        "last_success_at": sess["last_success_at"],
        "next_refresh_at": outlook.get("next_refresh_at"),
        "refresh_target_minutes": outlook.get("target_minutes"),
        "refresh_reason": outlook.get("reason"),
        "refresh_pending": outlook.get("pending", False),
        "current_semester_id": sess["current_semester_id"],
        "semesters": _json_list(sess["semesters_json"]),
        "sso_short": service.sso_short(sess["cred_mode"], sess["sso_session_only"]),
        "keepalive": service.keepalive_state(sess),
        "ics_url": tokens.ics_url(uid, row=row),
        "mail": notify.snapshot(uid),
        **tokens.widget_links(tokens.widget_token(uid, row=row)),
        "widget_fetch": bool(row and row["widget_fetch"]),
        "webvpn": vpn.snapshot(uid),
    }


@router.get("/api/timetable")
def timetable(
    semester_id: int | None = Query(None, ge=1, le=2_000_000),
    sess: Any = Depends(current_session),
) -> dict[str, Any]:
    view = service.timetable_view(sess["id"], semester_id)
    if not view:
        raise HTTPException(404, "该学期尚未抓取")
    return view


@router.post("/api/refresh")
async def refresh(body: RefreshIn, sess: Any = Depends(csrf_protected)) -> dict[str, Any]:
    uid = sess["id"]

    def run() -> dict[str, Any]:
        try:
            result = service.refresh_user(uid, "manual", body.semester_id)
        except service.Busy:
            raise HTTPException(409, "正在刷新中") from None
        except service.TooSoon as exc:
            raise HTTPException(
                429,
                f"刷新太频繁，请 {exc.retry_after} 秒后再试",
                headers={"Retry-After": str(exc.retry_after)},
            ) from None
        except KeyError:
            raise HTTPException(401, "会话已失效") from None
        if result.get("status") == "deleted":
            raise HTTPException(401, "账号已删除，请重新登录")
        result["timetable"] = service.timetable_view(uid, body.semester_id)
        result["account"] = service.account_snapshot(uid)
        return result

    return await http.upstream_call(run)


@router.get("/api/refresh-log")
def refresh_log(sess: Any = Depends(current_session)) -> list[dict[str, Any]]:
    return tokens.get_user_refresh_log(sess["id"], limit=20)


@router.post("/api/ics/rotate")
def ics_rotate(sess: Any = Depends(csrf_protected)) -> dict[str, str]:
    return {"ics_url": tokens.rotate_ics_token(sess["id"])}


@router.post("/api/ics/disable")
def ics_disable(sess: Any = Depends(csrf_protected)) -> dict[str, bool]:
    tokens.disable_ics_token(sess["id"])
    return {"ok": True}


@router.get("/ics/{token}.ics")
def ics_feed(token: str, request: Request) -> Response:
    user = tokens.ics_user(token)
    presence.mark_user(user["id"], "ics")
    record_use(user["id"])
    version, body = service.ics_body(
        user["id"],
        user["student_id"],
        ics.parse_alarm(request.query_params.get("alarm")),
    )
    etag = f'W/"{version}"'
    headers = {
        "Cache-Control": "private, max-age=3600",
        "ETag": etag,
        "X-Robots-Tag": "noindex, nofollow, noarchive",
    }
    if request.headers.get("if-none-match") == etag:
        return Response(status_code=304, headers=headers)
    return PlainTextResponse(body, media_type="text/calendar; charset=utf-8", headers=headers)
