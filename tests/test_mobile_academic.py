"""南财移动教务的离线契约测试。所有跳转与数据都使用合成记录。"""
from __future__ import annotations

import json
from collections import OrderedDict
from types import SimpleNamespace

import pytest
import requests

from app import cas, service, vpn
from app.academic_ops import cache, mobile
from app.academic_ops.parsers import (
    normalize_calendar,
    normalize_room_search,
    normalize_room_timetable,
    normalize_student_courses,
    personal_lesson_ids,
)

_AUTH_COOKIE = {"domain": cas.AUTH_HOST, "path": "/authserver", "name": "CASTGC", "value": "test-only", "secure": True}


def _response(status=200, body=None, location=None):
    response = requests.Response()
    response.status_code = status
    response._content_consumed = True
    response._content = json.dumps(body or {}).encode()
    if location:
        response.headers["Location"] = location
    return response


@pytest.fixture(autouse=True)
def direct_connection(monkeypatch):
    monkeypatch.setattr(vpn, "open_session", lambda uid: None)


@pytest.fixture
def session(monkeypatch):
    jar = OrderedDict()
    monkeypatch.setattr(mobile, "_tokens", jar)
    monkeypatch.setattr(service, "_stored_cookies", lambda uid: [_AUTH_COOKIE])
    return jar


def test_sso_only_sends_auth_to_cas_and_token_to_fixed_mobile_api(monkeypatch, session):
    calls = []

    def request(self, method, url, **kw):
        assert not kw["allow_redirects"] and kw["stream"] and method.upper() == "GET"
        assert url.startswith("https://")
        calls.append(url)
        if url == cas.AUTH_BASE + "/login":
            assert {c.domain for c in self.cookies} == {cas.AUTH_HOST}
            assert kw["params"] == {"service": mobile.SERVICE}
            return _response(302, location=mobile.SERVICE + "&ticket=example-ticket")
        assert not self.cookies
        if url == mobile.LOGIN:
            assert kw["params"] == {"redirect_uri": mobile.HOME, "ticket": "example-ticket"}
            return _response(302, location=mobile.HOME + "?state=null&idToken=example-token")
        assert url == mobile.API + "/lesson/student/class-mates/10"
        assert kw["headers"]["X-Id-Token"] == kw["headers"]["userToken"] == kw["headers"]["Authorization"] == "example-token"
        assert kw["params"] == {}
        return _response(body={"result": 0, "data": []})

    monkeypatch.setattr(mobile.PoliteSession, "request", request)
    monkeypatch.setattr(service, "_stored_cookies", lambda uid: [
        _AUTH_COOKIE, {**_AUTH_COOKIE, "domain": ".nufe.edu.cn"}, {**_AUTH_COOKIE, "domain": "jwxt.nufe.edu.cn"},
    ])
    clock = [2]
    monkeypatch.setattr(mobile, "time", SimpleNamespace(monotonic=lambda: clock[0]))
    path = "/lesson/student/class-mates/10"
    assert mobile.get(8, "session-A", path) == []
    assert mobile.get(8, "session-A", path) == []
    assert len(calls) == 4
    assert mobile.get(8, "session-B", path) == []
    assert mobile.get(9, "session-A", path) == []
    assert calls.count(mobile.LOGIN) == 3
    mobile.forget(8, "session-B")
    assert set(session) == {(8, "session-A"), (9, "session-A")}
    clock[0] += 1801
    mobile.purge_expired()
    assert not session


