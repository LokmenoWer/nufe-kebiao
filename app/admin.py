"""服务器管理员页：日志、在线人数、后台刷新排期、手机代抓与安卓 App。

- 密码只以 PBKDF2 哈希的形式放在 .env 的 ADMIN_PASSWORD_HASH 里；没配就整个后台不开放（404）。
  生成：python -m app.admin hash
- 管理员会话存在 SQLite（admin_sessions 表），服务热重载或重启后无需重新登录。
- 日志是进程内的环形缓冲，只保留最近 LOG_CAPACITY 条（热重载不清空）；更早的看 journalctl -u kebiao。
- 学号、姓名在页面上脱敏显示：管理员看排期不需要知道具体是谁。
"""
from __future__ import annotations

import base64
import collections
import hashlib
import hmac
import logging
import os
import platform
import secrets
import sys
import threading
import time
from typing import ClassVar

from fastapi import Depends, HTTPException, Request, Response

from . import (
    android_releases,
    assist,
    crypto,
    db,
    mobile_devices,
    node_alerts,
    node_client,
    polite,
    presence,
    refresh_policy,
    reloader,
    scheduler,
    service,
)
from .config import COOKIE_PATH, COOKIE_SECURE, DB_PATH, SCHEDULER_ENABLED, SCHEDULER_TICK

ADMIN_PASSWORD_HASH = os.getenv("ADMIN_PASSWORD_HASH", "").strip()
ENABLED = bool(ADMIN_PASSWORD_HASH)
ADMIN_COOKIE = "kb_admin"
SESSION_TTL = 12 * 3600
MAX_ADMIN_SESSIONS = 16
PBKDF2_ITERATIONS = 600_000
MAX_PBKDF2_ITERATIONS = 5_000_000
LOGIN_WINDOW = 900
IP_MAX_ATTEMPTS = 5
GLOBAL_MAX_FAILS = 15
LOG_CAPACITY = 2000
STARTED_AT: float = globals().get("STARTED_AT") or time.time()

log = logging.getLogger("kebiao.admin")


# ---------- 密码 ----------

def hash_password(password: str, iterations: int = PBKDF2_ITERATIONS) -> str:
    salt = os.urandom(16)
    dk = hashlib.pbkdf2_hmac("sha256", password.encode(), salt, iterations)
    b64 = lambda b: base64.b64encode(b).decode()  # noqa: E731
    return f"pbkdf2_sha256${iterations}${b64(salt)}${b64(dk)}"


def verify_password(password: str, stored: str) -> bool:
    try:
        algo, iterations, salt, expected = stored.split("$")
        iters = int(iterations)
        if algo != "pbkdf2_sha256" or not (1 <= iters <= MAX_PBKDF2_ITERATIONS):
            return False
        dk = hashlib.pbkdf2_hmac("sha256", password.encode(), base64.b64decode(salt), iters)
        return hmac.compare_digest(dk, base64.b64decode(expected))
    except (ValueError, TypeError):
        return False


# ---------- 会话（SQLite 持久化） ----------

def _session_key(token: str) -> str:
    """把当前密码哈希算进存储键：改密码后旧会话全部对不上，不必等 12 小时过期。"""
    return crypto.token_hash(f"{ADMIN_PASSWORD_HASH}:{token}")


def clear_login_attempts() -> None:
    try:
        with db.tx() as c:
            c.execute("DELETE FROM admin_login_attempts")
    except Exception as exc:
        log.warning("failed to clear admin login attempts: %s", type(exc).__name__)


