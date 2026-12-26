"""南财移动教务。以当前用户的统一认证会话换取短期访问凭据，绝不向浏览器下发。"""
from __future__ import annotations

import re
import threading
import time
from collections import OrderedDict
from collections.abc import Callable
from dataclasses import dataclass, field
from typing import Any, TypeVar
from urllib.parse import parse_qs, urlsplit

import requests

from .. import cas, jwxt, vpn
from ..polite import PoliteSession, load_cookies
from .cache import AcademicError

ORIGIN = "https://jwapp.nufe.edu.cn"
API = ORIGIN + "/eams-micro-server/api/v1"
DOOR = ORIGIN + "/eams-door/api/v1"
LOGIN = ORIGIN + "/eams-door/jwt/cas/login"
HOME = ORIGIN + "/uniapp/index.html"
# 与移动门户下发的 CAS service 完全相同。直接向 HTTPS 的统一认证发起请求。
SERVICE = LOGIN + "?redirect_uri=" + HOME
_TTL = 30 * 60
_MAX_SESSIONS = 1024
_lock = threading.Lock()
T = TypeVar("T")


@dataclass(eq=False)
class _Access:
    expires_at: float
    token: str | None = field(default=None, repr=False)
    gate: threading.Lock = field(default_factory=threading.Lock, repr=False)


_tokens: OrderedDict[tuple[int, str], _Access] = OrderedDict()


def _purge() -> None:
    now = time.monotonic()
    while _tokens and next(iter(_tokens.values())).expires_at <= now:
        _tokens.popitem(last=False)


def purge_expired() -> None:
    with _lock:
        _purge()


def forget(uid: int, csrf: str | None = None) -> None:
    with _lock:
        for key in list(_tokens):
            if key[0] == uid and (csrf is None or key[1] == csrf):
                del _tokens[key]


def _expired() -> AcademicError:
    # 401 会让网页退出本站。仅学校统一认证失效时，应保留用户当前页面。
    return AcademicError("学校统一认证已过期，请重新登录南财课表后再试", 428)


def _redirect(response: requests.Response, expected: str) -> dict[str, str]:
    if not response.is_redirect:
        if response.status_code in (200, 401, 403):
            raise _expired()
        raise AcademicError("学校统一认证暂时不可用，请稍后重试")
    target = urlsplit(response.headers["Location"])
    if target._replace(query="").geturl() != expected:
        raise _expired()
    pairs = parse_qs(target.query, keep_blank_values=True, strict_parsing=True, max_num_fields=4)
    if any(len(values) != 1 for values in pairs.values()):
        raise _expired()
    return {key: values[0] for key, values in pairs.items()}


def _transport(uid: int) -> PoliteSession:
    """沿用账号选定的学校线路，每一跳重新按目标域设置认证信息。"""
    try:
        session = vpn.open_session(uid)
    except vpn.VpnError as exc:
        raise AcademicError(str(exc), exc.status) from None
    if session is None:
        return PoliteSession()
    # VPN 会话默认已装载教务 Cookie。这里只复用它的隧道配置。
    session.cookies.clear()
    session.trust_env = False
    return session


def exchange(uid: int, cookies: list[dict]) -> str:
    """仅请求两个固定网址。统一认证 Cookie、一次性票据和业务请求分别使用不同会话。"""
    try:
        with _transport(uid) as auth:
            load_cookies(auth, [
                c for c in cookies if isinstance(c, dict) and c.get("domain") in (cas.AUTH_HOST, "." + cas.AUTH_HOST)
            ])
            if not any(c.name == "CASTGC" and c.value and not c.is_expired() for c in auth.cookies):
                raise _expired()
            with auth.get(cas.AUTH_BASE + "/login", params={"service": SERVICE}, allow_redirects=False, timeout=15, stream=True) as response:
                callback = _redirect(response, LOGIN)
        if set(callback) != {"ticket", "redirect_uri"} or callback["redirect_uri"] != HOME or not callback["ticket"]:
            raise _expired()
        with _transport(uid) as portal, portal.get(LOGIN, params=callback, allow_redirects=False, timeout=15, stream=True) as response:
            landing = _redirect(response, HOME)
        token = landing.get("idToken", "")
        if set(landing) - {"idToken", "state"} or not re.fullmatch(r"[!-~]{1,8192}", token):
            raise _expired()
        return token
    except (requests.RequestException, ValueError, OverflowError):
        raise AcademicError("移动教务免密登录失败，请稍后重试") from None


