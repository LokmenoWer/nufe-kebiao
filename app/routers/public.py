"""Frontend HTML, versioned static assets, Android release mirror, and health checks."""
from __future__ import annotations

import hashlib
from pathlib import Path
from typing import Any

from fastapi import APIRouter, HTTPException, Request, Response
from fastapi.responses import FileResponse, HTMLResponse, JSONResponse, PlainTextResponse, RedirectResponse
from fastapi.staticfiles import StaticFiles
from starlette.exceptions import HTTPException as StarletteHTTPException

from .. import android_releases, config, node_client
from ..core.state import preserve_value

router = APIRouter()
STATIC = config.ROOT / "static"
_assets = StaticFiles(directory=STATIC)
_asset_cache: tuple[tuple[Any, ...], str] | None = preserve_value(globals(), "_asset_cache", None)


def _static_files() -> list[Path]:
    return sorted(
        p for p in STATIC.rglob("*") if p.is_file() and p.name != "index.html" and not p.name.startswith(".")
    )


def asset_version() -> str:
    """Content hash across all static assets, cached by file mtime and size."""
    global _asset_cache
    files = _static_files()
    signature = tuple((str(p.relative_to(STATIC)), p.stat().st_mtime_ns, p.stat().st_size) for p in files)
    if _asset_cache and _asset_cache[0] == signature:
        return _asset_cache[1]
    h = hashlib.sha256()
    for p, (rel, _mtime, _size) in zip(files, signature, strict=True):
        h.update(rel.encode())
        h.update(p.read_bytes())
    version = h.hexdigest()[:12]
    _asset_cache = (signature, version)
    return version


def _render_index() -> str:
    html = (STATIC / "dist" / "index.html").read_text("utf-8")
    return html.replace("/static/dist/", f"/assets/{asset_version()}/dist/")


@router.get("/")
def index() -> HTMLResponse:
    return HTMLResponse(_render_index(), headers={"Cache-Control": "no-cache"})


@router.get("/assets/{version}/{path:path}")
async def versioned_asset(version: str, path: str, request: Request) -> Response:
    if (
        not path
        or path.rsplit("/", 1)[-1] in ("index.html", "admin.html")
        or any(part.startswith(".") for part in path.split("/"))
    ):
        return PlainTextResponse("Not Found", status_code=404)
    try:
        resp = await _assets.get_response(path, request.scope)
    except StarletteHTTPException:
        return PlainTextResponse("Not Found", status_code=404)
    if resp.status_code in (200, 304):
        resp.headers["Cache-Control"] = (
            "public, max-age=31536000, immutable" if version == asset_version() else "no-cache"
        )
        # The CSP permits external scripts only. Keep the pre-paint theme script out of inline optimizers.
        if path in ("dist/theme-init.js", "js/theme-init.js"):
            resp.headers["Cache-Control"] += ", no-transform"
    return resp


@router.get("/android/releases.json")
def android_release_feed() -> JSONResponse:
    return JSONResponse(android_releases.feed(), headers={"Cache-Control": "public, max-age=300"})


@router.get("/android/latest.apk")
def android_latest_apk() -> RedirectResponse:
    tag = android_releases.latest_stable_tag()
    if not tag:
        raise HTTPException(404, "暂时没有可下载的版本")
    return RedirectResponse(f"apk/{tag}.apk", 302)


@router.get("/android/apk/{tag}.apk")
def android_apk(tag: str) -> FileResponse:
    try:
        found = android_releases.apk_path(tag)
    except android_releases.MirrorError as exc:
        raise HTTPException(502, str(exc)) from exc
    if not found:
        raise HTTPException(404)
    path, name = found
    return FileResponse(
        path,
        media_type="application/vnd.android.package-archive",
        filename=name,
        headers={"Cache-Control": "public, max-age=86400", "Content-Encoding": "identity"},
    )


@router.get("/health")
@router.get("/healthz")
def healthz() -> JSONResponse:
    health = {"ok": True}
    if config.SCHOOL_NODE_HOST:
        health["school_node_connected"] = node_client.connected()
    return JSONResponse(health, headers={"Cache-Control": "no-store"})
