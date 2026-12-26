"""业务核心：代登录、抓取、凭据保管、刷新状态机。

凭据策略：
- 默认 cookie 模式：只保存（加密的）CAS TGC + 教务会话 cookie，不保存密码。
  TGC 过期后无法后台续期，标记 needs_rebind，请用户重新登录一次。
- password 模式（用户明确勾选同意后）：额外保存加密的教务密码，登录态过期时自动重登。
  即便如此，刷新也总是先尝试 cookie，只有 cookie 失效才解密密码。
"""
from __future__ import annotations

import contextlib
import json
import logging
import math
import random
import secrets
import sqlite3
import threading
import time
from collections import defaultdict
from collections.abc import Iterator
from dataclasses import dataclass, field

from . import cas, crypto, db, jwxt, node_client, notify, refresh_policy, vpn
from .academic_ops import mobile as mobile_academic
from .config import (
    MANUAL_REFRESH_FRESH_SECONDS,
    MANUAL_REFRESH_MIN_GAP,
    PASSWORD_STORAGE_ENABLED,
    REFRESH_MAX_FAILS,
    SSO_KEEPALIVE_IDLE_DAYS,
    SSO_KEEPALIVE_MINUTES,
    semester_overrides,
)
from .core.state import preserve
from .polite import PoliteSession, RelayFailed, UpstreamCooldown, UpstreamYield, dump_cookies, load_cookies
from .services import calendar, diff, mobile_sync, refresh_queue, timetable_store, widget_tasks
from .services.refresh_queue import alert_classmates, refresh_outlook, request_refresh, signals_of
from .services.timetable_store import UserGone, decrypt_user_name, encrypt_user_name
from .services.widget_tasks import WidgetUploadRejected

# 路由、调度器及管理后台共用的服务入口。热重载时先加载各子模块再更新这些引用。
course_key = diff.course_key
slot_key = diff.slot_key
lesson_line = diff.lesson_line
timetable_diff = diff.timetable_diff

decrypt_timetable_data = timetable_store.decrypt_timetable_data
encrypt_timetable_data = timetable_store.encrypt_timetable_data
recent_changes = timetable_store.recent_changes
_json_list = timetable_store.json_list

push_widget_refresh = refresh_queue.push_widget_refresh
request_if_stale = refresh_queue.request_if_stale
still_due = refresh_queue.still_due
waiting_for_phone = refresh_queue.waiting_for_phone
widget_fetch_healthy = refresh_queue.widget_fetch_healthy
widget_poll_after = refresh_queue.widget_poll_after
widget_refresh_state = refresh_queue.widget_refresh_state

DevicePushRejected = mobile_sync.DevicePushRejected
APP_COOKIE_HOSTS = mobile_sync.APP_COOKIE_HOSTS
APP_COOKIE_MAX = mobile_sync.APP_COOKIE_MAX
DEVICE_PUSH_MAX_ACTIVITIES = mobile_sync.DEVICE_PUSH_MAX_ACTIVITIES
app_cookies = mobile_sync.app_cookies
_merge_phone_cookies = mobile_sync.merge_phone_cookies

WidgetTask = widget_tasks.WidgetTask
has_active_widget_task = widget_tasks.has_active_widget_task
set_widget_fetch = widget_tasks.set_widget_fetch
widget_fetch_task = widget_tasks.widget_fetch_task
_SIGNAL_COLS = refresh_queue.SIGNAL_COLS
_WIDGET_COLS = refresh_queue.WIDGET_COLS
WIDGET_TASK_TTL = widget_tasks.WIDGET_TASK_TTL
WIDGET_COURSE_HTML_MAX = widget_tasks.WIDGET_COURSE_HTML_MAX
WIDGET_HEALTHY_FOR = refresh_queue.WIDGET_HEALTHY_FOR
NEXT_CLASS_LOOKAHEAD_DAYS = calendar.NEXT_CLASS_LOOKAHEAD_DAYS
NEXT_CLASS_RECHECK = refresh_queue.NEXT_CLASS_RECHECK
CHANGE_KEEP = timetable_store.CHANGE_KEEP

log = logging.getLogger("kebiao.service")

_locks: defaultdict[int, threading.Lock] = preserve(globals(), "_locks", lambda: defaultdict(threading.Lock))


class NeedsRebind(Exception):
    pass


class Busy(Exception):
    pass


@contextlib.contextmanager
def _refresh_lock(uid: int, *, timeout: float = 0) -> Iterator[None]:
    """同步、手机写入和保活共用用户锁。持有锁后才读取需要更新的用户状态。"""
    lock = _locks[uid]
    if not lock.acquire(timeout=timeout):
        raise Busy()
    try:
        yield
    finally:
        lock.release()


class TooSoon(Exception):
    """手动刷新点得太密：还要等 retry_after 秒。"""

    def __init__(self, retry_after: int):
        super().__init__(retry_after)
        self.retry_after = retry_after


class UpstreamDown(Exception):
    """学校服务暂时不可用：按普通失败退避重试，而不是让用户重新登录。"""


class LoginRejected(Exception):
    """站点登录失败（给前端看的消息）。"""


# ---------- 登录 / 绑定 ----------
#
# 登录可能要求真人填写图形验证码或短信验证码，所以拆成多步：
# 未完成的登录流程（含 requests 会话，以及仅在用户选择保存时的密码）只放在内存里，5 分钟过期，不落库。

PENDING_TTL = 300
MAX_PENDING_FLOWS = 200
MAX_VERIFY_ATTEMPTS = 5
MAX_SMS_SENDS = 3
MAX_QR_REFRESHES = 10
MAX_CAPTCHA_IMAGES = 8
LOG_KEEP = 50


@dataclass
class PendingLogin:
    flow_id: str
    flow: cas.LoginFlow
    password_to_store: str | None
    expires_at: float
    lock: threading.Lock = field(default_factory=threading.Lock)
    verify_attempts: int = 0
    sms_sends: int = 0
    keep_login: bool = False       # 本站会话保持 180 天
    keep_creds: bool = False       # 扫码登录：不改动已保存的凭据设置
    qr_polls: int = 0
    qr_refreshes: int = 0
    captcha_fetches: int = 0


_pending: dict[str, PendingLogin] = preserve(globals(), "_pending", dict)
_pending_lock: threading.RLock = preserve(globals(), "_pending_lock", threading.RLock)
# 后台轮询完成登录后，下一次 HTTP poll 从这里取结果（flow_id → (到期时间, 返回值)）
_completed: dict[str, tuple[float, dict]] = preserve(globals(), "_completed", dict)
_ics_cache: dict[int, tuple[tuple, str, str]] = preserve(globals(), "_ics_cache", dict)


def _purge_pending() -> None:
    now = db.now()
    with _pending_lock:
        for k in [k for k, p in _pending.items() if p.expires_at < now]:
            _drop(_pending[k])
        for k in [k for k, (exp, _) in _completed.items() if exp < now]:
            _completed.pop(k, None)


