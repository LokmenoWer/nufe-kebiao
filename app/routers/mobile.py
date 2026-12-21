"""Android mobile app, anonymous telemetry, relay assist, and signed mobile API routes."""
from __future__ import annotations

import asyncio
import hashlib
from typing import Any
from urllib.parse import quote

from fastapi import APIRouter, Depends, HTTPException, Query, Request
from fastapi.responses import JSONResponse

from .. import assist, course_selection, db, mailer, mobile_devices, notify, presence, proxy_subscription, service, vpn
from ..core import http, tokens
from ..schemas.auth import FlowIn
from ..schemas.mobile import AppEnrollIn, AppHeartbeatIn, AssistClaimIn, MobilePairIn
from ..schemas.selection import SelectionPlanIn
from ..schemas.vpn import MobileLocalSubscriptionIn, MobileVpnLoginIn, MobileVpnPreferenceIn, WebVpnSmsIn
from ..security import csrf_protected, current_session
from . import timetable as timetable_router
from . import widget as widget_router

router = APIRouter()


@router.get("/mobile/{token}.json")
def mobile_feed(token: str, request: Request, refresh: int = Query(0, ge=0, le=1)) -> JSONResponse:
    actual_token = tokens.resolve_bearer_token(token, request)
    user = tokens.widget_user(actual_token)
    return widget_router.build_feed_response(
        user, refresh, "mobile", delegate=http.device_signed(user["id"], actual_token, request)
    )


@router.post("/api/mobile/pair")
def mobile_pair_start(sess: Any = Depends(csrf_protected)) -> JSONResponse:
    url = tokens.widget_links(tokens.widget_token(sess["id"]))["mobile_url"]
    if not url:
        raise HTTPException(404, "请先生成链接")
    code = mobile_devices.start_pairing(sess["id"])
    return JSONResponse(
        {"pair_url": f"nufekebiao://setup?url={quote(url, safe='')}&pair={code}", "expires_in": mobile_devices.PAIR_TTL},
        headers={"Cache-Control": "no-store"},
    )


@router.get("/api/mobile/devices")
def mobile_device_list(sess: Any = Depends(current_session)) -> dict[str, Any]:
    return {"devices": mobile_devices.list_devices(sess["id"])}


@router.post("/api/mobile/devices/{device_id}/revoke")
def mobile_device_revoke(device_id: str, sess: Any = Depends(csrf_protected)) -> dict[str, bool]:
    if not mobile_devices.revoke(sess["id"], device_id):
        raise HTTPException(404, "设备不存在")
    return {"ok": True}


@router.post("/mobile/{token}/pair")
def mobile_pair(token: str, body: MobilePairIn, request: Request) -> JSONResponse:
    user = tokens.widget_user(token, request)
    if not http.mobile_pair_by_user.hit(str(user["id"])):
        raise HTTPException(429, "尝试太频繁，请稍后再试")
    device_id = mobile_devices.bind(user["id"], body.code, body.public_key, body.name)
    device = next(d for d in mobile_devices.list_devices(user["id"]) if d["id"] == device_id)
    notify.device_bound(user["id"], device["name"])
    return http.mobile_json({"device_id": device_id})


@router.get("/mobile/{token}/profile")
def mobile_profile(token: str, request: Request) -> JSONResponse:
    user, denied = http.signed_device(token, request)
    if denied is not None or user is None:
        return denied or http.mobile_json({"detail": "设备未绑定或签名无效"})
    student = (service.timetable_view(user["id"], None) or {}).get("student") or {}
    email = notify.snapshot(user["id"]).get("email")
    return http.mobile_json(
        {
            "student": {k: student.get(k) for k in ("name", "code", "department", "major", "adminclass", "grade")},
            "mail": {"bound": bool(email), "email": mailer.mask(email) if email else None},
        }
    )


@router.post("/api/app/heartbeat")
def app_heartbeat(body: AppHeartbeatIn, request: Request) -> dict[str, Any]:
    if not assist.valid_install_id(body.install_id):
        raise HTTPException(400, "安装 id 格式不正确")
    ip = http.client_ip(request)
    if not http.app_heartbeat_by_ip.hit(ip):
        raise HTTPException(429, "请求过于频繁")
    recorded = assist.heartbeat(
        body.install_id, body.version, body.version_code, body.sdk, body.has_timetable, body.assist, allow_new=False
    )
    if not recorded and http.app_new_install_by_ip.hit(ip):
        recorded = assist.heartbeat(
            body.install_id, body.version, body.version_code, body.sdk, body.has_timetable, body.assist
        )
    return {"ok": recorded, "assist_available": assist.ENABLED}


