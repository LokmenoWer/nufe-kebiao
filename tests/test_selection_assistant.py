import io
import json
import time
import zipfile
from concurrent.futures import ThreadPoolExecutor
from threading import Barrier, Event

import pytest
from fastapi import Response, WebSocketDisconnect
from fastapi.testclient import TestClient

from app import course_selection as cs
from app import crypto, db, reloader
from app import selection_assistant as sa
from app.main import app
from app.routers import selection
from app.security import create_session

NOW = time.time()


@pytest.fixture()
def uid():
    db.init()
    with db.tx() as c:
        c.execute("DELETE FROM users")
        return c.execute("INSERT INTO users(student_id,created_at) VALUES('2120250000',?)", (NOW,)).lastrowid


def _package(uid, tmp_path, monkeypatch):
    dist = tmp_path / "assistant" / "dist"
    dist.mkdir(parents=True, exist_ok=True)
    (dist / "selection-helper-linux-amd64").write_bytes(b"portable-binary")
    monkeypatch.setattr(sa, "ROOT", tmp_path)
    monkeypatch.setattr(sa, "PUBLIC_BASE_URL", "https://testserver")
    content = sa.package(uid, "linux-amd64")
    with zipfile.ZipFile(io.BytesIO(content)) as archive:
        assert set(archive.namelist()) == {"selection-helper", "selection-helper.json", "使用说明.txt", "启动助手.command"}
        assert archive.read("selection-helper") == b"portable-binary"
        return json.loads(archive.read("selection-helper.json"))


def _plan(uid, mode="single", monitor_first=False, auto_drop=False, target_count=None):
    lessons = [
        {"id": 1, "name": "瑜伽2", "request": {"lessonAssoc": 1, "virtualCost": None, "scheduleGroupAssoc": 11}},
    ]
    if mode in ("multiple", "race") or monitor_first:
        lessons.append(
            {"id": 2, "name": "网球2", "request": {"lessonAssoc": 2, "virtualCost": None, "scheduleGroupAssoc": 22}},
        )
    if mode == "race":
        lessons.append({"id": 3, "name": "游泳2", "request": {"lessonAssoc": 3, "virtualCost": None}})
    payload = {"turn_name": "体育2选课", "mode": mode, "monitor_first": monitor_first,
               "auto_drop": auto_drop, "lessons": lessons}
    if mode == "race":
        payload.update(limit_count=2, target_count=1, turn_lesson_ids=[1, 2, 3, 4])
    elif target_count is not None:
        payload.update(limit_count=target_count, target_count=target_count)
    with db.tx() as c:
        c.execute("UPDATE users SET enc_cookies=? WHERE id=?", (crypto.encrypt_json([
            {"name": "SESSION", "value": "school-session", "domain": "jwxt.nufe.edu.cn", "path": "/", "secure": True},
        ], "cookies", uid), uid))
        return c.execute("""INSERT INTO selection_plans(
            user_id,student_assoc,turn_id,semester_id,start_at,end_at,payload_json,status,attempts,created_at,updated_at)
            VALUES(?,122385,1321,181,?,?,?,'scheduled',0,?,?)""",
            (uid, NOW - 10, NOW + 1000, crypto.encrypt_json(payload, "selection_plan", uid), NOW, NOW)).lastrowid


def test_package_authenticates_and_rotates_token(uid, tmp_path, monkeypatch):
    first = _package(uid, tmp_path, monkeypatch)
    assert first["workers"] == 6 and first["requests_per_second"] == 12
    assert sa.authenticate(first["token"]) == uid
    assert sa.status(uid)["enabled"] is True
    second = _package(uid, tmp_path, monkeypatch)
    with pytest.raises(sa.cs.SelectionError, match="配对已失效"):
        sa.authenticate(first["token"])
    assert sa.authenticate(second["token"]) == uid
    sa.revoke(uid)
    with pytest.raises(sa.cs.SelectionError, match="配对已失效"):
        sa.authenticate(second["token"])


@pytest.fixture()
def helper_client(uid, tmp_path, monkeypatch):
    token = _package(uid, tmp_path, monkeypatch)["token"]
    return TestClient(app, headers={"Authorization": f"Bearer {token}"})