@pytest.mark.parametrize("callback", [
    "https://other.invalid/redirect?ticket=private",
    mobile.SERVICE.replace("https:", "http:", 1) + "&ticket=private",
    mobile.LOGIN + "?redirect_uri=https://other.invalid/&ticket=private",
    mobile.SERVICE + "&ticket=private&ticket=bad",
    mobile.SERVICE + "&ticket=private&redirect_uri=bad",
    mobile.SERVICE + "&ticket=private#bad",
    mobile.SERVICE + "&ticket=",
    mobile.SERVICE.replace("https://", "https://user@", 1) + "&ticket=private",
    None,
])
def test_unexpected_cas_reply_never_follows_the_location(monkeypatch, callback):
    calls = []

    def request(self, method, url, **kw):
        calls.append(url)
        return _response(302 if callback else 200, {"message": "private"}, callback)

    monkeypatch.setattr(mobile.PoliteSession, "request", request)
    with pytest.raises(cache.AcademicError) as error:
        mobile.exchange(1, [_AUTH_COOKIE])
    assert error.value.status == 428 and "private" not in str(error.value)
    assert calls == [cas.AUTH_BASE + "/login"]


@pytest.mark.parametrize("landing", [
    mobile.HOME + "?idToken=private&idToken=other",
    mobile.HOME + "?idToken=private%0D%0Ainvalid",
    mobile.HOME + "?idToken=private&extra=invalid",
    mobile.HOME + "?idToken=",
    mobile.HOME + "/extra?idToken=private",
    "https://other.invalid/uniapp/index.html?idToken=private",
])
def test_invalid_mobile_landing_is_never_loaded(monkeypatch, landing):
    calls = []

    def request(self, method, url, **kw):
        calls.append(url)
        return _response(302, location=mobile.SERVICE + "&ticket=fake" if len(calls) == 1 else landing)

    monkeypatch.setattr(mobile.PoliteSession, "request", request)
    with pytest.raises(cache.AcademicError) as error:
        mobile.exchange(1, [_AUTH_COOKIE])
    assert "private" not in str(error.value)
    assert calls == [cas.AUTH_BASE + "/login", mobile.LOGIN]


def test_missing_tgc_never_attempts_login_or_touches_mobile(monkeypatch, session):
    monkeypatch.setattr(service, "_stored_cookies", lambda uid: [{**_AUTH_COOKIE, "domain": "jwxt.nufe.edu.cn"}])
    monkeypatch.setattr(mobile.PoliteSession, "request", lambda *a, **k: pytest.fail("unexpected network"))
    with pytest.raises(cache.AcademicError) as error:
        mobile.get(1, "A", "/lesson/student/course-table/161")
    assert error.value.status == 428
    assert not session


def test_renew_cached_token_once_only_and_drop_on_unauthorized(monkeypatch, session):
    issued, sent = [], []

    def authorize(uid, cookies):
        token = f"new-{len(issued)}"
        issued.append(token)
        return token

    def request(self, method, url, **kw):
        sent.append(kw["headers"]["Authorization"])
        assert kw["allow_redirects"] is False
        if len(sent) == 2:
            return _response(302, location="https://other.invalid/")
        if len(sent) >= 4:
            return _response(401, {"message": "private"})
        return _response(body={"data": []})

    monkeypatch.setattr(mobile, "exchange", authorize)
    monkeypatch.setattr(mobile.PoliteSession, "request", request)
    path = "/lesson/student/course-table/161"
    assert mobile.get(1, "A", path) == []
    assert mobile.get(1, "A", path) == []
    with pytest.raises(cache.AcademicError) as error:
        mobile.get(1, "A", path)
    assert error.value.status == 428 and "private" not in str(error.value)
    assert sent == ["new-0", "new-0", "new-1", "new-1", "new-2"]
    assert not session


def test_enrollment_ids_do_not_coerce_floats_or_trust_unrelated_groups():
    assert personal_lesson_ids({
        "activities": [{"lessonId": 2.9}, {"lessonId": True}, {"lessonId": "5"}, {"lesson_id": 6}],
        "lessonSearchVms": [{"id": 3}, {"id": -1}], "arrangedLessonSearchVms": [{"id": 8}],
    }) == {3, 5, 6}