@router.post("/api/assist/claim")
def assist_claim(body: AssistClaimIn, request: Request) -> dict[str, Any]:
    if not assist.valid_install_id(body.install_id):
        raise HTTPException(400, "安装 id 格式不正确")
    if not http.assist_claim_by_ip.hit(http.client_ip(request)) or not http.assist_claim_by_install.hit(body.install_id):
        return {"task": None, "reason": "rate_limited"}
    return assist.claim(body.install_id)


@router.post("/api/assist/exchange")
async def assist_exchange(request: Request) -> dict[str, Any]:
    raw = await http.read_bounded_body(request, http.ASSIST_EXCHANGE_MAX, "内容过大")
    body = http.parse_json_dict(raw)
    if (
        not isinstance(body.get("session"), str)
        or not isinstance(body.get("token"), str)
        or not isinstance(body.get("events", []), list)
    ):
        raise HTTPException(400, "格式不正确")
    events = [e for e in body.get("events", [])[:64] if isinstance(e, dict)]
    out = await asyncio.to_thread(assist.exchange, body["session"][:40], body["token"][:64], events)
    if out is None:
        raise HTTPException(404, "会话不存在")
    return out


@router.post("/api/app/enroll")
async def app_enroll(body: AppEnrollIn, request: Request) -> JSONResponse:
    cookies = service.app_cookies(body.cookies)
    if not any(c["domain"] == "jwxt.nufe.edu.cn" for c in cookies) and not any(c["name"] == "CASTGC" for c in cookies):
        raise HTTPException(400, "没有可用的学校登录状态")
    if not http.app_enroll_by_ip.hit(http.client_ip(request)):
        raise HTTPException(429, "尝试太频繁，请稍后再试")
    mobile_devices._public_key_der(body.public_key)

    def run() -> int:
        try:
            return service.enroll_from_app(cookies, keep_session=body.keep_session)
        except service.LoginRejected as exc:
            raise HTTPException(400, str(exc)) from None
        except service.Busy:
            raise HTTPException(409, "正在刷新，请稍后再试") from None

    uid = await http.upstream_call(run)
    token = await asyncio.to_thread(tokens.ensure_widget_token, uid)
    device_id = await asyncio.to_thread(mobile_devices.bind_verified, uid, body.public_key, body.name)
    await asyncio.to_thread(notify.device_bound, uid, body.name.strip()[:64] or "安卓设备")
    row = tokens.get_user_basic(uid)
    name = service.decrypt_user_name(row["name"], uid) if row else None
    code = row["student_id"] if row else ""
    return http.mobile_json({"token": token, "device_id": device_id, "student": {"code": code, "name": name}})


@router.get("/mobile/{token}/timetable")
def mobile_timetable(token: str, request: Request) -> JSONResponse:
    user, denied = http.signed_device(token, request)
    if denied is not None or user is None:
        return denied or http.mobile_json({"detail": "设备未绑定或签名无效"})
    presence.mark_user(user["id"], "mobile")
    timetable_router.record_use(user["id"])
    return http.mobile_json(service.app_timetable(user["id"]))


@router.get("/mobile/{token}/vpn/local")
def mobile_local_vpn_status(token: str, request: Request) -> JSONResponse:
    user, denied = http.signed_device(token, request)
    if denied is not None or user is None:
        return denied or http.mobile_json({"detail": "设备未绑定或签名无效"})
    return http.mobile_json(proxy_subscription.snapshot(user["id"]))


@router.post("/mobile/{token}/vpn/local")
async def mobile_local_vpn_create(token: str, request: Request) -> JSONResponse:
    user, data, denied = await http.parse_mobile_body(MobileLocalSubscriptionIn, token, request)
    if denied is not None or user is None or data is None:
        return denied or http.mobile_json({"detail": "设备未绑定或签名无效"})
    if not http.proxy_subscription_by_user.hit(str(user["id"])):
        raise HTTPException(429, "订阅生成过于频繁，请稍后再试")
    result = await http.upstream_call(
        lambda: proxy_subscription.create(user["id"], data.source_url.strip(), data.target, "android")
    )
    return http.mobile_json(result)


@router.post("/mobile/{token}/vpn/local/{device_id}/remove")
async def mobile_local_vpn_remove(token: str, device_id: str, request: Request) -> JSONResponse:
    user, body = await http.mobile_write(token, request)
    if isinstance(body, JSONResponse):
        return body
    if user is None:
        return http.mobile_json({"detail": "设备未绑定或签名无效"})
    proxy_subscription.remove(user["id"], device_id)
    return http.mobile_json({"ok": True})


