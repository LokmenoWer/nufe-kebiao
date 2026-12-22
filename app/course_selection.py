"""新选课系统：志愿计划、到点直发最终选课请求与结果查询。"""
from __future__ import annotations

import json
import logging
import re
import sqlite3
import threading
import time
from concurrent.futures import CancelledError, ThreadPoolExecutor
from typing import Any
from urllib.parse import parse_qs, urlparse

import requests

from . import config, crypto, db, jwxt, node_alerts, node_client, node_selection, polite, service, vpn
from .core.state import preserve, preserve_value
from .polite import PoliteSession, dump_cookies, load_cookies
from .selection import clock, race, store
from .selection.models import (
    API_BASE,
    ASSISTANT_ONLINE_SECONDS,
    ENTRY_URL,
    FINAL_RETRIES,
    MAX_EVENTS,
    MAX_LESSONS,
    PREPARE_SECONDS,
    RESULT_POLL_SECONDS,
    RESULT_POLLS,
    RETRY_SECONDS,
    STD_COUNT_BATCH,
    TZ,
    WORKERS,
    SelectionError,
    SelectionFailed,
    SelectionUncertain,
)
from .selection.parser import (
    capacity_error as _capacity_error,
)
from .selection.parser import (
    error_message as _error_message,
)
from .selection.parser import (
    extract_plan_course_ids as _extract_plan_course_ids,
)
from .selection.parser import (
    extract_retake_course_ids as _extract_retake_course_ids,
)
from .selection.parser import (
    format_add_request_curl,
)
from .selection.parser import (
    int_id as _int_id,
)
from .selection.parser import (
    parse_lesson as _lesson,
)
from .selection.parser import (
    resolve_target_scopes as _resolve_target_scopes,
)
from .selection.parser import (
    short_message as _short_message,
)
from .selection.parser import (
    taken_count as _taken_count,
)
from .selection.parser import (
    turn_from_raw as _turn_from_raw,
)
from .selection.parser import (
    turn_tabs as _turn_tabs,
)
from .selection.parser import (
    upstream_message as _upstream_message,
)
from .selection.store import (
    decrypt_payload as _payload,
)
from .selection.store import (
    is_monitoring as _monitoring,
)
from .selection.store import (
    plan_mode as _mode,
)
from .selection.store import (
    record_event as _record_event,
)
from .selection.store import (
    required_features as _required_features,
)
from .selection.store import (
    result_text as _result_text,
)
from .selection.store import (
    selected_ids as _selected_ids,
)
from .selection.store import (
    serialize_plan as _plan,
)
from .selection.store import (
    target_count as _target_count,
)

log = logging.getLogger("kebiao.course_selection")

__all__ = [
    "API_BASE",
    "ASSISTANT_ONLINE_SECONDS",
    "ENTRY_URL",
    "FINAL_RETRIES",
    "MAX_EVENTS",
    "MAX_LESSONS",
    "PREPARE_SECONDS",
    "RESULT_POLLS",
    "RESULT_POLL_SECONDS",
    "RETRY_SECONDS",
    "STD_COUNT_BATCH",
    "TZ",
    "WORKERS",
    "SelectionError",
    "SelectionFailed",
    "SelectionUncertain",
    "add_request_curl",
    "cancel_plan",
    "enqueue",
    "entry_token",
    "format_add_request_curl",
    "lesson_counts",
    "lessons",
    "plans",
    "run_due",
    "save_plan",
    "start",
    "stop",
    "turns",
]


def entry_token(session: PoliteSession) -> str:
    sent = db.now()
    r = jwxt._check(session.get(ENTRY_URL))
    match = re.search(
        r"(?:https://jwxt\.nufe\.edu\.cn|https://vpn\.nufe\.edu\.cn/web/1/https/0/jwxt\.nufe\.edu\.cn)"
        r"/course-selection/\?token=[^'\"<> ]+",
        r.text,
    )
    if not match:
        raise SelectionError("选课入口结构已变化，请稍后再试", 502)
    token = parse_qs(urlparse(match.group(0)).query).get("token", [""])[0]
    if not 100 <= len(token) <= 4096 or len(token.split(".")) != 3:
        raise SelectionError("选课令牌格式异常，请稍后再试", 502)
    clock.observe(r, sent)
    return token


def _api(
    session: PoliteSession,
    token: str,
    method: str,
    path: str,
    *,
    payload: Any = None,
    params: Any = None,
) -> Any:
    sent = db.now()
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
            error_body: Any = r.json()
        except ValueError:
            error_body = r.text[:500]
        detail = _short_message(_upstream_message(error_body), "学校未返回具体原因")
        retryable = r.status_code in (408, 425, 429) or r.status_code >= 500
        raise SelectionError(f"学校选课接口返回 {r.status_code}：{detail}", 503 if retryable else 502, retryable=retryable)
    try:
        body = r.json()
    except ValueError:
        raise SelectionError("学校选课接口返回了非 JSON 内容", 502, retryable=True) from None
    if not isinstance(body, dict):
        raise SelectionError("学校选课接口格式异常", 502, retryable=True)
    if body.get("result") not in (0, False, None, "0"):
        raise SelectionError(_short_message(_upstream_message(body), "学校选课系统拒绝了请求"))
    if method == "GET":
        clock.observe(r, sent)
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
        c.execute(
            "UPDATE users SET enc_cookies=? WHERE id=?",
            (crypto.encrypt_json(dump_cookies(session), "cookies", uid), uid),
        )


def _token(uid: int, session: PoliteSession) -> tuple[PoliteSession, str]:
    try:
        return session, entry_token(session)
    except jwxt.SessionExpired:
        pass
    if service._renew_with_tgc(session, uid):
        return session, entry_token(session)
    if config.SCHOOL_NODE_WORKER:
        raise SelectionError("学校登录态已失效，请重新登录后再试", 401)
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


def _students(session: PoliteSession, token: str) -> list[dict[str, Any]]:
    data = _api(session, token, "GET", "/students") or []
    if not isinstance(data, list):
        return []
    return [
        {"id": int(s["id"]), "code": str(s.get("code") or "")}
        for s in data
        if isinstance(s, dict) and isinstance(s.get("id"), int)
    ]


def _require_student(session: PoliteSession, token: str, student_id: int) -> None:
    if student_id not in {student["id"] for student in _students(session, token)}:
        raise SelectionError("该学生不在当前学校账号下", 403)


def _turn(session: PoliteSession, token: str, student_id: int, turn_id: int) -> dict[str, Any] | None:
    data = _api(session, token, "GET", f"/open-turns/{student_id}") or []
    for raw in data if isinstance(data, list) else []:
        if isinstance(raw, dict) and raw.get("id") == turn_id:
            return _turn_from_raw(raw, student_id)
    return None


def turns(uid: int) -> dict[str, Any]:
    session = _session(uid)
    session, token = _token(uid, session)
    students = _students(session, token)
    items: list[dict[str, Any]] = []
    for student in students:
        data = _api(session, token, "GET", f"/open-turns/{student['id']}") or []
        items.extend(
            item
            for raw in (data if isinstance(data, list) else [])
            if isinstance(raw, dict) and (item := _turn_from_raw(raw, student["id"]))
        )
    _save_session(uid, session)
    return {"students": students, "turns": items, "plans": plans(uid), "server_time": db.now()}


def _query_lessons_raw(
    session: PoliteSession,
    token: str,
    student_id: int,
    turn_id: int,
    semester_id: int,
    *,
    ids: list[int] | None = None,
    flag: str | None = None,
    campus_id: int | None = None,
    in_program: bool | None = None,
    program_id: int | None = None,
    page_size: int = MAX_LESSONS,
) -> tuple[list[dict[str, Any]], int]:
    base_payload: dict[str, Any] = {
        "turnId": turn_id, "studentId": student_id, "semesterId": semester_id,
        "pageNo": 1, "pageSize": page_size, "canSelect": 1,
        **{k: v for k, v in (("flag", flag), ("campusId", campus_id), ("inProgram", in_program), ("programId", program_id)) if v is not None},
    }
    if ids is not None:
        return _query_lessons_by_ids(session, token, student_id, turn_id, base_payload, ids)
    data = _api(session, token, "POST", f"/query-lesson/{student_id}/{turn_id}", payload=base_payload) or {}
    raw_items = [item for item in data.get("lessons") or [] if isinstance(item, dict)]
    total = int((data.get("pageInfo") or {}).get("totalRows") or len(raw_items))
    return raw_items, total


def _query_lessons_by_ids(
    session: PoliteSession,
    token: str,
    student_id: int,
    turn_id: int,
    base_payload: dict[str, Any],
    ids: list[int],
) -> tuple[list[dict[str, Any]], int]:
    unique_ids = list(dict.fromkeys(ids))
    if not unique_ids:
        return [], 0
    raw_items: list[dict[str, Any]] = []
    seen: set[int] = set()
    total = 0
    for offset in range(0, len(unique_ids), MAX_LESSONS):
        batch = unique_ids[offset:offset + MAX_LESSONS]
        data = _api(session, token, "POST", f"/query-lesson/{student_id}/{turn_id}", payload={**base_payload, "ids": batch}) or {}
        batch_lessons = [item for item in data.get("lessons") or [] if isinstance(item, dict)]
        for item in batch_lessons:
            lid = _int_id(item.get("id"))
            if lid is not None and lid not in seen:
                seen.add(lid)
                raw_items.append(item)
        total += int((data.get("pageInfo") or {}).get("totalRows") or len(batch_lessons))
    return raw_items[:MAX_LESSONS], total


def _simplest_lessons(session: PoliteSession, token: str, turn_id: int) -> list[dict[str, Any]] | None:
    try:
        data = _api(session, token, "GET", f"/simplest-lessons/{turn_id}")
    except (requests.RequestException, SelectionError) as error:
        log.info("simplest-lessons unavailable for turn=%s: %s", turn_id, type(error).__name__)
        return None
    return data if isinstance(data, list) else None


