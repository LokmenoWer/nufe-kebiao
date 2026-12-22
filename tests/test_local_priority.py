"""本地助手、主站和计划节点共同竞争同一个计划。仅使用测试库和模拟学校会话。"""

import threading
from concurrent.futures import ThreadPoolExecutor
from unittest.mock import Mock

import pytest
from fastapi.testclient import TestClient

from app import config, crypto, db, node_client, node_selection
from app import course_selection as cs
from app import selection_assistant as sa
from app.main import app

START = 1_900_000_000
TURN = {"start_at": START, "end_at": START + 3600}
LESSON = {"id": 101, "name": "模拟课", "request": {"lessonAssoc": 101}}
TOKEN = sa.TOKEN_PREFIX + "a" * 43


@pytest.fixture()
def clock(monkeypatch, tmp_path):
    now = [START]
    monkeypatch.setattr(db, "now", lambda: now[0])
    monkeypatch.setattr(db, "DB_PATH", tmp_path / "local.db")
    monkeypatch.setattr(db, "_local", threading.local())
    monkeypatch.setattr(config, "SCHOOL_NODE_PLANS", True)
    monkeypatch.setattr(config, "SCHOOL_NODE_WORKER", False)
    monkeypatch.setattr(cs, "_stop", threading.Event())
    monkeypatch.setattr(cs, "_inflight", set())
    monkeypatch.setattr(cs, "_executor", Mock(submit=lambda *a: pytest.fail("主站不应抢占本地计划")))
    monkeypatch.setattr(node_client, "call", lambda *a, **k: pytest.fail("本地助手不依赖节点"))
    db.init()
    with db.tx() as c:
        cookies = [{"name": "SESSION", "value": "test", "domain": "jwxt.nufe.edu.cn", "path": "/", "secure": True}]
        c.execute("""INSERT INTO users(id,student_id,created_at,enc_cookies,selection_assistant_hash)
                     VALUES(1,'local-test',?,?,?)""", (START, crypto.encrypt_json(cookies, "cookies", 1), sa._hash(TOKEN)))
    cs._upsert_plan(1, 21, 30, 42, TURN, {"mode": "single", "lessons": [LESSON]})
    yield now
    db.connect().close()


def _plan():
    return db.connect().execute("SELECT * FROM selection_plans WHERE id=1").fetchone()


def test_local_wins_manual_scheduled_and_concurrent_claims(clock):
    sa.sync(1, [])
    assert cs.run_due() == 0
    assert cs._claim(1, 1, manual=False) is None
    with pytest.raises(cs.SelectionError, match="本地助手") as exc:
        cs._claim(1, 1, manual=True)
    assert exc.value.status == 409
    barrier = threading.Barrier(2)

    def claim():
        barrier.wait(timeout=5)
        return sa.claim(1)

    with ThreadPoolExecutor(max_workers=2) as pool:
        results = [pool.submit(claim) for _ in range(2)]
        [winner] = [reply for future in results if (reply := future.result())["plan"]]
    assert winner["plan"]["id"] == 1 and winner["cookies"][0]["value"] == "test"
    assert _plan()["attempts"] == 1 and _plan()["executor"] == "assistant"
    assert not node_selection.delegated(db.connect(), 1)


@pytest.mark.parametrize("preheat_fails", [False, True])
def test_late_helper_inherits_first_attempt_during_server_preheat(clock, monkeypatch, preheat_fails):
    monkeypatch.setattr(config, "SCHOOL_NODE_PLANS", False)
    clock[0] = START - cs.PREPARE_SECONDS
    server = cs._claim(1, 1, manual=False)
    assert server["executor"] == "preparing"
    claimed = []

    def token(uid, session):
        clock[0] = START - 1
        claimed.append(sa.claim(uid)["plan"])
        clock[0] = START
        if preheat_fails:
            raise cs.SelectionError("预热失败", 401)
        return session, "test"

    monkeypatch.setattr(cs, "_session", lambda uid: object())
    monkeypatch.setattr(cs, "_token", token)
    monkeypatch.setattr(cs, "_reconcile", lambda *a: pytest.fail("已交给助手的计划不能继续执行"))
    cs._execute(server)
    assert claimed[0]["attempts"] == 1
    assert _plan()["status"] == "running" and _plan()["executor"] == "assistant"
    assert sa.heartbeat(1, 1)["ok"]


def test_server_queue_failure_cannot_reset_plan_already_claimed_by_helper(clock, monkeypatch):
    monkeypatch.setattr(config, "SCHOOL_NODE_PLANS", False)
    clock[0] = START - cs.PREPARE_SECONDS

    def reject(_execute, row):
        assert row["executor"] == "preparing"
        assert sa.claim(1)["plan"]["id"] == 1
        raise RuntimeError("队列已关闭")

    monkeypatch.setattr(cs._executor, "submit", reject)
    with pytest.raises(RuntimeError, match="队列已关闭"):
        cs.enqueue(1)
    assert _plan()["executor"] == "assistant" and _plan()["status"] == "running"
    assert _plan()["next_attempt_at"] is None and not cs._inflight
    assert sa.heartbeat(1, 1)["ok"]