def login_allowed(ip: str, now: float | None = None) -> bool:
    now = db.now() if now is None else now
    cutoff = now - LOGIN_WINDOW
    with db.tx() as c:
        c.execute("DELETE FROM admin_login_attempts WHERE at < ?", (cutoff,))
        global_fails = c.execute(
            "SELECT COUNT(*) FROM admin_login_attempts WHERE ok=0 AND at >= ?", (cutoff,)
        ).fetchone()[0]
        ip_fails = c.execute(
            "SELECT COUNT(*) FROM admin_login_attempts WHERE ip=? AND ok=0 AND at >= ?", (ip, cutoff)
        ).fetchone()[0]
        # 全局熔断不是一刀切拒绝：那样任何人用几个 IP 各错几次，就能把管理员（哪怕密码正确）一直锁在门外。
        # 熔断后每个 IP 在窗口内只剩 1 次出错机会：分布式爆破被压到每 IP 每窗口 1 次，没出过错的管理员照常能登录。
        allowed = 1 if global_fails >= GLOBAL_MAX_FAILS else IP_MAX_ATTEMPTS
        return ip_fails < allowed


def record_login_attempt(ip: str, ok: bool, now: float | None = None) -> None:
    now = db.now() if now is None else now
    with db.tx() as c:
        c.execute("INSERT INTO admin_login_attempts(ip, at, ok) VALUES(?,?,?)", (ip, now, int(ok)))


def login(response: Response) -> str:
    token, csrf = secrets.token_urlsafe(32), secrets.token_urlsafe(24)
    now = time.time()
    with db.tx() as c:
        c.execute("DELETE FROM admin_sessions WHERE expires_at < ?", (now,))
        c.execute(
            "INSERT INTO admin_sessions(token_hash, csrf, created_at, expires_at) VALUES(?,?,?,?)",
            (_session_key(token), csrf, now, now + SESSION_TTL))
        c.execute(
            """DELETE FROM admin_sessions WHERE token_hash NOT IN (
                   SELECT token_hash FROM admin_sessions ORDER BY created_at DESC, rowid DESC LIMIT ?
               )""",
            (MAX_ADMIN_SESSIONS,))
    # SameSite=Strict：后台没有从别的站点跳进来的需要
    response.set_cookie(ADMIN_COOKIE, token, max_age=SESSION_TTL, httponly=True, secure=COOKIE_SECURE,
                        samesite="strict", path=COOKIE_PATH)
    return csrf


def logout(request: Request, response: Response) -> None:
    token = request.cookies.get(ADMIN_COOKIE)
    if token:
        with db.tx() as c:
            c.execute("DELETE FROM admin_sessions WHERE token_hash=?", (_session_key(token),))
    response.delete_cookie(ADMIN_COOKIE, path=COOKIE_PATH, secure=COOKIE_SECURE, httponly=True, samesite="strict")


def current_admin(request: Request) -> str:
    """返回该会话的 csrf。后台未开放时一律 404，不暴露它的存在。"""
    if not ENABLED:
        raise HTTPException(404)
    token = request.cookies.get(ADMIN_COOKIE)
    if not token:
        raise HTTPException(401, "未登录")
    row = db.connect().execute(
        "SELECT csrf FROM admin_sessions WHERE token_hash=? AND expires_at > ?",
        (_session_key(token), time.time())).fetchone()
    if not row:
        raise HTTPException(401, "未登录")
    return row["csrf"]


def admin_csrf(request: Request, csrf: str = Depends(current_admin)) -> str:
    if not hmac.compare_digest(request.headers.get("x-csrf-token", ""), csrf):
        raise HTTPException(403, "CSRF 校验失败")
    return csrf


# ---------- 日志环形缓冲 ----------

