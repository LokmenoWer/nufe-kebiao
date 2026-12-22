"""对学校服务器"克制"的 HTTP 会话：普通请求限速，选课执行使用独立的短时高速限流。

所有发往 authserver / jwxt 的请求（包括重定向的每一跳）都经过 _PoliteAdapter.send()，
因此这里是唯一的节流点；名额按单跳占用，重定向时不会嵌套申请。普通链路全站每秒最多 3 次，
选课执行使用独立的 6 并发、约每秒 12 次请求，批次开放后 5 秒内的提交和查询可用 12 并发、每秒 24 次。
两类链路都会按学校反应放慢：
- 429 / 503 带 Retry-After：全站暂停到指定时间（上限 10 分钟）；不带则暂停 30 秒；
- 5xx / 超时 / 连接失败：在最小间隔上再加一段惩罚间隔，连续出错翻倍（上限 60 秒），正常响应后逐步减半。
暂停期间后台刷新直接让路；交互请求最多等 INTERACTIVE_MAX_WAIT 秒，再久就报“学校繁忙”。
主站和出口节点各只跑 1 个 worker。启用节点计划后，经节点转发的每一跳还须借用节点进程的同一组名额。
"""
from __future__ import annotations

import contextvars
import math
import os
import random
import secrets
import threading
import time
from collections.abc import Callable
from concurrent.futures import CancelledError
from contextlib import ExitStack, contextmanager, nullcontext, suppress
from copy import copy
from urllib.parse import urlsplit

import requests
from requests.adapters import HTTPAdapter
from requests.utils import select_proxy

from . import config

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
OPENING_SECONDS = 5.0
OPENING_MAX_CONCURRENCY = 12
OPENING_MIN_INTERVAL = 1 / 24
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
_selection_slots: threading.Condition = (
    globals()["_selection_slots"] if isinstance(globals().get("_selection_slots"), threading.Condition)
    else threading.Condition()
)
_selection_active: int = globals().get("_selection_active", 0)
_pace_lock: threading.Lock = globals().get("_pace_lock") or threading.Lock()
_last_request_at: float = globals().get("_last_request_at", 0.0)
_selection_pace_lock: threading.Lock = globals().get("_selection_pace_lock") or threading.Lock()
_selection_last_request_at: float = globals().get("_selection_last_request_at", 0.0)

# 交互请求（登录、手动刷新、验证码）占用上游时，后台刷新让路
_role: contextvars.ContextVar[str] = (
    globals().get("_role") or contextvars.ContextVar("upstream_role", default="interactive")
)
_direct_selection: contextvars.ContextVar[bool] = (
    globals().get("_direct_selection") or contextvars.ContextVar("direct_selection", default=False)
)
_interactive_waiters: int = globals().get("_interactive_waiters", 0)
_waiters_lock: threading.Lock = globals().get("_waiters_lock") or threading.Lock()
_rpc_deadline: contextvars.ContextVar[float | None] = contextvars.ContextVar("rpc_deadline", default=None)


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


def observe_cooldown(seconds: float) -> None:
    """同步节点收到的学校暂停要求。重复心跳不叠加处罚，也不能缩短主站已有的暂停。"""
    global _cooldown_until
    if math.isfinite(seconds) and seconds > 0:
        with _health_lock:
            _cooldown_until = max(_cooldown_until, time.monotonic() + min(seconds, MAX_COOLDOWN))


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


@contextmanager
def direct_selection():
    """主站取得执行权后，在执行线程内为本轮选课及续期创建直连会话。"""
    token = _direct_selection.set(True)
    try:
        yield
    finally:
        _direct_selection.reset(token)


def interactive_waiting() -> bool:
    with _waiters_lock:
        return _interactive_waiters > 0


@contextmanager
def _interactive_request():
    global _interactive_waiters
    with _waiters_lock:
        _interactive_waiters += 1
    try:
        yield
    finally:
        with _waiters_lock:
            _interactive_waiters -= 1


