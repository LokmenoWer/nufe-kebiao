"""新选课系统：志愿计划、到点直发最终选课请求与结果查询。"""
from __future__ import annotations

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

from . import crypto, db, jwxt, service, webvpn
from .polite import PoliteSession, dump_cookies, load_cookies

log = logging.getLogger("kebiao.course_selection")

ENTRY_URL = "https://jwxt.nufe.edu.cn/student/for-std/course-select"
API_BASE = "https://jwxt.nufe.edu.cn/course-selection-api/api/v1/student/course-select"
PREPARE_SECONDS = 20
MAX_LESSONS = 500
FINAL_RETRIES = 2
RESULT_POLLS = 10
TZ = ZoneInfo("Asia/Shanghai")


class SelectionError(Exception):
    def __init__(self, message: str, status: int = 400, retryable: bool = False):
        super().__init__(message)
        self.status = status
        self.retryable = retryable


class SelectionFailed(Exception):
    pass


class SelectionUncertain(Exception):
    """请求可能已被学校接受：停止后续志愿，等待用户核对课表。"""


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
    if r.status_code >= 500:
        raise SelectionError("学校选课系统暂时不可用", 503, retryable=True)
    if r.status_code >= 400:
        raise SelectionError(f"学校选课接口返回 {r.status_code}", 502)
    try:
        body = r.json()
    except ValueError:
        raise SelectionError("学校选课接口返回了非 JSON 内容", 502) from None
    if not isinstance(body, dict):
        raise SelectionError("学校选课接口格式异常", 502)
    if body.get("result") not in (0, False, None):
        raise SelectionError(str(body.get("message") or "学校选课系统拒绝了请求"))
    return body.get("data")


def _session(uid: int) -> PoliteSession:
    row = db.connect().execute("SELECT enc_cookies FROM users WHERE id=?", (uid,)).fetchone()
    cookies = service._stored_cookies(uid)
    if not row or not cookies:
        raise SelectionError("学校登录态已失效，请重新登录", 401)
    vpn_session = webvpn.enabled_session(uid, cookies)
    if vpn_session is not None:
        return vpn_session
    session = PoliteSession()
    load_cookies(session, cookies)
    return session


def _save_session(uid: int, session: PoliteSession) -> None:
    cookies = [c for c in dump_cookies(session)
               if not isinstance(session, webvpn.WebVpnSession) or c["domain"].lstrip(".") != webvpn.VPN_HOST]
    with db.tx() as c:
        c.execute("UPDATE users SET enc_cookies=? WHERE id=?",
                  (crypto.encrypt_json(cookies, "cookies", uid), uid))
    webvpn.save_session(uid, session)


def _token(uid: int, session: PoliteSession) -> tuple[PoliteSession, str]:
    try:
        return session, entry_token(session)
    except jwxt.SessionExpired:
        pass
    if service._renew_with_tgc(session, uid):
        return session, entry_token(session)
    try:
        result = service.refresh_user(uid, "scheduled", session=session if isinstance(session, webvpn.WebVpnSession) else None)
    except service.Busy:
        raise SelectionError("学校登录态正在续期，请稍后再试", 409) from None
    if not result.get("ok"):
        raise SelectionError("学校登录态已失效，请重新登录", 401)
    if isinstance(session, webvpn.WebVpnSession):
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


def _lesson(raw: dict, selected: set[int]) -> dict | None:
    if not isinstance(raw.get("id"), int):
        return None
    groups = [g for g in raw.get("scheduleGroups") or [] if isinstance(g, dict) and isinstance(g.get("id"), int)]
    default = next((g for g in groups if g.get("default")), groups[0] if groups else None)
    course = raw.get("course") or {}
    minor = raw.get("minorCourse") or {}
    campus = raw.get("campus") or {}
    return {
        "id": raw["id"],
        "code": str(raw.get("code") or ""),
        "name": str(minor.get("nameZh") or raw.get("nameZh") or course.get("nameZh") or ""),
        "course_name": str(course.get("nameZh") or ""),
        "teachers": [str(t.get("nameZh") or "") for t in raw.get("teachers") or [] if isinstance(t, dict)],
        "time": str((raw.get("dateTimePlace") or {}).get("textZh") or ""),
        "campus": str(campus.get("nameZh") or ""),
        "limit_count": raw.get("limitCount"),
        "credits": course.get("credits"),
        "schedule_group_id": default.get("id") if default else None,
        "schedule_groups": [{"id": g["id"], "no": g.get("no"), "default": bool(g.get("default"))} for g in groups],
        "course_pack": raw.get("coursePackAssoc"),
        "selected": raw["id"] in selected,
    }


