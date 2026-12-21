"""新选课系统：志愿计划、到点直发最终选课请求与结果查询。"""
from __future__ import annotations

import json
import logging
import re
import sqlite3
import threading
import time
from concurrent.futures import ThreadPoolExecutor
from datetime import datetime
from urllib.parse import parse_qs, urlparse
from zoneinfo import ZoneInfo

import requests

from . import crypto, db, jwxt, service, vpn
from .core.errors import AppError
from .polite import USER_AGENT, PoliteSession, dump_cookies, load_cookies

log = logging.getLogger("kebiao.course_selection")

ENTRY_URL = "https://jwxt.nufe.edu.cn/student/for-std/course-select"
API_BASE = "https://jwxt.nufe.edu.cn/course-selection-api/api/v1/student/course-select"
PREPARE_SECONDS = 20
ASSISTANT_ONLINE_SECONDS = 45
MAX_LESSONS = 500
STD_COUNT_BATCH = 200
FINAL_RETRIES = 3
RESULT_POLLS = 8
RESULT_POLL_SECONDS = 0.25
RETRY_SECONDS = 0.2
MAX_EVENTS = 100
WORKERS = 4
TZ = ZoneInfo("Asia/Shanghai")


class SelectionError(AppError):
    default_status = 400

    def __init__(self, message: str, status: int = 400, retryable: bool = False):
        super().__init__(message, status=status)
        self.retryable = retryable


class SelectionFailed(Exception):
    def __init__(self, message: str, retryable: bool = False):
        super().__init__(message)
        self.retryable = retryable


class SelectionUncertain(Exception):
    """请求可能已被学校接受：保留请求编号并继续对账，不尝试后续志愿。"""


def _epoch(value: str | None) -> float | None:
    if not value:
        return None
    try:
        return datetime.strptime(value.strip(), "%Y-%m-%d %H:%M:%S").replace(tzinfo=TZ).timestamp()
    except ValueError:
        return None


def entry_token(session: PoliteSession) -> str:
    r = jwxt._check(session.get(ENTRY_URL))
    match = re.search(
        r"(?:https://jwxt\.nufe\.edu\.cn|https://vpn\.nufe\.edu\.cn/web/1/https/0/jwxt\.nufe\.edu\.cn)"
        r"/course-selection/\?token=[^'\"<> ]+", r.text)
    if not match:
        raise SelectionError("选课入口结构已变化，请稍后再试", 502)
    token = parse_qs(urlparse(match.group(0)).query).get("token", [""])[0]
    if not 100 <= len(token) <= 4096 or len(token.split(".")) != 3:
        raise SelectionError("选课令牌格式异常，请稍后再试", 502)
    return token


def _message_value(value) -> str:
    if isinstance(value, str):
        return value.strip()
    if isinstance(value, dict):
        for key in ("textZh", "text", "textEn", "message", "msg", "detail", "reason"):
            text = _message_value(value.get(key))
            if text:
                return text
    if isinstance(value, list):
        return "；".join(text for item in value if (text := _message_value(item)))
    return ""


def _upstream_message(body) -> str:
    if isinstance(body, str):
        return body.strip()
    if not isinstance(body, dict):
        return ""
    for key in ("errorMessage", "errMsg", "errorMsg", "message", "msg", "error", "errors", "detail"):
        text = _message_value(body.get(key))
        if text:
            return text
    return ""


def _short_message(value: str, fallback: str) -> str:
    text = re.sub(r"\s+", " ", value).strip()
    return (text or fallback)[:500]


def _api(session: PoliteSession, token: str, method: str, path: str, *, payload=None, params=None):
    r = session.request(
        method,
        API_BASE + path,
        headers={"Authorization": token, "Accept": "application/json"},
        json=payload,
        params=params,
    )
    if r.status_code in (401, 403):
        raise jwxt.SessionExpired()
    if r.status_code >= 400:
        try:
            error_body = r.json()
        except ValueError:
            error_body = r.text[:500]
        detail = _short_message(_upstream_message(error_body), "学校未返回具体原因")
        retryable = r.status_code in (408, 425, 429) or r.status_code >= 500
        message = f"学校选课接口返回 {r.status_code}：{detail}"
        raise SelectionError(message, 503 if retryable else 502, retryable=retryable)
    try:
        body = r.json()
    except ValueError:
        raise SelectionError("学校选课接口返回了非 JSON 内容", 502, retryable=True) from None
    if not isinstance(body, dict):
        raise SelectionError("学校选课接口格式异常", 502, retryable=True)
    if body.get("result") not in (0, False, None, "0"):
        detail = _short_message(_upstream_message(body), "学校选课系统拒绝了请求")
        raise SelectionError(detail)
    return body.get("data")


def _session(uid: int) -> PoliteSession:
    row = db.connect().execute("SELECT enc_cookies FROM users WHERE id=?", (uid,)).fetchone()
    cookies = service._stored_cookies(uid)
    if not row or not cookies:
        raise SelectionError("学校登录态已失效，请重新登录", 401)
    vpn_session = vpn.open_session(uid)
    if vpn_session is not None:
        return vpn_session
    session = PoliteSession()
    load_cookies(session, cookies)
    return session


def _save_session(uid: int, session: PoliteSession) -> None:
    with db.tx() as c:
        c.execute("UPDATE users SET enc_cookies=? WHERE id=?",
                  (crypto.encrypt_json(dump_cookies(session), "cookies", uid), uid))


def _token(uid: int, session: PoliteSession) -> tuple[PoliteSession, str]:
    try:
        return session, entry_token(session)
    except jwxt.SessionExpired:
        pass
    if service._renew_with_tgc(session, uid):
        return session, entry_token(session)
    try:
        result = service.refresh_user(uid, "scheduled", session=session if vpn.vpn_session(session) else None)
    except service.Busy:
        raise SelectionError("学校登录态正在续期，请稍后再试", 409) from None
    if not result.get("ok"):
        raise SelectionError("学校登录态已失效，请重新登录", 401)
    if vpn.vpn_session(session):
        _save_session(uid, session)
    session = _session(uid)
    return session, entry_token(session)


def _students(session: PoliteSession, token: str) -> list[dict]:
    data = _api(session, token, "GET", "/students") or []
    if not isinstance(data, list):
        return []
    return [{"id": int(s["id"]), "code": str(s.get("code") or "")}
            for s in data if isinstance(s, dict) and isinstance(s.get("id"), int)]


def _require_student(session: PoliteSession, token: str, student_id: int) -> None:
    if student_id not in {student["id"] for student in _students(session, token)}:
        raise SelectionError("该学生不在当前学校账号下", 403)


def _turn_from_raw(raw: dict, student_id: int) -> dict | None:
    turn_id = raw.get("id")
    if not isinstance(turn_id, int):
        return None
    start = _epoch((raw.get("selectDateTimeRange") or {}).get("startDateTime"))
    end = _epoch((raw.get("selectDateTimeRange") or {}).get("endDateTime"))
    return {
        "id": turn_id,
        "student_id": student_id,
        "name": str(raw.get("name") or f"选课批次 {turn_id}"),
        "start_at": start,
        "end_at": end,
        "start_text": raw.get("selectDateTimeText"),
        "allow_enter": bool(raw.get("allowEnter")),
        "limit_count": int(raw.get("limitCount") or 1),
        "rules": [str(x) for x in raw.get("addRulesText") or []],
        "virtual_wallet": bool((raw.get("turnMode") or {}).get("enableVirtualWallet")),
    }


def _turn(session: PoliteSession, token: str, student_id: int, turn_id: int) -> dict | None:
    data = _api(session, token, "GET", f"/open-turns/{student_id}") or []
    for raw in data if isinstance(data, list) else []:
        if isinstance(raw, dict) and raw.get("id") == turn_id:
            return _turn_from_raw(raw, student_id)
    return None


def turns(uid: int) -> dict:
    session = _session(uid)
    session, token = _token(uid, session)
    students = _students(session, token)
    items = []
    for student in students:
        data = _api(session, token, "GET", f"/open-turns/{student['id']}") or []
        for raw in data if isinstance(data, list) else []:
            if isinstance(raw, dict):
                item = _turn_from_raw(raw, student["id"])
                if item:
                    items.append(item)
    _save_session(uid, session)
    return {"students": students, "turns": items, "plans": plans(uid), "server_time": db.now()}


def _int_id(value) -> int | None:
    if isinstance(value, bool):
        return None
    if isinstance(value, int):
        return value
    if isinstance(value, str):
        text = value.strip()
        if text.isdigit():
            return int(text)
    return None


