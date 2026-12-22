"""主站预排课表刷新；节点只凭学校 Cookie 在本地计时执行。

主站取得结果后再验证账号和会话版本。计划消费、课表与刷新日志共用一次事务；
回执丢失时允许重复取结果，不重复落库或通知。
"""

from __future__ import annotations

import hashlib
import math
import sqlite3

from . import cas, db, jwxt, notify, polite, refresh_policy, service
from .services import refresh_queue

LOOKAHEAD = 5 * 60
START_WINDOW = 5 * 60
RENEW_ON_MAIN = "节点登录态已过期，等待主站续期"


def fingerprint(user: sqlite3.Row) -> str:
    """同一行号可能在删号后重用；同时防止覆盖重新登录、保活或其他方式刷到的新数据。"""
    version = tuple(user[k] for k in (
        "id", "student_id", "created_at", "status", "cred_mode", "last_refresh_at", "last_success_at",
    ))
    return hashlib.sha256(repr(version).encode() + (user["enc_cookies"] or b"")).hexdigest()


def upcoming() -> list[tuple[int, float]]:
    """只读预测窗口，不能以未来时间调用 candidates，否则会提前推进用户的下一节课。"""
    now = db.now()
    rows = db.connect().execute(
        f"""SELECT id, status, next_refresh_at, {refresh_queue.SIGNAL_COLS}, {refresh_queue.WIDGET_COLS}
            FROM users WHERE cred_mode<>'device' AND webvpn_enabled=0 AND enc_cookies IS NOT NULL
            AND (status='ok' OR (status='error' AND next_refresh_at BETWEEN ? AND ?))
            AND NOT EXISTS (SELECT 1 FROM node_dispatch WHERE kind='refresh' AND user_id=users.id)""",  # noqa: S608
        (now, now + LOOKAHEAD),
    )
    planned = []
    for row in rows:
        if row["status"] == "error":
            at = row["next_refresh_at"]
        else:
            # 小组件即将代抓时留给原来的调度逻辑，避免预排抢占手机的宽限期。
            if (row["widget_fetch_pending_until"] or 0) > now or refresh_queue.widget_fetch_healthy(row, now):
                continue
            at = refresh_policy.next_due(service.signals_of(row), now)
        if now < at <= now + LOOKAHEAD:
            planned.append((row["id"], at))
    return sorted(planned, key=lambda item: item[1])


def reserve(uid: int, when: float | None = None) -> bool:
    """在用户锁和写事务内复查到期状态。False 表示仍需由主站处理。"""
    from . import node_client  # noqa: PLC0415 - 仅主站需要 RPC 客户端

    with service._refresh_lock(uid), db.tx() as c:
        at = max(when or 0, db.now())
        if not service.still_due(uid, at):
            raise service.Busy()
        user = c.execute("SELECT * FROM users WHERE id=?", (uid,)).fetchone()
        if user["webvpn_enabled"] or user["refresh_request_reason"] == RENEW_ON_MAIN:
            return False
        cookies = service.app_cookies(service._decode_cookies(uid, user["enc_cookies"]))
        if not cookies:
            return False
        node_client.reserve(
            c, kind="refresh", user_id=uid, plan_id=None, execute_at=at, expires_at=at + START_WINDOW,
            fingerprint=fingerprint(user), payload={"cookies": cookies},
        )
    return True


def execute(payload: dict) -> dict:
    """节点执行一次。仅尝试 Cookie 续期，密码留在主站；UpstreamYield 由节点队列延后重试。"""
    with polite.background_upstream(), polite.PoliteSession() as session:
        polite.load_cookies(session, payload["cookies"])
        renewed = False
        try:
            data = jwxt.fetch_timetable(session)
        except jwxt.SessionExpired:
            renewed = cas.renew_with_tgc(session)
            if not renewed:
                return {"error": "session"}
            data = jwxt.fetch_timetable(session)
        return {"data": data, "cookies": polite.dump_cookies(session), "fetched_at": db.now(), "renewed": renewed}


def _valid(result: dict, user: sqlite3.Row, at: float) -> bool:
    data = result.get("data")
    fetched = result.get("fetched_at")
    return (
        not result.get("error") and isinstance(data, dict) and isinstance(data.get("student"), dict)
        and str(data["student"].get("code") or "") == user["student_id"]
        and isinstance(data.get("semester_id"), int) and data["semester_id"] == data.get("current_semester_id")
        and isinstance(data.get("semester_name"), str) and isinstance(data.get("semesters"), list)
        and isinstance(data.get("activities"), list) and all(isinstance(a, dict) for a in data["activities"])
        and isinstance(fetched, int | float) and math.isfinite(fetched) and at - 5 <= fetched <= db.now() + 30
    )


def _consume(job: sqlite3.Row, result: dict) -> None:
    uid = job["user_id"]
    changes = None
    failure = None
    with db.tx() as c:
        deleted = c.execute(
            "DELETE FROM node_dispatch WHERE job_id=? AND kind='refresh' AND user_id=?", (job["job_id"], uid),
        )
        if not deleted.rowcount or result.get("error") == "expired":
            return
        user = c.execute("SELECT * FROM users WHERE id=?", (uid,)).fetchone()
        if (not user or user["cred_mode"] == "device" or user["webvpn_enabled"]
                or fingerprint(user) != job["fingerprint"]):
            return
        if result.get("error") == "session":
            # 调度器下一轮按原预算调用 refresh_user。RPC 线程不等待主站访问学校。
            c.execute("UPDATE users SET refresh_requested_at=?, refresh_request_reason=? WHERE id=?",
                      (db.now(), RENEW_ON_MAIN, uid))
            return
        cookies = service.app_cookies(result.get("cookies"))
        if cookies and _valid(result, user, job["execute_at"]):
            fetched = min(result["fetched_at"], db.now())
            if fetched < (user["refresh_requested_at"] or 0):
                return  # 回收离线期间的结果时，不能抹掉之后才到的刷新请求
            changes = service._save_success(c, uid, cookies, result["data"], "scheduled", source_updated_at=fetched)
            if result.get("renewed"):
                c.execute("UPDATE users SET sso_touched_at=?, sso_lost_at=NULL WHERE id=?", (fetched, uid))
        else:
            outcome, paused = service._record_failure(c, uid, "scheduled", "error", "节点刷新失败，请稍后再试")
            if paused:
                failure = outcome
    if failure:
        service._notify_safely(notify.refresh_paused, uid, failure["status"], failure["message"])
    if changes:
        service._after_change(uid, "scheduled", changes)


def apply(job: sqlite3.Row, result: dict) -> bool:
    """False 表示用户正忙，保留结果等下次收取。"""
    try:
        with service._refresh_lock(job["user_id"]):
            _consume(job, result)
    except service.Busy:
        return False
    return True