def _lessons(session: PoliteSession, token: str, student_id: int, turn_id: int) -> dict:
    options = _api(session, token, "GET", f"/{student_id}/turn/{turn_id}/select") or {}
    semester = options.get("semester") or {}
    semester_id = semester.get("id")
    if not isinstance(semester_id, int):
        raise SelectionError("选课批次缺少学期信息", 502)
    selected_data = _api(session, token, "GET", f"/selected-lessons/{turn_id}/{student_id}") or []
    selected = {x.get("id") for x in selected_data if isinstance(x, dict) and isinstance(x.get("id"), int)}
    payload = {"turnId": turn_id, "studentId": student_id, "semesterId": semester_id,
               "pageNo": 1, "pageSize": MAX_LESSONS, "canSelect": True}
    data = _api(session, token, "POST", f"/query-lesson/{student_id}/{turn_id}", payload=payload) or {}
    raw_lessons = data.get("lessons") or []
    lessons = [item for raw in raw_lessons if isinstance(raw, dict) if (item := _lesson(raw, selected))]
    page = data.get("pageInfo") or {}
    total = int(page.get("totalRows") or len(lessons))
    return {"semester_id": semester_id, "semester_name": str(semester.get("nameZh") or semester_id),
            "lessons": lessons, "selected_lesson_ids": sorted(selected), "total": total,
            "truncated": total > len(lessons)}


def lessons(uid: int, student_id: int, turn_id: int) -> dict:
    session = _session(uid)
    session, token = _token(uid, session)
    _require_student(session, token, student_id)
    turn = _turn(session, token, student_id, turn_id)
    if not turn:
        raise SelectionError("选课批次不存在或当前账号不可见", 404)
    result = _lessons(session, token, student_id, turn_id)
    _save_session(uid, session)
    return {**result, "turn": turn}


def _payload(row) -> dict:
    try:
        value = crypto.decrypt_json(row["payload_json"], "selection_plan", row["user_id"])
    except crypto.CryptoError:
        raise SelectionError("抢课计划已无法读取，请重新设置", 409) from None
    if not isinstance(value, dict):
        raise SelectionError("抢课计划数据异常，请重新设置", 409)
    return value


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
        "result_text": row["result_text"],
        "last_error": row["last_error"],
        "created_at": row["created_at"],
        "updated_at": row["updated_at"],
        "started_at": row["started_at"],
        "finished_at": row["finished_at"],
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


def save_plan(uid: int, student_id: int, turn_id: int, lesson_ids: list[int]) -> dict:
    if not 1 <= len(lesson_ids) <= 10 or len(set(lesson_ids)) != len(lesson_ids):
        raise SelectionError("请按顺序选择 1–10 个不重复志愿")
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
    catalog = _lessons(session, token, student_id, turn_id)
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
        if not lesson["schedule_group_id"]:
            raise SelectionError(f"{lesson['name']} 缺少默认分组，请前往学校选课系统操作")
        chosen.append({
            "id": lesson["id"], "code": lesson["code"], "name": lesson["name"],
            "teachers": lesson["teachers"], "time": lesson["time"],
            "request": {"lessonAssoc": lesson["id"], "virtualCost": None,
                        "scheduleGroupAssoc": lesson["schedule_group_id"]},
        })
    if len(chosen) > 10:
        raise SelectionError("最多设置 10 个按顺序尝试的志愿")
    now = db.now()
    payload = {"turn_name": turn["name"], "lessons": chosen}
    existing = db.connect().execute("SELECT status FROM selection_plans WHERE user_id=? AND turn_id=?",
                                    (uid, turn_id)).fetchone()
    if existing and existing["status"] in ("running", "success"):
        raise SelectionError("计划正在执行或已经成功，不能修改", 409)
    with db.tx() as c:
        c.execute("""INSERT INTO selection_plans(
                         user_id,student_assoc,turn_id,semester_id,start_at,end_at,payload_json,
                         status,attempts,selected_lesson_id,result_text,last_error,created_at,updated_at,
                         started_at,finished_at)
                     VALUES(?,?,?,?,?,?,?,'scheduled',0,NULL,NULL,NULL,?,?,NULL,NULL)
                     ON CONFLICT(user_id,turn_id) DO UPDATE SET
                         student_assoc=excluded.student_assoc,semester_id=excluded.semester_id,
                         start_at=excluded.start_at,end_at=excluded.end_at,payload_json=excluded.payload_json,
                         status='scheduled',attempts=0,selected_lesson_id=NULL,result_text=NULL,last_error=NULL,
                         updated_at=excluded.updated_at,started_at=NULL,finished_at=NULL""",
                  (uid, student_id, turn_id, catalog["semester_id"], turn["start_at"], turn["end_at"],
                   crypto.encrypt_json(payload, "selection_plan", uid), now, now))
    _save_session(uid, session)
    row = db.connect().execute("SELECT * FROM selection_plans WHERE user_id=? AND turn_id=?", (uid, turn_id)).fetchone()
    return _plan(row, payload)


