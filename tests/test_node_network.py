"""教务出口与跨进程限流，所有上游与 RPC 请求均由替身捕获。"""
from __future__ import annotations

import socket
import threading
import time
from concurrent.futures import CancelledError, ThreadPoolExecutor
from types import SimpleNamespace

import pytest
import requests
import socks
from requests.adapters import HTTPAdapter
from requests.utils import select_proxy

import app
from app import config, polite, vpn_tunnel

PROXY = "socks5h://127.0.0.1:18972"
JW = "https://jwxt.nufe.edu.cn"
CAS = "https://authserver.nufe.edu.cn"
VPN = "https://vpn.nufe.edu.cn"


@pytest.fixture(autouse=True)
def isolated(monkeypatch):
    monkeypatch.setattr(config, "SCHOOL_NODE_PROXY", PROXY)
    monkeypatch.setattr(config, "SCHOOL_NODE_PLANS", False)
    monkeypatch.setattr(polite, "_slots", threading.BoundedSemaphore(1))
    monkeypatch.setattr(polite, "_leases", {})
    for name in ("JITTER", "MIN_INTERVAL", "_penalty", "_cooldown_until", "_last_request_at", "_selection_last_request_at"):
        monkeypatch.setattr(polite, name, 0.0)
    monkeypatch.setattr(socket, "getaddrinfo", lambda *_args, **_kwargs: pytest.fail("不应在本机解析或直连"))
    monkeypatch.setenv("HTTPS_PROXY", "http://127.0.0.1:8118")
    monkeypatch.setenv("NO_PROXY", "*")
    yield
    for ticket in list(polite._leases):
        polite.remote_release({"ticket": ticket})


def _reply(request, status=200, **headers):
    response = requests.Response()
    response.request, response.url = request, request.url
    response.status_code, response._content = status, b""
    response.headers.update(headers)
    return response


def _rpc(monkeypatch, call):
    monkeypatch.setattr(config, "SCHOOL_NODE_PLANS", True)
    monkeypatch.setattr(app, "node_client", SimpleNamespace(call=call), raising=False)


def test_socks_remote_dns_and_no_direct_fallback(monkeypatch):
    seen = []

    def disconnected(address, **kwargs):
        seen.append((address, kwargs["proxy_type"], kwargs["proxy_addr"], kwargs["proxy_port"], kwargs["proxy_rdns"]))
        raise socks.ProxyConnectionError("offline")

    monkeypatch.setattr(socks, "create_connection", disconnected)
    with polite.PoliteSession() as session, pytest.raises(requests.ConnectionError):
        session.get(JW + "/student/login")
    assert seen == [(("jwxt.nufe.edu.cn", 443), socks.SOCKS5, "127.0.0.1", 18972, True)]


def test_redirects_and_explicit_proxy_precedence(monkeypatch):
    seen = []

    def send(self, request, **kwargs):
        seen.append(select_proxy(request.url, kwargs["proxies"]))
        if request.url.endswith("/first"):
            return _reply(request, 302, Location=CAS + "/second")
        if request.url.endswith("/second"):
            return _reply(request, 302, Location=VPN + "/third")
        return _reply(request)

    monkeypatch.setattr(HTTPAdapter, "send", send)
    own = "http://127.0.0.1:18009"
    with polite.PoliteSession() as session:
        assert len(session.get(JW + "/first").history) == 2
        session.get(JW, proxies={"https": own})
        with session.selection_worker(lambda: True) as worker:
            worker.get(JW)
        with pytest.raises(requests.ConnectionError):
            session.get("http://jwxt.nufe.edu.cn/")
    with vpn_tunnel.TunnelSession(own) as vpn, vpn.selection_worker(lambda: True) as worker:
        worker.get(JW)
    assert seen == [PROXY, PROXY, None, own, PROXY, own]


def test_plan_mode_no_post_on_failed_acquire_or_cancellation(monkeypatch):
    reports = []

    def call(action, data, **kwargs):
        if action == "acquire":
            return {"granted": True}
        reports.append(data)
        return {"released": True}

    _rpc(monkeypatch, call)
    monkeypatch.setattr(HTTPAdapter, "send", lambda *_a, **_k: pytest.fail("不应提交"))
    with polite.PoliteSession() as session:
        session.enable_selection_burst(lambda: False)
        with pytest.raises(CancelledError):
            session.post(JW + "/add-request")
        assert len(reports) == 1 and not reports[0]["sent"]
        _rpc(monkeypatch, lambda *_a, **_k: {"granted": False, "retry_after": 12})
        with pytest.raises(polite.UpstreamCooldown) as exc:
            session.post(JW + "/add-request")
        assert exc.value.retry_after == 12
        with polite.background_upstream(), pytest.raises(polite.UpstreamYield):
            session.get(CAS)
        _rpc(monkeypatch, lambda *_a, **_k: (_ for _ in ()).throw(requests.ConnectionError()))
        with pytest.raises(requests.ConnectionError):
            session.post(JW + "/add-request")


def test_feedback_loss_does_not_repeat_post_or_leak_url(monkeypatch):
    calls, sent = [], []

    def call(action, data, *, timeout):
        calls.append((action, data))
        if action == "release":
            raise requests.ConnectionError()
        return {"granted": True}

    def send(self, request, **kwargs):
        sent.append(request.method)
        return _reply(request, 429, **{"Retry-After": "60"})

    _rpc(monkeypatch, call)
    monkeypatch.setattr(HTTPAdapter, "send", send)
    with polite.PoliteSession() as session:
        session.selection_start_at = time.time()
        session.enable_selection_burst()
        assert session.post(JW + "/add-request?ticket=private").status_code == 429
    assert sent == ["POST"]
    ticket = calls[0][1]["ticket"]
    assert calls == [
        ("acquire", {"ticket": ticket, "selection": True, "start_at": session.selection_start_at, "interactive": True}),
        ("release", {"ticket": ticket, "status": 429, "retry_after": "60", "sent": True}),
    ]


def _request(number=0, *, selection=False):
    return {"ticket": f"{number:032x}", "selection": selection, "interactive": True, "start_at": None}


def test_shared_lease_uses_same_slot_and_releases_once(monkeypatch):
    request = _request()
    assert polite.remote_acquire(request)["granted"]
    assert polite.interactive_waiting()
    assert not polite._slots.acquire(blocking=False)
    monkeypatch.setattr(polite, "INTERACTIVE_MAX_WAIT", 0.01)
    assert not polite.remote_acquire(_request(1))["granted"]
    with ThreadPoolExecutor(max_workers=3) as pool:
        results = list(pool.map(polite.remote_release, [dict(request, status=429, retry_after="50")] * 3))
    assert sum(r["released"] for r in results) == 1
    assert not polite.interactive_waiting()
    assert 45 < polite.cooldown_remaining() <= 50
    assert not polite.remote_acquire(_request(2, selection=True))["granted"]
    assert polite._slots.acquire(blocking=False)
    polite._slots.release()


def test_lost_selection_lease_expires_and_late_feedback_is_ignored(monkeypatch):
    monkeypatch.setattr(polite, "_LEASE_TTL", 0.05)
    request = _request(selection=True)
    assert polite.remote_acquire(request)["granted"]
    assert polite._selection_active == 1
    deadline = time.monotonic() + 2
    while polite.interactive_waiting() and time.monotonic() < deadline:
        time.sleep(0.01)
    assert not polite.interactive_waiting()
    assert polite._selection_active == 0
    assert not polite.remote_release(dict(request, status=200))["released"]
    assert polite.health()[0] > 0
