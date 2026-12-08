import time

import pytest
import requests
from fastapi import Response
from fastapi.testclient import TestClient

from app import course_selection as cs
from app import crypto, db
from app.main import app
from app.security import create_session

NOW = time.time()


def _turn_raw(**changes):
    value = {
        "id": 1321,
        "name": "2026-2027-2 体育2选课",
        "selectDateTimeRange": {"startDateTime": "2026-12-09 12:30:00", "endDateTime": "2026-12-10 12:30:00"},
        "selectDateTimeText": "2026-12-09 12:30~2026-12-10 12:30",
        "allowEnter": True,
        "limitCount": 1,
        "addRulesText": ["不允许时间冲突"],
        "turnMode": {"enableVirtualWallet": False},
    }
    value.update(changes)
    return value


def _lesson_raw(lesson_id=118785, group_id=120267, **changes):
    value = {
        "id": lesson_id,
        "nameZh": "体育2-4女",
        "code": "62A1640.014",
        "teachers": [{"nameZh": "测试教师"}],
        "course": {"nameZh": "体育2", "credits": 1.0},
        "minorCourse": {"nameZh": "瑜伽2"},
        "campus": {"nameZh": "仙林校区"},
        "limitCount": 34,
        "dateTimePlace": {"textZh": "1~17周 星期三 3~4节"},
        "coursePackAssoc": None,
        "scheduleGroups": [{"id": group_id, "default": True}],
    }
    value.update(changes)
    return value


@pytest.fixture()
def uid():
    db.init()
    with db.tx() as c:
        c.execute("DELETE FROM users")
        return c.execute("INSERT INTO users(student_id,created_at) VALUES('2120250000',?)", (NOW,)).lastrowid


def _mock_catalog(monkeypatch, selected=None):
    session = object()
    monkeypatch.setattr(cs, "_session", lambda uid: session)
    monkeypatch.setattr(cs, "_token", lambda uid, s: (s, "token"))
    monkeypatch.setattr(cs, "_save_session", lambda uid, s: None)

    def api(_session, token, method, path, *, payload=None, params=None):
        assert token == "token"
        if path == "/students":
            return [{"id": 122385, "code": "2120250000"}]
        if path.startswith("/open-turns/"):
            return [_turn_raw()]
        if path.endswith("/select"):
            return {"semester": {"id": 181, "nameZh": "2026-2027-2"}}
        if path.startswith("/selected-lessons/"):
            return [{"id": x} for x in selected or []]
        if path.startswith("/query-lesson/"):
            assert payload["canSelect"] is True
            return {"lessons": [_lesson_raw(), _lesson_raw(118784, 120266, minorCourse={"nameZh": "网球2"})],
                    "pageInfo": {"totalRows": 2}}
        raise AssertionError(path)

    monkeypatch.setattr(cs, "_api", api)


def test_save_plan_validates_and_stores_final_payload(uid, monkeypatch):
    _mock_catalog(monkeypatch)
    plan = cs.save_plan(uid, 122385, 1321, [118785, 118784])
    assert plan["status"] == "scheduled"
    assert plan["semester_id"] == 181
    assert [x["name"] for x in plan["lessons"]] == ["瑜伽2", "网球2"]
    row = db.connect().execute("SELECT * FROM selection_plans WHERE user_id=?", (uid,)).fetchone()
    payload = crypto.decrypt_json(row["payload_json"], "selection_plan", uid)
    assert payload["lessons"][0]["request"] == {
        "lessonAssoc": 118785, "virtualCost": None, "scheduleGroupAssoc": 120267,
    }
    assert "request" not in plan["lessons"][0]
    assert cs.plans(uid)[0]["turn_name"] == "2026-2027-2 体育2选课"


def test_save_plan_rejects_unknown_duplicate_and_already_selected(uid, monkeypatch):
    _mock_catalog(monkeypatch, selected=[118785])
    with pytest.raises(cs.SelectionError, match="无需重复抢课"):
        cs.save_plan(uid, 122385, 1321, [118785])
    with pytest.raises(cs.SelectionError, match="不在本批次"):
        cs.save_plan(uid, 122385, 1321, [999])
    with pytest.raises(cs.SelectionError, match="不重复"):
        cs.save_plan(uid, 122385, 1321, [118784, 118784])