def _default_campus_id(session: PoliteSession, token: str, turn_id: int, options: dict[str, Any]) -> int | None:
    campus_id = _int_id(options.get("campusId"))
    if campus_id is None:
        return None
    try:
        cond = _api(session, token, "GET", f"/query-condition/{turn_id}")
    except (requests.RequestException, SelectionError) as error:
        log.info("query-condition unavailable for turn=%s: %s", turn_id, type(error).__name__)
        return campus_id
    if isinstance(cond, dict) and isinstance(cond.get("campuses"), list) and cond["campuses"]:
        valid = {_int_id(c.get("id")) for c in cond["campuses"] if isinstance(c, dict)}
        return campus_id if campus_id in valid else None
    return campus_id


def _lessons_by_course_ids(
    session: PoliteSession,
    token: str,
    student_id: int,
    turn_id: int,
    semester_id: int,
    course_ids: list[int],
    simplest: list[dict[str, Any]] | None,
    *,
    campus_id: int | None = None,
) -> tuple[list[dict[str, Any]], int]:
    if not course_ids:
        return [], 0
    course_set = set(course_ids)
    if simplest is not None:
        if not simplest:
            return [], 0
        if any(isinstance(item, dict) and _int_id(item.get("courseId")) is not None for item in simplest):
            matched_ids = list(dict.fromkeys(
                lid
                for item in simplest
                if isinstance(item, dict)
                and _int_id(item.get("courseId")) in course_set
                and (lid := _int_id(item.get("id"))) is not None
            ))
            if not matched_ids:
                return [], 0
            return _query_lessons_raw(session, token, student_id, turn_id, semester_id, ids=matched_ids)
    raws, _ = _query_lessons_raw(session, token, student_id, turn_id, semester_id, campus_id=campus_id)
    filtered = [raw for raw in raws if _int_id((raw.get("course") or {}).get("id")) in course_set]
    return filtered, len(filtered)


class _TurnScopeFetcher:
    """Lazy per-turn cache for querying one or more course-selection scope tabs."""

    def __init__(
        self,
        session: PoliteSession,
        token: str,
        student_id: int,
        turn_id: int,
        semester_id: int,
        options: dict[str, Any],
        multi_scope: bool,
    ) -> None:
        self.session = session
        self.token = token
        self.student_id = student_id
        self.turn_id = turn_id
        self.semester_id = semester_id
        self.options = options
        self.multi_scope = multi_scope
        self._simplest_loaded = False
        self._simplest: list[dict[str, Any]] | None = None
        self._major_plan_loaded = False
        self._major_plan: Any = None
        self._campus_loaded = False
        self._campus_id: int | None = None

    def simplest(self) -> list[dict[str, Any]] | None:
        if not self._simplest_loaded:
            self._simplest = _simplest_lessons(self.session, self.token, self.turn_id)
            self._simplest_loaded = True
        return self._simplest

    def major_plan(self) -> Any:
        if not self._major_plan_loaded:
            self._major_plan = _api(self.session, self.token, "GET", f"/major-plan/{self.turn_id}/{self.student_id}")
            self._major_plan_loaded = True
        return self._major_plan

    def campus_id(self) -> int | None:
        if not self._campus_loaded:
            self._campus_id = _default_campus_id(self.session, self.token, self.turn_id, self.options)
            self._campus_loaded = True
        return self._campus_id

    def fetch(self, target: str) -> tuple[list[dict[str, Any]], int] | None:
        if target == "plan":
            return self._fetch_plan()
        if target == "public":
            return _query_lessons_raw(self.session, self.token, self.student_id, self.turn_id, self.semester_id, flag="PUBLIC")
        if target == "retake":
            retake_data = _api(self.session, self.token, "GET", f"/repaired-courses/{self.turn_id}/{self.student_id}") or []
            course_ids = _extract_retake_course_ids(retake_data, include_substitute=bool(self.options.get("substituteCourseRetake")))
            return _lessons_by_course_ids(self.session, self.token, self.student_id, self.turn_id, self.semester_id, course_ids, self.simplest(), campus_id=self.campus_id())
        if target == "cross":
            return self._fetch_cross()
        return _query_lessons_raw(self.session, self.token, self.student_id, self.turn_id, self.semester_id, campus_id=self.campus_id())

    def _fetch_plan(self) -> tuple[list[dict[str, Any]], int] | None:
        try:
            plan_data = self.major_plan()
        except (requests.RequestException, SelectionError) as error:
            log.warning("major-plan unavailable for turn=%s: %s", self.turn_id, type(error).__name__)
            if self.multi_scope:
                return None
            return _query_lessons_raw(self.session, self.token, self.student_id, self.turn_id, self.semester_id, campus_id=self.campus_id())
        course_ids, _ = _extract_plan_course_ids(plan_data)
        return _lessons_by_course_ids(self.session, self.token, self.student_id, self.turn_id, self.semester_id, course_ids, self.simplest(), campus_id=self.campus_id())

    def _fetch_cross(self) -> tuple[list[dict[str, Any]], int]:
        program_id = None
        try:
            _, program_id = _extract_plan_course_ids(self.major_plan())
        except (requests.RequestException, SelectionError) as error:
            log.info("major-plan programId unavailable for cross turn=%s: %s", self.turn_id, type(error).__name__)
        return _query_lessons_raw(self.session, self.token, self.student_id, self.turn_id, self.semester_id, in_program=False, program_id=program_id)


def _fetch_turn_options(session: PoliteSession, token: str, student_id: int, turn_id: int) -> tuple[dict[str, Any], dict[str, Any], int, set[int]]:
    options = _api(session, token, "GET", f"/{student_id}/turn/{turn_id}/select") or {}
    semester = options.get("semester") or {}
    semester_id = _int_id(semester.get("id"))
    if semester_id is None:
        raise SelectionError("选课批次缺少学期信息", 502)
    selected = _school_selected_ids(session, token, student_id, turn_id)
    return options, semester, semester_id, selected


def _merge_scope_lessons(scope_results: list[tuple[list[dict[str, Any]], int]], selected: set[int]) -> tuple[list[dict[str, Any]], int]:
    items: list[dict[str, Any]] = []
    seen: set[int] = set()
    for raws, _ in scope_results:
        for raw in raws:
            item = _lesson(raw, selected)
            if item and item["id"] not in seen:
                seen.add(item["id"])
                items.append(item)
    overflow = max(0, len(items) - MAX_LESSONS)
    trimmed = items[:MAX_LESSONS]
    total = len(trimmed) + overflow + sum(max(0, t - len(raws)) for raws, t in scope_results)
    return trimmed, total


def _lessons(session: PoliteSession, token: str, student_id: int, turn_id: int, *, scope: str | None = None) -> dict[str, Any]:
    options, semester, semester_id, selected = _fetch_turn_options(session, token, student_id, turn_id)
    tabs = _turn_tabs(options)
    target_scopes, active_scope = _resolve_target_scopes([t["id"] for t in tabs], scope)
    fetcher = _TurnScopeFetcher(session, token, student_id, turn_id, semester_id, options, len(target_scopes) > 1)
    scope_results = [res for target in target_scopes if (res := fetcher.fetch(target)) is not None]
    lessons_list, total = _merge_scope_lessons(scope_results, selected)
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
        "selected_lesson_ids": sorted(item["id"] for item in lessons_list if item["selected"]),
        "total": total,
        "truncated": total > len(lessons_list),
        "tabs": tabs,
        "active_scope": active_scope,
    }


def _collect_allowed_course_ids(
    session: PoliteSession,
    token: str,
    student_id: int,
    turn_id: int,
    semester_id: int,
    options: dict[str, Any],
    tab_ids: set[str],
    lesson_ids: list[int],
) -> tuple[set[int], set[int], bool]:
    allowed_course_ids: set[int] = set()
    public_ids: set[int] = set()
    incomplete = False
    checks = (
        ("plan", lambda: allowed_course_ids.update(_extract_plan_course_ids(_api(session, token, "GET", f"/major-plan/{turn_id}/{student_id}"))[0])),
        ("retake", lambda: allowed_course_ids.update(_extract_retake_course_ids(_api(session, token, "GET", f"/repaired-courses/{turn_id}/{student_id}") or [], include_substitute=bool(options.get("substituteCourseRetake"))))),
        ("public", lambda: public_ids.update(lid for r in _query_lessons_raw(session, token, student_id, turn_id, semester_id, ids=lesson_ids, flag="PUBLIC")[0] if (lid := _int_id(r.get("id"))) is not None)),
    )
    for tab, fn in checks:
        if tab not in tab_ids:
            continue
        try:
            fn()
        except (requests.RequestException, SelectionError) as error:
            log.warning("%s check skipped for turn=%s: %s", tab, turn_id, type(error).__name__)
            incomplete = True
    return allowed_course_ids, public_ids, incomplete


def _lookup_plan_lessons(
    session: PoliteSession, token: str, student_id: int, turn_id: int, lesson_ids: list[int], *, include_turn: bool = False,
) -> dict[str, Any]:
    options, _semester, semester_id, selected = _fetch_turn_options(session, token, student_id, turn_id)
    tabs = [t["id"] for t in _turn_tabs(options)]
    tab_ids = set(tabs)
    items: list[dict[str, Any]] = []
    lookup_ids = lesson_ids
    if include_turn:
        # selected-lessons 会返回整学期的课程。保存时记录批次教学班，开抢时无需再查目录。
        scopes = ["all"] if "all" in tab_ids else tabs or ["default"]
        fetcher = _TurnScopeFetcher(session, token, student_id, turn_id, semester_id, options, len(scopes) > 1)
        results = [res for scope in scopes if (res := fetcher.fetch(scope)) is not None]
        items, total = _merge_scope_lessons(results, selected)
        lookup_ids = []
        if total > len(items):
            # 大批次的目录可能截断，单独核实缺失的志愿和已选教学班。
            seen = {item["id"] for item in items}
            lookup_ids = sorted((set(lesson_ids) | selected) - seen)
    if lookup_ids:
        only_public = tab_ids == {"public"}
        raws, _ = _query_lessons_raw(
            session, token, student_id, turn_id, semester_id, ids=lookup_ids, flag="PUBLIC" if only_public else None,
        )
        matches = [item for raw in raws if (item := _lesson(raw, selected))]
        if tab_ids and not tab_ids.intersection({"all", "cross"}) and not only_public:
            allowed, public_ids, incomplete = _collect_allowed_course_ids(
                session, token, student_id, turn_id, semester_id, options, tab_ids, lookup_ids,
            )
            if not incomplete:
                matches = [item for item in matches if item["id"] in public_ids or item.get("course_id") in allowed]
        items.extend(matches)
    turn_ids = {item["id"] for item in items}
    return {
        "semester_id": semester_id, "lessons": items,
        "turn_lesson_ids": sorted(turn_ids), "selected_lesson_ids": sorted(selected & turn_ids),
    }


