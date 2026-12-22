from __future__ import annotations

import base64
import binascii
import hashlib
import hmac
import ipaddress
import json
import logging
import os
from pathlib import Path
from urllib.parse import urlparse

from dotenv import dotenv_values

ROOT = Path(__file__).resolve().parent.parent
# 进程启动时通过命令行/环境显式传入的变量优先级最高（如测试或容器环境变量）；
# 其余来自 .env 的配置在首次启动和每次热重载时都会重新读取，方便在线改配置。
_initial_env: set[str] = globals().get("_initial_env") or set(os.environ.keys())
_dotenv_loaded: set[str] = globals().get("_dotenv_loaded") or set()


def _sync_dotenv(values: dict[str, str | None]) -> None:
    """把 .env 同步进环境：新增、修改的写入，从 .env 删掉的键也要移除（否则删配置要重启才生效）。"""
    global _dotenv_loaded
    wanted = {k: v for k, v in values.items() if k not in _initial_env and v is not None}
    if "SCHOOL_NODE_HOST" in globals() and any(
        k.startswith("SCHOOL_NODE_") and os.environ.get(k) != wanted.get(k)
        for k in _dotenv_loaded | wanted.keys()
    ):
        # 运行中的 SSH 子进程可能还连着旧主机，不能把新令牌或新计划交给它。
        raise RuntimeError("教务节点配置有变，请重启服务")
    for k in _dotenv_loaded - wanted.keys():
        os.environ.pop(k, None)
    os.environ.update(wanted)
    _dotenv_loaded = set(wanted)


_sync_dotenv(dotenv_values(ROOT / ".env"))

log = logging.getLogger("kebiao.config")


def _bool(name: str, default: bool) -> bool:
    return os.getenv(name, str(default)).lower() in ("1", "true", "yes", "on")


def _int(name: str, default: int, minimum: int = 0) -> int:
    raw = os.getenv(name)
    if raw is None or raw.strip() == "":
        return default
    try:
        value = int(raw)
    except ValueError:
        raise RuntimeError(f"{name} 必须是整数，当前值：{raw!r}") from None
    if value < minimum:
        raise RuntimeError(f"{name} 不能小于 {minimum}")
    return value


def _float(name: str, default: float, minimum: float = 0.0) -> float:
    raw = os.getenv(name)
    if raw is None or raw.strip() == "":
        return default
    try:
        value = float(raw)
    except ValueError:
        raise RuntimeError(f"{name} 必须是数字，当前值：{raw!r}") from None
    if value < minimum:
        raise RuntimeError(f"{name} 不能小于 {minimum}")
    return value


_key_b64 = os.getenv("APP_SECRET_KEY", "")
if not _key_b64:
    raise RuntimeError(
        "缺少 APP_SECRET_KEY（32 字节随机数的 base64）。"
        '生成: python -c "import os,base64;print(base64.b64encode(os.urandom(32)).decode())"')
try:
    APP_SECRET_KEY = base64.b64decode(_key_b64, validate=True)
except (binascii.Error, ValueError):
    raise RuntimeError("APP_SECRET_KEY 不是合法的 base64") from None
if len(APP_SECRET_KEY) != 32:
    raise RuntimeError("APP_SECRET_KEY 必须是 32 字节")

_cred_key_b64 = os.getenv("CREDENTIAL_SECRET_KEY", "").strip()
if _cred_key_b64:
    try:
        CREDENTIAL_SECRET_KEY = base64.b64decode(_cred_key_b64, validate=True)
    except (binascii.Error, ValueError):
        raise RuntimeError("CREDENTIAL_SECRET_KEY 不是合法的 base64") from None
    if len(CREDENTIAL_SECRET_KEY) != 32:
        raise RuntimeError("CREDENTIAL_SECRET_KEY 必须是 32 字节")
else:
    CREDENTIAL_SECRET_KEY = hmac.new(APP_SECRET_KEY, b"kebiao-credential-master-kek-v2", hashlib.sha256).digest()

