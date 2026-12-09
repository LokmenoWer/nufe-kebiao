"""对学校服务器"克制"的 HTTP 会话：普通请求限速，选课执行使用独立的短时高速限流。

所有发往 authserver / jwxt 的请求（包括重定向的每一跳）都经过 _PoliteAdapter.send()，
因此这里是唯一的节流点；名额按单跳占用，重定向时不会嵌套申请。普通链路全站每秒最多 3 次，
选课执行器调用 enable_selection_burst() 后使用独立的 6 并发、约每秒 12 次请求。两类链路都会按学校反应放慢：
- 429 / 503 带 Retry-After：全站暂停到指定时间（上限 10 分钟）；不带则暂停 30 秒；
- 5xx / 超时 / 连接失败：在最小间隔上再加一段惩罚间隔，连续出错翻倍（上限 60 秒），正常响应后逐步减半。
暂停期间后台刷新直接让路；交互请求最多等 INTERACTIVE_MAX_WAIT 秒，再久就报“学校繁忙”。
（进程内的锁只对单进程有效，所以服务必须只跑 1 个 worker。）
"""
from __future__ import annotations

import contextvars
import math
import os
import random
import threading
import time
from contextlib import contextmanager

import requests
from requests.adapters import HTTPAdapter

USER_AGENT = os.getenv(
    "UPSTREAM_USER_AGENT",
    "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/537.36 "
    "(KHTML, like Gecko) Chrome/126.0 Safari/537.36 nufe-kebiao/1.0",
)


def _env_number(name: str, default: float, *, integer: bool = False) -> float:
    raw = os.getenv(name, "").strip()
    try:
        value = int(raw) if integer else float(raw)
    except ValueError:
        return default
    return value if value > 0 else default


MAX_CONCURRENCY = int(_env_number("UPSTREAM_MAX_CONCURRENCY", 2, integer=True))
SELECTION_MAX_CONCURRENCY = 6
SELECTION_MIN_INTERVAL = 0.08
SELECTION_JITTER = 0.02
HARD_MIN_INTERVAL = 1 / 3  # 秒：任意两次请求的发起间隔下限，即全站每秒最多 3 次


def _min_interval(raw: str | None) -> float:
    """配置只能把间隔调大，不能低于硬下限。"""
    try:
        return max(HARD_MIN_INTERVAL, float(raw or HARD_MIN_INTERVAL))
    except ValueError:
        return HARD_MIN_INTERVAL


MIN_INTERVAL = _min_interval(os.getenv("UPSTREAM_MIN_INTERVAL"))
JITTER = 0.2  # 在最小间隔之上再随机多等 0~0.2 秒
TIMEOUT = _env_number("UPSTREAM_TIMEOUT", 20.0)

_prev_concurrency = globals().get("_prev_concurrency")
_slots: threading.BoundedSemaphore = (
    globals()["_slots"] if "_slots" in globals() and _prev_concurrency == MAX_CONCURRENCY
    else threading.BoundedSemaphore(MAX_CONCURRENCY)
)
_prev_concurrency = MAX_CONCURRENCY
_selection_slots: threading.BoundedSemaphore = globals().get("_selection_slots") or threading.BoundedSemaphore(
    SELECTION_MAX_CONCURRENCY)
_pace_lock: threading.Lock = globals().get("_pace_lock") or threading.Lock()
_last_request_at: float = globals().get("_last_request_at", 0.0)
_selection_pace_lock: threading.Lock = globals().get("_selection_pace_lock") or threading.Lock()
_selection_last_request_at: float = globals().get("_selection_last_request_at", 0.0)

# 交互请求（登录、手动刷新、验证码）占用上游时，后台刷新让路
_role: contextvars.ContextVar[str] = (
    globals().get("_role") or contextvars.ContextVar("upstream_role", default="interactive")
)
_interactive_waiters: int = globals().get("_interactive_waiters", 0)
_waiters_lock: threading.Lock = globals().get("_waiters_lock") or threading.Lock()


class UpstreamYield(Exception):
    """后台请求发现有交互请求在等上游（或全站在暂停访问），本轮让出。"""


class RelayFailed(Exception):
    """经 App 中继的请求没走通（手机断开、超时、要去教务以外的主机）。

    故意不继承 requests 的异常：这是中继手机的问题，不是学校的，不能记进上游健康度，
    也不能算作这个用户的刷新失败——调用方放弃这次中继，留给服务器直连刷新。
    """


class UpstreamCooldown(requests.exceptions.ConnectionError):
    """学校要求暂停访问，而交互请求不值得为此等太久。"""

    def __init__(self, retry_after: int):
        super().__init__(f"upstream cooling down for {retry_after}s")
        self.retry_after = retry_after


# ---- 上游健康度：自适应退避 ----
MAX_PENALTY = 60.0           # 秒：出错时额外增加的请求间隔上限
MAX_COOLDOWN = 600.0         # 秒：Retry-After 最多认 10 分钟
DEFAULT_COOLDOWN = 30.0      # 秒：429/503 没给 Retry-After 时暂停多久
INTERACTIVE_MAX_WAIT = 10.0  # 秒：暂停期间交互请求最多陪等多久
_health_lock: threading.Lock = globals().get("_health_lock") or threading.Lock()
_penalty: float = globals().get("_penalty", 0.0)
_cooldown_until: float = globals().get("_cooldown_until", 0.0)


def _retry_after(value: str | None) -> float | None:
    if not value:
        return None
    try:
        seconds = float(value.strip())
    except ValueError:
        return None  # HTTP-date 形式少见，按默认暂停处理
    return min(max(seconds, 1.0), MAX_COOLDOWN)


