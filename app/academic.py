"""教务学习助手：考试、成绩、通知、教室、培养方案与班级课表。

所有上游响应都在本模块内裁剪为白名单字段；缓存按用户加密，避免把学校响应里的
学生关联 ID、教师工号等多余字段直接转发给客户端。
"""
from __future__ import annotations

import datetime as dt
import json
import re
from collections.abc import Callable
from typing import Any
from urllib.parse import urlparse

import requests
from bs4 import BeautifulSoup

from . import course_selection, db, jwxt, notify, service, vpn
from .academic_ops import mobile
from .academic_ops.cache import CACHE_KINDS, AcademicError, cache_get, cache_set, cached_or_fetch
from .academic_ops.parsers import (
    as_dict,
    clean_html,
    date_only,
    extract_js_value,
    extract_tables,
    group_exams,
    js_literal,
    js_value,
    normalize_adminclass_timetable,
    normalize_calendar,
    normalize_classmates,
    normalize_grades,
    normalize_lessons,
    normalize_program,
    normalize_room_search,
    normalize_room_timetable,
    normalize_student_courses,
    parse_exams,
    parse_other_exams,
    personal_lesson_ids,
    schedule_activities,
    week_indexes,
)
from .polite import PoliteSession

JW_BASE = "https://jwxt.nufe.edu.cn"
MAX_HTML_BYTES = 8 * 1024 * 1024
MAX_JSON_BYTES = 4 * 1024 * 1024
_AVATAR_RE = re.compile(r"(/student/(?:picture/common|bizType/\d+/students/manager)/avatar/[^\"'\s?]+)")
_AVATAR_MAGIC = (
    (b"\x89PNG\r\n\x1a\n", "image/png"),
    (b"\xff\xd8\xff", "image/jpeg"),
    (b"GIF87a", "image/gif"),
    (b"GIF89a", "image/gif"),
    (b"BM", "image/bmp"),
)

# Backwards-compatible aliases used by tests and sibling modules
_js_value = js_value
__all__ = [
    "CACHE_KINDS",
    "AcademicError",
    "_js_value",
    "adminclass_timetable",
    "adminclasses",
    "cache_get",
    "cache_set",
    "cached_exam_events",
    "classmates",
    "current_semester",
    "exams",
    "free_rooms",
    "grade_trend",
    "grades",
    "group_exams",
    "lesson_filter_metadata",
    "lesson_search",
    "mark_notice_read",
    "normalize_adminclass_timetable",
    "normalize_grades",
    "normalize_lessons",
    "normalize_program",
    "notices",
    "other_exams",
    "parse_exams",
    "parse_other_exams",
    "person_id",
    "process_grade",
    "program_completion",
    "room_options",
    "room_search",
    "room_timetable",
    "schedule_activities",
    "school_calendar",
    "semester_ranges",
    "student_avatar",
    "student_courses",
    "student_info",
    "student_todos",
    "textbooks",
    "week_indexes",
]


def _session(uid: int) -> Any:
    try:
        return course_selection._session(uid)
    except (course_selection.SelectionError, vpn.VpnError) as exc:
        raise AcademicError(str(exc), exc.status) from None


def _request(
    session: Any,
    method: str,
    path: str,
    *,
    params: Any = None,
    payload: Any = None,
    form: Any = None,
    limit: int = MAX_JSON_BYTES,
) -> tuple[str, requests.Response]:
    response: requests.Response | None = None
    try:
        response = session.request(method, JW_BASE + path, params=params, json=payload, data=form, stream=True, timeout=25)
        jwxt._check(response)
        chunks = bytearray()
        for chunk in response.iter_content(64 * 1024):
            chunks += chunk
            if len(chunks) > limit:
                raise AcademicError("教务返回的数据超过处理上限")
        return chunks.decode(response.encoding or "utf-8", errors="replace"), response
    except (jwxt.SessionExpired, AcademicError):
        raise
    except requests.HTTPError as exc:
        status = exc.response.status_code if exc.response is not None else 0
        raise AcademicError(f"教务接口返回 HTTP {status}，请稍后再试") from None
    except (requests.RequestException, UnicodeError):
        raise AcademicError("连接教务系统失败，请稍后再试") from None
    finally:
        if response is not None:
            response.close()


def _json(
    session: Any,
    path: str,
    *,
    params: Any = None,
    method: str = "GET",
    payload: Any = None,
) -> tuple[Any, str]:
    text, response = _request(session, method, path, params=params, payload=payload)
    try:
        return json.loads(text), response.url
    except json.JSONDecodeError:
        raise AcademicError("教务接口返回了无法解析的数据") from None


