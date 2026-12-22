"""节点预检与撤回竞态，不发送真实学校请求。"""
from __future__ import annotations

import threading
from types import SimpleNamespace

import pytest
import requests
from requests.adapters import HTTPAdapter

from app import cas, config, db, jwxt, node_probe, node_selection, node_server, polite

JOB = "a" * 32
NOW = 1_900_000_000


@pytest.fixture(autouse=True)
def isolated(monkeypatch, tmp_path):
    monkeypatch.setattr(db, "_local", threading.local())
    monkeypatch.setattr(db, "DB_PATH", str(tmp_path / "probe.db"))
    monkeypatch.setattr(db, "now", lambda: NOW)
    monkeypatch.setattr(config, "SCHOOL_NODE_WORKER", True)
    monkeypatch.setattr(config, "SCHOOL_NODE_PLANS", False)
    monkeypatch.setattr(config, "SCHOOL_NODE_PROXY", "")
    monkeypatch.setattr(HTTPAdapter, "send", lambda *a, **kw: pytest.fail("禁止真实网络请求"))
    for key in ("_penalty", "_last_request_at", "_cooldown_until", "_interactive_waiters"):
        monkeypatch.setattr(polite, key, 0)
    db.init()
    yield
    db.connect().close()


def _put(job_id=JOB, lead=120):
    fields = dict.fromkeys(node_selection._PLAN_FIELDS)
    fields.update(student_assoc=1, turn_id=2, semester_id=3, start_at=NOW + lead, end_at=NOW + 500,
                  attempts=0, selected_lesson_ids="[]", monitor_started=0, race_uncertain=0)
    cookie = {"name": "SESSION", "value": "mock", "domain": "jwxt.nufe.edu.cn", "path": "/"}
    node_server.put({"kind": "selection", "id": job_id, "execute_at": NOW + lead - 20, "expires_at": NOW + 500,
                     "payload": {"cookies": [cookie], "fields": fields, "plan": {"lessons": []}, "pending": {}}})


@pytest.mark.parametrize(("lead", "latency", "expected"), [(180, 2500, "ok"), (35, 2501, "slow")])
def test_probe_only_in_window_and_once(monkeypatch, lead, latency, expected):
    _put(lead=lead)
    _put("b" * 32, 181)
    _put("c" * 32, 34)
    before = db.connect().execute("SELECT enc_cookies FROM users WHERE id=1").fetchone()[0]
    clock = iter([0, latency / 1000])
    monkeypatch.setattr(node_probe, "time", SimpleNamespace(monotonic=lambda: next(clock)))

    def send(self, request, **kwargs):
        assert request.method == "GET" and request.url == cas.COURSE_TABLE_URL
        assert request.headers["Cookie"] == "SESSION=mock" and kwargs["timeout"] == 4
        assert polite._role.get() == "background" and not db.connect().in_transaction
        response = requests.Response()
        response.status_code = 200
        response._content = b"personId=1; currentSemester={};"
        return response

    monkeypatch.setattr(HTTPAdapter, "send", send)
    assert node_probe.run_once() and not node_probe.run_once()
    assert node_probe.read(JOB) == {"code": expected, "latency_ms": latency, "checked_at": NOW}
    assert db.connect().execute("SELECT enc_cookies FROM users WHERE id=1").fetchone()[0] == before


@pytest.mark.parametrize("status", [429, 503])
def test_rate_limit_is_not_an_egress_failure(monkeypatch, status):
    _put()

    def send(*args, **kwargs):
        response = requests.Response()
        response.status_code = status
        response._content = b""
        return response

    monkeypatch.setattr(HTTPAdapter, "send", send)
    assert node_probe.run_once()
    assert node_probe.read(JOB)["code"] == "cooldown"
    assert polite.cooldown_remaining() > 0 and not node_probe.run_once()
    polite.reset_health()
    assert not node_probe.run_once()
    monkeypatch.setattr(db, "now", lambda: NOW + 31)
    monkeypatch.setattr(jwxt, "touch", lambda _: True)
    assert node_probe.run_once() and node_probe.read(JOB)["code"] == "ok"


def test_interactive_yield_then_timeout(monkeypatch):
    _put()

    def busy(session):
        raise polite.UpstreamYield()

    monkeypatch.setattr(jwxt, "touch", busy)
    assert not node_probe.run_once() and node_probe.read(JOB) is None

    def timeout(session):
        raise requests.ReadTimeout("do not log ticket")

    monkeypatch.setattr(jwxt, "touch", timeout)
    assert node_probe.run_once() and node_probe.read(JOB)["code"] == "network"
    assert not node_probe.run_once()


def test_cancel_and_reuse_local_id_during_probe(monkeypatch):
    _put()
    replacement = "b" * 32

    def cancel(session):
        assert not node_probe.run_once()  # 同一时刻最多一条在途预检
        assert node_server.cancel(JOB)["cancelled"]
        _put(replacement)
        assert db.connect().execute("SELECT id FROM users").fetchone()[0] == 1
        return True

    monkeypatch.setattr(jwxt, "touch", cancel)
    assert not node_probe.run_once()
    assert node_probe.read(JOB) is None and node_probe.read(replacement) is None
    monkeypatch.setattr(jwxt, "touch", lambda session: False)
    assert node_probe.run_once()
    assert node_probe.read(replacement)["code"] == "session"
    assert db.connect().execute("SELECT COUNT(*) FROM node_checks").fetchone()[0] == 1