def _track(p: PendingLogin) -> None:
    with _pending_lock:
        if len(_pending) >= MAX_PENDING_FLOWS and p.flow_id not in _pending:
            _purge_pending()
            while len(_pending) >= MAX_PENDING_FLOWS:
                oldest_id = min(_pending, key=lambda k: _pending[k].expires_at)
                _drop(_pending[oldest_id])
        _pending[p.flow_id] = p


def _drop(p: PendingLogin) -> None:
    with _pending_lock:
        if _pending.get(p.flow_id) is p:
            del _pending[p.flow_id]
        p.flow.wipe_password()
        p.password_to_store = None


def _get_pending(flow_id: str) -> PendingLogin:
    with _pending_lock:
        _purge_pending()
        p = _pending.get(flow_id or "")
    if not p:
        raise LoginRejected("登录流程已过期，请重新开始登录")
    return p


def login_start(student_id: str, password: str, remember_password: bool, keep_login: bool = False) -> dict:
    """返回 {"uid": ...}（完成）或 {"need": "captcha"|"mfa", "flow_id": ..., ...}（需要用户继续）。

    老账号始终复用本服务器已受信的设备指纹，换浏览器也不会被学校当成新设备而要求短信验证。
    同时跳过人机验证码预检并直接提交；学校退回验证码时再回退。
    """
    _purge_pending()
    device_id, known_account = _device_for_login(student_id)
    p = PendingLogin(
        flow_id=secrets.token_urlsafe(24),
        flow=cas.LoginFlow(PoliteSession(), student_id, password, device_id=device_id, skip_captcha_check=known_account),
        password_to_store=password if (remember_password and PASSWORD_STORAGE_ENABLED) else None,
        expires_at=db.now() + PENDING_TTL,
        keep_login=keep_login,
    )
    _track(p)
    with p.lock:

        def step():
            try:
                stage = p.flow.start()
            except cas.CaptchaError:
                stage = p.flow.stage  # 老账号直接提交后被学校退回验证码：同样先尝试自动识别
            if stage in ("captcha", "slider"):
                # 先试自动识别，失败则保留当前阶段给真人重做
                with contextlib.suppress(cas.CaptchaError):
                    stage = p.flow.auto_solve()
            return stage

        return _advance(p, step)


# 扫码登录：前端约每 2 秒轮询一次，单个流程最多轮询这么多次（≈二维码有效期），防止无限打学校接口
MAX_QR_POLLS = 120


def login_qr_start(keep_login: bool = False, hint_uid: int | None = None) -> dict:
    """生成学校的登录二维码。扫码前不知道是谁，学号在登录成功后从教务数据里取。

    hint_uid：这个浏览器上次登录的用户。复用他的设备 ID，学校就会认出是已信任的设备。
    """
    _purge_pending()
    p = PendingLogin(
        flow_id=secrets.token_urlsafe(24),
        flow=cas.LoginFlow(PoliteSession(), "", "", device_id=_device_id_for_uid(hint_uid)),
        password_to_store=None,
        expires_at=db.now() + PENDING_TTL,
        keep_login=keep_login,
        keep_creds=True,
    )
    _track(p)
    with p.lock:
        return _advance(p, p.flow.start_qr)


def login_qr_image(flow_id: str) -> tuple[bytes, str]:
    p = _get_pending(flow_id)
    with p.lock:
        if p.flow.stage != "qr":
            raise LoginRejected("当前不在扫码登录步骤")
        try:
            return p.flow.qr_image()
        except cas.CasError as e:
            raise LoginRejected(str(e)) from None


def login_qr_poll(flow_id: str) -> dict:
    """只读内存。学校的 getStatus 由调度线程在上游节流下轮询。"""
    # 与 _stash_completed 使用同一把锁，避免轮询正好撞上结果从待处理移入已完成。
    with _pending_lock:
        _purge_pending()
        done = _completed.pop(flow_id, None)
        if done:
            return done[1]
        p = _pending.get(flow_id)
        if not p:
            raise LoginRejected("登录流程已过期，请重新开始登录")
        if p.flow.stage not in _USER_STEPS:
            # 后台可能正在读课表，不等待流程锁，也不占用额外轮询次数。
            return {"need": "qr", "flow_id": p.flow_id, "error": None, "qr_status": "confirmed"}
        p.qr_polls += 1
        if p.qr_polls > MAX_QR_POLLS:
            p.flow.qr_status = "expired"
        return _need(p)


def login_qr_refresh(flow_id: str) -> dict:
    p = _get_pending(flow_id)
    with p.lock:
        if p.qr_refreshes >= MAX_QR_REFRESHES:
            raise LoginRejected("二维码刷新次数过多，请重新开始登录")
        p.qr_refreshes += 1
        with _pending_lock:
            p.qr_polls = 0
        # 不延长 5 分钟流程 TTL，避免一个 flow 无限占着上游
        return _advance(p, p.flow.refresh_qr)


def login_submit_captcha(flow_id: str, captcha: str) -> dict:
    p = _get_pending(flow_id)
    with p.lock:
        if p.flow.stage != "captcha":
            raise LoginRejected("当前不需要图形验证码")
        _count_attempt(p)
        return _advance(p, lambda: p.flow.submit(captcha))


def login_captcha_image(flow_id: str) -> tuple[bytes, str]:
    p = _get_pending(flow_id)
    with p.lock:
        if p.flow.stage != "captcha":
            raise LoginRejected("当前不需要图形验证码")
        if p.captcha_fetches >= MAX_CAPTCHA_IMAGES:
            raise LoginRejected("验证码刷新次数过多，请重新登录")
        p.captcha_fetches += 1
        try:
            return p.flow.captcha_image()
        except cas.CasError as e:
            raise LoginRejected(str(e)) from None


def login_slider_challenge(flow_id: str) -> dict:
    """换一张滑块拼图（失败后、或用户点“换一张”）。与图形验证码共用刷新次数上限。"""
    p = _get_pending(flow_id)
    with p.lock:
        if p.flow.stage != "slider":
            raise LoginRejected("当前不需要滑块验证")
        if p.captcha_fetches >= MAX_CAPTCHA_IMAGES:
            raise LoginRejected("验证码刷新次数过多，请重新登录")
        p.captcha_fetches += 1
        try:
            return p.flow.slider_challenge()
        except cas.CasError as e:
            raise LoginRejected(str(e)) from None


def login_submit_slider(flow_id: str, canvas_length: int, move_length, tracks: list[dict]) -> dict:
    p = _get_pending(flow_id)
    with p.lock:
        if p.flow.stage != "slider":
            raise LoginRejected("当前不需要滑块验证")
        _count_attempt(p)
        return _advance(p, lambda: p.flow.submit_slider(canvas_length, move_length, tracks))