class RingHandler(logging.Handler):
    def __init__(self, capacity: int = LOG_CAPACITY):
        super().__init__(logging.INFO)
        self.records: collections.deque = collections.deque(maxlen=capacity)
        self.seq = 0
        self._ring_lock = threading.Lock()

    def adopt(self, other: RingHandler) -> None:
        """热重载时接过旧实例的缓冲：日志不丢，同时用上新版的类。"""
        with other._ring_lock:
            self.records.extend(other.records)
            self.seq = other.seq

    def emit(self, record: logging.LogRecord) -> None:
        try:
            msg = record.getMessage()
        except Exception:
            msg = str(record.msg)
        with self._ring_lock:
            self.seq += 1
            self.records.append({"seq": self.seq, "at": record.created, "level": record.levelname,
                                 "logger": record.name, "message": msg[:2000]})

    # 不用 getLevelName：它对没注册的级别名返回 "Level XXX" 这类字符串，筛选两侧都得兜底；
    # 也不用 getLevelNamesMapping：3.11 才有，服务器是 3.10。这张表只有真实级别，查不到当 0
    _LEVELS: ClassVar[dict[str, int]] = {"DEBUG": logging.DEBUG, "INFO": logging.INFO, "WARNING": logging.WARNING,
                                         "ERROR": logging.ERROR, "CRITICAL": logging.CRITICAL}

    def since(self, after: int, level: str | None, query: str | None, limit: int) -> list[dict]:
        mapping = self._LEVELS
        floor = mapping.get(level, 0) if level else 0
        q = (query or "").lower()
        with self._ring_lock:
            rows = list(self.records)
        out = [r for r in rows if r["seq"] > after and mapping.get(r["level"], 0) >= floor
               and (not q or q in r["message"].lower() or q in r["logger"].lower())]
        return out[-limit:]


_prev_ring = globals().get("ring")
ring = RingHandler()
if _prev_ring is not None:
    ring.adopt(_prev_ring)


def install_log_capture() -> None:
    # uvicorn 的两个 logger 不向 root 传播，要单独挂；挂在 logger 上的脱敏 filter 先于 handler 执行
    for name in ("", "uvicorn", "uvicorn.access"):
        lg = logging.getLogger(name)
        for handler in list(lg.handlers):
            if type(handler).__name__ == "RingHandler" and handler is not ring:
                lg.removeHandler(handler)  # 热重载前的旧实例
        if ring not in lg.handlers:
            lg.addHandler(ring)


# ---------- 排期 ----------

def mask_id(student_id: str | None) -> str:
    """2023012345 → 2023****45：留年级和末两位，够区分，认不出是谁。"""
    s = student_id or ""
    if len(s) > 6:
        return s[:4] + "*" * (len(s) - 6) + s[-2:]
    return s[:1] + "*" * max(len(s) - 1, 0)


def mask_name(name: str | None) -> str:
    return (name[0] + "*" * (len(name) - 1)) if name else ""


def _scheduler_state() -> dict:
    penalty, cooldown = polite.health()
    b = scheduler._budget
    return {
        "enabled": SCHEDULER_ENABLED, "alive": scheduler.alive(), "tick_seconds": SCHEDULER_TICK,
        "budget_rps": round(b.rate, 3), "max_rps": b.max_rate, "tokens": round(b.tokens, 2),
        "upstream_penalty": round(penalty, 2), "upstream_cooldown": round(cooldown, 1),
        "last_tick": scheduler.last_tick, "node": {**node_client.status(), **node_alerts.snapshot()},
    }


