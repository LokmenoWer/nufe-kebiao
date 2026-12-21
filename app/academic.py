"""教务学习助手：考试、成绩、通知、教室、培养方案与班级课表。

所有上游响应都在本模块内裁剪为白名单字段；缓存按用户加密，避免把学校响应里的
学生关联 ID、教师工号等多余字段直接转发给客户端。
"""
from __future__ import annotations

import ast
import datetime as dt
import html as html_lib
import json
import re
from collections.abc import Callable
from typing import Any
from urllib.parse import urlparse

import requests

from . import course_selection, crypto, db, jwxt, vpn
from .core.errors import AppError

JW_BASE = "https://jwxt.nufe.edu.cn"
MAX_HTML_BYTES = 8 * 1024 * 1024
MAX_JSON_BYTES = 4 * 1024 * 1024
CACHE_KINDS = {
    "exams", "grades", "notices", "program", "lessons", "other_exams", "semester_ranges",
    "textbooks", "student_info", "room_options", "adminclasses", "adminclass_timetable",
}


class AcademicError(AppError):
    default_status = 502

    def __init__(self, message: str, status: int = 502):
        super().__init__(message, status=status)


def _session(uid: int):
    try:
        return course_selection._session(uid)
    except (course_selection.SelectionError, vpn.VpnError) as e:
        raise AcademicError(str(e), e.status) from None


def _request(session, method: str, path: str, *, params=None, payload=None, form=None,
             limit: int = MAX_JSON_BYTES) -> tuple[str, requests.Response]:
    try:
        r = session.request(method, JW_BASE + path, params=params, json=payload, data=form, stream=True, timeout=25)
        jwxt._check(r)
        chunks = bytearray()
        for chunk in r.iter_content(64 * 1024):
            chunks += chunk
            if len(chunks) > limit:
                raise AcademicError("教务返回的数据超过处理上限")
        text = chunks.decode(r.encoding or "utf-8", errors="replace")
        return text, r
    except jwxt.SessionExpired:
        raise
    except AcademicError:
        raise
    except requests.HTTPError as e:
        status = e.response.status_code if e.response is not None else 0
        raise AcademicError(f"教务接口返回 HTTP {status}，请稍后再试") from None
    except (requests.RequestException, UnicodeError):
        raise AcademicError("连接教务系统失败，请稍后再试") from None
    finally:
        if "r" in locals():
            r.close()


def _json(session, path: str, *, params=None, method: str = "GET", payload=None) -> tuple[Any, str]:
    text, response = _request(session, method, path, params=params, payload=payload)
    try:
        return json.loads(text), response.url
    except json.JSONDecodeError:
        raise AcademicError("教务接口返回了无法解析的数据") from None


def _save_person_id(uid: int, url: str) -> int | None:
    match = re.search(r"/(?:info|index|semester-index|search-index)/(\d+)", urlparse(url).path)
    if not match:
        return None
    person_id = int(match.group(1))
    with db.tx() as c:
        c.execute("UPDATE users SET person_id=? WHERE id=?", (person_id, uid))
    return person_id


def person_id(uid: int, session) -> int:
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


def cache_get(uid: int, kind: str, key: str = "default") -> dict | None:
    if kind not in CACHE_KINDS:
        raise ValueError("unknown academic cache kind")
    row = db.connect().execute(
        "SELECT data_json, fetched_at FROM academic_cache WHERE user_id=? AND kind=? AND cache_key=?",
        (uid, kind, key)).fetchone()
    if not row:
        return None
    try:
        value = crypto.decrypt_json(row["data_json"], "academic", uid)
    except (crypto.CryptoError, TypeError, ValueError):
        return None
    if not isinstance(value, dict):
        return None
    value["fetched_at"] = row["fetched_at"]
    return value


def cache_set(uid: int, kind: str, key: str, value: dict) -> dict:
    if kind not in CACHE_KINDS:
        raise ValueError("unknown academic cache kind")
    now = db.now()
    raw = crypto.encrypt_json(value, "academic", uid)
    with db.tx() as c:
        c.execute(
            """INSERT INTO academic_cache(user_id, kind, cache_key, data_json, fetched_at)
               VALUES(?,?,?,?,?) ON CONFLICT(user_id, kind, cache_key) DO UPDATE SET
               data_json=excluded.data_json, fetched_at=excluded.fetched_at""",
            (uid, kind, key, raw, now))
    return {**value, "fetched_at": now, "cached": False}


def _cached_or_fetch(uid: int, kind: str, key: str, refresh: bool,
                     loader: Callable[[], dict]) -> dict:
    old = cache_get(uid, kind, key)
    if old is not None and not refresh:
        return {**old, "cached": True}
    try:
        return cache_set(uid, kind, key, loader())
    except (AcademicError, jwxt.SessionExpired):
        if old is not None:
            return {**old, "cached": True, "stale": True}
        raise


def _clean(value: Any) -> str:
    text = re.sub(r"(?s)<[^>]+>", " ", str(value or ""))
    return re.sub(r"\s+", " ", html_lib.unescape(text)).strip()


def _extract_js_value(text: str, name: str) -> str | None:
    match = re.search(rf"\b(?:var|let|const)\s+{re.escape(name)}\s*=", text)
    if not match:
        return None
    start = match.end()
    while start < len(text) and text[start].isspace():
        start += 1
    if start >= len(text) or text[start] not in "[{":
        return None
    opening = text[start]
    closing = "]" if opening == "[" else "}"
    depth, quote, escaped = 0, None, False
    for i in range(start, len(text)):
        ch = text[i]
        if quote:
            if escaped:
                escaped = False
            elif ch == "\\":
                escaped = True
            elif ch == quote:
                quote = None
            continue
        if ch in "'\"":
            quote = ch
        elif ch == opening:
            depth += 1
        elif ch == closing:
            depth -= 1
            if depth == 0:
                return text[start:i + 1]
    return None


