"""小组件任务的分发、接收和失败回退。任务凭据仅发往教务域。"""

from __future__ import annotations

import contextlib
import json
import logging
import secrets
import sqlite3
from dataclasses import dataclass
from urllib.parse import urlparse

import requests
from requests.cookies import RequestsCookieJar, get_cookie_header

from .. import cas, crypto, db, jwxt
from ..polite import load_cookies
from .refresh_queue import widget_refresh_state
from .timetable_store import json_list

log = logging.getLogger("kebiao.service.widget")

WIDGET_TASK_TTL = 300  # 秒：任务有效期，也是这段时间里服务器不抢着刷
WIDGET_COURSE_HTML_MAX = 1024 * 1024


@dataclass(frozen=True)
class WidgetTask:
    task_id: str
    uid: int
    semester_id: int
    expires_at: float


def _task_from_row(r: sqlite3.Row) -> WidgetTask:
    return WidgetTask(r["task_id"], r["user_id"], r["semester_id"], r["expires_at"])


class WidgetUploadRejected(Exception):
    """上传的东西不能用（任务不对 / 过期 / 格式坏）：给脚本看的原因。"""


def has_active_widget_task(uid: int) -> bool:
    """该用户是否存在待交回的代抓任务：供 /upload 在读取 4MB 请求流前快速判权。"""
    return db.connect().execute("SELECT 1 FROM widget_tasks WHERE user_id=? LIMIT 1", (uid,)).fetchone() is not None


def _jwxt_cookie_header(jar, url: str) -> str:
    """按 url 算出浏览器会带的 Cookie 头；统一身份认证（authserver）的 cookie 本来就不匹配教务域名，这里再保险一次。"""
    only = RequestsCookieJar()
    for c in jar:
        if c.name != "CASTGC" and c.domain.lstrip(".") != cas.AUTH_HOST:
            only.set_cookie(c)
    return get_cookie_header(only, requests.Request("GET", url).prepare()) or ""


def _steps(uid: int, row: sqlite3.Row) -> list[dict[str, str]]:
    sid = row["current_semester_id"]
    urls = [("course", cas.COURSE_TABLE_URL), ("print", jwxt.print_data_url(sid))]
    semesters = [s for s in json_list(row["semesters_json"]) if isinstance(s, dict) and "id" in s and "name" in s]
    if not jwxt.week1_known(sid, semesters):
        urls.append(("detail", jwxt.semester_detail_url(sid)))
    try:
        cookies = crypto.decrypt_json(row["enc_cookies"], "cookies", uid)
        with requests.Session() as session:
            load_cookies(session, cookies)
            return [
                {"kind": kind, "url": url, "cookie": _jwxt_cookie_header(session.cookies, url)} for kind, url in urls
            ]
    except (crypto.CryptoError, TypeError, KeyError):
        return []


def _issue_task(uid: int, row: sqlite3.Row, now: float, *, can_fetch: bool) -> WidgetTask | None:
    """同一事务内复用或替换旧任务，避免两个并发请求各自签发一份。"""
    sid = row["current_semester_id"]
    with db.tx() as c:
        # feed 中的 pending 是快照。准备请求头期间也可能已有其他设备完成了刷新。
        if not c.execute(
            """SELECT 1 FROM users WHERE id=? AND status='ok' AND widget_fetch=1
               AND NOT EXISTS (SELECT 1 FROM node_dispatch WHERE kind='refresh' AND user_id=users.id)
               AND refresh_requested_at > COALESCE(last_success_at, 0)
               AND current_semester_id=? AND enc_cookies IS ?""",
            (uid, sid, row["enc_cookies"]),
        ).fetchone():
            return None
        previous = c.execute(
            """SELECT task_id, user_id, semester_id, expires_at FROM widget_tasks
               WHERE user_id=? ORDER BY expires_at DESC LIMIT 1""",
            (uid,),
        ).fetchone()
        if previous and (previous["semester_id"] != sid or previous["expires_at"] <= now):
            c.execute("DELETE FROM widget_tasks WHERE user_id=?", (uid,))
            c.execute(
                """UPDATE users SET widget_fetch_pending_until=NULL,
                   widget_fetch_fails=widget_fetch_fails+? WHERE id=?""",
                (int(previous["expires_at"] <= now), uid),
            )
            previous = None
        # 没有可用的教务会话时也要结算已经超时的任务，让服务器及时接手。
        if not can_fetch:
            return None
        if previous:
            return _task_from_row(previous)
        task = WidgetTask(secrets.token_urlsafe(18), uid, sid, now + WIDGET_TASK_TTL)
        c.execute(
            "INSERT INTO widget_tasks(task_id, user_id, semester_id, expires_at) VALUES(?,?,?,?)",
            (task.task_id, uid, sid, task.expires_at),
        )
        c.execute("UPDATE users SET widget_fetch_pending_until=? WHERE id=?", (task.expires_at, uid))
        return task