def _lesson(raw: dict, selected: set[int]) -> dict | None:
    lesson_id = _int_id(raw.get("id"))
    if lesson_id is None:
        return None
    groups = []
    for g in raw.get("scheduleGroups") or []:
        if not isinstance(g, dict):
            continue
        gid = _int_id(g.get("id"))
        if gid is not None:
            groups.append({"id": gid, "no": g.get("no"), "default": bool(g.get("default"))})
    non_default = [g for g in groups if not g["default"]]
    if len(groups) > 1 and len(non_default) == 1:
        schedule_group_id = non_default[0]["id"]
    elif groups:
        default = next((g for g in groups if g["default"]), groups[0])
        schedule_group_id = default["id"]
    else:
        schedule_group_id = _int_id(raw.get("scheduleGroupAssoc"))
    course = raw.get("course") or {}
    minor = raw.get("minorCourse") or {}
    campus = raw.get("campus") or {}
    return {
        "id": lesson_id,
        "course_id": _int_id(course.get("id")),
        "code": str(raw.get("code") or ""),
        "name": str(minor.get("nameZh") or raw.get("nameZh") or course.get("nameZh") or ""),
        "course_name": str(course.get("nameZh") or ""),
        "teachers": [str(t.get("nameZh") or "") for t in raw.get("teachers") or [] if isinstance(t, dict)],
        "time": str((raw.get("dateTimePlace") or {}).get("textZh") or ""),
        "campus": str(campus.get("nameZh") or ""),
        "limit_count": raw.get("limitCount"),
        "selected_count": None,
        "credits": course.get("credits"),
        "schedule_group_id": schedule_group_id,
        "schedule_groups": groups,
        "course_pack": raw.get("coursePackAssoc"),
        "selected": lesson_id in selected,
    }


def _turn_tabs(options: dict) -> list[dict]:
    turn_tab = (options.get("turn") or {}).get("turnTab") or {}
    if not isinstance(turn_tab, dict):
        return []
    tabs = []
    if turn_tab.get("showPlanTab"):
        tabs.append({"id": "plan", "label": str(turn_tab.get("planTabName") or "方案内课程")})
    if turn_tab.get("showPublicCourseTab"):
        tabs.append({"id": "public", "label": str(turn_tab.get("publicCourseTabName") or "公选课")})
    if turn_tab.get("showRetakeTab"):
        tabs.append({"id": "retake", "label": str(turn_tab.get("retakeTabName") or "重修课程")})
    if turn_tab.get("showAcrossMajorTab"):
        tabs.append({"id": "cross", "label": str(turn_tab.get("acrossMajorTabName") or "跨专业课程")})
    if turn_tab.get("showAllCourseTab"):
        tabs.append({"id": "all", "label": "全部课程"})
    return tabs


def _query_lessons_raw(session: PoliteSession, token: str, student_id: int, turn_id: int, semester_id: int, *,
                       ids: list[int] | None = None, flag: str | None = None, campus_id: int | None = None,
                       in_program: bool | None = None, program_id: int | None = None,
                       page_size: int = MAX_LESSONS) -> tuple[list[dict], int]:
    base_payload: dict = {
        "turnId": turn_id,
        "studentId": student_id,
        "semesterId": semester_id,
        "pageNo": 1,
        "pageSize": page_size,
        "canSelect": 1,
    }
    if flag is not None:
        base_payload["flag"] = flag
    if campus_id is not None:
        base_payload["campusId"] = campus_id
    if in_program is not None:
        base_payload["inProgram"] = in_program
    if program_id is not None:
        base_payload["programId"] = program_id

    if ids is not None:
        unique_ids = list(dict.fromkeys(ids))
        if not unique_ids:
            return [], 0
        raw_items: list[dict] = []
        seen: set[int] = set()
        total = 0
        for offset in range(0, len(unique_ids), MAX_LESSONS):
            batch = unique_ids[offset:offset + MAX_LESSONS]
            payload = {**base_payload, "ids": batch}
            data = _api(session, token, "POST", f"/query-lesson/{student_id}/{turn_id}", payload=payload) or {}
            batch_lessons = [item for item in data.get("lessons") or [] if isinstance(item, dict)]
            for item in batch_lessons:
                lid = _int_id(item.get("id"))
                if lid is None or lid in seen:
                    continue
                seen.add(lid)
                raw_items.append(item)
            page = data.get("pageInfo") or {}
            total += int(page.get("totalRows") or len(batch_lessons))
        return raw_items[:MAX_LESSONS], total

    data = _api(session, token, "POST", f"/query-lesson/{student_id}/{turn_id}", payload=base_payload) or {}
    raw_items = [item for item in data.get("lessons") or [] if isinstance(item, dict)]
    page = data.get("pageInfo") or {}
    total = int(page.get("totalRows") or len(raw_items))
    return raw_items, total


def _extract_plan_course_ids(data) -> tuple[list[int], int | None]:
    if not isinstance(data, dict):
        return [], None
    program_id = _int_id(data.get("programId"))
    course_ids: list[int] = []
    seen: set[int] = set()

    def walk(modules) -> None:
        if not isinstance(modules, list):
            return
        for mod in modules:
            if not isinstance(mod, dict):
                continue
            for course in mod.get("planCourses") or []:
                if not isinstance(course, dict):
                    continue
                cid = _int_id(course.get("id"))
                if cid is not None and cid not in seen:
                    seen.add(cid)
                    course_ids.append(cid)
            walk(mod.get("children"))

    walk(data.get("courseModules"))
    return course_ids, program_id


def _extract_retake_course_ids(data, *, include_substitute: bool = False) -> list[int]:
    if not isinstance(data, list):
        return []
    course_ids: list[int] = []
    seen: set[int] = set()
    for item in data:
        if not isinstance(item, dict):
            continue
        cid = _int_id(item.get("id"))
        if cid is not None and cid not in seen:
            seen.add(cid)
            course_ids.append(cid)
        if include_substitute:
            for sub in item.get("substituteCourseProfileVms") or []:
                if not isinstance(sub, dict):
                    continue
                sub_cid = _int_id((sub.get("substituteCourse") or {}).get("id"))
                if sub_cid is not None and sub_cid not in seen:
                    seen.add(sub_cid)
                    course_ids.append(sub_cid)
    return course_ids


def _simplest_lessons(session: PoliteSession, token: str, turn_id: int) -> list[dict] | None:
    try:
        data = _api(session, token, "GET", f"/simplest-lessons/{turn_id}")
    except (requests.RequestException, SelectionError) as error:
        log.info("simplest-lessons unavailable for turn=%s: %s", turn_id, type(error).__name__)
        return None
    return data if isinstance(data, list) else None


def _default_campus_id(session: PoliteSession, token: str, turn_id: int, options: dict) -> int | None:
    campus_id = _int_id(options.get("campusId"))
    if campus_id is None:
        return None
    try:
        cond = _api(session, token, "GET", f"/query-condition/{turn_id}")
    except (requests.RequestException, SelectionError) as error:
        log.info("query-condition unavailable for turn=%s: %s", turn_id, type(error).__name__)
        return campus_id
    if isinstance(cond, dict):
        campuses = cond.get("campuses")
        if isinstance(campuses, list) and campuses:
            valid = {_int_id(c.get("id")) for c in campuses if isinstance(c, dict)}
            return campus_id if campus_id in valid else None
    return campus_id


def _lessons_by_course_ids(session: PoliteSession, token: str, student_id: int, turn_id: int, semester_id: int,
                           course_ids: list[int], simplest: list[dict] | None, *,
                           campus_id: int | None = None) -> tuple[list[dict], int]:
    if not course_ids:
        return [], 0
    course_set = set(course_ids)
    if simplest is not None:
        if len(simplest) == 0:
            return [], 0
        if any(isinstance(item, dict) and _int_id(item.get("courseId")) is not None for item in simplest):
            matched_ids = []
            seen_ids: set[int] = set()
            for item in simplest:
                if not isinstance(item, dict):
                    continue
                if _int_id(item.get("courseId")) in course_set:
                    lid = _int_id(item.get("id"))
                    if lid is not None and lid not in seen_ids:
                        seen_ids.add(lid)
                        matched_ids.append(lid)
            if not matched_ids:
                return [], 0
            return _query_lessons_raw(session, token, student_id, turn_id, semester_id, ids=matched_ids)
    raws, _ = _query_lessons_raw(session, token, student_id, turn_id, semester_id, campus_id=campus_id)
    filtered = [raw for raw in raws if _int_id((raw.get("course") or {}).get("id")) in course_set]
    return filtered, len(filtered)