@pytest.mark.parametrize("headers", [{}, {"Authorization": "Bearer invalid"}])
def test_assistant_ws_denies_upgrade_without_pairing(headers):
    with pytest.raises(WebSocketDisconnect) as exc:
        with TestClient(app).websocket_connect("/assistant/ws", headers=headers):
            pytest.fail("unpaired WebSocket was accepted")
    assert exc.value.code == 1008


def test_assistant_ws_requires_secure_transport_and_rechecks_revocation(uid, helper_client, monkeypatch):
    monkeypatch.setattr(selection, "FORCE_HTTPS", True)
    with pytest.raises(WebSocketDisconnect) as exc:
        with helper_client.websocket_connect("/assistant/ws"):
            pytest.fail("cleartext WebSocket was accepted")
    assert exc.value.code == 1008
    with helper_client.websocket_connect("wss://testserver/assistant/ws") as socket:
        socket.send_json({"id": 1, "path": "ping", "body": {}})
        assert socket.receive_json()["body"]["status"]["enabled"]
        sa.revoke(uid)
        socket.send_json({"id": 2, "path": "claim", "body": {}})
        reply = socket.receive_json()
        assert reply["id"] == 2 and reply["status"] == 401
        assert "配对已失效" in reply["body"]["detail"]
        assert socket.receive()["code"] == 1008


def test_assistant_ws_race_round_trip(uid, helper_client, monkeypatch):
    plan_id = _plan(uid, mode="race")
    monkeypatch.setattr(sa.service, "request_refresh", lambda *args: None)
    with helper_client.websocket_connect("/assistant/ws") as socket:
        def rpc(rpc_id, path, **body):
            socket.send_json({"id": rpc_id, "path": path, "body": body})
            reply = socket.receive_json()
            assert reply["id"] == rpc_id and reply["status"] == 200
            return reply["body"]

        features = sorted(sa.PLAN_FEATURES)
        assert rpc(1, "sync", features=features)["ok"]
        claimed = rpc(2, "claim", features=features)["plan"]
        assert claimed["id"] == plan_id
        assert claimed["turn_lesson_ids"] == [1, 2, 3, 4]
        assert claimed["limit_count"] == 2
        assert "parallel_first" in sa.status(uid)["features"]
        assert rpc(3, "heartbeat", plan_id=plan_id)["ok"]
        request = {"plan_id": plan_id, "lesson_id": 2, "request_id": "r2"}
        assert rpc(4, "pending", **request)["ok"]
        assert rpc(5, "event", **request, stage="submit", outcome="accepted")["ok"]
        assert cs.plans(uid)[0]["pending_lesson_ids"] == [2]
        assert rpc(6, "pending/clear", **request)["ok"]
        assert not cs.plans(uid)[0]["pending_lesson_ids"]
        assert rpc(7, "finish", **request, outcome="success")["continue"]
        assert not rpc(8, "finish", plan_id=plan_id, outcome="race_done")["continue"]
    assert cs.plans(uid)[0]["selected_lesson_id"] == 2


def test_assistant_ws_errors_and_size_limit(helper_client):
    with helper_client.websocket_connect("/assistant/ws") as socket:
        socket.send_text("invalid")
        assert socket.receive_json()["status"] == 422
        for path, body, status in [
            ("unrecognized", {}, 404),
            ("claim", {"features": ["x" * 31]}, 422),
            ("pending", {"plan_id": 1}, 422),
            ("heartbeat", {"plan_id": 999}, 409),
        ]:
            socket.send_json({"id": 3, "path": path, "body": body})
            reply = socket.receive_json()
            assert reply["status"] == status and reply["id"] == 3 and reply["body"]["detail"]
        socket.send_text("课" * 12000)
        assert socket.receive()["code"] == 1009