def _save_person_id(uid: int, url: str) -> int | None:
    match = re.search(r"/(?:info|index|semester-index|search-index)/(\d+)", urlparse(url).path)
    if not match:
        return None
    pid = int(match.group(1))
    with db.tx() as c:
        c.execute("UPDATE users SET person_id=? WHERE id=?", (pid, uid))
    return pid


def person_id(uid: int, session: Any) -> int:
    row = db.connect().execute("SELECT person_id FROM users WHERE id=?", (uid,)).fetchone()
    if row and row["person_id"]:
        return int(row["person_id"])
    page = jwxt.get_course_page(session)
    with db.tx() as c:
        c.execute("UPDATE users SET person_id=? WHERE id=?", (page.person_id, uid))
    return page.person_id


def current_semester(uid: int) -> int:
    row = db.connect().execute("SELECT current_semester_id FROM users WHERE id=?", (uid,)).fetchone()
    if not row or not row["current_semester_id"]:
        raise AcademicError("尚未同步学期信息，请先刷新课表", 409)
    return int(row["current_semester_id"])


def _load_user_semesters(uid: int) -> list[dict[str, Any]]:
    row = db.connect().execute("SELECT semesters_json FROM users WHERE id=?", (uid,)).fetchone()
    try:
        semesters = json.loads(row["semesters_json"] if row else "[]")
    except (TypeError, json.JSONDecodeError):
        return []
    return semesters if isinstance(semesters, list) else []


def semester_ranges(uid: int, session: Any) -> list[dict[str, Any]]:
    """读取学期起止日期；有效范围永久缓存，新增学期时只补取缺少的范围。"""
    semesters = _load_user_semesters(uid)
    if not semesters:
        return []
    cached = cache_get(uid, "semester_ranges", "default") or {}
    known = {x["semester_id"]: x for x in cached.get("semesters") or [] if isinstance(x, dict)}
    ranges: list[dict[str, Any]] = []
    changed = False
    for raw in semesters:
        if not isinstance(raw, dict) or not isinstance(raw.get("id"), int) or isinstance(raw.get("id"), bool):
            continue
        sid = raw["id"]
        if sid in known:
            ranges.append(known[sid])
            continue
        item = _fetch_semester_range(session, sid, str(raw.get("name") or sid))
        if item is not None:
            ranges.append(item)
            changed = True
    if changed:
        cache_set(uid, "semester_ranges", "default", {"semesters": ranges})
    return ranges


def _fetch_semester_range(session: Any, sid: int, name: str) -> dict[str, Any] | None:
    try:
        detail, _ = _json(session, f"/student/ws/semester/get/{sid}")
    except AcademicError:
        return None
    if not isinstance(detail, dict):
        return None
    start = next((date_only(detail.get(k)) for k in ("startDate", "beginDate", "startOn", "start") if date_only(detail.get(k))), None)
    end = next((date_only(detail.get(k)) for k in ("endDate", "endOn", "end") if date_only(detail.get(k))), None)
    if not start or not end or end < start:
        return None
    return {"semester_id": sid, "semester_name": name, "start_date": start, "end_date": end}


def exams(uid: int, refresh: bool = False) -> dict[str, Any]:
    before = cache_get(uid, "exams", "default")

    def load() -> dict[str, Any]:
        session = _session(uid)
        html, response = _request(session, "GET", "/student/for-std/exam-arrange", limit=MAX_HTML_BYTES)
        _save_person_id(uid, response.url)
        data = parse_exams(html)
        return {**data, **group_exams(data["exams"], semester_ranges(uid, session))}

    result = cached_or_fetch(uid, "exams", "default", refresh, load)
    if before and not result.get("cached"):
        _notify_exam_changes(uid, before, result)
    return result


def _notify_exam_changes(uid: int, before: dict[str, Any], result: dict[str, Any]) -> None:
    def keyed(items: list[Any]) -> dict[str, str]:
        return {
            str(x.get("exam_id") or f"{x.get('course')}|{x.get('time')}|{x.get('type')}"):
            f"{x.get('course')} · {x.get('time')} · {x.get('room') or '地点待定'}"
            for x in items if isinstance(x, dict)
        }

    old, new = keyed(before.get("exams") or []), keyed(result.get("exams") or [])
    added = [val for key, val in new.items() if key not in old or old[key] != val]
    removed = [val for key, val in old.items() if key not in new or new[key] != val]
    if added or removed:
        notify.exams_changed(uid, added, removed)