@router.get("/mobile/{token}/vpn")
def mobile_vpn_status(token: str, request: Request) -> JSONResponse:
    user, denied = http.signed_device(token, request)
    if denied is not None or user is None:
        return denied or http.mobile_json({"detail": "设备未绑定或签名无效"})
    return http.mobile_json(vpn.snapshot(user["id"]))


@router.post("/mobile/{token}/vpn/login", response_model=None)
async def mobile_vpn_login(token: str, request: Request) -> dict[str, Any] | JSONResponse:
    user, data, denied = await http.parse_mobile_body(MobileVpnLoginIn, token, request)
    if denied is not None or user is None or data is None:
        return denied or http.mobile_json({"detail": "设备未绑定或签名无效"})
    uid = user["id"]
    student_id = tokens.get_user_student_id(uid)
    if not student_id:
        raise HTTPException(401, "本站会话已失效，请重新登录")
    if not http.webvpn_login_by_user.hit(str(uid)):
        raise HTTPException(429, "VPN 登录尝试过于频繁，请 15 分钟后再试")
    return await http.upstream_call(lambda: vpn.login(uid, student_id, data.password))


@router.post("/mobile/{token}/vpn/preference")
async def mobile_vpn_preference(token: str, request: Request) -> JSONResponse:
    user, data, denied = await http.parse_mobile_body(MobileVpnPreferenceIn, token, request)
    if denied is not None or user is None or data is None:
        return denied or http.mobile_json({"detail": "设备未绑定或签名无效"})
    return http.mobile_json(vpn.set_enabled(user["id"], data.enabled))


@router.post("/mobile/{token}/vpn/sms/send")
async def mobile_vpn_sms_send(token: str, request: Request) -> JSONResponse:
    user, data, denied = await http.parse_mobile_body(FlowIn, token, request)
    if denied is not None or user is None or data is None:
        return denied or http.mobile_json({"detail": "设备未绑定或签名无效"})
    return http.mobile_json(await http.upstream_call(lambda: vpn.send_sms(user["id"], data.flow_id)))


@router.post("/mobile/{token}/vpn/sms/verify")
async def mobile_vpn_sms_verify(token: str, request: Request) -> JSONResponse:
    user, data, denied = await http.parse_mobile_body(WebVpnSmsIn, token, request)
    if denied is not None or user is None or data is None:
        return denied or http.mobile_json({"detail": "设备未绑定或签名无效"})
    return http.mobile_json(await http.upstream_call(lambda: vpn.verify_sms(user["id"], data.flow_id, data.code)))


@router.post("/mobile/{token}/vpn/disconnect")
async def mobile_vpn_disconnect(token: str, request: Request) -> JSONResponse:
    user, denied = http.signed_device(token, request)
    if denied is not None or user is None:
        return denied or http.mobile_json({"detail": "设备未绑定或签名无效"})
    await http.upstream_call(lambda: vpn.disconnect(user["id"]))
    return http.mobile_json({"ok": True, "webvpn": vpn.snapshot(user["id"])})


@router.get("/mobile/{token}/course-selection/turns")
async def mobile_selection_turns(token: str, request: Request) -> JSONResponse:
    user, denied = http.signed_device(token, request)
    if denied is not None or user is None:
        return denied or http.mobile_json({"detail": "设备未绑定或签名无效"})
    return http.mobile_json(await http.upstream_call(lambda: course_selection.turns(user["id"])))


@router.get("/mobile/{token}/course-selection/turns/{turn_id}/lessons")
async def mobile_selection_lessons(
    token: str,
    turn_id: int,
    request: Request,
    student_id: int = Query(ge=1),
    scope: str | None = Query(default=None, max_length=20),
) -> JSONResponse:
    user, denied = http.signed_device(token, request)
    if denied is not None or user is None:
        return denied or http.mobile_json({"detail": "设备未绑定或签名无效"})
    return http.mobile_json(
        await http.upstream_call(lambda: course_selection.lessons(user["id"], student_id, turn_id, scope=scope))
    )


@router.get("/mobile/{token}/course-selection/plans")
def mobile_selection_plans(token: str, request: Request) -> JSONResponse:
    user, denied = http.signed_device(token, request)
    if denied is not None or user is None:
        return denied or http.mobile_json({"detail": "设备未绑定或签名无效"})
    return http.mobile_json({"plans": course_selection.plans(user["id"]), "server_time": db.now()})


