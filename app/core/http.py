"""Shared HTTP helpers, upstream executor, access-log redaction, and rate limiters."""
from __future__ import annotations

import asyncio
import contextvars
import hashlib
import json
import logging
import sys
from collections.abc import Callable
from concurrent.futures import ThreadPoolExecutor
from typing import Any, TypeVar

from fastapi import HTTPException, Request
from fastapi.responses import JSONResponse
from pydantic import BaseModel

from .. import config, db, mobile_devices
from ..polite import MAX_CONCURRENCY
from ..security import RateLimiter
from .state import preserve
from .tokens import resolve_bearer_token, widget_user

T = TypeVar("T")
M = TypeVar("M", bound=BaseModel)

TOKEN_PATHS = (
    "/ics/", "/widget/", "/mobile/", "/proxy-sub/", "/local-vpn/",
    "/kebiao/ics/", "/kebiao/widget/", "/kebiao/mobile/", "/kebiao/proxy-sub/", "/kebiao/local-vpn/",
)
WIDGET_HEADERS: dict[str, str] = {"X-Robots-Tag": "noindex, nofollow, noarchive"}
EMPTY_BODY_SHA256 = hashlib.sha256(b"").hexdigest()
MAX_REQUEST_BODY = 1024 * 1024
WIDGET_UPLOAD_MAX = 4 * 1024 * 1024
DEVICE_PUSH_MAX = 1024 * 1024
ASSIST_EXCHANGE_MAX = 1024 * 1024
APP_POSTS = frozenset({"/api/app/heartbeat", "/api/app/enroll", "/api/assist/claim", "/api/assist/exchange"})


def safe_log_path(path: str) -> str:
    """Redact bearer-like token paths from logs so subscription links never leak."""
    prefix_path = path.split("?", 1)[0]
    for prefix in TOKEN_PATHS:
        if prefix_path.startswith(prefix):
            return f"{prefix}<redacted>"
    return path


class _RedactTokenPaths(logging.Filter):
    """Filter uvicorn access logs to mask token-bearing URL paths."""

    def filter(self, record: logging.LogRecord) -> bool:
        if isinstance(record.args, tuple):
            record.args = tuple(safe_log_path(arg) if isinstance(arg, str) else arg for arg in record.args)
        return True


RedactTokenPaths = _RedactTokenPaths


def install_access_log_redaction() -> None:
    access_logger = logging.getLogger("uvicorn.access")
    old_filters = [f for f in access_logger.filters if type(f).__name__ == "_RedactTokenPaths"]
    access_logger.addFilter(_RedactTokenPaths())
    for old in old_filters:
        access_logger.removeFilter(old)


_upstream: ThreadPoolExecutor = preserve(
    globals(),
    "_upstream",
    lambda: ThreadPoolExecutor(max_workers=MAX_CONCURRENCY, thread_name_prefix="upstream"),
)


async def upstream_call(fn: Callable[[], T]) -> T:
    """Run upstream school I/O on a dedicated executor so local reads never starve."""
    global _upstream
    if getattr(_upstream, "_shutdown", False):
        _upstream = ThreadPoolExecutor(max_workers=MAX_CONCURRENCY, thread_name_prefix="upstream")
    loop = asyncio.get_running_loop()
    ctx = contextvars.copy_context()
    return await loop.run_in_executor(_upstream, lambda: ctx.run(fn))


def shutdown_upstream() -> None:
    _upstream.shutdown(wait=False, cancel_futures=True)


def client_ip(request: Request) -> str:
    main_mod = sys.modules.get("app.main")
    if main_mod is not None:
        custom = getattr(main_mod, "_client_ip", None)
        if callable(custom):
            return str(custom(request))
    if config.TRUST_FORWARDED_FOR:
        hops = [p.strip() for p in request.headers.get("x-forwarded-for", "").split(",") if p.strip()]
        if hops:
            return hops[-1]
    return request.client.host if request.client else "?"


def is_token_post(request: Request) -> bool:
    """Token-authenticated client POSTs without Origin header are exempt from browser CSRF checks."""
    path = request.url.path
    return (
        request.method == "POST"
        and not request.headers.get("origin")
        and (
            (path.startswith("/widget/") and path.endswith(("/upload", "/calendar")))
            or (path.startswith("/mobile/") and path.endswith(("/pair", "/upload", "/leave", "/push", "/forget-session")))
            or (path.startswith("/mobile/") and "/course-selection/" in path)
            or (path.startswith("/mobile/") and "/vpn/" in path)
            or path in ("/local-vpn/pair", "/local-vpn/heartbeat")
            or path.startswith("/assistant/")
            or path in APP_POSTS
        )
    )