def _js_literal(raw: str) -> Any:
    """解析教务页面使用的 JS 对象字面量；字符串外的 null/true/false 转为 Python 原子值。"""
    result = []
    segment, quote, escaped = [], None, False

    def flush():
        if segment:
            value = "".join(segment)
            value = re.sub(r"\bnull\b", "None", value)
            value = re.sub(r"\btrue\b", "True", value, flags=re.I)
            value = re.sub(r"\bfalse\b", "False", value, flags=re.I)
            value = re.sub(r"\bundefined\b", "None", value)
            result.append(value)
            segment.clear()

    for ch in raw:
        if quote:
            result.append(ch)
            if escaped:
                escaped = False
            elif ch == "\\":
                escaped = True
            elif ch == quote:
                quote = None
            continue
        if ch in "'\"":
            flush()
            quote = ch
            result.append(ch)
        else:
            segment.append(ch)
    flush()
    try:
        return ast.literal_eval("".join(result))
    except (SyntaxError, ValueError, TypeError, MemoryError, RecursionError):
        raise AcademicError("教务页面内嵌数据格式已变化") from None


def _js_value(text: str, name: str, expected: type) -> Any:
    raw = _extract_js_value(text, name)
    if raw is None:
        return expected()
    value = _js_literal(raw)
    return value if isinstance(value, expected) else expected()


def _iso_time(date: str, time: str) -> str | None:
    try:
        value = dt.datetime.strptime(f"{date} {time}", "%Y-%m-%d %H:%M")
        return value.replace(tzinfo=dt.timezone(dt.timedelta(hours=8))).isoformat()
    except (TypeError, ValueError):
        return None


def parse_exams(html: str) -> dict:
    exams = []
    for attrs, row in re.findall(r"<tr\b([^>]*)>(.*?)</tr>", html, re.S):
        if "data-finished" not in attrs:
            continue
        cells = re.findall(r"<td\b[^>]*>(.*?)</td>", row, re.S)
        if len(cells) != 3:
            continue
        time_match = re.search(r"class=.time[^>]*>(.*?)</div>", cells[0], re.S)
        time_text = _clean(time_match.group(1)) if time_match else ""
        parts = re.fullmatch(r"(\d{4}-\d{2}-\d{2}) (\d{2}:\d{2})~(\d{2}:\d{2})", time_text)
        places = [_clean(x) for x in re.findall(r"<span[^>]*>(.*?)</span>", cells[0], re.S)]
        course_match = re.search(r"<span[^>]*font-weight:\s*bold[^>]*>(.*?)</span>", cells[1], re.S)
        type_match = re.search(r"class=.[^>]*tag-span[^>]*>(.*?)</span>", cells[1], re.S)
        exams.append({
            "time": time_text,
            "date": parts.group(1) if parts else "",
            "start_at": _iso_time(parts.group(1), parts.group(2)) if parts else None,
            "end_at": _iso_time(parts.group(1), parts.group(3)) if parts else None,
            "campus": places[0] if places else "",
            "building": places[1] if len(places) > 1 else "",
            "room": places[2] if len(places) > 2 else "",
            "course": _clean(course_match.group(1)) if course_match else "",
            "type": _clean(type_match.group(1)) if type_match else "",
            "finished": 'data-finished="true"' in attrs,
            "status": _clean(cells[2]),
        })
    seat_enabled = bool(re.search(r"\bisDisplaySeatNo\s*=\s*true", html))
    seat_records = []
    for item in _js_value(html, "studentExamList", list):
        if not isinstance(item, dict):
            continue
        seat_map = item.get("seatMap") if isinstance(item.get("seatMap"), dict) else {}
        seat_records.append({
            "exam_id": item.get("id") if isinstance(item.get("id"), int) else None,
            "seat_no": item.get("seatNo") if isinstance(item.get("seatNo"), str | int) else None,
            "seat_map": {"rows": seat_map.get("rows"), "columns": seat_map.get("columns")}
            if seat_map else None,
        })
    if seat_enabled and len(seat_records) == len(exams):
        for exam, seat in zip(exams, seat_records, strict=True):
            exam.update(seat)
    upcoming = [e for e in exams if not e["finished"] and e.get("start_at")]
    upcoming.sort(key=lambda e: e["start_at"])
    return {"exams": exams, "count": len(exams), "upcoming_count": len(upcoming),
            "next_exam": upcoming[0] if upcoming else None,
            "seat_display_enabled": seat_enabled, "seat_records": seat_records}


def _date_only(value: Any) -> str | None:
    try:
        return dt.date.fromisoformat(str(value or "")[:10]).isoformat()
    except ValueError:
        return None


def semester_ranges(uid: int, session) -> list[dict]:
    """读取学期起止日期；有效范围永久缓存，新增学期时只补取缺少的范围。"""
    row = db.connect().execute("SELECT semesters_json FROM users WHERE id=?", (uid,)).fetchone()
    try:
        semesters = json.loads(row["semesters_json"] if row else "[]")
    except (TypeError, json.JSONDecodeError):
        semesters = []
    if not isinstance(semesters, list):
        return []
    cached = cache_get(uid, "semester_ranges", "default") or {}
    known = {x["semester_id"]: x for x in cached.get("semesters") or [] if isinstance(x, dict)}
    ranges = []
    changed = False
    for raw in semesters:
        if not isinstance(raw, dict) or not isinstance(raw.get("id"), int) or isinstance(raw.get("id"), bool):
            continue
        sid = raw["id"]
        if sid in known:
            ranges.append(known[sid])
            continue
        try:
            detail, _ = _json(session, f"/student/ws/semester/get/{sid}")
        except AcademicError:
            continue  # 单个学期缺少校历不影响考试列表及其余学期分组
        if not isinstance(detail, dict):
            continue
        start = next((_date_only(detail.get(key)) for key in ("startDate", "beginDate", "startOn", "start")
                      if _date_only(detail.get(key))), None)
        end = next((_date_only(detail.get(key)) for key in ("endDate", "endOn", "end")
                    if _date_only(detail.get(key))), None)
        if not start or not end or end < start:
            continue
        ranges.append({"semester_id": sid, "semester_name": str(raw.get("name") or sid),
                       "start_date": start, "end_date": end})
        changed = True
    if changed:
        cache_set(uid, "semester_ranges", "default", {"semesters": ranges})
    return ranges