def _lessons(session: PoliteSession, token: str, student_id: int, turn_id: int, *,
             scope: str | None = None) -> dict:
    options = _api(session, token, "GET", f"/{student_id}/turn/{turn_id}/select") or {}
    semester = options.get("semester") or {}
    semester_id = _int_id(semester.get("id"))
    if semester_id is None:
        raise SelectionError("选课批次缺少学期信息", 502)
    selected_data = _api(session, token, "GET", f"/selected-lessons/{turn_id}/{student_id}") or []
    selected = {lid for x in selected_data if isinstance(x, dict) if (lid := _int_id(x.get("id"))) is not None}

    tabs = _turn_tabs(options)
    tab_ids = [t["id"] for t in tabs]
    if scope is not None:
        scope = scope.strip()
        if scope not in ("default", "plan", "public", "retake", "cross", "all"):
            raise SelectionError("该选课批次未开放所选课程分类", 400)
        if scope != "default" and tab_ids and scope not in tab_ids:
            raise SelectionError("该选课批次未开放所选课程分类", 400)

    if scope in (None, "default"):
        if not tab_ids:
            target_scopes = ["default"]
            active_scope = "default"
        else:
            personal = [t for t in tab_ids if t in ("plan", "public", "retake")]
            if personal:
                target_scopes = personal
                active_scope = personal[0] if len(personal) == 1 else "default"
            else:
                target_scopes = [tab_ids[0]]
                active_scope = tab_ids[0]
    else:
        target_scopes = [scope]
        active_scope = scope

    _UNSET = object()
    cached_simplest: list[dict] | None | object = _UNSET
    cached_major_plan: object = _UNSET
    cached_campus_id: int | None | object = _UNSET

    def get_simplest() -> list[dict] | None:
        nonlocal cached_simplest
        if cached_simplest is _UNSET:
            cached_simplest = _simplest_lessons(session, token, turn_id)
        return cached_simplest  # type: ignore[return-value]

    def get_major_plan():
        nonlocal cached_major_plan
        if cached_major_plan is _UNSET:
            cached_major_plan = _api(session, token, "GET", f"/major-plan/{turn_id}/{student_id}")
        return cached_major_plan

    def get_campus_id() -> int | None:
        nonlocal cached_campus_id
        if cached_campus_id is _UNSET:
            cached_campus_id = _default_campus_id(session, token, turn_id, options)
        return cached_campus_id  # type: ignore[return-value]

    scope_results: list[tuple[list[dict], int]] = []
    for target in target_scopes:
        if target == "plan":
            try:
                plan_data = get_major_plan()
            except (requests.RequestException, SelectionError) as error:
                if len(target_scopes) == 1:
                    log.warning("major-plan unavailable for turn=%s: %s", turn_id, type(error).__name__)
                    raws, t = _query_lessons_raw(session, token, student_id, turn_id, semester_id,
                                                 campus_id=get_campus_id())
                    scope_results.append((raws, t))
                else:
                    log.warning("major-plan unavailable for turn=%s in multi-scope: %s", turn_id, type(error).__name__)
                continue
            course_ids, _ = _extract_plan_course_ids(plan_data)
            raws, t = _lessons_by_course_ids(session, token, student_id, turn_id, semester_id,
                                             course_ids, get_simplest(), campus_id=get_campus_id())
            scope_results.append((raws, t))
        elif target == "public":
            raws, t = _query_lessons_raw(session, token, student_id, turn_id, semester_id, flag="PUBLIC")
            scope_results.append((raws, t))
        elif target == "retake":
            retake_data = _api(session, token, "GET", f"/repaired-courses/{turn_id}/{student_id}") or []
            course_ids = _extract_retake_course_ids(retake_data,
                                                    include_substitute=bool(options.get("substituteCourseRetake")))
            raws, t = _lessons_by_course_ids(session, token, student_id, turn_id, semester_id,
                                             course_ids, get_simplest(), campus_id=get_campus_id())
            scope_results.append((raws, t))
        elif target == "cross":
            program_id = None
            try:
                _, program_id = _extract_plan_course_ids(get_major_plan())
            except (requests.RequestException, SelectionError) as error:
                log.info("major-plan programId unavailable for cross turn=%s: %s", turn_id, type(error).__name__)
            raws, t = _query_lessons_raw(session, token, student_id, turn_id, semester_id,
                                         in_program=False, program_id=program_id)
            scope_results.append((raws, t))
        else:
            raws, t = _query_lessons_raw(session, token, student_id, turn_id, semester_id,
                                         campus_id=get_campus_id())
            scope_results.append((raws, t))

    lessons_list: list[dict] = []
    seen_lesson_ids: set[int] = set()
    for raws, _ in scope_results:
        for raw in raws:
            item = _lesson(raw, selected)
            if item and item["id"] not in seen_lesson_ids:
                seen_lesson_ids.add(item["id"])
                lessons_list.append(item)
    if len(lessons_list) > MAX_LESSONS:
        overflow = len(lessons_list) - MAX_LESSONS
        lessons_list = lessons_list[:MAX_LESSONS]
    else:
        overflow = 0
    total = len(lessons_list) + overflow + sum(max(0, t - len(raws)) for raws, t in scope_results)
    try:
        counts = _lesson_counts(session, token, [lesson["id"] for lesson in lessons_list])
    except (requests.RequestException, SelectionError, jwxt.SessionExpired) as error:
        log.info("lesson counts unavailable for turn=%s: %s", turn_id, type(error).__name__)
        counts = {}
    for lesson in lessons_list:
        lesson["selected_count"] = counts.get(lesson["id"])
    return {
        "semester_id": semester_id,
        "semester_name": str(semester.get("nameZh") or semester_id),
        "lessons": lessons_list,
        "selected_lesson_ids": sorted(selected),
        "total": total,
        "truncated": total > len(lessons_list),
        "tabs": tabs,
        "active_scope": active_scope,
    }


def _lookup_plan_lessons(session: PoliteSession, token: str, student_id: int, turn_id: int,
                         lesson_ids: list[int]) -> dict:
    options = _api(session, token, "GET", f"/{student_id}/turn/{turn_id}/select") or {}
    semester = options.get("semester") or {}
    semester_id = _int_id(semester.get("id"))
    if semester_id is None:
        raise SelectionError("选课批次缺少学期信息", 502)
    selected_data = _api(session, token, "GET", f"/selected-lessons/{turn_id}/{student_id}") or []
    selected = {lid for x in selected_data if isinstance(x, dict) if (lid := _int_id(x.get("id"))) is not None}
    tabs = _turn_tabs(options)
    tab_ids = {t["id"] for t in tabs}

    only_public = tab_ids == {"public"}
    raws, _ = _query_lessons_raw(session, token, student_id, turn_id, semester_id,
                                 ids=lesson_ids, flag="PUBLIC" if only_public else None)
    items = [item for raw in raws if (item := _lesson(raw, selected))]

    if tab_ids and "all" not in tab_ids and "cross" not in tab_ids and not only_public:
        allowed_course_ids: set[int] = set()
        public_ids: set[int] = set()
        check_incomplete = False
        if "plan" in tab_ids:
            try:
                plan_data = _api(session, token, "GET", f"/major-plan/{turn_id}/{student_id}")
                course_ids, _ = _extract_plan_course_ids(plan_data)
                allowed_course_ids.update(course_ids)
            except (requests.RequestException, SelectionError) as error:
                log.warning("major-plan check skipped for turn=%s: %s", turn_id, type(error).__name__)
                check_incomplete = True
        if "retake" in tab_ids:
            try:
                retake_data = _api(session, token, "GET", f"/repaired-courses/{turn_id}/{student_id}") or []
                allowed_course_ids.update(
                    _extract_retake_course_ids(retake_data,
                                               include_substitute=bool(options.get("substituteCourseRetake"))))
            except (requests.RequestException, SelectionError) as error:
                log.warning("repaired-courses check skipped for turn=%s: %s", turn_id, type(error).__name__)
                check_incomplete = True
        if "public" in tab_ids:
            try:
                pub_raws, _ = _query_lessons_raw(session, token, student_id, turn_id, semester_id,
                                                 ids=lesson_ids, flag="PUBLIC")
                public_ids.update(lid for r in pub_raws if (lid := _int_id(r.get("id"))) is not None)
            except (requests.RequestException, SelectionError) as error:
                log.warning("public check skipped for turn=%s: %s", turn_id, type(error).__name__)
                check_incomplete = True
        if not check_incomplete:
            items = [item for item in items
                     if item["id"] in public_ids or item.get("course_id") in allowed_course_ids]

    return {
        "semester_id": semester_id,
        "lessons": items,
        "selected_lesson_ids": sorted(selected),
    }


def lessons(uid: int, student_id: int, turn_id: int, *, scope: str | None = None) -> dict:
    session = _session(uid)
    session, token = _token(uid, session)
    _require_student(session, token, student_id)
    turn = _turn(session, token, student_id, turn_id)
    if not turn:
        raise SelectionError("选课批次不存在或当前账号不可见", 404)
    result = _lessons(session, token, student_id, turn_id, scope=scope)
    _save_session(uid, session)
    return {**result, "turn": turn}


def _shell_quote(value: str) -> str:
    cleaned = value.replace("\r", "").replace("\n", "")
    return "'" + cleaned.replace("'", "'\\''") + "'"


def _cookie_header(session: PoliteSession, url: str) -> str:
    cookies = getattr(session, "cookies", None)
    if cookies is None:
        return ""
    return requests.cookies.get_cookie_header(cookies, requests.Request("POST", url)) or ""