def login_cancel(flow_id: str) -> None:
    """用户主动取消：立刻释放流程（含内存中的密码），并丢弃已完成但未被取走的结果。"""
    with _pending_lock:
        p = _pending.get(flow_id or "")
        if p:
            _drop(p)
        _completed.pop(flow_id or "", None)


def login_send_sms(flow_id: str) -> dict:
    p = _get_pending(flow_id)
    with p.lock:
        if p.sms_sends >= MAX_SMS_SENDS:
            raise LoginRejected("短信发送次数过多，请稍后重新登录")
        try:
            msg = p.flow.send_sms()
        except cas.CasError as e:
            raise LoginRejected(str(e)) from None
        p.sms_sends += 1
        retry_after = max(0, math.ceil(getattr(p.flow, "sms_ready_at", 0) - time.time()))
        return {"message": msg, "retry_after": retry_after}


def login_verify_sms(flow_id: str, code: str, trust_device: bool) -> dict:
    p = _get_pending(flow_id)
    with p.lock:
        if p.flow.stage != "mfa":
            raise LoginRejected("当前不需要二次认证")
        _count_attempt(p)
        return _advance(p, lambda: p.flow.verify_sms(code, trust_device))


def _count_attempt(p: PendingLogin) -> None:
    p.verify_attempts += 1
    if p.verify_attempts > MAX_VERIFY_ATTEMPTS:
        _drop(p)
        raise LoginRejected("验证失败次数过多，请重新登录")


def _need(p: PendingLogin, error: str | None = None) -> dict:
    # 阶段转换只返回状态。网络请求期间可能已被取消或淘汰，不应重新注册。
    out: dict[str, object] = {"need": p.flow.stage, "flow_id": p.flow_id, "error": error}
    if p.flow.stage == "mfa":
        out["phone"] = p.flow.reauth.get("phone", "")
        out["method"] = p.flow.reauth.get("method", "sms")
        out["can_trust"] = p.flow.can_trust_device
    if p.flow.stage == "qr":
        out["qr_status"] = p.flow.qr_status
    return out


# 需要真人参与的步骤：出错时保留流程，让用户在原地重试
_USER_STEPS = ("captcha", "slider", "mfa", "qr")


def _stash_completed(p: PendingLogin, result: dict) -> None:
    """与移出 _pending 放在同一把锁里，HTTP poll 不会看到“两边都没有”。"""
    with _pending_lock:
        if _pending.get(p.flow_id) is not p:
            return
        while len(_completed) >= MAX_PENDING_FLOWS and p.flow_id not in _completed:
            oldest_id = min(_completed, key=lambda k: _completed[k][0])
            _completed.pop(oldest_id, None)
        _completed[p.flow_id] = (db.now() + 60, result)
        _drop(p)


def _handle_advance_error(p: PendingLogin, exc: Exception) -> dict:
    if isinstance(exc, cas.MfaUnsupported):
        _drop(p)
        raise LoginRejected(str(exc)) from None
    if isinstance(exc, cas.CasError):
        if p.flow.stage in _USER_STEPS:
            return _need(p, str(exc))
        _drop(p)
        raise LoginRejected(f"统一身份认证登录失败：{exc}") from None
    if isinstance(exc, UpstreamCooldown):
        msg = f"学校服务器繁忙，请约 {exc.retry_after} 秒后再试"
        if p.flow.stage in _USER_STEPS:
            return _need(p, msg)
        _drop(p)
        raise LoginRejected(msg) from None
    _drop(p)
    raise exc


def _advance(p: PendingLogin, step, stash: bool = False) -> dict:
    try:
        stage = step()
    except Exception as exc:
        return _handle_advance_error(p, exc)
    if stage != "done":
        return _need(p)
    try:
        result = {"uid": _complete_login(p), "keep_login": p.keep_login}
    except Exception:
        _drop(p)
        raise
    if stash:
        _stash_completed(p, result)
    else:
        _drop(p)
    return result


def pump_qr_once() -> int:
    """对每个待扫码流程向上游查一次状态。由调度线程调用，受 PoliteSession 节流。"""
    _purge_pending()
    with _pending_lock:
        flows = [p for p in _pending.values() if p.flow.stage == "qr" and p.flow.qr_status != "expired"]
    n = 0
    for p in flows:
        if not p.lock.acquire(blocking=False):
            continue
        try:
            if p.flow.stage != "qr" or p.flow.qr_status == "expired":
                continue
            _advance(p, p.flow.poll_qr, stash=True)
            n += 1
        finally:
            p.lock.release()
    return n


def qr_waiting() -> bool:
    with _pending_lock:
        return any(p.flow.stage == "qr" and p.flow.qr_status != "expired" for p in _pending.values())


def _device_for_login(student_id: str) -> tuple[str, bool]:
    """老账号跨浏览器复用本服务器的受信设备指纹，避免重复短信二次认证。"""
    row = db.connect().execute(
        "SELECT id, enc_device_id FROM users WHERE student_id=?", (student_id,)).fetchone()
    if row:
        return _stored_device_id(row), True
    return cas.new_device_id(), False


def _device_id_for_uid(uid: int | None) -> str:
    if uid is None:
        return cas.new_device_id()
    row = db.connect().execute("SELECT id, enc_device_id FROM users WHERE id=?", (uid,)).fetchone()
    return _stored_device_id(row)


def _stored_device_id(row) -> str:
    if row and row["enc_device_id"]:
        try:
            return crypto.decrypt(row["enc_device_id"], "device", row["id"]).decode()
        except crypto.CryptoError:
            # 换过 APP_SECRET_KEY 或数据损坏：当作新设备，用户重新走一次二次认证即可
            log.warning("user %s: stored device id cannot be decrypted", row["id"])
    return cas.new_device_id()


def _fetch_login_timetable(p: PendingLogin) -> tuple[str, dict]:
    student_id, s = p.flow.username, p.flow.session
    try:
        data = jwxt.fetch_timetable(s, page_html=getattr(p.flow, "course_html", None))
    except jwxt.SessionExpired:
        raise LoginRejected("登录后访问教务系统失败，请稍后再试") from None
    except cas.CasError as e:
        raise LoginRejected(str(e)) from None
    except (ValueError, KeyError) as e:
        log.warning("login completed but timetable parse failed: %s", type(e).__name__)
        raise LoginRejected("登录成功，但教务系统返回的课表页面无法解析，请稍后再试") from None
    except Exception as e:
        log.warning("login completed but timetable fetch failed: %s", type(e).__name__)
        raise LoginRejected("登录成功，但读取课表失败，请稍后再试") from None
    code = str(data["student"].get("code") or "")
    if not student_id:
        if not code:
            raise LoginRejected("扫码登录成功，但未能从教务系统读取学号")
        student_id = code
    elif code and code != student_id:
        raise LoginRejected("教务系统返回的学号与输入不一致")
    p.flow.username = student_id
    return student_id, data


