"""学校官方 EasyConnect 网页 VPN：用户登录、加密会话保管与教务请求转发。"""
from __future__ import annotations

import logging
import xml.etree.ElementTree as ET
from urllib.parse import urlsplit, urlunsplit

import requests
from cryptography.hazmat.primitives.asymmetric import padding, rsa
from requests.cookies import get_cookie_header

from . import crypto, db
from .polite import PoliteSession, dump_cookies, load_cookies

log = logging.getLogger("kebiao.webvpn")

VPN_HOST = "vpn.nufe.edu.cn"
VPN_BASE = f"https://{VPN_HOST}"
OFFICIAL_URL = f"{VPN_BASE}/portal"
ALLOWED_TARGET_HOSTS = frozenset({"jwxt.nufe.edu.cn", "authserver.nufe.edu.cn"})
MAX_XML_BYTES = 64 * 1024


class VpnError(Exception):
    def __init__(self, message: str, status: int = 400):
        super().__init__(message)
        self.status = status


class VpnSessionExpired(VpnError):
    def __init__(self):
        super().__init__("学校 VPN 登录态已失效或当前账号没有教务资源权限，请重新登录 VPN", 409)


def _xml(response: requests.Response) -> ET.Element:
    response.raise_for_status()
    if len(response.content) > MAX_XML_BYTES:
        raise VpnError("学校 VPN 返回内容异常，请稍后再试", 502)
    try:
        return ET.fromstring(response.content)
    except ET.ParseError:
        raise VpnError("学校 VPN 返回了无法识别的内容，请稍后再试", 502) from None


def _twfid(session: requests.Session) -> str:
    for cookie in session.cookies:
        if cookie.name == "TWFID" and cookie.domain.lstrip(".") == VPN_HOST:
            return cookie.value
    return ""


def _set_twfid(session: requests.Session, value: str) -> None:
    if not value or len(value) > 256 or any(ord(c) < 33 or ord(c) > 126 for c in value):
        raise VpnError("学校 VPN 会话格式异常，请重新登录", 502)
    for cookie in list(session.cookies):
        if cookie.name == "TWFID" and cookie.domain.lstrip(".") == VPN_HOST:
            session.cookies.clear(cookie.domain, cookie.path, cookie.name)
    session.cookies.set("TWFID", value, domain=VPN_HOST, path="/", secure=True)


def _vpn_cookies(session: requests.Session) -> list[dict]:
    return [c for c in dump_cookies(session) if c["domain"].lstrip(".") == VPN_HOST]


def _stored_cookies(uid: int) -> list[dict]:
    row = db.connect().execute("SELECT enc_webvpn_cookies FROM users WHERE id=?", (uid,)).fetchone()
    if not row or not row["enc_webvpn_cookies"]:
        return []
    try:
        value = crypto.decrypt_json(row["enc_webvpn_cookies"], "webvpn_cookies", uid)
    except crypto.CryptoError:
        log.warning("user %s: webvpn cookies cannot be decrypted", uid)
        return []
    return value if isinstance(value, list) else []


def snapshot(uid: int) -> dict:
    row = db.connect().execute(
        "SELECT student_id, webvpn_enabled, enc_webvpn_cookies, webvpn_updated_at FROM users WHERE id=?", (uid,)
    ).fetchone()
    if not row:
        return {"enabled": False, "logged_in": False, "updated_at": None, "official_url": OFFICIAL_URL}
    logged_in = bool(row["enc_webvpn_cookies"] and _stored_cookies(uid))
    return {
        "enabled": bool(row["webvpn_enabled"] and logged_in),
        "logged_in": logged_in,
        "student_id": row["student_id"],
        "updated_at": row["webvpn_updated_at"],
        "official_url": OFFICIAL_URL,
    }


def login(uid: int, username: str, password: str) -> dict:
    row = db.connect().execute("SELECT student_id FROM users WHERE id=?", (uid,)).fetchone()
    if not row:
        raise VpnError("本站会话已失效，请重新登录", 401)
    if username != row["student_id"]:
        raise VpnError("VPN 账号必须与当前登录本站的学号一致")
    session = PoliteSession()
    session.headers["User-Agent"] = "EasyConnect_windows"
    try:
        auth = _xml(session.get(f"{VPN_BASE}/por/login_auth.csp", params={"apiversion": "1"}))
        twfid = auth.findtext("TwfID") or _twfid(session)
        _set_twfid(session, twfid)
        modulus_hex = auth.findtext("RSA_ENCRYPT_KEY") or ""
        csrf = auth.findtext("CSRF_RAND_CODE") or ""
        if not modulus_hex or not csrf:
            raise VpnError("学校 VPN 登录参数不完整，请稍后再试", 502)
        try:
            modulus = int(modulus_hex, 16)
            exponent = int(auth.findtext("RSA_ENCRYPT_EXP") or "65537")
            public_key = rsa.RSAPublicNumbers(exponent, modulus).public_key()
        except (ValueError, TypeError):
            raise VpnError("学校 VPN 加密参数异常，请稍后再试", 502) from None
        encrypted = public_key.encrypt(f"{password}_{csrf}".encode(), padding.PKCS1v15()).hex()
        if auth.findtext("RndImg") == "1":
            raise VpnError("学校 VPN 要求图形验证码，请前往学校官方 VPN 页面完成登录后重试")
        result = _xml(session.post(
            f"{VPN_BASE}/por/login_psw.csp",
            params={"anti_replay": "1", "encrypt": "1", "type": "cs"},
            data={
                "svpn_rand_code": "",
                "mitm": "",
                "svpn_req_randcode": csrf,
                "svpn_name": username,
                "svpn_password": encrypted,
            },
        ))
        next_service = result.findtext("NextService") or ""
        next_auth = result.findtext("NextAuth") or ""
        if next_service == "auth/sms" or next_auth == "2":
            raise VpnError("学校 VPN 要求短信验证，请前往学校官方 VPN 页面完成登录后重试")
        if next_service == "auth/token" or next_auth == "7":
            raise VpnError("学校 VPN 要求动态口令，请前往学校官方 VPN 页面完成登录后重试")
        if result.findtext("Result") != "1":
            message = (result.findtext("Message") or result.findtext("ErrorMsg")
                       or result.findtext("pwpErrorMessage") or "学校 VPN 拒绝了登录")
            raise VpnError(message)
        new_twfid = result.findtext("TwfID")
        if new_twfid:
            _set_twfid(session, new_twfid)
        online = _xml(session.get(f"{VPN_BASE}/por/timequery.csp", params={"apiversion": "1"}))
        try:
            remaining = int((online.findtext("data") or "-1").strip())
        except ValueError:
            remaining = -1
        if remaining <= 0:
            raise VpnError("学校 VPN 未确认登录状态，请稍后重试", 502)
        cookies = _vpn_cookies(session)
        if not any(c["name"] == "TWFID" for c in cookies):
            raise VpnError("学校 VPN 未返回可用会话，请重新登录", 502)
    finally:
        password = ""
    now = db.now()
    with db.tx() as c:
        changed = c.execute(
            "UPDATE users SET enc_webvpn_cookies=?, webvpn_enabled=1, webvpn_updated_at=? WHERE id=?",
            (crypto.encrypt_json(cookies, "webvpn_cookies", uid), now, uid),
        ).rowcount
    if not changed:
        raise VpnError("本站会话已失效，请重新登录", 401)
    log.info("user %s: school webvpn login succeeded", uid)
    return snapshot(uid)