def grades(uid: int, semester_id: int | None = None, refresh: bool = False) -> dict[str, Any]:
    sid = semester_id or current_semester(uid)
    if sid < 1:
        raise AcademicError("学期参数不正确", 422)
    before = cache_get(uid, "grades", str(sid))

    def load() -> dict[str, Any]:
        session = _session(uid)
        pid = person_id(uid, session)
        body, _ = _json(session, f"/student/for-std/grade/sheet/info/{pid}", params={"semester": sid})
        return {"semester_id": sid, **normalize_grades(body)}

    result = cached_or_fetch(uid, "grades", str(sid), refresh, load)
    if before and not result.get("cached"):
        old = {x.get("id"): (x.get("grade"), x.get("grade_point")) for x in before.get("grades") or [] if x.get("published")}
        changed = [
            f"{x.get('course_name')}：{x.get('grade')}"
            for x in result.get("grades") or []
            if x.get("published") and (x.get("id") not in old or old[x.get("id")] != (x.get("grade"), x.get("grade_point")))
        ]
        if changed:
            sem_name = next((x.get("semester_name") for x in result.get("grades") or [] if x.get("semester_name")), str(sid))
            notify.grades_published(uid, sem_name, changed)
    return result


def grade_trend(uid: int, refresh: bool = False) -> dict[str, Any]:
    sid = current_semester(uid)
    semesters = _load_user_semesters(uid)
    ids = [int(x["id"]) for x in semesters if isinstance(x, dict) and isinstance(x.get("id"), int) and 0 < x["id"] <= sid]
    if sid not in ids:
        ids.append(sid)
    points: list[dict[str, Any]] = []
    for semester in sorted(set(ids), reverse=True)[:12]:
        cached = cache_get(uid, "grades", str(semester))
        if cached is None and not refresh and points:
            continue
        data = grades(uid, semester, refresh=refresh)
        sem_name = data["grades"][0]["semester_name"] if data.get("grades") else str(semester)
        points.append({"semester_id": semester, "semester_name": sem_name, **data["stats"]})
    points.sort(key=lambda x: x["semester_id"])
    return {"trend": points, "cached": not refresh}


def process_grade(uid: int, lesson_id: int, grade_type_id: int) -> dict[str, Any]:
    if lesson_id < 1 or grade_type_id < 1:
        raise AcademicError("成绩明细参数不正确", 422)
    session = _session(uid)
    body, _ = _json(
        session,
        "/student/for-std/grade/sheet/get-process-grade",
        params={"lessonId": lesson_id, "gradeTypeId": grade_type_id},
    )
    if not isinstance(body, dict):
        raise AcademicError("过程性成绩格式异常")
    titles = str(body.get("title") or "").split(",") if body.get("title") else []
    rows = [str(row).split(",") for row in body.get("grades") or [] if isinstance(row, str)]
    return {"lesson": body.get("codeAndAdminClass"), "titles": titles, "rows": rows}


def notices(uid: int, refresh: bool = False) -> dict[str, Any]:
    before = cache_get(uid, "notices", "default")

    def load() -> dict[str, Any]:
        session = _session(uid)
        notice_body, _ = _json(session, "/student/my-notification/get-notices")
        alert_body, _ = _json(session, "/student/ws/notification/get-alert-notifications")
        items = _parse_notice_items(notice_body)
        alerts = _parse_alert_items(alert_body)
        counts = notice_body.get("noticeCount") if isinstance(notice_body, dict) else {}
        combined = items + alerts
        return {
            "notices": combined,
            "unread": sum(not x["read"] for x in combined),
            "counts": counts if isinstance(counts, dict) else {},
        }

    result = cached_or_fetch(uid, "notices", "default", refresh, load)
    if before and not result.get("cached"):
        old = {(x.get("kind"), x.get("id")) for x in before.get("notices") or []}
        titles = [x.get("title") or "新通知" for x in result.get("notices") or [] if (x.get("kind"), x.get("id")) not in old]
        if titles:
            notify.notices_published(uid, titles)
    return result


def _parse_notice_items(body: Any) -> list[dict[str, Any]]:
    if not isinstance(body, dict):
        return []
    return [
        {
            "id": raw.get("id"),
            "kind": "notice",
            "title": str(raw.get("title") or ""),
            "content": clean_html(raw.get("content")),
            "send_time": raw.get("sendDateTime"),
            "read": bool(raw.get("read")),
            "archived": bool(raw.get("archived")),
            "force_confirm": bool(raw.get("forceConfirm")),
        }
        for raw in body.get("notices") or []
        if isinstance(raw, dict)
    ]