def _request(uid: int, url: str, *, token: str, params: dict) -> Any:
    headers = {
        "Accept": "application/json", "Content-Type": "application/json;charset=UTF-8",
        "Authorization": token, "userToken": token, "X-Id-Token": token,
    }
    # 门户待办与微应用的认证头、响应封装不同。两类请求均只发往校方固定域名。
    portal = url == DOOR + "/todo/getTodos"
    if portal:
        headers = {
            "Accept": "application/json", "Content-Type": "application/x-www-form-urlencoded",
            "X-Id-Token": token, "X-FORWARD-ID-TOKEN": token, "Authorization": "JWTToken  " + token,
            "X-Device-Info": "Web", "X-Terminal-Info": "",
        }
    try:
        with _transport(uid) as session, session.get(
            url, headers=headers, params=params, allow_redirects=False, stream=True, timeout=15,
        ) as response:
            if response.is_redirect or response.status_code == 401:
                raise _expired()
            if response.status_code == 403:
                raise AcademicError("移动教务未向当前账号开放此服务", 403)
            if response.status_code != 200:
                raise AcademicError("移动教务暂时不可用，请稍后重试")
            body = jwxt.parse_print_data(jwxt._read_capped(response, jwxt.PRINT_DATA_MAX_BYTES))
    except (requests.RequestException, ValueError, OverflowError, RecursionError):
        raise AcademicError("移动教务请求失败，请稍后重试") from None
    result = str(body.get("result", body.get("code", 0)))
    if result == "401":
        raise _expired()
    if result not in ("0", "200") or body.get("success") is False:
        raise AcademicError("移动教务没有返回可用数据，请确认此服务已开放")
    data = body.get("data")
    if portal:
        # 不同门户版本会将待办字段平铺或包在 data 中。
        if isinstance(body.get("todos"), list):
            return body["todos"]
        if isinstance(data, dict):
            data = data.get("todos")
    if data is None:
        raise AcademicError("移动教务没有返回可用数据，请确认此服务已开放")
    return data


def _reserve(key: tuple[int, str]) -> _Access:
    with _lock:
        _purge()
        entry = _tokens.get(key)
        if entry is None:
            entry = _Access(time.monotonic() + _TTL)
            _tokens[key] = entry
            if len(_tokens) > _MAX_SESSIONS:
                _tokens.popitem(last=False)
        return entry


def fetch(uid: int, csrf: str, operation: Callable[[Callable[..., Any]], T]) -> T:
    """把一次只读操作绑定到同一凭据。旧凭据失效时重做整个操作，包括选课校验。"""
    from .. import service  # noqa: PLC0415 - service 定期清除本模块的过期凭据

    key = (uid, csrf)
    entry = _reserve(key)

    def check_active() -> None:
        with _lock:
            if _tokens.get(key) is not entry or entry.expires_at <= time.monotonic():
                raise _expired()

    def read(path: str, *, door: bool = False, **params: Any) -> Any:
        check_active()
        if entry.token is None:
            entry.token = exchange(uid, service._stored_cookies(uid))
            check_active()
        try:
            return _request(uid, (DOOR if door else API) + path, token=entry.token, params=params)
        except AcademicError as exc:
            if exc.status == 428:
                entry.token = None
            raise

    # 仅串行化同一登录会话的请求。网络等待不阻塞其他用户，退出也可立即移除凭据。
    with entry.gate:
        try:
            check_active()
            cached = entry.token is not None
            try:
                result = operation(read)
            except AcademicError as exc:
                if exc.status != 428 or not cached or entry.token is not None:
                    raise
                check_active()
                result = operation(read)
            check_active()
            return result
        finally:
            if entry.token is None:
                with _lock:
                    if _tokens.get(key) is entry:
                        del _tokens[key]


def get(uid: int, csrf: str, path: str, *, door: bool = False, **params: Any) -> Any:
    return fetch(uid, csrf, lambda read: read(path, door=door, **params))
