"""两个独立 SQLite 库，RPC 只在测试显式同步时连通。学校接口全部用本地替身。"""

import json
import threading
from concurrent.futures import Future
from contextlib import contextmanager

import pytest
import requests

from app import config, crypto, db, node_client, node_selection, node_server, selection_assistant, service
from app import course_selection as cs
from app.selection import store

START = 1_900_000_000
END = START + 3600
TURN = {"start_at": START, "end_at": END}
PLAN = {
    "turn_name": "模拟选课", "mode": "single",
    "lessons": [{"id": 101, "name": "课程甲", "request": {"lessonAssoc": 101}}],
}


class InlinePool:
    @staticmethod
    def submit(fn, row):
        future = Future()
        future.set_result(fn(row))
        return future


def _cookies(value):
    return [{"name": "SESSION", "value": value, "domain": "jwxt.nufe.edu.cn", "path": "/", "secure": True}]


def _create():
    with db.tx() as c:
        cookies = [*_cookies("first"), {"name": "other", "domain": "example.org", "value": "private"}]
        c.execute("INSERT INTO users(id,student_id,created_at,enc_cookies) VALUES(1,'main-only',?,?)",
                  (db.now(), crypto.encrypt_json(cookies, "cookies", 1)))
    cs._upsert_plan(1, 21, 30, 42, TURN, PLAN)


@pytest.fixture()
def sites(monkeypatch, tmp_path):
    now = [START - 240]
    monkeypatch.setattr(db, "now", lambda: now[0])
    monkeypatch.setattr(db, "DB_PATH", tmp_path / "main.db")
    monkeypatch.setattr(db, "_local", threading.local())
    monkeypatch.setattr(config, "SCHOOL_NODE_PLANS", True)
    monkeypatch.setattr(config, "SCHOOL_NODE_WORKER", False)
    monkeypatch.setattr(cs, "_stop", threading.Event())
    monkeypatch.setattr(cs, "_executor", InlinePool())
    monkeypatch.setattr(cs, "_inflight", set())
    db.init()
    _create()
    worker_local = threading.local()

    @contextmanager
    def worker():
        with monkeypatch.context() as m:
            m.setattr(db, "DB_PATH", tmp_path / "worker.db")
            m.setattr(db, "_local", worker_local)
            m.setattr(config, "SCHOOL_NODE_WORKER", True)
            m.setattr(config, "SCHOOL_NODE_PLANS", False)
            yield

    with worker():
        db.init()

    def rpc(action, data, **kwargs):
        assert not db.connect().in_transaction
        with worker():
            return node_server.dispatch(action, data)

    monkeypatch.setattr(node_client, "call", rpc)
    monkeypatch.setattr(cs, "_token", lambda uid, session: (session, "test"))
    monkeypatch.setattr(cs, "_school_selected_ids", lambda *args: set())
    monkeypatch.setattr(cs, "_submit", lambda *args: pytest.fail("不应重复向学校提交"))
    monkeypatch.setattr(requests.Session, "send", lambda *args, **kwargs: pytest.fail("禁止真实网络访问"))
    yield now, worker
    with worker():
        db.connect().close()
    db.connect().close()


def _dispatch():
    return db.connect().execute("SELECT * FROM node_dispatch").fetchone()


def _plan():
    return db.connect().execute("SELECT * FROM selection_plans").fetchone()


@pytest.mark.parametrize("new_login", [True, False])
def test_offline_execution_and_idempotent_result(sites, monkeypatch, new_login):
    now, worker = sites
    now[0] = START - 301
    node_selection.schedule()
    assert not _dispatch()
    now[0] += 1
    node_client.sync_once()
    job = _dispatch()
    assert job["sent"] and job["enc_payload"] is None
    assert job["execute_at"] == START - cs.PREPARE_SECONDS
    submissions = []

    def submit(session, token, student, turn, request):
        submissions.append((db.now(), request["lessonAssoc"]))
        session.cookies.set("SESSION", "renewed", domain="jwxt.nufe.edu.cn", path="/", secure=True)
        return "reg-1"

    monkeypatch.setattr(cs, "_submit", submit)
    monkeypatch.setattr(cs, "_wait_result", lambda *args: {"success": True})
    # 之后完全不调用主站或 RPC，让节点自己走既有调度、执行、收尾。
    with worker():
        assert node_selection.result(1) is None
        assert db.connect().execute("SELECT student_id FROM users").fetchone()[0] != "main-only"
        assert [c["value"] for c in service._stored_cookies(1)] == ["first"]
        assert cs.run_due() == 0
        now[0] = START
        assert cs.run_due() == 1 and cs.run_due() == 0
        assert submissions == [(START, 101)]
        node_server.harvest()
        assert not _plan()
        finished = node_server.dispatch("poll", {"ids": [job["job_id"]]})[job["job_id"]]["result"]
    assert _plan()["status"] == "scheduled"
    assert cs.run_due() == 0
    assert cs._claim(1, 1, manual=True) is None
    assert selection_assistant.claim(1)["plan"] is None
    now[0] = END + 10
    assert cs.run_due() == 0 and _plan()["status"] == "scheduled"
    if new_login:
        db.connect().execute("UPDATE users SET enc_cookies=?", (crypto.encrypt_json(_cookies("new"), "cookies", 1),))
    node_client.sync_once()
    assert _plan()["status"] == "success" and not _dispatch()
    assert store.selected_ids(_plan()) == {101}
    assert service._stored_cookies(1)[0]["value"] == ("new" if new_login else "renewed")
    assert db.connect().execute("SELECT refresh_requested_at FROM users").fetchone()[0] == db.now()
    before = store.load_events(1)
    assert before[-1]["request_id"] == "reg-1"
    assert node_selection.apply(job, finished)
    assert store.load_events(1) == before
    with worker():
        assert not db.connect().execute("SELECT 1 FROM node_jobs WHERE enc_result IS NOT NULL").fetchone()


