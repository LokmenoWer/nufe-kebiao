"""Application assembly: lifespan, middleware, exception handlers, routers, and hot-reload gateway."""
from __future__ import annotations

import asyncio
import logging
from contextlib import asynccontextmanager
from typing import Any

import requests
from fastapi import FastAPI, Request
from fastapi.exceptions import RequestValidationError
from fastapi.responses import JSONResponse, PlainTextResponse, RedirectResponse
from fastapi.staticfiles import StaticFiles
from starlette.middleware.gzip import GZipMiddleware

from . import admin, db, mailer, presence, reloader, scheduler, vpn, vpn_tunnel
from .config import FORCE_HTTPS, PUBLIC_BASE_URL, ROOT, SCHEDULER_ENABLED, TRUST_FORWARDED_FOR
from .core import http
from .core.errors import AppError
from .core.http import (
    MAX_REQUEST_BODY,
    WIDGET_UPLOAD_MAX,
    RedactTokenPaths,
    admin_login_by_ip,
    app_enroll_by_ip,
    mobile_pair_by_user,
    webvpn_login_by_user,
)
from .core.http import safe_log_path as _safe_log_path
from .core.state import preserve_value
from .routers import (
    academic as academic_router,
)
from .routers import (
    admin as admin_router,
)
from .routers import (
    auth as auth_router,
)
from .routers import (
    email as email_router,
)
from .routers import (
    mobile as mobile_router,
)
from .routers import (
    proxy as proxy_router,
)
from .routers import (
    public as public_router,
)
from .routers import (
    selection as selection_router,
)
from .routers import (
    timetable as timetable_router,
)
from .routers import (
    vpn as vpn_router,
)
from .routers import (
    widget as widget_router,
)
from .security import origin_ok

logging.basicConfig(level=logging.INFO, format="%(asctime)s %(levelname)s %(name)s: %(message)s")
logging.getLogger("urllib3").setLevel(logging.WARNING)
log = logging.getLogger("kebiao.web")

# Backwards-compatible aliases used by tests and external callers
_RedactTokenPaths = RedactTokenPaths
_asset_version = public_router.asset_version
_ALL_ROUTERS = (
    auth_router.router,
    timetable_router.router,
    academic_router.router,
    vpn_router.router,
    proxy_router.router,
    selection_router.router,
    email_router.router,
    widget_router.router,
    mobile_router.router,
    admin_router.router,
    public_router.router,
)
__all__ = [
    "MAX_REQUEST_BODY",
    "TRUST_FORWARDED_FOR",
    "_RedactTokenPaths",
    "_asset_version",
    "_client_ip",
    "_safe_log_path",
    "admin_login_by_ip",
    "app",
    "app_enroll_by_ip",
    "mobile_pair_by_user",
    "vpn",
    "webvpn_login_by_user",
]

http.install_access_log_redaction()
admin.install_log_capture()


def _client_ip(request: Request) -> str:
    """Resolve client IP, honoring module-level TRUST_FORWARDED_FOR (test-patchable)."""
    if TRUST_FORWARDED_FOR:
        hops = [p.strip() for p in request.headers.get("x-forwarded-for", "").split(",") if p.strip()]
        if hops:
            return hops[-1]
    return request.client.host if request.client else "?"


@asynccontextmanager
async def lifespan(_app: FastAPI):
    admin.install_log_capture()
    db.init()
    mailer.start()
    scheduler.start(refresh=SCHEDULER_ENABLED)
    reloader.install_signal_handler()
    reloader.start_watcher()
    try:
        yield
    finally:
        reloader.stop_watcher()
        scheduler.stop()
        mailer.stop()
        vpn_tunnel.stop_all()
        http.shutdown_upstream()


class ReloadableApp:
    """ASGI gateway keeping a stable app reference while atomically swapping FastAPI instances on reload."""

    def __init__(self, target: FastAPI) -> None:
        self._target = target

    def set_target(self, target: FastAPI) -> None:
        self._target = target

    async def __call__(self, scope: Any, receive: Any, send: Any) -> None:
        if not reloader._swapping_done.is_set():
            await asyncio.to_thread(reloader.wait_if_swapping)
        if scope.get("type") == "http":
            token = reloader.enter_request()
            try:
                await self._target(scope, receive, send)
            finally:
                reloader.exit_request(token)
        else:
            await self._target(scope, receive, send)

    def __getattr__(self, name: str) -> Any:
        return getattr(self._target, name)


class _CompressFrontend:
    """Compress HTML and static assets only; skip /api responses to avoid BREACH over CSRF tokens."""

    def __init__(self, app: Any) -> None:
        self.app = app
        self.gzip = GZipMiddleware(app, minimum_size=1024)

    async def __call__(self, scope: Any, receive: Any, send: Any) -> None:
        path = scope.get("path", "") if scope["type"] == "http" else ""
        if path == "/" or path.startswith(("/assets/", "/static/")):
            return await self.gzip(scope, receive, send)
        return await self.app(scope, receive, send)


