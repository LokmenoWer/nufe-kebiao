"""学校官方 EasyConnect 网页 VPN：用户登录、加密会话保管与教务请求转发。"""
from __future__ import annotations

import logging
import re
import secrets
import threading
import time
import xml.etree.ElementTree as ET
from dataclasses import dataclass, field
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
PENDING_TTL = 300
MAX_PENDING = 100
MAX_SMS_SENDS = 3
SMS_COOLDOWN = 60
MAX_SMS_ATTEMPTS = 5
_PHONE = re.compile(r"1\d{2}\*{4}\d{4}")


@dataclass
class PendingVpnLogin:
    flow_id: str
    uid: int
    session: PoliteSession
    twfid: str
    expires_at: float
    phone: str = ""
    sms_sends: int = 0
    last_sms_at: float = 0.0
    attempts: int = 0
    lock: threading.Lock = field(default_factory=threading.Lock)


_pending: dict[str, PendingVpnLogin] = globals().get("_pending") if "_pending" in globals() else {}
_pending_lock: threading.RLock = globals().get("_pending_lock") or threading.RLock()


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


def _text(response: requests.Response) -> str:
    response.raise_for_status()
    if len(response.content) > MAX_XML_BYTES:
        raise VpnError("学校 VPN 返回内容异常，请稍后再试", 502)
    return response.text


def _purge_pending() -> None:
    now = db.now()
    with _pending_lock:
        for key in [key for key, value in _pending.items() if value.expires_at < now]:
            _pending.pop(key, None)


def _track_pending(uid: int, session: PoliteSession, twfid: str, phone: str = "") -> PendingVpnLogin:
    _purge_pending()
    pending = PendingVpnLogin(
        flow_id=secrets.token_urlsafe(24), uid=uid, session=session, twfid=twfid,
        expires_at=db.now() + PENDING_TTL, phone=phone,
    )
    with _pending_lock:
        mine = [key for key, value in _pending.items() if value.uid == uid]
        for key in mine:
            _pending.pop(key, None)
        while len(_pending) >= MAX_PENDING:
            _pending.pop(next(iter(_pending)))
        _pending[pending.flow_id] = pending
    return pending


def _get_pending(uid: int, flow_id: str) -> PendingVpnLogin:
    _purge_pending()
    pending = _pending.get(flow_id or "")
    if not pending or pending.uid != uid:
        raise VpnError("VPN 短信验证流程已过期，请重新登录 VPN", 400)
    return pending


def _drop_pending(flow_id: str) -> None:
    with _pending_lock:
        _pending.pop(flow_id, None)


def _drop_user_pending(uid: int) -> None:
    with _pending_lock:
        for key in [key for key, value in _pending.items() if value.uid == uid]:
            _pending.pop(key, None)


def _request_sms(pending: PendingVpnLogin) -> int:
    text = _text(pending.session.post(f"{VPN_BASE}/por/login_sms.csp", params={"apiversion": "1"}))
    if not any(marker in text for marker in ("验证码已发送", "请输入验证码", "<USER_PHONE>")):
        raise VpnError("学校没有发送 VPN 短信验证码，请稍后再试", 502)
    phone = _PHONE.search(text)
    if phone:
        pending.phone = phone.group(0)
    pending.sms_sends += 1
    pending.last_sms_at = time.time()
    return SMS_COOLDOWN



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


def _save_login_session(uid: int, session: PoliteSession) -> dict:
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
    with db.tx() as c:
        changed = c.execute(
            "UPDATE users SET enc_webvpn_cookies=?, webvpn_enabled=1, webvpn_updated_at=? WHERE id=?",
            (crypto.encrypt_json(cookies, "webvpn_cookies", uid), db.now(), uid),
        ).rowcount
    if not changed:
        raise VpnError("本站会话已失效，请重新登录", 401)
    log.info("user %s: school webvpn login succeeded", uid)
    return snapshot(uid)


def login(uid: int, username: str, password: str) -> dict:
    row = db.connect().execute("SELECT student_id FROM users WHERE id=?", (uid,)).fetchone()
    if not row:
        raise VpnError("本站会话已失效，请重新登录", 401)
    if username != row["student_id"]:
        raise VpnError("VPN 账号必须与当前登录本站的学号一致")
    _drop_user_pending(uid)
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
        new_twfid = result.findtext("TwfID")
        if new_twfid:
            _set_twfid(session, new_twfid)
        if next_service == "auth/sms" or next_auth == "2":
            pending = _track_pending(uid, session, _twfid(session))
            with pending.lock:
                try:
                    retry_after = _request_sms(pending)
                except VpnError as error:
                    return {"need": "sms", "flow_id": pending.flow_id, "phone": pending.phone,
                            "retry_after": SMS_COOLDOWN, "error": str(error)}
            return {"need": "sms", "flow_id": pending.flow_id, "phone": pending.phone,
                    "retry_after": retry_after, "error": None}
        if next_service == "auth/token" or next_auth == "7":
            raise VpnError("学校 VPN 要求动态口令，请前往学校官方 VPN 页面完成登录后重试")
        if result.findtext("Result") != "1":
            message = (result.findtext("Message") or result.findtext("ErrorMsg")
                       or result.findtext("pwpErrorMessage") or "学校 VPN 拒绝了登录")
            raise VpnError(message)
    finally:
        password = ""
    return _save_login_session(uid, session)


def send_sms(uid: int, flow_id: str) -> dict:
    pending = _get_pending(uid, flow_id)
    with pending.lock:
        if pending.sms_sends >= MAX_SMS_SENDS:
            raise VpnError("VPN 短信发送次数过多，请重新登录 VPN")
        wait = int(pending.last_sms_at + SMS_COOLDOWN - time.time())
        if wait > 0 and pending.last_sms_at:
            raise VpnError(f"请 {wait} 秒后再重新发送", 429)
        retry_after = _request_sms(pending)
    return {"message": "VPN 短信验证码已发送", "retry_after": retry_after}


def verify_sms(uid: int, flow_id: str, code: str) -> dict:
    pending = _get_pending(uid, flow_id)
    with pending.lock:
        pending.attempts += 1
        if pending.attempts > MAX_SMS_ATTEMPTS:
            _drop_pending(flow_id)
            raise VpnError("VPN 短信验证失败次数过多，请重新登录 VPN")
        text = _text(pending.session.post(
            f"{VPN_BASE}/por/login_sms1.csp",
            params={"apiversion": "1"},
            data={"svpn_inputsms": code},
        ))
        if "Auth sms suc" not in text and "欢迎访问" not in text:
            raise VpnError("VPN 短信验证码错误或已过期，请重试")
        try:
            new_twfid = _xml_text_twfid(text)
        except (ET.ParseError, ValueError):
            new_twfid = ""
        if new_twfid:
            _set_twfid(pending.session, new_twfid)
    try:
        result = _save_login_session(uid, pending.session)
    finally:
        _drop_pending(flow_id)
    return result


def _xml_text_twfid(text: str) -> str:
    match = re.search(r"<TwfID>(.*?)</TwfID>", text, re.S)
    return match.group(1) if match else ""


def set_enabled(uid: int, enabled: bool) -> dict:
    if enabled and not _stored_cookies(uid):
        raise VpnError("请先登录学校 VPN", 409)
    with db.tx() as c:
        c.execute("UPDATE users SET webvpn_enabled=? WHERE id=?", (1 if enabled else 0, uid))
    return snapshot(uid)


def disconnect(uid: int) -> None:
    _drop_user_pending(uid)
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
