"""Local VPN pairing and smart proxy subscription routes."""
from __future__ import annotations

from typing import Any

from fastapi import APIRouter, Depends, HTTPException, Query, Request, Response
from fastapi.responses import JSONResponse

from .. import proxy_subscription
from ..core import http
from ..schemas.proxy import (
    LocalVpnHeartbeatIn,
    LocalVpnPairIn,
    ProxySubscriptionCreateIn,
    ProxySubscriptionDeviceIn,
)
from ..security import csrf_protected, current_session

router = APIRouter()


@router.get("/api/proxy-subscription")
def proxy_subscription_status(sess: Any = Depends(current_session)) -> dict[str, Any]:
    return proxy_subscription.snapshot(sess["id"])


@router.post("/api/proxy-subscription")
async def proxy_subscription_create(
    body: ProxySubscriptionCreateIn,
    sess: Any = Depends(csrf_protected),
) -> dict[str, Any]:
    if not http.proxy_subscription_by_user.hit(str(sess["id"])):
        raise HTTPException(429, "订阅生成过于频繁，请稍后再试")
    return await http.upstream_call(
        lambda: proxy_subscription.create(sess["id"], body.source_url.strip(), body.target, body.platform)
    )


@router.post("/api/proxy-subscription/pair")
def proxy_subscription_pair(body: ProxySubscriptionDeviceIn, sess: Any = Depends(csrf_protected)) -> dict[str, Any]:
    return proxy_subscription.pair(sess["id"], body.device_id)


@router.post("/api/proxy-subscription/rotate")
def proxy_subscription_rotate(body: ProxySubscriptionDeviceIn, sess: Any = Depends(csrf_protected)) -> dict[str, Any]:
    return proxy_subscription.rotate(sess["id"], body.device_id)


@router.delete("/api/proxy-subscription/{device_id}")
def proxy_subscription_remove(device_id: str, sess: Any = Depends(csrf_protected)) -> dict[str, bool]:
    proxy_subscription.remove(sess["id"], device_id)
    return {"ok": True}


@router.get("/proxy-sub/{token}")
def proxy_subscription_download(token: str, target: str | None = Query(None, max_length=20)) -> Response:
    content, media_type = proxy_subscription.render(token, target)
    ext = "json" if "json" in media_type else "yaml"
    return Response(
        content,
        media_type=media_type,
        headers={
            "Cache-Control": "no-store",
            "Profile-Update-Interval": "6",
            "Content-Disposition": f'inline; filename="nufe-campus.{ext}"',
        },
    )


@router.post("/local-vpn/pair")
def local_vpn_pair(body: LocalVpnPairIn, request: Request) -> JSONResponse:
    if not http.local_pair_by_ip.hit(http.client_ip(request)):
        raise HTTPException(429, "配对尝试过于频繁，请稍后再试")
    result = proxy_subscription.redeem(body.code, body.platform)
    return JSONResponse(result, headers={"Cache-Control": "no-store"})


@router.post("/local-vpn/heartbeat")
def local_vpn_heartbeat(body: LocalVpnHeartbeatIn, request: Request) -> dict[str, Any]:
    authorization = request.headers.get("Authorization", "")
    if not authorization.startswith("Bearer ") or len(authorization) > 180:
        raise HTTPException(401, "设备凭证无效")
    return proxy_subscription.heartbeat(authorization[7:], body.port, body.server_ips, body.error.strip())


@router.get("/local-vpn/package/{code}/{platform}")
def local_vpn_package(code: str, platform: str) -> Response:
    content = proxy_subscription.package(code, platform)
    return Response(
        content,
        media_type="application/zip",
        headers={
            "Cache-Control": "no-store",
            "Content-Disposition": f'attachment; filename="nufe-campus-{platform}.zip"',
        },
    )
