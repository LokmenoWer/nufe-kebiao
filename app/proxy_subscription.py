"""本机 VPN 设备配对、原订阅安全下载与智能订阅输出。"""
from __future__ import annotations

import base64
import gzip
import hashlib
import http.client
import ipaddress
import json
import logging
import secrets
import socket
import ssl
import threading
import zipfile
from io import BytesIO
from urllib.parse import quote, unquote, urljoin, urlparse

from . import crypto, db
from .config import (
    CAMPUS_PROXY_CIDRS,
    CAMPUS_PROXY_DOMAINS,
    LOCAL_VPN_ONLINE_SECONDS,
    LOCAL_VPN_PORT,
    PROXY_SUBSCRIPTION_MAX_BYTES,
    PUBLIC_BASE_URL,
    ROOT,
)
from .core.errors import AppError
from .core.state import preserve
from .proxy_formats import TARGETS, DeviceProfile, FormatError, parse_subscription, render_subscription

log = logging.getLogger("kebiao.proxy_subscription")
PLATFORMS = {"windows-amd64", "macos-arm64", "macos-amd64", "linux-amd64", "linux-arm64", "android"}
PAIR_TTL = 300
CACHE_SECONDS = 300
_locks: dict[str, threading.Lock] = preserve(globals(), "_locks", dict)
_locks_guard: threading.Lock = preserve(globals(), "_locks_guard", threading.Lock)


class ProxySubscriptionError(AppError, ValueError):
    default_status = 400

    def __init__(self, message: str, status: int = 400):
        super().__init__(message, status=status)


def _hash(value: str) -> str:
    return hashlib.sha256(value.encode()).hexdigest()


def _lock(token_hash: str) -> threading.Lock:
    with _locks_guard:
        return _locks.setdefault(token_hash, threading.Lock())


def _subscription_url(token: str, target: str) -> str:
    return f"{PUBLIC_BASE_URL}/proxy-sub/{quote(token)}?target={quote(target)}"


def _download_lock_name(token_hash: str) -> threading.Lock:
    return _lock(token_hash)


def _public_addresses(host: str, port: int) -> list[str]:
    try:
        addresses = socket.getaddrinfo(host, port, socket.AF_UNSPEC, socket.SOCK_STREAM)
    except socket.gaierror:
        raise ProxySubscriptionError("订阅服务器域名解析失败", 502) from None
    result = []
    for _family, _type, _proto, _canon, address in addresses:
        raw = str(address[0])
        try:
            ip = ipaddress.ip_address(raw)
        except ValueError:
            continue
        if not ip.is_global:
            raise ProxySubscriptionError("订阅地址指向本机或内网，已停止下载")
        if raw not in result:
            result.append(raw)
    if not result:
        raise ProxySubscriptionError("订阅服务器没有可用地址", 502)
    return result


class _PinnedHTTPSConnection(http.client.HTTPSConnection):
    def __init__(self, host: str, ip: str, port: int, timeout: float):
        super().__init__(host, port=port, timeout=timeout, context=ssl.create_default_context())
        self._pinned_ip = ip

    def connect(self) -> None:
        self.sock = socket.create_connection((self._pinned_ip, self.port), self.timeout)
        self.sock = self._context.wrap_socket(self.sock, server_hostname=self.host)  # type: ignore[attr-defined]