def _complete_login(p: PendingLogin) -> int:
    """CAS 验证通过即视为本人，首次登录自动建号。"""
    student_id, data = _fetch_login_timetable(p)
    s = p.flow.session
    with _pending_lock:
        if _pending.get(p.flow_id) is not p:
            raise LoginRejected("登录流程已取消")
        with db.tx() as c:
            row = c.execute("SELECT id FROM users WHERE student_id=?", (student_id,)).fetchone()
            uid = int(row["id"]) if row else int(c.execute(
                "INSERT INTO users(student_id, created_at) VALUES(?,?)", (student_id, db.now())).lastrowid or 0)
            c.execute("UPDATE users SET enc_device_id=? WHERE id=?",
                      (crypto.encrypt(p.flow.device_id.encode(), "device", uid), uid))
            if not p.keep_creds:
                if p.password_to_store and PASSWORD_STORAGE_ENABLED:
                    c.execute("UPDATE users SET cred_mode='password', enc_password=?, password_consent_at=? WHERE id=?",
                              (crypto.encrypt_password(p.password_to_store.encode(), uid, student_id), db.now(), uid))
                else:
                    c.execute("UPDATE users SET cred_mode='cookie', enc_password=NULL, password_consent_at=NULL WHERE id=?",
                              (uid,))
            _save_success(c, uid, dump_cookies(s), data, "login")
    return uid


# ---------- 安卓 App 托管（双层兜底） ----------

def _fetch_app_enroll_timetable(s: PoliteSession) -> dict:
    try:
        try:
            return jwxt.fetch_timetable(s)
        except jwxt.SessionExpired:
            if not cas.renew_with_tgc(s):
                raise LoginRejected("学校登录状态已失效，请在 App 内重新登录后再托管") from None
            return jwxt.fetch_timetable(s)
    except LoginRejected:
        raise
    except cas.CasError as e:
        raise LoginRejected(str(e)) from None
    except (ValueError, KeyError) as e:
        log.warning("app enroll: timetable parse failed: %s", type(e).__name__)
        raise LoginRejected("教务系统返回的课表无法解析，请稍后再试") from None
    except UpstreamCooldown as e:
        raise LoginRejected(f"学校服务器繁忙，请约 {e.retry_after} 秒后再试") from None
    except Exception as e:
        log.warning("app enroll: timetable fetch failed: %s", type(e).__name__)
        raise LoginRejected("暂时无法通过学校验证，请稍后再试") from None


def enroll_from_app(cookies: list[dict], keep_session: bool = True) -> int:
    """App 用自己在 WebView 里登录得到的学校会话来本站托管：本站拿它读一次课表，读得到学号就算本人。"""
    s = PoliteSession()
    load_cookies(s, cookies)
    data = _fetch_app_enroll_timetable(s)
    code = str(data["student"].get("code") or "")
    if not code:
        raise LoginRejected("未能从教务系统读取学号")
    with db.tx() as c:
        row = c.execute("SELECT id, enc_device_id, cred_mode FROM users WHERE student_id=?", (code,)).fetchone()
        uid = int(row["id"]) if row else int(c.execute(
            "INSERT INTO users(student_id, created_at) VALUES(?,?)", (code, db.now())).lastrowid or 0)
        if not row or not row["enc_device_id"]:
            c.execute("UPDATE users SET enc_device_id=? WHERE id=?",
                      (crypto.encrypt(cas.new_device_id().encode(), "device", uid), uid))
    with _refresh_lock(uid, timeout=30):
        existing = _stored_cookies(uid)
        with db.tx() as c:
            _save_success(c, uid, dump_cookies(s) if keep_session else existing, data, "login")
            if not keep_session and not existing:
                c.execute("""UPDATE users SET enc_cookies=NULL, cred_mode='device', enc_password=NULL
                             WHERE id=? AND cred_mode<>'password'""", (uid,))
    return uid


def _stored_cookies(uid: int) -> list[dict]:
    row = db.connect().execute("SELECT enc_cookies FROM users WHERE id=?", (uid,)).fetchone()
    return _decode_cookies(uid, row["enc_cookies"]) if row else []


def _decode_cookies(uid: int, encrypted: bytes | None) -> list[dict]:
    if not encrypted:
        return []
    try:
        cookies = crypto.decrypt_json(encrypted, "cookies", uid)
    except crypto.CryptoError:
        return []
    return cookies if isinstance(cookies, list) else []


def accept_device_push(uid: int, body: dict, now: float | None = None) -> dict:
    """接收已绑定手机的课表。等待刷新锁后再检查时间，避免旧推送覆盖最新结果。"""
    push = mobile_sync.parse_device_timetable(body, db.now() if now is None else now)
    try:
        with _refresh_lock(uid, timeout=10), db.tx() as c:
            user = c.execute(
                """SELECT student_id, last_success_at, semesters_json, current_semester_id, enc_cookies
                   FROM users WHERE id=?""", (uid,),
            ).fetchone()
            if not user:
                raise UserGone(uid)
            data = push.for_user(user)
            if data is None:
                return {"ok": True, "stored": False, "message": "本站已有更新的课表"}
            cookies = _decode_cookies(uid, user["enc_cookies"])
            changes = _save_success(c, uid, cookies, data, "device", source_updated_at=push.updated_at)
            if not cookies:
                c.execute("UPDATE users SET enc_cookies=NULL WHERE id=?", (uid,))
    except Busy:
        return {"ok": False, "stored": False, "message": "服务器正在刷新，稍后再推"}
    _after_change(uid, "device", changes)
    return {"ok": True, "stored": True}


def forget_session_from_app(uid: int) -> None:
    """App 里关掉“服务器托管”但仍当数据源：删掉本站存的学校登录态，设备保留。网站上存的密码不动。"""
    with node_client.revoke(uid) as c:
        c.execute("UPDATE users SET enc_cookies=NULL, cred_mode='device' WHERE id=? AND cred_mode<>'password'", (uid,))
        c.execute("UPDATE users SET enc_cookies=NULL WHERE id=? AND cred_mode='password'", (uid,))


def leave_from_app(uid: int, device_id: str) -> None:
    """App 里取消托管：撤掉这台设备，删掉本站存的学校登录态（网站上另存的密码不动，需在网站设置里删）。"""
    with node_client.revoke(uid) as c:
        c.execute("DELETE FROM mobile_devices WHERE id=? AND user_id=?", (device_id, uid))
        c.execute("""UPDATE users SET enc_cookies=NULL, status='needs_rebind',
                     last_error='已在安卓 App 中取消托管，本站不再自动刷新' WHERE id=? AND cred_mode<>'password'""", (uid,))
        c.execute("UPDATE users SET enc_cookies=NULL WHERE id=? AND cred_mode='password'", (uid,))