def _parse_alert_items(body: Any) -> list[dict[str, Any]]:
    if not isinstance(body, dict):
        return []
    return [
        {
            "id": raw.get("id"),
            "kind": "notification",
            "title": str(raw.get("item") or "消息提醒"),
            "content": str(raw.get("content") or ""),
            "info_url": raw.get("infoUrl"),
            "send_time": raw.get("createDateTime"),
            "read": False,
        }
        for raw in body.get("alertNotifications") or []
        if isinstance(raw, dict)
    ]


def mark_notice_read(uid: int, notice_id: int) -> dict[str, bool]:
    if notice_id < 1:
        raise AcademicError("通知参数不正确", 422)
    session = _session(uid)
    _request(session, "POST", "/student/my-notification/update-notice-state", form={"noticeIds": notice_id})
    cached = cache_get(uid, "notices", "default")
    if cached:
        for item in cached.get("notices") or []:
            if item.get("kind") == "notice" and item.get("id") == notice_id:
                item["read"] = True
        cached["unread"] = sum(not x.get("read") for x in cached.get("notices") or [])
        cached.pop("fetched_at", None)
        cache_set(uid, "notices", "default", cached)
    return {"ok": True}


def room_options(uid: int, refresh: bool = False) -> dict[str, Any]:
    def load() -> dict[str, Any]:
        session = _session(uid)
        html, _ = _request(session, "GET", "/student/for-std/room-free", limit=MAX_HTML_BYTES)
        campuses = [{"id": x.get("value"), "name": x.get("text")} for x in js_value(html, "_campusList", list) if isinstance(x, dict)]
        types = [{"id": x.get("value"), "name": x.get("text")} for x in js_value(html, "_roomTypeList", list) if isinstance(x, dict)]
        units = [{"value": x.get("value"), "name": x.get("name"), "time": x.get("time")} for x in js_value(html, "_units", list) if isinstance(x, dict)]
        if not campuses or not units:
            raise AcademicError("空闲教室页面结构已变化")
        return {"campuses": campuses, "room_types": types, "units": units}

    return cached_or_fetch(uid, "room_options", "default", refresh, load)


def _validate_free_room_query(query: dict[str, Any]) -> dict[str, Any]:
    date_str = str(query.get("date") or dt.datetime.now(dt.timezone(dt.timedelta(hours=8))).date().isoformat())
    if not re.fullmatch(r"\d{4}-\d{2}-\d{2}", date_str):
        raise AcademicError("日期格式不正确", 422)
    try:
        dt.date.fromisoformat(date_str)
    except ValueError:
        raise AcademicError("日期不正确", 422) from None
    try:
        units = sorted({int(x) for x in query.get("units") or []})
        weeks = sorted({int(x) for x in query.get("weeks") or []})
        weekdays = sorted({int(x) for x in query.get("weekdays") or []})
    except (TypeError, ValueError):
        raise AcademicError("时间筛选格式不正确", 422) from None
    start_time = str(query.get("start_time") or "")
    end_time = str(query.get("end_time") or "")
    _validate_time_filters(units, weeks, weekdays, start_time, end_time)
    raw_campus = query.get("campus_id")
    campus = int(raw_campus) if raw_campus not in (None, "") else 2  # type: ignore[arg-type]
    raw_cap = query.get("min_seats")
    try:
        capacity: int | str = int(raw_cap) if raw_cap not in (None, "") else ""  # type: ignore[arg-type]
    except (TypeError, ValueError):
        raise AcademicError("座位数格式不正确", 422) from None
    return {
        "date": date_str, "units": units, "weeks": weeks, "weekdays": weekdays,
        "start_time": start_time, "end_time": end_time, "campus_id": campus,
        "capacity": capacity, "room_type": query.get("room_type"),
    }


def _validate_time_filters(
    units: list[int],
    weeks: list[int],
    weekdays: list[int],
    start_time: str,
    end_time: str,
) -> None:
    by_time = bool(start_time or end_time)
    if not by_time and not units:
        raise AcademicError("按日期或周次查询时请同时选择节次", 422)
    if any(x < 1 or x > 13 for x in units) or any(x < 1 or x > 60 for x in weeks) or any(x < 1 or x > 7 for x in weekdays):
        raise AcademicError("时间筛选超出范围", 422)
    if weeks and not weekdays:
        raise AcademicError("按周查询时请同时选择星期", 422)
    if by_time:
        if not re.fullmatch(r"\d{2}:\d{2}", start_time) or not re.fullmatch(r"\d{2}:\d{2}", end_time):
            raise AcademicError("起止时间格式不正确", 422)
        if dt.datetime.strptime(end_time, "%H:%M") <= dt.datetime.strptime(start_time, "%H:%M"):
            raise AcademicError("结束时间应晚于开始时间", 422)


