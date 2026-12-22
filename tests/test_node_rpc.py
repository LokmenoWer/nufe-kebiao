"""节点控制接口与队列故障恢复。"""
from __future__ import annotations

import threading

import pytest
import requests
from fastapi.testclient import TestClient

from app import config, db, node_client, node_refresh, node_server, polite, service
from app.core import errors

JOB = "1" * 32
TOKEN = "a" * 64
HEADERS = {"Authorization": "Bearer " + TOKEN}


@pytest.fixture(autouse=True)
def isolated(tmp_path, monkeypatch):
    monkeypatch.setattr(db, "DB_PATH", str(tmp_path / "node.db"))
    monkeypatch.setattr(db, "_local", threading.local())
    monkeypatch.setattr(config, "SCHOOL_NODE_TOKEN", TOKEN)
    monkeypatch.setattr(config, "SCHOOL_NODE_PLANS", False)
    monkeypatch.setattr(node_refresh, "execute", lambda _: pytest.fail("不应执行刷新"))
    db.init()
    yield
    db.connect().close()


def _refresh():
    return {"id": JOB, "kind": "refresh", "execute_at": db.now(), "expires_at": db.now() + 100,
            "payload": {"cookies": []}}


def test_rpc_rejects_unauthenticated_and_unknown_actions():
    client = TestClient(node_server.app)
    assert client.post("/v1/put", json=_refresh()).status_code == 403
    assert client.post("/v1/put", json=_refresh(), headers={"Authorization": "Bearer invalid"}).status_code == 403
    assert client.post("/v1/put", json={}, headers=HEADERS).status_code == 400
    assert client.post("/v1/ping", json={}, headers=HEADERS).json()["protocol"] == 1
    assert client.post("/v1/other", json={}, headers=HEADERS).status_code == 400
    assert client.post("/v1/poll", json={"ids": [JOB] * 33}, headers=HEADERS).status_code == 400
    assert not db.connect().execute("SELECT 1 FROM node_jobs").fetchone()


def test_cancel_arrives_before_delayed_delivery():
    assert node_server.cancel(JOB)["cancelled"]
    assert node_server.put(_refresh())["accepted"]
    assert node_server.cancel(JOB)["cancelled"]
    assert not node_server.refresh_once()
    assert node_server.dispatch("poll", {"ids": [JOB]})[JOB]["gone"]


def test_expiry_ack_and_retention(monkeypatch):
    now = db.now()
    monkeypatch.setattr(db, "now", lambda: now)
    job = _refresh()
    node_server.put(job)
    now += 101
    assert node_server.refresh_once()
    ids = {"ids": [JOB]}
    assert node_server.dispatch("poll", ids)[JOB]["result"]["error"] == "expired"
    node_server.put(job)
    assert not node_server.refresh_once()
    now += 86401
    node_server.harvest()
    assert node_server.dispatch("poll", ids)[JOB]["gone"]
    assert node_server.dispatch("ack", ids)["ok"]


def test_refresh_yields_then_runs_once(monkeypatch):
    now = db.now()
    monkeypatch.setattr(db, "now", lambda: now)
    monkeypatch.setattr(polite, "cooldown_remaining", lambda: 2)
    calls = []

    def execute(payload):
        calls.append(payload)
        assert not node_server.cancel(JOB)["cancelled"]
        if len(calls) == 1:
            raise polite.UpstreamYield()
        return {"ok": True}

    monkeypatch.setattr(node_refresh, "execute", execute)
    node_server.put(_refresh())
    assert not node_server.refresh_once() and not node_server.refresh_once()
    now += 2
    assert node_server.refresh_once()
    assert not node_server.refresh_once() and len(calls) == 2
    assert node_server.dispatch("poll", {"ids": [JOB]})[JOB]["result"]["ok"]


def test_lost_ack_retried_after_commit(monkeypatch):
    with db.tx() as c:
        c.execute("""INSERT INTO node_dispatch VALUES(?,'refresh',1,NULL,1,2,'f',NULL,1)""", (JOB,))
    calls = []

    def rpc(action, data):
        calls.append(action)
        assert data == {"ids": [JOB]}
        if action == "poll":
            return {JOB: {"gone": True}}
        assert not db.connect().execute("SELECT 1 FROM node_dispatch").fetchone()
        if calls.count("ack") == 1:
            raise requests.ConnectionError()
        return {"ok": True}

    monkeypatch.setattr(node_client, "call", rpc)
    node_client._collect(db.connect().execute("SELECT * FROM node_dispatch").fetchall())
    with pytest.raises(requests.ConnectionError):
        node_client._acknowledge()
    assert db.connect().execute("SELECT 1 FROM node_acks").fetchone()
    node_client.sync_once()
    assert calls == ["poll", "ack", "ack"]
    assert not db.connect().execute("SELECT 1 FROM node_acks").fetchone()


def test_delete_user_requires_confirmed_revocation(monkeypatch):
    with db.tx() as c:
        c.execute("INSERT INTO users(id,student_id,created_at) VALUES(1,'test',1)")
        c.execute("""INSERT INTO node_dispatch VALUES(?,'selection',1,1,1,2,'f',NULL,1)""", (JOB,))
    monkeypatch.setattr(node_client, "call", lambda *_: {"cancelled": False})
    with pytest.raises(errors.AppError):
        service.delete_user(1)
    assert db.connect().execute("SELECT 1 FROM users").fetchone()
    monkeypatch.setattr(node_client, "call", lambda *_: {"cancelled": True})
    service.delete_user(1)
    assert not db.connect().execute("SELECT 1 FROM users").fetchone()
    assert not db.connect().execute("SELECT 1 FROM node_dispatch").fetchone()