def app_timetable(uid: int) -> dict:
    """给托管的 App：本站这份课表的原始结构（和 App 本机解析器同一套字段）与刷新状态。"""
    row = db.connect().execute("SELECT status, last_error, last_success_at FROM users WHERE id=?", (uid,)).fetchone()
    view = timetable_view(uid, None) or {}
    return {
        "status": row["status"] if row else "deleted",
        "last_error": row["last_error"] if row else None,
        "last_success_at": row["last_success_at"] if row else None,
        "semester_id": view.get("semester_id"),
        "semester_name": view.get("semester_name"),
        "week1_monday": view.get("week1_monday"),
        "fetched_at": view.get("fetched_at"),
        "student": {k: (view.get("student") or {}).get(k) for k in ("name", "code")},
        "activities": view.get("activities") or [],
    }


def forget_password(uid: int) -> None:
    with db.tx() as c:
        # 先覆盖再置空，降低 SQLite 页里留下旧密文的可能
        c.execute("UPDATE users SET enc_password=? WHERE id=?", (secrets.token_bytes(64), uid))
        c.execute("UPDATE users SET cred_mode='cookie', enc_password=NULL, password_consent_at=NULL WHERE id=?", (uid,))


def delete_user(uid: int) -> None:
    row = db.connect().execute(
        "SELECT student_id, enc_device_id FROM users WHERE id=?", (uid,)).fetchone()
    student_id = row["student_id"] if row else None
    device_id = None
    if row and row["enc_device_id"]:
        try:
            device_id = crypto.decrypt(row["enc_device_id"], "device", uid).decode()
        except crypto.CryptoError:
            device_id = None
    with _pending_lock:
        with node_client.revoke(uid) as c:
            c.execute("DELETE FROM users WHERE id=?", (uid,))  # 级联删除会话/课表/日志
            if student_id:
                c.execute("DELETE FROM users WHERE student_id=?", (student_id,))
        _ics_cache.pop(uid, None)
        for p in list(_pending.values()):
            same_user = bool(student_id) and p.flow.username == student_id
            same_device = bool(device_id) and p.flow.device_id == device_id
            if same_user or same_device:
                _drop(p)
        # 已完成、但浏览器还没来取结果的扫码登录：不能让它给已删除的账号建会话
        for fid, (_exp, result) in list(_completed.items()):
            if result.get("uid") == uid:
                _completed.pop(fid, None)


# ---------- 刷新 ----------

def refresh_user(uid: int, trigger: str, semester_id: int | None = None,
                 session: PoliteSession | None = None) -> dict:
    """同一用户同一时刻只允许一个刷新在跑。

    手动刷新另有两道闸，避免连点把全站的上游额度都占掉：
    - 该学期课表刚抓过（MANUAL_REFRESH_FRESH_SECONDS 内）且状态正常：直接返回已存的，不碰学校；
    - 否则距上次尝试（无论成败）不足 MANUAL_REFRESH_MIN_GAP 秒：抛 TooSoon。
    """
    with _refresh_lock(uid):
        if trigger == "manual":
            cached = _manual_refresh_gate(uid, semester_id)
            if cached:
                return cached
        return _refresh_locked(uid, trigger, semester_id, session)


def _manual_refresh_gate(uid: int, semester_id: int | None) -> dict | None:
    conn = db.connect()
    user = conn.execute(
        "SELECT status, last_refresh_at, current_semester_id FROM users WHERE id=?", (uid,)).fetchone()
    if not user:
        raise KeyError(uid)
    now = db.now()
    # 先看新鲜度：刚登录 / 刚刷新完再点，给“已是最新”比报“太频繁”友好
    sid = semester_id or user["current_semester_id"]
    if user["status"] == "ok" and sid is not None:
        row = conn.execute("SELECT fetched_at FROM timetables WHERE user_id=? AND semester_id=?",
                           (uid, sid)).fetchone()
        if row and now - row["fetched_at"] < MANUAL_REFRESH_FRESH_SECONDS:
            return {"ok": True, "cached": True, "message": "课表刚刚同步过，已是最新"}
    since = now - (user["last_refresh_at"] or 0)
    if since < MANUAL_REFRESH_MIN_GAP:
        raise TooSoon(math.ceil(MANUAL_REFRESH_MIN_GAP - since))
    return None


def _renew_with_tgc(s: PoliteSession, uid: int) -> bool:
    try:
        renewed = cas.renew_with_tgc(s)
    except cas.CasError as e:
        # 认证中心或教务一时出错：别把用户打成“需要重新登录”，按普通失败退避
        log.warning("user %s: SSO renewal failed: %s", uid, type(e).__name__)
        raise UpstreamDown() from None
    if renewed:
        log.info("user %s: jwxt session renewed via CASTGC", uid)
        with db.tx() as c:
            c.execute("UPDATE users SET sso_touched_at=? WHERE id=?", (db.now(), uid))
    return renewed


def _relogin_with_password(s: PoliteSession, user, uid: int) -> None:
    if not PASSWORD_STORAGE_ENABLED or user["cred_mode"] != "password" or not user["enc_password"]:
        raise NeedsRebind("登录态已过期，请重新登录本站以续期")
    log.info("user %s: session expired, re-login with stored credential", uid)
    try:
        device = crypto.decrypt(user["enc_device_id"], "device", uid).decode() if user["enc_device_id"] else None
        password = crypto.decrypt_password(user["enc_password"], uid, user["student_id"]).decode()
    except crypto.CryptoError:
        log.warning("user %s: stored credential unusable", uid)
        raise NeedsRebind("保存的密码已无法解密（可能更换过服务器密钥），请重新登录本站") from None
    cas.login(s, user["student_id"], password, device)
    with db.tx() as c:
        c.execute("UPDATE users SET sso_touched_at=?, sso_lost_at=NULL WHERE id=?", (db.now(), uid))


def _prepare_refresh_session(user, uid: int, trigger: str, session: PoliteSession | None) -> PoliteSession | dict:
    if session is not None:
        s = session
    else:
        try:
            s = vpn.open_session(uid) or PoliteSession()
        except vpn.VpnError as e:
            return _save_failure(uid, trigger, "needs_rebind", str(e))
    if not vpn.vpn_session(s) and user["enc_cookies"]:
        try:
            load_cookies(s, crypto.decrypt_json(user["enc_cookies"], "cookies", uid))
        except (crypto.CryptoError, TypeError, KeyError) as e:
            log.warning("user %s: stored cookies unusable (%s)", uid, type(e).__name__)
            return _save_failure(uid, trigger, "needs_rebind",
                                 "保存的登录状态已无法读取（可能更换过服务器密钥），请重新登录本站")
    return s


def _fetch_with_renewal(s: PoliteSession, user, uid: int, semester_id: int | None) -> dict:
    try:
        return jwxt.fetch_timetable(s, semester_id)
    except jwxt.SessionExpired:
        if not _renew_with_tgc(s, uid):
            _relogin_with_password(s, user, uid)
        return jwxt.fetch_timetable(s, semester_id)