def test_course_list_includes_unpublished_and_sorted_dates_without_contact_data():
    data = [{"id": "1", "course": {"nameZh": "实践", "credits": "1.5"}, "scheduleState": "unpublish", "stdCount": 17},
            {"id": 2, "course": {"nameZh": "数学"}, "students": ["private"], "teacherAssignmentList": ["甲", {}],
             "schedules": [{"date": "2026-09-18", "originalDate": "2026-09-17", "startTime": 820, "endTime": "09:45",
                            "teacherId": "private", "room": {"nameZh": "A"}},
                           {"date": "2026-09-16", "customPlace": "实验室"}, {"date": "invalid"}]},
            {"id": 1, "nameZh": "重复"}, {"id": 3.4, "nameZh": "无效"}]
    courses = normalize_student_courses(data)
    pending, arranged = courses
    assert pending["unpublished"] and pending["meetings"] == [] and pending["student_count"] == 17
    assert pending["credits"] == 1.5 and arranged["teachers"] == ["甲"]
    first, last = arranged["meetings"]
    assert first["room"] == "实验室"
    assert last == {"date": "2026-09-18", "original_date": "2026-09-17", "start": "08:20", "end": "09:45",
                    "room": "A", "teacher": ""}
    assert "private" not in json.dumps(courses)
    with pytest.raises(cache.AcademicError):
        normalize_student_courses(None)


def test_calendar_selects_the_requested_semester_and_handles_missing_events():
    semester = {"id": 13, "startDate": "2026-09-07", "endDate": "2027-01-17", "weekIndices": list(range(1, 20))}
    semesters = [{"id": 12}, semester]
    event = {"nameZh": "学期考试", "startDate": "2027-01-04", "endDate": "2027-01-15", "private": "x"}
    calendar = normalize_calendar(semesters, [event, {**event, "startDate": "invalid"}], 13)
    assert calendar["weeks"] == 19
    assert calendar["events"] == [{"name": "学期考试", "start": "2027-01-04", "end": "2027-01-15"}]
    assert normalize_calendar(semesters, [], 13)["events"] == []
    with pytest.raises(cache.AcademicError):
        normalize_calendar(semesters, [], 12)
    with pytest.raises(cache.AcademicError) as error:
        normalize_calendar(semesters, [], 14)
    assert error.value.status == 404


def test_room_search_uses_school_pagination_for_an_exactly_full_last_page():
    result = normalize_room_search({"data": [{"id": 2, "nameZh": "A"}], "_page_": {"totalRows": 2}}, 2, 1)
    assert result["has_more"] is False


def test_mobile_room_units_use_one_layout_and_keep_adjusted_times():
    slot = {"room": {"id": 3}, "weekday": 3, "weekIndex": 19}
    rows = [{"course": {"nameZh": "示例课程"}, "schedules": [
        {**slot, "startTime": 1830, "endTime": "20:50"},
        {**slot, "startTime": 2010, "endTime": 2050},
        {**slot, "startUnit": 13, "endUnit": 13},
        {**slot, "startTime": 1830, "endTime": 2105},
        {**slot, "startTime": 2010, "endTime": 2105},
        {**slot, "startUnit": 9, "endUnit": 11, "startTime": 1732, "endTime": 2011},
    ]}]
    activities = normalize_room_timetable(rows, 3, None)["activities"]
    assert [(a["startUnit"], a["endUnit"], a["startTime"], a["endTime"]) for a in activities] == [
        (11, 13, "18:30", "20:50"), (13, 13, "20:10", "20:50"), (13, 13, "20:10", "20:50"),
        (10, 12, "18:30", "21:05"), (9, 11, "17:32", "20:11"),
    ]