def lessons(uid: int, student_id: int, turn_id: int, *, scope: str | None = None) -> dict[str, Any]:
    session = _session(uid)
    session, token = _token(uid, session)
    _require_student(session, token, student_id)
    turn = _turn(session, token, student_id, turn_id)
    if not turn:
        raise SelectionError("选课批次不存在或当前账号不可见", 404)
    result = _lessons(session, token, student_id, turn_id, scope=scope)
    _save_session(uid, session)
    return {**result, "turn": turn}


def _cookie_header(session: PoliteSession, url: str) -> str:
    cookies = getattr(session, "cookies", None)
    if cookies is None:
        return ""
    return requests.cookies.get_cookie_header(cookies, requests.Request("POST", url).prepare()) or ""


def add_request_curl(
    uid: int,
    student_id: int,
    turn_id: int,
    lesson_id: int,
    *,
    schedule_group_id: int | None = None,
    course_pack: int | None = None,
) -> dict[str, str]:
    session = _session(uid)
    session, token = _token(uid, session)
    _save_session(uid, session)
    url = API_BASE + "/add-request"
    command = format_add_request_curl(
        student_id, turn_id, lesson_id, token=token,
        schedule_group_id=schedule_group_id, course_pack=course_pack,
        cookie_header=_cookie_header(session, url),
    )
    return {"curl": command, "url": url, "method": "POST"}


def _plan_or_fallback(row: sqlite3.Row) -> dict[str, Any]:
    try:
        return _plan(row)
    except SelectionError:
        return {"id": row["id"], "turn_id": row["turn_id"], "status": "failed", "last_error": "计划数据无法读取，请删除后重新设置"}


def plans(uid: int) -> list[dict[str, Any]]:
    rows = db.connect().execute("SELECT * FROM selection_plans WHERE user_id=? ORDER BY updated_at DESC", (uid,)).fetchall()
    return [_plan_or_fallback(row) for row in rows]


def _validate_plan_options(lesson_ids: list[int], mode: str, monitor_first: bool, auto_drop: bool) -> None:
    if mode not in ("single", "multiple", "race"):
        raise SelectionError("选课模式不正确")
    if auto_drop and not monitor_first:
        raise SelectionError("自动退课授权与第一志愿监控状态不一致")
    if mode != "single" and monitor_first:
        raise SelectionError("第一志愿换课监控仅支持单门模式")
    if not 1 <= len(lesson_ids) <= 10 or len(set(lesson_ids)) != len(lesson_ids):
        raise SelectionError("请选择 1–10 门不重复课程")
    if mode == "race" and len(lesson_ids) < 2:
        raise SelectionError("并行抢一门需要至少 2 个志愿")


def _build_chosen_lessons(catalog_lessons: list[dict[str, Any]], lesson_ids: list[int]) -> list[dict[str, Any]]:
    by_id = {x["id"]: x for x in catalog_lessons}
    chosen: list[dict[str, Any]] = []
    for lesson_id in lesson_ids:
        lesson = by_id.get(lesson_id)
        if not lesson:
            raise SelectionError(f"志愿 {lesson_id} 不在本批次可选课程中")
        if lesson["selected"]:
            raise SelectionError(f"{lesson['name']} 已在教务系统中选中，无需重复抢课")
        if lesson["course_pack"]:
            raise SelectionError("课程包请到学校选课系统操作")
        request_dto: dict[str, Any] = {"lessonAssoc": lesson["id"], "virtualCost": None}
        if lesson["schedule_group_id"] is not None:
            request_dto["scheduleGroupAssoc"] = lesson["schedule_group_id"]
        chosen.append({
            "id": lesson["id"], "code": lesson["code"], "name": lesson["name"],
            "teachers": lesson["teachers"], "time": lesson["time"], "limit_count": lesson["limit_count"],
            "request": request_dto,
        })
    return chosen


def save_plan(
    uid: int,
    student_id: int,
    turn_id: int,
    lesson_ids: list[int],
    mode: str = "single",
    monitor_first: bool = False,
    auto_drop: bool = False,
) -> dict[str, Any]:
    _validate_plan_options(lesson_ids, mode, monitor_first, auto_drop)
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
    limit_count = max(1, turn["limit_count"]) if mode in ("multiple", "race") else None
    if mode == "race" and not turn.get("limit_count_known", True):
        # 展示用的默认值 1 不代表学校确实只允许选一门。
        limit_count = None
    catalog = _lookup_plan_lessons(session, token, student_id, turn_id, lesson_ids, include_turn=limit_count is not None)
    remaining = limit_count - len(catalog["selected_lesson_ids"]) if limit_count is not None else 1
    if remaining <= 0:
        raise SelectionError(f"本批次已选满 {limit_count} 门课程，无需重复抢课")
    chosen = _build_chosen_lessons(catalog["lessons"], lesson_ids)
    payload = {
        "turn_name": turn["name"], "lessons": chosen, "mode": mode,
        "limit_count": limit_count, "target_count": remaining if mode == "multiple" else 1,
        "monitor_first": bool(monitor_first), "auto_drop": bool(auto_drop),
    }
    if limit_count is not None:
        payload["turn_lesson_ids"] = catalog["turn_lesson_ids"]
    _upsert_plan(uid, student_id, turn_id, catalog["semester_id"], turn, payload)
    _save_session(uid, session)
    row = db.connect().execute("SELECT * FROM selection_plans WHERE user_id=? AND turn_id=?", (uid, turn_id)).fetchone()
    return _plan(row, payload)


def _upsert_plan(uid: int, student_id: int, turn_id: int, semester_id: int, turn: dict[str, Any], payload: dict[str, Any]) -> None:
    now = db.now()
    with node_selection.edit(uid, turn_id=turn_id) as c:
        existing = c.execute("SELECT id,status,pending_request_id FROM selection_plans WHERE user_id=? AND turn_id=?", (uid, turn_id)).fetchone()
        if existing and existing["status"] in ("running", "monitoring"):
            raise SelectionError("计划正在执行或监控中，不能修改", 409)
        if existing and (existing["pending_request_id"] or store.race_pending(existing["id"])):
            raise SelectionError("上一选课请求仍待学校确认，暂时不能修改志愿", 409)
        c.execute(
            """INSERT INTO selection_plans(
                   user_id,student_assoc,turn_id,semester_id,start_at,end_at,payload_json,
                   status,attempts,selected_lesson_id,result_text,last_error,created_at,updated_at,
                   started_at,finished_at)
               VALUES(?,?,?,?,?,?,?,'scheduled',0,NULL,NULL,NULL,?,?,NULL,NULL)
               ON CONFLICT(user_id,turn_id) DO UPDATE SET
                   student_assoc=excluded.student_assoc,semester_id=excluded.semester_id,
                   start_at=excluded.start_at,trigger_at=NULL,end_at=excluded.end_at,payload_json=excluded.payload_json,
                   status='scheduled',executor=NULL,direct_backup=0,attempts=0,selected_lesson_id=NULL,selected_lesson_ids='[]',
                   result_text=NULL,last_error=NULL,updated_at=excluded.updated_at,started_at=NULL,
                   finished_at=NULL,next_attempt_at=NULL,pending_lesson_id=NULL,pending_request_id=NULL,
                   pending_operation=NULL,monitor_started=0,recovery_lesson_id=NULL,race_uncertain=0""",
            (uid, student_id, turn_id, semester_id, turn["start_at"], turn["end_at"], crypto.encrypt_json(payload, "selection_plan", uid), now, now),
        )
        c.execute("DELETE FROM selection_events WHERE plan_id=(SELECT id FROM selection_plans WHERE user_id=? AND turn_id=?)", (uid, turn_id))
        c.execute("UPDATE users SET selection_assistant_sync_seq=selection_assistant_sync_seq+1 WHERE id=?", (uid,))


def cancel_plan(uid: int, plan_id: int) -> None:
    with node_selection.edit(uid, plan_id=plan_id) as c:
        changed = c.execute(
            """UPDATE selection_plans SET status='cancelled',updated_at=?,finished_at=COALESCE(finished_at,?)
               WHERE id=? AND user_id=? AND status IN ('scheduled','failed','cancelled','monitoring','success')
               AND pending_request_id IS NULL
               AND NOT EXISTS (SELECT 1 FROM selection_race_pending WHERE plan_id=selection_plans.id)""",
            (db.now(), db.now(), plan_id, uid),
        ).rowcount
        if changed:
            c.execute("UPDATE users SET selection_assistant_sync_seq=selection_assistant_sync_seq+1 WHERE id=?", (uid,))
    if not changed:
        raise SelectionError("计划正在执行或已经结束，不能取消", 409)