def _refresh_locked(uid: int, trigger: str, semester_id: int | None,
                    session: PoliteSession | None = None) -> dict:
    """session：调用方可以传入换了传输层的会话（App 协助刷新的中继，见 assist.py）。"""
    user = db.connect().execute("SELECT * FROM users WHERE id=?", (uid,)).fetchone()
    if not user:
        raise KeyError(uid)
    if user["cred_mode"] == "device" and not user["enc_cookies"]:
        return {"ok": False, "status": "device", "message": "课表由你的安卓手机提供，请在 App 内刷新"}
    prepared = _prepare_refresh_session(user, uid, trigger, session)
    if isinstance(prepared, dict):
        return prepared
    s = prepared
    try:
        data = _fetch_with_renewal(s, user, uid, semester_id)
    except cas.CaptchaRequired:
        return _save_failure(uid, trigger, "captcha",
                             "统一身份认证要求图形验证码，已暂停自动刷新。请退出后在本站重新登录（会让你填写验证码）")
    except cas.MfaRequired:
        return _save_failure(uid, trigger, "needs_rebind",
                             "统一身份认证要求手机短信二次认证，已暂停自动刷新。请退出后在本站重新登录完成短信验证")
    except cas.CasError as e:
        log.warning("user %s credential rejected: %s", uid, type(e).__name__)
        return _save_failure(uid, trigger, "needs_rebind", "保存的凭据无法登录，请重新登录本站")
    except NeedsRebind as e:
        return _save_failure(uid, trigger, "needs_rebind", str(e))
    except (UpstreamYield, RelayFailed):
        raise
    except UpstreamCooldown as e:
        return {"ok": False, "status": "cooldown", "retry_after": e.retry_after,
                "message": f"学校服务器繁忙，本站暂停访问中，请约 {e.retry_after} 秒后再试"}
    except Exception as e:
        log.warning("user %s refresh failed: %s", uid, type(e).__name__)
        return _save_failure(uid, trigger, "error", "刷新失败，请稍后再试")
    try:
        with db.tx() as c:
            changes = _save_success(c, uid, dump_cookies(s), data, trigger)
    except UserGone:
        return {"ok": False, "status": "deleted", "message": "账号已删除，请重新登录"}
    _after_change(uid, trigger, changes)
    return {"ok": True}


def _after_change(uid: int, trigger: str, changes: dict | None) -> None:
    if not changes:
        return
    if trigger in ("scheduled", "widget", "assist", "device"):  # 后台发现的变动才发邮件；手动刷新 / 登录时用户就在屏幕前
        _notify_safely(notify.timetable_changed, uid, changes["semester_name"], changes["added"], changes["removed"])
    try:
        n = alert_classmates(uid, changes["semester_id"], changes["old"], changes["new"])
        if n:
            log.info("user %s: timetable changed, asked %s classmates to refresh", uid, n)
    except Exception as e:
        log.warning("alert classmates failed for user %s: %s", uid, type(e).__name__)


def _notify_safely(fn, *args) -> None:
    """通知失败（解密、入队等）只记日志，绝不影响刷新本身。"""
    try:
        fn(*args)
    except Exception as e:
        log.warning("notify %s failed for user %s: %s", fn.__name__, args[0], type(e).__name__)


# ---------- 动态刷新：信号、下一节课、按需请求 ----------

TOUCH_EVERY = 600               # 秒：last_seen_at 最多每 10 分钟写一次库
_touched: dict[int, float] = preserve(globals(), "_touched", dict)
_touch_lock: threading.Lock = preserve(globals(), "_touch_lock", threading.Lock)


def touch(uid: int, now: float | None = None) -> None:
    """记录“这个人还在用”（网站 / 小组件 / 日历订阅）。内存里节流，避免每次请求都写库。"""
    now = db.now() if now is None else now
    with _touch_lock:
        if now - _touched.get(uid, 0) < TOUCH_EVERY:
            return
        _touched[uid] = now
    with db.tx() as c:
        c.execute("UPDATE users SET last_seen_at=? WHERE id=?", (now, uid))


def candidates(now: float | None = None, limit: int = 50) -> list[tuple[float, int]]:
    """返回最需要刷新的用户，按优先级降序排列。"""
    return refresh_queue.candidates(db.now() if now is None else now, limit, _store_next_class)


def compute_next_class(uid: int, now: float | None = None, conn=None) -> tuple[float | None, list[str]]:
    """使用调用方的连接，从当前学期课表计算下一节课。"""
    view = timetable_store.read_view(conn or db.connect(), uid, None, semester_overrides())
    return calendar.next_class(view, db.now() if now is None else now)


def _store_next_class(c: sqlite3.Connection, uid: int, now: float, data: dict | None = None) -> float | None:
    if data is not None and data["current_semester_id"] == data["semester_id"]:
        # 正在保存的就是当前学期，直接复用内存中的排课，不必立刻读库解密。
        monday = timetable_store.week1_monday(c, data["semester_id"], data["semester_name"], semester_overrides())
        at, slots = calendar.next_class({**data, "week1_monday": monday}, now)
    else:
        at, slots = compute_next_class(uid, now, c)
    c.execute("UPDATE users SET next_class_at=?, next_class_checked_at=?, next_class_slots=? WHERE id=?",
              (at, now, json.dumps(slots), uid))
    return at


# ---------- 小组件代抓：用手机自己的网络向教务要课表 ----------
#
# 网页里的脚本读不到学校的响应（学校不发 CORS 头），登录也只能在服务器上完成；但 Scriptable 的请求是原生的，
# 不受这个限制。所以到期时把“去教务拿课表”这件事交给手机：服务器下发只含教务域 cookie 的任务
# （统一身份认证的 CASTGC 不出服务器），手机抓完把原始页面和 print-data 传回来，由服务器照常解析入库。
# 这样学校看到的是学生自己手机的 IP；手机做不了（会话过期、断网、没装小组件）时服务器照旧兜底。

def accept_widget_upload(uid: int, body: dict, now: float | None = None) -> dict:
    """手机交回代抓结果。成功就和服务器自己刷到的一样入库（trigger = widget）。"""
    now = db.now() if now is None else now

    try:
        task, data = widget_tasks.read_upload(uid, body, now)
    except widget_tasks.WidgetFallback as exc:
        return {"ok": False, "status": "fallback", "message": str(exc)}

    try:
        with _refresh_lock(uid):
            user = db.connect().execute("SELECT student_id, enc_cookies FROM users WHERE id=?", (uid,)).fetchone()
            if not user:
                raise UserGone(uid)
            # 手机传来的内容不可信：读不到学号也要拒绝，否则删掉 code 就能绕过本人校验。
            # 真遇到学校不返回学号的情况，这里记失败后由服务器照常刷新。
            code = str(data["student"].get("code") or "")
            if code != user["student_id"]:
                widget_tasks.record_failure(task, "学号不一致" if code else "未读到学号")
                raise WidgetUploadRejected("课表不是本人的")
            cookies = _merge_phone_cookies(_decode_cookies(uid, user["enc_cookies"]), body.get("set_cookies"))
            with db.tx() as c:
                widget_tasks.consume(c, task)
                changes = _save_success(c, uid, cookies, data, "widget")
                c.execute("""UPDATE users SET widget_fetch_ok_at=?, widget_fetch_fails=0
                             WHERE id=?""", (now, uid))
    except Busy:
        return {"ok": False, "status": "busy", "message": "服务器正在刷新"}
    _after_change(uid, "widget", changes)
    return {"ok": True}