def format_add_request_curl(
    student_id: int,
    turn_id: int,
    lesson_id: int,
    *,
    token: str,
    schedule_group_id: int | None = None,
    course_pack: int | None = None,
    cookie_header: str = "",
    user_agent: str | None = None,
) -> str:
    url = API_BASE + "/add-request"
    request_dto: dict = {"lessonAssoc": lesson_id, "virtualCost": None}
    if schedule_group_id is not None:
        request_dto["scheduleGroupAssoc"] = schedule_group_id
    payload = {
        "studentAssoc": student_id,
        "courseSelectTurnAssoc": turn_id,
        "requestMiddleDtos": [request_dto],
        "coursePackAssoc": course_pack,
    }
    body = json.dumps(payload, ensure_ascii=False, separators=(",", ":"))
    headers = [
        ("Content-Type", "application/json"),
        ("Accept", "application/json, text/plain, */*"),
        ("Authorization", token),
        ("Origin", "https://jwxt.nufe.edu.cn"),
        ("Referer", "https://jwxt.nufe.edu.cn/course-selection/"),
        ("Accept-Language", "zh-CN,zh;q=0.9"),
        ("User-Agent", user_agent or USER_AGENT),
    ]
    if cookie_header:
        headers.append(("Cookie", cookie_header))
    parts = [f"curl {_shell_quote(url)}", "-X 'POST'"]
    parts.extend(f"-H {_shell_quote(f'{k}: {v}')}" for k, v in headers)
    parts.append(f"--data-raw {_shell_quote(body)}")
    return " \\\n".join(parts)


def add_request_curl(
    uid: int,
    student_id: int,
    turn_id: int,
    lesson_id: int,
    *,
    schedule_group_id: int | None = None,
    course_pack: int | None = None,
) -> dict:
    session = _session(uid)
    session, token = _token(uid, session)
    _save_session(uid, session)
    url = API_BASE + "/add-request"
    cookie_header = _cookie_header(session, url)
    command = format_add_request_curl(
        student_id,
        turn_id,
        lesson_id,
        token=token,
        schedule_group_id=schedule_group_id,
        course_pack=course_pack,
        cookie_header=cookie_header,
    )
    return {"curl": command, "url": url, "method": "POST"}


def _payload(row) -> dict:
    try:
        value = crypto.decrypt_json(row["payload_json"], "selection_plan", row["user_id"])
    except crypto.CryptoError:
        raise SelectionError("抢课计划已无法读取，请重新设置", 409) from None
    if not isinstance(value, dict):
        raise SelectionError("抢课计划数据异常，请重新设置", 409)
    return value


def _selected_ids(row) -> set[int]:
    try:
        values = json.loads(row["selected_lesson_ids"] or "[]")
    except (TypeError, ValueError):
        values = []
    result = {value for value in values if isinstance(value, int) and not isinstance(value, bool)}
    if row["selected_lesson_id"] is not None:
        result.add(row["selected_lesson_id"])
    return result


def _mode(payload: dict) -> str:
    return "multiple" if payload.get("mode") == "multiple" else "single"


def _target_count(payload: dict) -> int:
    value = payload.get("target_count")
    if isinstance(value, int) and not isinstance(value, bool) and value > 0:
        return value
    return max(1, len(payload.get("lessons") or []))


def _required_features(payload: dict) -> set[str]:
    required = set()
    if _mode(payload) == "multiple":
        required.add("multiple")
        if "target_count" in payload:
            required.add("preference_limit")
    if payload.get("auto_drop"):
        required.add("seat_swap")
    elif payload.get("monitor_first"):
        required.add("monitor_first")
    return required


def _monitoring(row, payload: dict | None = None) -> bool:
    data = payload if payload is not None else _payload(row)
    lessons = data.get("lessons") or []
    selected = _selected_ids(row)
    return bool(_mode(data) == "single" and data.get("monitor_first") and lessons
                and (selected or row["monitor_started"]) and lessons[0]["id"] not in selected)


def _events(plan_id: int) -> list[dict]:
    rows = db.connect().execute("""SELECT * FROM (
                                   SELECT * FROM selection_events WHERE plan_id=? ORDER BY id DESC LIMIT 50
                               ) ORDER BY id""", (plan_id,)).fetchall()
    return [{
        "time": row["created_at"], "lesson_id": row["lesson_id"], "stage": row["stage"],
        "status": row["outcome"], "message": row["message"], "request_id": row["request_id"],
    } for row in rows]


def _plan(row, payload: dict | None = None) -> dict:
    data = payload if payload is not None else _payload(row)
    return {
        "id": row["id"],
        "student_id": row["student_assoc"],
        "turn_id": row["turn_id"],
        "semester_id": row["semester_id"],
        "turn_name": data.get("turn_name"),
        "start_at": row["start_at"],
        "end_at": row["end_at"],
        "status": row["status"],
        "attempts": row["attempts"],
        "selected_lesson_id": row["selected_lesson_id"],
        "selected_lesson_ids": [lesson["id"] for lesson in data.get("lessons") or []
                                if lesson["id"] in _selected_ids(row)],
        "mode": _mode(data),
        "limit_count": data.get("limit_count") if _mode(data) == "multiple" else None,
        "target_count": _target_count(data) if _mode(data) == "multiple" else 1,
        "monitor_first": bool(data.get("monitor_first")),
        "auto_drop": bool(data.get("auto_drop")),
        "monitor_started": bool(row["monitor_started"]),
        "recovery_lesson_id": row["recovery_lesson_id"],
        "result_text": row["result_text"],
        "last_error": row["last_error"],
        "created_at": row["created_at"],
        "updated_at": row["updated_at"],
        "started_at": row["started_at"],
        "finished_at": row["finished_at"],
        "next_attempt_at": row["next_attempt_at"],
        "pending_lesson_id": row["pending_lesson_id"],
        "events": _events(row["id"]),
        "lessons": [{k: v for k, v in lesson.items() if k != "request"} for lesson in data.get("lessons") or []],
    }


def plans(uid: int) -> list[dict]:
    rows = db.connect().execute("SELECT * FROM selection_plans WHERE user_id=? ORDER BY updated_at DESC", (uid,)).fetchall()
    result = []
    for row in rows:
        try:
            result.append(_plan(row))
        except SelectionError:
            result.append({"id": row["id"], "turn_id": row["turn_id"], "status": "failed",
                           "last_error": "计划数据无法读取，请删除后重新设置"})
    return result


def save_plan(uid: int, student_id: int, turn_id: int, lesson_ids: list[int],
              mode: str = "single", monitor_first: bool = False, auto_drop: bool = False) -> dict:
    if mode not in ("single", "multiple"):
        raise SelectionError("选课模式不正确")
    if auto_drop and not monitor_first:
        raise SelectionError("自动退课授权与第一志愿监控状态不一致")
    if mode == "multiple" and monitor_first:
        raise SelectionError("第一志愿换课监控仅支持单门模式")
    if not 1 <= len(lesson_ids) <= 10 or len(set(lesson_ids)) != len(lesson_ids):
        raise SelectionError("请选择 1–10 门不重复课程")
    session = _session(uid)
    session, token = _token(uid, session)
    _require_student(session, token, student_id)
    turn = _turn(session, token, student_id, turn_id)
    if not turn or not turn["start_at"] or not turn["end_at"]:
        raise SelectionError("选课批次不存在或缺少开放时间", 404)
    if turn["end_at"] < db.now():
        raise SelectionError("这个选课批次已经结束")
    if turn["virtual_wallet"]:
        raise SelectionError("该批次需要积分竞价，请前往学校选课系统操作")
    catalog = _lookup_plan_lessons(session, token, student_id, turn_id, lesson_ids)
    limit_count = max(1, turn["limit_count"]) if mode == "multiple" else None
    target_count = 1
    if mode == "multiple":
        target_count = limit_count - len(catalog["selected_lesson_ids"])
        if target_count <= 0:
            raise SelectionError(f"本批次已选满 {limit_count} 门课程，无需重复抢课")
    by_id = {x["id"]: x for x in catalog["lessons"]}
    chosen = []
    for lesson_id in lesson_ids:
        lesson = by_id.get(lesson_id)
        if not lesson:
            raise SelectionError(f"志愿 {lesson_id} 不在本批次可选课程中")
        if lesson["selected"]:
            raise SelectionError(f"{lesson['name']} 已在教务系统中选中，无需重复抢课")
        if lesson["course_pack"]:
            raise SelectionError("课程包请到学校选课系统操作")
        request_dto = {"lessonAssoc": lesson["id"], "virtualCost": None}
        if lesson["schedule_group_id"] is not None:
            request_dto["scheduleGroupAssoc"] = lesson["schedule_group_id"]
        chosen.append({
            "id": lesson["id"], "code": lesson["code"], "name": lesson["name"],
            "teachers": lesson["teachers"], "time": lesson["time"], "limit_count": lesson["limit_count"],
            "request": request_dto,
        })
    if len(chosen) > 10:
        raise SelectionError("最多设置 10 门课程")
    now = db.now()
    payload = {"turn_name": turn["name"], "lessons": chosen, "mode": mode,
               "limit_count": limit_count, "target_count": target_count,
               "monitor_first": bool(monitor_first), "auto_drop": bool(auto_drop)}
    existing = db.connect().execute("SELECT status,pending_request_id FROM selection_plans WHERE user_id=? AND turn_id=?",
                                    (uid, turn_id)).fetchone()
    if existing and existing["status"] in ("running", "monitoring"):
        raise SelectionError("计划正在执行或监控中，不能修改", 409)
    if existing and existing["pending_request_id"]:
        raise SelectionError("上一选课请求仍待学校确认，暂时不能修改志愿", 409)
    with db.tx() as c:
        c.execute("""INSERT INTO selection_plans(
                         user_id,student_assoc,turn_id,semester_id,start_at,end_at,payload_json,
                         status,attempts,selected_lesson_id,result_text,last_error,created_at,updated_at,
                         started_at,finished_at)
                     VALUES(?,?,?,?,?,?,?,'scheduled',0,NULL,NULL,NULL,?,?,NULL,NULL)
                     ON CONFLICT(user_id,turn_id) DO UPDATE SET
                         student_assoc=excluded.student_assoc,semester_id=excluded.semester_id,
                         start_at=excluded.start_at,end_at=excluded.end_at,payload_json=excluded.payload_json,
                         status='scheduled',attempts=0,selected_lesson_id=NULL,selected_lesson_ids='[]',
                         result_text=NULL,last_error=NULL,
                         updated_at=excluded.updated_at,started_at=NULL,finished_at=NULL,next_attempt_at=NULL,
                         pending_lesson_id=NULL,pending_request_id=NULL,pending_operation=NULL,monitor_started=0,
                         recovery_lesson_id=NULL""",
                  (uid, student_id, turn_id, catalog["semester_id"], turn["start_at"], turn["end_at"],
                   crypto.encrypt_json(payload, "selection_plan", uid), now, now))
        c.execute("""DELETE FROM selection_events WHERE plan_id=(
                     SELECT id FROM selection_plans WHERE user_id=? AND turn_id=?)""", (uid, turn_id))
        c.execute("UPDATE users SET selection_assistant_sync_seq=selection_assistant_sync_seq+1 WHERE id=?", (uid,))
    _save_session(uid, session)
    row = db.connect().execute("SELECT * FROM selection_plans WHERE user_id=? AND turn_id=?", (uid, turn_id)).fetchone()
    return _plan(row, payload)


