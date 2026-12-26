"""Authentication, multi-step login flows, credentials, and account deletion routes."""
from __future__ import annotations

import base64
import re
from collections.abc import Callable
from typing import Any

from fastapi import APIRouter, Depends, HTTPException, Request, Response

from .. import cas, service
from ..academic_ops import mobile
from ..core import http
from ..schemas.auth import CaptchaIn, FlowIn, LoginIn, QrStartIn, SliderIn, SmsVerifyIn
from ..security import (
    captcha_refresh_by_flow,
    captcha_refresh_by_ip,
    clear_device_hint,
    clear_session_cookie,
    create_session,
    csrf_protected,
    destroy_all_sessions,
    destroy_session,
    device_hint_uid,
    login_by_ip,
    login_by_student,
    set_device_hint,
)

router = APIRouter()


def _num(v: float) -> int | float:
    return int(v) if float(v).is_integer() else v


def _slider_payload(flow_id: str) -> dict[str, Any]:
    challenge = service.login_slider_challenge(flow_id)
    (big, big_type), (small, small_type) = challenge["big"], challenge["small"]
    return {
        "background": f"data:{big_type};base64,{base64.b64encode(big).decode()}",
        "piece": f"data:{small_type};base64,{base64.b64encode(small).decode()}",
        "width": cas.SLIDER_CANVAS_WIDTH,
        "height": cas.SLIDER_CANVAS_HEIGHT,
    }


def _qr_data_url(flow_id: str) -> str:
    img, ctype = service.login_qr_image(flow_id)
    return f"data:{ctype};base64,{base64.b64encode(img).decode()}"


def _captcha_data_url(flow_id: str) -> str:
    img, ctype = service.login_captcha_image(flow_id)
    return f"data:{ctype};base64,{base64.b64encode(img).decode()}"


def _login_result(step: Callable[[], dict[str, Any]], response: Response) -> dict[str, Any]:
    """Normalize multi-step login responses: create session on completion, attach challenge assets otherwise."""
    try:
        r = step()
    except service.LoginRejected as exc:
        raise HTTPException(400, str(exc)) from None
    if "uid" in r:
        csrf = create_session(response, r["uid"], r.get("keep_login", False))
        set_device_hint(response, r["uid"])
        return {"ok": True, "csrf": csrf}
    try:
        if r["need"] == "captcha":
            r["captcha_image"] = _captcha_data_url(r["flow_id"])
        elif r["need"] == "slider":
            r["slider"] = _slider_payload(r["flow_id"])
    except service.LoginRejected as exc:
        raise HTTPException(400, str(exc)) from None
    return {"ok": False, **r}


def _check_refresh_rate(request: Request, flow_id: str) -> None:
    if not captcha_refresh_by_ip.hit(http.client_ip(request)) or not captcha_refresh_by_flow.hit(flow_id):
        raise HTTPException(429, "刷新过于频繁，请稍后再试")


@router.post("/api/login")
async def login(body: LoginIn, request: Request, response: Response) -> dict[str, Any]:
    if not body.agree_terms:
        raise HTTPException(400, "请先阅读并同意使用说明")
    if not re.fullmatch(r"[0-9A-Za-z]+", body.student_id):
        raise HTTPException(400, "学号格式不正确")
    ip = http.client_ip(request)
    if not login_by_ip.hit(ip) or not login_by_student.hit(body.student_id):
        raise HTTPException(429, "尝试过于频繁，请 15 分钟后再试（避免触发学校账号锁定）")
    return await http.upstream_call(
        lambda: _login_result(
            lambda: service.login_start(body.student_id, body.password, body.remember_password, body.keep_login),
            response,
        )
    )


@router.post("/api/login/qr/start")
async def login_qr_start(body: QrStartIn, request: Request, response: Response) -> dict[str, Any]:
    if not body.agree_terms:
        raise HTTPException(400, "请先阅读并同意使用说明")
    if not login_by_ip.hit(http.client_ip(request)):
        raise HTTPException(429, "尝试过于频繁，请 15 分钟后再试")
    hint = device_hint_uid(request)

    def run() -> dict[str, Any]:
        r = _login_result(lambda: service.login_qr_start(body.keep_login, hint), response)
        if r.get("need") == "qr":
            r["qr_image"] = _qr_data_url(r["flow_id"])
        return r

    return await http.upstream_call(run)