def group_exams(exams: list[dict], ranges: list[dict]) -> dict:
    """按考试日期所属学期分组，边界日期计入学期；范围外记录单独保留。"""
    ordered = sorted(ranges, key=lambda x: (x["start_date"], x["semester_id"]), reverse=True)
    groups = [{**semester, "exams": []} for semester in ordered]
    ungrouped = []
    for exam in exams:
        date = _date_only(exam.get("date") or exam.get("start_at"))
        group = next((x for x in groups if date and x["start_date"] <= date <= x["end_date"]), None)
        (group["exams"] if group else ungrouped).append(exam)
    return {"semester_groups": [x for x in groups if x["exams"]], "ungrouped_exams": ungrouped}


def exams(uid: int, refresh: bool = False) -> dict:
    before = cache_get(uid, "exams", "default")

    def load():
        session = _session(uid)
        html, response = _request(session, "GET", "/student/for-std/exam-arrange", limit=MAX_HTML_BYTES)
        _save_person_id(uid, response.url)
        data = parse_exams(html)
        return {**data, **group_exams(data["exams"], semester_ranges(uid, session))}
    result = _cached_or_fetch(uid, "exams", "default", refresh, load)
    if before and not result.get("cached"):
        def keyed(items):
            return {str(x.get("exam_id") or f"{x.get('course')}|{x.get('time')}|{x.get('type')}"):
                    f"{x.get('course')} · {x.get('time')} · {x.get('room') or '地点待定'}"
                    for x in items if isinstance(x, dict)}
        old, new = keyed(before.get("exams") or []), keyed(result.get("exams") or [])
        added = [value for key, value in new.items() if key not in old or old[key] != value]
        removed = [value for key, value in old.items() if key not in new or new[key] != value]
        if added or removed:
            from . import notify
            notify.exams_changed(uid, added, removed)
    return result


def _number(value: Any) -> float | int | None:
    if isinstance(value, bool):
        return None
    if isinstance(value, int | float):
        return value
    try:
        number = float(str(value))
        return int(number) if number.is_integer() else number
    except (TypeError, ValueError):
        return None


def normalize_grades(body: Any) -> dict:
    if not isinstance(body, dict):
        raise AcademicError("成绩接口格式异常")
    grouped = body.get("semesterId2studentGrades")
    if not isinstance(grouped, dict):
        raise AcademicError("成绩接口缺少成绩列表")
    items = []
    for group in grouped.values():
        if not isinstance(group, list):
            continue
        for raw in group:
            if not isinstance(raw, dict):
                continue
            detail = str(raw.get("gradeDetail") or "")
            lesson_match = re.search(r"data-lessonId=(?:\"|')?(\d+)", detail)
            type_match = re.search(r"data-typeid=(?:\"|')?(\d+)", detail, re.I)
            items.append({
                "id": raw.get("id"), "semester_id": raw.get("semesterId"),
                "semester_name": raw.get("semesterName"), "course_code": raw.get("courseCode"),
                "course_name": raw.get("courseName"), "course_name_en": raw.get("courseNameEn"),
                "lesson_code": raw.get("lessonCode"), "lesson_name": raw.get("lessonName"),
                "credits": _number(raw.get("credits")), "course_type": raw.get("courseType"),
                "course_property": raw.get("courseProperty"), "grade": raw.get("gaGrade"),
                "grade_point": _number(raw.get("gp")), "passed": bool(raw.get("passed")),
                "published": bool(raw.get("published")), "compulsory": bool(raw.get("compulsory")),
                "minor_course_code": raw.get("minorCourseCode"), "minor_course_name": raw.get("minorCourseName"),
                "process_available": "data-process=\"true\"" in detail or "data-process='true'" in detail,
                "process_lesson_id": int(lesson_match.group(1)) if lesson_match else None,
                "process_grade_type_id": int(type_match.group(1)) if type_match else None,
            })
    published = [x for x in items if x["published"]]
    credited = [x for x in published if isinstance(x["credits"], int | float)]
    passed = [x for x in credited if x["passed"]]
    gp_rows = [x for x in credited if isinstance(x["grade_point"], int | float) and x["credits"]]
    total_credits = sum(float(x["credits"]) for x in credited)
    weighted_gp = (sum(float(x["grade_point"]) * float(x["credits"]) for x in gp_rows) /
                   sum(float(x["credits"]) for x in gp_rows)) if gp_rows else None
    return {"grades": items, "count": len(items), "stats": {
        "published": len(published), "total_credits": round(total_credits, 2),
        "passed_credits": round(sum(float(x["credits"]) for x in passed), 2),
        "passed_count": len(passed), "failed_count": len([x for x in published if not x["passed"]]),
        "weighted_grade_point": round(weighted_gp, 3) if weighted_gp is not None else None,
        "calculation_note": "学分加权绩点由本站按已发布记录计算，学校最终口径以教务为准",
    }}


def grades(uid: int, semester_id: int | None = None, refresh: bool = False) -> dict:
    sid = semester_id or current_semester(uid)
    if sid < 1:
        raise AcademicError("学期参数不正确", 422)
    before = cache_get(uid, "grades", str(sid))

    def load():
        session = _session(uid)
        pid = person_id(uid, session)
        body, _ = _json(session, f"/student/for-std/grade/sheet/info/{pid}", params={"semester": sid})
        return {"semester_id": sid, **normalize_grades(body)}
    result = _cached_or_fetch(uid, "grades", str(sid), refresh, load)
    if before and not result.get("cached"):
        old = {x.get("id"): (x.get("grade"), x.get("grade_point")) for x in before.get("grades") or [] if x.get("published")}
        changed = [f"{x.get('course_name')}：{x.get('grade')}" for x in result.get("grades") or []
                   if x.get("published") and (x.get("id") not in old or old[x.get("id")] != (x.get("grade"), x.get("grade_point")))]
        if changed:
            from . import notify
            semester_name = next((x.get("semester_name") for x in result.get("grades") or []
                                  if x.get("semester_name")), str(sid))
            notify.grades_published(uid, semester_name, changed)
    return result