def _build_free_room_payload(q: dict[str, Any]) -> dict[str, Any]:
    segment: dict[str, Any] = {
        "startDateTime": q["date"], "endDateTime": q["date"],
        "startTime": "", "endTime": "", "units": [str(x) for x in q["units"]],
    }
    if q["weeks"]:
        segment.pop("startDateTime")
        segment.pop("endDateTime")
        segment["weeks"] = [str(x) for x in q["weeks"]]
        segment["weekdays"] = q["weekdays"]
    if q["start_time"] or q["end_time"]:
        segment["units"] = []
        segment["startTime"] = q["start_time"]
        segment["endTime"] = q["end_time"]
    payload: dict[str, Any] = {
        "buildingId": "", "campusId": q["campus_id"], "roomId": "",
        "dateTimeSegmentCmd": segment, "seatsForLessonGte": q["capacity"], "hasDataPermission": False,
    }
    if q["room_type"] not in (None, ""):
        payload["roomType"] = int(q["room_type"])
    return payload


def free_rooms(uid: int, query: dict[str, Any]) -> dict[str, Any]:
    q = _validate_free_room_query(query)
    session = _session(uid)
    body, _ = _json(session, "/student/ws/room-borrow/free-list", method="POST", payload=_build_free_room_payload(q))
    if not isinstance(body, dict) or not isinstance(body.get("roomList"), list):
        raise AcademicError("空闲教室接口格式异常")
    rooms: list[dict[str, Any]] = []
    for raw in body["roomList"]:
        if not isinstance(raw, dict):
            continue
        building = as_dict(raw.get("building"))
        campus_obj = as_dict(building.get("campus"))
        room_type = as_dict(raw.get("roomType"))
        rooms.append({
            "id": raw.get("id"), "name": raw.get("nameZh"), "campus": campus_obj.get("nameZh"),
            "building": building.get("nameZh"), "floor": raw.get("floor"),
            "seats": raw.get("seatsForLesson"), "type": room_type.get("nameZh"), "remark": raw.get("remark"),
        })
    rooms.sort(key=lambda x: (str(x["building"] or ""), str(x["name"] or "")))
    return {
        "rooms": rooms,
        "count": len(rooms),
        "query": {k: q[k] for k in ("date", "units", "weeks", "weekdays", "start_time", "end_time", "campus_id")},
    }


def program_completion(uid: int, refresh: bool = False) -> dict[str, Any]:
    def load() -> dict[str, Any]:
        session = _session(uid)
        html, response = _request(session, "GET", "/student/for-std/program-completion-preview", limit=MAX_HTML_BYTES)
        _save_person_id(uid, response.url)
        raw = extract_js_value(html, "model")
        if raw is None:
            raise AcademicError("培养方案页面结构已变化")
        model = js_literal(raw)
        if not isinstance(model, dict):
            raise AcademicError("培养方案数据格式异常")
        return normalize_program(model)

    return cached_or_fetch(uid, "program", "default", refresh, load)


def student_courses(uid: int, csrf: str, semester_id: int) -> dict[str, Any]:
    data = mobile.get(uid, csrf, f"/lesson/student/course-table/{semester_id}")
    return {"courses": normalize_student_courses(data)}


def student_todos(uid: int, csrf: str) -> dict[str, Any]:
    rows = mobile.get(uid, csrf, "/todo/getTodos", door=True)
    if not isinstance(rows, list):
        raise AcademicError("移动教务待办格式异常")
    # 不转发 appUrl。待办的办理、评教及提交等操作留在学校官方入口。
    todos = []
    for row in rows:
        item, count = as_dict(row).get("item"), str(as_dict(row).get("todoCount"))
        if isinstance(item, str) and item.strip() and re.fullmatch(r"[1-9][0-9]{0,6}", count):
            todos.append({"name": item.strip(), "count": int(count)})
    return {"todos": todos}


def school_calendar(uid: int, csrf: str, semester_id: int) -> dict[str, Any]:
    def load(read: Callable[..., Any]) -> dict[str, Any]:
        semesters = read("/calendar/get-all-semesters", door=True)
        events = read("/calendar/get-calendar-event", door=True, semesterId=semester_id)
        return normalize_calendar(semesters, events, semester_id)

    return mobile.fetch(uid, csrf, load)


