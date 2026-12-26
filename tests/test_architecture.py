"""Architecture & contract invariants for the nufe-kebiao backend."""
from __future__ import annotations

import ast
from pathlib import Path
from types import SimpleNamespace

import pytest
from starlette.routing import Route

from app import reloader, vpn
from app.academic_ops.cache import AcademicError
from app.core.errors import AppError
from app.core.state import preserve, preserve_value
from app.main import app
from app.mobile_devices import PairError
from app.notify import EmailError
from app.proxy_subscription import ProxySubscriptionError
from app.selection.models import SelectionError
from app.vpn import VpnError

ROOT = Path(__file__).resolve().parent.parent

EXPECTED_ROUTES: tuple[tuple[str, tuple[str, ...]], ...] = (
    ("/", ("GET",)),
    ("/admin", ("GET",)),
    ("/android/apk/{tag}.apk", ("GET",)),
    ("/android/latest.apk", ("GET",)),
    ("/android/releases.json", ("GET",)),
    ("/api/academic/calendar", ("GET",)),
    ("/api/academic/courses", ("GET",)),
    ("/api/academic/todos", ("GET",)),
    ("/api/account/delete", ("POST",)),
    ("/api/admin/android", ("GET",)),
    ("/api/admin/login", ("POST",)),
    ("/api/admin/logout", ("POST",)),
    ("/api/admin/logs", ("GET",)),
    ("/api/admin/me", ("GET",)),
    ("/api/admin/overview", ("GET",)),
    ("/api/admin/refreshes", ("GET",)),
    ("/api/admin/reload", ("POST",)),
    ("/api/admin/request-refresh", ("POST",)),
    ("/api/admin/schedule", ("GET",)),
    ("/api/adminclasses", ("GET",)),
    ("/api/adminclasses/{adminclass_id}/timetable", ("GET",)),
    ("/api/app/enroll", ("POST",)),
    ("/api/app/heartbeat", ("POST",)),
    ("/api/assist/claim", ("POST",)),
    ("/api/assist/exchange", ("POST",)),
    ("/api/course-selection/assistant", ("GET",)),
    ("/api/course-selection/assistant/package/{platform}", ("POST",)),
    ("/api/course-selection/assistant/revoke", ("POST",)),
    ("/api/course-selection/assistant/sync", ("POST",)),
    ("/api/course-selection/curl", ("POST",)),
    ("/api/course-selection/lesson-counts", ("GET",)),
    ("/api/course-selection/plans", ("GET",)),
    ("/api/course-selection/plans", ("PUT",)),
    ("/api/course-selection/plans/{plan_id}/cancel", ("POST",)),
    ("/api/course-selection/plans/{plan_id}/run", ("POST",)),
    ("/api/course-selection/turns", ("GET",)),
    ("/api/course-selection/turns/{turn_id}/lessons", ("GET",)),
    ("/api/credentials/forget", ("POST",)),
    ("/api/email/prefs", ("POST",)),
    ("/api/email/remove", ("POST",)),
    ("/api/email/start", ("POST",)),
    ("/api/email/test", ("POST",)),
    ("/api/email/verify", ("POST",)),
    ("/api/exams", ("GET",)),
    ("/api/grades", ("GET",)),
    ("/api/grades/process", ("GET",)),
    ("/api/grades/trend", ("GET",)),
    ("/api/ics/disable", ("POST",)),
    ("/api/ics/rotate", ("POST",)),
    ("/api/lessons", ("GET",)),
    ("/api/lessons/filters", ("GET",)),
    ("/api/lessons/{lesson_id}/classmates", ("GET",)),
    ("/api/login", ("POST",)),
    ("/api/login/cancel", ("POST",)),
    ("/api/login/captcha", ("POST",)),
    ("/api/login/captcha-image", ("POST",)),
    ("/api/login/qr/poll", ("POST",)),
    ("/api/login/qr/refresh", ("POST",)),
    ("/api/login/qr/start", ("POST",)),
    ("/api/login/slider", ("POST",)),
    ("/api/login/slider/refresh", ("POST",)),
    ("/api/login/sms/send", ("POST",)),
    ("/api/login/sms/verify", ("POST",)),
    ("/api/logout", ("POST",)),
    ("/api/logout-all", ("POST",)),
    ("/api/me", ("GET",)),
    ("/api/mobile/devices", ("GET",)),
    ("/api/mobile/devices/{device_id}/revoke", ("POST",)),
    ("/api/mobile/pair", ("POST",)),
    ("/api/notices", ("GET",)),
    ("/api/notices/{notice_id}/read", ("POST",)),
    ("/api/other-exams", ("GET",)),
    ("/api/program-completion", ("GET",)),
    ("/api/proxy-subscription", ("GET",)),
    ("/api/proxy-subscription", ("POST",)),
    ("/api/proxy-subscription/pair", ("POST",)),
    ("/api/proxy-subscription/rotate", ("POST",)),
    ("/api/proxy-subscription/{device_id}", ("DELETE",)),
    ("/api/refresh", ("POST",)),
    ("/api/refresh-log", ("GET",)),
    ("/api/rooms/free", ("POST",)),
    ("/api/rooms/options", ("GET",)),
    ("/api/rooms/search", ("GET",)),
    ("/api/rooms/{room_id}/timetable", ("GET",)),
    ("/api/student-info", ("GET",)),
    ("/api/student/avatar", ("GET",)),
    ("/api/textbooks", ("GET",)),
    ("/api/timetable", ("GET",)),
    ("/api/webvpn", ("GET",)),
    ("/api/webvpn/disconnect", ("POST",)),
    ("/api/webvpn/login", ("POST",)),
    ("/api/webvpn/preference", ("POST",)),
    ("/api/webvpn/sms/send", ("POST",)),
    ("/api/webvpn/sms/verify", ("POST",)),
    ("/api/widget/disable", ("POST",)),
    ("/api/widget/fetch-pref", ("POST",)),
    ("/api/widget/rotate", ("POST",)),
    ("/api/widget/script", ("GET",)),
    ("/assets/{version}/{path:path}", ("GET",)),
    ("/assistant/claim", ("POST",)),
    ("/assistant/event", ("POST",)),
    ("/assistant/finish", ("POST",)),
    ("/assistant/heartbeat", ("POST",)),
    ("/assistant/pending", ("POST",)),
    ("/assistant/pending/clear", ("POST",)),
    ("/assistant/ping", ("GET",)),
    ("/assistant/sync", ("POST",)),
    ("/health", ("GET",)),
    ("/healthz", ("GET",)),
    ("/ics/{token}.ics", ("GET",)),
    ("/local-vpn/heartbeat", ("POST",)),
    ("/local-vpn/package/{code}/{platform}", ("GET",)),
    ("/local-vpn/pair", ("POST",)),
    ("/mobile/{token}.json", ("GET",)),
    ("/mobile/{token}/course-selection/plans", ("GET",)),
    ("/mobile/{token}/course-selection/plans", ("POST",)),
    ("/mobile/{token}/course-selection/plans/{plan_id}/cancel", ("POST",)),
    ("/mobile/{token}/course-selection/plans/{plan_id}/run", ("POST",)),
    ("/mobile/{token}/course-selection/turns", ("GET",)),
    ("/mobile/{token}/course-selection/turns/{turn_id}/lessons", ("GET",)),
    ("/mobile/{token}/forget-session", ("POST",)),
    ("/mobile/{token}/leave", ("POST",)),
    ("/mobile/{token}/links", ("GET",)),
    ("/mobile/{token}/pair", ("POST",)),
    ("/mobile/{token}/profile", ("GET",)),
    ("/mobile/{token}/push", ("POST",)),
    ("/mobile/{token}/timetable", ("GET",)),
    ("/mobile/{token}/upload", ("POST",)),
    ("/mobile/{token}/vpn", ("GET",)),
    ("/mobile/{token}/vpn/disconnect", ("POST",)),
    ("/mobile/{token}/vpn/local", ("GET",)),
    ("/mobile/{token}/vpn/local", ("POST",)),
    ("/mobile/{token}/vpn/local/{device_id}/remove", ("POST",)),
    ("/mobile/{token}/vpn/login", ("POST",)),
    ("/mobile/{token}/vpn/preference", ("POST",)),
    ("/mobile/{token}/vpn/sms/send", ("POST",)),
    ("/mobile/{token}/vpn/sms/verify", ("POST",)),
    ("/proxy-sub/{token}", ("GET",)),
    ("/widget/{token}.js", ("GET",)),
    ("/widget/{token}.json", ("GET",)),
    ("/widget/{token}/calendar", ("POST",)),
    ("/widget/{token}/upload", ("POST",)),
)