def _prepare_request(url: str) -> tuple[str, str, int, str, dict[str, str]]:
    if any(ord(char) < 32 or ord(char) == 127 for char in url):
        raise ProxySubscriptionError("订阅链接包含无效控制字符")
    try:
        parsed = urlparse(url)
    except ValueError:
        raise ProxySubscriptionError("订阅链接格式无效") from None
    if parsed.scheme not in ("http", "https") or not parsed.hostname:
        raise ProxySubscriptionError("订阅链接必须是有效的 HTTP(S) 地址")
    if parsed.fragment:
        raise ProxySubscriptionError("订阅链接不能包含片段")
    host = parsed.hostname.encode("idna").decode("ascii")
    try:
        port = parsed.port or (443 if parsed.scheme == "https" else 80)
    except ValueError:
        raise ProxySubscriptionError("订阅链接端口无效") from None
    path = (parsed.path or "/") + (f"?{parsed.query}" if parsed.query else "")
    display_host = f"[{host}]" if ":" in host else host
    default_port = 443 if parsed.scheme == "https" else 80
    headers = {
        "Host": display_host if port == default_port else f"{display_host}:{port}",
        "User-Agent": "mihomo/1.18.0",
        "Accept": "application/yaml,text/yaml,application/json,text/plain,*/*",
        "Accept-Encoding": "identity",
        "Connection": "close",
    }
    if parsed.username:
        raw_auth = f"{unquote(parsed.username)}:{unquote(parsed.password or '')}".encode()
        headers["Authorization"] = "Basic " + base64.b64encode(raw_auth).decode()
    return parsed.scheme, host, port, path, headers


def _decode_gzip_bounded(raw: bytes) -> bytes:
    try:
        with gzip.GzipFile(fileobj=BytesIO(raw)) as compressed:
            decoded = compressed.read(PROXY_SUBSCRIPTION_MAX_BYTES + 1)
    except (OSError, EOFError):
        raise ProxySubscriptionError("订阅服务器返回了无效的压缩内容", 502) from None
    if len(decoded) > PROXY_SUBSCRIPTION_MAX_BYTES:
        raise ProxySubscriptionError("订阅解压后超过大小限制")
    return decoded


def _request_once(url: str) -> tuple[int, dict[str, str], bytes]:
    scheme, host, port, path, headers = _prepare_request(url)
    addresses = _public_addresses(host, port)
    last_error: OSError | None = None
    for ip in addresses[:4]:
        connection: http.client.HTTPConnection | None = None
        try:
            connection = _PinnedHTTPSConnection(host, ip, port, 15) if scheme == "https" else http.client.HTTPConnection(ip, port=port, timeout=15)
            connection.request("GET", path, headers=headers)
            response = connection.getresponse()
            raw = response.read(PROXY_SUBSCRIPTION_MAX_BYTES + 1)
            if len(raw) > PROXY_SUBSCRIPTION_MAX_BYTES:
                raise ProxySubscriptionError("订阅内容超过大小限制")
            response_headers = {key.lower(): value for key, value in response.getheaders()}
            if response_headers.get("content-encoding", "").lower() == "gzip":
                raw = _decode_gzip_bounded(raw)
            return response.status, response_headers, raw
        except ProxySubscriptionError:
            raise
        except (OSError, ssl.SSLError, http.client.HTTPException) as error:
            last_error = error if isinstance(error, OSError) else OSError(type(error).__name__)
        finally:
            if connection:
                connection.close()
    log.warning("subscription download failed: %s", type(last_error).__name__ if last_error else "unknown")
    raise ProxySubscriptionError("订阅服务器连接失败", 502)


def download(url: str) -> bytes:
    current = url
    for redirects in range(4):
        status, headers, body = _request_once(current)
        if status in (301, 302, 303, 307, 308):
            if redirects == 3 or not headers.get("location"):
                raise ProxySubscriptionError("订阅服务器重定向次数过多", 502)
            current = urljoin(current, headers["location"])
            continue
        if status != 200:
            raise ProxySubscriptionError(f"订阅服务器返回 HTTP {status}", 502)
        return body
    raise ProxySubscriptionError("订阅服务器重定向次数过多", 502)


def _row_for_device(uid: int, device_id: str):
    return db.connect().execute("SELECT * FROM local_vpn_devices WHERE id=? AND user_id=?",
                                (device_id, uid)).fetchone()


