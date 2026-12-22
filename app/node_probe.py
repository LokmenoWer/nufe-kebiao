"""节点在开抢前只读检查教务会话，不提交选课、不续期、不改写 Cookie。"""
from __future__ import annotations

import sqlite3
import threading
import time

import requests

from . import db, jwxt, polite, service
from .core.state import preserve

_lock: threading.Lock = preserve(globals(), "_lock", threading.Lock)
_EARLIEST = 180
_LATEST = 35
_SLOW_MS = 2500
_DEFER_SECONDS = 5


def read(job_id: str) -> dict | None:
    row = db.connect().execute(
        """SELECT c.code, c.latency_ms, c.checked_at FROM node_checks c JOIN node_jobs j USING(job_id)
           WHERE c.job_id=? AND j.kind='selection' AND j.state='waiting'""", (job_id,),
    ).fetchone()
    return dict(row) if row else None


def _candidate() -> sqlite3.Row | None:
    now = db.now()
    # 计划、临时账号和 Cookie 必须取自同一快照。临时账号删除后 SQLite 会复用整数主键。
    with db.tx() as c:
        return c.execute(
            """SELECT j.job_id, j.local_id, p.id AS plan_id, u.enc_cookies
               FROM node_jobs j JOIN selection_plans p ON p.user_id=j.local_id
               JOIN users u ON u.id=j.local_id AND u.student_id='node-selection-' || j.job_id
               LEFT JOIN node_checks ck ON ck.job_id=j.job_id
               WHERE j.kind='selection' AND j.state='waiting' AND j.expires_at>?
                 AND p.status='scheduled' AND p.started_at IS NULL AND p.start_at BETWEEN ? AND ?
                 AND (ck.job_id IS NULL OR (ck.code='cooldown' AND ck.checked_at<=?))
               ORDER BY p.start_at, p.id LIMIT 1""",
            (now, now + _LATEST, now + _EARLIEST, now - _DEFER_SECONDS),
        ).fetchone()


def _check(cookies: list[dict]) -> str:
    if not cookies:
        return "session"
    with polite.background_upstream(), polite.PoliteSession() as session:
        session.request_timeout = 4
        polite.load_cookies(session, cookies)
        try:
            valid = jwxt.touch(session)
        except polite.UpstreamCooldown:
            return "cooldown"
        except requests.RequestException as exc:
            if exc.response is not None and exc.response.status_code in (429, 503):
                return "cooldown"
            return "network"
        # touch 对 429 返回 False，适配器同时设置全站暂停，不能误报为登录失效。
        if polite.cooldown_remaining() > 0:
            return "cooldown"
        return "ok" if valid else "session"


def _save(job: sqlite3.Row, code: str, latency_ms: int) -> bool:
    with db.tx() as c:
        # 访问学校期间可能已撤回给本地助手，或已进入执行阶段。迟到的预检不再影响执行权。
        written = c.execute(
            """INSERT INTO node_checks(job_id, code, latency_ms, checked_at)
               SELECT j.job_id, ?, ?, ? FROM node_jobs j JOIN selection_plans p ON p.user_id=j.local_id
               WHERE j.job_id=? AND j.state='waiting' AND j.local_id=?
                 AND p.id=? AND p.status='scheduled' AND p.started_at IS NULL
               ON CONFLICT(job_id) DO UPDATE SET code=excluded.code, latency_ms=excluded.latency_ms,
                 checked_at=excluded.checked_at WHERE node_checks.code='cooldown'""",
            (code, latency_ms, db.now(), job["job_id"], job["local_id"], job["plan_id"]),
        )
        return written.rowcount == 1


def run_once() -> bool:
    """每轮最多检查一份即将开放的计划。限流期间延后，始终让出交互和正式抢课的名额。"""
    if polite.cooldown_remaining() > 0 or polite.interactive_waiting() or not _lock.acquire(blocking=False):
        return False
    try:
        job = _candidate()
        if not job:
            return False
        cookies = service._decode_cookies(job["local_id"], job["enc_cookies"])
        started = time.monotonic()
        try:
            code = _check(cookies)
        except polite.UpstreamYield:
            return False
        latency = round((time.monotonic() - started) * 1000)
        if code == "ok" and latency > _SLOW_MS:
            code = "slow"
        return _save(job, code, latency)
    finally:
        _lock.release()