def test_assistant_ws_parallel_rpc_does_not_hold_reload_barrier_between_calls(helper_client, monkeypatch):
    started, release = Event(), Event()

    def slow_sync(uid, features):
        assert reloader._in_request_ctx.get()
        started.set()
        assert release.wait(5)
        return {"ok": True}

    monkeypatch.setattr(sa, "sync", slow_sync)
    before = reloader._inflight_requests
    with helper_client.websocket_connect("/assistant/ws") as socket:
        try:
            socket.send_json({"id": 10, "path": "sync", "body": {}})
            assert started.wait(5)
            socket.send_json({"id": 11, "path": "ping", "body": {}})
            reply = socket.receive_json()
            assert reply["id"] == 11 and reply["status"] == 200
            assert reloader._inflight_requests == before + 1
        finally:
            release.set()
        assert socket.receive_json() == {"id": 10, "status": 200, "body": {"ok": True}}
        assert reloader._inflight_requests == before


def test_web_download_returns_personalized_zero_dependency_zip(uid, tmp_path, monkeypatch):
    client = TestClient(app)
    response = Response()
    csrf = create_session(response, uid, keep_login=False)
    cookie = response.headers["set-cookie"].split(";", 1)[0]
    name, value = cookie.split("=", 1)
    client.cookies.set(name, value)
    dist = tmp_path / "assistant" / "dist"
    dist.mkdir(parents=True)
    (dist / "selection-helper-windows-amd64.exe").write_bytes(b"windows-binary")
    monkeypatch.setattr(sa, "ROOT", tmp_path)
    monkeypatch.setattr(sa, "PUBLIC_BASE_URL", "https://testserver")
    response = client.post("/api/course-selection/assistant/package/windows-amd64",
                           headers={"Origin": "http://testserver", "X-CSRF-Token": csrf})
    assert response.status_code == 200
    assert response.headers["content-type"] == "application/zip"
    with zipfile.ZipFile(io.BytesIO(response.content)) as archive:
        assert archive.read("selection-helper.exe") == b"windows-binary"
        config = json.loads(archive.read("selection-helper.json"))
    assert config["server"] == "https://testserver"
    assert sa.authenticate(config["token"]) == uid


def test_claim_resume_and_finish_round_trip(uid, monkeypatch):
    plan_id = _plan(uid)
    monkeypatch.setattr(sa.service, "request_refresh", lambda *args: None)
    claimed = sa.claim(uid)
    assert claimed["plan"]["id"] == plan_id
    assert claimed["plan"]["lessons"][0]["request"]["lessonAssoc"] == 1
    assert claimed["cookies"][0]["name"] == "SESSION"
    assert sa.claim(uid)["plan"] is None

    sa.heartbeat(uid, plan_id)
    sa.pending(uid, plan_id, 1, "request-1")
    sa.event(uid, plan_id, 1, "submit", "accepted", "学校已受理", "request-1")
    sa.finish(uid, plan_id, "retry", None, "结果待确认", "request-1")
    fresh = db.connect().execute("SELECT * FROM selection_plans WHERE id=?", (plan_id,)).fetchone()
    assert fresh["status"] == "scheduled" and fresh["pending_request_id"] == "request-1"

    monkeypatch.setattr(db, "now", lambda: fresh["next_attempt_at"])
    resumed = sa.claim(uid)
    assert resumed["plan"]["pending_request_id"] == "request-1"
    sa.finish(uid, plan_id, "success", 1, "已选中 瑜伽2", "request-1")
    fresh = db.connect().execute("SELECT * FROM selection_plans WHERE id=?", (plan_id,)).fetchone()
    assert fresh["status"] == "success" and fresh["selected_lesson_id"] == 1
    assert fresh["pending_request_id"] is None


def test_multiple_course_finish_reports_continue_until_all_selected(uid, monkeypatch):
    plan_id = _plan(uid, mode="multiple")
    monkeypatch.setattr(sa.service, "request_refresh", lambda *args: None)
    assert sa.claim(uid, ["multiple", "auto_drop"])["plan"]["mode"] == "multiple"
    assert sa.finish(uid, plan_id, "success", 1, "已选中 瑜伽2", "request-1")["continue"] is True
    fresh = db.connect().execute("SELECT * FROM selection_plans WHERE id=?", (plan_id,)).fetchone()
    assert fresh["status"] == "running" and cs._selected_ids(fresh) == {1}
    assert sa.finish(uid, plan_id, "success", 2, "已选中 网球2", "request-2")["continue"] is False
    fresh = db.connect().execute("SELECT * FROM selection_plans WHERE id=?", (plan_id,)).fetchone()
    assert fresh["status"] == "success" and cs._selected_ids(fresh) == {1, 2}