async def read_bounded_body(request: Request, max_bytes: int, too_large_detail: str = "内容过大") -> bytes:
    """Stream request body up to max_bytes, raising 413 early if oversized."""
    size = request.headers.get("content-length") or "0"
    if not size.isdigit() or int(size) > max_bytes:
        raise HTTPException(413, too_large_detail)
    raw = bytearray()
    async for chunk in request.stream():
        raw += chunk
        if len(raw) > max_bytes:
            raise HTTPException(413, too_large_detail)
    return bytes(raw)


def parse_json_dict(raw: bytes, error_detail: str = "格式不正确") -> dict[str, Any]:
    try:
        body = json.loads(raw)
    except ValueError:
        raise HTTPException(400, error_detail) from None
    if not isinstance(body, dict):
        raise HTTPException(400, error_detail)
    return body


def mobile_json(data: Any) -> JSONResponse:
    return JSONResponse(data, headers={"Cache-Control": "no-store", **WIDGET_HEADERS})


def device_signed(uid: int, token: str, request: Request) -> bool:
    h = request.headers
    nonce = h.get("x-device-nonce", "")
    try:
        mobile_devices.authenticate(
            uid,
            token,
            h.get("x-device-id", ""),
            h.get("x-device-time", ""),
            h.get("x-device-signature", ""),
            method=request.method,
            path=request.url.path,
            body_hash=EMPTY_BODY_SHA256,
            nonce=nonce,
        )
    except mobile_devices.AuthError:
        return False
    return True


def signed_device(token: str, request: Request, body_hash: str | None = None) -> tuple[Any | None, JSONResponse | None]:
    """Authenticate a signed /mobile/{token}/... request; returns (user, None) or (None, 401 JSONResponse)."""
    actual_token = resolve_bearer_token(token, request)
    user = widget_user(actual_token)
    h = request.headers
    nonce = h.get("x-device-nonce", "")
    bh = body_hash if body_hash is not None else EMPTY_BODY_SHA256
    try:
        mobile_devices.authenticate(
            user["id"],
            actual_token,
            h.get("x-device-id", ""),
            h.get("x-device-time", ""),
            h.get("x-device-signature", ""),
            method=request.method,
            path=request.url.path,
            body_hash=bh,
            nonce=nonce,
        )
    except mobile_devices.AuthError as exc:
        body: dict[str, Any] = {"detail": "设备未绑定或签名无效"}
        if exc.skew:
            body["server_time"] = int(db.now())
        return None, JSONResponse(body, status_code=401, headers={"Cache-Control": "no-store", **WIDGET_HEADERS})
    return user, None


async def mobile_write(token: str, request: Request) -> tuple[Any | None, dict[str, Any] | JSONResponse | None]:
    raw = await request.body()
    user, denied = signed_device(token, request, hashlib.sha256(raw).hexdigest())
    if denied is not None:
        return None, denied
    if not raw:
        return user, None
    return user, parse_json_dict(raw)


async def parse_mobile_body(
    model_cls: type[M], token: str, request: Request
) -> tuple[Any | None, M | None, JSONResponse | None]:
    """Authenticate a signed mobile POST and parse/validate its JSON payload into model_cls."""
    user, body = await mobile_write(token, request)
    if isinstance(body, JSONResponse):
        return None, None, body
    if body is None:
        raise HTTPException(422, "请求参数不正确")
    try:
        return user, model_cls(**body), None
    except ValueError:
        raise HTTPException(422, "请求参数不正确") from None


# Shared rate limiters preserved across in-process hot reloads
webvpn_login_by_user = RateLimiter(5, 900, prev=globals().get("webvpn_login_by_user"))
local_pair_by_ip = RateLimiter(20, 900, prev=globals().get("local_pair_by_ip"))
proxy_subscription_by_user = RateLimiter(10, 900, prev=globals().get("proxy_subscription_by_user"))
mobile_pair_by_user = RateLimiter(20, 900, prev=globals().get("mobile_pair_by_user"))
admin_login_by_ip = RateLimiter(5, 900, prev=globals().get("admin_login_by_ip"))
app_heartbeat_by_ip = RateLimiter(60, 3600, prev=globals().get("app_heartbeat_by_ip"))
app_new_install_by_ip = RateLimiter(10, 86400, prev=globals().get("app_new_install_by_ip"))
assist_claim_by_install = RateLimiter(20, 3600, prev=globals().get("assist_claim_by_install"))
assist_claim_by_ip = RateLimiter(60, 3600, prev=globals().get("assist_claim_by_ip"))
app_enroll_by_ip = RateLimiter(10, 3600, prev=globals().get("app_enroll_by_ip"))