def _remaining() -> float | None:
    deadline = _rpc_deadline.get()
    return None if deadline is None else max(0.0, deadline - time.monotonic())


@contextmanager
def _acquired(lock):
    """RPC 断线后不再无限排队。节点本地任务沿用正常阻塞行为。"""
    wait = _remaining()
    if not (lock.acquire() if wait is None else lock.acquire(timeout=wait)):
        raise UpstreamCooldown(1)
    try:
        yield
    finally:
        lock.release()


def _sleep_until(target: float) -> None:
    if (deadline := _rpc_deadline.get()) is not None and target > deadline:
        raise UpstreamCooldown(max(1, math.ceil(target - time.monotonic())))
    if (remaining := target - time.monotonic()) > 0:
        time.sleep(remaining)


def selection_opening(start_at: float | None) -> bool:
    return start_at is not None and 0 <= time.time() - start_at < OPENING_SECONDS


def _pace(interactive: bool, selection: bool = False, start_at: float | None = None) -> None:
    global _last_request_at, _selection_last_request_at
    lock = _selection_pace_lock if selection else _pace_lock
    with _acquired(lock):  # 持锁等待：所有线程的请求按发起时刻严格排队
        with _health_lock:
            penalty, resume_at = _penalty, _cooldown_until
        # 排队期间别人可能刚撞上 429：不能持锁陪睡到暂停结束
        pause = resume_at - time.monotonic()
        if pause > 0 and not interactive:
            raise UpstreamYield()
        if pause > INTERACTIVE_MAX_WAIT:
            raise UpstreamCooldown(math.ceil(pause))
        if selection:
            normal = SELECTION_MIN_INTERVAL + random.uniform(0, SELECTION_JITTER)
            while True:
                interval = OPENING_MIN_INTERVAL if selection_opening(start_at) else normal
                target = max(_selection_last_request_at + interval + min(penalty, 1.0), resume_at)
                if target <= time.monotonic():
                    break
                _sleep_until(target)
            _selection_last_request_at = time.monotonic()
            return
        target = max(_last_request_at + MIN_INTERVAL + penalty + random.uniform(0, JITTER), resume_at)
        while target > time.monotonic():
            _sleep_until(target)
        _last_request_at = time.monotonic()


@contextmanager
def _selection_slot(start_at: float | None, interactive: bool):
    """平时和开抢共用一个计数器，窗口结束后等待在途请求回落到常规上限。"""
    global _selection_active

    def available() -> bool:
        return _selection_active < (OPENING_MAX_CONCURRENCY if selection_opening(start_at) else SELECTION_MAX_CONCURRENCY)

    while True:
        with _selection_slots:
            if not _selection_slots.wait_for(available, timeout=_remaining()):
                raise UpstreamCooldown(1)
        _pace(interactive, True, start_at)
        with _selection_slots:
            # 等速度配额时可能刚好跨过 5 秒边界。
            if available():
                _selection_active += 1
                break
    try:
        yield
    finally:
        with _selection_slots:
            _selection_active -= 1
            _selection_slots.notify_all()


@contextmanager
def _request_slot(selection: bool, start_at: float | None, interactive: bool):
    with _selection_slot(start_at, interactive) if selection else _acquired(_slots):
        if not interactive and interactive_waiting():
            raise UpstreamYield()
        if not selection:
            _pace(interactive)
        # 限流排队期间可能出现新一轮暂停。
        if (pause := cooldown_remaining()) > 0:
            if not interactive:
                raise UpstreamYield()
            raise UpstreamCooldown(math.ceil(pause))
        yield


# 每张票对应一个已取得的本地名额。主站未能回报时，由计时器归还；两条路径只结算一次。
_LEASE_TTL = max(90.0, 3 * TIMEOUT)
_lease_lock: threading.Lock = globals().get("_lease_lock") or threading.Lock()
_leases: dict[str, tuple[ExitStack, threading.Timer]] = globals().get("_leases", {})