# 是否允许在数据库中加密持久化学校密码（生产环境建议设为 false，仅依靠长期 Cookie 与端侧刷新）
PASSWORD_STORAGE_ENABLED = _bool("PASSWORD_STORAGE_ENABLED", True)
if PASSWORD_STORAGE_ENABLED and not _cred_key_b64:
    # 没单独配 CREDENTIAL_SECRET_KEY 时密码密钥由 APP_SECRET_KEY 派生：拿到 APP_SECRET_KEY 就等于拿到全部，信封加密没有额外保护
    logging.getLogger("kebiao.config").warning(
        "CREDENTIAL_SECRET_KEY 未配置，保存的学校密码仅由 APP_SECRET_KEY 派生的密钥保护；建议单独配置或关闭 PASSWORD_STORAGE_ENABLED")

# 兼容期开关：2.2.0 及更早的安卓 App 只会发不带 nonce 的 v1 设备签名。关掉后这些旧版会收到 401 并清掉本机托管记录，
# 所以要等新版 App 铺开后再设为 false。
MOBILE_LEGACY_SIGNATURE = _bool("MOBILE_LEGACY_SIGNATURE", True)

# 是否采信 X-Forwarded-For 的最右一跳作为客户端 IP。只有当前面的反向代理一定会追加真实对端地址（如 Nginx 的
# $proxy_add_x_forwarded_for）时才打开；直连或代理不改这个头时打开它，任何人都能伪造 IP 绕过限速。
# 仓库自带的 Apache 配置会先清掉客户端带来的 XFF，uvicorn --proxy-headers 给出的地址已经是真实 IP，不需要打开。
TRUST_FORWARDED_FOR = _bool("TRUST_FORWARDED_FOR", False)

_db_path = os.getenv("DB_PATH", str(ROOT / "data" / "kebiao.db"))
DB_PATH = _db_path if os.path.isabs(_db_path) else str((ROOT / _db_path).resolve())

PUBLIC_BASE_URL = os.getenv("PUBLIC_BASE_URL", "http://localhost:8000").rstrip("/")
_public = urlparse(PUBLIC_BASE_URL)
if _public.scheme not in ("http", "https") or not _public.hostname:
    raise RuntimeError("PUBLIC_BASE_URL 必须是 http(s)://主机名[/路径] 形式的地址")
if _public.query or _public.fragment:
    raise RuntimeError("PUBLIC_BASE_URL 不能带查询参数或片段")

COOKIE_SECURE = _bool("COOKIE_SECURE", PUBLIC_BASE_URL.startswith("https://"))
# 部署在子路径（如 https://example.com/kebiao）时，会话 cookie 只在该路径下发送
COOKIE_PATH = (_public.path.rstrip("/") or "") + "/"
FORCE_HTTPS = _bool("FORCE_HTTPS", COOKIE_SECURE)
# 登录时勾选"保持登录"：持久 cookie，SESSION_DAYS_LONG 天；
# 不勾：浏览器会话 cookie（关闭浏览器即失效），服务端最长 SESSION_DAYS_SHORT 天
SESSION_DAYS_LONG = _int("SESSION_DAYS_LONG", 180, minimum=1)
SESSION_DAYS_SHORT = _int("SESSION_DAYS_SHORT", 7, minimum=1)

SCHEDULER_ENABLED = _bool("SCHEDULER_ENABLED", True)

# 节点只接受 SSH 本地转发。仅主站持有专用转发私钥，节点有独立 APP_SECRET_KEY。
SCHOOL_NODE_HOST = os.getenv("SCHOOL_NODE_HOST", "").strip()
SCHOOL_NODE_TOKEN = os.getenv("SCHOOL_NODE_TOKEN", "").strip()
SCHOOL_NODE_PLANS = _bool("SCHOOL_NODE_PLANS", False)
SCHOOL_NODE_WORKER = _bool("SCHOOL_NODE_WORKER", False)
SCHOOL_NODE_SSH_KEY = os.getenv("SCHOOL_NODE_SSH_KEY", "")
SCHOOL_NODE_HOST_KEY = os.getenv("SCHOOL_NODE_HOST_KEY", "").strip()
SCHOOL_NODE_PROXY = "socks5h://127.0.0.1:18972" if SCHOOL_NODE_HOST else ""
if SCHOOL_NODE_WORKER and (SCHOOL_NODE_HOST or SCHOOL_NODE_PLANS):
    raise RuntimeError("节点不能同时作为主站")
if SCHOOL_NODE_PLANS and not SCHOOL_NODE_HOST:
    raise RuntimeError("开启节点计划前请先设置 SCHOOL_NODE_HOST")