def schedule(now: float | None = None) -> dict:
    now = db.now() if now is None else now
    conn = db.connect()
    rows = conn.execute(
        f"""SELECT id, student_id, name, cred_mode, status, fail_count, last_error, last_refresh_at, next_refresh_at,
                   refresh_request_reason, sso_session_only, keepalive_at, sso_touched_at, sso_lost_at,
                   next_class_slots, current_semester_id, widget_token_hash IS NOT NULL AS linked,
                   {service._WIDGET_COLS}, {service._SIGNAL_COLS} FROM users""").fetchall()  # noqa: S608 - constant column list
    queue = {uid: score for score, uid in service.candidates(now=now, limit=1_000_000)}
    devices = dict(conn.execute("SELECT user_id, COUNT(*) FROM mobile_devices GROUP BY user_id").fetchall())
    items = []
    for r in rows:
        sig = service.signals_of(r)
        tgt = refresh_policy.target(sig, now)
        if r["status"] in ("needs_rebind", "captcha"):
            nxt = None
        elif r["status"] == "error":
            nxt = r["next_refresh_at"]
        else:
            nxt = refresh_policy.next_due(sig, now)
        pending = bool(sig.refresh_requested_at and sig.refresh_requested_at > (sig.last_success_at or 0))
        items.append({
            "uid": r["id"], "student": mask_id(r["student_id"]),
            "name": mask_name(service.decrypt_user_name(r["name"], r["id"])),
            "status": r["status"], "fail_count": r["fail_count"], "last_error": r["last_error"],
            "sso_short": service.sso_short(r["cred_mode"], r["sso_session_only"]),
            "keepalive_at": r["keepalive_at"], "sso_touched_at": r["sso_touched_at"], "sso_lost_at": r["sso_lost_at"],
            "next_refresh_at": nxt, "target_minutes": round(tgt.seconds / 60),
            "reason": refresh_policy.reason(sig, now),
            "pending": pending, "pending_reason": r["refresh_request_reason"] if pending else None,
            "score": round(queue[r["id"]], 2) if r["id"] in queue else None,
            "last_refresh_at": r["last_refresh_at"], "last_success_at": r["last_success_at"],
            "last_seen_at": r["last_seen_at"], "next_class_at": r["next_class_at"],
            "password_saved": r["cred_mode"] == "password", "devices": devices.get(r["id"], 0),
            "phone": {
                "linked": bool(r["linked"]), "enabled": bool(r["widget_fetch"]), "ok_at": r["widget_fetch_ok_at"],
                "fails": r["widget_fetch_fails"], "running": (r["widget_fetch_pending_until"] or 0) > now,
                "waiting": r["id"] not in queue and service.waiting_for_phone(conn, r, now),
            },
        })
    # 已在队里的按逾期程度排最前，其余按预计时间；暂停的（无下次时间）放最后
    items.sort(key=lambda i: (i["score"] is None, -(i["score"] or 0), i["next_refresh_at"] is None,
                              i["next_refresh_at"] or 0))
    return {"now": now, "scheduler": _scheduler_state(), "due": len(queue), "items": items}


def recent_refreshes(limit: int = 60, trigger: str | None = None, failed_only: bool = False) -> list[dict]:
    where, args = [], []
    if trigger:
        where.append("l.trigger = ?")
        args.append(trigger)
    if failed_only:
        where.append("l.ok = 0")
    clause = f"WHERE {' AND '.join(where)}" if where else ""
    rows = db.connect().execute(
        f"""SELECT l.at, l.trigger, l.ok, l.message, u.student_id FROM refresh_log l
            JOIN users u ON u.id = l.user_id {clause} ORDER BY l.at DESC LIMIT ?""", (*args, limit)).fetchall()  # noqa: S608 - parameterized clauses
    return [{"at": r["at"], "trigger": r["trigger"], "ok": bool(r["ok"]), "message": r["message"],
             "student": mask_id(r["student_id"])} for r in rows]


# ---------- 手机代抓与安卓 App ----------

def _phone_stats(conn, now: float) -> dict:
    """手机代抓只统计生成了只读链接的人：没链接的人 widget_fetch 也默认是 1，但根本没有手机来领任务。"""
    rows = conn.execute(f"SELECT {service._WIDGET_COLS} FROM users WHERE widget_token_hash IS NOT NULL").fetchall()  # noqa: S608 - constant column list
    enabled = [r for r in rows if r["widget_fetch"]]
    return {
        "linked": len(rows), "enabled": len(enabled),
        "healthy": sum(service.widget_fetch_healthy(r, now) for r in enabled),
        "failing": sum(1 for r in enabled if r["widget_fetch_fails"]),
        "running": sum(1 for r in enabled if (r["widget_fetch_pending_until"] or 0) > now),
    }


def _device_stats(conn, now: float) -> dict:
    row = conn.execute("""SELECT COUNT(*) AS devices, COUNT(DISTINCT user_id) AS users,
                                 COALESCE(SUM(last_seen_at >= ?), 0) AS active_7d FROM mobile_devices""",
                       (now - 7 * 86400,)).fetchone()
    return dict(row)