def cancel_plan(uid: int, plan_id: int) -> None:
    with db.tx() as c:
        changed = c.execute("""UPDATE selection_plans SET status='cancelled',updated_at=?,finished_at=?
                             WHERE id=? AND user_id=? AND status IN ('scheduled','failed','cancelled')""",
                            (db.now(), db.now(), plan_id, uid)).rowcount
    if not changed:
        raise SelectionError("计划正在执行或已经结束，不能取消", 409)


def _claim(plan_id: int, uid: int | None, manual: bool) -> sqlite3.Row | None:
    now = db.now()
    with db.tx() as c:
        row = c.execute("SELECT * FROM selection_plans WHERE id=?", (plan_id,)).fetchone()
        if not row or (uid is not None and row["user_id"] != uid) or row["status"] not in ("scheduled", "failed"):
            return None
        if manual and not row["start_at"] <= now <= row["end_at"]:
            raise SelectionError("当前不在选课时间内，计划会在开放时自动执行")
        if not manual and (row["start_at"] > now + PREPARE_SECONDS or row["end_at"] < now):
            return None
        changed = c.execute("""UPDATE selection_plans SET status='running',attempts=attempts+1,
                             started_at=?,updated_at=?,finished_at=NULL,last_error=NULL
                             WHERE id=? AND status IN ('scheduled','failed')""", (now, now, plan_id)).rowcount
        return c.execute("SELECT * FROM selection_plans WHERE id=?", (plan_id,)).fetchone() if changed else None


_executor: ThreadPoolExecutor = globals().get("_executor") or ThreadPoolExecutor(
    max_workers=4, thread_name_prefix="course-select")
_stop: threading.Event = globals().get("_stop") or threading.Event()
_thread: threading.Thread | None = globals().get("_thread")


def enqueue(plan_id: int, uid: int | None = None, manual: bool = False) -> dict | None:
    row = _claim(plan_id, uid, manual)
    if not row:
        return None
    _executor.submit(_execute, row)
    return _plan(row)


def _error_message(data) -> str:
    if not isinstance(data, dict):
        return "学校未返回选课结果"
    error = data.get("errorMessage")
    if isinstance(error, str):
        return error
    if isinstance(error, dict):
        return str(error.get("textZh") or error.get("text") or error.get("textEn") or "选课失败")
    return "选课失败"


def _selected(session: PoliteSession, token: str, student_id: int, turn_id: int, lesson_id: int) -> bool:
    data = _api(session, token, "GET", f"/selected-lessons/{turn_id}/{student_id}") or []
    return any(isinstance(x, dict) and x.get("id") == lesson_id for x in data)


def _submit(session: PoliteSession, token: str, student_id: int, turn_id: int, request_data: dict):
    payload = {"studentAssoc": student_id, "courseSelectTurnAssoc": turn_id,
               "requestMiddleDtos": [request_data], "coursePackAssoc": None}
    request_id = _api(session, token, "POST", "/add-request", payload=payload)
    if not isinstance(request_id, str | int):
        raise SelectionError("学校没有返回选课请求编号", 502, retryable=True)
    return request_id


def _wait_result(session: PoliteSession, token: str, student_id: int, request_id) -> dict:
    for index in range(RESULT_POLLS):
        data = _api(session, token, "GET", f"/add-drop-response/{student_id}/{request_id}")
        if data:
            return data
        if index + 1 < RESULT_POLLS:
            time.sleep(2)
    raise SelectionUncertain("学校处理超时，选课结果未知，请先核对教务课表")


def _touch_running(plan_id: int) -> None:
    with db.tx() as c:
        c.execute("UPDATE selection_plans SET started_at=?,updated_at=? WHERE id=? AND status='running'",
                  (db.now(), db.now(), plan_id))


def _finish(plan_id: int, status: str, *, lesson_id: int | None = None, message: str = "") -> None:
    now = db.now()
    with db.tx() as c:
        if status == "success":
            c.execute("""UPDATE selection_plans SET status='success',selected_lesson_id=?,result_text=?,
                         last_error=NULL,updated_at=?,finished_at=? WHERE id=? AND status='running'""",
                      (lesson_id, message or "选课成功", now, now, plan_id))
        else:
            c.execute("""UPDATE selection_plans SET status='failed',last_error=?,updated_at=?,finished_at=?
                         WHERE id=? AND status='running'""", (message or "所有志愿均未选中", now, now, plan_id))