def test_multiple_course_finish_stops_at_turn_limit(uid, monkeypatch):
    plan_id = _plan(uid, mode="multiple", target_count=1)
    monkeypatch.setattr(sa.service, "request_refresh", lambda *args: None)
    assert sa.claim(uid, ["multiple", "auto_drop"])["plan"] is None
    claimed = sa.claim(uid, ["multiple", "preference_limit", "turn_limit_scope"])
    assert claimed["plan"]["limit_count"] == 1 and claimed["plan"]["target_count"] == 1
    assert sa.finish(uid, plan_id, "success", 1, "已选中 瑜伽2", "request-1")["continue"] is False
    fresh = db.connect().execute("SELECT * FROM selection_plans WHERE id=?", (plan_id,)).fetchone()
    assert fresh["status"] == "success" and cs._selected_ids(fresh) == {1}


@pytest.mark.parametrize("mode", ["race", "multiple"])
def test_legacy_assistant_receives_target_without_semester_wide_limit(uid, mode):
    _plan(uid, mode=mode, target_count=1)
    claimed = sa.claim(uid, ["race", "multiple", "preference_limit"])["plan"]
    assert claimed["limit_count"] is None and claimed["target_count"] == 1
    assert claimed["turn_lesson_ids"] == []


def test_race_requires_capable_assistant_or_server_handoff(uid, monkeypatch):
    plan_id = _plan(uid, mode="race")
    old = ["multiple", "preference_limit", "monitor_first", "auto_drop", "seat_swap", "active_sync"]
    claimed = []
    monkeypatch.setattr(cs, "enqueue", lambda plan_id: claimed.append(plan_id) or {"id": plan_id})
    monkeypatch.setattr(db, "now", lambda: NOW)
    cs._stop.clear()
    sa.sync(uid, old)
    legacy = sa.claim(uid, old)
    assert legacy["plan"] is None and legacy["upcoming"][0]["mode"] == "race"
    assert cs.run_due() == 1 and claimed == [plan_id]

    sa.sync(uid, [*old, "race"])
    assert "race" in sa.status(uid)["features"]
    assert cs.run_due() == 0
    plan = sa.claim(uid, ["race", "turn_limit_scope"])["plan"]
    assert plan["id"] == plan_id and plan["mode"] == "race"
    assert plan["limit_count"] == 2 and plan["target_count"] == 1
    assert not plan["monitor_first"] and not plan["auto_drop"]
    assert not plan["pending_requests"]


def test_legacy_assistant_rechecks_mode_if_edited_during_claim(uid, monkeypatch):
    plan_id = _plan(uid, mode="race")
    row = db.connect().execute("SELECT * FROM selection_plans WHERE id=?", (plan_id,)).fetchone()
    original = {**cs._payload(row), "mode": "single", "limit_count": None}
    with db.tx() as c:
        c.execute("UPDATE selection_plans SET payload_json=? WHERE id=?",
                  (crypto.encrypt_json(original, "selection_plan", uid), plan_id))
    claim = cs._claim

    def edit_before_claim(*args, **kwargs):
        # The old helper saw a compatible plan in the candidate list, but it changed before the lease.
        with db.tx() as c:
            c.execute("UPDATE selection_plans SET payload_json=? WHERE id=?", (row["payload_json"], plan_id))
        return claim(*args, **kwargs)

    with monkeypatch.context() as patch:
        patch.setattr(cs, "_claim", edit_before_claim)
        assert sa.claim(uid)["plan"] is None
    current = sa.claim(uid, ["race"])["plan"]
    assert current["id"] == plan_id and current["mode"] == "race" and current["attempts"] == 1