def android() -> dict:
    now = db.now()
    conn = db.connect()
    rows = conn.execute(
        """SELECT d.name, d.created_at, d.last_seen_at, u.student_id FROM mobile_devices d
           JOIN users u ON u.id = d.user_id ORDER BY d.last_seen_at DESC LIMIT 200""").fetchall()
    return {
        "now": now, "phone": _phone_stats(conn, now), "device_stats": _device_stats(conn, now),
        "max_devices": mobile_devices.MAX_DEVICES,
        "pending_pairings": conn.execute("SELECT COUNT(*) FROM mobile_pairings WHERE expires_at > ?",
                                         (now,)).fetchone()[0],
        "devices": [{"student": mask_id(r["student_id"]), "name": r["name"], "created_at": r["created_at"],
                     "last_seen_at": r["last_seen_at"]} for r in rows],
        "releases": android_releases.status(),
        "app": assist.install_stats(now),
        "installs": assist.recent_installs(),
        "assist": assist.state(),
    }


# ---------- 概况 ----------

def overview() -> dict:
    conn = db.connect()
    now = time.time()
    status = {r["status"]: r["n"] for r in conn.execute("SELECT status, COUNT(*) AS n FROM users GROUP BY status")}
    since = now - 86400
    refresh_24h = {f"{r['trigger']}_{'ok' if r['ok'] else 'fail'}": r["n"] for r in conn.execute(
        "SELECT trigger, ok, COUNT(*) AS n FROM refresh_log WHERE at >= ? GROUP BY trigger, ok", (since,))}
    db_bytes = sum(os.path.getsize(p) for p in (DB_PATH, DB_PATH + "-wal") if os.path.exists(p))
    if sys.platform != "win32":     # Windows 没有 resource 模块，概况里省略峰值内存的数据返回
        import resource  # noqa: PLC0415 - unavailable on Windows
        rss = resource.getrusage(resource.RUSAGE_SELF).ru_maxrss   # macOS 是字节，Linux 是 KB
    else:
        rss = None
    return {
        "started_at": STARTED_AT, "now": now,
        "python": sys.version.split()[0], "platform": platform.platform(terse=True),
        "pid": os.getpid(),
        # resource 为 None 时内存探测一并置空
        "max_rss_mb": (round(rss / (1024 * 1024 if sys.platform == "darwin" else 1024), 1)
                       if rss is not None else None),
        "db_mb": round(db_bytes / 1024 / 1024, 2),
        "users": sum(status.values()), "user_status": status,
        "ics_subscribers": conn.execute("SELECT COUNT(*) FROM users WHERE ics_token_hash IS NOT NULL").fetchone()[0],
        "widget_users": conn.execute("SELECT COUNT(*) FROM users WHERE widget_token_hash IS NOT NULL").fetchone()[0],
        "email_users": conn.execute("SELECT COUNT(*) FROM users WHERE enc_email IS NOT NULL").fetchone()[0],
        "password_users": conn.execute("SELECT COUNT(*) FROM users WHERE cred_mode='password'").fetchone()[0],
        "sso_short_users": conn.execute(
            "SELECT COUNT(*) FROM users WHERE sso_session_only=1 AND cred_mode<>'password'").fetchone()[0],
        "refresh_24h": refresh_24h,
        "online": presence.online(),
        "scheduler": _scheduler_state(),
        "phone": _phone_stats(conn, now),
        "device_stats": _device_stats(conn, now),
        "app": assist.install_stats(now),
        "assist": assist.state(),
        "release_sync": android_releases.sync_state(),
        "reload": reloader.status(),
    }


if __name__ == "__main__":  # python -m app.admin hash
    import getpass

    if sys.argv[1:] != ["hash"]:
        sys.exit("用法：python -m app.admin hash")
    pw = getpass.getpass("管理员密码：")
    if len(pw) < 12:
        sys.exit("密码至少 12 位")
    sys.stdout.write(f"ADMIN_PASSWORD_HASH={hash_password(pw)}\n")