def remote_acquire(data: dict) -> dict:
    """供节点的内部 RPC 调用，和自主计划共用并发数、发起间隔、交互优先级和退避。"""
    ticket, interactive = data["ticket"], data["interactive"]
    start_at = data.get("start_at")
    if not isinstance(ticket, str) or len(ticket) != 32 or not all(c in "0123456789abcdef" for c in ticket):
        raise ValueError("invalid ticket")
    if not isinstance(interactive, bool) or not isinstance(data["selection"], bool):
        raise ValueError("invalid request type")
    if start_at is not None and (not isinstance(start_at, int | float) or not math.isfinite(start_at)):
        raise ValueError("invalid start time")
    deadline = _rpc_deadline.set(time.monotonic() + INTERACTIVE_MAX_WAIT)
    try:
        with ExitStack() as stack:
            if interactive:
                stack.enter_context(_interactive_request())
            stack.enter_context(_request_slot(data["selection"], start_at, interactive))
            timer = threading.Timer(_LEASE_TTL, remote_release, args=({"ticket": ticket},))
            timer.daemon = True
            with _lease_lock:
                if ticket in _leases:
                    raise ValueError("duplicate ticket")
                timer.start()
                _leases[ticket] = stack.pop_all(), timer
            return {"granted": True}
    except UpstreamCooldown as exc:
        return {"granted": False, "retry_after": exc.retry_after}
    except UpstreamYield:
        return {"granted": False, "retry_after": max(1, math.ceil(cooldown_remaining()))}
    finally:
        _rpc_deadline.reset(deadline)


def remote_release(data: dict) -> dict:
    """不接收请求的 URL、凭据或响应正文。失联时按一次连接失败计入退避。"""
    with _lease_lock:
        lease = _leases.pop(data["ticket"], None)
    if lease is None:
        return {"released": False}
    stack, timer = lease
    timer.cancel()
    with stack:
        status, retry_after = data.get("status"), data.get("retry_after")
        if data.get("sent", True):
            _record(status if isinstance(status, int) else None, retry_after if isinstance(retry_after, str) else None)
    return {"released": True}


@contextmanager
def _node_slot(selection: bool, start_at: float | None, interactive: bool):
    from . import node_client  # noqa: PLC0415 - 仅主站启用节点计划时需要 RPC
    ticket = secrets.token_hex(16)
    grant = node_client.call("acquire", {
        "ticket": ticket, "selection": selection, "start_at": start_at, "interactive": interactive,
    }, timeout=INTERACTIVE_MAX_WAIT + 2)
    if grant.get("granted") is not True:
        if not interactive:
            raise UpstreamYield()
        raise UpstreamCooldown(grant.get("retry_after") or 1)
    report = {"ticket": ticket, "status": None, "retry_after": None, "sent": False}
    try:
        yield report
    finally:
        # 已完成的选课 POST 绝不能因反馈断线被误判失败并重发。失联时由节点超时回收。
        with suppress(requests.RequestException):
            node_client.call("release", report, timeout=2)


_SCHOOL_HOSTS = frozenset({"jwxt.nufe.edu.cn", "authserver.nufe.edu.cn"})