@pytest.mark.parametrize(("result", "status"), [
    ("success", 200), ("wrong_user", 403), ("dropped", 404), ("expired_again", 403),
    ("reauth", 428), ("outage", 502),
])
def test_classmates_renews_expired_desktop_session_once_before_verifying_enrolment(
    monkeypatch, session, result, status,
):
    from app import academic, jwxt

    client = mobile.PoliteSession()
    calls = []
    monkeypatch.setattr(service, "timetable_view", lambda uid, sid: {"semester_id": sid})
    monkeypatch.setattr(academic, "_session", lambda uid: client)

    def desktop(upstream, sid):
        assert upstream is client and sid == 8
        calls.append("desktop")
        if len(calls) == 1 or result == "expired_again":
            raise jwxt.SessionExpired()
        return {"studentTableVms": [{
            "code": "OTHER" if result == "wrong_user" else "EXAMPLE",
            "activities": [] if result == "dropped" else [{"lessonId": 18}],
        }]}

    def renew(upstream, uid):
        assert upstream is client and uid == 1
        calls.append("renew")
        if result == "outage":
            raise service.UpstreamDown()
        return result != "reauth"

    def request(uid, url, *, token, params):
        calls.append(url.removeprefix(mobile.API))
        if url.endswith("/course-table/8"):
            return [{"id": 18, "course": {"nameZh": "示例"}}]
        return [{"nameZh": "示例甲"}]

    monkeypatch.setattr(jwxt, "get_print_data", desktop)
    monkeypatch.setattr(service, "_renew_with_tgc", renew)
    monkeypatch.setattr(mobile, "exchange", lambda uid, cookies: calls.append("exchange") or "token")
    monkeypatch.setattr(mobile, "_request", request)
    if status == 200:
        rows = academic.classmates(1, "EXAMPLE", "session", 8, 18)["classmates"]
        assert len(rows) == 1 and rows[0]["name"] == "示例甲"
        assert calls == ["desktop", "renew", "desktop", "exchange",
                         "/lesson/student/course-table/8", "/lesson/student/class-mates/18"]
    else:
        with pytest.raises(cache.AcademicError) as exc:
            academic.classmates(1, "EXAMPLE", "session", 8, 18)
        assert exc.value.status == status
        assert calls == ["desktop", "renew"] + ([] if result in ("reauth", "outage") else ["desktop"])
        assert not session


def test_renewing_before_classmates_must_recheck_the_new_mobile_timetable(monkeypatch, session):
    from app import academic, jwxt

    issued = iter(("first", "second"))
    sent = []
    monkeypatch.setattr(mobile, "exchange", lambda uid, cookies: next(issued))
    monkeypatch.setattr(academic, "_session", lambda uid: None)
    monkeypatch.setattr(service, "timetable_view", lambda uid, sid: {"semester_id": sid})
    monkeypatch.setattr(jwxt, "get_print_data", lambda client, sid: {
        "studentTableVms": [{"code": "EXAMPLE", "activities": [{"lessonId": 18}]}],
    })

    def request(uid, url, *, token, params):
        path = url.removeprefix(mobile.API)
        sent.append((token, path))
        if path.endswith("/class-mates/18"):
            if token == "first":
                raise cache.AcademicError("expired", 428)
            pytest.fail("new login has not selected this class")
        return [{"id": 18, "course": {"nameZh": "示例"}}] if token == "first" else []

    monkeypatch.setattr(mobile, "_request", request)
    courses = "/lesson/student/course-table/8"
    mobile.get(1, "session", courses)
    with pytest.raises(cache.AcademicError) as exc:
        academic.classmates(1, "EXAMPLE", "session", 8, 18)
    assert exc.value.status == 404
    assert sent == [
        ("first", courses), ("first", courses), ("first", "/lesson/student/class-mates/18"), ("second", courses),
    ]


@pytest.mark.parametrize("phase", ["exchange", "read", "response"])
def test_logout_during_mobile_request_discards_token_and_result(monkeypatch, session, phase):
    calls = []

    def authorize(uid, cookies):
        if phase == "exchange":
            mobile.forget(7, "this")
        return "never-store-after-logout"

    def request(uid, url, *, token, params):
        calls.append(url)
        if phase == "read" or (phase == "response" and len(calls) == 2):
            mobile.forget(7)
        return []

    monkeypatch.setattr(mobile, "exchange", authorize)
    monkeypatch.setattr(mobile, "_request", request)
    with pytest.raises(cache.AcademicError) as exc:
        mobile.fetch(7, "this", lambda read: (read("/first"), read("/second")))
    assert exc.value.status == 428
    assert not session
    assert len(calls) == {"exchange": 0, "read": 1, "response": 2}[phase]