if (SCHOOL_NODE_WORKER or SCHOOL_NODE_HOST) and (
    len(SCHOOL_NODE_TOKEN) < 32 or not SCHOOL_NODE_TOKEN.isascii() or not SCHOOL_NODE_TOKEN.isalnum()
):
    raise RuntimeError("SCHOOL_NODE_TOKEN 必须为至少 32 位随机英文字母或数字")
if SCHOOL_NODE_HOST:
    ipaddress.IPv4Address(SCHOOL_NODE_HOST)
    try:
        if not base64.b64decode(SCHOOL_NODE_SSH_KEY, validate=True).startswith(b"-----BEGIN OPENSSH PRIVATE KEY-----"):
            raise ValueError
        if len(base64.b64decode(SCHOOL_NODE_HOST_KEY, validate=True)) != 51:
            raise ValueError
    except ValueError:
        raise RuntimeError("请检查节点转发私钥和固定的 ED25519 主机公钥") from None
REFRESH_MAX_FAILS = _int("REFRESH_MAX_FAILS", 3, minimum=1)
# 后台刷新每秒最多花掉多少次对学校的请求（全站硬上限是 3 次/秒）。
# 学校出错 / 变慢时调度器会自动减半，恢复后逐步加回这个值。
REFRESH_BUDGET_RPS = _float("REFRESH_BUDGET_RPS", 3.0, minimum=0.05)
if REFRESH_BUDGET_RPS > 3.0:
    raise RuntimeError("REFRESH_BUDGET_RPS 不能超过 3.0（全站硬上限为 3 次/秒）")
SCHEDULER_TICK = _int("SCHEDULER_TICK", 30, minimum=5)
# 登录保活：每隔多少分钟碰一下认证中心和教务，让两边的登录态都别因为闲置过期（扫码登录的人优先）
SSO_KEEPALIVE_MINUTES = _int("SSO_KEEPALIVE_MINUTES", 20, minimum=5)
# 超过这么多天没打开网站 / 小组件 / 日历订阅的人不再保活：不为没人用的账号持续打扰学校
SSO_KEEPALIVE_IDLE_DAYS = _int("SSO_KEEPALIVE_IDLE_DAYS", 14, minimum=1)
# 手动刷新：两次之间至少隔几秒（无论成败）；课表在多少秒内刚抓过就直接用已存的，不再打扰学校
MANUAL_REFRESH_MIN_GAP = _int("MANUAL_REFRESH_MIN_GAP", 20)
MANUAL_REFRESH_FRESH_SECONDS = _int("MANUAL_REFRESH_FRESH_SECONDS", 120)

# 邮件通知（SMTP）。变量名沿用常见的 MAIL_* 写法；没配 MAIL_HOST 时整个功能在界面上隐藏。
# MAIL_MAILER=log：不真的发信，只写日志（本地开发 / 演示用）。
MAIL_MAILER = os.getenv("MAIL_MAILER", "smtp").strip().lower()
if MAIL_MAILER not in ("smtp", "log"):
    raise RuntimeError("MAIL_MAILER 只能是 smtp 或 log")
MAIL_HOST = os.getenv("MAIL_HOST", "").strip()
MAIL_PORT = _int("MAIL_PORT", 465, minimum=1)
MAIL_USERNAME = os.getenv("MAIL_USERNAME", "").strip()
MAIL_PASSWORD = os.getenv("MAIL_PASSWORD", "")
MAIL_ENCRYPTION = os.getenv("MAIL_ENCRYPTION", "ssl").strip().lower()
if MAIL_ENCRYPTION not in ("ssl", "tls", "starttls", "none", ""):
    raise RuntimeError("MAIL_ENCRYPTION 只能是 ssl / tls / none")
# 本机中继（回环地址）不出网卡，明文认证没有被窃听的问题；其他主机一律拒绝明文传 SMTP 密码
MAIL_HOST_IS_LOOPBACK = MAIL_HOST.lower() in ("localhost", "127.0.0.1", "::1", "[::1]")
if MAIL_ENCRYPTION in ("none", "") and MAIL_USERNAME and not MAIL_HOST_IS_LOOPBACK:
    raise RuntimeError("配置了 MAIL_USERNAME 时禁止对非本机 SMTP 使用 MAIL_ENCRYPTION=none（拒绝明文传输 SMTP 密码）")
