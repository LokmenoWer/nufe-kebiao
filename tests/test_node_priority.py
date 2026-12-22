"""跨主站与节点的执行权交接，复用两套独立数据库及模拟 RPC。"""

import pytest
import requests

from app import course_selection as cs
from app import db, node_client, node_selection, node_server
from app import selection_assistant as sa
from tests import test_node_selection as sim

sites = sim.sites


def test_unsent_node_plan_yields_without_waiting_for_network(sites, monkeypatch):
    now, worker = sites
    node_selection.schedule()
    old = sim._dispatch()
    assert old["sent"] == node_client.UNSENT
    monkeypatch.setattr(node_client, "call", lambda *a, **k: pytest.fail("未发出的计划不需要等待节点确认"))
    now[0] = sim.START - 1
    assert sa.claim(1)["plan"]["attempts"] == 1
    assert not sim._dispatch() and sim._plan()["executor"] == "assistant"
    # 后台投递线程已读到旧行，真正发出前必须复查。
    node_client._deliver(old)
    with worker():
        assert not sim._plan()


@pytest.mark.parametrize("via_sync", [False, True])
def test_local_takes_over_while_node_is_preparing(sites, via_sync):
    now, worker = sites
    node_client.sync_once()
    job = sim._dispatch()
    now[0] = sim.START - 10
    with worker():
        preparing = cs._claim(1, None, manual=False)
        assert preparing["executor"] == "preparing"
        cs._inflight.add(1)
        progress = node_selection.progress(1)
    node_selection.apply_progress(job, progress)
    assert sim._plan()["status"] == "running"

    now[0] = sim.START - 1
    if via_sync:
        sa.sync(1, [])
        assert not sim._dispatch()
    claim = sa.claim(1)
    assert claim["plan"]["attempts"] == 1 and claim["cookies"][0]["value"] == "first"
    assert not sim._dispatch() and sim._plan()["executor"] == "assistant"
    now[0] = sim.START
    with worker():
        with pytest.raises(cs._HandedOff):
            cs._seal_execution(preparing)
        cs._inflight.discard(1)
        node_server.harvest()
        assert not sim._plan() and not db.connect().execute("SELECT 1 FROM users").fetchone()
        assert cs.run_due() == 0
    # 延迟到达的撤回前进度不能覆盖本地执行状态和已提交编号。
    sa.pending(1, 1, 101, "local-request")
    node_selection.apply_progress(job, progress)
    assert sim._plan()["pending_request_id"] == "local-request"
    assert sa.heartbeat(1, 1)["ok"]
    sa.finish(1, 1, "success", 101, "已选中", "local-request")
    assert sim._plan()["status"] == "success" and sim._plan()["attempts"] == 1


def test_helper_never_takes_over_after_node_submission(sites):
    now, worker = sites
    node_client.sync_once()
    job = sim._dispatch()
    now[0] = sim.START - 1
    with worker():
        preparing = cs._claim(1, None, manual=False)
        now[0] = sim.START
        cs._seal_execution(preparing)
        cs._set_pending(1, 101, "node-request")
    assert sa.claim(1)["plan"] is None
    assert sim._dispatch()["job_id"] == job["job_id"]
    assert cs._claim(1, 1, manual=True) is None
    with worker():
        assert sim._plan()["pending_request_id"] == "node-request"
        cs._record_success(sim._plan(), sim.PLAN["lessons"][0], "node-request")
        node_server.harvest()
    node_client.sync_once()
    assert sim._plan()["status"] == "success" and sim._plan()["attempts"] == 1
    assert not sim._dispatch() and sa.claim(1)["plan"] is None


def test_unsupported_helper_and_lost_withdrawal_reply_do_not_authorize_claim(sites, monkeypatch):
    now, worker = sites
    cs._upsert_plan(1, 21, 30, 42, sim.TURN, {**sim.PLAN, "mode": "race"})
    node_client.sync_once()
    now[0] = sim.START - 10
    assert sa.claim(1, ["multiple"])["plan"] is None
    assert sim._dispatch()
    with worker():
        assert sim._plan()["status"] == "scheduled"
    rpc = node_client.call
    lost = []

    def lose_reply(action, data, **kwargs):
        reply = rpc(action, data, **kwargs)
        if action == "withdraw":
            lost.append(reply)
            raise requests.ConnectionError("撤回回执丢失")
        return reply

    with monkeypatch.context() as patch:
        patch.setattr(node_client, "call", lose_reply)
        assert sa.claim(1, ["race"])["plan"] is None
    assert lost == [{"released": True}]
    assert sim._dispatch() and sim._plan()["attempts"] == 0
    with worker():
        assert not sim._plan()
    node_client.sync_once()
    assert not sim._dispatch()
    assert sa.claim(1, ["race"])["plan"]["attempts"] == 1


def test_manual_retry_queues_failed_plan_for_assistant_preserving_request(sites):
    now, _ = sites
    now[0] = sim.START
    sa.sync(1, [])
    with db.tx() as c:
        c.execute("""UPDATE selection_plans SET status='failed',attempts=1,finished_at=?,pending_request_id='pending-1',
                     pending_lesson_id=101,pending_operation='add' WHERE id=1""", (db.now(),))
    assert sa.claim(1)["plan"] is None
    assert cs.enqueue(1, 1, manual=True)["status"] == "scheduled"
    assert cs.run_due() == 0 and not sim._dispatch()
    plan = sa.claim(1)["plan"]
    assert plan["pending_request_id"] == "pending-1" and plan["attempts"] == 2


def test_announcement_before_seal_even_if_prefer_local_has_not_run(sites, monkeypatch):
    now, _ = sites
    now[0] = sim.START - 15
    monkeypatch.setattr(node_client, "connected", lambda: False)
    preparing = cs._claim(1, None, manual=False)
    assert preparing["executor"] == "preparing"
    # 助手刚登记能力和在线时间，尚未调用 prefer_local，此时开抢。
    db.connect().execute("UPDATE users SET selection_assistant_last_seen=?", (db.now(),))
    now[0] = sim.START
    with pytest.raises(cs._HandedOff):
        cs._seal_execution(preparing)
    assert sa.claim(1)["plan"]["attempts"] == 1
    assert sim._plan()["executor"] == "assistant"


def test_worker_with_pending_request_cannot_yield(sites):
    now, worker = sites
    db.connect().execute("UPDATE selection_plans SET pending_request_id='keep',pending_lesson_id=101")
    node_client.sync_once()
    now[0] = sim.START - 5
    assert sa.claim(1)["plan"] is None
    assert sim._dispatch()
    with worker():
        assert sim._plan()["pending_request_id"] == "keep"
        assert sim._plan()["status"] == "scheduled"