def _claim(plan_id: int, uid: int | None, manual: bool, assistant: bool = False,
           *, expected_payload: bytes | None = None) -> sqlite3.Row | None:
    allowed = ("scheduled", "failed", "monitoring") if assistant else ("scheduled", "failed")
    with node_selection.dispatch_lock, db.tx() as c:
        now = db.now()
        row = c.execute(
            """SELECT p.*,u.selection_assistant_last_seen,u.selection_assistant_features,u.webvpn_enabled
               FROM selection_plans p JOIN users u ON u.id=p.user_id WHERE p.id=?""", (plan_id,)
        ).fetchone()
        if not row or (uid is not None and row["user_id"] != uid) or row["status"] not in allowed:
            return None
        if node_selection.delegated(c, plan_id) or (expected_payload is not None and row["payload_json"] != expected_payload):
            return None
        if not assistant and not _server_eligible(row, now, manual):
            return None
        if not manual and (row["start_at"] > now + PREPARE_SECONDS or row["end_at"] < now
                           or (row["next_attempt_at"] is not None and row["next_attempt_at"] > now)):
            return None
        if config.SCHOOL_NODE_PLANS and not (assistant or manual) and node_selection.reserve(c, plan_id, now):
            return None
        backup = bool(not assistant and not row["webvpn_enabled"] and (config.SCHOOL_NODE_HOST or config.SCHOOL_NODE_PLANS)
                      and (row["direct_backup"] or not node_client.connected()))
        # 首次领取可能略晚于公布时间，此时学校的时钟仍可能尚未到点。
        late_first = not manual and row["attempts"] == 0 and 0 <= now - row["start_at"] < clock.MAX_OFFSET
        preparing = now < (row["trigger_at"] or row["start_at"]) or late_first
        owner = "assistant" if assistant else ("preparing" if preparing else "server")
        c.execute(
            """UPDATE selection_plans SET status='running',attempts=attempts+1,started_at=?,updated_at=?,
                      finished_at=NULL,next_attempt_at=NULL,executor=?,direct_backup=?
               WHERE id=?""", (now, now, owner, int(backup), plan_id))
        if backup:
            node_alerts.report(f"selection:{plan_id}", "节点不可用，已由主站直连执行抢课")
        elif assistant:
            node_alerts.clear(f"selection:{plan_id}")
        return c.execute("SELECT * FROM selection_plans WHERE id=?", (plan_id,)).fetchone()


def _server_eligible(row: sqlite3.Row, now: float, manual: bool) -> bool:
    # 在认领事务里复查，覆盖“调度扫描刚结束，助手同时上线”和手动运行两条路径。
    if _monitoring(row):
        if manual:
            raise SelectionError("第一志愿监控仅可由本地助手执行", 409)
        return False
    if manual and not row["start_at"] <= now <= row["end_at"]:
        raise SelectionError("当前不在选课时间内，计划会在开放时自动执行")
    if _assistant_covers_plan(row, now):
        if manual:
            raise SelectionError("本地助手已在线，将优先由它执行此计划", 409)
        return False
    return True


_executor: ThreadPoolExecutor = preserve(
    globals(), "_executor", lambda: ThreadPoolExecutor(max_workers=WORKERS, thread_name_prefix="course-select")
)
_stop: threading.Event = preserve(globals(), "_stop", threading.Event)
_thread: threading.Thread | None = preserve_value(globals(), "_thread", None)
_inflight: set[int] = preserve(globals(), "_inflight", set)
_inflight_lock: threading.Lock = preserve(globals(), "_inflight_lock", threading.Lock)


def _queue_local_retry(plan_id: int, uid: int) -> dict[str, Any] | None:
    """用户手动重试失败计划时让助手可以领取，保留已经发出的请求编号。"""
    with node_selection.dispatch_lock, db.tx() as c:
        now = db.now()
        row = c.execute(
            """SELECT p.*,u.selection_assistant_last_seen,u.selection_assistant_features FROM selection_plans p
               JOIN users u ON u.id=p.user_id WHERE p.id=? AND p.user_id=? AND p.status='failed'
               AND p.start_at<=? AND p.end_at>?""", (plan_id, uid, now, now),
        ).fetchone()
        if not row or node_selection.delegated(c, plan_id) or not _assistant_covers_plan(row, now):
            return None
        c.execute("""UPDATE selection_plans SET status=?, executor=NULL, started_at=NULL,
                     finished_at=NULL,next_attempt_at=NULL,updated_at=? WHERE id=?""",
                  ("monitoring" if _monitoring(row) else "scheduled", now, plan_id))
        c.execute("UPDATE users SET selection_assistant_sync_seq=selection_assistant_sync_seq+1 WHERE id=?", (uid,))
        return _plan(c.execute("SELECT * FROM selection_plans WHERE id=?", (plan_id,)).fetchone())


def enqueue(plan_id: int, uid: int | None = None, manual: bool = False) -> dict[str, Any] | None:
    if manual and uid is not None and (queued := _queue_local_retry(plan_id, uid)):
        return queued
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
            try:
                _seal_execution(row)
            except _HandedOff:
                pass
            else:
                _retry(plan_id, "执行队列暂时不可用，将自动重试")
        raise
    future.add_done_callback(lambda _: _inflight.discard(plan_id))
    return _plan(row)


def _school_selected_ids(session: PoliteSession, token: str, student_id: int, turn_id: int) -> set[int]:
    data = _api(session, token, "GET", f"/selected-lessons/{turn_id}/{student_id}") or []
    return {lid for x in data if isinstance(x, dict) and (lid := _int_id(x.get("id"))) is not None}


def _lesson_counts(session: PoliteSession, token: str, lesson_ids: list[int]) -> dict[int, int | None]:
    result: dict[int, int | None] = {}
    for offset in range(0, len(lesson_ids), STD_COUNT_BATCH):
        batch = lesson_ids[offset:offset + STD_COUNT_BATCH]
        data = _api(session, token, "GET", "/std-count", params={"lessonIds": ",".join(str(lid) for lid in batch)}) or {}
        if not isinstance(data, dict):
            raise SelectionError("学校人数接口格式异常", 502, retryable=True)
        for lid in batch:
            result[lid] = _taken_count(data.get(str(lid)))
    return result


def lesson_counts(uid: int, lesson_ids: list[int]) -> dict[str, Any]:
    if (
        not 1 <= len(lesson_ids) <= MAX_LESSONS
        or len(set(lesson_ids)) != len(lesson_ids)
        or any(isinstance(v, bool) or not isinstance(v, int) or v < 1 for v in lesson_ids)
    ):
        raise SelectionError("课程人数查询参数不正确", 422)
    session = _session(uid)
    session, token = _token(uid, session)
    counts = _lesson_counts(session, token, lesson_ids)
    _save_session(uid, session)
    return {"counts": {str(lid): count for lid, count in counts.items()}, "server_time": db.now()}


def _lesson_limit(row: sqlite3.Row, session: PoliteSession, token: str, lesson: dict[str, Any]) -> int | None:
    limit = lesson.get("limit_count")
    if isinstance(limit, int) and not isinstance(limit, bool) and limit > 0:
        return limit
    payload = {
        "turnId": row["turn_id"], "studentId": row["student_assoc"],
        "semesterId": row["semester_id"], "pageNo": 1, "pageSize": 20, "canSelect": 1, "ids": [lesson["id"]],
    }
    data = _api(session, token, "POST", f"/query-lesson/{row['student_assoc']}/{row['turn_id']}", payload=payload) or {}
    raw = next((item for item in data.get("lessons") or [] if isinstance(item, dict) and item.get("id") == lesson["id"]), None)
    limit = raw.get("limitCount") if raw else None
    return limit if isinstance(limit, int) and not isinstance(limit, bool) and limit > 0 else None


def _first_choice_has_vacancy(row: sqlite3.Row, session: PoliteSession, token: str, lesson: dict[str, Any]) -> bool:
    limit = _lesson_limit(row, session, token, lesson)
    if limit is None:
        return False
    data = _api(session, token, "GET", "/std-count", params={"lessonIds": str(lesson["id"])}) or {}
    if not isinstance(data, dict):
        return False
    taken = _taken_count(data.get(str(lesson["id"])))
    return taken is not None and taken < limit


def _request_id(data: Any, operation: str) -> Any:
    if isinstance(data, bool) or not isinstance(data, str | int) or not str(data).strip():
        raise SelectionError(f"学校没有返回{operation}请求编号", 502, retryable=True)
    return data


def _submit(session: PoliteSession, token: str, student_id: int, turn_id: int, request_data: dict[str, Any]) -> Any:
    payload = {"studentAssoc": student_id, "courseSelectTurnAssoc": turn_id, "requestMiddleDtos": [request_data], "coursePackAssoc": None}
    return _request_id(_api(session, token, "POST", "/add-request", payload=payload), "选课")


def _submit_drop(session: PoliteSession, token: str, student_id: int, turn_id: int, lesson_id: int, predicate: bool) -> Any:
    if predicate:
        payload: dict[str, Any] = {"studentAssoc": student_id, "courseSelectTurnAssoc": turn_id, "lessonAssocSet": [lesson_id]}
        path = "/drop-predicate"
    else:
        payload = {"studentAssoc": student_id, "courseSelectTurnAssoc": turn_id, "lessonAssocs": [lesson_id], "coursePackAssoc": None}
        path = "/drop-request"
    return _request_id(_api(session, token, "POST", path, payload=payload), "退课")


def _poll_result(session: PoliteSession, token: str, student_id: int, request_id: Any, operation: str = "add") -> dict[str, Any] | None:
    endpoint = "predicate-response" if operation == "drop_predicate" else "add-drop-response"
    data = _api(session, token, "GET", f"/{endpoint}/{student_id}/{request_id}")
    if isinstance(data, dict) and data.get("success") is None and not _upstream_message(data):
        return None
    if data and not isinstance(data, dict):
        raise SelectionError("学校选课结果格式异常", 502, retryable=True)
    return data or None


def _wait_result(session: PoliteSession, token: str, student_id: int, request_id: Any, operation: str = "add") -> dict[str, Any]:
    for index in range(RESULT_POLLS):
        data = _poll_result(session, token, student_id, request_id, operation)
        if data:
            return data
        if index + 1 < RESULT_POLLS:
            time.sleep(RESULT_POLL_SECONDS)
    raise SelectionUncertain("学校处理超时，请求结果仍待确认；将自动继续查询并核对已选课程")


def _set_pending(plan_id: int, lesson_id: int, request_id: Any, operation: str = "add") -> None:
    with db.tx() as c:
        c.execute(
            "UPDATE selection_plans SET pending_lesson_id=?,pending_request_id=?,pending_operation=?,updated_at=? WHERE id=? AND status='running'",
            (lesson_id, str(request_id), operation, db.now(), plan_id),
        )


def _clear_pending(plan_id: int) -> None:
    with db.tx() as c:
        c.execute(
            "UPDATE selection_plans SET pending_lesson_id=NULL,pending_request_id=NULL,pending_operation=NULL,updated_at=? WHERE id=? AND status='running'",
            (db.now(), plan_id),
        )