def test_race_assistant_api_resumes_pending_by_lesson_after_success(uid, tmp_path, monkeypatch):
    plan_id = _plan(uid, mode="race")
    token = _package(uid, tmp_path, monkeypatch)["token"]
    client = TestClient(app, headers={"Authorization": f"Bearer {token}"})
    refreshes = []
    monkeypatch.setattr(sa.service, "request_refresh", lambda user, reason: refreshes.append(user))

    def post(path, **body):
        response = client.post(f"/assistant/{path}", json={"plan_id": plan_id, **body})
        assert response.status_code == 200, response.text
        return response.json()

    def claim():
        return client.post("/assistant/claim", json={"features": ["race"]}).json()["plan"]

    def resume():
        assert post("finish", outcome="race_done") == {"ok": True, "continue": False}
        plan = cs.plans(uid)[0]
        assert plan["status"] == "scheduled" and not refreshes
        monkeypatch.setattr(db, "now", lambda: plan["next_attempt_at"])
        return claim()

    assert claim()["id"] == plan_id
    for lesson in (3, 2, 1):
        post("pending", lesson_id=lesson, request_id=f"req-{lesson}")
    post("pending", lesson_id=1, request_id="req-1")  # HTTP replay is safe.
    post("pending/clear", lesson_id=2, request_id="req-2")
    summary = cs.plans(uid)[0]
    assert summary["pending_lesson_ids"] == [1, 3] and summary["pending_lesson_id"] == 1
    assert resume()["pending_requests"] == {"1": "req-1", "3": "req-3"}

    post("finish", outcome="success", lesson_id=3, request_id="req-3")
    post("pending", lesson_id=3, request_id="req-3")  # Late delivery must not re-open the winner.
    resumed = resume()
    # The helper uses selected_lesson_ids to stop fresh submissions and only poll outstanding IDs.
    assert resumed["selected_lesson_ids"] == [3]
    assert resumed["pending_requests"] == {"1": "req-1"}
    assert resumed["pending_request_id"] is None
    post("pending/clear", lesson_id=1)
    assert post("finish", outcome="race_done") == {"ok": True, "continue": False}
    final = cs.plans(uid)[0]
    assert final["status"] == "success" and final["selected_lesson_id"] == 3
    assert final["pending_lesson_ids"] == [] and final["pending_lesson_id"] is None
    assert claim() is None and refreshes == [uid]


def test_race_concurrent_success_reports_are_merged_until_race_done(uid, monkeypatch):
    plan_id = _plan(uid, mode="race")
    refreshes = []
    monkeypatch.setattr(sa.service, "request_refresh", lambda user, reason: refreshes.append(user))
    assert sa.claim(uid, ["race"])["plan"]["id"] == plan_id
    for lesson in (1, 2):
        sa.pending(uid, plan_id, lesson, f"req-{lesson}")
    ready = Barrier(2, timeout=5)

    def report(lesson):
        ready.wait()
        return sa.finish(uid, plan_id, "success", lesson, "选课成功", f"req-{lesson}")

    with ThreadPoolExecutor(max_workers=2) as pool:
        reports = list(pool.map(report, [1, 2]))
    assert all(report["ok"] for report in reports)
    sa.finish(uid, plan_id, "success", 1, "重发结果", "req-1")
    plan = cs.plans(uid)[0]
    assert plan["status"] == "running" and not refreshes
    assert plan["selected_lesson_ids"] == [1, 2] and not plan["pending_lesson_ids"]
    assert plan["selected_lesson_id"] in (1, 2)
    assert sorted(e["request_id"] for e in plan["events"] if e["status"] == "success") == ["req-1", "req-2"]
    assert sa.finish(uid, plan_id, "race_done", None, "", None)["continue"] is False
    final = cs.plans(uid)[0]
    assert final["status"] == "success" and final["selected_lesson_ids"] == [1, 2]
    assert final["selected_lesson_id"] == plan["selected_lesson_id"]
    assert "瑜伽2" in final["result_text"] and "网球2" in final["result_text"]
    assert refreshes == [uid]


