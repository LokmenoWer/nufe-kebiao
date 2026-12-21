"""Official campus WebVPN routes (course-selection path only)."""
from __future__ import annotations

import re
from typing import Any

from fastapi import APIRouter, Depends, HTTPException

from .. import vpn
from ..core import http
from ..schemas.auth import FlowIn
from ..schemas.vpn import WebVpnLoginIn, WebVpnPreferenceIn, WebVpnSmsIn
from ..security import csrf_protected, current_session

router = APIRouter()


@router.get("/api/webvpn")
def webvpn_status(sess: Any = Depends(current_session)) -> dict[str, Any]:
    return vpn.snapshot(sess["id"])


@router.post("/api/webvpn/login")
async def webvpn_login(body: WebVpnLoginIn, sess: Any = Depends(csrf_protected)) -> dict[str, Any]:
    if not re.fullmatch(r"[0-9A-Za-z]+", body.username):
        raise HTTPException(400, "VPN 学号格式不正确")
    if not http.webvpn_login_by_user.hit(str(sess["id"])):
        raise HTTPException(429, "VPN 登录尝试过于频繁，请 15 分钟后再试")
    return await http.upstream_call(lambda: vpn.login(sess["id"], body.username, body.password))


@router.post("/api/webvpn/preference")
def webvpn_preference(body: WebVpnPreferenceIn, sess: Any = Depends(csrf_protected)) -> dict[str, Any]:
    return vpn.set_enabled(sess["id"], body.enabled)


@router.post("/api/webvpn/sms/send")
async def webvpn_sms_send(body: FlowIn, sess: Any = Depends(csrf_protected)) -> dict[str, Any]:
    return await http.upstream_call(lambda: vpn.send_sms(sess["id"], body.flow_id))


@router.post("/api/webvpn/sms/verify")
async def webvpn_sms_verify(body: WebVpnSmsIn, sess: Any = Depends(csrf_protected)) -> dict[str, Any]:
    return await http.upstream_call(lambda: vpn.verify_sms(sess["id"], body.flow_id, body.code))


@router.post("/api/webvpn/disconnect")
async def webvpn_disconnect(sess: Any = Depends(csrf_protected)) -> dict[str, Any]:
    await http.upstream_call(lambda: vpn.disconnect(sess["id"]))
    return {"ok": True, "webvpn": vpn.snapshot(sess["id"])}