def cancel_plan(uid: int, plan_id: int) -> None:
    with db.tx() as c:
        changed = c.execute("""UPDATE selection_plans SET status='cancelled',updated_at=?,finished_at=?
                             WHERE id=? AND user_id=? AND status IN ('scheduled','failed','cancelled','monitoring','success')
                             AND pending_request_id IS NULL""",
                            (db.now(), db.now(), plan_id, uid)).rowcount
        if changed:
            c.execute("UPDATE users SET selection_assistant_sync_seq=selection_assistant_sync_seq+1 WHERE id=?", (uid,))
    if not changed:
        raise SelectionError("计划正在执行或已经结束，不能取消", 409)


def _claim(plan_id: int, uid: int | None, manual: bool, assistant: bool = False) -> sqlite3.Row | None:
    now = db.now()
    allowed = ("scheduled", "failed", "monitoring") if assistant else ("scheduled", "failed")
    with db.tx() as c:
        row = c.execute("SELECT * FROM selection_plans WHERE id=?", (plan_id,)).fetchone()
        if not row or (uid is not None and row["user_id"] != uid) or row["status"] not in allowed:
            return None
        if not assistant and _monitoring(row):
            if manual:
                raise SelectionError("第一志愿监控仅可由本地助手执行", 409)
            return None
        if manual and not row["start_at"] <= now <= row["end_at"]:
            raise SelectionError("当前不在选课时间内，计划会在开放时自动执行")
        if not manual and (row["start_at"] > now + PREPARE_SECONDS or row["end_at"] < now):
            return None
        if not manual and row["next_attempt_at"] is not None and row["next_attempt_at"] > now:
            return None
        placeholders = ",".join("?" for _ in allowed)
        changed = c.execute(f"""UPDATE selection_plans SET status='running',attempts=attempts+1,
                             started_at=?,updated_at=?,finished_at=NULL,next_attempt_at=NULL
                             WHERE id=? AND status IN ({placeholders})""",
                            (now, now, plan_id, *allowed)).rowcount
        return c.execute("SELECT * FROM selection_plans WHERE id=?", (plan_id,)).fetchone() if changed else None


_executor: ThreadPoolExecutor = globals().get("_executor") or ThreadPoolExecutor(
    max_workers=WORKERS, thread_name_prefix="course-select")
_stop: threading.Event = globals().get("_stop") or threading.Event()
_thread: threading.Thread | None = globals().get("_thread")
_inflight: set[int] = globals().get("_inflight") or set()
_inflight_lock: threading.Lock = globals().get("_inflight_lock") or threading.Lock()


def enqueue(plan_id: int, uid: int | None = None, manual: bool = False) -> dict | None:
    with _inflight_lock:
        if plan_id in _inflight:
            return None
        if len(_inflight) >= WORKERS:
            if manual:
                raise SelectionError("当前选课任务较多，请稍后重试", 429, retryable=True)
            return None
        _inflight.add(plan_id)
    row = None
    try:
        row = _claim(plan_id, uid, manual)
        if not row:
            _inflight.discard(plan_id)
            return None
        future = _executor.submit(_execute, row)
    except Exception:
        _inflight.discard(plan_id)
        if row is not None:
            _retry(plan_id, "执行队列暂时不可用，将自动重试")
        raise
    future.add_done_callback(lambda _: _inflight.discard(plan_id))
    return _plan(row)


def _error_message(data) -> str:
    message = _upstream_message(data)
    if message:
        return _short_message(message, "选课失败")
    if isinstance(data, dict) and data:
        return _short_message(json.dumps(data, ensure_ascii=False, default=str), "学校未返回选课结果")
    return "学校未返回选课结果"


def _capacity_error(message: str) -> bool:
    return bool(re.search(
        r"人数.{0,8}(?:满|超)|(?:名额|容量|余量).{0,6}(?:不足|已满|为零|为0)|剩余.{0,6}(?:不足|0|零)|\bfull\b",
        message, re.I,
    ))


def _school_selected_ids(session: PoliteSession, token: str, student_id: int, turn_id: int) -> set[int]:
    data = _api(session, token, "GET", f"/selected-lessons/{turn_id}/{student_id}") or []
    return {x["id"] for x in data if isinstance(x, dict) and isinstance(x.get("id"), int)}


def _taken_count(value) -> int | None:
    if isinstance(value, bool):
        return None
    if isinstance(value, int):
        return value if value >= 0 else None
    if isinstance(value, float) and value.is_integer():
        return int(value) if value >= 0 else None
    if isinstance(value, str):
        head = value.strip().split("-", 1)[0]
        if head.isdigit():
            return int(head)
    return None


def _lesson_counts(session: PoliteSession, token: str, lesson_ids: list[int]) -> dict[int, int | None]:
    result = {}
    for offset in range(0, len(lesson_ids), STD_COUNT_BATCH):
        batch = lesson_ids[offset:offset + STD_COUNT_BATCH]
        data = _api(session, token, "GET", "/std-count",
                    params={"lessonIds": ",".join(str(lesson_id) for lesson_id in batch)}) or {}
        if not isinstance(data, dict):
            raise SelectionError("学校人数接口格式异常", 502, retryable=True)
        for lesson_id in batch:
            result[lesson_id] = _taken_count(data.get(str(lesson_id)))
    return result


def lesson_counts(uid: int, lesson_ids: list[int]) -> dict:
    if (not 1 <= len(lesson_ids) <= MAX_LESSONS or len(set(lesson_ids)) != len(lesson_ids)
            or any(isinstance(value, bool) or not isinstance(value, int) or value < 1 for value in lesson_ids)):
        raise SelectionError("课程人数查询参数不正确", 422)
    session = _session(uid)
    session, token = _token(uid, session)
    counts = _lesson_counts(session, token, lesson_ids)
    _save_session(uid, session)
    return {"counts": {str(lesson_id): count for lesson_id, count in counts.items()}, "server_time": db.now()}


def _lesson_limit(row, session: PoliteSession, token: str, lesson: dict) -> int | None:
    limit = lesson.get("limit_count")
    if isinstance(limit, int) and not isinstance(limit, bool) and limit > 0:
        return limit
    payload = {"turnId": row["turn_id"], "studentId": row["student_assoc"],
               "semesterId": row["semester_id"], "pageNo": 1, "pageSize": 20,
               "canSelect": 1, "ids": [lesson["id"]]}
    data = _api(session, token, "POST",
                f"/query-lesson/{row['student_assoc']}/{row['turn_id']}", payload=payload) or {}
    raw = next((item for item in data.get("lessons") or []
                if isinstance(item, dict) and item.get("id") == lesson["id"]), None)
    limit = raw.get("limitCount") if raw else None
    return limit if isinstance(limit, int) and not isinstance(limit, bool) and limit > 0 else None


def _first_choice_has_vacancy(row, session: PoliteSession, token: str, lesson: dict) -> bool:
    limit = _lesson_limit(row, session, token, lesson)
    if limit is None:
        return False
    data = _api(session, token, "GET", "/std-count", params={"lessonIds": str(lesson["id"])}) or {}
    if not isinstance(data, dict):
        return False
    taken = _taken_count(data.get(str(lesson["id"])))
    return taken is not None and taken < limit


def _request_id(data, operation: str):
    if isinstance(data, bool) or not isinstance(data, str | int) or not str(data).strip():
        raise SelectionError(f"学校没有返回{operation}请求编号", 502, retryable=True)
    return data