def _touch_running(plan_id: int) -> None:
    with db.tx() as c:
        c.execute("UPDATE selection_plans SET started_at=?,updated_at=? WHERE id=? AND status='running'", (db.now(), db.now(), plan_id))


def _finish(plan_id: int, status: str, *, lesson_id: int | None = None, message: str = "") -> None:
    now = db.now()
    with db.tx() as c:
        if status in ("success", "monitoring"):
            c.execute(
                """UPDATE selection_plans SET status=?,selected_lesson_id=COALESCE(?,selected_lesson_id),
                   result_text=?,last_error=NULL,updated_at=?,finished_at=?,next_attempt_at=NULL,
                   pending_lesson_id=NULL,pending_request_id=NULL,pending_operation=NULL,
                   monitor_started=CASE WHEN ?='monitoring' THEN 1 ELSE monitor_started END
                   WHERE id=? AND status='running'""",
                (status, lesson_id, message or "选课成功", now, now if status == "success" else None, status, plan_id),
            )
        else:
            c.execute(
                """UPDATE selection_plans SET status='failed',last_error=?,updated_at=?,finished_at=?,
                   next_attempt_at=NULL,pending_lesson_id=NULL,pending_request_id=NULL,pending_operation=NULL
                   WHERE id=? AND status='running'""",
                (message or "未能选中目标课程", now, now, plan_id),
            )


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
        c.execute(
            "UPDATE selection_plans SET status=?,last_error=?,next_attempt_at=?,updated_at=?,finished_at=NULL WHERE id=? AND status='running'",
            (status, message, next_at, now, plan_id),
        )
    _record_event(plan_id, "schedule", "retry", message=message)
    log.info("selection plan=%s retry scheduled as %s: %s", plan_id, status, message)


def _record_success(row: sqlite3.Row, lesson: dict[str, Any], request_id: Any = None) -> str:
    plan_id = row["id"]
    payload = _payload(row)
    lesson_list = payload.get("lessons") or []
    with db.tx() as c:
        # 两个志愿可能同时成功，读取和合并必须在同一个写事务中完成。
        fresh = c.execute("SELECT * FROM selection_plans WHERE id=? AND status='running'", (plan_id,)).fetchone()
        if not fresh:
            raise SelectionError("计划已结束", 409)
        selected = _selected_ids(fresh)
        is_new = lesson["id"] not in selected
        selected.add(lesson["id"])
        clear_recovery = bool(payload.get("monitor_first") and lesson_list and lesson["id"] in (lesson_list[0]["id"], fresh["recovery_lesson_id"]))
        if _mode(payload) == "race":
            store.check_race_request(plan_id, lesson["id"], request_id)
            c.execute("DELETE FROM selection_race_pending WHERE plan_id=? AND lesson_id=?", (plan_id, lesson["id"]))
            c.execute("UPDATE selection_plans SET selected_lesson_id=COALESCE(selected_lesson_id,?) WHERE id=?",
                      (lesson["id"], plan_id))
        c.execute(
            """UPDATE selection_plans SET selected_lesson_ids=?,result_text=?,last_error=NULL,updated_at=?,
               recovery_lesson_id=CASE WHEN ? THEN NULL ELSE recovery_lesson_id END,
               pending_lesson_id=CASE WHEN pending_lesson_id=? THEN NULL ELSE pending_lesson_id END,
               pending_request_id=CASE WHEN pending_lesson_id=? THEN NULL ELSE pending_request_id END,
               pending_operation=CASE WHEN pending_lesson_id=? THEN NULL ELSE pending_operation END
               WHERE id=? AND status='running'""",
            (json.dumps(sorted(selected)), _result_text(payload, selected), db.now(), clear_recovery, lesson["id"], lesson["id"], lesson["id"], plan_id),
        )
    if is_new:
        if request_id is None and lesson["id"] == fresh["pending_lesson_id"] and fresh["pending_operation"] in (None, "add", "restore"):
            request_id = fresh["pending_request_id"]
        _record_event(plan_id, "result", "success", lesson_id=lesson["id"], message="选课成功", request_id=request_id)
    status = _next_status_after_select(payload, lesson_list, selected)
    if status != "running":
        message = _result_text(payload, selected) + ("，继续抢第一志愿" if status == "monitoring" else "")
        _finish(plan_id, status, lesson_id=lesson["id"], message=message)
    log.info("selection plan=%s user=%s selected lesson=%s status=%s", plan_id, row["user_id"], lesson["id"], status)
    return status


def _next_status_after_select(payload: dict[str, Any], lesson_list: list[dict[str, Any]], selected: set[int]) -> str:
    if _mode(payload) == "race":
        # 只在所有在途请求回报后统一结束，由 _finish_race_round 收尾。
        return "running"
    if _mode(payload) == "multiple":
        return "success" if len(selected) >= _target_count(payload) else "running"
    if lesson_list and lesson_list[0]["id"] in selected:
        return "success"
    return "monitoring" if payload.get("monitor_first") else "success"


def _finish_race_round(plan_id: int, message: str = "", *, turn_full: bool = False,
                       uncertain_submission: bool = False) -> None:
    row = db.connect().execute("SELECT * FROM selection_plans WHERE id=? AND status='running'", (plan_id,)).fetchone()
    if not row:
        return
    pending = store.race_pending(plan_id)
    selected = _selected_ids(row)
    payload = _payload(row)
    expired = row["end_at"] <= db.now()
    # POST 回执缺失时可能已选上。其余志愿的续查可跨多轮，直到收尾都要保留核对提醒。
    if uncertain_submission and not row["race_uncertain"]:
        with db.tx() as c:
            c.execute("UPDATE selection_plans SET race_uncertain=1 WHERE id=? AND status='running'", (plan_id,))
    uncertain_submission = uncertain_submission or bool(row["race_uncertain"])
    # 已达批次硬上限时，无需为了一个永远无响应的旧请求把成功计划锁到批次结束。
    at_limit = turn_full or bool(selected and payload.get("limit_count") and len(selected) >= payload["limit_count"])
    if pending and (expired or at_limit):
        reason = "选课批次已结束" if expired else "已达批次限选门数"
        for lid, req in pending.items():
            _record_event(plan_id, "poll", "stopped", lesson_id=lid, request_id=req, message=f"{reason}，停止查询未确认的请求")
        with db.tx() as c:
            c.execute("DELETE FROM selection_race_pending WHERE plan_id=?", (plan_id,))
        message = "部分请求未返回结果，请到教务系统核对"
    elif pending:
        prefix = "已选中，停止新提交，" if selected else ""
        only_polling = bool(selected) or len(pending) == len(payload["lessons"])
        delay = min(5.0, RETRY_SECONDS * 2 ** min(row["attempts"], 5)) if only_polling else RETRY_SECONDS
        _retry(plan_id, f"{prefix}还有 {len(pending)} 个请求待确认，将继续核对", delay)
        return
    if selected:
        result = row["result_text"]
        if uncertain_submission and not at_limit and len(selected) < len(payload["lessons"]):
            result += "，其他志愿的提交回执缺失，请到教务系统核对"
        elif len(selected) > 1 or pending:
            result += "，请到教务系统核对选课结果"
        _finish(plan_id, "success", message=result)
        service.request_refresh(row["user_id"], "抢课成功")
    elif turn_full:
        _finish(plan_id, "failed", message="本批次的选课名额已用完，请到教务系统核对已选课程")
    else:
        _retry(plan_id, message or "志愿暂未选中，将继续尝试")


def _record_drop(row: sqlite3.Row, lesson: dict[str, Any], request_id: Any = None, *, track_recovery: bool = True) -> None:
    plan_id = row["id"]
    fresh = db.connect().execute("SELECT * FROM selection_plans WHERE id=?", (plan_id,)).fetchone()
    selected = _selected_ids(fresh)
    is_new = lesson["id"] in selected
    selected.discard(lesson["id"])
    payload = _payload(row)
    is_monitoring = _monitoring(fresh, payload) if fresh else False
    if track_recovery:
        message: str | None = f"已退掉 {lesson['name']}，正在抢第一志愿"
        event_info = ("drop", "success", "备选课程已退选")
    elif is_monitoring:
        message = f"{lesson['name']} 已在教务系统中退选，继续抢第一志愿"
        event_info = ("drop", "success", "备选课程已在教务系统中退选")
    else:
        message = _result_text(payload, selected) if selected else None
        event_info = ("reconcile", "retry", "教务系统已退选，重新纳入抢课")
    with db.tx() as c:
        c.execute(
            """UPDATE selection_plans SET selected_lesson_ids=?,
               selected_lesson_id=CASE WHEN selected_lesson_id=? THEN NULL ELSE selected_lesson_id END,
               recovery_lesson_id=CASE WHEN ? THEN ? ELSE recovery_lesson_id END,
               result_text=?,last_error=NULL,updated_at=?,
               pending_lesson_id=CASE WHEN pending_lesson_id=? THEN NULL ELSE pending_lesson_id END,
               pending_request_id=CASE WHEN pending_lesson_id=? THEN NULL ELSE pending_request_id END,
               pending_operation=CASE WHEN pending_lesson_id=? THEN NULL ELSE pending_operation END
               WHERE id=? AND status='running'""",
            (json.dumps(sorted(selected)), lesson["id"], track_recovery, lesson["id"], message, db.now(), lesson["id"], lesson["id"], lesson["id"], plan_id),
        )
    if is_new:
        _record_event(plan_id, event_info[0], event_info[1], lesson_id=lesson["id"], message=event_info[2], request_id=request_id)
    log.info("selection plan=%s user=%s dropped lesson=%s track_recovery=%s", plan_id, row["user_id"], lesson["id"], track_recovery)


def _succeed(row: sqlite3.Row, session: PoliteSession, lesson: dict[str, Any], request_id: Any = None) -> str:
    status = _record_success(row, lesson, request_id)
    if status == "running":
        return status
    uid = row["user_id"]
    # 节点临时账号只处理选课，主站收取结果后统一刷新课表。
    if config.SCHOOL_NODE_WORKER:
        return status
    try:
        service.refresh_user(uid, "scheduled", row["semester_id"], session=session if vpn.vpn_session(session) else None)
        if vpn.vpn_session(session):
            _save_session(uid, session)
    except Exception as error:
        log.info("selection plan=%s timetable refresh deferred: %s", row["id"], type(error).__name__)
        service.request_refresh(uid, "抢课成功")
    return status