def _save_success(
    c: sqlite3.Connection, uid: int, cookies: list[dict], data: dict, trigger: str, *,
    source_updated_at: float | None = None,
) -> dict | None:
    """保存结果；返回课表变动 {"semester_name", "semester_id", "added", "removed", "old", "new"}
    （首次抓取或无变化时为 None）。added / removed 是给人看的行，old / new 是改动前后的排课本身。
    """
    now = db.now()
    # 设备或节点可能离线一段时间才上传；新鲜度、同班检查点都应按实际取得数据的时刻计算。
    success_at = now if source_updated_at is None else source_updated_at
    changes = timetable_store.save_timetable(c, uid, data, success_at)
    if trigger != "widget":
        # 别的设备或服务器已完成本轮刷新，迟到的小组件上传不能覆盖它。
        c.execute("DELETE FROM widget_tasks WHERE user_id=?", (uid,))
    c.execute(
        """UPDATE users SET name=?, enc_cookies=?, status='ok', fail_count=0, last_error=NULL,
           last_refresh_at=?, last_success_at=?, current_semester_id=?, person_id=?, semesters_json=?,
           refresh_requested_at=NULL, refresh_request_reason=NULL, widget_fetch_pending_until=NULL, sso_session_only=?
           WHERE id=?""",
        (encrypt_user_name(data["student"].get("name"), uid), crypto.encrypt_json(cookies, "cookies", uid), now, success_at,
         data["current_semester_id"], data.get("person_id"), json.dumps(data["semesters"], ensure_ascii=False),
         int(sso_session_only(cookies)), uid))
    if trigger == "login":
        # 刚登录：认证中心和教务的登录态都是新的，保活从现在算起
        c.execute("UPDATE users SET keepalive_at=?, sso_touched_at=?, sso_lost_at=NULL WHERE id=?", (now, now, uid))
    c.execute("INSERT INTO refresh_log(user_id, at, trigger, ok, message) VALUES(?,?,?,1,?)",
              (uid, now, trigger, f"{data['semester_name']}: {len(data['activities'])} 条排课"))
    _ics_cache.pop(uid, None)
    _store_next_class(c, uid, now, data)
    row = c.execute(f"SELECT {_SIGNAL_COLS} FROM users WHERE id=?", (uid,)).fetchone()  # noqa: S608
    c.execute("UPDATE users SET next_refresh_at=? WHERE id=?", (refresh_policy.next_due(signals_of(row), now), uid))
    return changes


def sso_session_only(cookies: list[dict]) -> bool:
    """认证中心的 CASTGC 是不是会话级的（没有过期时间）。

    账号密码登录带 rememberMe，CASTGC 能用半年；扫码登录的表单没有“记住我”，只发会话级 CASTGC，
    认证中心几个小时后就不认了，教务会话一过期就只能本人重新登录。
    """
    return not any(c.get("name") == "CASTGC" and isinstance(c.get("expires"), int | float) for c in cookies)


KEEPALIVE_EVERY = SSO_KEEPALIVE_MINUTES * 60
KEEPALIVE_IDLE = SSO_KEEPALIVE_IDLE_DAYS * 86400


def keepalive_candidates(now: float | None = None) -> list[int]:
    """该保活的人：登录态还在、离上次保活已满间隔。

    扫码登录（会话级 CASTGC）、没存密码的人排在前面：他们的登录态最不经放，预算紧时先保他们；
    账号密码登录的 CASTGC 能用半年，但教务会话闲置半小时左右就过期，保着就省得每次刷新都重新走一遍 SSO。
    刷新失败正在退避（error）的人也保活：学校一时出错不该让登录态跟着闲置过期。
    很久没用本站（网站 / 小组件 / 日历订阅）的人不保活。
    """
    now = db.now() if now is None else now
    rows = db.connect().execute(
        """SELECT id FROM users
           WHERE status IN ('ok', 'error') AND enc_cookies IS NOT NULL
             AND NOT EXISTS (SELECT 1 FROM node_dispatch WHERE kind='refresh' AND user_id=users.id)
             AND COALESCE(keepalive_at, 0) <= ? AND COALESCE(last_seen_at, last_success_at, 0) > ?
           ORDER BY (sso_session_only=1 AND cred_mode<>'password') DESC, COALESCE(keepalive_at, 0)""",
        (now - KEEPALIVE_EVERY, now - KEEPALIVE_IDLE)).fetchall()
    return [r["id"] for r in rows]


def keepalive_state(row, now: float | None = None) -> dict | None:
    """给前端看的保活状态：

    {"every_minutes", "last_at": 上次保活, "sso_ok": 认证中心是否还认, "sso_lost_at", "paused": 太久没用、已停止保活}
    """
    now = db.now() if now is None else now
    seen = row["last_seen_at"] or row["last_success_at"] or 0
    return {"every_minutes": SSO_KEEPALIVE_MINUTES, "last_at": row["keepalive_at"],
            "sso_ok": row["sso_lost_at"] is None, "sso_lost_at": row["sso_lost_at"],
            "paused": now - seen > KEEPALIVE_IDLE}


def _record_keepalive(uid: int, row, s: PoliteSession, now: float, jw_ok: bool, sso_ok: bool | None) -> None:
    with db.tx() as c:
        c.execute("UPDATE users SET keepalive_at=? WHERE id=?", (now, uid))
        if jw_ok or sso_ok:
            c.execute("UPDATE users SET enc_cookies=? WHERE id=?", (crypto.encrypt_json(dump_cookies(s), "cookies", uid), uid))
        if sso_ok:
            c.execute("UPDATE users SET sso_touched_at=? WHERE id=?", (now, uid))
        elif sso_ok is False:
            c.execute("UPDATE users SET sso_lost_at=? WHERE id=?", (now, uid))
        if not jw_ok:
            request_refresh(uid, "教务登录态已过期", now, conn=c)
    if sso_ok is False:
        idle = (now - row["sso_touched_at"]) / 3600 if row["sso_touched_at"] else None
        log.info("user %s: session-only CASTGC no longer accepted (%s since last accepted)", uid,
                 f"{idle:.1f}h" if idle is not None else "unknown")
    if not jw_ok:
        log.info("user %s: keepalive found jwxt session expired, refresh requested", uid)