def test_portal_rejects_error_even_with_todos_and_accepts_wrapped_lists(monkeypatch, session):
    monkeypatch.setattr(mobile, "exchange", lambda uid, cookies: "test")
    replies = iter((
        {"code": 500, "todos": []}, {"success": False, "todos": []},
        {"code": 0, "data": {"todos": [{"item": "待办", "todoCount": 1}]}},
    ))
    monkeypatch.setattr(mobile.PoliteSession, "request", lambda *a, **kw: _response(body=next(replies)))
    for _ in range(2):
        with pytest.raises(cache.AcademicError):
            mobile.get(1, "A", "/todo/getTodos", door=True)
    assert mobile.get(1, "A", "/todo/getTodos", door=True) == [{"item": "待办", "todoCount": 1}]


@pytest.mark.parametrize("failure", ["logout", "school_error", "school_rejected"])
def test_incomplete_desktop_check_never_starts_the_mobile_exchange(monkeypatch, session, failure):
    from app import academic, jwxt

    monkeypatch.setattr(academic, "_session", lambda uid: None)
    monkeypatch.setattr(service, "timetable_view", lambda uid, sid: {"semester_id": sid})
    monkeypatch.setattr(mobile, "exchange", lambda uid, cookies: pytest.fail("no mobile authorization after failed check"))

    def desktop(client, sid):
        if failure == "logout":
            mobile.forget(1, "session")
        return {
            "success": failure != "school_rejected", "error": failure == "school_error",
            "studentTableVms": [{"code": "EXAMPLE", "activities": [{"lessonId": 18}]}],
        }

    monkeypatch.setattr(jwxt, "get_print_data", desktop)
    with pytest.raises(cache.AcademicError) as exc:
        academic.classmates(1, "EXAMPLE", "session", 8, 18)
    assert exc.value.status == (428 if failure == "logout" else 502)
    assert not session


def test_mobile_vpn_transport_is_per_user_and_does_not_forward_school_cookies(monkeypatch, session):
    sessions = []

    def open_vpn(uid):
        assert uid == 7
        client = mobile.PoliteSession()
        client.cookies.set("desktop-session", "unused", domain=".nufe.edu.cn", path="/")
        client.proxies["https"] = "socks5h://127.0.0.1:49001"
        sessions.append(client)
        return client

    def request(self, method, url, **kw):
        assert self is sessions[-1]
        assert self.proxies["https"] == "socks5h://127.0.0.1:49001"
        assert not self.trust_env
        if url == cas.AUTH_BASE + "/login":
            assert [(c.name, c.domain) for c in self.cookies] == [("CASTGC", cas.AUTH_HOST)]
            return _response(302, location=mobile.SERVICE + "&ticket=test")
        assert not self.cookies
        if url == mobile.LOGIN:
            return _response(302, location=mobile.HOME + "?idToken=end")
        assert url == mobile.API + "/lesson/student/course-table/8"
        assert kw["headers"]["Authorization"] == "end"
        return _response(body={"result": 0, "data": []})

    monkeypatch.setattr(vpn, "open_session", open_vpn)
    monkeypatch.setattr(mobile.PoliteSession, "request", request)
    assert mobile.get(7, "A", "/lesson/student/course-table/8") == []
    assert len(set(sessions)) == 3

    def offline(uid):
        raise vpn.VpnError("请重新登录学校 VPN", 409)

    monkeypatch.setattr(vpn, "open_session", offline)
    with pytest.raises(cache.AcademicError) as exc:
        mobile.get(7, "A", "/lesson/student/course-table/8")
    assert exc.value.status == 409
    assert "VPN" in str(exc.value)
    assert len(sessions) == 3