@router.post("/mobile/{token}/course-selection/plans")
async def mobile_selection_save(token: str, request: Request) -> JSONResponse:
    user, data, denied = await http.parse_mobile_body(SelectionPlanIn, token, request)
    if denied is not None or user is None or data is None:
        return denied or http.mobile_json({"detail": "设备未绑定或签名无效"})
    if any(x < 1 for x in data.lesson_ids):
        raise HTTPException(422, "课程参数不正确")
    result = await http.upstream_call(
        lambda: course_selection.save_plan(
            user["id"],
            data.student_id,
            data.turn_id,
            data.lesson_ids,
            data.mode,
            data.monitor_first,
            data.auto_drop,
        )
    )
    return http.mobile_json(result)


@router.post("/mobile/{token}/course-selection/plans/{plan_id}/cancel")
async def mobile_selection_cancel(token: str, plan_id: int, request: Request) -> JSONResponse:
    user, body = await http.mobile_write(token, request)
    if isinstance(body, JSONResponse):
        return body
    if user is None:
        return http.mobile_json({"detail": "设备未绑定或签名无效"})
    course_selection.cancel_plan(user["id"], plan_id)
    return http.mobile_json({"ok": True})


@router.post("/mobile/{token}/course-selection/plans/{plan_id}/run")
async def mobile_selection_run(token: str, plan_id: int, request: Request) -> JSONResponse:
    user, body = await http.mobile_write(token, request)
    if isinstance(body, JSONResponse):
        return body
    if user is None:
        return http.mobile_json({"detail": "设备未绑定或签名无效"})
    result = course_selection.enqueue(plan_id, user["id"], manual=True)
    if not result:
        raise HTTPException(409, "计划正在执行或当前状态不可执行")
    return http.mobile_json(result)


@router.post("/mobile/{token}/push")
async def mobile_push(token: str, request: Request) -> JSONResponse:
    raw = await http.read_bounded_body(request, http.DEVICE_PUSH_MAX, "内容过大")
    body_hash = hashlib.sha256(raw).hexdigest()
    user, denied = await asyncio.to_thread(http.signed_device, token, request, body_hash)
    if denied is not None or user is None:
        return denied or http.mobile_json({"detail": "设备未绑定或签名无效"})
    body = http.parse_json_dict(raw)

    def run() -> dict[str, Any]:
        try:
            return service.accept_device_push(user["id"], body)
        except service.DevicePushRejected as exc:
            raise HTTPException(400, str(exc)) from None
        except service.UserGone:
            raise HTTPException(404) from None

    return http.mobile_json(await asyncio.to_thread(run))


@router.get("/mobile/{token}/links")
def mobile_links(token: str, request: Request) -> JSONResponse:
    actual_token = tokens.resolve_bearer_token(token, request)
    user, denied = http.signed_device(token, request)
    if denied is not None or user is None:
        return denied or http.mobile_json({"detail": "设备未绑定或签名无效"})
    ics_link = tokens.ensure_ics_token(user["id"])
    row = tokens.get_mobile_hosting_info(user["id"])
    hosted = bool(row and row["hosted"])
    cred_mode = row["cred_mode"] if row else ""
    base = http.config.PUBLIC_BASE_URL
    return http.mobile_json(
        {
            "widget_url": f"{base}/widget/{actual_token}.json",
            "script_url": f"{base}/widget/{actual_token}.js",
            "ics_url": ics_link,
            "webcal_url": ics_link.replace("https://", "webcal://", 1).replace("http://", "webcal://", 1)
            if ics_link
            else None,
            "server_refresh": hosted or cred_mode == "password",
            "last_success_at": row["last_success_at"] if row else None,
        }
    )


@router.post("/mobile/{token}/forget-session")
def mobile_forget_session(token: str, request: Request) -> JSONResponse:
    user, denied = http.signed_device(token, request)
    if denied is not None or user is None:
        return denied or http.mobile_json({"detail": "设备未绑定或签名无效"})
    service.forget_session_from_app(user["id"])
    return http.mobile_json({"ok": True})


@router.post("/mobile/{token}/leave")
def mobile_leave(token: str, request: Request) -> JSONResponse:
    user, denied = http.signed_device(token, request)
    if denied is not None or user is None:
        return denied or http.mobile_json({"detail": "设备未绑定或签名无效"})
    service.leave_from_app(user["id"], request.headers.get("x-device-id", ""))
    return http.mobile_json({"ok": True})