@router.post("/api/login/qr/poll")
def login_qr_poll(body: FlowIn, response: Response) -> dict[str, Any]:
    return _login_result(lambda: service.login_qr_poll(body.flow_id), response)


@router.post("/api/login/qr/refresh")
async def login_qr_refresh(body: FlowIn, request: Request, response: Response) -> dict[str, Any]:
    _check_refresh_rate(request, body.flow_id)

    def run() -> dict[str, Any]:
        r = _login_result(lambda: service.login_qr_refresh(body.flow_id), response)
        if r.get("need") == "qr":
            r["qr_image"] = _qr_data_url(r["flow_id"])
        return r

    return await http.upstream_call(run)


@router.post("/api/login/cancel")
def login_cancel(body: FlowIn) -> dict[str, bool]:
    service.login_cancel(body.flow_id)
    return {"ok": True}


@router.post("/api/login/captcha")
async def login_captcha(body: CaptchaIn, response: Response) -> dict[str, Any]:
    return await http.upstream_call(
        lambda: _login_result(lambda: service.login_submit_captcha(body.flow_id, body.captcha), response)
    )


@router.post("/api/login/captcha-image")
async def login_captcha_image(body: FlowIn, request: Request) -> dict[str, str]:
    _check_refresh_rate(request, body.flow_id)

    def run() -> dict[str, str]:
        try:
            return {"captcha_image": _captcha_data_url(body.flow_id)}
        except service.LoginRejected as exc:
            raise HTTPException(400, str(exc)) from None

    return await http.upstream_call(run)


@router.post("/api/login/slider")
async def login_slider(body: SliderIn, response: Response) -> dict[str, Any]:
    tracks = [{"a": _num(t.a), "b": _num(t.b), "c": t.c} for t in body.tracks]
    return await http.upstream_call(
        lambda: _login_result(
            lambda: service.login_submit_slider(body.flow_id, body.canvas_length, _num(body.move_length), tracks),
            response,
        )
    )


@router.post("/api/login/slider/refresh")
async def login_slider_refresh(body: FlowIn, request: Request) -> dict[str, Any]:
    _check_refresh_rate(request, body.flow_id)

    def run() -> dict[str, Any]:
        try:
            return {"slider": _slider_payload(body.flow_id)}
        except service.LoginRejected as exc:
            raise HTTPException(400, str(exc)) from None

    return await http.upstream_call(run)


@router.post("/api/login/sms/send")
async def login_sms_send(body: FlowIn) -> dict[str, Any]:
    def run() -> dict[str, Any]:
        try:
            return service.login_send_sms(body.flow_id)
        except service.LoginRejected as exc:
            raise HTTPException(400, str(exc)) from None

    return await http.upstream_call(run)


@router.post("/api/login/sms/verify")
async def login_sms_verify(body: SmsVerifyIn, response: Response) -> dict[str, Any]:
    return await http.upstream_call(
        lambda: _login_result(lambda: service.login_verify_sms(body.flow_id, body.code, body.trust_device), response)
    )


@router.post("/api/logout")
def logout(request: Request, response: Response, _s: Any = Depends(csrf_protected)) -> dict[str, bool]:
    mobile.forget(_s["id"], _s["csrf"])
    destroy_session(request, response)
    return {"ok": True}


@router.post("/api/logout-all")
def logout_all(response: Response, sess: Any = Depends(csrf_protected)) -> dict[str, bool]:
    mobile.forget(sess["id"])
    destroy_all_sessions(sess["id"], response)
    return {"ok": True}


@router.post("/api/credentials/forget")
def forget(sess: Any = Depends(csrf_protected)) -> dict[str, bool]:
    service.forget_password(sess["id"])
    return {"ok": True}


@router.post("/api/account/delete")
def delete_account(response: Response, sess: Any = Depends(csrf_protected)) -> dict[str, bool]:
    mobile.forget(sess["id"])
    service.delete_user(sess["id"])
    clear_session_cookie(response)
    clear_device_hint(response)
    return {"ok": True}
