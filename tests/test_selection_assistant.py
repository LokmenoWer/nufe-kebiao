import io
import json
import time
import zipfile

import pytest
from fastapi import Response
from fastapi.testclient import TestClient

from app import course_selection as cs
from app import crypto, db
from app import selection_assistant as sa
from app.main import app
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
    if mode == "multiple" or monitor_first:
        lessons.append(
            {"id": 2, "name": "网球2", "request": {"lessonAssoc": 2, "virtualCost": None, "scheduleGroupAssoc": 22}},
        )
    payload = {"turn_name": "体育2选课", "mode": mode, "monitor_first": monitor_first,
               "auto_drop": auto_drop, "lessons": lessons}
    if target_count is not None:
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
    claimed = sa.claim(uid, ["multiple", "preference_limit"])
    assert claimed["plan"]["limit_count"] == 1 and claimed["plan"]["target_count"] == 1
    assert sa.finish(uid, plan_id, "success", 1, "已选中 瑜伽2", "request-1")["continue"] is False
    fresh = db.connect().execute("SELECT * FROM selection_plans WHERE id=?", (plan_id,)).fetchone()
    assert fresh["status"] == "success" and cs._selected_ids(fresh) == {1}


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