def test_race_invalid_reports_leave_pending_requests_intact(uid, tmp_path, monkeypatch):
    plan_id = _plan(uid, mode="race")
    token = _package(uid, tmp_path, monkeypatch)["token"]
    client = TestClient(app, headers={"Authorization": f"Bearer {token}"})
    assert sa.claim(uid, ["race"])["plan"]["id"] == plan_id
    sa.pending(uid, plan_id, 1, "req-1")
    for path, data, status in [
        ("pending", {"lesson_id": 1, "request_id": "replacement"}, 409),
        ("pending", {"lesson_id": 2, "request_id": "drop-2", "operation": "drop"}, 422),
        ("pending", {"lesson_id": 99, "request_id": "req-99"}, 422),
        ("pending/clear", {}, 422),
        ("pending/clear", {"lesson_id": 99}, 422),
        ("pending/clear", {"lesson_id": 1, "request_id": "stale-1"}, 409),
        ("finish", {"lesson_id": 99, "outcome": "success"}, 422),
        ("finish", {"lesson_id": 1, "outcome": "success", "request_id": "stale-1"}, 409),
        ("finish", {"lesson_id": 1, "outcome": "removed"}, 409),
        ("finish", {"lesson_id": 1, "outcome": "dropped"}, 409),
    ]:
        response = client.post(f"/assistant/{path}", json={"plan_id": plan_id, **data})
        assert response.status_code == status, (path, data, response.text)
    assert sa.store.race_pending(plan_id) == {1: "req-1"}
    sa.clear_pending(uid, plan_id, 1)
    sa.finish(uid, plan_id, "race_done", None, "志愿已满", None)
    plan = cs.plans(uid)[0]
    assert plan["status"] == "scheduled" and not plan["selected_lesson_ids"]
    assert plan["next_attempt_at"] is not None


def test_sequential_assistant_keeps_legacy_clear_and_rejects_race_done(uid):
    plan_id = _plan(uid)
    sa.claim(uid)
    sa.pending(uid, plan_id, 1, "req-1")
    sa.clear_pending(uid, plan_id)
    assert cs.plans(uid)[0]["pending_lesson_ids"] == []
    with pytest.raises(cs.SelectionError) as error:
        sa.finish(uid, plan_id, "race_done", None, "", None)
    assert error.value.status == 422


def test_first_choice_monitor_is_claimable_only_by_assistant(uid, monkeypatch):
    plan_id = _plan(uid, monitor_first=True, auto_drop=True)
    monkeypatch.setattr(sa.service, "request_refresh", lambda *args: None)
    claimed = sa.claim(uid, ["multiple", "auto_drop", "seat_swap"])
    assert claimed["plan"]["monitor_first"] is True
    assert sa.finish(uid, plan_id, "success", 2, "已选中 网球2", "request-2")["continue"] is False
    fresh = db.connect().execute("SELECT * FROM selection_plans WHERE id=?", (plan_id,)).fetchone()
    assert fresh["status"] == "monitoring" and cs._selected_ids(fresh) == {2}
    assert cs._claim(plan_id, uid, manual=False) is None

    claimed = sa.claim(uid, ["multiple", "auto_drop", "seat_swap"])
    assert claimed["plan"]["selected_lesson_ids"] == [2]
    assert sa.finish(uid, plan_id, "retry", None, "继续监控", None)["continue"] is False
    fresh = db.connect().execute("SELECT * FROM selection_plans WHERE id=?", (plan_id,)).fetchone()
    assert fresh["status"] == "monitoring"
    next_at = fresh["next_attempt_at"]
    monkeypatch.setattr(db, "now", lambda: next_at)
    assert sa.claim(uid, ["multiple", "auto_drop", "seat_swap"])["plan"]["id"] == plan_id
    assert sa.finish(uid, plan_id, "dropped", 2, "已退掉 网球2", "drop-2")["continue"] is True
    fresh = db.connect().execute("SELECT * FROM selection_plans WHERE id=?", (plan_id,)).fetchone()
    assert fresh["status"] == "running" and cs._selected_ids(fresh) == set() and fresh["monitor_started"] == 1
    assert fresh["recovery_lesson_id"] == 2
    sa.finish(uid, plan_id, "success", 1, "已选中 瑜伽2", "request-1")
    fresh = db.connect().execute("SELECT * FROM selection_plans WHERE id=?", (plan_id,)).fetchone()
    assert fresh["status"] == "success" and cs._selected_ids(fresh) == {1}