def _confirm_lesson(uid: int, student_id: str, semester_id: int, lesson_id: int) -> None:
    # 站内课表可能来自设备上传，也可能已经退课。仅信任学校当前返回的本人记录。
    try:
        session = _session(uid)
        try:
            data = _live_timetable(uid, session, semester_id)
        finally:
            if isinstance(session, requests.Session):
                session.close()
    except jwxt.SessionExpired:
        raise AcademicError("教务登录已过期，请重新同步个人课表后再试", 403) from None
    except AcademicError as exc:
        if exc.status == 401:
            raise AcademicError(str(exc), 428) from None
        raise
    except (service.UpstreamDown, requests.RequestException, ValueError, TypeError, OverflowError):
        raise AcademicError("暂时无法核对教务课表，请稍后重试") from None
    if data.get("success", True) is not True or data.get("error"):
        raise AcademicError("教务系统未能确认本人的选课记录")
    tables = data.get("studentTableVms")
    student = as_dict(tables[0]) if isinstance(tables, list) and tables else {}
    if not student_id or str(student.get("code") or "") != student_id:
        raise AcademicError("无法确认教务账号，请重新登录", 403)
    if lesson_id not in personal_lesson_ids(student):
        raise AcademicError("教务课表中已找不到这门课，请刷新课表", 404)


def _live_timetable(uid: int, session: PoliteSession, semester_id: int) -> dict:
    try:
        return jwxt.get_print_data(session, semester_id)
    except jwxt.SessionExpired:
        # 电脑端会话可能先于统一认证过期。只在本次连接上续一次，不用密码，也不覆盖并发同步的登录状态。
        if not service._renew_with_tgc(session, uid):
            raise mobile._expired() from None
        return jwxt.get_print_data(session, semester_id)


def classmates(uid: int, student_id: str, csrf: str, semester_id: int, lesson_id: int) -> dict[str, Any]:
    """先核对本人教务课表和移动课表。记录只随请求返回，不入库，不写入订阅。"""
    if not service.timetable_view(uid, semester_id):
        raise AcademicError("请先同步所选学期的个人课表", 404)

    def load(read: Callable[..., Any]) -> dict[str, Any]:
        _confirm_lesson(uid, student_id, semester_id, lesson_id)
        courses = normalize_student_courses(read(f"/lesson/student/course-table/{semester_id}"))
        if not any(course["lesson_id"] == lesson_id for course in courses):
            raise AcademicError("移动教务未在你的本学期课表中列出这门课", 404)
        rows = read(f"/lesson/student/class-mates/{lesson_id}")
        return {"classmates": normalize_classmates(rows)}

    return mobile.fetch(uid, csrf, load)


def room_search(uid: int, csrf: str, semester_id: int, query: str, page: int) -> dict[str, Any]:
    if not query.strip():
        raise AcademicError("请输入教室名称", 400)
    size = 30
    raw = mobile.get(uid, csrf, "/lesson/room/searchRooms", name=query.strip(),
                     semesterAssoc=semester_id, queryPage__=f"{page},{size}")
    return normalize_room_search(raw, page, size)


def room_timetable(uid: int, csrf: str, semester_id: int, room_id: int) -> dict[str, Any]:
    data = mobile.get(uid, csrf, "/lesson/room/getLessons", semesterAssoc=semester_id, roomAssoc=room_id)
    table = service.timetable_view(uid, semester_id)
    return normalize_room_timetable(data, room_id, table.get("week1_monday") if table else None)


def lesson_filter_metadata(uid: int) -> dict[str, Any]:
    """读取学校查询表单的公开字段元数据，供课程筛选兼容学校字段调整。"""
    session = _session(uid)
    html, _ = _request(session, "GET", "/student/for-std/lesson-search", limit=MAX_HTML_BYTES)
    soup = BeautifulSoup(html, "html.parser")
    fields = [
        {"name": el.get("name"), "id": el.get("id"), "placeholder": el.get("placeholder"), "type": el.name}
        for el in soup.select("form input[name], form select[name], form textarea[name]")
    ]
    match = re.search(r"/ws/teacher/query-by-term", html)
    teacher_context = html[max(0, match.start() - 900):match.end() + 1200] if match else ""
    return {"fields": fields, "teacher_query": teacher_context}