def grade_trend(uid: int, refresh: bool = False) -> dict:
    sid = current_semester(uid)
    row = db.connect().execute("SELECT semesters_json FROM users WHERE id=?", (uid,)).fetchone()
    try:
        semesters = json.loads(row["semesters_json"] if row else "[]")
    except (TypeError, json.JSONDecodeError):
        semesters = []
    ids = [int(x["id"]) for x in semesters if isinstance(x, dict) and isinstance(x.get("id"), int)
           and 0 < x["id"] <= sid]
    if sid not in ids:
        ids.append(sid)
    points = []
    for semester in sorted(set(ids), reverse=True)[:12]:
        cached = cache_get(uid, "grades", str(semester))
        if cached is None and not refresh and points:
            continue
        data = grades(uid, semester, refresh=refresh)
        points.append({"semester_id": semester, "semester_name": (data["grades"][0]["semester_name"]
                       if data.get("grades") else str(semester)), **data["stats"]})
    points.sort(key=lambda x: x["semester_id"])
    return {"trend": points, "cached": not refresh}


def process_grade(uid: int, lesson_id: int, grade_type_id: int) -> dict:
    if lesson_id < 1 or grade_type_id < 1:
        raise AcademicError("成绩明细参数不正确", 422)
    session = _session(uid)
    body, _ = _json(session, "/student/for-std/grade/sheet/get-process-grade",
                    params={"lessonId": lesson_id, "gradeTypeId": grade_type_id})
    if not isinstance(body, dict):
        raise AcademicError("过程性成绩格式异常")
    titles = str(body.get("title") or "").split(",") if body.get("title") else []
    rows = [str(row).split(",") for row in body.get("grades") or [] if isinstance(row, str)]
    return {"lesson": body.get("codeAndAdminClass"), "titles": titles, "rows": rows}


def notices(uid: int, refresh: bool = False) -> dict:
    before = cache_get(uid, "notices", "default")

    def load():
        session = _session(uid)
        notice_body, _ = _json(session, "/student/my-notification/get-notices")
        alert_body, _ = _json(session, "/student/ws/notification/get-alert-notifications")
        items = []
        if isinstance(notice_body, dict):
            for raw in notice_body.get("notices") or []:
                if not isinstance(raw, dict):
                    continue
                items.append({"id": raw.get("id"), "kind": "notice", "title": str(raw.get("title") or ""),
                              "content": _clean(raw.get("content")), "send_time": raw.get("sendDateTime"),
                              "read": bool(raw.get("read")), "archived": bool(raw.get("archived")),
                              "force_confirm": bool(raw.get("forceConfirm"))})
        alerts = []
        if isinstance(alert_body, dict):
            for raw in alert_body.get("alertNotifications") or []:
                if not isinstance(raw, dict):
                    continue
                alerts.append({"id": raw.get("id"), "kind": "notification", "title": str(raw.get("item") or "消息提醒"),
                               "content": str(raw.get("content") or ""), "info_url": raw.get("infoUrl"),
                               "send_time": raw.get("createDateTime"), "read": False})
        counts = notice_body.get("noticeCount") if isinstance(notice_body, dict) else {}
        return {"notices": items + alerts, "unread": sum(not x["read"] for x in items + alerts),
                "counts": counts if isinstance(counts, dict) else {}}
    result = _cached_or_fetch(uid, "notices", "default", refresh, load)
    if before and not result.get("cached"):
        old = {(x.get("kind"), x.get("id")) for x in before.get("notices") or []}
        titles = [x.get("title") or "新通知" for x in result.get("notices") or []
                  if (x.get("kind"), x.get("id")) not in old]
        if titles:
            from . import notify
            notify.notices_published(uid, titles)
    return result


def mark_notice_read(uid: int, notice_id: int) -> dict:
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


def room_options(uid: int, refresh: bool = False) -> dict:
    def load():
        session = _session(uid)
        html, _ = _request(session, "GET", "/student/for-std/room-free", limit=MAX_HTML_BYTES)
        campuses = [{"id": x.get("value"), "name": x.get("text")} for x in _js_value(html, "_campusList", list)
                    if isinstance(x, dict)]
        types = [{"id": x.get("value"), "name": x.get("text")} for x in _js_value(html, "_roomTypeList", list)
                 if isinstance(x, dict)]
        units = [{"value": x.get("value"), "name": x.get("name"), "time": x.get("time")}
                 for x in _js_value(html, "_units", list) if isinstance(x, dict)]
        if not campuses or not units:
            raise AcademicError("空闲教室页面结构已变化")
        return {"campuses": campuses, "room_types": types, "units": units}
    return _cached_or_fetch(uid, "room_options", "default", refresh, load)