def test_legacy_assistant_skips_new_plan_and_server_can_execute(uid, monkeypatch):
    plan_id = _plan(uid, mode="multiple")
    assert sa.claim(uid)["plan"] is None
    assert sa.status(uid)["features"] == []
    claimed = []
    cs._stop.clear()
    monkeypatch.setattr(cs, "enqueue", lambda plan_id: claimed.append(plan_id) or {"id": plan_id})
    with db.tx() as c:
        c.execute("UPDATE users SET selection_assistant_last_seen=? WHERE id=?", (NOW, uid))
    assert cs.run_due() == 1 and claimed == [plan_id]
    assert sa.claim(uid, ["multiple", "auto_drop"])["plan"]["id"] == plan_id


def test_manually_removed_fallback_is_not_auto_restored(uid, monkeypatch):
    plan_id = _plan(uid, monitor_first=True, auto_drop=True)
    monkeypatch.setattr(sa.service, "request_refresh", lambda *args: None)
    sa.claim(uid, ["seat_swap"])
    sa.finish(uid, plan_id, "success", 2, "已选中 网球2", "request-2")
    sa.claim(uid, ["seat_swap"])
    assert sa.finish(uid, plan_id, "removed", 2, "用户已手动退选", None)["continue"] is True
    fresh = db.connect().execute("SELECT * FROM selection_plans WHERE id=?", (plan_id,)).fetchone()
    assert cs._selected_ids(fresh) == set() and fresh["recovery_lesson_id"] is None


def test_old_assistant_cannot_execute_seat_swap_without_restore_support(uid):
    plan_id = _plan(uid, monitor_first=True, auto_drop=True)
    assert sa.claim(uid, ["multiple", "monitor_first", "auto_drop"])["plan"] is None
    claimed = sa.claim(uid, ["multiple", "monitor_first", "auto_drop", "seat_swap"])
    assert claimed["plan"]["id"] == plan_id


def test_online_assistant_has_priority_and_server_resumes_after_timeout(uid, monkeypatch):
    plan_id = _plan(uid)
    claimed = []
    cs._stop.clear()
    monkeypatch.setattr(cs, "enqueue", lambda plan_id: claimed.append(plan_id) or {"id": plan_id})
    with db.tx() as c:
        c.execute("UPDATE users SET selection_assistant_last_seen=? WHERE id=?", (NOW, uid))
    assert cs.run_due() == 0 and claimed == []
    with db.tx() as c:
        c.execute("UPDATE users SET selection_assistant_last_seen=? WHERE id=?",
                  (NOW - cs.ASSISTANT_ONLINE_SECONDS - 1, uid))
    assert cs.run_due() == 1 and claimed == [plan_id]


def test_assistant_api_requires_bearer_and_claims_owned_plan(uid, monkeypatch):
    plan_id = _plan(uid)
    client = TestClient(app)
    assert client.post("/assistant/claim", json={}).status_code == 401
    monkeypatch.setattr(sa, "package", lambda user, platform: b"zip")
    token = sa.TOKEN_PREFIX + "a" * 43
    with db.tx() as c:
        c.execute("UPDATE users SET selection_assistant_hash=?,selection_assistant_at=? WHERE id=?",
                  (sa._hash(token), NOW, uid))
    response = client.post("/assistant/claim", headers={"Authorization": f"Bearer {token}"}, json={})
    assert response.status_code == 200
    assert response.json()["plan"]["id"] == plan_id
    with db.tx() as c:
        other = c.execute("INSERT INTO users(student_id,created_at) VALUES('2120250001',?)", (NOW,)).lastrowid
    with pytest.raises(sa.cs.SelectionError, match="其他执行器"):
        sa.heartbeat(other, plan_id)


def test_assistant_removed_in_multiple_mode_and_finish_preserves_continue(uid, monkeypatch):
    plan_id = _plan(uid, mode="multiple")
    monkeypatch.setattr(sa.service, "request_refresh", lambda *args: None)
    token = sa.TOKEN_PREFIX + "b" * 43
    with db.tx() as c:
        c.execute("UPDATE users SET selection_assistant_hash=?,selection_assistant_at=? WHERE id=?",
                  (sa._hash(token), NOW, uid))
    client = TestClient(app)
    headers = {"Authorization": f"Bearer {token}"}

    assert client.post("/assistant/claim", headers=headers, json={"features": ["multiple"]}).status_code == 200
    resp_partial = client.post("/assistant/finish", headers=headers, json={
        "plan_id": plan_id, "outcome": "success", "lesson_id": 2, "message": "已选中 网球2", "request_id": "req-2",
    })
    assert resp_partial.status_code == 200
    assert resp_partial.json() == {"ok": True, "continue": True}

    resp_removed = client.post("/assistant/finish", headers=headers, json={
        "plan_id": plan_id, "outcome": "removed", "lesson_id": 2, "message": "网球2 已在教务系统中退选",
    })
    assert resp_removed.status_code == 200
    assert resp_removed.json() == {"ok": True, "continue": True}
    fresh = db.connect().execute("SELECT * FROM selection_plans WHERE id=?", (plan_id,)).fetchone()
    assert cs._selected_ids(fresh) == set()