def _execute(row: sqlite3.Row) -> None:
    try:
        if row["direct_backup"]:
            with polite.direct_selection():
                _execute_guarded(row)
        else:
            _execute_guarded(row)
    except _HandedOff:
        return
    except SelectionUncertain as error:
        _retry(row["id"], str(error))
    except SelectionFailed as error:
        _retry(row["id"], str(error)) if error.retryable else _finish(row["id"], "failed", message=str(error))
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


def _reconcile(
    row: sqlite3.Row,
    session: PoliteSession,
    token: str,
    lesson_list: list[dict[str, Any]],
    request_id: Any = None,
) -> tuple[bool, set[int], set[int]]:
    school_selected = _school_selected_ids(session, token, row["student_assoc"], row["turn_id"])
    fresh = db.connect().execute("SELECT * FROM selection_plans WHERE id=?", (row["id"],)).fetchone()
    known = _selected_ids(fresh) if fresh else _selected_ids(row)
    for lesson in lesson_list:
        if lesson["id"] not in known or lesson["id"] in school_selected:
            continue
        if fresh and fresh["pending_lesson_id"] == lesson["id"] and fresh["pending_operation"] in ("drop_predicate", "drop"):
            continue
        _record_drop(row, lesson, track_recovery=False)
    fresh = db.connect().execute("SELECT * FROM selection_plans WHERE id=?", (row["id"],)).fetchone()
    known = _selected_ids(fresh) if fresh else set()
    selected = set(school_selected)
    reconcile_lessons = lesson_list[:1] if fresh and _monitoring(fresh) else lesson_list
    for lesson in reconcile_lessons:
        if lesson["id"] not in selected:
            continue
        if lesson["id"] not in known:
            _record_event(row["id"], "reconcile", "success", lesson_id=lesson["id"], message="教务系统已包含该课程")
        # 核对发现另一志愿已选时，不能把原志愿的挂起请求记到它名下。
        matching_request = request_id if fresh and lesson["id"] == fresh["pending_lesson_id"] else None
        if _succeed(row, session, lesson, matching_request) != "running":
            return True, selected, school_selected
    return False, selected, school_selected


def _drop_fallback(row: sqlite3.Row, session: PoliteSession, token: str, lesson: dict[str, Any]) -> bool:
    plan_id = row["id"]
    fresh = db.connect().execute("SELECT * FROM selection_plans WHERE id=?", (plan_id,)).fetchone()
    operation = fresh["pending_operation"] if fresh["pending_lesson_id"] == lesson["id"] else None
    request_id = fresh["pending_request_id"] if operation else None
    if operation not in (None, "drop_predicate", "drop"):
        _clear_pending(plan_id)
        operation = None
    elif request_id:
        _record_event(plan_id, "drop", "resume", lesson_id=lesson["id"], message="继续查询上次退课请求", request_id=request_id)
    if operation is None:
        operation = "drop_predicate"
        _record_event(plan_id, "drop", "started", lesson_id=lesson["id"], message="提交退课意向")
        request_id = _submit_drop(session, token, row["student_assoc"], row["turn_id"], lesson["id"], True)
        _set_pending(plan_id, lesson["id"], request_id, operation)
        _record_event(plan_id, "drop", "accepted", lesson_id=lesson["id"], message="退课意向已受理", request_id=request_id)
    while True:
        _touch_running(plan_id)
        result = _wait_result(session, token, row["student_assoc"], request_id, operation)
        if result.get("success") not in (True, 1, "1", "true"):
            message = _error_message(result)
            _clear_pending(plan_id)
            _record_event(plan_id, "drop", "rejected", lesson_id=lesson["id"], message=message, request_id=request_id)
            _retry(plan_id, f"{lesson['name']}退课失败：{message}；备选仍保留，将继续监控第一志愿")
            return False
        if operation == "drop":
            _record_drop(row, lesson, request_id)
            return True
        _record_event(plan_id, "drop", "accepted", lesson_id=lesson["id"], message="退课意向已确认，提交正式退课", request_id=request_id)
        operation = "drop"
        request_id = _submit_drop(session, token, row["student_assoc"], row["turn_id"], lesson["id"], False)
        _set_pending(plan_id, lesson["id"], request_id, operation)
        _record_event(plan_id, "drop", "accepted", lesson_id=lesson["id"], message="正式退课已受理", request_id=request_id)


def _restore_fallback(row: sqlite3.Row, session: PoliteSession, token: str, lesson: dict[str, Any], first_error: str = "") -> None:
    plan_id = row["id"]
    fresh = db.connect().execute("SELECT * FROM selection_plans WHERE id=?", (plan_id,)).fetchone()
    operation = fresh["pending_operation"] if fresh["pending_lesson_id"] == lesson["id"] else None
    request_id = fresh["pending_request_id"] if operation == "restore" else None
    if request_id:
        _record_event(plan_id, "restore", "resume", lesson_id=lesson["id"], message="继续查询备选恢复请求", request_id=request_id)
    else:
        if operation:
            _clear_pending(plan_id)
        _record_event(plan_id, "restore", "started", lesson_id=lesson["id"], message="第一志愿未选中，恢复备选")
        request_id = _submit(session, token, row["student_assoc"], row["turn_id"], lesson["request"])
        _set_pending(plan_id, lesson["id"], request_id, "restore")
        _record_event(plan_id, "restore", "accepted", lesson_id=lesson["id"], message="备选恢复请求已受理", request_id=request_id)
    result = _wait_result(session, token, row["student_assoc"], request_id, "restore")
    if result.get("success") in (True, 1, "1", "true"):
        _record_event(plan_id, "restore", "success", lesson_id=lesson["id"], message="备选已恢复，继续监控第一志愿", request_id=request_id)
        _succeed(row, session, lesson, request_id)
        return
    _handle_restore_rejection(row, session, token, lesson, request_id, _error_message(result), first_error)


def _handle_restore_rejection(
    row: sqlite3.Row,
    session: PoliteSession,
    token: str,
    lesson: dict[str, Any],
    request_id: Any,
    message: str,
    first_error: str,
) -> None:
    plan_id = row["id"]
    _clear_pending(plan_id)
    _record_event(plan_id, "restore", "rejected", lesson_id=lesson["id"], message=message, request_id=request_id)
    school_selected = _school_selected_ids(session, token, row["student_assoc"], row["turn_id"])
    lesson_list = _payload(row).get("lessons") or []
    if lesson["id"] in school_selected:
        _succeed(row, session, lesson, request_id)
        return
    if lesson_list and lesson_list[0]["id"] in school_selected:
        _succeed(row, session, lesson_list[0])
        return
    detail = f"第一志愿未选中（{first_error}）；" if first_error else ""
    _finish(
        plan_id,
        "failed",
        message=f"{detail}备选 {lesson['name']} 恢复失败：{message}。当前可能两门都未选中，请立即到学校选课系统核对并手动处理",
    )


def _maybe_recover_fallback(row: sqlite3.Row, fresh: sqlite3.Row, session: PoliteSession, token: str, payload: dict[str, Any], lesson_list: list[dict[str, Any]]) -> bool:
    recovery_id = fresh["recovery_lesson_id"]
    pending_first = bool(lesson_list and fresh["pending_lesson_id"] == lesson_list[0]["id"] and fresh["pending_operation"] == "add" and fresh["pending_request_id"])
    if not (payload.get("monitor_first") and recovery_id is not None and not pending_first):
        return False
    fallback = next((lesson for lesson in lesson_list[1:] if lesson["id"] == recovery_id), None)
    if not fallback:
        raise SelectionError("备选恢复信息异常，请到学校选课系统核对", 409)
    _restore_fallback(row, session, token, fallback)
    return True


def _prepare_monitor_swap(
    row: sqlite3.Row,
    fresh: sqlite3.Row,
    session: PoliteSession,
    token: str,
    payload: dict[str, Any],
    lesson_list: list[dict[str, Any]],
    school_selected: set[int],
) -> bool:
    """Handle fallback drop checks when monitor_first is enabled. Returns True if caller should return."""
    plan_id, student_id, turn_id = row["id"], row["student_assoc"], row["turn_id"]
    fallback = next((item for item in lesson_list[1:] if item["id"] in school_selected), None)
    pending_drop = next(
        (item for item in lesson_list[1:] if fresh["pending_lesson_id"] == item["id"] and fresh["pending_operation"] in ("drop_predicate", "drop") and fresh["pending_request_id"]),
        None,
    )
    target = pending_drop or fallback
    if target is not None:
        if pending_drop is None:
            if not payload.get("auto_drop"):
                _retry(plan_id, "旧监控计划不会自动退课；请取消后重新设置并明确授权自动退备选")
                return True
            if not _first_choice_has_vacancy(row, session, token, lesson_list[0]):
                _retry(plan_id, "第一志愿暂无空位或空位数据暂不可读，备选保持不变")
                return True
            _record_event(plan_id, "poll", "accepted", lesson_id=lesson_list[0]["id"], message="检测到第一志愿空位，准备退备选")
        if not _drop_fallback(row, session, token, target):
            return True
        school_selected = _school_selected_ids(session, token, student_id, turn_id)
        if target["id"] in school_selected:
            _retry(plan_id, "等待教务系统确认备选已退选")
            return True
    latest = db.connect().execute("SELECT * FROM selection_plans WHERE id=?", (plan_id,)).fetchone()
    for item in lesson_list[1:]:
        if item["id"] in _selected_ids(latest) and item["id"] not in school_selected:
            _record_drop(row, item, track_recovery=False)
    return False