def _device_secret(row) -> str:
    try:
        return crypto.decrypt(row["enc_socks_password"], "local_vpn_socks", row["user_id"]).decode()
    except crypto.CryptoError:
        raise ProxySubscriptionError("本机设备凭证已损坏，请重新配对", 409) from None


def _profile(row) -> DeviceProfile:
    return DeviceProfile(int(row["socks_port"]), row["socks_username"], _device_secret(row),
                         json.loads(row["server_ips_json"] or "[]"))


def snapshot(uid: int) -> dict:
    now = db.now()
    rows = db.connect().execute("""SELECT d.*,s.token_hash AS subscription_hash,s.enc_token,s.target,
        s.enabled AS subscription_enabled,s.updated_at AS subscription_updated_at,s.last_refresh_at,s.last_error
        FROM local_vpn_devices d LEFT JOIN proxy_subscriptions s ON s.device_id=d.id
        WHERE d.user_id=? ORDER BY d.created_at DESC""", (uid,)).fetchall()
    devices = []
    for row in rows:
        url = None
        if row["enc_token"] and row["subscription_enabled"]:
            try:
                token = crypto.decrypt(row["enc_token"], "proxy_subscription_token", uid).decode()
                url = _subscription_url(token, row["target"])
            except crypto.CryptoError:
                url = None
        devices.append({
            "id": row["id"], "platform": row["platform"], "status": row["status"],
            "active": row["status"] == "active", "online": bool(row["status"] == "active" and row["last_seen"]
                                                               and now - row["last_seen"] <= LOCAL_VPN_ONLINE_SECONDS),
            "port": row["socks_port"], "last_seen": row["last_seen"], "device_error": row["device_error"],
            "subscription_url": url, "target": row["target"], "enabled": bool(row["subscription_enabled"]),
            "updated_at": row["subscription_updated_at"], "last_refresh_at": row["last_refresh_at"],
            "last_error": row["last_error"],
        })
    return {"devices": devices, "platforms": sorted(PLATFORMS), "targets": sorted(TARGETS)}


def create(uid: int, source_url: str, target: str, platform: str) -> dict:
    from . import vpn  # noqa: PLC0415 - avoids circular import
    if target not in TARGETS or platform not in PLATFORMS:
        raise ProxySubscriptionError("平台或目标核心不正确")
    if not vpn._stored_cookies(uid):
        raise ProxySubscriptionError("请先登录学校 VPN", 409)
    count = db.connect().execute("SELECT COUNT(*) FROM local_vpn_devices WHERE user_id=?", (uid,)).fetchone()[0]
    if count >= 8:
        raise ProxySubscriptionError("最多保留 8 个本机设备，请先删除不再使用的设备")
    try:
        raw = download(source_url)
        parse_subscription(raw)
    except FormatError as error:
        raise ProxySubscriptionError(str(error)) from None
    now = db.now()
    device_id = secrets.token_urlsafe(12)
    token = secrets.token_urlsafe(32)
    socks_password = secrets.token_urlsafe(24)
    with db.tx() as c:
        c.execute("""INSERT INTO local_vpn_devices(
            id,user_id,token_hash,platform,socks_port,socks_username,enc_socks_password,server_ips_json,status,created_at)
            VALUES(?,?,?,?,?,?,?,?, 'pending',?)""",
                  (device_id, uid, _hash(secrets.token_urlsafe(32)), platform, LOCAL_VPN_PORT, "campus",
                   crypto.encrypt(socks_password.encode(), "local_vpn_socks", uid), "[]", now))
        c.execute("""INSERT INTO proxy_subscriptions(
            token_hash,user_id,device_id,enc_token,enc_source_url,enc_cached,target,enabled,created_at,updated_at,last_refresh_at)
            VALUES(?,?,?,?,?,?,?,1,?,?,?)""",
                  (_hash(token), uid, device_id, crypto.encrypt(token.encode(), "proxy_subscription_token", uid),
                   crypto.encrypt(source_url.encode(), "proxy_subscription_url", uid),
                   crypto.encrypt(raw, "proxy_subscription_cache", uid), target, now, now, now))
    return {"device_id": device_id, "subscription_url": _subscription_url(token, target), **_pair(uid, device_id)}