def test_active_sync_endpoints_and_claim_summary(uid):
    from fastapi import Response

    from app.security import create_session

    future_plan_id = _plan(uid, mode="multiple")
    with db.tx() as c:
        c.execute("UPDATE selection_plans SET start_at=? WHERE id=?", (NOW + 120, future_plan_id))
    token = sa.TOKEN_PREFIX + "c" * 43
    with db.tx() as c:
        c.execute("UPDATE users SET selection_assistant_hash=?,selection_assistant_at=? WHERE id=?",
                  (sa._hash(token), NOW, uid))
    client = TestClient(app)
    assistant_headers = {"Authorization": f"Bearer {token}"}

    # Web sync requires CSRF
    web_client = TestClient(app)
    resp = Response()
    csrf = create_session(resp, uid, keep_login=False)
    cookie = resp.headers["set-cookie"].split(";", 1)[0]
    name, value = cookie.split("=", 1)
    web_client.cookies.set(name, value)
    assert web_client.post("/api/course-selection/assistant/sync", headers={"Origin": "http://testserver"}).status_code == 403
    sync_req = web_client.post(
        "/api/course-selection/assistant/sync",
        headers={"Origin": "http://testserver", "X-CSRF-Token": csrf},
    )
    assert sync_req.status_code == 200
    target_seq = sync_req.json()["sync_seq"]
    assert target_seq == 1
    assert sync_req.json()["synced_seq"] == 0

    # Claim returns summary & sync_seq even when plan is >20s in future, and acknowledges sync_seq
    claim_resp = client.post("/assistant/claim", headers=assistant_headers, json={"features": ["active_sync", "multiple"]})
    assert claim_resp.status_code == 200
    claim_body = claim_resp.json()
    assert claim_body["plan"] is None
    assert claim_body["sync_seq"] == target_seq
    assert len(claim_body["upcoming"]) == 1
    assert claim_body["upcoming"][0]["id"] == future_plan_id
    assert sa.status(uid)["synced_seq"] == target_seq
    assert sa.status(uid)["synced_at"] is not None

    # Explicit /assistant/sync also returns summary and updates synced_at
    sync_req2 = web_client.post(
        "/api/course-selection/assistant/sync",
        headers={"Origin": "http://testserver", "X-CSRF-Token": csrf},
    )
    target_seq2 = sync_req2.json()["sync_seq"]
    assert target_seq2 == 2
    assistant_sync_resp = client.post("/assistant/sync", headers=assistant_headers, json={"features": ["active_sync"]})
    assert assistant_sync_resp.status_code == 200
    assert assistant_sync_resp.json()["sync_seq"] == target_seq2
    assert assistant_sync_resp.json()["plans"][0]["id"] == future_plan_id
    assert sa.status(uid)["synced_seq"] == target_seq2

    # Heartbeat returns current sync_seq
    with db.tx() as c:
        c.execute("UPDATE selection_plans SET status='running' WHERE id=?", (future_plan_id,))
    hb = client.post("/assistant/heartbeat", headers=assistant_headers, json={"plan_id": future_plan_id})
    assert hb.status_code == 200
    assert hb.json() == {"ok": True, "sync_seq": target_seq2}

    # Cancelling a plan increments sync_seq
    with db.tx() as c:
        c.execute("UPDATE selection_plans SET status='scheduled' WHERE id=?", (future_plan_id,))
    cs.cancel_plan(uid, future_plan_id)
    assert sa.status(uid)["sync_seq"] == target_seq2 + 1
