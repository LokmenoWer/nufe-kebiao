"""Administrator panel HTML and API routes."""
from __future__ import annotations

import logging
from typing import Any

from fastapi import APIRouter, Depends, HTTPException, Query, Request, Response
from fastapi.responses import HTMLResponse

from .. import admin, config, reloader, service
from ..core import http
from ..schemas.admin import AdminLoginIn, AdminRefreshIn
from . import public

log = logging.getLogger("kebiao.web.admin")
router = APIRouter()


@router.get("/admin")
def admin_page() -> HTMLResponse:
    if not admin.ENABLED:
        raise HTTPException(404)
    html = (config.ROOT / "static" / "admin.html").read_text("utf-8").replace(
        "{{assets}}", f"assets/{public.asset_version()}"
    )
    return HTMLResponse(html, headers={"Cache-Control": "no-store", "X-Robots-Tag": "noindex, nofollow"})


@router.post("/api/admin/login")
def admin_login(body: AdminLoginIn, request: Request, response: Response) -> dict[str, str]:
    if not admin.ENABLED:
        raise HTTPException(404)
    ip = http.client_ip(request)
    if not http.admin_login_by_ip.hit(ip) or not admin.login_allowed(ip):
        raise HTTPException(429, "尝试过于频繁，请 15 分钟后再试")
    if not admin.verify_password(body.password, admin.ADMIN_PASSWORD_HASH):
        admin.record_login_attempt(ip, ok=False)
        log.warning("admin login failed from %s", ip)
        raise HTTPException(401, "密码错误")
    admin.record_login_attempt(ip, ok=True)
    log.info("admin login from %s", ip)
    return {"csrf": admin.login(response)}


@router.post("/api/admin/logout")
def admin_logout(request: Request, response: Response, _csrf: Any = Depends(admin.admin_csrf)) -> dict[str, bool]:
    admin.logout(request, response)
    return {"ok": True}


@router.get("/api/admin/me")
def admin_me(csrf: str = Depends(admin.current_admin)) -> dict[str, str]:
    return {"csrf": csrf}


@router.get("/api/admin/overview")
def admin_overview(_csrf: Any = Depends(admin.current_admin)) -> dict[str, Any]:
    return admin.overview()


@router.get("/api/admin/logs")
def admin_logs(
    after: int = Query(0, ge=0),
    level: str | None = Query(None, pattern="^(INFO|WARNING|ERROR)$"),
    q: str | None = Query(None, max_length=100),
    limit: int = Query(500, ge=1, le=2000),
    _csrf: Any = Depends(admin.current_admin),
) -> dict[str, Any]:
    return {
        "items": admin.ring.since(after, level, q, limit),
        "seq": admin.ring.seq,
        "capacity": admin.LOG_CAPACITY,
    }


@router.get("/api/admin/schedule")
def admin_schedule(_csrf: Any = Depends(admin.current_admin)) -> dict[str, Any]:
    return admin.schedule()


@router.get("/api/admin/refreshes")
def admin_refreshes(
    trigger: str | None = Query(None, pattern="^(widget|assist|device|scheduled|manual|login)$"),
    failed: bool = False,
    limit: int = Query(100, ge=1, le=500),
    _csrf: Any = Depends(admin.current_admin),
) -> list[dict[str, Any]]:
    return admin.recent_refreshes(limit, trigger, failed)


@router.get("/api/admin/android")
def admin_android(_csrf: Any = Depends(admin.current_admin)) -> dict[str, Any]:
    return admin.android()


@router.post("/api/admin/request-refresh")
def admin_request_refresh(body: AdminRefreshIn, _csrf: Any = Depends(admin.admin_csrf)) -> dict[str, bool]:
    service.request_refresh(body.uid, "管理员手动排队")
    return {"ok": True}


@router.post("/api/admin/reload")
def admin_reload(_csrf: Any = Depends(admin.admin_csrf)) -> dict[str, Any]:
    try:
        return {"ok": True, **reloader.reload(trigger="admin")}
    except reloader.ReloadError as exc:
        raise HTTPException(400, str(exc)) from None