def _pair(uid: int, device_id: str) -> dict:
    row = _row_for_device(uid, device_id)
    if not row:
        raise ProxySubscriptionError("本机设备不存在", 404)
    code = secrets.token_urlsafe(32)
    device_token = secrets.token_urlsafe(32)
    now = db.now()
    with db.tx() as c:
        c.execute("UPDATE local_vpn_devices SET token_hash=? WHERE id=? AND user_id=?",
                  (_hash(device_token), device_id, uid))
        c.execute("DELETE FROM local_vpn_pairings WHERE device_id=?", (device_id,))
        c.execute("""INSERT INTO local_vpn_pairings(code_hash,user_id,device_id,enc_device_token,expires_at)
                     VALUES(?,?,?,?,?)""",
                  (_hash(code), uid, device_id, crypto.encrypt(device_token.encode(), "local_vpn_device_token", uid),
                   now + PAIR_TTL))
    result = {"pair_code": code, "expires_in": PAIR_TTL}
    if row["platform"] == "android":
        result["pair_url"] = f"nufekebiao://local-vpn?code={quote(code)}"
    else:
        result["package_url"] = f"{PUBLIC_BASE_URL}/local-vpn/package/{quote(code)}/{quote(row['platform'])}"
    return result


def pair(uid: int, device_id: str) -> dict:
    return _pair(uid, device_id)


def redeem(code: str, platform: str) -> dict:
    from . import vpn, vpn_tunnel  # noqa: PLC0415 - avoids circular import
    now = db.now()
    row = db.connect().execute("""SELECT p.*,d.platform AS wanted_platform,d.socks_port,d.socks_username,
        d.enc_socks_password,s.enc_token,s.target FROM local_vpn_pairings p
        JOIN local_vpn_devices d ON d.id=p.device_id
        LEFT JOIN proxy_subscriptions s ON s.device_id=p.device_id
        WHERE p.code_hash=?""", (_hash(code),)).fetchone()
    if not row or row["used_at"] or row["expires_at"] < now:
        raise ProxySubscriptionError("配对码已过期或已使用，请回到网站重新生成", 410)
    if row["wanted_platform"] != platform:
        raise ProxySubscriptionError("配对包平台与设备不一致")
    twfid = next((item["value"] for item in vpn._stored_cookies(row["user_id"]) if item["name"] == "TWFID"), "")
    if not twfid:
        raise ProxySubscriptionError("学校 VPN 登录态已失效，请重新登录", 409)
    try:
        vpn.validate_twfid(twfid)
    except vpn.VpnError as error:
        raise ProxySubscriptionError(str(error), error.status) from None
    try:
        device_token = crypto.decrypt(row["enc_device_token"], "local_vpn_device_token", row["user_id"]).decode()
        socks_password = crypto.decrypt(row["enc_socks_password"], "local_vpn_socks", row["user_id"]).decode()
        subscription_token = crypto.decrypt(row["enc_token"], "proxy_subscription_token", row["user_id"]).decode()
    except crypto.CryptoError:
        raise ProxySubscriptionError("配对信息已损坏，请重新生成", 409) from None
    # 先停服务器隧道，再原子认领；此后网站 VPN 请求保持直连，避免同一会话互相抢线。
    vpn_tunnel.stop(row["user_id"])
    with db.tx() as c:
        changed = c.execute("UPDATE local_vpn_pairings SET used_at=? WHERE code_hash=? AND used_at IS NULL",
                            (now, _hash(code))).rowcount
        if not changed:
            raise ProxySubscriptionError("配对码已被使用", 410)
        c.execute("UPDATE local_vpn_devices SET status='paused' WHERE user_id=? AND status='active'", (row["user_id"],))
        c.execute("""UPDATE local_vpn_devices SET status='active',last_seen=?,device_error=NULL WHERE id=?""",
                  (now, row["device_id"]))
        c.execute("UPDATE users SET webvpn_enabled=0 WHERE id=?", (row["user_id"],))
    return {
        "device_token": device_token, "device_id": row["device_id"], "twfid": twfid,
        "server": "vpn.nufe.edu.cn", "port": 443, "keep_alive_url": "https://jwxt.nufe.edu.cn/student/login",
        "socks_host": "127.0.0.1", "socks_port": row["socks_port"], "socks_username": row["socks_username"],
        "socks_password": socks_password, "subscription_url": _subscription_url(subscription_token, row["target"]),
        "heartbeat_url": f"{PUBLIC_BASE_URL}/local-vpn/heartbeat", "heartbeat_seconds": 30,
    }