def _succeed(row, session: PoliteSession, lesson: dict) -> None:
    plan_id, uid = row["id"], row["user_id"]
    _finish(plan_id, "success", lesson_id=lesson["id"], message=f"已选中 {lesson['name']}")
    _save_session(uid, session)
    try:
        service.refresh_user(uid, "scheduled", row["semester_id"],
                             session=session if isinstance(session, webvpn.WebVpnSession) else None)
        if isinstance(session, webvpn.WebVpnSession):
            _save_session(uid, session)
    except Exception as error:
        log.info("selection plan=%s timetable refresh deferred: %s", plan_id, type(error).__name__)
        service.request_refresh(uid, "抢课成功")
    log.info("selection plan=%s user=%s succeeded lesson=%s", plan_id, uid, lesson["id"])


def _execute(row) -> None:
    try:
        _execute_guarded(row)
    except SelectionUncertain as error:
        _finish(row["id"], "failed", message=str(error))
    except webvpn.VpnError as error:
        _finish(row["id"], "failed", message=str(error))
    except Exception as error:
        log.warning("selection plan=%s crashed: %s", row["id"], type(error).__name__)
        message = str(error) if isinstance(error, SelectionError) else "执行异常，请核对教务课表后重试"
        _finish(row["id"], "failed", message=message)


def _execute_guarded(row) -> None:
    plan_id, uid = row["id"], row["user_id"]
    payload = _payload(row)
    student_id, turn_id = row["student_assoc"], row["turn_id"]
    session = _session(uid)
    session, token = _token(uid, session)
    while (remaining := row["start_at"] - db.now()) > 0:
        time.sleep(min(remaining, 0.5))
    last_error = "所有志愿均未选中"
    for lesson in payload.get("lessons") or []:
        _touch_running(plan_id)
        lesson_id = lesson["id"]
        try:
            for attempt in range(FINAL_RETRIES):
                _touch_running(plan_id)
                try:
                    request_id = _submit(session, token, student_id, turn_id, lesson["request"])
                    result = _wait_result(session, token, student_id, request_id)
                    if result.get("success"):
                        _succeed(row, session, lesson)
                        return
                    raise SelectionFailed(_error_message(result))
                except jwxt.SessionExpired:
                    session, token = _token(uid, session)
                    if _selected(session, token, student_id, turn_id, lesson_id):
                        _succeed(row, session, lesson)
                        return
                    if attempt + 1 >= FINAL_RETRIES:
                        raise SelectionUncertain("学校登录态中断，选课结果未知，请先核对教务课表") from None
                except (requests.RequestException, SelectionError) as error:
                    if isinstance(error, SelectionError) and not error.retryable:
                        raise SelectionFailed(str(error)) from None
                    if _selected(session, token, student_id, turn_id, lesson_id):
                        _succeed(row, session, lesson)
                        return
                    if attempt + 1 >= FINAL_RETRIES:
                        raise SelectionUncertain("学校网络异常，选课结果未知，请先核对教务课表") from None
                    time.sleep(0.5)
        except SelectionFailed as error:
            last_error = str(error)
            log.info("selection plan=%s lesson=%s not selected", plan_id, lesson_id)
        except SelectionUncertain:
            raise
        except (requests.RequestException, jwxt.SessionExpired, SelectionError) as error:
            last_error = str(error) if isinstance(error, SelectionError) else "学校登录态或网络异常"
            log.warning("selection plan=%s failed: %s", plan_id, type(error).__name__)
    _finish(plan_id, "failed", message=last_error)


def run_due() -> int:
    now = db.now()
    stale = db.connect().execute("""UPDATE selection_plans SET status='scheduled' WHERE status='running'
                                 AND started_at<?""", (now - 300,))
    if stale.rowcount:
        log.warning("recovered %s stale selection plans", stale.rowcount)
    rows = db.connect().execute("""SELECT id FROM selection_plans WHERE status='scheduled'
                                AND start_at<=? AND end_at>=? ORDER BY start_at,id LIMIT 100""",
                                (now + PREPARE_SECONDS, now)).fetchall()
    count = 0
    for row in rows:
        if _stop.is_set():
            break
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
        _executor = ThreadPoolExecutor(max_workers=4, thread_name_prefix="course-select")
    if _thread is None or not _thread.is_alive():
        _thread = threading.Thread(target=_loop, name="course-selection", daemon=True)
        _thread.start()


def stop() -> None:
    _stop.set()
    if _thread:
        _thread.join(timeout=1)
    _executor.shutdown(wait=False, cancel_futures=True)