def _lesson_conflicts(lesson: dict[str, Any], own: list[dict[str, Any]]) -> list[str]:
    proposed = schedule_activities(lesson.get("schedule") or "", lesson.get("course_name") or "", lesson.get("id"))
    conflicts: set[str] = set()
    for candidate in proposed:
        cand_weeks = set(candidate["weekIndexes"])
        for existing in own:
            if candidate["weekday"] != existing.get("weekday"):
                continue
            if not (cand_weeks & set(existing.get("weekIndexes") or [])):
                continue
            if candidate["startUnit"] <= (existing.get("endUnit") or 0) and candidate["endUnit"] >= (existing.get("startUnit") or 0):
                conflicts.add(str(existing.get("courseName") or "已有课程"))
    return sorted(conflicts)


def _fetch_lesson_matches(uid: int, sid: int, query: str) -> dict[str, Any]:
    session = _session(uid)
    pid = person_id(uid, session)
    path = f"/student/for-std/lesson-search/semester/{sid}/search/{pid}"
    filters: list[dict[str, Any]] = [{}]
    if query:
        filters = [{"courseNameZhLike": query}, {"courseCodeLike": query}, {"codeLike": query}]
        teachers, _ = _json(session, "/student/ws/teacher/query-by-term", params={"term": query, "teaching": "true", "zaiZhi": "true"})
        if isinstance(teachers, list):
            filters += [{"teacherAssoc": x["id"]} for x in teachers[:5] if isinstance(x, dict) and isinstance(x.get("id"), int)]
    merged: dict[Any, dict[str, Any]] = {}
    for filter_value in filters:
        body, _ = _json(session, path, params={**filter_value, "queryPage__": "1,100"})
        for lesson in normalize_lessons(body):
            if lesson.get("id") is not None:
                merged[lesson["id"]] = lesson
    return {"semester_id": sid, "lessons": list(merged.values())}


def lesson_search(
    uid: int,
    semester_id: int | None = None,
    query: str = "",
    refresh: bool = False,
    available_only: bool = False,
    no_conflict: bool = False,
) -> dict[str, Any]:
    sid = semester_id or current_semester(uid)
    query = query.strip()[:80]
    key = f"{sid}:{query.casefold()}" if query else str(sid)
    data = cached_or_fetch(uid, "lessons", key, refresh, lambda: _fetch_lesson_matches(uid, sid, query))
    current = service.timetable_view(uid, sid)
    own = current.get("activities") or [] if current else []
    items = [
        {**lesson, "has_conflict": bool(conflicts), "conflicts": conflicts}
        for lesson in data["lessons"]
        for conflicts in (_lesson_conflicts(lesson, own),)
    ]
    if query:
        lowered = query.casefold()
        items = [
            x for x in items
            if lowered in " ".join(
                str(v or "") for v in (x["course_name"], x["course_code"], x["code"], x["name"], x["department"], *x["teachers"])
            ).casefold()
        ]
    if available_only:
        items = [x for x in items if x.get("remaining") is None or x["remaining"] > 0]
    if no_conflict:
        items = [x for x in items if not x["has_conflict"]]
    return {
        **data, "lessons": items, "query": query, "count": len(items),
        "available_only": available_only, "no_conflict": no_conflict,
    }


def other_exams(uid: int, refresh: bool = False) -> dict[str, Any]:
    def load() -> dict[str, Any]:
        session = _session(uid)
        html, response = _request(session, "GET", "/student/for-std/other-exam-signup", limit=MAX_HTML_BYTES)
        _save_person_id(uid, response.url)
        return parse_other_exams(html)

    return cached_or_fetch(uid, "other_exams", "default", refresh, load)


def textbooks(uid: int, semester_id: int | None = None, refresh: bool = False) -> dict[str, Any]:
    sid = semester_id or current_semester(uid)

    def load() -> dict[str, Any]:
        session = _session(uid)
        pid = person_id(uid, session)
        body, _ = _json(session, "/student/for-std/my-textbook/search", params={"semesterAssoc": sid, "studentId": pid})
        groups = body.get("data") if isinstance(body, dict) else None
        if not isinstance(groups, list):
            raise AcademicError("教材接口格式异常")
        items = _flatten_textbooks(groups)
        return {"semester_id": sid, "textbooks": items, "count": len(items)}

    return cached_or_fetch(uid, "textbooks", str(sid), refresh, load)


def _flatten_textbooks(groups: list[Any]) -> list[dict[str, Any]]:
    items: list[dict[str, Any]] = []
    for group in groups:
        if not isinstance(group, dict):
            continue
        semester = as_dict(group.get("semester"))
        for raw in group.get("studentTextbooks") or []:
            if not isinstance(raw, dict):
                continue
            book = as_dict(raw.get("textbook"))
            kind = as_dict(book.get("textbookType"))
            items.append({
                "semester": semester.get("nameZh"), "name": book.get("nameZh"), "author": book.get("author"),
                "isbn": book.get("isbn"), "publisher": book.get("publishingHouse"), "edition": book.get("edition"),
                "published": book.get("dates"), "type": kind.get("nameZh"),
                "order_type": raw.get("orderType"), "count": raw.get("count"), "received_count": raw.get("receiveCount"),
            })
    return items