def heartbeat(token: str, port: int, server_ips: list[str], error: str = "") -> dict:
    row = db.connect().execute("SELECT * FROM local_vpn_devices WHERE token_hash=?", (_hash(token),)).fetchone()
    if not row:
        return {"active": False, "reason": "设备已撤销"}
    user = db.connect().execute("SELECT webvpn_enabled,enc_webvpn_cookies FROM users WHERE id=?", (row["user_id"],)).fetchone()
    if row["status"] != "active" or not user or user["webvpn_enabled"] or not user["enc_webvpn_cookies"]:
        return {"active": False, "reason": "本站已撤销本机模式"}
    if not 1 <= port <= 65535:
        raise ProxySubscriptionError("SOCKS5 端口不正确")
    cleaned = []
    for raw in server_ips[:8]:
        try:
            ip = ipaddress.ip_address(raw)
        except ValueError:
            continue
        if ip.is_global:
            cleaned.append(str(ip))
    with db.tx() as c:
        c.execute("""UPDATE local_vpn_devices SET socks_port=?,server_ips_json=?,last_seen=?,device_error=? WHERE id=?""",
                  (port, json.dumps(cleaned), db.now(), error[:160] or None, row["id"]))
    return {"active": True, "heartbeat_seconds": 30}


def _fetch_cached(row) -> bytes:
    try:
        return crypto.decrypt(row["enc_cached"], "proxy_subscription_cache", row["user_id"])
    except crypto.CryptoError:
        raise ProxySubscriptionError("缓存订阅已损坏，请重新保存原始订阅", 409) from None


def _refresh(row) -> tuple[bytes, bool]:
    try:
        source = crypto.decrypt(row["enc_source_url"], "proxy_subscription_url", row["user_id"]).decode()
    except crypto.CryptoError:
        raise ProxySubscriptionError("原始订阅地址已损坏，请重新保存", 409) from None
    try:
        raw = download(source)
        parse_subscription(raw)
    except (ProxySubscriptionError, FormatError) as error:
        if row["enc_cached"]:
            with db.tx() as c:
                c.execute("UPDATE proxy_subscriptions SET last_error=? WHERE token_hash=?", (str(error), row["token_hash"]))
            return _fetch_cached(row), False
        if isinstance(error, ProxySubscriptionError):
            raise
        raise ProxySubscriptionError(str(error)) from None
    with db.tx() as c:
        c.execute("""UPDATE proxy_subscriptions SET enc_cached=?,last_refresh_at=?,last_error=NULL WHERE token_hash=?""",
                  (crypto.encrypt(raw, "proxy_subscription_cache", row["user_id"]), db.now(), row["token_hash"]))
    return raw, True


