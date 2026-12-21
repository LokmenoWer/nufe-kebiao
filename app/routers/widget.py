"""iOS Scriptable desktop widget routes and shared feed builder."""
from __future__ import annotations

import asyncio
import hashlib
import hmac
import logging
from typing import Any

from fastapi import APIRouter, Depends, HTTPException, Query, Request
from fastapi.responses import JSONResponse, PlainTextResponse

from .. import academic, config, crypto, presence, service, widget
from ..core import http, tokens
from ..core.state import preserve_value
from ..schemas.mobile import WidgetFetchIn
from ..security import csrf_protected, current_session

log = logging.getLogger("kebiao.web.widget")
router = APIRouter()

WIDGET_SCRIPT = config.ROOT / "scriptable" / "nufe-kebiao-widget.js"
_script_cache: tuple[int, str, str] | None = preserve_value(globals(), "_script_cache", None)


def script_version(template: str) -> str:
    """Compute script version hash prefixed with 'sha-' so it sorts above legacy date strings."""
    return "sha-" + hashlib.sha256(template.encode()).hexdigest()[:12]


def widget_template() -> tuple[str, str]:
    """Return (versioned_template, version), cached by file mtime_ns."""
    global _script_cache
    mtime = WIDGET_SCRIPT.stat().st_mtime_ns
    if not _script_cache or _script_cache[0] != mtime:
        text = WIDGET_SCRIPT.read_text("utf-8")
        version = script_version(text)
        _script_cache = (mtime, text.replace("__SCRIPT_VERSION__", version), version)
    return _script_cache[1], _script_cache[2]


def widget_payload(user: Any) -> dict[str, Any]:
    view = service.timetable_view(user["id"], None)
    _template, version = widget_template()
    payload = widget.build(
        view,
        view.get("week1_monday") if view else None,
        status=user["status"],
        script_version=version,
        changes=service.recent_changes(user["id"]),
        exams=academic.cached_exam_events(user["id"]),
    )
    payload["refresh"] = service.widget_refresh_state(user["id"])
    payload["delegate"] = tokens.widget_fetch_enabled(user["id"])
    payload["poll_after"] = service.widget_poll_after(user["id"])
    return payload


def build_feed_response(user: Any, refresh: int, via: str, delegate: bool) -> JSONResponse:
    presence.mark_user(user["id"], via)
    try:
        service.touch(user["id"])
        if refresh:
            service.push_widget_refresh(user["id"])
        else:
            service.request_if_stale(user["id"])
    except Exception as exc:
        log.warning("record use failed for user %s: %s", user["id"], type(exc).__name__)
    view = service.timetable_view(user["id"], None)
    week1 = view.get("week1_monday") if view else None
    _template, version = widget_template()
    payload = widget.build(
        view,
        week1,
        status=user["status"],
        script_version=version,
        changes=service.recent_changes(user["id"]),
        exams=academic.cached_exam_events(user["id"]),
    )
    try:
        payload["refresh"] = service.widget_refresh_state(user["id"])
    except Exception as exc:
        log.warning("widget refresh state failed for user %s: %s", user["id"], type(exc).__name__)
        payload["refresh"] = {"pending": False, "due": False, "fresh": False}
    task = None
    if via == "widget" and not delegate:
        payload["fetch_key_required"] = tokens.widget_fetch_enabled(user["id"])
    if delegate:
        try:
            task = service.widget_fetch_task(user["id"], pending=bool(payload["refresh"].get("pending")))
        except Exception as exc:
            log.warning("widget fetch task failed for user %s: %s", user["id"], type(exc).__name__)
        if task:
            payload["fetch"] = task
        payload["delegate"] = tokens.widget_fetch_enabled(user["id"])
        payload["poll_after"] = service.widget_poll_after(user["id"])
    caching = "private, no-store" if payload["refresh"].get("pending") or task else "private, max-age=60"
    return JSONResponse(payload, headers={"Cache-Control": caching, **http.WIDGET_HEADERS})


@router.post("/api/widget/rotate")
def widget_rotate(sess: Any = Depends(csrf_protected)) -> dict[str, str | None]:
    return tokens.widget_links(tokens.rotate_widget_token(sess["id"]))


@router.post("/api/widget/fetch-pref")
def widget_fetch_pref(body: WidgetFetchIn, sess: Any = Depends(csrf_protected)) -> dict[str, bool]:
    service.set_widget_fetch(sess["id"], body.enabled)
    return {"widget_fetch": body.enabled}


@router.post("/api/widget/disable")
def widget_disable(sess: Any = Depends(csrf_protected)) -> dict[str, bool]:
    tokens.disable_widget_token(sess["id"])
    return {"ok": True}


@router.get("/api/widget/script")
def widget_script(sess: Any = Depends(current_session)) -> PlainTextResponse:
    token = tokens.widget_token(sess["id"])
    url = tokens.widget_links(token)["widget_url"]
    if not url or not token:
        raise HTTPException(404, "请先生成小组件链接")
    template, _version = widget_template()
    script = template.replace("__WIDGET_URL__", url).replace("__WIDGET_FETCH_KEY__", crypto.widget_fetch_key(token))
    return PlainTextResponse(script, media_type="text/javascript; charset=utf-8", headers={"Cache-Control": "no-store"})


@router.get("/widget/{token}.js")
def widget_script_by_token(token: str) -> PlainTextResponse:
    tokens.widget_user(token)
    template, _version = widget_template()
    return PlainTextResponse(
        template.replace("__WIDGET_URL__", f"{config.PUBLIC_BASE_URL}/widget/{token}.json"),
        media_type="text/javascript; charset=utf-8",
        headers={"Cache-Control": "no-store", **http.WIDGET_HEADERS},
    )


@router.get("/widget/{token}.json")
def widget_feed(token: str, request: Request, refresh: int = Query(0, ge=0, le=1)) -> JSONResponse:
    user = tokens.widget_user(token)
    sent = request.headers.get("x-widget-key", "").encode()
    keyed = hmac.compare_digest(sent, crypto.widget_fetch_key(token).encode())
    return build_feed_response(user, refresh, "widget", delegate=keyed)


@router.post("/widget/{token}/upload")
@router.post("/mobile/{token}/upload")
async def widget_upload(token: str, request: Request) -> JSONResponse:
    user = await asyncio.to_thread(tokens.widget_user, token, request)
    raw = await http.read_bounded_body(request, http.WIDGET_UPLOAD_MAX, "上传内容过大")
    if not await asyncio.to_thread(service.has_active_widget_task, user["id"]):
        raise HTTPException(400, "任务不存在")

    def run() -> dict[str, Any]:
        body = http.parse_json_dict(raw)
        try:
            result = service.accept_widget_upload(user["id"], body)
        except service.WidgetUploadRejected as exc:
            raise HTTPException(400, str(exc)) from None
        except service.UserGone:
            raise HTTPException(404) from None
        fresh = tokens.get_user_status(user["id"])
        return {**result, "widget": widget_payload(fresh)}

    out = await asyncio.to_thread(run)
    return JSONResponse(out, headers={"Cache-Control": "no-store", **http.WIDGET_HEADERS})


@router.post("/widget/{token}/calendar")
def widget_calendar(token: str) -> JSONResponse:
    user = tokens.widget_user(token)
    url = tokens.ensure_ics_token(user["id"])
    if not url:
        raise HTTPException(404)
    return JSONResponse({"ics_url": url}, headers={"Cache-Control": "no-store", **http.WIDGET_HEADERS})