def _security_headers(path: str, resp: Any) -> None:
    resp.headers["X-Content-Type-Options"] = "nosniff"
    resp.headers["Referrer-Policy"] = "no-referrer"
    resp.headers["X-Frame-Options"] = "DENY"
    resp.headers["Cross-Origin-Opener-Policy"] = "same-origin"
    resp.headers["Cross-Origin-Resource-Policy"] = "same-origin"
    resp.headers["X-Permitted-Cross-Domain-Policies"] = "none"
    resp.headers["Permissions-Policy"] = "camera=(), microphone=(), geolocation=(), payment=(), usb=()"
    csp = (
        "default-src 'self'; img-src 'self' data:; style-src 'self'; script-src 'self'; "
        "connect-src 'self'; font-src 'self'; manifest-src 'self'; worker-src 'none'; "
        "frame-ancestors 'none'; base-uri 'none'; object-src 'none'; form-action 'self'; "
        "require-trusted-types-for 'script'; trusted-types 'none'"
    )
    if FORCE_HTTPS:
        resp.headers["Strict-Transport-Security"] = "max-age=31536000"
        csp += "; upgrade-insecure-requests"
    resp.headers["Content-Security-Policy"] = csp
    if path.startswith("/api/"):
        resp.headers["Cache-Control"] = "no-store"
    elif path.startswith("/static/"):
        resp.headers["Cache-Control"] = "public, max-age=0, must-revalidate"


async def _security_middleware(request: Request, call_next: Any) -> Any:
    path = request.url.path
    if path in ("/static/index.html", "/static/dist/index.html", "/static/admin.html"):
        return PlainTextResponse("Not Found", status_code=404)
    if FORCE_HTTPS and request.url.scheme != "https":
        target = PUBLIC_BASE_URL + path + (f"?{request.url.query}" if request.url.query else "")
        return RedirectResponse(target, 308)
    if request.method not in ("GET", "HEAD", "OPTIONS"):
        rejection = await _guard_write_request(request, path)
        if rejection is not None:
            return rejection
    if path == "/" or (
        path.startswith("/api/") and not path.startswith(("/api/admin/", "/api/app/", "/api/assist/"))
    ):
        presence.mark_visitor(_client_ip(request))
    resp = await call_next(request)
    _security_headers(path, resp)
    return resp


async def _guard_write_request(request: Request, path: str) -> JSONResponse | None:
    if not origin_ok(request) and not http.is_token_post(request):
        return JSONResponse({"detail": "非法来源"}, 403)
    max_body = WIDGET_UPLOAD_MAX if path.endswith("/upload") else MAX_REQUEST_BODY
    size = request.headers.get("content-length")
    if size is not None and (not size.isdigit() or int(size) > max_body):
        return JSONResponse({"detail": "请求体过大"}, 413)
    if not path.endswith(("/upload", "/push")) and path != "/api/assist/exchange":
        raw = bytearray()
        async for chunk in request.stream():
            raw += chunk
            if len(raw) > max_body:
                return JSONResponse({"detail": "请求体过大"}, 413)
        request._body = bytes(raw)
    return None


def _register_exception_handlers(instance: FastAPI) -> None:
    @instance.exception_handler(AppError)
    async def app_error_handler(_request: Request, exc: AppError) -> JSONResponse:
        return JSONResponse({"detail": str(exc)}, status_code=exc.status, headers=exc.headers)

    @instance.exception_handler(Exception)
    async def unhandled_exception(request: Request, exc: Exception) -> JSONResponse:
        log.error("unhandled error on %s: %s", _safe_log_path(request.url.path), type(exc).__name__)
        return JSONResponse({"detail": "服务内部错误，请稍后重试"}, status_code=500)

    @instance.exception_handler(requests.RequestException)
    async def upstream_exception(request: Request, exc: requests.RequestException) -> JSONResponse:
        log.warning("upstream error on %s: %s", _safe_log_path(request.url.path), type(exc).__name__)
        retry_after = getattr(exc, "retry_after", None)
        headers = {"Retry-After": str(retry_after)} if retry_after else None
        return JSONResponse({"detail": "学校服务器暂时无法访问，请稍后再试"}, status_code=503, headers=headers)

    @instance.exception_handler(RequestValidationError)
    async def validation_exception(_request: Request, _exc: RequestValidationError) -> JSONResponse:
        return JSONResponse({"detail": "请求参数不正确"}, status_code=422)


def _create_fastapi_app() -> FastAPI:
    instance = FastAPI(lifespan=lifespan, docs_url=None, redoc_url=None, openapi_url=None)
    _register_exception_handlers(instance)
    instance.middleware("http")(_security_middleware)
    instance.add_middleware(_CompressFrontend)
    for r in _ALL_ROUTERS:
        instance.include_router(r)
    instance.mount("/static", StaticFiles(directory=ROOT / "static"), name="static")
    return instance


_gateway: ReloadableApp | None = preserve_value(globals(), "_gateway", None)
_fastapi_app = _create_fastapi_app()

if _gateway is None:
    _gateway = ReloadableApp(_fastapi_app)
else:
    _gateway.__class__ = ReloadableApp
    _gateway.set_target(_fastapi_app)

app: Any = _gateway