def test_save_plan_rejects_other_student_id(uid, monkeypatch):
    _mock_catalog(monkeypatch)
    with pytest.raises(cs.SelectionError, match="不在当前学校账号") as error:
        cs.save_plan(uid, 999999, 1321, [118785])
    assert error.value.status == 403


def test_submit_uses_final_add_request_without_predicate(monkeypatch):
    calls = []

    class FakeResponse:
        status_code = 200

        @staticmethod
        def json():
            return {"result": 0, "data": "request-1"}

    class FakeSession:
        @staticmethod
        def request(method, url, **kwargs):
            calls.append((method, url, kwargs))
            return FakeResponse()

    request_id = cs._submit(FakeSession(), "jwt", 122385, 1321,
                            {"lessonAssoc": 118785, "virtualCost": None, "scheduleGroupAssoc": 120267})
    assert request_id == "request-1"
    assert len(calls) == 1
    method, url, kwargs = calls[0]
    assert method == "POST"
    assert url.endswith("/add-request")
    assert kwargs["json"] == {
        "studentAssoc": 122385,
        "courseSelectTurnAssoc": 1321,
        "requestMiddleDtos": [{"lessonAssoc": 118785, "virtualCost": None, "scheduleGroupAssoc": 120267}],
        "coursePackAssoc": None,
    }


def _running_plan(uid, monkeypatch):
    payload = {"turn_name": "体育2选课", "lessons": [
        {"id": 1, "name": "瑜伽2", "request": {"lessonAssoc": 1, "virtualCost": None, "scheduleGroupAssoc": 11}},
        {"id": 2, "name": "网球2", "request": {"lessonAssoc": 2, "virtualCost": None, "scheduleGroupAssoc": 22}},
    ]}
    with db.tx() as c:
        plan_id = c.execute("""INSERT INTO selection_plans(
            user_id,student_assoc,turn_id,semester_id,start_at,end_at,payload_json,status,attempts,created_at,updated_at)
            VALUES(?,?,?,?,?,?,?,'running',1,?,?)""",
            (uid, 122385, 1321, 181, NOW - 10, NOW + 1000,
             crypto.encrypt_json(payload, "selection_plan", uid), NOW, NOW)).lastrowid
    monkeypatch.setattr(cs, "_session", lambda uid: object())
    monkeypatch.setattr(cs, "_token", lambda uid, session: (session, "token"))
    monkeypatch.setattr(cs, "_save_session", lambda uid, session: None)
    monkeypatch.setattr(cs.service, "refresh_user", lambda *args, **kwargs: {"ok": True})
    monkeypatch.setattr(cs.service, "request_refresh", lambda uid, reason: None)
    return db.connect().execute("SELECT * FROM selection_plans WHERE id=?", (plan_id,)).fetchone()


def test_execute_falls_back_to_next_priority(uid, monkeypatch):
    row = _running_plan(uid, monkeypatch)
    submissions = []
    monkeypatch.setattr(cs, "_submit", lambda *args: submissions.append(args[4]["lessonAssoc"]) or f"req-{len(submissions)}")
    results = iter([
        {"success": False, "errorMessage": {"textZh": "人数已满"}},
        {"success": True},
    ])
    monkeypatch.setattr(cs, "_wait_result", lambda *args: next(results))
    cs._execute(row)
    fresh = db.connect().execute("SELECT * FROM selection_plans WHERE id=?", (row["id"],)).fetchone()
    assert fresh["status"] == "success"
    assert fresh["selected_lesson_id"] == 2
    assert submissions == [1, 2]