def _iter_routes(routes):
    for r in routes:
        if isinstance(r, Route):
            yield r
        elif hasattr(r, "original_router"):
            yield from _iter_routes(r.original_router.routes)


def _current_routes() -> tuple[tuple[str, tuple[str, ...]], ...]:
    target = getattr(app, "_target", app)
    return tuple(
        sorted(
            (r.path, tuple(sorted(m for m in (r.methods or set()) if m != "HEAD")))
            for r in _iter_routes(target.routes)
        )
    )


def test_route_contract_exact_parity():
    assert _current_routes() == EXPECTED_ROUTES


def test_routers_have_no_direct_db_calls():
    router_dir = ROOT / "app" / "routers"
    violations: list[str] = []
    for path in sorted(router_dir.glob("*.py")):
        if path.name == "__init__.py":
            continue
        tree = ast.parse(path.read_text(encoding="utf-8"), filename=str(path))
        for node in ast.walk(tree):
            if isinstance(node, ast.Call) and isinstance(node.func, ast.Attribute):
                if isinstance(node.func.value, ast.Name) and node.func.value.id == "db" and node.func.attr in {"connect", "tx"}:
                    violations.append(f"{path.name}:{node.lineno} calls db.{node.func.attr}()")
            elif isinstance(node, ast.ImportFrom) and node.module and node.module.endswith("db"):
                violations.append(f"{path.name}:{node.lineno} imports from {node.module}")
    assert not violations, f"Direct DB access found in routers: {violations}"