def _submit(session: PoliteSession, token: str, student_id: int, turn_id: int, request_data: dict):
    payload = {"studentAssoc": student_id, "courseSelectTurnAssoc": turn_id,
               "requestMiddleDtos": [request_data], "coursePackAssoc": None}
    return _request_id(_api(session, token, "POST", "/add-request", payload=payload), "选课")


def _submit_drop(session: PoliteSession, token: str, student_id: int, turn_id: int, lesson_id: int,
                 predicate: bool):
    if predicate:
        payload = {"studentAssoc": student_id, "courseSelectTurnAssoc": turn_id,
                   "lessonAssocSet": [lesson_id]}
        path = "/drop-predicate"
    else:
        payload = {"studentAssoc": student_id, "courseSelectTurnAssoc": turn_id,
                   "lessonAssocs": [lesson_id], "coursePackAssoc": None}
        path = "/drop-request"
    return _request_id(_api(session, token, "POST", path, payload=payload), "退课")


def _wait_result(session: PoliteSession, token: str, student_id: int, request_id,
                 operation: str = "add") -> dict:
    endpoint = "predicate-response" if operation == "drop_predicate" else "add-drop-response"
    for index in range(RESULT_POLLS):
        data = _api(session, token, "GET", f"/{endpoint}/{student_id}/{request_id}")
        if isinstance(data, dict) and data.get("success") is None and not _upstream_message(data):
            data = None
        if data and not isinstance(data, dict):
            raise SelectionError("学校选课结果格式异常", 502, retryable=True)
        if data:
            return data
        if index + 1 < RESULT_POLLS:
            time.sleep(RESULT_POLL_SECONDS)
    raise SelectionUncertain("学校处理超时，请求结果仍待确认；将自动继续查询并核对已选课程")


def _record_event(plan_id: int, stage: str, outcome: str, *, lesson_id: int | None = None,
                  message: str = "", request_id=None) -> None:
    with db.tx() as c:
        c.execute("""INSERT INTO selection_events(plan_id,lesson_id,stage,outcome,message,request_id,created_at)
                     VALUES(?,?,?,?,?,?,?)""",
                  (plan_id, lesson_id, stage, outcome, _short_message(message, "") or None,
                   str(request_id) if request_id is not None else None, db.now()))
        c.execute("""DELETE FROM selection_events WHERE plan_id=? AND id NOT IN (
                     SELECT id FROM selection_events WHERE plan_id=? ORDER BY id DESC LIMIT ?)""",
                  (plan_id, plan_id, MAX_EVENTS * 2))


def _set_pending(plan_id: int, lesson_id: int, request_id, operation: str = "add") -> None:
    with db.tx() as c:
        c.execute("""UPDATE selection_plans SET pending_lesson_id=?,pending_request_id=?,pending_operation=?,updated_at=?
                     WHERE id=? AND status='running'""", (lesson_id, str(request_id), operation, db.now(), plan_id))


def _clear_pending(plan_id: int) -> None:
    with db.tx() as c:
        c.execute("""UPDATE selection_plans SET pending_lesson_id=NULL,pending_request_id=NULL,pending_operation=NULL,
                     updated_at=? WHERE id=? AND status='running'""", (db.now(), plan_id))


def _touch_running(plan_id: int) -> None:
    with db.tx() as c:
        c.execute("UPDATE selection_plans SET started_at=?,updated_at=? WHERE id=? AND status='running'",
                  (db.now(), db.now(), plan_id))


def _finish(plan_id: int, status: str, *, lesson_id: int | None = None, message: str = "") -> None:
    now = db.now()
    with db.tx() as c:
        if status in ("success", "monitoring"):
            c.execute("""UPDATE selection_plans SET status=?,selected_lesson_id=COALESCE(?,selected_lesson_id),
                         result_text=?,last_error=NULL,updated_at=?,finished_at=?,next_attempt_at=NULL,
                         pending_lesson_id=NULL,pending_request_id=NULL,pending_operation=NULL,
                         monitor_started=CASE WHEN ?='monitoring' THEN 1 ELSE monitor_started END
                         WHERE id=? AND status='running'""",
                      (status, lesson_id, message or "选课成功", now,
                       now if status == "success" else None, status, plan_id))
        else:
            c.execute("""UPDATE selection_plans SET status='failed',last_error=?,updated_at=?,finished_at=?,
                         next_attempt_at=NULL,pending_lesson_id=NULL,pending_request_id=NULL,pending_operation=NULL
                         WHERE id=? AND status='running'""", (message or "未能选中目标课程", now, now, plan_id))


def _retry(plan_id: int, message: str, delay: float = RETRY_SECONDS) -> None:
    now = db.now()
    row = db.connect().execute("SELECT * FROM selection_plans WHERE id=?", (plan_id,)).fetchone()
    if not row or row["status"] != "running":
        return
    if row["end_at"] <= now:
        _finish(plan_id, "failed", message=f"{message}；选课批次已结束")
        return
    next_at = min(now + delay, row["end_at"])
    message = _short_message(message, "将自动重试")
    status = "monitoring" if _monitoring(row) else "scheduled"
    with db.tx() as c:
        c.execute("""UPDATE selection_plans SET status=?,last_error=?,next_attempt_at=?,updated_at=?,
                     finished_at=NULL WHERE id=? AND status='running'""", (status, message, next_at, now, plan_id))
    _record_event(plan_id, "schedule", "retry", message=message)
    log.info("selection plan=%s retry scheduled as %s: %s", plan_id, status, message)


def _result_text(payload: dict, selected: set[int]) -> str:
    names = [lesson["name"] for lesson in payload.get("lessons") or [] if lesson["id"] in selected]
    return f"已选中 {'、'.join(names)}"


def _record_success(row, lesson: dict, request_id=None) -> str:
    plan_id = row["id"]
    payload = _payload(row)
    fresh = db.connect().execute("SELECT * FROM selection_plans WHERE id=?", (plan_id,)).fetchone()
    selected = _selected_ids(fresh)
    is_new = lesson["id"] not in selected
    selected.add(lesson["id"])
    lessons = payload.get("lessons") or []
    clear_recovery = bool(payload.get("monitor_first") and lessons and
                          lesson["id"] in (lessons[0]["id"], fresh["recovery_lesson_id"]))
    now = db.now()
    with db.tx() as c:
        c.execute("""UPDATE selection_plans SET selected_lesson_ids=?,result_text=?,last_error=NULL,updated_at=?,
                     recovery_lesson_id=CASE WHEN ? THEN NULL ELSE recovery_lesson_id END,
                     pending_lesson_id=CASE WHEN pending_lesson_id=? THEN NULL ELSE pending_lesson_id END,
                     pending_request_id=CASE WHEN pending_lesson_id=? THEN NULL ELSE pending_request_id END,
                     pending_operation=CASE WHEN pending_lesson_id=? THEN NULL ELSE pending_operation END
                     WHERE id=? AND status='running'""",
                  (json.dumps(sorted(selected)), _result_text(payload, selected), now, clear_recovery,
                   lesson["id"], lesson["id"], lesson["id"], plan_id))
    if is_new:
        _record_event(plan_id, "result", "success", lesson_id=lesson["id"], message="选课成功",
                      request_id=request_id if request_id is not None else row["pending_request_id"])
    if _mode(payload) == "multiple":
        status = "success" if len(selected) >= _target_count(payload) else "running"
    elif lessons and lessons[0]["id"] in selected:
        status = "success"
    elif payload.get("monitor_first"):
        status = "monitoring"
    else:
        status = "success"
    if status != "running":
        message = _result_text(payload, selected)
        if status == "monitoring":
            message += "，继续抢第一志愿"
        _finish(plan_id, status, lesson_id=lesson["id"], message=message)
    log.info("selection plan=%s user=%s selected lesson=%s status=%s",
             plan_id, row["user_id"], lesson["id"], status)
    return status


def _record_drop(row, lesson: dict, request_id=None, *, track_recovery: bool = True) -> None:
    plan_id = row["id"]
    fresh = db.connect().execute("SELECT * FROM selection_plans WHERE id=?", (plan_id,)).fetchone()
    selected = _selected_ids(fresh)
    is_new = lesson["id"] in selected
    selected.discard(lesson["id"])
    payload = _payload(row)
    is_monitoring = _monitoring(fresh, payload) if fresh else False
    if track_recovery:
        message = f"已退掉 {lesson['name']}，正在抢第一志愿"
        event_stage, event_outcome, event_message = "drop", "success", "备选课程已退选"
    elif is_monitoring:
        message = f"{lesson['name']} 已在教务系统中退选，继续抢第一志愿"
        event_stage, event_outcome, event_message = "drop", "success", "备选课程已在教务系统中退选"
    else:
        message = _result_text(payload, selected) if selected else None
        event_stage, event_outcome, event_message = "reconcile", "retry", "教务系统已退选，重新纳入抢课"
    now = db.now()
    with db.tx() as c:
        c.execute("""UPDATE selection_plans SET selected_lesson_ids=?,
                     selected_lesson_id=CASE WHEN selected_lesson_id=? THEN NULL ELSE selected_lesson_id END,
                     recovery_lesson_id=CASE WHEN ? THEN ? ELSE recovery_lesson_id END,
                     result_text=?,last_error=NULL,updated_at=?,
                     pending_lesson_id=CASE WHEN pending_lesson_id=? THEN NULL ELSE pending_lesson_id END,
                     pending_request_id=CASE WHEN pending_lesson_id=? THEN NULL ELSE pending_request_id END,
                     pending_operation=CASE WHEN pending_lesson_id=? THEN NULL ELSE pending_operation END
                     WHERE id=? AND status='running'""",
                  (json.dumps(sorted(selected)), lesson["id"], track_recovery, lesson["id"], message, now,
                   lesson["id"], lesson["id"], lesson["id"], plan_id))
    if is_new:
        _record_event(plan_id, event_stage, event_outcome, lesson_id=lesson["id"], message=event_message,
                      request_id=request_id)
    log.info("selection plan=%s user=%s dropped lesson=%s track_recovery=%s",
             plan_id, row["user_id"], lesson["id"], track_recovery)