def set_enabled(uid: int, enabled: bool) -> dict:
    if enabled and not _stored_cookies(uid):
        raise VpnError("请先登录学校 VPN", 409)
    with db.tx() as c:
        c.execute("UPDATE users SET webvpn_enabled=? WHERE id=?", (1 if enabled else 0, uid))
    return snapshot(uid)


def disconnect(uid: int) -> None:
    session = PoliteSession()
    load_cookies(session, _stored_cookies(uid))
    try:
        if _twfid(session):
            session.post(f"{VPN_BASE}/por/logout.csp")
    except requests.RequestException as e:
        log.info("user %s: webvpn logout could not reach school: %s", uid, type(e).__name__)
    finally:
        with db.tx() as c:
            c.execute(
                "UPDATE users SET enc_webvpn_cookies=NULL, webvpn_enabled=0, webvpn_updated_at=NULL WHERE id=?",
                (uid,),
            )


def enabled_session(uid: int, school_cookies: list[dict]) -> PoliteSession | None:
    row = db.connect().execute("SELECT webvpn_enabled FROM users WHERE id=?", (uid,)).fetchone()
    if not row or not row["webvpn_enabled"]:
        return None
    vpn_cookies = _stored_cookies(uid)
    if not vpn_cookies:
        raise VpnError("请先登录学校 VPN，再使用内网选课通道", 409)
    session = WebVpnSession()
    load_cookies(session, school_cookies)
    load_cookies(session, vpn_cookies)
    return session


def save_session(uid: int, session: requests.Session) -> None:
    if not isinstance(session, WebVpnSession):
        return
    with db.tx() as c:
        c.execute(
            "UPDATE users SET enc_webvpn_cookies=?, webvpn_updated_at=? WHERE id=?",
            (crypto.encrypt_json(_vpn_cookies(session), "webvpn_cookies", uid), db.now(), uid),
        )


def proxy_url(url: str) -> str:
    parts = urlsplit(url)
    if parts.scheme != "https" or parts.hostname not in ALLOWED_TARGET_HOSTS:
        raise VpnError("VPN 通道只允许访问学校教务与统一身份认证服务", 502)
    target = parts.netloc + parts.path
    return urlunsplit(("https", VPN_HOST, f"/web/1/https/0/{target}", parts.query, parts.fragment))


def _cookie_header(jar, request: requests.PreparedRequest) -> str:
    clean = request.copy()
    clean.headers.pop("Cookie", None)
    return get_cookie_header(jar, clean) or ""


class WebVpnSession(PoliteSession):
    """把学校 URL 映射到官方 WebVPN，并分别计算原站与 VPN 网关的 Cookie。"""

    def send(self, request: requests.PreparedRequest, **kwargs):  # type: ignore[override]
        parts = urlsplit(request.url or "")
        if parts.hostname not in ALLOWED_TARGET_HOSTS:
            return super().send(request, **kwargs)
        original_url = request.url
        school_cookie = _cookie_header(self.cookies, request)
        forwarded = request.copy()
        forwarded.url = proxy_url(original_url)
        forwarded.headers.pop("Host", None)
        vpn_cookie = _cookie_header(self.cookies, forwarded)
        forwarded.headers["Cookie"] = "; ".join(x for x in (school_cookie, vpn_cookie) if x)
        response = super().send(forwarded, **kwargs)
        responses = [*response.history, response]
        expired = False
        for item in responses:
            actual = urlsplit(item.url)
            item.webvpn_original_url = getattr(item, "webvpn_original_url", original_url)
            item.url = item.webvpn_original_url
            if actual.hostname != VPN_HOST:
                continue
            login_page = actual.path.startswith(("/portal", "/por/login"))
            denied_page = (item.status_code in (401, 403)
                           and "text/html" in item.headers.get("Content-Type", "").lower())
            expired = expired or login_page or denied_page
        if expired:
            if response.raw is not None:
                response.close()
            raise VpnSessionExpired()
        return response