def _build_lesson_queue(row: sqlite3.Row, fresh: sqlite3.Row | None, payload: dict[str, Any], lesson_list: list[dict[str, Any]], selected: set[int]) -> list[dict[str, Any]]:
    if _mode(payload) == "multiple":
        ordered = [lesson for lesson in lesson_list if lesson["id"] not in selected]
    elif fresh and _monitoring(fresh):
        ordered = lesson_list[:1]
    else:
        ordered = lesson_list
    pending_id = row["pending_lesson_id"]
    if pending_id is None:
        return ordered
    pending = next((lesson for lesson in ordered if lesson["id"] == pending_id), None)
    if pending and row["pending_request_id"]:
        _record_event(row["id"], "poll", "resume", lesson_id=pending_id, message="继续查询上次未确认的请求", request_id=row["pending_request_id"])
        return [pending, *[lesson for lesson in ordered if lesson["id"] != pending_id]]
    _clear_pending(row["id"])
    return ordered


def _attempt_single_lesson(
    row: sqlite3.Row,
    session: PoliteSession,
    token: str,
    lesson_list: list[dict[str, Any]],
    lesson: dict[str, Any],
    request_id: Any,
) -> tuple[bool, PoliteSession, str, Any]:
    """Try submitting and confirming one lesson across FINAL_RETRIES.

    Returns (stop_plan, session, token, last_request_id).
    """
    plan_id, uid, student_id, turn_id = row["id"], row["user_id"], row["student_assoc"], row["turn_id"]
    lesson_id = lesson["id"]
    for attempt in range(FINAL_RETRIES):
        _touch_running(plan_id)
        try:
            if request_id is None:
                _record_event(plan_id, "submit", "started", lesson_id=lesson_id, message="提交选课请求")
                request_id = _submit(session, token, student_id, turn_id, lesson["request"])
                _set_pending(plan_id, lesson_id, request_id)
                _record_event(plan_id, "submit", "accepted", lesson_id=lesson_id, message="学校已受理，等待处理结果", request_id=request_id)
            result = _wait_result(session, token, student_id, request_id)
            if result.get("success") in (True, 1, "1", "true"):
                return _succeed(row, session, lesson, request_id) != "running", session, token, None
            _clear_pending(plan_id)
            err_msg = _error_message(result)
            raise SelectionFailed(err_msg, _capacity_error(err_msg))
        except jwxt.SessionExpired:
            session, token = _token(uid, session)
            stop_plan, reconciled, _ = _reconcile(row, session, token, lesson_list, request_id)
            if stop_plan or lesson_id in reconciled:
                return stop_plan, session, token, None
            if attempt + 1 >= FINAL_RETRIES:
                raise SelectionUncertain("学校登录态多次中断，请求结果待确认；将自动续查") from None
        except (requests.RequestException, SelectionError) as error:
            if isinstance(error, SelectionError) and not error.retryable:
                _clear_pending(plan_id)
                msg = str(error)
                raise SelectionFailed(msg, _capacity_error(msg)) from None
            stop_plan, reconciled, _ = _reconcile(row, session, token, lesson_list, request_id)
            if stop_plan or lesson_id in reconciled:
                return stop_plan, session, token, None
            if attempt + 1 >= FINAL_RETRIES:
                detail = _short_message(str(error), type(error).__name__)
                raise SelectionUncertain(f"学校网络或服务异常（{type(error).__name__}）：{detail}；请求结果待确认，将自动续查") from None
            time.sleep(0.5)
    return False, session, token, request_id


class _RaceRound:
    def __init__(self, row: sqlite3.Row, token: str, payload: dict[str, Any]) -> None:
        self.row = row
        self.plan_id = row["id"]
        self.start_at = row["trigger_at"] or row["start_at"]
        self.token = token
        self.lessons = payload["lessons"]
        self.limit = payload.get("limit_count")
        # 旧计划没有批次目录，只能确认志愿属于本批次。
        self.turn_lesson_ids = set(payload.get("turn_lesson_ids") or ()) | {item["id"] for item in self.lessons}
        self.turn_full = False
        self.check_error = ""
        self.stop_adding = threading.Event()
        self.known = _selected_ids(row)
        if self.known:
            self.stop_adding.set()

    def can_submit(self) -> bool:
        return not self.stop_adding.is_set() and not _stop.is_set() and db.now() < self.row["end_at"]

    def read_selected(self, session: PoliteSession, resume: bool) -> set[int] | None:
        """预热只读。已选记录和事件等执行权最终确认后再写。"""
        # 首个时间样本可能被预热的第二个样本否定，核对不能挤占原定开放时间。
        lead = min(self.start_at, self.row["start_at"]) - db.now()
        if not resume and lead < 1:
            return None
        timeout = getattr(session, "request_timeout", None)
        self.check_error = ""
        try:
            if timeout is not None and not resume:
                session.request_timeout = min(timeout, lead / 3, 3.0)
            elif timeout is not None and self.known:
                session.request_timeout = min(timeout, 2.0)
            return _school_selected_ids(session, self.token, self.row["student_assoc"], self.row["turn_id"])
        except (requests.RequestException, SelectionError) as error:
            if resume:
                self.stop_adding.set()
            self.check_error = f"已选课程暂时无法核对：{error}"
            return None
        finally:
            if timeout is not None:
                session.request_timeout = timeout

    def reconcile(self, session: PoliteSession, pending: dict[int, str], *, resume: bool) -> None:
        self._merge_selected(self.read_selected(session, resume), pending)

    def _merge_selected(self, selected: set[int] | None, pending: dict[int, str]) -> None:
        if self.check_error:
            _record_event(self.plan_id, "reconcile", "retry", message=self.check_error)
        if selected is None:
            return
        if self.limit and len(selected & self.turn_lesson_ids) >= self.limit:
            self.turn_full = True
            self.stop_adding.set()
        for lesson in self.lessons:
            lid = lesson["id"]
            if lid in selected and lid not in self.known:
                self.stop_adding.set()
                self.known.add(lid)
                _record_event(self.plan_id, "reconcile", "success", lesson_id=lid, message="教务系统已包含该课程")
                _record_success(self.row, lesson, pending.get(lid))

    def prepare(self, session: PoliteSession) -> None:
        self.pending = store.race_pending(self.plan_id)
        resume = self.row["attempts"] > 1 or bool(self.pending) or bool(self.known)
        self.checked = self.read_selected(session, resume)

    def run(self, session: PoliteSession) -> None:
        pending = self.pending
        self._merge_selected(self.checked, pending)
        _touch_running(self.plan_id)
        choices = [
            race.Choice(item, pending.get(item["id"]), resumed=item["id"] in pending)
            for item in self.lessons if item["id"] not in self.known
        ]
        race.run_window(session, choices, self.can_submit, self.attempt, self.start_at)
        errors = [f"{item.lesson['name']}：{item.error}" for item in choices if item.error]
        uncertain = any(item.missing_ack for item in choices)
        if uncertain and self.limit != 1:
            # 一门已成功、另一门的 POST 丢失回执时，不能只展示已收到的结果。
            fresh = db.connect().execute("SELECT * FROM selection_plans WHERE id=?", (self.plan_id,)).fetchone()
            self.known = _selected_ids(fresh)
            if self.known:
                try:
                    self.reconcile(session, store.race_pending(self.plan_id), resume=True)
                except jwxt.SessionExpired:
                    _record_event(self.plan_id, "reconcile", "failed", message="登录态中断，部分志愿需手动核对")
        _finish_race_round(self.plan_id, "；".join(errors), turn_full=self.turn_full, uncertain_submission=uncertain)

    def attempt(self, session: PoliteSession, choice: race.Choice) -> bool:
        """只发一次请求。True 表示将该志愿排入结果查询队列。"""
        lesson = choice.lesson
        lid = lesson["id"]
        if self.row["end_at"] <= db.now() or _stop.is_set():
            return False
        _touch_running(self.plan_id)
        try:
            if choice.request_id is None:
                if not self.can_submit():
                    return False
                _record_event(self.plan_id, "submit", "started", lesson_id=lid, message="提交选课请求")
                req = _submit(session, self.token, self.row["student_assoc"], self.row["turn_id"], lesson["request"])
                choice.request_id = str(req)
                store.set_race_pending(self.plan_id, lid, choice.request_id)
                return True
            if choice.resumed:
                _record_event(self.plan_id, "poll", "resume", lesson_id=lid, request_id=choice.request_id, message="继续查询上次未确认的请求")
            if (delay := choice.next_poll - time.monotonic()) > 0:
                time.sleep(delay)
            result = _poll_result(session, self.token, self.row["student_assoc"], choice.request_id)
        except CancelledError:
            _record_event(self.plan_id, "submit", "stopped", lesson_id=lid, message="已停止提交，此请求未发出")
            return False
        except jwxt.SessionExpired:
            self.stop_adding.set()
            choice.error = "学校登录态中断，将续期并核对"
        except (requests.RequestException, SelectionError) as error:
            choice.missing_ack = choice.request_id is None and (not isinstance(error, SelectionError) or error.retryable)
            choice.error = _short_message(str(error), type(error).__name__)
        else:
            if not result:
                return not choice.resumed and not choice.next_poll and not self.stop_adding.is_set()
            if result.get("success") in (True, 1, "1", "true"):
                self.stop_adding.set()
                _record_success(self.row, lesson, choice.request_id)
                return False
            choice.error = _error_message(result)
            store.clear_race_pending(self.plan_id, lid, choice.request_id)
            outcome = "retryable" if _capacity_error(choice.error) else "rejected"
            _record_event(self.plan_id, "result", outcome, lesson_id=lid, request_id=choice.request_id, message=choice.error)
            return False
        stage = "poll" if choice.request_id else "submit"
        _record_event(self.plan_id, stage, "retry", lesson_id=lid, request_id=choice.request_id, message=choice.error)
        return False


class _HandedOff(Exception):
    """预热被本地助手或主站接管，旧线程不再写入或提交。"""