def widget_fetch_task(uid: int, now: float | None = None, pending: bool | None = None) -> dict | None:
    """小组件来取数据时：这个人此刻需要刷新（已在排队）、允许代抓、有可用的教务 cookie，就发一个任务。

    同一个人同时只有一个任务；还没过期的再来要就原样给（不顺延，免得坏掉的脚本一直挡着服务器）；
    上一个任务没交回来就过期了，记一次代抓失败。
    """
    now = db.now() if now is None else now

    if pending is False or (pending is None and not widget_refresh_state(uid, now)["pending"]):
        return None
    conn = db.connect()
    row = conn.execute(
        """SELECT enc_cookies, current_semester_id, semesters_json FROM users
           WHERE id=? AND status='ok' AND widget_fetch=1 AND current_semester_id IS NOT NULL
           AND (enc_cookies IS NOT NULL OR widget_fetch_pending_until IS NOT NULL)""",
        (uid,),
    ).fetchone()
    if not row:
        return None
    steps = _steps(uid, row) if row["enc_cookies"] else []
    task = _issue_task(uid, row, now, can_fetch=bool(steps and steps[0]["cookie"]))
    if not task:
        return None
    return {
        "id": task.task_id,
        "expires_in": max(0, round(task.expires_at - now)),
        "steps": steps,
        "headers": jwxt.PRINT_DATA_HEADERS,
        "login_hosts": [cas.AUTH_HOST],
    }


def consume(c: sqlite3.Connection, task: WidgetTask) -> None:
    """任务和对应结果在同一事务提交，重复上传或被替换的旧任务不能修改当前状态。"""
    deleted = c.execute("DELETE FROM widget_tasks WHERE task_id=? AND user_id=?", (task.task_id, task.uid))
    if not deleted.rowcount:
        raise WidgetUploadRejected("任务不存在")


def record_failure(task: WidgetTask, why: str) -> None:
    """保留既有排队请求，由服务器兜底；其他方式已完成刷新时不再重复排队。"""
    with db.tx() as c:
        consume(c, task)
        c.execute(
            """UPDATE users SET widget_fetch_fails=widget_fetch_fails+1, widget_fetch_pending_until=NULL,
               refresh_request_reason=CASE WHEN refresh_requested_at IS NOT NULL THEN ? ELSE refresh_request_reason END
               WHERE id=?""",
            (f"手机代抓未完成（{why}）", task.uid),
        )
    log.info("user %s: widget fetch failed: %s", task.uid, why)


def _lookup_task(uid: int, task_id: object, now: float) -> WidgetTask:
    if not isinstance(task_id, str):
        raise WidgetUploadRejected("任务不存在")
    conn = db.connect()
    row = conn.execute(
        "SELECT task_id, user_id, semester_id, expires_at FROM widget_tasks WHERE task_id=? AND user_id=?",
        (task_id, uid),
    ).fetchone()
    if not row:
        raise WidgetUploadRejected("任务不存在")
    task = _task_from_row(row)
    if task.expires_at <= now:
        record_failure(task, "任务已过期")
        raise WidgetUploadRejected("任务已过期")
    return task


def _logged_out(url) -> bool:
    if not isinstance(url, str):
        return False
    return urlparse(url).hostname == cas.AUTH_HOST or cas.is_jw_login_url(url)


class WidgetFallback(Exception):
    """上传本身合法，但需要服务器获取最新课表。"""


def read_upload(uid: int, body: dict, now: float) -> tuple[WidgetTask, dict]:
    """解析期间保留原任务供并发请求复用，成功时由调用方在保存事务中消费。"""
    task = _lookup_task(uid, body.get("id"), now)
    error = body.get("error")
    try:
        urls = body.get("final_urls") or []
        if not isinstance(urls, list):
            raise ValueError("返回地址格式不正确")
        if error or any(_logged_out(url) for url in urls[:10]):
            why = "教务登录态已过期" if error in (None, "expired") else "手机网络或学校出错"
            raise WidgetFallback(why)
        html, raw = body.get("course_html"), body.get("print_data")
        if not isinstance(html, str) or not isinstance(raw, str) or len(html) > WIDGET_COURSE_HTML_MAX:
            raise ValueError("上传内容不完整")
        page = jwxt.parse_course_page(html)
        print_data = jwxt.parse_print_data(raw)
        detail = None
        if isinstance(body.get("detail"), str) and len(body["detail"]) < 64 * 1024:
            with contextlib.suppress(ValueError):
                detail = json.loads(body["detail"])

        if page.current_semester_id != task.semester_id:
            raise WidgetFallback("当前学期已变化")
        return task, jwxt.build_timetable(page, task.semester_id, print_data, detail)
    except WidgetFallback as exc:
        record_failure(task, str(exc))
        raise
    except (ValueError, TypeError, OverflowError) as exc:
        record_failure(task, type(exc).__name__)
        raise WidgetUploadRejected("上传的课表无法解析") from None


def set_widget_fetch(uid: int, enabled: bool) -> None:
    with db.tx() as c:
        c.execute(
            """UPDATE users SET widget_fetch=?, widget_fetch_fails=0, widget_fetch_pending_until=NULL
                     WHERE id=?""",
            (1 if enabled else 0, uid),
        )
        if not enabled:
            c.execute("DELETE FROM widget_tasks WHERE user_id=?", (uid,))
