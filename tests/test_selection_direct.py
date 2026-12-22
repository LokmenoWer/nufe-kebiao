"""主站接管选课后的出口隔离。学校请求和节点控制请求都不能访问真实网络。"""

from concurrent.futures import CancelledError, ThreadPoolExecutor

import pytest
import requests
from requests.adapters import HTTPAdapter
from requests.utils import select_proxy

from app import config, node_client, polite, service, vpn, vpn_tunnel

NODE = "socks5h://127.0.0.1:18972"
JW = "https://jwxt.nufe.edu.cn"
CAS = "https://authserver.nufe.edu.cn"


@pytest.fixture
def calls(monkeypatch):
    monkeypatch.setattr(config, "SCHOOL_NODE_PLANS", True)
    monkeypatch.setattr(config, "SCHOOL_NODE_PROXY", NODE)
    monkeypatch.setenv("HTTPS_PROXY", "http://127.0.0.1:8123")
    monkeypatch.setenv("NO_PROXY", "")
    monkeypatch.setattr(node_client, "call", lambda *a, **kw: pytest.fail("直连不应依赖节点 RPC"))
    for key in ("_penalty", "_cooldown_until", "_last_request_at", "_selection_last_request_at", "JITTER", "MIN_INTERVAL"):
        monkeypatch.setattr(polite, key, 0.0)
    received = []

    def send(self, request, **kwargs):
        received.append((request.url, select_proxy(request.url, kwargs["proxies"])))
        response = requests.Response()
        response.request, response.url = request, request.url
        response.status_code, response._content = 200, b""
        if request.url == JW + "/sso":
            response.status_code = 302
            response.headers["Location"] = CAS + "/login"
        return response

    monkeypatch.setattr(HTTPAdapter, "send", send)
    return received


@pytest.mark.parametrize("configured", [NODE, ""])
def test_session_keeps_direct_route_for_redirect_renewal_and_worker(calls, monkeypatch, configured):
    monkeypatch.setattr(config, "SCHOOL_NODE_PROXY", configured)
    monkeypatch.setattr(vpn, "open_session", lambda _uid: None)
    with polite.direct_selection():
        with polite.PoliteSession() as first:
            assert len(first.get(JW + "/sso").history) == 1
        renewed = service._prepare_refresh_session({"enc_cookies": None}, 1, "scheduled", None)
    # 退出上下文后，续期创建的新会话及其线程池副本仍沿用直连。
    with renewed, ThreadPoolExecutor(max_workers=1) as pool:
        renewed.enable_selection_burst()
        with renewed.selection_worker(lambda: True) as worker:
            pool.submit(worker.post, JW + "/add-request").result()
        renewed.get(JW + "/selected-lessons/1")
    assert calls == [(JW + "/sso", None), (CAS + "/login", None), (JW + "/add-request", None),
                     (JW + "/selected-lessons/1", None)]


def test_direct_route_is_scoped_even_on_failure(calls):
    def route():
        with polite.PoliteSession() as session:
            return session.node_proxy

    with ThreadPoolExecutor(max_workers=1) as pool:
        assert pool.submit(route).result() == NODE
        with pytest.raises(CancelledError), polite.direct_selection():
            with polite.direct_selection():
                assert route() == ""
            assert pool.submit(route).result() == NODE
            with polite.PoliteSession() as session:
                session.enable_selection_burst(lambda: False)
                session.post(JW + "/add-request")
        assert route() == NODE
    assert not calls


def test_direct_selection_respects_vpn_and_explicit_proxy(calls):
    proxy = "http://127.0.0.1:8801"
    with polite.direct_selection():
        with polite.PoliteSession() as session:
            session.get(CAS + "/login", proxies={"https": proxy})
        with vpn_tunnel.TunnelSession(proxy) as tunnel, tunnel.selection_worker(lambda: True) as worker:
            worker.post(JW + "/add-request")
    assert calls == [(CAS + "/login", proxy), (JW + "/add-request", proxy)]


@pytest.mark.parametrize("target", ["http://jwxt.nufe.edu.cn/", CAS + ":8080/login"])
def test_direct_worker_keeps_school_transport_checks(calls, target):
    with polite.direct_selection(), polite.PoliteSession() as session:
        with session.selection_worker(lambda: True) as worker, pytest.raises(requests.ConnectionError):
            worker.get(target)
    assert not calls


def test_direct_selection_observes_local_and_remote_cooldown(calls):
    polite._record(503, "30")
    penalty, local = polite.health()
    polite.observe_cooldown(10)
    assert local - 1 < polite.cooldown_remaining() <= local
    for seconds in (60, 60, 0, -1, float("nan")):
        polite.observe_cooldown(seconds)
    assert polite.health()[0] == penalty
    assert 59 < polite.cooldown_remaining() <= 60
    with polite.direct_selection(), polite.PoliteSession() as session:
        session.enable_selection_burst()
        with pytest.raises(polite.UpstreamCooldown):
            session.post(JW + "/add-request")
    assert not calls
    polite.observe_cooldown(1_000_000)
    assert polite.MAX_COOLDOWN - 1 < polite.cooldown_remaining() <= polite.MAX_COOLDOWN