def free_rooms(uid: int, query: dict) -> dict:
    date = str(query.get("date") or dt.datetime.now(dt.timezone(dt.timedelta(hours=8))).date().isoformat())
    if not re.fullmatch(r"\d{4}-\d{2}-\d{2}", date):
        raise AcademicError("日期格式不正确", 422)
    try:
        dt.date.fromisoformat(date)
    except ValueError:
        raise AcademicError("日期不正确", 422) from None
    units = query.get("units") or []
    weeks = query.get("weeks") or []
    weekdays = query.get("weekdays") or []
    start_time = str(query.get("start_time") or "")
    end_time = str(query.get("end_time") or "")
    by_week = bool(weeks)
    by_time = bool(start_time or end_time)
    try:
        units = sorted({int(x) for x in units})
        weeks = sorted({int(x) for x in weeks})
        weekdays = sorted({int(x) for x in weekdays})
    except (TypeError, ValueError):
        raise AcademicError("时间筛选格式不正确", 422) from None
    if not by_time and not units:
        raise AcademicError("按日期或周次查询时请同时选择节次", 422)
    if any(x < 1 or x > 12 for x in units) or any(x < 1 or x > 60 for x in weeks) or any(x < 1 or x > 7 for x in weekdays):
        raise AcademicError("时间筛选超出范围", 422)
    if by_week and not weekdays:
        raise AcademicError("按周查询时请同时选择星期", 422)
    if by_time and (not re.fullmatch(r"\d{2}:\d{2}", start_time) or not re.fullmatch(r"\d{2}:\d{2}", end_time)):
        raise AcademicError("起止时间格式不正确", 422)
    if by_time and dt.datetime.strptime(end_time, "%H:%M") <= dt.datetime.strptime(start_time, "%H:%M"):
        raise AcademicError("结束时间应晚于开始时间", 422)
    campus = int(query.get("campus_id") or 2)
    capacity = query.get("min_seats")
    try:
        capacity = int(capacity) if capacity not in (None, "") else ""
    except (TypeError, ValueError):
        raise AcademicError("座位数格式不正确", 422) from None
    segment = {"startDateTime": date, "endDateTime": date, "startTime": "", "endTime": "",
               "units": [str(x) for x in units]}
    if by_week:
        segment.pop("startDateTime")
        segment.pop("endDateTime")
        segment["weeks"] = [str(x) for x in weeks]
        segment["weekdays"] = weekdays
    if by_time:
        segment["units"] = []
        segment["startTime"] = start_time
        segment["endTime"] = end_time
    payload = {"buildingId": "", "campusId": campus, "roomId": "", "dateTimeSegmentCmd": segment,
               "seatsForLessonGte": capacity, "hasDataPermission": False}
    if query.get("room_type") not in (None, ""):
        payload["roomType"] = int(query["room_type"])
    session = _session(uid)
    body, _ = _json(session, "/student/ws/room-borrow/free-list", method="POST", payload=payload)
    if not isinstance(body, dict) or not isinstance(body.get("roomList"), list):
        raise AcademicError("空闲教室接口格式异常")
    rooms = []
    for raw in body["roomList"]:
        if not isinstance(raw, dict):
            continue
        building = raw.get("building") if isinstance(raw.get("building"), dict) else {}
        campus_obj = building.get("campus") if isinstance(building.get("campus"), dict) else {}
        room_type = raw.get("roomType") if isinstance(raw.get("roomType"), dict) else {}
        rooms.append({"id": raw.get("id"), "name": raw.get("nameZh"), "campus": campus_obj.get("nameZh"),
                      "building": building.get("nameZh"), "floor": raw.get("floor"),
                      "seats": raw.get("seatsForLesson"), "type": room_type.get("nameZh"),
                      "remark": raw.get("remark")})
    rooms.sort(key=lambda x: (str(x["building"] or ""), str(x["name"] or "")))
    return {"rooms": rooms, "count": len(rooms), "query": {"date": date, "units": units, "weeks": weeks,
            "weekdays": weekdays, "start_time": start_time, "end_time": end_time, "campus_id": campus}}


def _result_name(value: Any) -> str:
    return str(value.get("$name") or "") if isinstance(value, dict) else str(value or "")


def _program_course(raw: dict) -> dict:
    return {"code": raw.get("code"), "name": raw.get("nameZh"), "credits": _number(raw.get("credits")),
            "grade": raw.get("gradeStr"), "grade_point": _number(raw.get("gp")),
            "compulsory": bool(raw.get("compulsory")), "term": raw.get("termsContent"),
            "result": _result_name(raw.get("resultType")), "system_result": _result_name(raw.get("systemResultType")),
            "final_result": _result_name(raw.get("finalResultType")),
            "substitutes": [{"code": x.get("code"), "name": x.get("nameZh"), "credits": _number(x.get("credits"))}
                            for x in raw.get("substituteCourses") or [] if isinstance(x, dict)]}


def _incomplete_module(raw: dict) -> dict:
    return {"name": raw.get("nameZh"), "failed_credits": _number(raw.get("failedCredits")),
            "courses": [{"code": x.get("code"), "name": x.get("nameZh"), "credits": _number(x.get("credits"))}
                        for x in raw.get("courseList") or [] if isinstance(x, dict)],
            "children": [_incomplete_module(x) for x in raw.get("childrenModuleList") or [] if isinstance(x, dict)]}


def normalize_program(model: dict) -> dict:
    summary_raw = model.get("completionSummary") if isinstance(model.get("completionSummary"), dict) else {}
    summary = {key: _number(summary_raw.get(key)) for key in (
        "passedCredits", "failedCredits", "inCredits", "takingCredits", "recognizedCredits", "skipCredits",
        "failedSubModuleNum", "passedSubModuleNum", "skipSubModuleNum")}
    modules = []
    for raw in model.get("moduleList") or []:
        if not isinstance(raw, dict):
            continue
        modules.append({"name": raw.get("nameZh"), "courses": [_program_course(x) for x in raw.get("allCourseList") or []
                        if isinstance(x, dict)]})
    # 学校可能把 completionSummary 的在读学分留成 0，但课程明细已明确标为 TAKING。
    # 优先采用学校给出的非零汇总；为零时按明细重算，避免把正在修读的课程显示成 0。
    taking = [course for module in modules for course in module["courses"]
              if (course["final_result"] or course["result"] or course["system_result"]) == "TAKING"]
    calculated = sum(course["credits"] or 0 for course in taking)
    reported = next((summary[key] for key in ("inCredits", "takingCredits")
                     if isinstance(summary.get(key), int | float) and summary[key] > 0), None)
    summary["inCredits"] = reported if reported is not None else calculated if taking else summary.get("inCredits")
    summary["inProgressCount"] = len(taking)
    incomplete = model.get("incompletePreviewModule")
    return {"summary": summary, "modules": modules,
            "incomplete": _incomplete_module(incomplete) if isinstance(incomplete, dict) else None,
            "note": "完成状态沿用学校系统检查结果，最终毕业审核结论以教务为准"}


def program_completion(uid: int, refresh: bool = False) -> dict:
    def load():
        session = _session(uid)
        html, response = _request(session, "GET", "/student/for-std/program-completion-preview", limit=MAX_HTML_BYTES)
        _save_person_id(uid, response.url)
        raw = _extract_js_value(html, "model")
        if raw is None:
            raise AcademicError("培养方案页面结构已变化")
        model = _js_literal(raw)
        if not isinstance(model, dict):
            raise AcademicError("培养方案数据格式异常")
        return normalize_program(model)
    return _cached_or_fetch(uid, "program", "default", refresh, load)