def test_main_py_stays_concise():
    lines = (ROOT / "app" / "main.py").read_text(encoding="utf-8").splitlines()
    assert len(lines) < 300, f"app/main.py grew to {len(lines)} lines"


def test_domain_errors_subclass_app_error():
    for exc_cls in (AcademicError, VpnError, SelectionError, ProxySubscriptionError, EmailError, PairError):
        assert issubclass(exc_cls, AppError), f"{exc_cls.__name__} must subclass AppError"
    err = EmailError("limit", status=429, retry_after=30)
    assert err.status == 429
    assert err.headers == {"Retry-After": "30"}


def test_preserve_and_preserve_value():
    ns: dict[str, object] = {}
    sentinel = object()
    assert preserve(ns, "x", lambda: sentinel) is sentinel
    ns["x"] = None
    assert preserve(ns, "x", lambda: sentinel) is sentinel
    existing = object()
    ns["x"] = existing
    assert preserve(ns, "x", object) is existing

    assert preserve_value(ns, "missing", 42) == 42
    for falsy in (0, False, None, ""):
        ns["f"] = falsy
        assert preserve_value(ns, "f", 99) is falsy


@pytest.mark.parametrize(
    "payload",
    [
        b'<!DOCTYPE foo [<!ENTITY xxe SYSTEM "file:///etc/passwd">]><r>&xxe;</r>',
        b'<!doctype html><r/>',
        b'<r><!ENTITY a "b"></r>',
        b'<r><!entity a "b"></r>',
    ],
)
def test_vpn_xml_rejects_doctype_and_entity(payload: bytes):
    fake_resp = SimpleNamespace(raise_for_status=lambda: None, content=payload)
    with pytest.raises(vpn.VpnError) as exc_info:
        vpn._xml(fake_resp)  # type: ignore[arg-type]
    assert exc_info.value.status == 502


def test_vpn_xml_parses_safe_xml():
    fake_resp = SimpleNamespace(raise_for_status=lambda: None, content=b"<Root><Ok>1</Ok></Root>")
    elem = vpn._xml(fake_resp)  # type: ignore[arg-type]
    assert elem.tag == "Root"
    assert elem.findtext("Ok") == "1"


def test_reloader_order_covers_all_app_modules_recursively():
    order = reloader._RELOAD_ORDER
    assert len(order) == len(set(order)), "Duplicate module in reloader._RELOAD_ORDER"
    app_dir = ROOT / "app"
    expected = {
        "app." + ".".join(p.relative_to(app_dir).with_suffix("").parts)
        for p in app_dir.rglob("*.py")
        if p.name != "__init__.py"
    } - {"app.cli", "app.reloader"}
    assert set(order) == expected