def _succeed(row, session: PoliteSession, lesson: dict, request_id=None) -> str:
    status = _record_success(row, lesson, request_id)
    if status == "running":
        return status
    uid = row["user_id"]
    try:
        service.refresh_user(uid, "scheduled", row["semester_id"],
                             session=session if vpn.vpn_session(session) else None)
        if vpn.vpn_session(session):
            _save_session(uid, session)
    except Exception as error:
        log.info("selection plan=%s timetable refresh deferred: %s", row["id"], type(error).__name__)
        service.request_refresh(uid, "抢课成功")
    return status


def _execute(row) -> None:
    try:
        _execute_guarded(row)
    except SelectionUncertain as error:
        _retry(row["id"], str(error))
    except SelectionFailed as error:
        if error.retryable:
            _retry(row["id"], str(error))
        else:
            _finish(row["id"], "failed", message=str(error))
    except requests.RequestException as error:
        message = _short_message(str(error), type(error).__name__)
        _retry(row["id"], f"学校网络异常（{type(error).__name__}）：{message}；将自动重试")
    except jwxt.SessionExpired:
        _retry(row["id"], "学校登录态中断，将自动续期并重试")
    except SelectionError as error:
        if error.retryable or error.status not in (401, 403, 409):
            _retry(row["id"], f"{error}；将持续自动重试")
        else:
            _finish(row["id"], "failed", message=str(error))
    except vpn.VpnError as error:
        _finish(row["id"], "failed", message=str(error))
    except Exception as error:
        log.exception("selection plan=%s crashed", row["id"])
        _record_event(row["id"], "internal", "failed", message=f"{type(error).__name__}: {error}")
        _finish(row["id"], "failed", message=f"执行异常（{type(error).__name__}），请查看事件记录后重试")


def _reconcile(row, session: PoliteSession, token: str, lessons: list[dict], request_id=None) -> tuple[bool, set[int], set[int]]:
    school_selected = _school_selected_ids(session, token, row["student_assoc"], row["turn_id"])
    fresh = db.connect().execute("SELECT * FROM selection_plans WHERE id=?", (row["id"],)).fetchone()
    known = _selected_ids(fresh) if fresh else _selected_ids(row)
    for lesson in lessons:
        if lesson["id"] not in known or lesson["id"] in school_selected:
            continue
        if (fresh and fresh["pending_lesson_id"] == lesson["id"]
                and fresh["pending_operation"] in ("drop_predicate", "drop")):
            continue
        _record_drop(row, lesson, track_recovery=False)
    fresh = db.connect().execute("SELECT * FROM selection_plans WHERE id=?", (row["id"],)).fetchone()
    known = _selected_ids(fresh) if fresh else set()
    selected = set(school_selected)
    reconcile_lessons = lessons[:1] if fresh and _monitoring(fresh) else lessons
    for lesson in reconcile_lessons:
        if lesson["id"] not in selected:
            continue
        if lesson["id"] not in known:
            _record_event(row["id"], "reconcile", "success", lesson_id=lesson["id"], message="教务系统已包含该课程")
        if _succeed(row, session, lesson, request_id) != "running":
            return True, selected, school_selected
    return False, selected, school_selected


def _drop_fallback(row, session: PoliteSession, token: str, lesson: dict) -> bool:
    plan_id = row["id"]
    fresh = db.connect().execute("SELECT * FROM selection_plans WHERE id=?", (plan_id,)).fetchone()
    operation = fresh["pending_operation"] if fresh["pending_lesson_id"] == lesson["id"] else None
    request_id = fresh["pending_request_id"] if operation else None
    if operation not in (None, "drop_predicate", "drop"):
        _clear_pending(plan_id)
        operation = None
    elif request_id:
        _record_event(plan_id, "drop", "resume", lesson_id=lesson["id"],
                      message="继续查询上次退课请求", request_id=request_id)
    if operation is None:
        operation = "drop_predicate"
        _record_event(plan_id, "drop", "started", lesson_id=lesson["id"], message="提交退课意向")
        request_id = _submit_drop(session, token, row["student_assoc"], row["turn_id"], lesson["id"], True)
        _set_pending(plan_id, lesson["id"], request_id, operation)
        _record_event(plan_id, "drop", "accepted", lesson_id=lesson["id"],
                      message="退课意向已受理", request_id=request_id)
    while True:
        _touch_running(plan_id)
        result = _wait_result(session, token, row["student_assoc"], request_id, operation)
        if result.get("success") not in (True, 1, "1", "true"):
            message = _error_message(result)
            _clear_pending(plan_id)
            _record_event(plan_id, "drop", "rejected", lesson_id=lesson["id"],
                          message=message, request_id=request_id)
            _retry(plan_id, f"{lesson['name']}退课失败：{message}；备选仍保留，将继续监控第一志愿")
            return False
        if operation == "drop":
            _record_drop(row, lesson, request_id)
            return True
        _record_event(plan_id, "drop", "accepted", lesson_id=lesson["id"],
                      message="退课意向已确认，提交正式退课", request_id=request_id)
        operation = "drop"
        request_id = _submit_drop(session, token, row["student_assoc"], row["turn_id"], lesson["id"], False)
        _set_pending(plan_id, lesson["id"], request_id, operation)
        _record_event(plan_id, "drop", "accepted", lesson_id=lesson["id"],
                      message="正式退课已受理", request_id=request_id)


def _restore_fallback(row, session: PoliteSession, token: str, lesson: dict, first_error: str = "") -> None:
    plan_id = row["id"]
    fresh = db.connect().execute("SELECT * FROM selection_plans WHERE id=?", (plan_id,)).fetchone()
    operation = fresh["pending_operation"] if fresh["pending_lesson_id"] == lesson["id"] else None
    request_id = fresh["pending_request_id"] if operation == "restore" else None
    if request_id:
        _record_event(plan_id, "restore", "resume", lesson_id=lesson["id"],
                      message="继续查询备选恢复请求", request_id=request_id)
    else:
        if operation:
            _clear_pending(plan_id)
        _record_event(plan_id, "restore", "started", lesson_id=lesson["id"], message="第一志愿未选中，恢复备选")
        request_id = _submit(session, token, row["student_assoc"], row["turn_id"], lesson["request"])
        _set_pending(plan_id, lesson["id"], request_id, "restore")
        _record_event(plan_id, "restore", "accepted", lesson_id=lesson["id"],
                      message="备选恢复请求已受理", request_id=request_id)
    result = _wait_result(session, token, row["student_assoc"], request_id, "restore")
    if result.get("success") in (True, 1, "1", "true"):
        _record_event(plan_id, "restore", "success", lesson_id=lesson["id"],
                      message="备选已恢复，继续监控第一志愿", request_id=request_id)
        _succeed(row, session, lesson, request_id)
        return

    message = _error_message(result)
    _clear_pending(plan_id)
    _record_event(plan_id, "restore", "rejected", lesson_id=lesson["id"], message=message, request_id=request_id)
    school_selected = _school_selected_ids(session, token, row["student_assoc"], row["turn_id"])
    payload = _payload(row)
    lessons = payload.get("lessons") or []
    if lesson["id"] in school_selected:
        _succeed(row, session, lesson, request_id)
        return
    if lessons and lessons[0]["id"] in school_selected:
        _succeed(row, session, lessons[0], request_id)
        return
    detail = f"第一志愿未选中（{first_error}）；" if first_error else ""
    _finish(plan_id, "failed", message=(
        f"{detail}备选 {lesson['name']} 恢复失败：{message}。"
        "当前可能两门都未选中，请立即到学校选课系统核对并手动处理"
    ))