def _record(status: int | None, retry_after: str | None = None) -> None:
    """status=None 表示超时 / 连接失败。"""
    global _penalty, _cooldown_until
    with _health_lock:
        if status in (429, 503):
            pause = _retry_after(retry_after) or DEFAULT_COOLDOWN
            _cooldown_until = max(_cooldown_until, time.monotonic() + pause)
        if status is None or status >= 500 or status == 429:
            _penalty = min(MAX_PENALTY, max(1.0, _penalty * 2))
        else:
            _penalty = _penalty / 2 if _penalty >= 0.5 else 0.0


def health() -> tuple[float, float]:
    """(当前惩罚间隔, 剩余暂停秒数)：调度器据此调整后台刷新预算。"""
    with _health_lock:
        return _penalty, max(0.0, _cooldown_until - time.monotonic())


def cooldown_remaining() -> float:
    with _health_lock:
        return max(0.0, _cooldown_until - time.monotonic())


def reset_health() -> None:
    """测试用：清空退避状态。"""
    global _penalty, _cooldown_until
    with _health_lock:
        _penalty = 0.0
        _cooldown_until = 0.0


@contextmanager
def background_upstream():
    token = _role.set("background")
    try:
        yield
    finally:
        _role.reset(token)


def interactive_waiting() -> bool:
    with _waiters_lock:
        return _interactive_waiters > 0


def _pace(interactive: bool, selection: bool = False) -> None:
    global _last_request_at, _selection_last_request_at
    lock = _selection_pace_lock if selection else _pace_lock
    with lock:  # 持锁等待：所有线程的请求按发起时刻严格排队
        with _health_lock:
            penalty, resume_at = _penalty, _cooldown_until
        # 排队期间别人可能刚撞上 429：不能持锁陪睡到暂停结束
        pause = resume_at - time.monotonic()
        if pause > 0 and not interactive:
            raise UpstreamYield()
        if pause > INTERACTIVE_MAX_WAIT:
            raise UpstreamCooldown(math.ceil(pause))
        if selection:
            target = max(
                _selection_last_request_at + SELECTION_MIN_INTERVAL + min(penalty, 1.0) +
                random.uniform(0, SELECTION_JITTER),
                resume_at,
            )
            while (remaining := target - time.monotonic()) > 0:
                time.sleep(remaining)
            _selection_last_request_at = time.monotonic()
            return
        target = max(_last_request_at + MIN_INTERVAL + penalty + random.uniform(0, JITTER), resume_at)
        while (remaining := target - time.monotonic()) > 0:
            time.sleep(remaining)
        _last_request_at = time.monotonic()


class _PoliteAdapter(HTTPAdapter):
    """单跳网络请求：占名额、排队限速、记录健康度。每跳结束即释放名额。"""

    def __init__(self, *args, selection: bool = False, **kwargs):
        super().__init__(*args, **kwargs)
        self.selection = selection

    def send(self, request, **kwargs):  # type: ignore[override]
        interactive = _role.get() != "background"
        slots = _selection_slots if self.selection else _slots
        with slots:
            # 拿到名额后再看一眼：等待期间可能来了交互请求
            if not interactive and interactive_waiting():
                raise UpstreamYield()
            _pace(interactive, self.selection)  # 可能抛 UpstreamCooldown，不算连接失败
            try:
                r = super().send(request, **kwargs)
            except (requests.exceptions.ConnectionError, requests.exceptions.Timeout):
                _record(None)
                raise
            _record(r.status_code, r.headers.get("Retry-After"))
            return r


class PoliteSession(requests.Session):
    def __init__(self) -> None:
        super().__init__()
        self.mount("https://", _PoliteAdapter())
        self.mount("http://", _PoliteAdapter())
        self.headers.update({
            "User-Agent": USER_AGENT,
            "Accept-Language": "zh-CN,zh;q=0.9",
        })

    def enable_selection_burst(self) -> None:
        self.mount("https://", _PoliteAdapter(selection=True))
        self.mount("http://", _PoliteAdapter(selection=True))

    def send(self, request, **kwargs):  # type: ignore[override]
        # Session.request() 总会传 timeout=None，setdefault 不顶用
        if kwargs.get("timeout") is None:
            kwargs["timeout"] = TIMEOUT
        interactive = _role.get() != "background"
        if not interactive and (interactive_waiting() or cooldown_remaining() > 0):
            raise UpstreamYield()
        if interactive and (wait := cooldown_remaining()) > INTERACTIVE_MAX_WAIT:
            raise UpstreamCooldown(math.ceil(wait))
        if interactive:
            with _waiters_lock:
                global _interactive_waiters
                _interactive_waiters += 1
        try:
            return super().send(request, **kwargs)
        finally:
            if interactive:
                with _waiters_lock:
                    _interactive_waiters -= 1


def dump_cookies(session: requests.Session) -> list[dict]:
    return [
        {
            "name": c.name, "value": c.value, "domain": c.domain, "path": c.path,
            "secure": c.secure, "expires": c.expires,
        }
        for c in session.cookies
    ]


def load_cookies(session: requests.Session, cookies: list[dict]) -> None:
    if not isinstance(cookies, list):
        raise TypeError("cookie jar must be a list")
    for c in cookies:
        if (not isinstance(c, dict) or not isinstance(c.get("name"), str) or not isinstance(c.get("value"), str)
                or not isinstance(c.get("domain"), str) or not isinstance(c.get("path"), str)):
            continue
        try:
            session.cookies.set(
                c["name"], c["value"], domain=c["domain"], path=c["path"],
                secure=bool(c.get("secure")),
                expires=c.get("expires") if isinstance(c.get("expires"), int | float) else None,
            )
        except (AttributeError, TypeError, ValueError):
            continue