def test_network_uncertainty_reconciles_before_retry(uid, monkeypatch):
    row = _running_plan(uid, monkeypatch)
    calls = []

    def unavailable(*args):
        calls.append(args[4]["lessonAssoc"])
        raise requests.ConnectionError("connection lost")

    monkeypatch.setattr(cs, "_submit", unavailable)
    monkeypatch.setattr(cs, "_selected", lambda *args: args[-1] == 1)
    monkeypatch.setattr(cs, "_wait_result", lambda *args: pytest.fail("不应查询不存在的请求编号"))
    cs._execute(row)
    fresh = db.connect().execute("SELECT * FROM selection_plans WHERE id=?", (row["id"],)).fetchone()
    assert fresh["status"] == "success"
    assert fresh["selected_lesson_id"] == 1
    assert calls == [1]


def test_network_unknown_does_not_try_next_priority(uid, monkeypatch):
    row = _running_plan(uid, monkeypatch)
    calls = []

    def unavailable(*args):
        calls.append(args[4]["lessonAssoc"])
        raise requests.ConnectionError("connection lost")

    monkeypatch.setattr(cs, "_submit", unavailable)
    monkeypatch.setattr(cs, "_selected", lambda *args: False)
    monkeypatch.setattr(cs.time, "sleep", lambda seconds: None)
    cs._execute(row)
    fresh = db.connect().execute("SELECT * FROM selection_plans WHERE id=?", (row["id"],)).fetchone()
    assert fresh["status"] == "failed"
    assert fresh["selected_lesson_id"] is None
    assert "结果未知" in fresh["last_error"]
    assert calls == [1, 1]


def test_cancel_and_manual_time_gate(uid, monkeypatch):
    _mock_catalog(monkeypatch)
    plan = cs.save_plan(uid, 122385, 1321, [118785])
    with pytest.raises(cs.SelectionError, match="不在选课时间"):
        cs._claim(plan["id"], uid, manual=True)
    cs.cancel_plan(uid, plan["id"])
    assert cs._claim(plan["id"], uid, manual=False) is None
    with pytest.raises(cs.SelectionError, match="不能取消"):
        cs.cancel_plan(uid, plan["id"] + 1000)


def _web_client(uid):
    client = TestClient(app)
    response = Response()
    csrf = create_session(response, uid, keep_login=False)
    cookie = response.headers["set-cookie"].split(";", 1)[0]
    name, value = cookie.split("=", 1)
    client.cookies.set(name, value)
    return client, csrf


def test_web_plan_api_uses_session_and_csrf(uid, monkeypatch):
    client, csrf = _web_client(uid)
    assert client.get("/api/course-selection/plans").json()["plans"] == []
    monkeypatch.setattr(cs, "save_plan", lambda uid, student, turn, ids: {
        "id": 9, "student_id": student, "turn_id": turn, "lessons": [], "status": "scheduled",
    })
    headers = {"Origin": "http://testserver", "X-CSRF-Token": csrf}
    response = client.put("/api/course-selection/plans", headers=headers,
                          json={"student_id": 122385, "turn_id": 1321, "lesson_ids": [118785]})
    assert response.status_code == 200
    assert response.json()["id"] == 9
    assert client.put("/api/course-selection/plans", headers={"Origin": "http://testserver"},
                      json={"student_id": 122385, "turn_id": 1321, "lesson_ids": [118785]}).status_code == 403


def test_mobile_plan_api_requires_device_signature(uid):
    client = TestClient(app)
    assert client.get("/mobile/me/course-selection/plans").status_code in (401, 404)
    assert client.post("/mobile/me/course-selection/plans/1/run", json={}).status_code in (401, 404)


def test_entry_token_accepts_only_school_jwt():
    token = "a" * 100 + ".bbb.ccc"

    class FakeResponse:
        url = cs.ENTRY_URL
        status_code = 200
        text = f"var url = 'https://jwxt.nufe.edu.cn/course-selection/?token={token}';"

        @staticmethod
        def raise_for_status():
            return None

    class FakeSession:
        @staticmethod
        def get(url):
            assert url == cs.ENTRY_URL
            return FakeResponse()

    assert cs.entry_token(FakeSession()) == token