def normalize_lessons(body: Any) -> list[dict]:
    rows = body.get("data") if isinstance(body, dict) else None
    if not isinstance(rows, list):
        raise AcademicError("开课查询接口格式异常")
    result = []
    for raw in rows:
        if not isinstance(raw, dict):
            continue
        course = raw.get("course") if isinstance(raw.get("course"), dict) else {}
        schedule = raw.get("scheduleText") if isinstance(raw.get("scheduleText"), dict) else {}
        text = schedule.get("dateTimePlacePersonText") if isinstance(schedule.get("dateTimePlacePersonText"), dict) else {}
        teachers = []
        for assignment in raw.get("teacherAssignmentList") or []:
            if not isinstance(assignment, dict):
                continue
            person = assignment.get("person") if isinstance(assignment.get("person"), dict) else {}
            if person.get("nameZh"):
                teachers.append(person["nameZh"])
        period = raw.get("requiredPeriodInfo") if isinstance(raw.get("requiredPeriodInfo"), dict) else {}
        result.append({"id": raw.get("id"), "code": raw.get("code"), "name": raw.get("nameZh"),
                       "course_id": course.get("id"), "course_code": course.get("code"),
                       "course_name": course.get("nameZh"), "credits": _number(course.get("credits")),
                       "department": (raw.get("openDepartment") or {}).get("nameZh") if isinstance(raw.get("openDepartment"), dict) else None,
                       "course_type": (raw.get("courseType") or {}).get("nameZh") if isinstance(raw.get("courseType"), dict) else None,
                       "course_property": (raw.get("courseProperty") or {}).get("nameZh") if isinstance(raw.get("courseProperty"), dict) else None,
                       "schedule": text.get("textZh"), "teachers": teachers,
                       "limit_count": raw.get("limitCount"), "selected_count": raw.get("stdCount"),
                       "remaining": raw.get("limitCount") - raw.get("stdCount")
                       if isinstance(raw.get("limitCount"), int) and isinstance(raw.get("stdCount"), int) else None,
                       "exam_mode": (raw.get("examMode") or {}).get("nameZh") if isinstance(raw.get("examMode"), dict) else None,
                       "periods": {k: period.get(k) for k in ("total", "weeks", "theory", "experiment", "practice", "periodsPerWeek")}})
    return result


def lesson_filter_metadata(uid: int) -> dict:
    """读取学校查询表单的公开字段元数据，供课程筛选兼容学校字段调整。"""
    from bs4 import BeautifulSoup
    session = _session(uid)
    html, _ = _request(session, "GET", "/student/for-std/lesson-search", limit=MAX_HTML_BYTES)
    soup = BeautifulSoup(html, "html.parser")
    fields = []
    for element in soup.select("form input[name], form select[name], form textarea[name]"):
        fields.append({"name": element.get("name"), "id": element.get("id"),
                       "placeholder": element.get("placeholder"), "type": element.name})
    teacher_context = ""
    match = re.search(r"/ws/teacher/query-by-term", html)
    if match:
        teacher_context = html[max(0, match.start() - 900):match.end() + 1200]
    return {"fields": fields, "teacher_query": teacher_context}


def lesson_search(uid: int, semester_id: int | None = None, query: str = "", refresh: bool = False,
                  available_only: bool = False, no_conflict: bool = False) -> dict:
    sid = semester_id or current_semester(uid)
    query = query.strip()[:80]
    key = f"{sid}:{query.casefold()}" if query else str(sid)

    def load():
        session = _session(uid)
        pid = person_id(uid, session)
        path = f"/student/for-std/lesson-search/semester/{sid}/search/{pid}"
        filters = [{}]
        if query:
            filters = [{"courseNameZhLike": query}, {"courseCodeLike": query}, {"codeLike": query}]
            teachers, _ = _json(session, "/student/ws/teacher/query-by-term",
                                params={"term": query, "teaching": "true", "zaiZhi": "true"})
            if isinstance(teachers, list):
                filters += [{"teacherAssoc": x["id"]} for x in teachers[:5]
                            if isinstance(x, dict) and isinstance(x.get("id"), int)]
        merged = {}
        for filter_value in filters:
            body, _ = _json(session, path, params={**filter_value, "queryPage__": "1,100"})
            for lesson in normalize_lessons(body):
                if lesson.get("id") is not None:
                    merged[lesson["id"]] = lesson
        return {"semester_id": sid, "lessons": list(merged.values())}
    data = _cached_or_fetch(uid, "lessons", key, refresh, load)
    from . import service
    current = service.timetable_view(uid, sid)
    own = current.get("activities") or [] if current else []
    items = []
    for lesson in data["lessons"]:
        proposed = schedule_activities(lesson.get("schedule") or "", lesson.get("course_name") or "", lesson.get("id"))
        conflicts = set()
        for candidate in proposed:
            for existing in own:
                if candidate["weekday"] != existing.get("weekday"):
                    continue
                if not set(candidate["weekIndexes"]) & set(existing.get("weekIndexes") or []):
                    continue
                if candidate["startUnit"] <= (existing.get("endUnit") or 0) and candidate["endUnit"] >= (existing.get("startUnit") or 0):
                    conflicts.add(str(existing.get("courseName") or "已有课程"))
        lesson = {**lesson, "has_conflict": bool(conflicts), "conflicts": sorted(conflicts)}
        items.append(lesson)
    if query:
        lowered = query.casefold()
        items = [x for x in items if lowered in " ".join(str(v or "") for v in (
            x["course_name"], x["course_code"], x["code"], x["name"], x["department"], *x["teachers"])).casefold()]
    if available_only:
        items = [x for x in items if x.get("remaining") is None or x["remaining"] > 0]
    if no_conflict:
        items = [x for x in items if not x["has_conflict"]]
    return {**data, "lessons": items, "query": query, "count": len(items),
            "available_only": available_only, "no_conflict": no_conflict}


def _tables(html: str) -> list[dict]:
    output = []
    for table in re.findall(r"(?s)<table\b[^>]*>.*?</table>", html):
        rows = []
        for row in re.findall(r"(?s)<tr\b[^>]*>(.*?)</tr>", table):
            cells = [_clean(x) for x in re.findall(r"(?s)<t[dh]\b[^>]*>(.*?)</t[dh]>", row)]
            if cells:
                rows.append(cells)
        if rows:
            output.append({"headers": rows[0], "rows": rows[1:]})
    return output