def student_info(uid: int, refresh: bool = False) -> dict[str, Any]:
    def load() -> dict[str, Any]:
        session = _session(uid)
        html, response = _request(session, "GET", "/student/for-std/student-info", limit=MAX_HTML_BYTES)
        _save_person_id(uid, response.url)
        allowed = {"姓名", "学号", "年级", "学历层次", "学生类别", "专业院系", "专业", "专业方向", "行政班"}
        fields: dict[str, str] = {}
        for table in extract_tables(html):
            for row in [table["headers"], *table["rows"]]:
                for i in range(0, len(row) - 1, 2):
                    key = row[i].rstrip("：:")
                    if key in allowed:
                        fields[key] = row[i + 1]
        return {"fields": fields, "has_avatar": bool(_AVATAR_RE.search(html))}

    return cached_or_fetch(uid, "student_info", "default", refresh, load)


def _detect_image_type(content: bytes) -> str:
    if len(content) > 2 * 1024 * 1024:
        raise AcademicError("学校头像格式不正确")
    for prefix, mime in _AVATAR_MAGIC:
        if content.startswith(prefix):
            return mime
    if content.startswith(b"RIFF") and content[8:12] == b"WEBP":
        return "image/webp"
    raise AcademicError("学校头像格式不正确")


def student_avatar(uid: int) -> tuple[bytes, str]:
    if not student_info(uid).get("has_avatar"):
        raise AcademicError("学校暂未提供头像", 404)
    session = _session(uid)
    html, _ = _request(session, "GET", "/student/for-std/student-info", limit=MAX_HTML_BYTES)
    match = _AVATAR_RE.search(html)
    if not match:
        raise AcademicError("学校暂未提供头像", 404)
    response: requests.Response | None = None
    try:
        response = session.get(JW_BASE + match.group(1), timeout=20)
        jwxt._check(response)
        content = response.content
        return content, _detect_image_type(content)
    except requests.RequestException:
        raise AcademicError("读取学校头像失败") from None
    finally:
        if response is not None:
            response.close()


def adminclasses(uid: int, grade: str = "", refresh: bool = False) -> dict[str, Any]:
    grade = grade.strip()
    if grade and not re.fullmatch(r"\d{4}", grade):
        raise AcademicError("年级格式不正确", 422)

    def load() -> dict[str, Any]:
        session = _session(uid)
        params = [("enabled", "true"), ("bizTypeId", "2")]
        if grade:
            params.append(("grades[]", grade))
        body, _ = _json(session, "/student/ws/adminclass/search-adminclass", params=params)
        if not isinstance(body, list):
            raise AcademicError("行政班接口格式异常")
        items = [
            {
                "id": x.get("id"), "name": x.get("nameZh"), "code": x.get("code"),
                "grade": x.get("grade"), "student_count": x.get("stdCount"), "plan_count": x.get("planCount"),
            }
            for x in body if isinstance(x, dict)
        ]
        items.sort(key=lambda x: (str(x["grade"] or ""), str(x["name"] or "")), reverse=True)
        return {"adminclasses": items, "count": len(items), "grade": grade}

    return cached_or_fetch(uid, "adminclasses", grade or "all", refresh, load)


def adminclass_timetable(
    uid: int,
    adminclass_id: int,
    semester_id: int | None = None,
    refresh: bool = False,
) -> dict[str, Any]:
    sid = semester_id or current_semester(uid)
    if adminclass_id < 1 or sid < 1:
        raise AcademicError("班级课表参数不正确", 422)

    def load() -> dict[str, Any]:
        session = _session(uid)
        body, _ = _json(
            session,
            "/student/for-std/adminclass-course-table/get-all-course-data",
            params={"bizTypeId": 2, "semesterId": sid, "adminclassId": adminclass_id},
        )
        data = normalize_adminclass_timetable(body)
        if data["adminclass"].get("id") != adminclass_id:
            raise AcademicError("教务返回的班级与请求不一致")
        return data

    return cached_or_fetch(uid, "adminclass_timetable", f"{sid}:{adminclass_id}", refresh, load)


def cached_exam_events(uid: int) -> list[dict[str, Any]]:
    data = cache_get(uid, "exams", "default")
    return data.get("exams") or [] if data else []