def test_assistant_vpn_and_immediate_schedule(sites):
    now, _ = sites
    now[0] = START
    c = db.connect()
    c.execute("UPDATE users SET webvpn_enabled=1")
    node_selection.schedule()
    assert not _dispatch()
    c.execute("UPDATE users SET webvpn_enabled=0,selection_assistant_last_seen=?", (db.now(),))
    node_selection.schedule()
    assert not _dispatch() and cs.run_due() == 0
    c.execute("UPDATE users SET selection_assistant_last_seen=NULL")
    assert cs.run_due() == 0
    assert _dispatch() and cs._claim(1, 1, manual=False, assistant=True) is None


@pytest.mark.parametrize("vpn", [True, False])
def test_yield_to_newly_available_route_before_preparation(sites, vpn):
    _, worker = sites
    node_client.sync_once()
    assert _dispatch()
    db.connect().execute("UPDATE users SET webvpn_enabled=?, selection_assistant_last_seen=?",
                         (vpn, None if vpn else db.now()))
    node_client.sync_once()
    assert not _dispatch() and _plan()["status"] == "scheduled"
    with worker():
        assert not _plan()


def test_recover_running_race_reconciles_before_resubmit(sites, monkeypatch):
    now, worker = sites
    race = {**PLAN, "mode": "race", "limit_count": 1, "lessons": [
        *PLAN["lessons"], {"id": 102, "name": "乙", "request": {"lessonAssoc": 102}},
    ]}
    cs._upsert_plan(1, 21, 30, 42, TURN, race)
    node_client.sync_once()
    now[0] = START
    with worker():
        assert cs._claim(1, None, False)
    node_client.sync_once()
    assert _plan()["status"] == "running" and _plan()["attempts"] == 1
    now[0] += 310
    assert cs.run_due() == 0 and _plan()["status"] == "running"
    with pytest.raises(cs.SelectionError):
        selection_assistant.heartbeat(1, 1)
    with worker():
        node_selection.recover()
        monkeypatch.setattr(cs, "_school_selected_ids", lambda *args: {101})
        assert cs.run_due() == 1
        assert _plan()["status"] == "success"
        node_server.harvest()
    node_client.sync_once()
    assert _plan()["attempts"] == 2 and store.selected_ids(_plan()) == {101}


@pytest.mark.parametrize("edit", [True, False])
def test_cancel_and_replace_only_after_confirmation(sites, monkeypatch, edit):
    _, worker = sites
    node_client.sync_once()
    job = _dispatch()

    def change():
        if edit:
            cs._upsert_plan(1, 21, 30, 42, TURN, {**PLAN, "turn_name": "新计划"})
        else:
            cs.cancel_plan(1, 1)

    with monkeypatch.context() as patch:
        def disconnected(*args, **kwargs):
            raise requests.ConnectionError()

        patch.setattr(node_client, "call", disconnected)
        with pytest.raises(cs.SelectionError, match="确认撤回"):
            change()
    assert _dispatch()["job_id"] == job["job_id"]
    change()
    assert not _dispatch()
    with worker():
        assert not _plan()
    assert node_selection.apply(job, {"error": "迟到的旧结果"})
    assert _plan()["status"] == ("scheduled" if edit else "cancelled")
    if edit:
        assert cs._payload(_plan())["turn_name"] == "新计划"


def test_retry_cancellation_requires_no_unconfirmed_submission(sites):
    now, worker = sites
    node_client.sync_once()
    now[0] = START
    with worker():
        assert cs._claim(1, None, False)
    node_client.sync_once()
    assert _plan()["status"] == "running"
    with worker():
        cs._set_pending(1, 101, "unconfirmed")
        cs._retry(1, "正在核对")
    with pytest.raises(cs.SelectionError):
        cs.cancel_plan(1, 1)
    with worker():
        now[0] += 1
        assert cs._claim(1, None, False)
        cs._clear_pending(1)
        cs._retry(1, "暂未选中")
    cs.cancel_plan(1, 1)
    assert _plan()["status"] == "cancelled" and not _dispatch()


def test_failed_and_pending_race_preserved(sites):
    now, worker = sites
    now[0] = START
    cs._upsert_plan(1, 21, 30, 42, TURN, {**PLAN, "mode": "race"})
    db.connect().execute("INSERT INTO selection_race_pending VALUES(1,101,'old-id')")
    node_client.sync_once()
    with worker():
        assert store.race_pending(1) == {101: "old-id"}
        assert cs._claim(1, None, False)
        store.clear_race_pending(1, 101)
        store.set_race_pending(1, 101, "new-id")
        cs._finish(1, "failed", message="请重新登录")
        node_server.harvest()
    node_client.sync_once()
    assert _plan()["status"] == "failed"
    assert store.race_pending(1) == {101: "new-id"}
    assert _plan()["last_error"] == "请重新登录"
    assert not _dispatch()


def test_stale_job_cannot_write_reused_plan_or_account_id(sites):
    node_selection.schedule()
    job = _dispatch()
    original = _plan()
    assert "main-only" not in json.dumps(crypto.decrypt_json(job["enc_payload"], "dispatch-" + job["job_id"], 1))
    db.connect().execute("DELETE FROM users")
    _create()
    assert _plan()["id"] == original["id"] and original["payload_json"] != _plan()["payload_json"]
    assert node_selection.apply(job, {"error": "旧账号结果"})
    assert _plan()["status"] == "scheduled" and not _plan()["last_error"]
    assert not _dispatch()