def parse_other_exams(html: str) -> dict:
    result = {"signups": [], "arrangements": [], "scores": []}
    for table in _tables(html):
        headers = table["headers"]
        joined = "|".join(headers)
        if "证书编号" in joined:
            kind, keys = "scores", ["semester", "subject", "score", "passed", "certificate_no"]
        elif "准考证号" in joined:
            kind, keys = "arrangements", ["semester", "subject", "exam_time", "place", "admission_no"]
        elif "考试费用" in joined or "金额" in joined:
            kind, keys = "signups", ["semester", "subject", "exam_time", "fee", "fee_type", "amount"]
        else:
            continue
        for row in table["rows"]:
            result[kind].append({key: row[i] if i < len(row) else "" for i, key in enumerate(keys)})
    return result


def other_exams(uid: int, refresh: bool = False) -> dict:
    def load():
        session = _session(uid)
        html, response = _request(session, "GET", "/student/for-std/other-exam-signup", limit=MAX_HTML_BYTES)
        _save_person_id(uid, response.url)
        return parse_other_exams(html)
    return _cached_or_fetch(uid, "other_exams", "default", refresh, load)


def textbooks(uid: int, semester_id: int | None = None, refresh: bool = False) -> dict:
    sid = semester_id or current_semester(uid)

    def load():
        session = _session(uid)
        pid = person_id(uid, session)
        body, _ = _json(session, "/student/for-std/my-textbook/search",
                        params={"semesterAssoc": sid, "studentId": pid})
        groups = body.get("data") if isinstance(body, dict) else None
        if not isinstance(groups, list):
            raise AcademicError("教材接口格式异常")
        items = []
        for group in groups:
            if not isinstance(group, dict):
                continue
            semester = group.get("semester") if isinstance(group.get("semester"), dict) else {}
            for raw in group.get("studentTextbooks") or []:
                if not isinstance(raw, dict):
                    continue
                book = raw.get("textbook") if isinstance(raw.get("textbook"), dict) else {}
                kind = book.get("textbookType") if isinstance(book.get("textbookType"), dict) else {}
                items.append({"semester": semester.get("nameZh"), "name": book.get("nameZh"),
                              "author": book.get("author"), "isbn": book.get("isbn"),
                              "publisher": book.get("publishingHouse"), "edition": book.get("edition"),
                              "published": book.get("dates"), "type": kind.get("nameZh"),
                              "order_type": raw.get("orderType"), "count": raw.get("count"),
                              "received_count": raw.get("receiveCount")})
        return {"semester_id": sid, "textbooks": items, "count": len(items)}
    return _cached_or_fetch(uid, "textbooks", str(sid), refresh, load)


def student_info(uid: int, refresh: bool = False) -> dict:
    def load():
        session = _session(uid)
        html, response = _request(session, "GET", "/student/for-std/student-info", limit=MAX_HTML_BYTES)
        _save_person_id(uid, response.url)
        avatar = re.search(r"(/student/(?:picture/common|bizType/\d+/students/manager)/avatar/[^\"'\s?]+)", html)
        fields = {}
        allowed = {"姓名", "学号", "年级", "学历层次", "学生类别", "专业院系", "专业", "专业方向", "行政班"}
        for table in _tables(html):
            for row in [table["headers"], *table["rows"]]:
                for i in range(0, len(row) - 1, 2):
                    key = row[i].rstrip("：:")
                    if key in allowed:
                        fields[key] = row[i + 1]
        return {"fields": fields, "has_avatar": bool(avatar)}
    return _cached_or_fetch(uid, "student_info", "default", refresh, load)


def student_avatar(uid: int) -> tuple[bytes, str]:
    info = student_info(uid)
    if not info.get("has_avatar"):
        raise AcademicError("学校暂未提供头像", 404)
    session = _session(uid)
    html, _ = _request(session, "GET", "/student/for-std/student-info", limit=MAX_HTML_BYTES)
    match = re.search(r"(/student/(?:picture/common|bizType/\d+/students/manager)/avatar/[^\"'\s?]+)", html)
    if not match:
        raise AcademicError("学校暂未提供头像", 404)
    try:
        response = session.get(JW_BASE + match.group(1), timeout=20)
        jwxt._check(response)
        content = response.content
        if len(content) > 2 * 1024 * 1024:
            raise AcademicError("学校头像格式不正确")
        if content.startswith(b"\x89PNG\r\n\x1a\n"):
            media_type = "image/png"
        elif content.startswith(b"\xff\xd8\xff"):
            media_type = "image/jpeg"
        elif content.startswith((b"GIF87a", b"GIF89a")):
            media_type = "image/gif"
        elif content.startswith(b"RIFF") and content[8:12] == b"WEBP":
            media_type = "image/webp"
        elif content.startswith(b"BM"):
            media_type = "image/bmp"
        else:
            raise AcademicError("学校头像格式不正确")
        return content, media_type
    except requests.RequestException:
        raise AcademicError("读取学校头像失败") from None
    finally:
        if "response" in locals():
            response.close()


def adminclasses(uid: int, grade: str = "", refresh: bool = False) -> dict:
    grade = grade.strip()
    if grade and not re.fullmatch(r"\d{4}", grade):
        raise AcademicError("年级格式不正确", 422)
    key = grade or "all"

    def load():
        session = _session(uid)
        params = [("enabled", "true"), ("bizTypeId", "2")]
        if grade:
            params.append(("grades[]", grade))
        body, _ = _json(session, "/student/ws/adminclass/search-adminclass", params=params)
        if not isinstance(body, list):
            raise AcademicError("行政班接口格式异常")
        items = [{"id": x.get("id"), "name": x.get("nameZh"), "code": x.get("code"),
                  "grade": x.get("grade"), "student_count": x.get("stdCount"),
                  "plan_count": x.get("planCount")} for x in body if isinstance(x, dict)]
        items.sort(key=lambda x: (str(x["grade"] or ""), str(x["name"] or "")), reverse=True)
        return {"adminclasses": items, "count": len(items), "grade": grade}
    return _cached_or_fetch(uid, "adminclasses", key, refresh, load)


