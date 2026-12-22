"""节点执行权交接、回执丢失及临时用户延迟清理。"""
from __future__ import annotations

import threading

import pytest
import requests
from fastapi.testclient import TestClient

from app import config, course_selection, db, node_probe, node_selection, node_server, polite

JOB = "f" * 32
NOW = 1_900_000_000


@pytest.fixture(autouse=True)
def isolated(monkeypatch, tmp_path):
    monkeypatch.setattr(db, "_local", threading.local())
    monkeypatch.setattr(db, "DB_PATH", str(tmp_path / "worker.db"))
    monkeypatch.setattr(db, "now", lambda: NOW)
    monkeypatch.setattr(config, "SCHOOL_NODE_WORKER", True)
    monkeypatch.setattr(config, "SCHOOL_NODE_PLANS", False)
    monkeypatch.setattr(course_selection, "_inflight", set())
    monkeypatch.setattr(polite, "cooldown_remaining", lambda: 0)
    monkeypatch.setattr(polite, "interactive_waiting", lambda: False)
    monkeypatch.setattr(requests.Session, "send", lambda *a, **kw: pytest.fail("禁止真实网络请求"))
    db.init()
    yield
    db.connect().close()


def _put():
    fields = dict.fromkeys(node_selection._PLAN_FIELDS)
    fields.update(student_assoc=1, turn_id=2, semester_id=3, start_at=NOW + 120, end_at=NOW + 500,
                  attempts=0, selected_lesson_ids="[]", monitor_started=0, race_uncertain=0)
    return node_server.dispatch("put", {
        "kind": "selection", "id": JOB, "execute_at": NOW + 100, "expires_at": NOW + 500,
        "payload": {"cookies": [], "fields": fields, "plan": {"lessons": []}, "pending": {}},
    })


def _poll():
    return node_server.dispatch("poll", {"ids": [JOB]})[JOB]


def _withdraw():
    return node_server.dispatch("withdraw", {"id": JOB})


def test_withdraw_before_put_blocks_late_delivery_and_survives_ack(monkeypatch):
    with pytest.raises(ValueError):
        node_server.dispatch("withdraw", {"id": "invalid"})
    assert _withdraw() == _withdraw() == {"released": True}
    assert _put()["accepted"] and not db.connect().execute("SELECT 1 FROM users").fetchone()
    node_server.dispatch("ack", {"ids": [JOB]})
    monkeypatch.setattr(db, "now", lambda: NOW + 86400)
    node_server.harvest()
    assert _poll() == {"released": True}
    monkeypatch.setattr(db, "now", lambda: NOW + 86401)
    node_server.harvest()
    assert _poll() == {"gone": True}


def test_no_release_for_refresh_or_cancelled_job():
    node_server.put({"kind": "refresh", "id": JOB, "execute_at": NOW, "expires_at": NOW + 5,
                     "payload": {"cookies": []}})
    assert _withdraw() == {"released": False}
    assert node_server.cancel(JOB) == {"cancelled": True}
    assert _withdraw() == {"released": False}
    assert _poll() == {"gone": True}


def test_finished_selection_keeps_result_after_withdraw():
    node_server.put({"kind": "selection", "id": JOB, "execute_at": NOW - 600,
                     "expires_at": NOW - 1, "payload": {"cookies": []}})
    result = _poll()["result"]
    assert _withdraw() == {"released": False}
    assert _poll() == {"result": result}


def test_pending_probe_and_refusal_to_transfer(monkeypatch):
    _put()
    assert _poll() == {}
    assert node_probe.run_once()  # 无 Cookie，直接报告会话失效
    probe = _poll()["probe"]
    assert probe["code"] == "session" and probe["checked_at"] == NOW
    with db.tx() as c:
        c.execute("UPDATE selection_plans SET pending_request_id='existing-request'")
    assert _withdraw() == {"released": False}
    assert _poll() == {"probe": probe}
    assert db.connect().execute("SELECT COUNT(*) FROM users").fetchone()[0] == 1
    monkeypatch.setattr(polite, "cooldown_remaining", lambda: 17.5)
    assert node_server.dispatch("ping", {})["cooldown"] == 17.5


def test_worker_retries_cleanup_only_after_preparation_exits(monkeypatch):
    _put()
    course_selection._inflight.add(1)
    assert _withdraw() == _withdraw() == _poll() == {"released": True}
    assert db.connect().execute("SELECT status FROM selection_plans").fetchone()[0] == "cancelled"
    assert _put()["accepted"] and _poll() == {"released": True}
    monkeypatch.setattr(db, "now", lambda: NOW + 86401)
    node_server.harvest()
    assert _poll() == {"released": True}
    assert db.connect().execute("SELECT local_id FROM node_jobs").fetchone()[0] == 1
    course_selection._inflight.remove(1)
    node_server.harvest()
    assert _poll() == {"gone": True}
    assert not db.connect().execute("SELECT 1 FROM users").fetchone()


def test_worker_starts_probe_on_separate_thread_and_stops_it(monkeypatch):
    ran = threading.Event()
    threads = []

    def probe():
        threads.append(threading.current_thread())
        ran.set()

    monkeypatch.setattr(config, "SCHOOL_NODE_TOKEN", "test-only")
    monkeypatch.setattr(node_server, "_stop", threading.Event())
    monkeypatch.setattr(course_selection, "start", lambda: None)
    monkeypatch.setattr(course_selection, "stop", lambda: None)
    monkeypatch.setattr(node_probe, "run_once", probe)
    with TestClient(node_server.app):
        assert ran.wait(2)
    assert threads[0].name == "node-probe" and not threads[0].is_alive()