def _skip_keepalive(uid: int, now: float) -> dict:
    """上游临时不可用，记录尝试时间，避免调度线程连续请求。"""
    with db.tx() as c:
        c.execute("UPDATE users SET keepalive_at=? WHERE id=?", (now, uid))
    return {"jwxt": None, "sso": None}


def keepalive_user(uid: int) -> dict:
    """碰一下认证中心和教务，让登录态别因为闲置过期。"""
    with _refresh_lock(uid):
        row = db.connect().execute("SELECT enc_cookies, sso_touched_at, sso_lost_at FROM users WHERE id=?", (uid,)).fetchone()
        if not row or not row["enc_cookies"]:
            raise KeyError(uid)
        now = db.now()
        try:
            s = vpn.open_session(uid) or PoliteSession()
            if not vpn.vpn_session(s):
                load_cookies(s, crypto.decrypt_json(row["enc_cookies"], "cookies", uid))
        except vpn.VpnError as error:
            log.warning("user %s: keepalive skipped, VPN unavailable: %s", uid, error)
            return _skip_keepalive(uid, now)
        try:
            jw_ok = jwxt.touch(s)
            sso_ok = None if row["sso_lost_at"] else cas.touch_sso(s)
        except UpstreamYield:
            raise
        except Exception as e:
            log.warning("user %s: keepalive failed: %s", uid, type(e).__name__)
            return _skip_keepalive(uid, now)
        _record_keepalive(uid, row, s, now, jw_ok, sso_ok)
        return {"jwxt": jw_ok, "sso": sso_ok}


def sso_short(cred_mode: str | None, session_only) -> bool:
    """自动刷新撑不了多久、需要提醒用户的情况。存了密码的人过期后会自动重新登录，不用提醒。"""
    return bool(session_only) and cred_mode != "password"


def _record_failure(
    c: sqlite3.Connection, uid: int, trigger: str, status: str, message: str,
) -> tuple[dict, bool]:
    """记录退避状态，调用者在事务提交后按返回值发送通知。"""
    now = db.now()
    row = c.execute("SELECT fail_count, status FROM users WHERE id=?", (uid,)).fetchone()
    if row is None:
        return {"ok": False, "status": "deleted", "message": "账号已删除，请重新登录"}, False
    prev_status = row["status"]
    fails = (row["fail_count"] or 0) + 1
    if status == "error":
        # 指数退避：30min, 1h, 2h ... 上限 24h；连续失败达到阈值后在界面提示用户
        nxt = now + min(1800 * 2 ** (fails - 1), 86400) * random.uniform(0.9, 1.2)
        if fails >= REFRESH_MAX_FAILS:
            message = f"已连续失败 {fails} 次。{message}"
    else:
        nxt = None  # 验证码 / 需重新绑定：停止自动重试
    # 失败后由退避控制重试，清掉待刷新请求，避免反复抢队首
    c.execute("""UPDATE users SET status=?, fail_count=?, last_error=?, last_refresh_at=?, next_refresh_at=?,
                 refresh_requested_at=NULL, refresh_request_reason=NULL WHERE id=?""",
              (status, fails, message, now, nxt, uid))
    c.execute("INSERT INTO refresh_log(user_id, at, trigger, ok, message) VALUES(?,?,?,0,?)",
              (uid, now, trigger, message))
    # 只提醒后台刷新里的“状态变化”：暂停那一刻发一次；连续失败恰好达到阈值时发一次
    paused = trigger in ("scheduled", "assist") and (
        (status != "error" and prev_status != status) or (status == "error" and fails == REFRESH_MAX_FAILS)
    )
    return {"ok": False, "status": status, "message": message}, paused


def _save_failure(uid: int, trigger: str, status: str, message: str) -> dict:
    with db.tx() as c:
        result, paused = _record_failure(c, uid, trigger, status, message)
    if paused:
        _notify_safely(notify.refresh_paused, uid, status, result["message"])
    return result


# ---------- 学期 / 校历 ----------


def week1_monday(semester_id: int, name: str | None) -> str | None:
    return timetable_store.week1_monday(db.connect(), semester_id, name, semester_overrides())


def timetable_view(uid: int, semester_id: int | None) -> dict | None:
    return timetable_store.read_view(db.connect(), uid, semester_id, semester_overrides())


def ics_body(uid: int, student_id: str, alarm_minutes: int = 0) -> tuple[str, str]:
    return calendar.ics_body(uid, student_id, alarm_minutes, semester_overrides(), _ics_cache)


def account_snapshot(uid: int) -> dict | None:
    """刷新接口带回的账号状态，前端不必再请求 /api/me。"""
    row = db.connect().execute(
        f"""SELECT student_id, name, cred_mode, status, last_error, fail_count, last_refresh_at,
                  next_refresh_at, current_semester_id, semesters_json, sso_session_only,
                  keepalive_at, sso_lost_at, {_SIGNAL_COLS}
           FROM users WHERE id=?""", (uid,)).fetchone()  # noqa: S608
    if not row:
        return None
    outlook = refresh_outlook(uid, row=row)
    return {
        "student_id": row["student_id"],
        "name": decrypt_user_name(row["name"], uid),
        "cred_mode": row["cred_mode"],
        "status": row["status"],
        "last_error": row["last_error"],
        "fail_count": row["fail_count"],
        "last_refresh_at": row["last_refresh_at"],
        "last_success_at": row["last_success_at"],
        "current_semester_id": row["current_semester_id"],
        "semesters": _json_list(row["semesters_json"]),
        "sso_short": sso_short(row["cred_mode"], row["sso_session_only"]),
        "keepalive": keepalive_state(row),
        "next_refresh_at": outlook.get("next_refresh_at"),
        "refresh_target_minutes": outlook.get("target_minutes"),
        "refresh_reason": outlook.get("reason"),
        "refresh_pending": outlook.get("pending", False),
    }


def housekeeping() -> None:
    """清过期会话 / 日志 / 登录流程，并回收已删除用户的刷新锁。"""
    _purge_pending()
    mobile_academic.purge_expired()
    now = db.now()
    with db.tx() as c:
        c.execute("DELETE FROM sessions WHERE expires_at < ?", (now,))
        c.execute("DELETE FROM admin_sessions WHERE expires_at < ?", (now,))
        c.execute(
            """DELETE FROM refresh_log WHERE id IN (
                   SELECT id FROM (
                       SELECT id, ROW_NUMBER() OVER (PARTITION BY user_id ORDER BY at DESC, id DESC) AS rn
                       FROM refresh_log
                   ) WHERE rn > ?
               )""", (LOG_KEEP,))
        live = {r["id"] for r in c.execute("SELECT id FROM users").fetchall()}
    for uid in list(_locks):
        if uid not in live:
            _locks.pop(uid, None)