_WEEKDAYS = {"一": 1, "二": 2, "三": 3, "四": 4, "五": 5, "六": 6, "日": 7, "天": 7}
_UNIT_TIMES = {
    1: ("08:20", "09:05"), 2: ("09:15", "10:00"), 3: ("10:15", "11:00"),
    4: ("11:10", "11:55"), 5: ("13:00", "13:45"), 6: ("13:55", "14:40"),
    7: ("14:55", "15:40"), 8: ("15:50", "16:35"), 9: ("16:45", "17:30"),
    10: ("18:30", "19:15"), 11: ("19:25", "20:10"), 12: ("20:20", "21:05"),
}


def week_indexes(expression: str) -> list[int]:
    weeks = set()
    for part in re.split(r"[,，]", expression):
        part = part.strip()
        parity = 1 if "单" in part else 2 if "双" in part else 0
        match = re.fullmatch(r"(\d+)(?:~(\d+))?(?:\([^)]*\))?", part)
        if not match:
            continue
        start = int(match.group(1))
        end = int(match.group(2) or start)
        if not (1 <= start <= end <= 60):
            continue
        for week in range(start, end + 1):
            if not parity or (week % 2 == 1 if parity == 1 else week % 2 == 0):
                weeks.add(week)
    return sorted(weeks)


def schedule_activities(text: str, course_name: str, lesson_id: Any = None) -> list[dict]:
    activities = []
    for segment in re.split(r"[;；]\s*|\r?\n", text or ""):
        segment = segment.strip()
        match = re.search(r"([^ ]+?)周\s+星期([一二三四五六日天])\s+(\d+)~(\d+)节(?:\s+(.*))?$", segment)
        if not match:
            continue
        weeks_text, day_text, start, end, tail = match.groups()
        tail_parts = (tail or "").split()
        teachers = tail_parts[-1] if tail_parts else ""
        place = tail_parts[:-1]
        campus = next((x for x in place if x.endswith("校区")), "")
        room = next((x for x in reversed(place) if not x.endswith("校区")), "")
        start_unit, end_unit = int(start), int(end)
        activities.append({"lesson_id": lesson_id, "courseName": course_name,
                           "teachers": [teachers] if teachers else [], "weekday": _WEEKDAYS[day_text],
                           "startUnit": start_unit, "endUnit": end_unit, "weeksStr": weeks_text,
                           "weekIndexes": week_indexes(weeks_text), "room": room,
                           "campus": campus, "startTime": _UNIT_TIMES.get(start_unit, ("", ""))[0],
                           "endTime": _UNIT_TIMES.get(end_unit, ("", ""))[1]})
    return activities


def normalize_adminclass_timetable(body: Any) -> dict:
    if not isinstance(body, dict) or not isinstance(body.get("lessons"), list):
        raise AcademicError("班级课表接口格式异常")
    class_raw = body.get("adminclass") if isinstance(body.get("adminclass"), dict) else {}
    lessons, activities = [], []
    for raw in body["lessons"]:
        if not isinstance(raw, dict):
            continue
        course = raw.get("course") if isinstance(raw.get("course"), dict) else {}
        schedule = raw.get("scheduleText") if isinstance(raw.get("scheduleText"), dict) else {}
        full = schedule.get("dateTimePlacePersonText") if isinstance(schedule.get("dateTimePlacePersonText"), dict) else {}
        teachers = []
        for assignment in raw.get("teacherAssignmentList") or []:
            if not isinstance(assignment, dict):
                continue
            person = assignment.get("person") if isinstance(assignment.get("person"), dict) else {}
            if person.get("nameZh"):
                teachers.append(person["nameZh"])
        classes = [x.get("nameZh") for x in raw.get("adminclassVms") or [] if isinstance(x, dict)]
        lesson = {"id": raw.get("id"), "code": raw.get("code"), "name": raw.get("nameZh"),
                  "course_code": course.get("code"), "course_name": course.get("nameZh"),
                  "credits": _number(course.get("credits")), "schedule": full.get("textZh"),
                  "teachers": teachers, "adminclasses": classes,
                  "selected_count": raw.get("stdCount"), "limit_count": raw.get("limitCount")}
        lessons.append(lesson)
        activities.extend(schedule_activities(lesson["schedule"] or "", lesson["course_name"] or "", lesson["id"]))
    semester = None
    for raw in body["lessons"]:
        if isinstance(raw, dict) and isinstance(raw.get("semester"), dict):
            semester = {"id": raw["semester"].get("id"), "name": raw["semester"].get("nameZh"),
                        "start_date": raw["semester"].get("startDate"), "end_date": raw["semester"].get("endDate")}
            break
    return {"adminclass": {"id": class_raw.get("id"), "name": class_raw.get("nameZh"),
                           "code": class_raw.get("code"), "grade": class_raw.get("grade"),
                           "student_count": class_raw.get("stdCount")},
            "semester": semester, "week_indices": body.get("weekIndices") or [],
            "current_week": body.get("currentWeek"), "lessons": lessons, "activities": activities,
            "count": len(lessons)}


def adminclass_timetable(uid: int, adminclass_id: int, semester_id: int | None = None,
                         refresh: bool = False) -> dict:
    sid = semester_id or current_semester(uid)
    if adminclass_id < 1 or sid < 1:
        raise AcademicError("班级课表参数不正确", 422)
    key = f"{sid}:{adminclass_id}"

    def load():
        session = _session(uid)
        body, _ = _json(session, "/student/for-std/adminclass-course-table/get-all-course-data",
                        params={"bizTypeId": 2, "semesterId": sid, "adminclassId": adminclass_id})
        data = normalize_adminclass_timetable(body)
        if data["adminclass"].get("id") != adminclass_id:
            raise AcademicError("教务返回的班级与请求不一致")
        return data
    return _cached_or_fetch(uid, "adminclass_timetable", key, refresh, load)


def cached_exam_events(uid: int) -> list[dict]:
    data = cache_get(uid, "exams", "default")
    return data.get("exams") or [] if data else []