MAIL_FROM_ADDRESS = os.getenv("MAIL_FROM_ADDRESS", "").strip() or MAIL_USERNAME
MAIL_FROM_NAME = os.getenv("MAIL_FROM_NAME", "南财课表").strip()
MAIL_ENABLED = MAIL_MAILER == "log" or bool(MAIL_HOST and MAIL_FROM_ADDRESS)
# 两封信之间至少隔几秒：163 等免费邮箱对发信频率很敏感
MAIL_MIN_INTERVAL = _float("MAIL_MIN_INTERVAL", 3.0, minimum=0.0)

TIMEZONE = "Asia/Shanghai"

# 本机智能订阅：VPN 数据面全部在用户设备，本站只处理配对、心跳和订阅文本。
LOCAL_VPN_PORT = _int("LOCAL_VPN_PORT", 17890, minimum=1024)
LOCAL_VPN_ONLINE_SECONDS = _int("LOCAL_VPN_ONLINE_SECONDS", 90, minimum=30)
PROXY_SUBSCRIPTION_MAX_BYTES = _int("PROXY_SUBSCRIPTION_MAX_BYTES", 5 * 1024 * 1024, minimum=1024)
# 校内站点、学校图书馆 CARSI 指南列出的数据库，以及常用中文文献数据库。
# 只代理明确的资源域名，避免规则模式把日常上网流量也送进学校隧道。
DEFAULT_CAMPUS_PROXY_DOMAINS = ",".join((
    "nufe.edu.cn",
    "cnki.net", "cnki.com", "cnki.com.cn",
    "wanfangdata.com.cn", "cqvip.com", "pishu.com.cn",
    "duxiu.com", "superlib.net", "sslibrary.com",
    "ebsco.com", "ebscohost.com", "wiley.com", "emerald.com",
    "airitilibrary.cn", "airitilibrary.com", "springer.com",
    "proquest.com", "pqdtcn.com", "webofscience.com", "clarivate.com",
    "sciencedirect.com", "elsevier.com", "acs.org",
    "resset.com", "resset.cn", "sentuxueyuan.com",
    "tandfonline.com", "koolearn.com",
))
CAMPUS_PROXY_DOMAINS = [item.strip().lower().lstrip(".") for item in
                        os.getenv("CAMPUS_PROXY_DOMAINS", DEFAULT_CAMPUS_PROXY_DOMAINS).split(",") if item.strip()]
CAMPUS_PROXY_CIDRS = [item.strip() for item in os.getenv("CAMPUS_PROXY_CIDRS", "").split(",") if item.strip()]

# 开发模式自动热重载：监听 app/*.py 与 .env 的修改时间自动触发进程内热重载
HOT_RELOAD_WATCH = _bool("HOT_RELOAD_WATCH", False)
HOT_RELOAD_INTERVAL = _float("HOT_RELOAD_INTERVAL", 1.0, minimum=0.2)

# 校历锚点：学期名或学期 id → 第 1 周周一。优先级高于教务接口返回的日期。
_semesters_path = Path(os.getenv("SEMESTERS_FILE", str(ROOT / "semesters.json")))
SEMESTERS_FILE = _semesters_path if _semesters_path.is_absolute() else (ROOT / _semesters_path).resolve()


_semester_cache: tuple[float, dict[str, str]] | None = globals().get("_semester_cache")


def semester_overrides() -> dict[str, str]:
    """按文件 mtime 缓存。校历一年改一两次，课表和 ICS 却每次都会来查。

    文件损坏时只记一条警告并退化为空字典，不能让首页和刷新接口一起 500。
    """
    global _semester_cache
    try:
        mtime = SEMESTERS_FILE.stat().st_mtime_ns
    except FileNotFoundError:
        return {}
    except OSError as e:
        log.warning("cannot stat %s: %s", SEMESTERS_FILE, type(e).__name__)
        return {}
    if _semester_cache and _semester_cache[0] == mtime:
        return _semester_cache[1]
    try:
        data = json.loads(SEMESTERS_FILE.read_text("utf-8"))
        if not isinstance(data, dict):
            raise ValueError("not a JSON object")
        cleaned = {str(k): str(v) for k, v in data.items() if not str(k).startswith("_")}
    except (OSError, ValueError) as e:
        log.warning("校历文件 %s 无法解析（%s），将使用教务系统返回的日期", SEMESTERS_FILE, type(e).__name__)
        cleaned = {}
    _semester_cache = (mtime, cleaned)
    return cleaned