def _seal_execution(row: sqlite3.Row, trigger_at: float | None = None) -> None:
    """与撤回抢同一个写事务。只有获胜者可以进入选课、回写和错误处理。"""
    if row["executor"] != "preparing":
        return
    with db.tx() as c:
        # 助手的上线信息和实际领取分两步写入。若恰在其间到点，也要先让位。
        user = c.execute(
            """SELECT p.*,u.selection_assistant_last_seen,u.selection_assistant_features FROM users u
               JOIN selection_plans p ON p.user_id=u.id WHERE p.id=? AND p.payload_json=?""",
            (row["id"], row["payload_json"]),
        ).fetchone()
        if user and user["selection_assistant_last_seen"] and _assistant_covers_plan(user, db.now()):
            node_selection.yield_preparing(c, row)
            changed = 0
        else:
            changed = c.execute(
                """UPDATE selection_plans SET executor='server',trigger_at=COALESCE(?,trigger_at) WHERE id=? AND status='running'
                   AND executor='preparing' AND payload_json=? AND attempts=? AND started_at=?""",
                (trigger_at, row["id"], row["payload_json"], row["attempts"], row["started_at"]),
            ).rowcount
    if not changed:
        raise _HandedOff()


def _apply_trigger(session: PoliteSession, runner: _RaceRound | None, trigger_at: float) -> None:
    if isinstance(session, PoliteSession):
        session.selection_start_at = trigger_at
        session.enable_selection_burst()
    if runner:
        runner.start_at = trigger_at


def _warmup(row: sqlite3.Row, payload: dict, opening: clock.OpeningClock) -> tuple[PoliteSession, str, _RaceRound | None]:
    session = _session(row["user_id"])
    if not payload.get("lessons"):
        raise SelectionError("抢课计划没有目标课程", 409)
    getattr(session, "enable_selection_burst", lambda: None)()
    session, token = _token(row["user_id"], session)
    runner = _RaceRound(row, token, payload) if _mode(payload) == "race" else None
    _apply_trigger(session, runner, opening.trigger_at)
    if runner:
        runner.prepare(session)
        # 已选核对提供第二个样本。实际提交与并发窗口必须使用同一时刻。
        if runner.start_at != opening.trigger_at:
            _apply_trigger(session, runner, opening.trigger_at)
    return session, token, runner


def _prepare_execution(row: sqlite3.Row, payload: dict) -> tuple[PoliteSession, str, _RaceRound | None]:
    start_at = row["trigger_at"] or row["start_at"]
    try:
        # 预热失败后的重试仍可校时；一旦获得执行权，重试沿用原触发点。
        calibrate = row["executor"] == "preparing" and row["trigger_at"] is None
        with clock.warmup(start_at, row["end_at"], calibrate=calibrate) as opening:
            session, token, runner = _warmup(row, payload, opening)
        trigger_at = opening.trigger_at
        if trigger_at != start_at:
            log.info("selection plan=%s school clock offset=%+.3fs", row["id"], start_at - trigger_at)
        while (remaining := trigger_at - db.now()) > 0:
            time.sleep(min(remaining, 0.25))
            if row["executor"] == "preparing" and not db.connect().execute(
                "SELECT 1 FROM selection_plans WHERE id=? AND executor='preparing' AND status='running'",
                (row["id"],),
            ).fetchone():
                raise _HandedOff()
    except _HandedOff:
        raise
    except Exception:
        _seal_execution(row)
        raise
    _seal_execution(row, trigger_at)
    return session, token, runner


def _execute_guarded(row: sqlite3.Row) -> None:
    plan_id, uid = row["id"], row["user_id"]
    payload = _payload(row)
    lesson_list = payload.get("lessons") or []
    session, token, runner = _prepare_execution(row, payload)
    try:
        if runner:
            runner.run(session)
            return
        _touch_running(plan_id)
        stop_plan, selected, school_selected = _reconcile(row, session, token, lesson_list)
        if stop_plan:
            return
        fresh = db.connect().execute("SELECT * FROM selection_plans WHERE id=?", (plan_id,)).fetchone()
        if _maybe_recover_fallback(row, fresh, session, token, payload, lesson_list):
            return
        if payload.get("monitor_first") and _prepare_monitor_swap(row, fresh, session, token, payload, lesson_list, school_selected):
            return
        fresh = db.connect().execute("SELECT * FROM selection_plans WHERE id=?", (plan_id,)).fetchone()
        ordered = _build_lesson_queue(row, fresh, payload, lesson_list, selected)
        errors = _run_lesson_queue(row, session, token, payload, lesson_list, ordered)
        if errors is not None:
            _retry(plan_id, f"{'；'.join(errors) or '目标课程暂未选中'}；将持续自动重试直到选中或批次结束")
    finally:
        try:
            _save_session(uid, session)
        except Exception as error:
            log.warning("selection plan=%s session save failed: %s", plan_id, type(error).__name__)


def _run_lesson_queue(
    row: sqlite3.Row,
    session: PoliteSession,
    token: str,
    payload: dict[str, Any],
    lesson_list: list[dict[str, Any]],
    ordered: list[dict[str, Any]],
) -> list[str] | None:
    """Execute ordered lessons; return error list to retry, or None if plan reached a terminal/paused state."""
    plan_id = row["id"]
    pending_id = row["pending_lesson_id"]
    errors: list[str] = []
    for lesson in ordered:
        lesson_id = lesson["id"]
        if _mode(payload) == "multiple":
            fresh = db.connect().execute("SELECT selected_lesson_id,selected_lesson_ids FROM selection_plans WHERE id=?", (plan_id,)).fetchone()
            if fresh and lesson_id in _selected_ids(fresh):
                continue
        request_id = row["pending_request_id"] if lesson_id == pending_id else None
        try:
            stop_plan, session, token, request_id = _attempt_single_lesson(row, session, token, lesson_list, lesson, request_id)
            if stop_plan:
                return None
        except SelectionFailed as error:
            _record_event(plan_id, "result", "retryable" if error.retryable else "rejected", lesson_id=lesson_id, message=str(error), request_id=request_id)
            log.info("selection plan=%s lesson=%s rejected retryable=%s: %s", plan_id, lesson_id, error.retryable, error)
            fresh = db.connect().execute("SELECT * FROM selection_plans WHERE id=?", (plan_id,)).fetchone()
            recovery_id = fresh["recovery_lesson_id"]
            if payload.get("auto_drop") and lesson_list and lesson_id == lesson_list[0]["id"] and recovery_id is not None:
                fallback = next((item for item in lesson_list[1:] if item["id"] == recovery_id), None)
                if not fallback:
                    raise SelectionError("备选恢复信息异常，请到学校选课系统核对", 409) from None
                _restore_fallback(row, session, token, fallback, str(error))
                return None
            errors.append(f"{lesson['name']}：{error}")
    return errors


def _close_expired_plans(now: float) -> None:
    # 批次可能在两次调度之间结束。仅收尾，不向学校发请求。
    rows = db.connect().execute(
        """SELECT * FROM selection_plans WHERE end_at<=? AND NOT EXISTS
           (SELECT 1 FROM node_dispatch WHERE kind='selection' AND plan_id=selection_plans.id)
           AND (status='scheduled'
           OR (status='failed' AND id IN (SELECT plan_id FROM selection_race_pending)))""", (now,)
    ).fetchall()
    for row in rows:
        with db.tx() as c:
            changed = c.execute(
                """UPDATE selection_plans SET status='running',executor='server',started_at=?
                   WHERE id=? AND status IN ('scheduled','failed') AND end_at<=? AND NOT EXISTS
                   (SELECT 1 FROM node_dispatch WHERE kind='selection' AND plan_id=selection_plans.id)""",
                (now, row["id"], now),
            ).rowcount
        if changed:
            try:
                if _mode(_payload(row)) == "race":
                    _finish_race_round(row["id"])
                    continue
            except SelectionError:
                log.warning("expired selection plan=%s unreadable", row["id"])
            _finish(row["id"], "failed", message="选课批次已结束，请到教务系统核对选课结果")


def run_due() -> int:
    now = db.now()
    if config.SCHOOL_NODE_PLANS:
        node_selection.check_dispatches(now)
    stale_rows = db.connect().execute(
        """SELECT * FROM selection_plans WHERE status='running' AND started_at<? AND NOT EXISTS
           (SELECT 1 FROM node_dispatch WHERE kind='selection' AND plan_id=selection_plans.id)""",
        (now - 300,),
    ).fetchall()
    for stale in stale_rows:
        if stale["id"] in _inflight:
            continue
        status = "monitoring" if _monitoring(stale) else "scheduled"
        with node_selection.dispatch_lock, db.tx() as c:
            c.execute(
                """UPDATE selection_plans SET status=?,executor=NULL WHERE id=? AND status='running' AND started_at=? AND NOT EXISTS
                   (SELECT 1 FROM node_dispatch WHERE kind='selection' AND plan_id=selection_plans.id)""",
                (status, stale["id"], stale["started_at"]),
            )
    if stale_rows:
        log.warning("recovered %s stale selection plans", len(stale_rows))
    _close_expired_plans(now)
    rows = db.connect().execute(
        """SELECT p.*,u.selection_assistant_last_seen,u.selection_assistant_features
           FROM selection_plans p JOIN users u ON u.id=p.user_id
           WHERE p.status='scheduled' AND p.start_at<=? AND p.end_at>=?
           AND NOT EXISTS (SELECT 1 FROM node_dispatch WHERE kind='selection' AND plan_id=p.id)
           AND (p.next_attempt_at IS NULL OR p.next_attempt_at<=?)
           ORDER BY p.start_at,p.id LIMIT 100""",
        (now + PREPARE_SECONDS, now, now),
    ).fetchall()
    count = 0
    for row in rows:
        if _stop.is_set():
            break
        if _assistant_covers_plan(row, now):
            continue
        if enqueue(row["id"]):
            count += 1
    return count


def _assistant_covers_plan(row: sqlite3.Row, now: float) -> bool:
    last_seen = row["selection_assistant_last_seen"]
    if last_seen is None or last_seen < now - ASSISTANT_ONLINE_SECONDS:
        return False
    try:
        features = set(json.loads(row["selection_assistant_features"] or "[]"))
    except (TypeError, ValueError):
        features = set()
    return not (_required_features(_payload(row)) - features)


def _run_due_safe() -> None:
    try:
        run_due()
    except Exception as error:
        log.error("selection scheduler failed: %s", type(error).__name__)


def _loop() -> None:
    while not _stop.wait(0.25):
        _run_due_safe()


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