class _PoliteAdapter(HTTPAdapter):
    """单跳网络请求：占名额、排队限速、记录健康度。每跳结束即释放名额。"""

    def __init__(self, *args, selection: bool = False, can_submit: Callable[[], bool] | None = None,
                 node_proxy: str = "", direct: bool = False, **kwargs):
        super().__init__(*args, **kwargs)
        self.node_proxy = node_proxy
        self.direct = direct
        self.selection = selection
        self.can_submit = can_submit
        self.start_at: float | None = None

    def _via_node(self, url: str, kwargs: dict) -> bool:
        """仅修改本跳的参数。VPN 或调用方显式指定的代理优先，手机中继使用独立适配器。"""
        if not (self.node_proxy or self.direct) or select_proxy(url, kwargs.get("proxies")):
            return False
        target = urlsplit(url)
        if target.hostname not in _SCHOOL_HOSTS:
            return False
        if target.scheme != "https" or target.port not in (None, 443):
            raise requests.ConnectionError("教务出口只允许 HTTPS 443")
        if self.direct:
            return False
        kwargs["proxies"] = {"https": self.node_proxy}
        return True

    def send(self, request: requests.PreparedRequest, *args, **kwargs) -> requests.Response:
        interactive = _role.get() != "background"
        path = request.path_url.partition("?")[0]
        opening_api = path.endswith("/add-request") or "/add-drop-response/" in path or "/selected-lessons/" in path
        start_at = self.start_at if opening_api else None
        shared = self._via_node(request.url or "", kwargs) and config.SCHOOL_NODE_PLANS
        remote = _node_slot(self.selection, start_at, interactive) if shared else nullcontext()
        with _request_slot(self.selection, start_at, interactive), remote as report:
            # 远程排队期间可能需要让路，另一个志愿也可能已经成功。
            if not interactive and interactive_waiting():
                raise UpstreamYield()
            if shared and (pause := cooldown_remaining()) > 0:
                raise UpstreamCooldown(math.ceil(pause))
            if self.can_submit and request.method == "POST" and not self.can_submit():
                raise CancelledError()
            if report is not None:
                report["sent"] = True
            try:
                r = super().send(request, *args, **kwargs)
            except (requests.exceptions.ConnectionError, requests.exceptions.Timeout):
                _record(None)
                raise
            if report is not None:
                report.update(status=r.status_code, retry_after=r.headers.get("Retry-After"))
            _record(r.status_code, r.headers.get("Retry-After"))
            return r


class PoliteSession(requests.Session):
    request_timeout = TIMEOUT
    selection_start_at: float | None = None

    def __init__(self) -> None:
        super().__init__()
        # 线路随会话固定，重定向和并发志愿使用同一路径，不依赖线程池传播 ContextVar。
        self._direct = _direct_selection.get()
        self.node_proxy = "" if self._direct else config.SCHOOL_NODE_PROXY
        if self._direct or self.node_proxy:
            self.trust_env = False
        self.mount("https://", _PoliteAdapter(node_proxy=self.node_proxy, direct=self._direct))
        self.mount("http://", _PoliteAdapter(node_proxy=self.node_proxy, direct=self._direct))
        self.headers.update({
            "User-Agent": USER_AGENT,
            "Accept-Language": "zh-CN,zh;q=0.9",
        })

    def enable_selection_burst(self, can_submit: Callable[[], bool] | None = None) -> None:
        for scheme in ("https://", "http://"):
            adapter = self.adapters.get(scheme)
            if isinstance(adapter, _PoliteAdapter) and adapter.selection:
                # 开放时沿用准备阶段的连接池。
                adapter.can_submit = can_submit
            else:
                adapter = _PoliteAdapter(selection=True, can_submit=can_submit, node_proxy=self.node_proxy,
                                         direct=self._direct)
                self.mount(scheme, adapter)
            adapter.start_at = self.selection_start_at

    def selection_worker(self, can_submit: Callable[[], bool]) -> PoliteSession:
        """沿用已续期的登录态和 VPN 通道，线程之间不共享可变的 Cookie 和连接适配器。"""
        worker = copy(self)
        worker.cookies = self.cookies.copy()
        worker.headers = self.headers.copy()
        worker.proxies = self.proxies.copy()
        worker.node_proxy = self.node_proxy
        worker._direct = self._direct
        worker.adapters = {}
        worker.selection_start_at = self.selection_start_at
        worker.enable_selection_burst(can_submit)
        return worker

    def send(self, request, **kwargs):
        # Session.request() 总会传 timeout=None，setdefault 不顶用
        if kwargs.get("timeout") is None:
            kwargs["timeout"] = self.request_timeout
        interactive = _role.get() != "background"
        if not interactive and (interactive_waiting() or cooldown_remaining() > 0):
            raise UpstreamYield()
        if interactive and (wait := cooldown_remaining()) > INTERACTIVE_MAX_WAIT:
            raise UpstreamCooldown(math.ceil(wait))
        with _interactive_request() if interactive else nullcontext():
            return super().send(request, **kwargs)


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