def render(token: str, target: str | None) -> tuple[bytes, str]:
    token_hash = _hash(token)
    with _download_lock_name(token_hash):
        row = db.connect().execute("""SELECT s.*,d.status AS device_status,d.socks_port,d.socks_username,
            d.enc_socks_password,d.server_ips_json,d.last_seen,d.user_id AS owner FROM proxy_subscriptions s
            JOIN local_vpn_devices d ON d.id=s.device_id WHERE s.token_hash=?""", (token_hash,)).fetchone()
        if not row or not row["enabled"]:
            raise ProxySubscriptionError("智能订阅已停用", 404)
        if row["device_status"] != "active" or not row["last_seen"] or db.now() - row["last_seen"] > LOCAL_VPN_ONLINE_SECONDS:
            raise ProxySubscriptionError("本机连接器未在线，请先启动并配对", 409)
        wanted = target or row["target"]
        if wanted not in TARGETS:
            raise ProxySubscriptionError("目标核心不正确")
        raw = _fetch_cached(row)
        if not row["last_refresh_at"] or db.now() - row["last_refresh_at"] > CACHE_SECONDS:
            raw, _fresh = _refresh(row)
        try:
            subscription = parse_subscription(raw)
            return render_subscription(subscription, wanted, _profile(row), CAMPUS_PROXY_DOMAINS, CAMPUS_PROXY_CIDRS)
        except FormatError as error:
            raise ProxySubscriptionError(str(error)) from None


def rotate(uid: int, device_id: str) -> dict:
    row = _row_for_device(uid, device_id)
    if not row:
        raise ProxySubscriptionError("本机设备不存在", 404)
    token = secrets.token_urlsafe(32)
    with db.tx() as c:
        changed = c.execute("""UPDATE proxy_subscriptions SET token_hash=?,enc_token=?,updated_at=? WHERE device_id=? AND user_id=?""",
                            (_hash(token), crypto.encrypt(token.encode(), "proxy_subscription_token", uid), db.now(),
                             device_id, uid)).rowcount
    if not changed:
        raise ProxySubscriptionError("智能订阅不存在", 404)
    target = db.connect().execute("SELECT target FROM proxy_subscriptions WHERE device_id=?", (device_id,)).fetchone()["target"]
    return {"subscription_url": _subscription_url(token, target)}


def remove(uid: int, device_id: str) -> None:
    with db.tx() as c:
        c.execute("DELETE FROM local_vpn_devices WHERE id=? AND user_id=?", (device_id, uid))


def package(code: str, platform: str) -> bytes:
    row = db.connect().execute("""SELECT p.expires_at,p.used_at,d.platform FROM local_vpn_pairings p
        JOIN local_vpn_devices d ON d.id=p.device_id WHERE p.code_hash=?""", (_hash(code),)).fetchone()
    if not row or row["used_at"] or row["expires_at"] < db.now() or row["platform"] != platform:
        raise ProxySubscriptionError("配对包已过期，请重新生成", 410)
    if platform == "android":
        raise ProxySubscriptionError("Android 请使用应用内配对")
    directory = ROOT / "vendor" / "localvpn" / platform
    suffix = ".exe" if platform.startswith("windows") else ""
    files = [(directory / f"localvpn{suffix}", f"localvpn{suffix}"),
             (directory / f"zju-connect{suffix}", f"zju-connect{suffix}")]
    if any(not path.is_file() for path, _name in files):
        raise ProxySubscriptionError("服务器尚未安装该平台的本机连接器", 503)
    output = BytesIO()
    with zipfile.ZipFile(output, "w", zipfile.ZIP_DEFLATED) as archive:
        for path, name in files:
            info = zipfile.ZipInfo(name)
            info.external_attr = 0o100755 << 16
            archive.writestr(info, path.read_bytes())
        pair_data = json.dumps({"code": code, "platform": platform,
                                "pair_url": f"{PUBLIC_BASE_URL}/local-vpn/pair"}, ensure_ascii=False, indent=2)
        archive.writestr("pair.json", pair_data)
        archive.writestr("使用说明.txt", "运行 localvpn 后保持窗口打开，再将网站生成的订阅导入代理客户端。\n"
                                      "配对码只能使用一次，业务流量全部在本机转发。\n")
    return output.getvalue()