def test_temporary_disconnect_does_not_preempt_active_local_plan(clock):
    clock[0] = START - cs.PREPARE_SECONDS
    assert sa.claim(1)["plan"]["id"] == 1
    clock[0] = START
    sa.pending(1, 1, 101, "school-request")
    # 超过助手的在线判定时间，但执行心跳还未超时。
    clock[0] += cs.ASSISTANT_ONLINE_SECONDS + 10
    assert cs.run_due() == 0 and cs._claim(1, 1, manual=True) is None
    assert sa.heartbeat(1, 1)["ok"]
    assert sa.status(1)["last_seen_at"] == _plan()["started_at"] == db.now()
    # 最初的执行租期已经过期，有效心跳已续期，等待学校确认的编号仍然属于助手。
    clock[0] = START + 301
    assert cs.run_due() == 0 and sa.claim(1)["plan"] is None
    assert _plan()["pending_request_id"] == "school-request"
    sa.finish(1, 1, "success", 101, "已选中", "school-request")
    assert _plan()["status"] == "success" and _plan()["attempts"] == 1


def test_racing_heartbeat_wins_before_stale_claim_is_recovered(clock, monkeypatch):
    assert sa.claim(1)["plan"]
    clock[0] += 301
    scanned, renewed = threading.Event(), threading.Event()

    def stale_scan(row):
        scanned.set()
        assert renewed.wait(timeout=5)
        return False

    monkeypatch.setattr(cs, "_monitoring", stale_scan)
    with ThreadPoolExecutor(max_workers=1) as pool:
        scan = pool.submit(cs.run_due)
        try:
            assert scanned.wait(timeout=5)
            assert sa.heartbeat(1, 1)["ok"]
        finally:
            renewed.set()
        assert scan.result() == 0
    assert _plan()["started_at"] == db.now()
    assert _plan()["status"] == "running" and _plan()["executor"] == "assistant"


@pytest.mark.parametrize("owner", ["server", "preparing", "node"])
def test_stale_callbacks_cannot_renew_or_change_another_executor(clock, owner, monkeypatch):
    assert sa.claim(1)["plan"]
    sa.pending(1, 1, 101, "keep")
    clock[0] += 301
    if owner == "server":
        monkeypatch.setattr(config, "SCHOOL_NODE_PLANS", False)
        monkeypatch.setattr(cs, "enqueue", lambda plan_id: cs._claim(plan_id, None, manual=False))
        assert cs.run_due() == 1 and _plan()["executor"] == "server"
        assert _plan()["pending_request_id"] == "keep"
    else:
        with db.tx() as c:
            if owner == "node":
                node_client.reserve(c, kind="selection", user_id=1, plan_id=1, execute_at=db.now(),
                                    expires_at=TURN["end_at"], fingerprint="other", payload={})
            else:
                c.execute("UPDATE selection_plans SET executor=? WHERE id=1", (owner,))
    before = dict(_plan())
    client = TestClient(app, headers={"Authorization": f"Bearer {TOKEN}"})
    for path, body in (
        ("heartbeat", {}),
        ("pending", {"lesson_id": 101, "request_id": "overwrite"}),
        ("pending/clear", {}),
        ("event", {"stage": "submit", "outcome": "started"}),
        ("finish", {"outcome": "success", "lesson_id": 101}),
    ):
        response = client.post(f"/assistant/{path}", json={"plan_id": 1, **body})
        assert response.status_code == 409, response.text
    assert sa.status(1)["last_seen_at"] == START
    assert dict(_plan()) == before
    assert not db.connect().execute("SELECT 1 FROM selection_events").fetchone()


@pytest.mark.parametrize("announce", ["sync", "claim"])
def test_handoff_uses_current_features_and_waits_for_release(clock, monkeypatch, announce):
    cs._upsert_plan(1, 21, 30, 42, TURN, {"mode": "race", "lessons": [LESSON]})
    with db.tx() as c:
        c.execute("""UPDATE users SET selection_assistant_features='["race"]',
                     selection_assistant_last_seen=? WHERE id=1""", (START - 100,))
        node_client.reserve(c, kind="selection", user_id=1, plan_id=1, execute_at=START - 20,
                            expires_at=TURN["end_at"], fingerprint="test", payload={})
    seen = []

    def handoff(uid):
        assert not db.connect().in_transaction
        assert sa.status(uid)["last_seen_at"] == db.now()
        seen.append(sa.status(uid)["features"])
        # 模拟节点暂时未确认撤销，下一次请求才允许交接。
        if len(seen) == 3:
            with db.tx() as c:
                c.execute("DELETE FROM node_dispatch WHERE plan_id=1")

    monkeypatch.setattr(node_selection, "prefer_local", handoff)
    getattr(sa, announce)(1, ["multiple"])
    assert sa.claim(1, ["race"])["plan"] is None
    assert _plan()["attempts"] == 0
    assert sa.claim(1, ["race"])["plan"]["mode"] == "race"
    assert seen == [["multiple"], ["race"], ["race"]]
    assert _plan()["executor"] == "assistant"