def _execute_guarded(row) -> None:
    plan_id, uid = row["id"], row["user_id"]
    payload = _payload(row)
    lessons = payload.get("lessons") or []
    student_id, turn_id = row["student_assoc"], row["turn_id"]
    session = _session(uid)
    getattr(session, "enable_selection_burst", lambda: None)()
    try:
        if not lessons:
            raise SelectionError("抢课计划没有目标课程", 409)
        session, token = _token(uid, session)
        while (remaining := row["start_at"] - db.now()) > 0:
            time.sleep(min(remaining, 0.5))
        _touch_running(plan_id)
        stop, selected, school_selected = _reconcile(row, session, token, lessons)
        if stop:
            return
        fresh = db.connect().execute("SELECT * FROM selection_plans WHERE id=?", (plan_id,)).fetchone()
        recovery_id = fresh["recovery_lesson_id"]
        pending_first = bool(lessons and fresh["pending_lesson_id"] == lessons[0]["id"]
                             and fresh["pending_operation"] == "add" and fresh["pending_request_id"])
        if payload.get("monitor_first") and recovery_id is not None and not pending_first:
            fallback = next((lesson for lesson in lessons[1:] if lesson["id"] == recovery_id), None)
            if not fallback:
                raise SelectionError("备选恢复信息异常，请到学校选课系统核对", 409)
            _restore_fallback(row, session, token, fallback)
            return

        if payload.get("monitor_first"):
            fallback = next((lesson for lesson in lessons[1:] if lesson["id"] in school_selected), None)
            pending_drop = next((lesson for lesson in lessons[1:]
                                 if fresh["pending_lesson_id"] == lesson["id"]
                                 and fresh["pending_operation"] in ("drop_predicate", "drop")
                                 and fresh["pending_request_id"]), None)
            if pending_drop:
                if not _drop_fallback(row, session, token, pending_drop):
                    return
                school_selected = _school_selected_ids(session, token, student_id, turn_id)
                if pending_drop["id"] in school_selected:
                    _retry(plan_id, "等待教务系统确认备选已退选")
                    return
            elif fallback:
                if not payload.get("auto_drop"):
                    _retry(plan_id, "旧监控计划不会自动退课；请取消后重新设置并明确授权自动退备选")
                    return
                if not _first_choice_has_vacancy(row, session, token, lessons[0]):
                    _retry(plan_id, "第一志愿暂无空位或空位数据暂不可读，备选保持不变")
                    return
                _record_event(plan_id, "poll", "accepted", lesson_id=lessons[0]["id"],
                              message="检测到第一志愿空位，准备退备选")
                if not _drop_fallback(row, session, token, fallback):
                    return
                school_selected = _school_selected_ids(session, token, student_id, turn_id)
                if fallback["id"] in school_selected:
                    _retry(plan_id, "等待教务系统确认备选已退选")
                    return
            fresh = db.connect().execute("SELECT * FROM selection_plans WHERE id=?", (plan_id,)).fetchone()
            for fallback in lessons[1:]:
                if fallback["id"] in _selected_ids(fresh) and fallback["id"] not in school_selected:
                    _record_drop(row, fallback, track_recovery=False)

        fresh = db.connect().execute("SELECT * FROM selection_plans WHERE id=?", (plan_id,)).fetchone()
        pending_id = row["pending_lesson_id"]
        if _mode(payload) == "multiple":
            ordered = [lesson for lesson in lessons if lesson["id"] not in selected]
        elif fresh and _monitoring(fresh):
            ordered = lessons[:1]
        else:
            ordered = lessons
        if pending_id is not None:
            pending = next((lesson for lesson in ordered if lesson["id"] == pending_id), None)
            if pending and row["pending_request_id"]:
                ordered = [pending] + [lesson for lesson in ordered if lesson["id"] != pending_id]
                _record_event(plan_id, "poll", "resume", lesson_id=pending_id,
                              message="继续查询上次未确认的请求", request_id=row["pending_request_id"])
            else:
                _clear_pending(plan_id)

        errors = []
        for lesson in ordered:
            lesson_id = lesson["id"]
            if _mode(payload) == "multiple":
                fresh = db.connect().execute("SELECT selected_lesson_id,selected_lesson_ids FROM selection_plans WHERE id=?",
                                            (plan_id,)).fetchone()
                if fresh and lesson_id in _selected_ids(fresh):
                    continue
            request_id = row["pending_request_id"] if lesson_id == pending_id else None
            try:
                for attempt in range(FINAL_RETRIES):
                    _touch_running(plan_id)
                    try:
                        if request_id is None:
                            _record_event(plan_id, "submit", "started", lesson_id=lesson_id, message="提交选课请求")
                            request_id = _submit(session, token, student_id, turn_id, lesson["request"])
                            _set_pending(plan_id, lesson_id, request_id)
                            _record_event(plan_id, "submit", "accepted", lesson_id=lesson_id,
                                          message="学校已受理，等待处理结果", request_id=request_id)
                        result = _wait_result(session, token, student_id, request_id)
                        if result.get("success") in (True, 1, "1", "true"):
                            if _succeed(row, session, lesson, request_id) != "running":
                                return
                            request_id = None
                            break
                        _clear_pending(plan_id)
                        raise SelectionFailed(_error_message(result), _capacity_error(_error_message(result)))
                    except jwxt.SessionExpired:
                        session, token = _token(uid, session)
                        stop, reconciled, _ = _reconcile(row, session, token, lessons, request_id)
                        if stop:
                            return
                        if lesson_id in reconciled:
                            request_id = None
                            break
                        if attempt + 1 >= FINAL_RETRIES:
                            raise SelectionUncertain("学校登录态多次中断，请求结果待确认；将自动续查") from None
                    except (requests.RequestException, SelectionError) as error:
                        if isinstance(error, SelectionError) and not error.retryable:
                            _clear_pending(plan_id)
                            message = str(error)
                            raise SelectionFailed(message, _capacity_error(message)) from None
                        stop, reconciled, _ = _reconcile(row, session, token, lessons, request_id)
                        if stop:
                            return
                        if lesson_id in reconciled:
                            request_id = None
                            break
                        if attempt + 1 >= FINAL_RETRIES:
                            detail = _short_message(str(error), type(error).__name__)
                            raise SelectionUncertain(
                                f"学校网络或服务异常（{type(error).__name__}）：{detail}；请求结果待确认，将自动续查"
                            ) from None
                        time.sleep(0.5)
            except SelectionFailed as error:
                message = f"{lesson['name']}：{error}"
                _record_event(plan_id, "result", "retryable" if error.retryable else "rejected",
                              lesson_id=lesson_id, message=str(error), request_id=request_id)
                log.info("selection plan=%s lesson=%s rejected retryable=%s: %s",
                         plan_id, lesson_id, error.retryable, error)
                fresh = db.connect().execute("SELECT * FROM selection_plans WHERE id=?", (plan_id,)).fetchone()
                recovery_id = fresh["recovery_lesson_id"]
                if (payload.get("auto_drop") and lessons and lesson_id == lessons[0]["id"]
                        and recovery_id is not None):
                    fallback = next((item for item in lessons[1:] if item["id"] == recovery_id), None)
                    if not fallback:
                        raise SelectionError("备选恢复信息异常，请到学校选课系统核对", 409)
                    _restore_fallback(row, session, token, fallback, str(error))
                    return
                errors.append(message)
        summary = "；".join(errors) or "目标课程暂未选中"
        _retry(plan_id, f"{summary}；将持续自动重试直到选中或批次结束")
    finally:
        try:
            _save_session(uid, session)
        except Exception as error:
            log.warning("selection plan=%s session save failed: %s", plan_id, type(error).__name__)


def run_due() -> int:
    now = db.now()
    stale_rows = db.connect().execute("SELECT * FROM selection_plans WHERE status='running' AND started_at<?",
                                     (now - 300,)).fetchall()
    for stale in stale_rows:
        status = "monitoring" if _monitoring(stale) else "scheduled"
        with db.tx() as c:
            c.execute("UPDATE selection_plans SET status=? WHERE id=? AND status='running'", (status, stale["id"]))
    if stale_rows:
        log.warning("recovered %s stale selection plans", len(stale_rows))
    rows = db.connect().execute("""SELECT p.*,u.selection_assistant_last_seen,u.selection_assistant_features
                                FROM selection_plans p JOIN users u ON u.id=p.user_id
                                WHERE p.status='scheduled' AND p.start_at<=? AND p.end_at>=?
                                AND (p.next_attempt_at IS NULL OR p.next_attempt_at<=?)
                                ORDER BY p.start_at,p.id LIMIT 100""",
                                (now + PREPARE_SECONDS, now, now)).fetchall()
    count = 0
    for row in rows:
        if _stop.is_set():
            break
        online = row["selection_assistant_last_seen"] is not None and row["selection_assistant_last_seen"] >= now - ASSISTANT_ONLINE_SECONDS
        if online:
            try:
                features = set(json.loads(row["selection_assistant_features"] or "[]"))
            except (TypeError, ValueError):
                features = set()
            if not (_required_features(_payload(row)) - features):
                continue
        if enqueue(row["id"]):
            count += 1
    return count


def _loop() -> None:
    while not _stop.wait(0.25):
        try:
            run_due()
        except Exception as error:
            log.error("selection scheduler failed: %s", type(error).__name__)


def start() -> None:
    global _thread, _executor
    _stop.clear()
    if getattr(_executor, "_shutdown", False):
        _executor = ThreadPoolExecutor(max_workers=WORKERS, thread_name_prefix="course-select")
    if _thread is None or not _thread.is_alive():
        _thread = threading.Thread(target=_loop, name="course-selection", daemon=True)
        _thread.start()


def stop() -> None:
    _stop.set()
    if _thread:
        _thread.join(timeout=1)
    _executor.shutdown(wait=False, cancel_futures=True)
