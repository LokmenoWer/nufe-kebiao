import json
import shlex
import time
from datetime import datetime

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
    start = datetime.fromtimestamp(NOW + 3600, cs.TZ)
    end = datetime.fromtimestamp(NOW + 7200, cs.TZ)
    value = {
        "id": 1321,
        "name": "2026-2027-2 体育2选课",
        "selectDateTimeRange": {
            "startDateTime": start.strftime("%Y-%m-%d %H:%M:%S"),
            "endDateTime": end.strftime("%Y-%m-%d %H:%M:%S"),
        },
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


def _mock_catalog(monkeypatch, selected=None, *, public=False, extra_ids=(), limit=1):
    session = object()
    monkeypatch.setattr(cs, "_session", lambda uid: session)
    monkeypatch.setattr(cs, "_token", lambda uid, s: (s, "token"))
    monkeypatch.setattr(cs, "_save_session", lambda uid, s: None)

    def api(_session, token, method, path, *, payload=None, params=None):
        assert token == "token"
        if path == "/students":
            return [{"id": 122385, "code": "2120250000"}]
        if path.startswith("/open-turns/"):
            return [_turn_raw(limitCount=limit)]
        if path.endswith("/select"):
            return {"semester": {"id": 181, "nameZh": "2026-2027-2"},
                    "turn": {"turnTab": {"showPublicCourseTab": public}}}
        if path.startswith("/selected-lessons/"):
            return [{"id": x} for x in selected or []]
        if path.startswith("/query-lesson/"):
            assert payload["canSelect"] == 1 and not isinstance(payload["canSelect"], bool)
            if public:
                assert payload["flag"] == "PUBLIC"
            lessons = [_lesson_raw(), _lesson_raw(118784, 120266, minorCourse={"nameZh": "网球2"})]
            lessons.extend(_lesson_raw(lid) for lid in extra_ids)
            if "ids" in payload:
                lessons = [lesson for lesson in lessons if lesson["id"] in payload["ids"]]
            return {"lessons": lessons, "pageInfo": {"totalRows": len(lessons)}}
        if path == "/std-count":
            assert params["lessonIds"] == "118785,118784"
            return {"118785": "12-0", "118784": 34}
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


def test_lessons_include_live_selected_counts(uid, monkeypatch):
    _mock_catalog(monkeypatch, selected=[118784, 99, 98])
    result = cs.lessons(uid, 122385, 1321)
    assert result["selected_lesson_ids"] == [118784]
    assert [lesson["selected_count"] for lesson in result["lessons"]] == [12, 34]
    assert [lesson["limit_count"] for lesson in result["lessons"]] == [34, 34]


@pytest.mark.parametrize("mode", ["multiple", "race"])
def test_save_plan_ignores_ten_other_semester_lessons_before_open(uid, monkeypatch, mode):
    _mock_catalog(monkeypatch, selected=range(10, 20), public=True, extra_ids=[118786])
    plan = cs.save_plan(uid, 122385, 1321, [118784, 118785], mode=mode)
    assert plan["status"] == "scheduled" and plan["start_at"] > db.now()
    assert plan["target_count"] == plan["limit_count"] == 1
    assert plan["selected_lesson_ids"] == []
    row = db.connect().execute("SELECT * FROM selection_plans WHERE id=?", (plan["id"],)).fetchone()
    assert cs._payload(row)["turn_lesson_ids"] == [118784, 118785, 118786]


@pytest.mark.parametrize("mode", ["multiple", "race"])
def test_save_plan_counts_selected_non_preference_in_same_turn(uid, monkeypatch, mode):
    _mock_catalog(monkeypatch, selected=[98, 99, 118786], public=True, extra_ids=[118786])
    with pytest.raises(cs.SelectionError, match="本批次已选满 1 门"):
        cs.save_plan(uid, 122385, 1321, [118784, 118785], mode=mode)


def test_multiple_deducts_only_distinct_selected_lessons_in_turn(uid, monkeypatch):
    _mock_catalog(monkeypatch, selected=[98, 99, 118786, "118786"], extra_ids=[118786], limit=2)
    plan = cs.save_plan(uid, 122385, 1321, [118784, 118785], mode="multiple")
    assert plan["limit_count"] == 2 and plan["target_count"] == 1


def test_truncated_public_catalog_checks_missing_preferences_and_enrollments(uid, monkeypatch):
    _mock_catalog(monkeypatch, selected=[99, 118787], public=True, extra_ids=[118786, 118787], limit=2)
    monkeypatch.setattr(cs, "MAX_LESSONS", 2)
    plan = cs.save_plan(uid, 122385, 1321, [118784, 118786], mode="multiple")
    assert plan["target_count"] == 1
    assert [lesson["id"] for lesson in plan["lessons"]] == [118784, 118786]


def test_save_plan_rejects_unknown_duplicate_and_already_selected(uid, monkeypatch):
    _mock_catalog(monkeypatch, selected=[118785])
    with pytest.raises(cs.SelectionError, match="无需重复抢课"):
        cs.save_plan(uid, 122385, 1321, [118785])
    with pytest.raises(cs.SelectionError, match="不在本批次"):
        cs.save_plan(uid, 122385, 1321, [999])
    with pytest.raises(cs.SelectionError, match="不重复"):
        cs.save_plan(uid, 122385, 1321, [118784, 118784])


def test_save_multiple_courses_allows_more_preferences_than_turn_limit(uid, monkeypatch):
    _mock_catalog(monkeypatch)
    plan = cs.save_plan(uid, 122385, 1321, [118785, 118784], mode="multiple")
    assert plan["mode"] == "multiple"
    assert plan["limit_count"] == 1 and plan["target_count"] == 1
    assert plan["monitor_first"] is False
    assert cs._required_features(cs._payload(db.connect().execute(
        "SELECT * FROM selection_plans WHERE id=?", (plan["id"],)).fetchone())) == {"multiple", "preference_limit"}
    with pytest.raises(cs.SelectionError, match="仅支持单门"):
        cs.save_plan(uid, 122385, 1321, [118785], mode="multiple", monitor_first=True)

    turn = {
        "id": 1321, "name": "多门选课", "start_at": NOW + 3600, "end_at": NOW + 7200,
        "virtual_wallet": False, "limit_count": 2,
    }
    monkeypatch.setattr(cs, "_turn", lambda *args: turn)
    plan = cs.save_plan(uid, 122385, 1321, [118785, 118784], mode="multiple")
    assert plan["limit_count"] == 2 and plan["target_count"] == 2


def test_auto_drop_requires_explicit_consistent_authorization(uid, monkeypatch):
    _mock_catalog(monkeypatch)
    with pytest.raises(cs.SelectionError, match="授权"):
        cs.save_plan(uid, 122385, 1321, [118785], auto_drop=True)
    plan = cs.save_plan(uid, 122385, 1321, [118785], monitor_first=True, auto_drop=True)
    assert plan["monitor_first"] is True and plan["auto_drop"] is True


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


def _running_plan(uid, monkeypatch, mode="single", monitor_first=False, auto_drop=False, target_count=None,
                  lesson_count=2):
    lessons = [
        {"id": 1, "name": "瑜伽2", "request": {"lessonAssoc": 1, "virtualCost": None, "scheduleGroupAssoc": 11}},
        {"id": 2, "name": "网球2", "request": {"lessonAssoc": 2, "virtualCost": None, "scheduleGroupAssoc": 22}},
        {"id": 3, "name": "游泳2", "request": {"lessonAssoc": 3, "virtualCost": None, "scheduleGroupAssoc": 33}},
    ][:lesson_count]
    payload = {"turn_name": "体育2选课", "mode": mode, "monitor_first": monitor_first,
               "auto_drop": auto_drop, "lessons": lessons}
    if target_count is not None:
        payload.update(limit_count=target_count, target_count=target_count)
    with db.tx() as c:
        plan_id = c.execute("""INSERT INTO selection_plans(
            user_id,student_assoc,turn_id,semester_id,start_at,end_at,payload_json,status,attempts,created_at,updated_at)
            VALUES(?,?,?,?,?,?,?,'running',1,?,?)""",
            (uid, 122385, 1321, 181, NOW - 10, NOW + 1000,
             crypto.encrypt_json(payload, "selection_plan", uid), NOW, NOW)).lastrowid
    monkeypatch.setattr(cs, "_session", lambda uid: object())
    monkeypatch.setattr(cs, "_token", lambda uid, session: (session, "token"))
    monkeypatch.setattr(cs, "_save_session", lambda uid, session: None)
    monkeypatch.setattr(cs, "_school_selected_ids", lambda *args: set())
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


def test_multiple_courses_resume_only_unselected(uid, monkeypatch):
    row = _running_plan(uid, monkeypatch, mode="multiple")
    submissions = []
    results = iter([
        {"success": False, "errorMessage": "教学班人数已满"},
        {"success": True},
        {"success": True},
    ])
    monkeypatch.setattr(cs, "_submit", lambda *args: submissions.append(args[4]["lessonAssoc"]) or f"req-{len(submissions)}")
    monkeypatch.setattr(cs, "_wait_result", lambda *args: next(results))
    cs._execute(row)
    fresh = db.connect().execute("SELECT * FROM selection_plans WHERE id=?", (row["id"],)).fetchone()
    assert fresh["status"] == "scheduled"
    assert cs._selected_ids(fresh) == {2}
    assert "网球2" in fresh["result_text"]
    assert submissions == [1, 2]

    monkeypatch.setattr(cs.db, "now", lambda: fresh["next_attempt_at"])
    monkeypatch.setattr(cs, "_school_selected_ids", lambda *args: {2})
    claimed = cs._claim(row["id"], None, manual=False)
    cs._execute(claimed)
    fresh = db.connect().execute("SELECT * FROM selection_plans WHERE id=?", (row["id"],)).fetchone()
    assert fresh["status"] == "success"
    assert cs._selected_ids(fresh) == {1, 2}
    assert cs._plan(fresh)["selected_lesson_ids"] == [1, 2]
    assert submissions == [1, 2, 1]


def test_multiple_courses_can_succeed_on_second_and_third_preferences(uid, monkeypatch):
    row = _running_plan(uid, monkeypatch, mode="multiple", target_count=2, lesson_count=3)
    submissions = []
    results = iter([
        {"success": False, "errorMessage": "教学班人数已满"},
        {"success": True},
        {"success": True},
        {"success": True},
    ])
    monkeypatch.setattr(cs, "_submit", lambda *args: submissions.append(args[4]["lessonAssoc"]) or f"req-{len(submissions)}")
    monkeypatch.setattr(cs, "_wait_result", lambda *args: next(results))
    cs._execute(row)
    fresh = db.connect().execute("SELECT * FROM selection_plans WHERE id=?", (row["id"],)).fetchone()
    assert fresh["status"] == "success"
    assert cs._selected_ids(fresh) == {2, 3}
    assert submissions == [1, 2, 3]
    assert cs._plan(fresh)["selected_lesson_ids"] == [2, 3]


def test_multiple_reconcile_preserves_other_pending_request(uid, monkeypatch):
    row = _running_plan(uid, monkeypatch, mode="multiple")
    payload = cs._payload(row)
    assert cs._record_success(row, payload["lessons"][1], "request-2") == "running"
    monkeypatch.setattr(cs, "_school_selected_ids", lambda *args: {2})
    cs._set_pending(row["id"], 1, "saved-request")
    row = db.connect().execute("SELECT * FROM selection_plans WHERE id=?", (row["id"],)).fetchone()
    monkeypatch.setattr(cs, "_submit", lambda *args: pytest.fail("已有请求编号不应重复提交"))
    monkeypatch.setattr(cs, "_wait_result", lambda *args: args[-1] == "saved-request" and {"success": True})
    cs._execute(row)
    fresh = db.connect().execute("SELECT * FROM selection_plans WHERE id=?", (row["id"],)).fetchone()
    assert fresh["status"] == "success"
    assert cs._selected_ids(fresh) == {1, 2}
    assert fresh["pending_request_id"] is None


def test_fallback_success_moves_first_choice_monitor_to_assistant_only(uid, monkeypatch):
    row = _running_plan(uid, monkeypatch, monitor_first=True)
    submissions = []
    results = iter([
        {"success": False, "errorMessage": "教学班人数已满"},
        {"success": True},
        {"success": False, "errorMessage": "教学班人数已满"},
        {"success": True},
    ])
    monkeypatch.setattr(cs, "_submit", lambda *args: submissions.append(args[4]["lessonAssoc"]) or f"req-{len(submissions)}")
    monkeypatch.setattr(cs, "_wait_result", lambda *args: next(results))
    cs._execute(row)
    fresh = db.connect().execute("SELECT * FROM selection_plans WHERE id=?", (row["id"],)).fetchone()
    assert fresh["status"] == "monitoring"
    assert cs._selected_ids(fresh) == {2}
    assert cs._claim(row["id"], None, manual=False) is None

    monitor = cs._claim(row["id"], uid, manual=False, assistant=True)
    assert monitor["status"] == "running"
    cs._execute(monitor)
    fresh = db.connect().execute("SELECT * FROM selection_plans WHERE id=?", (row["id"],)).fetchone()
    assert fresh["status"] == "monitoring"
    assert submissions == [1, 2, 1]

    monkeypatch.setattr(cs.db, "now", lambda: fresh["next_attempt_at"])
    monitor = cs._claim(row["id"], uid, manual=False, assistant=True)
    cs._execute(monitor)
    fresh = db.connect().execute("SELECT * FROM selection_plans WHERE id=?", (row["id"],)).fetchone()
    assert fresh["status"] == "success"
    assert cs._selected_ids(fresh) == {1}
    assert submissions == [1, 2, 1, 1]


def test_legacy_monitor_requires_new_drop_authorization(uid, monkeypatch):
    row = _running_plan(uid, monkeypatch, monitor_first=True)
    payload = cs._payload(row)
    assert cs._record_success(row, payload["lessons"][1]) == "monitoring"
    row = cs._claim(row["id"], uid, manual=False, assistant=True)
    monkeypatch.setattr(cs, "_school_selected_ids", lambda *args: {2})
    monkeypatch.setattr(cs, "_submit_drop", lambda *args: pytest.fail("旧计划没有自动退课授权"))
    monkeypatch.setattr(cs, "_submit", lambda *args: pytest.fail("备选未退时不应提交第一志愿"))
    cs._execute(row)
    fresh = db.connect().execute("SELECT * FROM selection_plans WHERE id=?", (row["id"],)).fetchone()
    assert fresh["status"] == "monitoring"
    assert "重新设置" in fresh["last_error"]


def test_first_choice_monitor_does_not_add_when_drop_fails(uid, monkeypatch):
    row = _running_plan(uid, monkeypatch, monitor_first=True, auto_drop=True)
    payload = cs._payload(row)
    assert cs._record_success(row, payload["lessons"][1]) == "monitoring"
    row = cs._claim(row["id"], uid, manual=False, assistant=True)
    monkeypatch.setattr(cs, "_school_selected_ids", lambda *args: {2})
    monkeypatch.setattr(cs, "_first_choice_has_vacancy", lambda *args: True)
    monkeypatch.setattr(cs, "_submit_drop", lambda *args: "drop-request-1")
    monkeypatch.setattr(cs, "_wait_result", lambda *args: {"success": False, "errorMessage": "当前不允许退课"})
    monkeypatch.setattr(cs, "_submit", lambda *args: pytest.fail("退课失败时不应提交第一志愿"))
    cs._execute(row)
    fresh = db.connect().execute("SELECT * FROM selection_plans WHERE id=?", (row["id"],)).fetchone()
    assert fresh["status"] == "monitoring"
    assert cs._selected_ids(fresh) == {2}
    assert "退课失败" in fresh["last_error"] and "备选仍保留" in fresh["last_error"]


def test_first_choice_monitor_drops_with_two_step_payload_then_adds(uid, monkeypatch):
    row = _running_plan(uid, monkeypatch, monitor_first=True, auto_drop=True)
    payload = cs._payload(row)
    assert cs._record_success(row, payload["lessons"][1]) == "monitoring"
    row = cs._claim(row["id"], uid, manual=False, assistant=True)
    selected = iter([{2}, set()])
    monkeypatch.setattr(cs, "_school_selected_ids", lambda *args: next(selected, set()))
    monkeypatch.setattr(cs, "_first_choice_has_vacancy", lambda *args: True)
    drops = []
    operations = []

    def api(_session, token, method, path, *, payload=None, params=None):
        drops.append((path, payload))
        return f"drop-{len(drops)}"

    monkeypatch.setattr(cs, "_api", api)
    monkeypatch.setattr(cs, "_wait_result", lambda *args: operations.append(args[4] if len(args) > 4 else "add") or {"success": True})
    submissions = []
    monkeypatch.setattr(cs, "_submit", lambda *args: submissions.append(args[4]["lessonAssoc"]) or "add-1")
    cs._execute(row)
    assert [path for path, _ in drops] == ["/drop-predicate", "/drop-request"]
    assert drops[0][1] == {"studentAssoc": 122385, "courseSelectTurnAssoc": 1321, "lessonAssocSet": [2]}
    assert drops[1][1] == {"studentAssoc": 122385, "courseSelectTurnAssoc": 1321,
                           "lessonAssocs": [2], "coursePackAssoc": None}
    assert operations == ["drop_predicate", "drop", "add"]
    assert submissions == [1]
    fresh = db.connect().execute("SELECT * FROM selection_plans WHERE id=?", (row["id"],)).fetchone()
    assert fresh["status"] == "success" and cs._selected_ids(fresh) == {1}
    assert fresh["pending_operation"] is None


def test_monitor_keeps_fallback_until_first_choice_has_vacancy(uid, monkeypatch):
    row = _running_plan(uid, monkeypatch, monitor_first=True, auto_drop=True)
    payload = cs._payload(row)
    assert cs._record_success(row, payload["lessons"][1]) == "monitoring"
    row = cs._claim(row["id"], uid, manual=False, assistant=True)
    monkeypatch.setattr(cs, "_school_selected_ids", lambda *args: {2})
    monkeypatch.setattr(cs, "_first_choice_has_vacancy", lambda *args: False)
    monkeypatch.setattr(cs, "_submit_drop", lambda *args: pytest.fail("没有空位时不能退备选"))
    monkeypatch.setattr(cs, "_submit", lambda *args: pytest.fail("没有空位时不能提交第一志愿"))
    cs._execute(row)
    fresh = db.connect().execute("SELECT * FROM selection_plans WHERE id=?", (row["id"],)).fetchone()
    assert fresh["status"] == "monitoring" and cs._selected_ids(fresh) == {2}
    assert fresh["recovery_lesson_id"] is None
    assert "备选保持不变" in fresh["last_error"]


def test_first_choice_failure_restores_fallback(uid, monkeypatch):
    row = _running_plan(uid, monkeypatch, monitor_first=True, auto_drop=True)
    payload = cs._payload(row)
    assert cs._record_success(row, payload["lessons"][1]) == "monitoring"
    row = cs._claim(row["id"], uid, manual=False, assistant=True)
    selected = iter([{2}, set()])
    monkeypatch.setattr(cs, "_school_selected_ids", lambda *args: next(selected, set()))
    monkeypatch.setattr(cs, "_first_choice_has_vacancy", lambda *args: True)
    monkeypatch.setattr(cs, "_submit_drop", lambda *args: "drop-request")
    submissions = []
    monkeypatch.setattr(cs, "_submit", lambda *args: submissions.append(args[4]["lessonAssoc"]) or
                        ("first-request" if args[4]["lessonAssoc"] == 1 else "restore-request"))
    operations = []

    def result(*args):
        operation = args[4] if len(args) > 4 else "add"
        operations.append(operation)
        if args[3] == "first-request":
            return {"success": False, "errorMessage": "人数已满"}
        return {"success": True}

    monkeypatch.setattr(cs, "_wait_result", result)
    cs._execute(row)
    fresh = db.connect().execute("SELECT * FROM selection_plans WHERE id=?", (row["id"],)).fetchone()
    assert operations == ["drop_predicate", "drop", "add", "restore"]
    assert submissions == [1, 2]
    assert fresh["status"] == "monitoring" and cs._selected_ids(fresh) == {2}
    assert fresh["recovery_lesson_id"] is None and fresh["pending_request_id"] is None


def test_restore_failure_reports_both_courses_may_be_unselected(uid, monkeypatch):
    row = _running_plan(uid, monkeypatch, monitor_first=True, auto_drop=True)
    payload = cs._payload(row)
    assert cs._record_success(row, payload["lessons"][1]) == "monitoring"
    row = cs._claim(row["id"], uid, manual=False, assistant=True)
    monkeypatch.setattr(cs, "_first_choice_has_vacancy", lambda *args: True)
    monkeypatch.setattr(cs, "_submit_drop", lambda *args: "drop-request")
    submissions = []
    monkeypatch.setattr(cs, "_submit", lambda *args: submissions.append(args[4]["lessonAssoc"]) or
                        ("first-request" if args[4]["lessonAssoc"] == 1 else "restore-request"))
    school_selected = iter([{2}, set(), set()])
    monkeypatch.setattr(cs, "_school_selected_ids", lambda *args: next(school_selected, set()))

    def result(*args):
        if args[3] == "restore-request":
            return {"success": False, "errorMessage": "备选人数已满"}
        if args[3] == "first-request":
            return {"success": False, "errorMessage": "第一志愿人数已满"}
        return {"success": True}

    monkeypatch.setattr(cs, "_wait_result", result)
    cs._execute(row)
    fresh = db.connect().execute("SELECT * FROM selection_plans WHERE id=?", (row["id"],)).fetchone()
    assert submissions == [1, 2]
    assert fresh["status"] == "failed" and cs._selected_ids(fresh) == set()
    assert fresh["recovery_lesson_id"] == 2
    assert "恢复失败" in fresh["last_error"] and "两门都未选中" in fresh["last_error"]


def test_restore_request_resumes_without_duplicate_submission(uid, monkeypatch):
    row = _running_plan(uid, monkeypatch, monitor_first=True, auto_drop=True)
    payload = cs._payload(row)
    assert cs._record_success(row, payload["lessons"][1]) == "monitoring"
    row = cs._claim(row["id"], uid, manual=False, assistant=True)
    cs._record_drop(row, payload["lessons"][1], "drop-request")
    cs._set_pending(row["id"], 2, "saved-restore", "restore")
    monkeypatch.setattr(cs, "_school_selected_ids", lambda *args: set())
    monkeypatch.setattr(cs, "_first_choice_has_vacancy", lambda *args: pytest.fail("恢复完成前不能重新监控空位"))
    monkeypatch.setattr(cs, "_submit", lambda *args: pytest.fail("已有恢复请求编号不应重复提交"))
    monkeypatch.setattr(cs, "_wait_result", lambda *args: args[3] == "saved-restore" and {"success": True})
    cs._execute(row)
    fresh = db.connect().execute("SELECT * FROM selection_plans WHERE id=?", (row["id"],)).fetchone()
    assert fresh["status"] == "monitoring" and cs._selected_ids(fresh) == {2}
    assert fresh["recovery_lesson_id"] is None and fresh["pending_request_id"] is None


def test_uncertain_first_choice_does_not_restore_fallback(uid, monkeypatch):
    row = _running_plan(uid, monkeypatch, monitor_first=True, auto_drop=True)
    payload = cs._payload(row)
    assert cs._record_success(row, payload["lessons"][1]) == "monitoring"
    row = cs._claim(row["id"], uid, manual=False, assistant=True)
    cs._record_drop(row, payload["lessons"][1], "drop-request")
    cs._set_pending(row["id"], 1, "saved-first", "add")
    row = db.connect().execute("SELECT * FROM selection_plans WHERE id=?", (row["id"],)).fetchone()
    monkeypatch.setattr(cs, "_school_selected_ids", lambda *args: set())
    monkeypatch.setattr(cs, "_submit", lambda *args: pytest.fail("结果不明时不能提交恢复请求"))

    def uncertain(*args):
        raise cs.SelectionUncertain("学校处理超时")

    monkeypatch.setattr(cs, "_wait_result", uncertain)
    cs._execute(row)
    fresh = db.connect().execute("SELECT * FROM selection_plans WHERE id=?", (row["id"],)).fetchone()
    assert fresh["status"] == "monitoring" and fresh["recovery_lesson_id"] == 2
    assert fresh["pending_request_id"] == "saved-first" and fresh["pending_operation"] == "add"


def test_drop_predicate_resumes_without_duplicate_intent(uid, monkeypatch):
    row = _running_plan(uid, monkeypatch, monitor_first=True, auto_drop=True)
    payload = cs._payload(row)
    assert cs._record_success(row, payload["lessons"][1]) == "monitoring"
    row = cs._claim(row["id"], uid, manual=False, assistant=True)
    cs._set_pending(row["id"], 2, "saved-predicate", "drop_predicate")
    paths = []

    def api(_session, token, method, path, *, payload=None, params=None):
        paths.append(path)
        assert path == "/drop-request"
        assert payload["lessonAssocs"] == [2]
        return "formal-drop"

    monkeypatch.setattr(cs, "_api", api)
    monkeypatch.setattr(cs, "_wait_result", lambda *args: {"success": True})
    assert cs._drop_fallback(row, object(), "token", payload["lessons"][1]) is True
    assert paths == ["/drop-request"]
    fresh = db.connect().execute("SELECT * FROM selection_plans WHERE id=?", (row["id"],)).fetchone()
    assert cs._selected_ids(fresh) == set()
    assert fresh["pending_request_id"] is None and fresh["pending_operation"] is None


@pytest.mark.parametrize(("value", "expected"), [
    (0, 0), (71, 71), (71.0, 71), ("71-0", 71), ("42", 42),
    (None, None), (True, None), (-1, None), ("满", None), ("-3", None),
])
def test_taken_count_parses_school_capacity_values(value, expected):
    assert cs._taken_count(value) == expected


def test_lesson_counts_batches_two_hundred_ids(uid, monkeypatch):
    session = object()
    monkeypatch.setattr(cs, "_session", lambda uid: session)
    monkeypatch.setattr(cs, "_token", lambda uid, current: (current, "token"))
    monkeypatch.setattr(cs, "_save_session", lambda uid, current: None)
    batches = []

    def api(_session, _token, method, path, *, payload=None, params=None):
        ids = [int(value) for value in params["lessonIds"].split(",")]
        batches.append(ids)
        return {str(lesson_id): f"{lesson_id % 40}-0" for lesson_id in ids}

    monkeypatch.setattr(cs, "_api", api)
    result = cs.lesson_counts(uid, list(range(1, 202)))
    assert [len(batch) for batch in batches] == [200, 1]
    assert result["counts"]["1"] == 1 and result["counts"]["201"] == 1
    with pytest.raises(cs.SelectionError, match="参数"):
        cs.lesson_counts(uid, [1, 1])


def test_first_choice_vacancy_uses_std_count_and_saved_limit(uid, monkeypatch):
    row = _running_plan(uid, monkeypatch, monitor_first=True, auto_drop=True)
    lesson = {**cs._payload(row)["lessons"][0], "limit_count": 80}
    calls = []

    def api(_session, _token, method, path, *, payload=None, params=None):
        calls.append((method, path, params))
        return {"1": "71-0"}

    monkeypatch.setattr(cs, "_api", api)
    assert cs._first_choice_has_vacancy(row, object(), "token", lesson) is True
    assert calls == [("GET", "/std-count", {"lessonIds": "1"})]
    monkeypatch.setattr(cs, "_api", lambda *args, **kwargs: {"1": "80-0"})
    assert cs._first_choice_has_vacancy(row, object(), "token", lesson) is False


def test_failed_first_choice_monitor_cannot_run_on_server(uid, monkeypatch):
    row = _running_plan(uid, monkeypatch, monitor_first=True)
    payload = cs._payload(row)
    assert cs._record_success(row, payload["lessons"][1]) == "monitoring"
    with db.tx() as c:
        c.execute("UPDATE selection_plans SET status='failed' WHERE id=?", (row["id"],))
    with pytest.raises(cs.SelectionError, match="仅可由本地助手"):
        cs._claim(row["id"], uid, manual=True)


def test_network_uncertainty_reconciles_before_retry(uid, monkeypatch):
    row = _running_plan(uid, monkeypatch)
    calls = []

    def unavailable(*args):
        calls.append(args[4]["lessonAssoc"])
        raise requests.ConnectionError("connection lost")

    monkeypatch.setattr(cs, "_submit", unavailable)
    selected = iter([set(), {1}])
    monkeypatch.setattr(cs, "_school_selected_ids", lambda *args: next(selected))
    monkeypatch.setattr(cs, "_wait_result", lambda *args: pytest.fail("不应查询不存在的请求编号"))
    cs._execute(row)
    fresh = db.connect().execute("SELECT * FROM selection_plans WHERE id=?", (row["id"],)).fetchone()
    assert fresh["status"] == "success"
    assert fresh["selected_lesson_id"] == 1
    assert calls == [1]


def test_network_unknown_schedules_retry_without_trying_next_priority(uid, monkeypatch):
    row = _running_plan(uid, monkeypatch)
    calls = []

    def unavailable(*args):
        calls.append(args[4]["lessonAssoc"])
        raise requests.ConnectionError("connection lost")

    monkeypatch.setattr(cs, "_submit", unavailable)
    monkeypatch.setattr(cs.time, "sleep", lambda seconds: None)
    cs._execute(row)
    fresh = db.connect().execute("SELECT * FROM selection_plans WHERE id=?", (row["id"],)).fetchone()
    assert fresh["status"] == "scheduled"
    assert fresh["selected_lesson_id"] is None
    assert fresh["next_attempt_at"] > NOW
    assert "待确认" in fresh["last_error"]
    assert calls == [1] * cs.FINAL_RETRIES


def test_capacity_failure_automatically_retries_then_succeeds(uid, monkeypatch):
    row = _running_plan(uid, monkeypatch)
    submissions = []
    results = iter([
        {"success": False, "errorMessage": "教学班人数已满"},
        {"success": False, "errorMessage": "教学班人数已满"},
        {"success": True},
    ])
    monkeypatch.setattr(cs, "_submit", lambda *args: submissions.append(args[4]["lessonAssoc"]) or "request-1")
    monkeypatch.setattr(cs, "_wait_result", lambda *args: next(results))
    monkeypatch.setattr(cs.time, "sleep", lambda seconds: None)
    cs._execute(row)
    fresh = db.connect().execute("SELECT * FROM selection_plans WHERE id=?", (row["id"],)).fetchone()
    assert fresh["status"] == "scheduled"
    assert fresh["next_attempt_at"] is not None
    assert fresh["pending_request_id"] is None
    assert "瑜伽2" in fresh["last_error"] and "人数已满" in fresh["last_error"]
    assert cs._claim(row["id"], None, manual=False) is None

    monkeypatch.setattr(cs.db, "now", lambda: fresh["next_attempt_at"])
    claimed = cs._claim(row["id"], None, manual=False)
    assert claimed["status"] == "running" and claimed["attempts"] == 2
    cs._execute(claimed)
    fresh = db.connect().execute("SELECT * FROM selection_plans WHERE id=?", (row["id"],)).fetchone()
    assert fresh["status"] == "success"
    assert submissions == [1, 2, 1]
    events = cs._plan(fresh)["events"]
    assert any(event["status"] == "retryable" and "人数已满" in event["message"] for event in events)
    assert events[-1]["status"] == "success"


def test_session_renewal_polls_same_request_instead_of_resubmitting(uid, monkeypatch):
    row = _running_plan(uid, monkeypatch)
    submissions = []
    polls = []

    def submit(*args):
        submissions.append(args[4]["lessonAssoc"])
        return "request-1"

    def poll(*args):
        polls.append(args[-1])
        if len(polls) == 1:
            raise cs.jwxt.SessionExpired()
        return {"success": True}

    monkeypatch.setattr(cs, "_submit", submit)
    monkeypatch.setattr(cs, "_wait_result", poll)
    cs._execute(row)
    fresh = db.connect().execute("SELECT * FROM selection_plans WHERE id=?", (row["id"],)).fetchone()
    assert fresh["status"] == "success"
    assert submissions == [1]
    assert polls == ["request-1", "request-1"]


def test_existing_selection_is_reconciled_before_any_submission(uid, monkeypatch):
    row = _running_plan(uid, monkeypatch)
    monkeypatch.setattr(cs, "_school_selected_ids", lambda *args: {2})
    monkeypatch.setattr(cs, "_submit", lambda *args: pytest.fail("已选课程不应重复提交"))
    cs._execute(row)
    fresh = db.connect().execute("SELECT * FROM selection_plans WHERE id=?", (row["id"],)).fetchone()
    assert fresh["status"] == "success"
    assert fresh["selected_lesson_id"] == 2


def test_saved_pending_request_resumes_after_worker_restart(uid, monkeypatch):
    row = _running_plan(uid, monkeypatch)
    cs._set_pending(row["id"], 1, "saved-request")
    row = db.connect().execute("SELECT * FROM selection_plans WHERE id=?", (row["id"],)).fetchone()
    with pytest.raises(cs.SelectionError, match="不能取消"):
        cs.cancel_plan(uid, row["id"])
    monkeypatch.setattr(cs, "_submit", lambda *args: pytest.fail("待确认请求不应重新提交"))
    monkeypatch.setattr(cs, "_wait_result", lambda *args: args[-1] == "saved-request" and {"success": True})
    cs._execute(row)
    fresh = db.connect().execute("SELECT * FROM selection_plans WHERE id=?", (row["id"],)).fetchone()
    assert fresh["status"] == "success"
    assert fresh["pending_request_id"] is None


def test_setup_network_failure_is_also_automatically_retried(uid, monkeypatch):
    row = _running_plan(uid, monkeypatch)
    monkeypatch.setattr(cs, "_session", lambda _uid: (_ for _ in ()).throw(requests.ConnectionError("offline")))
    cs._execute(row)
    fresh = db.connect().execute("SELECT * FROM selection_plans WHERE id=?", (row["id"],)).fetchone()
    assert fresh["status"] == "scheduled"
    assert fresh["next_attempt_at"] is not None
    assert "ConnectionError" in fresh["last_error"]


def test_all_rejections_keep_retrying_and_preserve_every_school_error(uid, monkeypatch):
    row = _running_plan(uid, monkeypatch)
    monkeypatch.setattr(cs, "_submit", lambda *args: f"request-{args[4]['lessonAssoc']}")
    results = iter([
        {"success": False, "errorMessage": "与已选课程时间冲突"},
        {"success": False, "errorMessage": "不在选课条件组内"},
    ])
    monkeypatch.setattr(cs, "_wait_result", lambda *args: next(results))
    cs._execute(row)
    fresh = db.connect().execute("SELECT * FROM selection_plans WHERE id=?", (row["id"],)).fetchone()
    assert fresh["status"] == "scheduled"
    assert fresh["next_attempt_at"] is not None
    assert "时间冲突" in fresh["last_error"] and "条件组" in fresh["last_error"]


def test_wait_result_ignores_pending_payloads(monkeypatch):
    replies = iter([None, {"success": None}, {"success": False, "errorMessage": "人数已满"}])
    monkeypatch.setattr(cs, "_api", lambda *args: next(replies))
    monkeypatch.setattr(cs.time, "sleep", lambda seconds: None)
    assert cs._wait_result(object(), "token", 1, "request-1")["errorMessage"] == "人数已满"


def test_api_preserves_school_error_and_retry_classification():
    class FakeResponse:
        def __init__(self, status, body):
            self.status_code = status
            self._body = body
            self.text = ""

        def json(self):
            return self._body

    class FakeSession:
        def __init__(self, response):
            self.response = response

        def request(self, *args, **kwargs):
            return self.response

    with pytest.raises(cs.SelectionError, match="人数已满") as rejected:
        cs._api(FakeSession(FakeResponse(400, {"message": {"textZh": "人数已满"}})), "token", "POST", "/add-request")
    assert rejected.value.retryable is False
    with pytest.raises(cs.SelectionError, match="稍后") as busy:
        cs._api(FakeSession(FakeResponse(429, {"errorMessage": "请稍后重试"})), "token", "POST", "/add-request")
    assert busy.value.retryable is True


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
    monkeypatch.setattr(cs, "save_plan", lambda uid, student, turn, ids, mode, monitor, auto_drop: {
        "id": 9, "student_id": student, "turn_id": turn, "lessons": [], "status": "scheduled",
    })
    headers = {"Origin": "http://testserver", "X-CSRF-Token": csrf}
    response = client.put("/api/course-selection/plans", headers=headers,
                          json={"student_id": 122385, "turn_id": 1321, "lesson_ids": [118785]})
    assert response.status_code == 200
    assert response.json()["id"] == 9
    assert client.put("/api/course-selection/plans", headers={"Origin": "http://testserver"},
                      json={"student_id": 122385, "turn_id": 1321, "lesson_ids": [118785]}).status_code == 403


def test_web_lesson_counts_requires_session_and_returns_counts(uid, monkeypatch):
    client, _ = _web_client(uid)
    monkeypatch.setattr(cs, "lesson_counts", lambda user, ids: {
        "counts": {str(lesson_id): 7 for lesson_id in ids}, "server_time": 123,
    })
    response = client.get("/api/course-selection/lesson-counts", params={"lesson_ids": "118785,118784"})
    assert response.status_code == 200
    assert response.json()["counts"] == {"118785": 7, "118784": 7}
    assert client.get("/api/course-selection/lesson-counts", params={"lesson_ids": "bad"}).status_code == 422
    assert TestClient(app).get("/api/course-selection/lesson-counts", params={"lesson_ids": "1"}).status_code == 401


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


def test_lesson_schedule_group_parsing():
    # String ID in scheduleGroups
    parsed = cs._lesson(_lesson_raw(scheduleGroups=[{"id": "120267", "default": True}]), set())
    assert parsed["schedule_group_id"] == 120267
    assert parsed["schedule_groups"] == [{"id": 120267, "no": None, "default": True}]

    # Fallback to scheduleGroupAssoc when scheduleGroups is missing/empty
    parsed = cs._lesson(_lesson_raw(scheduleGroups=[], scheduleGroupAssoc="888"), set())
    assert parsed["schedule_group_id"] == 888
    assert parsed["schedule_groups"] == []

    # Sole non-default sub-group chosen when len(groups) > 1 and len(non_default) == 1
    parsed = cs._lesson(_lesson_raw(scheduleGroups=[
        {"id": 1, "no": 0, "default": True},
        {"id": 2, "no": 1, "default": False},
    ]), set())
    assert parsed["schedule_group_id"] == 2

    # Missing both leaves schedule_group_id as None (no longer an error)
    parsed = cs._lesson(_lesson_raw(scheduleGroups=[]), set())
    assert parsed["schedule_group_id"] is None


def test_save_plan_allows_missing_schedule_group_and_omits_assoc(uid, monkeypatch):
    session = object()
    monkeypatch.setattr(cs, "_session", lambda uid: session)
    monkeypatch.setattr(cs, "_token", lambda uid, s: (s, "token"))
    monkeypatch.setattr(cs, "_save_session", lambda uid, s: None)
    queries = []

    def api(_session, token, method, path, *, payload=None, params=None):
        if path == "/students":
            return [{"id": 122385, "code": "2120250000"}]
        if path.startswith("/open-turns/"):
            return [_turn_raw()]
        if path.endswith("/select"):
            return {"semester": {"id": 181, "nameZh": "2026-2027-2"}}
        if path.startswith("/selected-lessons/"):
            return []
        if path.startswith("/query-lesson/"):
            queries.append(payload)
            return {"lessons": [_lesson_raw(118785, scheduleGroups=[])], "pageInfo": {"totalRows": 1}}
        raise AssertionError(path)

    monkeypatch.setattr(cs, "_api", api)
    plan = cs.save_plan(uid, 122385, 1321, [118785])
    assert plan["status"] == "scheduled"
    assert queries[0]["canSelect"] == 1 and not isinstance(queries[0]["canSelect"], bool)
    assert queries[0]["ids"] == [118785]
    row = db.connect().execute("SELECT * FROM selection_plans WHERE user_id=?", (uid,)).fetchone()
    payload = crypto.decrypt_json(row["payload_json"], "selection_plan", uid)
    assert payload["lessons"][0]["request"] == {"lessonAssoc": 118785, "virtualCost": None}


def test_lessons_plan_tab_uses_major_plan_and_simplest_lessons(uid, monkeypatch):
    session = object()
    monkeypatch.setattr(cs, "_session", lambda uid: session)
    monkeypatch.setattr(cs, "_token", lambda uid, s: (s, "token"))
    monkeypatch.setattr(cs, "_save_session", lambda uid, s: None)
    calls = []

    def api(_session, token, method, path, *, payload=None, params=None):
        calls.append((method, path, payload))
        if path == "/students":
            return [{"id": 122385, "code": "2120250000"}]
        if path.startswith("/open-turns/"):
            return [_turn_raw()]
        if path.endswith("/select"):
            return {
                "semester": {"id": 181, "nameZh": "2026-2027-2"},
                "turn": {"turnTab": {"showPlanTab": True, "planTabName": "主修计划", "showAllCourseTab": False}},
            }
        if path.startswith("/selected-lessons/"):
            return []
        if path == "/major-plan/1321/122385":
            return {
                "programId": 500,
                "courseModules": [{
                    "planCourses": [{"id": 10}],
                    "children": [{"planCourses": [{"id": 20}, {"id": 10}]}],
                }],
            }
        if path == "/simplest-lessons/1321":
            return [
                {"id": 118785, "courseId": 10},
                {"id": 118786, "courseId": 20},
                {"id": 999999, "courseId": 999},
            ]
        if path.startswith("/query-lesson/"):
            assert payload["canSelect"] == 1 and not isinstance(payload["canSelect"], bool)
            assert payload["ids"] == [118785, 118786]
            return {"lessons": [
                _lesson_raw(118785, course={"id": 10, "nameZh": "课程A", "credits": 2.0}),
                _lesson_raw(118786, course={"id": 20, "nameZh": "课程B", "credits": 2.0}),
            ], "pageInfo": {"totalRows": 2}}
        if path == "/std-count":
            return {"118785": "5-0", "118786": "8-0"}
        raise AssertionError(path)

    monkeypatch.setattr(cs, "_api", api)
    result = cs.lessons(uid, 122385, 1321)
    assert [x["id"] for x in result["lessons"]] == [118785, 118786]
    assert result["active_scope"] == "plan"
    assert result["tabs"] == [{"id": "plan", "label": "主修计划"}]


def test_lessons_public_tab_uses_flag_public(uid, monkeypatch):
    session = object()
    monkeypatch.setattr(cs, "_session", lambda uid: session)
    monkeypatch.setattr(cs, "_token", lambda uid, s: (s, "token"))
    monkeypatch.setattr(cs, "_save_session", lambda uid, s: None)

    def api(_session, token, method, path, *, payload=None, params=None):
        if path == "/students":
            return [{"id": 122385, "code": "2120250000"}]
        if path.startswith("/open-turns/"):
            return [_turn_raw()]
        if path.endswith("/select"):
            return {
                "semester": {"id": 181, "nameZh": "2026-2027-2"},
                "turn": {"turnTab": {"showPublicCourseTab": True, "publicCourseTabName": "通识选修", "showAllCourseTab": False}},
            }
        if path.startswith("/selected-lessons/"):
            return []
        if path.startswith("/query-lesson/"):
            assert payload["canSelect"] == 1 and not isinstance(payload["canSelect"], bool)
            assert payload["flag"] == "PUBLIC"
            return {"lessons": [_lesson_raw(200001)], "pageInfo": {"totalRows": 1}}
        if path == "/std-count":
            return {"200001": "10-0"}
        raise AssertionError(path)

    monkeypatch.setattr(cs, "_api", api)
    result = cs.lessons(uid, 122385, 1321)
    assert [x["id"] for x in result["lessons"]] == [200001]
    assert result["active_scope"] == "public"
    assert result["tabs"] == [{"id": "public", "label": "通识选修"}]


def test_lessons_default_combines_personal_tabs_and_all_validates_campus(uid, monkeypatch):
    session = object()
    monkeypatch.setattr(cs, "_session", lambda uid: session)
    monkeypatch.setattr(cs, "_token", lambda uid, s: (s, "token"))
    monkeypatch.setattr(cs, "_save_session", lambda uid, s: None)
    campus_list = [{"id": 2}]
    query_payloads = []

    def api(_session, token, method, path, *, payload=None, params=None):
        if path == "/students":
            return [{"id": 122385, "code": "2120250000"}]
        if path.startswith("/open-turns/"):
            return [_turn_raw()]
        if path.endswith("/select"):
            return {
                "semester": {"id": 181, "nameZh": "2026-2027-2"},
                "campusId": 2,
                "turn": {"turnTab": {
                    "showPlanTab": True, "showPublicCourseTab": True, "showAllCourseTab": True,
                }},
            }
        if path.startswith("/selected-lessons/"):
            return []
        if path == "/major-plan/1321/122385":
            return {"courseModules": [{"planCourses": [{"id": 10}]}]}
        if path == "/simplest-lessons/1321":
            return [{"id": 11, "courseId": 10}]
        if path == "/query-condition/1321":
            return {"campuses": campus_list}
        if path.startswith("/query-lesson/"):
            query_payloads.append(payload)
            assert payload["canSelect"] == 1 and not isinstance(payload["canSelect"], bool)
            if payload.get("ids") == [11]:
                return {"lessons": [_lesson_raw(11, course={"id": 10, "nameZh": "方案课"})], "pageInfo": {"totalRows": 1}}
            if payload.get("flag") == "PUBLIC":
                return {"lessons": [_lesson_raw(22, course={"id": 20, "nameZh": "公选课"})], "pageInfo": {"totalRows": 1}}
            return {"lessons": [_lesson_raw(33)], "pageInfo": {"totalRows": 1}}
        if path == "/std-count":
            return {}
        raise AssertionError(path)

    monkeypatch.setattr(cs, "_api", api)
    result = cs.lessons(uid, 122385, 1321)
    assert [x["id"] for x in result["lessons"]] == [11, 22]
    assert result["active_scope"] == "default"
    assert [t["id"] for t in result["tabs"]] == ["plan", "public", "all"]
    assert all("campusId" not in p for p in query_payloads)

    query_payloads.clear()
    all_res = cs.lessons(uid, 122385, 1321, scope="all")
    assert [x["id"] for x in all_res["lessons"]] == [33]
    assert query_payloads[0]["campusId"] == 2

    # When campusId is not in query-condition.campuses, omit it
    campus_list[:] = [{"id": 3}]
    query_payloads.clear()
    cs.lessons(uid, 122385, 1321, scope="all")
    assert "campusId" not in query_payloads[0]


def test_lessons_retake_tab_loads_repaired_courses(uid, monkeypatch):
    session = object()
    monkeypatch.setattr(cs, "_session", lambda uid: session)
    monkeypatch.setattr(cs, "_token", lambda uid, s: (s, "token"))
    monkeypatch.setattr(cs, "_save_session", lambda uid, s: None)

    def api(_session, token, method, path, *, payload=None, params=None):
        if path == "/students":
            return [{"id": 122385, "code": "2120250000"}]
        if path.startswith("/open-turns/"):
            return [_turn_raw()]
        if path.endswith("/select"):
            return {
                "semester": {"id": 181, "nameZh": "2026-2027-2"},
                "substituteCourseRetake": True,
                "turn": {"turnTab": {"showRetakeTab": True, "retakeTabName": "重修"}},
            }
        if path.startswith("/selected-lessons/"):
            return []
        if path == "/repaired-courses/1321/122385":
            return [{"id": 70, "substituteCourseProfileVms": [{"substituteCourse": {"id": 71}}]}]
        if path == "/simplest-lessons/1321":
            return [{"id": 700, "courseId": 70}, {"id": 710, "courseId": 71}, {"id": 999, "courseId": 99}]
        if path.startswith("/query-lesson/"):
            assert payload["ids"] == [700, 710]
            return {"lessons": [_lesson_raw(700), _lesson_raw(710)], "pageInfo": {"totalRows": 2}}
        if path == "/std-count":
            return {}
        raise AssertionError(path)

    monkeypatch.setattr(cs, "_api", api)
    result = cs.lessons(uid, 122385, 1321)
    assert [x["id"] for x in result["lessons"]] == [700, 710]
    assert result["active_scope"] == "retake"


def test_save_plan_rejects_lesson_outside_plan_tab(uid, monkeypatch):
    session = object()
    monkeypatch.setattr(cs, "_session", lambda uid: session)
    monkeypatch.setattr(cs, "_token", lambda uid, s: (s, "token"))
    monkeypatch.setattr(cs, "_save_session", lambda uid, s: None)

    def api(_session, token, method, path, *, payload=None, params=None):
        if path == "/students":
            return [{"id": 122385, "code": "2120250000"}]
        if path.startswith("/open-turns/"):
            return [_turn_raw()]
        if path.endswith("/select"):
            return {
                "semester": {"id": 181, "nameZh": "2026-2027-2"},
                "turn": {"turnTab": {"showPlanTab": True, "showAllCourseTab": False}},
            }
        if path.startswith("/selected-lessons/"):
            return []
        if path == "/major-plan/1321/122385":
            return {"courseModules": [{"planCourses": [{"id": 10}]}]}
        if path.startswith("/query-lesson/"):
            assert payload["ids"] == [999]
            assert payload["canSelect"] == 1 and not isinstance(payload["canSelect"], bool)
            return {"lessons": [_lesson_raw(999, course={"id": 88, "nameZh": "非方案课"})], "pageInfo": {"totalRows": 1}}
        raise AssertionError(path)

    monkeypatch.setattr(cs, "_api", api)
    with pytest.raises(cs.SelectionError, match="不在本批次可选课程中"):
        cs.save_plan(uid, 122385, 1321, [999])


def test_web_lessons_endpoint_forwards_scope(uid, monkeypatch):
    client, _ = _web_client(uid)
    seen = {}

    def fake_lessons(user, student_id, turn_id, *, scope=None):
        seen.update(user=user, student_id=student_id, turn_id=turn_id, scope=scope)
        return {"lessons": [], "tabs": [], "active_scope": scope or "default"}

    monkeypatch.setattr(cs, "lessons", fake_lessons)
    response = client.get("/api/course-selection/turns/1321/lessons", params={"student_id": 122385, "scope": "public"})
    assert response.status_code == 200
    assert seen == {"user": uid, "student_id": 122385, "turn_id": 1321, "scope": "public"}


def test_format_add_request_curl_roundtrips_with_shlex():
    cmd = cs.format_add_request_curl(
        122385,
        1321,
        118785,
        token="raw.jwt.token",
        schedule_group_id=120267,
        cookie_header="SESSION=abc123",
        user_agent="TestUA/1.0",
    )
    tokens = shlex.split(cmd.replace("\\\n", " "))
    assert tokens[0] == "curl"
    assert tokens[1] == cs.API_BASE + "/add-request"
    assert tokens[2:4] == ["-X", "POST"]
    headers = {}
    idx = 4
    body = None
    while idx < len(tokens):
        if tokens[idx] == "-H":
            k, v = tokens[idx + 1].split(": ", 1)
            headers[k] = v
            idx += 2
        elif tokens[idx] == "--data-raw":
            body = json.loads(tokens[idx + 1])
            idx += 2
        else:
            raise AssertionError(f"Unexpected token: {tokens[idx]}")
    assert headers["Authorization"] == "raw.jwt.token"
    assert not headers["Authorization"].startswith("Bearer ")
    assert headers["Content-Type"] == "application/json"
    assert headers["Accept"] == "application/json, text/plain, */*"
    assert headers["Origin"] == "https://jwxt.nufe.edu.cn"
    assert headers["Referer"] == "https://jwxt.nufe.edu.cn/course-selection/"
    assert headers["User-Agent"] == "TestUA/1.0"
    assert headers["Cookie"] == "SESSION=abc123"
    assert "Accept-Encoding" not in headers
    assert body == {
        "studentAssoc": 122385,
        "courseSelectTurnAssoc": 1321,
        "requestMiddleDtos": [
            {"lessonAssoc": 118785, "virtualCost": None, "scheduleGroupAssoc": 120267}
        ],
        "coursePackAssoc": None,
    }

    cmd_no_group = cs.format_add_request_curl(122385, 1321, 118785, token="t")
    tokens_no_group = shlex.split(cmd_no_group.replace("\\\n", " "))
    data_idx = tokens_no_group.index("--data-raw") + 1
    assert json.loads(tokens_no_group[data_idx])["requestMiddleDtos"] == [
        {"lessonAssoc": 118785, "virtualCost": None}
    ]
    assert not any(t.startswith("Cookie:") for t in tokens_no_group)


def test_format_add_request_curl_escapes_quotes_and_strips_newlines():
    cmd = cs.format_add_request_curl(
        1, 2, 3,
        token="tok'en\r\nInjected: 1",
        cookie_header="SESSION=va'lue\nX=1",
    )
    tokens = shlex.split(cmd.replace("\\\n", " "))
    headers = {
        tokens[i + 1].split(": ", 1)[0]: tokens[i + 1].split(": ", 1)[1]
        for i in range(len(tokens))
        if tokens[i] == "-H"
    }
    assert headers["Authorization"] == "tok'enInjected: 1"
    assert headers["Cookie"] == "SESSION=va'lueX=1"
    assert "Injected" not in headers


def test_add_request_curl_scopes_cookies_to_jwxt(uid, monkeypatch):
    session = requests.Session()
    session.cookies.set("SESSION", "jwxt_val", domain="jwxt.nufe.edu.cn", path="/")
    session.cookies.set("CASTGC", "sso_secret", domain="authserver.nufe.edu.cn", path="/")
    session.cookies.set("TWFID", "vpn_secret", domain="vpn.nufe.edu.cn", path="/")
    monkeypatch.setattr(cs, "_session", lambda user: session)
    monkeypatch.setattr(cs, "_token", lambda user, s: (s, "jwt.a.b"))
    monkeypatch.setattr(cs, "_save_session", lambda user, s: None)

    result = cs.add_request_curl(uid, 122385, 1321, 118785, schedule_group_id=120267)
    assert result["method"] == "POST"
    assert result["url"] == cs.API_BASE + "/add-request"
    assert "SESSION=jwxt_val" in result["curl"]
    assert "CASTGC" not in result["curl"]
    assert "sso_secret" not in result["curl"]
    assert "TWFID" not in result["curl"]
    assert "vpn_secret" not in result["curl"]


def test_web_curl_endpoint_requires_csrf_and_validates(uid, monkeypatch):
    client, csrf = _web_client(uid)
    payload = {"student_id": 122385, "turn_id": 1321, "lesson_id": 118785, "schedule_group_id": 120267}
    headers = {"Origin": "http://testserver", "X-CSRF-Token": csrf}

    resp_no_csrf = client.post("/api/course-selection/curl", json=payload, headers={"Origin": "http://testserver"})
    assert resp_no_csrf.status_code == 403

    resp_invalid = client.post(
        "/api/course-selection/curl",
        json={**payload, "lesson_id": 0},
        headers=headers,
    )
    assert resp_invalid.status_code == 422

    monkeypatch.setattr(
        cs,
        "add_request_curl",
        lambda user, student_id, turn_id, lesson_id, *, schedule_group_id=None, course_pack=None: {
            "curl": f"curl '{cs.API_BASE}/add-request'",
            "url": cs.API_BASE + "/add-request",
            "method": "POST",
        },
    )
    resp_ok = client.post(
        "/api/course-selection/curl",
        json=payload,
        headers=headers,
    )
    assert resp_ok.status_code == 200
    assert resp_ok.headers.get("cache-control") == "no-store"
    assert resp_ok.json()["curl"] == f"curl '{cs.API_BASE}/add-request'"


def test_success_plan_can_be_cancelled_and_resaved_after_manual_drop(uid, monkeypatch):
    _mock_catalog(monkeypatch)
    plan = cs.save_plan(uid, 122385, 1321, [118785])
    with db.tx() as c:
        c.execute("UPDATE selection_plans SET status='success',selected_lesson_id=118785,selected_lesson_ids='[118785]' WHERE id=?",
                  (plan["id"],))

    resaved = cs.save_plan(uid, 122385, 1321, [118784])
    assert resaved["status"] == "scheduled"
    assert resaved["selected_lesson_id"] is None
    assert resaved["selected_lesson_ids"] == []
    assert [lesson["id"] for lesson in resaved["lessons"]] == [118784]

    with db.tx() as c:
        c.execute("UPDATE selection_plans SET status='success',selected_lesson_id=118784,selected_lesson_ids='[118784]' WHERE id=?",
                  (resaved["id"],))
    cs.cancel_plan(uid, resaved["id"])
    fresh = db.connect().execute("SELECT status FROM selection_plans WHERE id=?", (resaved["id"],)).fetchone()
    assert fresh["status"] == "cancelled"


def test_multiple_mode_reconcile_reselects_manually_dropped_course(uid, monkeypatch):
    row = _running_plan(uid, monkeypatch, mode="multiple", target_count=2)
    payload = cs._payload(row)
    assert cs._record_success(row, payload["lessons"][1], "request-2") == "running"
    row = db.connect().execute("SELECT * FROM selection_plans WHERE id=?", (row["id"],)).fetchone()
    assert cs._selected_ids(row) == {2}

    monkeypatch.setattr(cs, "_school_selected_ids", lambda *args: set())
    submissions = []
    results = iter([
        {"success": True},
        {"success": False, "errorMessage": "教学班人数已满"},
    ])
    monkeypatch.setattr(cs, "_submit", lambda *args: submissions.append(args[4]["lessonAssoc"]) or f"req-{len(submissions)}")
    monkeypatch.setattr(cs, "_wait_result", lambda *args: next(results))
    cs._execute(row)
    fresh = db.connect().execute("SELECT * FROM selection_plans WHERE id=?", (row["id"],)).fetchone()
    assert fresh["status"] == "scheduled"
    assert cs._selected_ids(fresh) == {1}
    assert submissions == [1, 2]


def test_save_race_requires_at_least_two_preferences_and_no_auto_drop(uid, monkeypatch):
    _mock_catalog(monkeypatch)
    with pytest.raises(cs.SelectionError, match="至少 2"):
        cs.save_plan(uid, 122385, 1321, [118785], mode="race")
    with pytest.raises(cs.SelectionError, match="仅支持单门"):
        cs.save_plan(uid, 122385, 1321, [118785, 118784], "race", True, True)
    plan = cs.save_plan(uid, 122385, 1321, [118784, 118785], mode="race")
    assert plan["mode"] == "race" and plan["limit_count"] == plan["target_count"] == 1
    assert [lesson["id"] for lesson in plan["lessons"]] == [118784, 118785]
    assert not plan["monitor_first"] and not plan["auto_drop"]
    monkeypatch.setattr(cs, "_turn", lambda *args: cs._turn_from_raw(_turn_raw(limitCount=3), 122385))
    plan = cs.save_plan(uid, 122385, 1321, [118784, 118785], mode="race")
    assert plan["limit_count"] == 3 and plan["target_count"] == 1
    _mock_catalog(monkeypatch, selected=[99, 98, 97], extra_ids=[99, 98, 97])
    with pytest.raises(cs.SelectionError, match="已选满"):
        cs.save_plan(uid, 122385, 1321, [118785, 118784], mode="race")


def _race_plan(uid, monkeypatch, *, count=3, limit=1, lead=-0.1, turn_ids=None):
    row = _running_plan(uid, monkeypatch, mode="race", lesson_count=3)
    payload = cs._payload(row)
    payload.update(limit_count=limit, target_count=1)
    if turn_ids is not None:
        payload["turn_lesson_ids"] = turn_ids
    payload["lessons"] = payload["lessons"][:count] + [
        {"id": lid, "name": f"课程 {lid}", "request": {"lessonAssoc": lid}}
        for lid in range(4, count + 1)
    ]
    with db.tx() as c:
        c.execute("UPDATE selection_plans SET start_at=?,payload_json=? WHERE id=?",
                  (db.now() + lead, crypto.encrypt_json(payload, "selection_plan", uid), row["id"]))
    cs._stop.clear()
    return db.connect().execute("SELECT * FROM selection_plans WHERE id=?", (row["id"],)).fetchone()


def test_race_seventh_choice_can_win_while_first_six_are_pending(uid, monkeypatch):
    row = _race_plan(uid, monkeypatch, count=7)
    submitted, polls = [], []
    monkeypatch.setattr(cs, "_school_selected_ids", lambda *args: pytest.fail("开抢后首轮不应先等核对接口"))
    monkeypatch.setattr(cs, "_submit", lambda *args: submitted.append(args[-1]["lessonAssoc"]) or submitted[-1])

    def poll(*args):
        polls.append(int(args[-1]))
        return {"success": True} if args[-1] == "7" else None

    monkeypatch.setattr(cs, "_poll_result", poll)
    cs._execute(row)
    plan = cs.plans(uid)[0]
    assert submitted == list(range(1, 8))
    assert polls[:7] == submitted
    assert plan["status"] == "success" and plan["selected_lesson_ids"] == [7]
    assert plan["pending_lesson_ids"] == []
    assert [e["request_id"] for e in plan["events"] if e["status"] == "success"] == ["7"]
    assert {e["request_id"] for e in plan["events"] if e["status"] == "stopped"} == set("123456")


def test_race_does_not_wait_for_slow_post_and_stops_queued_work_on_win(uid, monkeypatch):
    from threading import Event

    row = _race_plan(uid, monkeypatch, count=7)
    answered = Event()
    calls = []

    def submit(*args):
        lid = args[-1]["lessonAssoc"]
        calls.append(lid)
        if lid == 1:
            assert answered.wait(2), "第二志愿没有并行提交"
        return str(lid)

    def poll(*args):
        if args[-1] == "2":
            answered.set()
        return {"success": args[-1] == "2", "errorMessage": "人数已满"}

    monkeypatch.setattr(cs, "_submit", submit)
    monkeypatch.setattr(cs, "_poll_result", poll)
    cs._execute(row)
    plan = cs.plans(uid)[0]
    assert plan["status"] == "success" and plan["selected_lesson_ids"] == [2]
    assert calls == [1, 2]
    assert any(e["lesson_id"] == 1 and e["status"] == "retryable" for e in plan["events"])


@pytest.mark.parametrize(("lead", "window"), [(-10, 3), (-0.1, 6)])
def test_race_preserves_all_winners_and_never_drops(uid, monkeypatch, lead, window):
    from threading import Barrier

    row = _race_plan(uid, monkeypatch, count=8, limit=window, lead=lead)
    started = Barrier(window, timeout=3)
    submissions = []

    def submit(*args):
        lid = args[-1]["lessonAssoc"]
        submissions.append(lid)
        started.wait()
        return str(lid)

    monkeypatch.setattr(cs, "_submit", submit)
    monkeypatch.setattr(cs, "_poll_result", lambda *args: {"success": True})
    monkeypatch.setattr(cs, "_submit_drop", lambda *args: pytest.fail("并行模式不退课"))
    cs._execute(row)
    plan = cs.plans(uid)[0]
    assert plan["status"] == "success" and submissions == list(range(1, window + 1))
    assert plan["selected_lesson_ids"] == submissions and "核对" in plan["result_text"]
    assert not plan["pending_lesson_ids"]


def _resume_race(uid, monkeypatch):
    plan = cs.plans(uid)[0]
    assert plan["status"] == "scheduled"
    monkeypatch.setattr(db, "now", lambda: plan["next_attempt_at"])
    row = cs._claim(plan["id"], uid, manual=False)
    assert row is not None
    cs._execute(row)
    return cs.plans(uid)[0]


def test_race_polls_original_requests_and_reconciles_without_duplicate_adds(uid, monkeypatch):
    row = _race_plan(uid, monkeypatch, limit=3)
    submissions = []
    monkeypatch.setattr(cs, "_submit", lambda *args: submissions.append(args[-1]["lessonAssoc"]) or f"req-{args[-1]['lessonAssoc']}")
    monkeypatch.setattr(cs, "_poll_result", lambda *args: None)
    monkeypatch.setattr(cs.race, "RESULT_POLL_SECONDS", 0)
    cs._execute(row)
    plan = cs.plans(uid)[0]
    assert plan["pending_lesson_ids"] == submissions == [1, 2, 3]
    with pytest.raises(cs.SelectionError, match="不能取消"):
        cs.cancel_plan(uid, row["id"])
    with pytest.raises(cs.SelectionError, match="待学校确认"):
        cs._upsert_plan(uid, 122385, 1321, 181, {}, {})
    polled = []
    monkeypatch.setattr(cs, "_school_selected_ids", lambda *args: {3})

    def poll(*args):
        polled.append(args[-1])
        if args[-1] == "req-1":
            raise requests.Timeout()
        return {"success": False, "errorMessage": "人数已满"}

    monkeypatch.setattr(cs, "_poll_result", poll)
    plan = _resume_race(uid, monkeypatch)
    assert sorted(polled) == ["req-1", "req-2"]
    assert plan["pending_lesson_ids"] == [1] and plan["selected_lesson_ids"] == [3]
    monkeypatch.setattr(cs, "_school_selected_ids", lambda *args: set())
    monkeypatch.setattr(cs, "_poll_result", lambda *args: {"success": True})
    plan = _resume_race(uid, monkeypatch)
    assert plan["status"] == "success" and plan["selected_lesson_ids"] == [1, 3]
    assert submissions == [1, 2, 3] and not plan["pending_lesson_ids"]


def test_race_reconciles_missing_post_id_before_attempting_again(uid, monkeypatch):
    row = _race_plan(uid, monkeypatch, count=2)
    submissions = []

    def submit(*args):
        submissions.append(args[-1]["lessonAssoc"])
        raise requests.Timeout("lost ack")

    monkeypatch.setattr(cs, "_submit", submit)
    cs._execute(row)
    monkeypatch.setattr(cs, "_school_selected_ids", lambda *args: {1})
    plan = _resume_race(uid, monkeypatch)
    assert submissions == [1, 2]
    assert plan["status"] == "success" and plan["selected_lesson_ids"] == [1]


def test_race_missing_ack_warning_survives_later_poll_rounds(uid, monkeypatch):
    row = _race_plan(uid, monkeypatch, limit=3)
    cs.store.set_race_pending(row["id"], 3, "third")
    cs._record_success(row, cs._payload(row)["lessons"][1], "second")
    cs._finish_race_round(row["id"], uncertain_submission=True)
    monkeypatch.setattr(cs, "_school_selected_ids", lambda *args: {2})
    monkeypatch.setattr(cs, "_poll_result", lambda *args: None)
    assert _resume_race(uid, monkeypatch)["pending_lesson_ids"] == [3]
    monkeypatch.setattr(cs, "_poll_result", lambda *args: {"success": False, "errorMessage": "人数已满"})
    plan = _resume_race(uid, monkeypatch)
    assert plan["status"] == "success" and "回执缺失" in plan["result_text"]
    cs._upsert_plan(uid, row["student_assoc"], row["turn_id"], row["semester_id"], dict(row), cs._payload(row))
    assert db.connect().execute("SELECT race_uncertain FROM selection_plans WHERE id=?", (row["id"],)).fetchone()[0] == 0


def test_race_preflight_before_open_and_no_early_requests(uid, monkeypatch):
    row = _race_plan(uid, monkeypatch, lead=10)
    clock = [row["start_at"] - 10]
    monkeypatch.setattr(db, "now", lambda: clock[0])
    monkeypatch.setattr(cs.time, "sleep", lambda seconds: clock.__setitem__(0, clock[0] + seconds))
    calls = []
    monkeypatch.setattr(cs, "_school_selected_ids", lambda *args: calls.append(("check", db.now())) or set())
    monkeypatch.setattr(cs, "_submit", lambda *args: calls.append(("submit", db.now())) or "1")
    monkeypatch.setattr(cs, "_poll_result", lambda *args: {"success": True})
    cs._execute(row)
    assert calls[0] == ("check", row["start_at"] - 10)
    assert all(action == "submit" and when >= row["start_at"] for action, when in calls[1:])
    assert cs.plans(uid)[0]["status"] == "success"


@pytest.mark.parametrize("winner", [True, False])
def test_expiry_unblocks_race_with_or_without_success(uid, monkeypatch, winner):
    row = _race_plan(uid, monkeypatch, limit=3)
    cs.store.set_race_pending(row["id"], 1, "pending")
    if winner:
        cs._record_success(row, cs._payload(row)["lessons"][1], "win")
    cs._finish_race_round(row["id"])
    monkeypatch.setattr(db, "now", lambda: row["end_at"] + 1)
    assert cs.run_due() == 0
    plan = cs.plans(uid)[0]
    assert not plan["pending_lesson_ids"] and "核对" in (plan["result_text"] or plan["last_error"])
    assert plan["status"] == ("success" if winner else "failed")
    cs.cancel_plan(uid, row["id"])


def test_sequential_reconcile_never_attributes_other_lesson_to_pending_request(uid, monkeypatch):
    row = _running_plan(uid, monkeypatch)
    cs._set_pending(row["id"], 1, "first")
    row = db.connect().execute("SELECT * FROM selection_plans WHERE id=?", (row["id"],)).fetchone()
    monkeypatch.setattr(cs, "_school_selected_ids", lambda *args: {2})
    cs._execute(row)
    plan = cs.plans(uid)[0]
    assert plan["status"] == "success" and plan["selected_lesson_ids"] == [2]
    assert plan["events"][-1]["request_id"] is None


def test_race_worker_keeps_vpn_and_aborts_post_if_another_lesson_wins_during_throttle(monkeypatch):
    from concurrent.futures import CancelledError

    from app import polite, vpn_tunnel

    session = vpn_tunnel.TunnelSession("http://127.0.0.1:8080")
    session.cookies.set("school", "ticket")
    allowed = [True]
    with session.selection_worker(lambda: allowed[0]) as worker:
        assert worker.via_vpn and worker.proxies == session.proxies
        assert worker.cookies.get("school") == "ticket" and worker.cookies is not session.cookies
        assert worker.get_adapter("https://").selection
        monkeypatch.setattr(polite, "_pace", lambda *_: allowed.__setitem__(0, False))
        monkeypatch.setattr(requests.adapters.HTTPAdapter, "send", lambda *args, **kwargs: pytest.fail("不应再提交"))
        with pytest.raises(CancelledError):
            worker.post(cs.API_BASE + "/add-request")


def test_race_stalled_result_queries_leave_room_for_all_new_submissions(uid, monkeypatch):
    from threading import Event

    row = _race_plan(uid, monkeypatch, count=7)
    all_sent = Event()
    submitted = []

    def submit(*args):
        lid = args[-1]["lessonAssoc"]
        submitted.append(lid)
        if lid == 7:
            all_sent.set()
        return f"req-{lid}"

    def poll(*args):
        assert all_sent.wait(2), "结果接口无响应不应阻塞后续志愿"
        return {"success": args[-1] == "req-7"}

    monkeypatch.setattr(cs, "_submit", submit)
    monkeypatch.setattr(cs, "_poll_result", poll)
    cs._execute(row)
    assert submitted == list(range(1, 8))
    assert cs.plans(uid)[0]["selected_lesson_ids"] == [7]


@pytest.mark.parametrize("turn_ids", [None, [1, 2, 3, 80]])
def test_race_preflight_ignores_unrelated_courses_for_new_and_legacy_plans(uid, monkeypatch, turn_ids):
    row = _race_plan(uid, monkeypatch, limit=1, turn_ids=turn_ids)
    monkeypatch.setattr(cs, "_school_selected_ids", lambda *args: set(range(10, 20)))
    runner = cs._RaceRound(row, "token", cs._payload(row))
    runner.reconcile(object(), {}, resume=True)
    assert not runner.turn_full and runner.can_submit()


@pytest.mark.parametrize("school, expected", [({2, 80}, "success"), ({80, 81}, "failed")])
def test_turn_already_full_stops_submitting_even_with_non_preferences(uid, monkeypatch, school, expected):
    row = _race_plan(uid, monkeypatch, limit=2, turn_ids=[1, 2, 3, 80, 81])
    cs.store.set_race_pending(row["id"], 1, "unconfirmed")
    monkeypatch.setattr(cs, "_school_selected_ids", lambda *args: school)
    monkeypatch.setattr(cs, "_submit", lambda *args: pytest.fail("批次已选满"))
    monkeypatch.setattr(cs, "_poll_result", lambda *args: None)
    cs._execute(row)
    plan = cs.plans(uid)[0]
    assert plan["status"] == expected and not plan["pending_lesson_ids"] and plan["next_attempt_at"] is None


def test_race_expiring_between_rejected_rounds_is_not_left_scheduled(uid, monkeypatch):
    row = _race_plan(uid, monkeypatch)
    monkeypatch.setattr(db, "now", lambda: row["end_at"] - 0.1)
    cs._finish_race_round(row["id"], "本轮全部已满")
    monkeypatch.setattr(db, "now", lambda: row["end_at"] + 0.1)
    assert cs.run_due() == 0
    plan = cs.plans(uid)[0]
    assert plan["status"] == "failed" and "已结束" in plan["last_error"]


def test_race_missing_post_ack_alongside_win_rechecks_for_other_success(uid, monkeypatch):
    row = _race_plan(uid, monkeypatch, count=2, limit=3)

    def submit(*args):
        if args[-1]["lessonAssoc"] == 1:
            raise requests.Timeout("lost ack")
        return "second"

    monkeypatch.setattr(cs, "_submit", submit)
    monkeypatch.setattr(cs, "_poll_result", lambda *args: {"success": True})
    monkeypatch.setattr(cs, "_school_selected_ids", lambda *args: {1, 2})
    cs._execute(row)
    plan = cs.plans(uid)[0]
    assert plan["status"] == "success" and plan["selected_lesson_ids"] == [1, 2]
    assert "核对" in plan["result_text"]
    assert [e["request_id"] for e in plan["events"] if e["stage"] == "result"] == ["second", None]
