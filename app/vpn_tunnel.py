"""用户级 EasyConnect 隧道：仅在校验过 VPN 登录态后启动，并复用本地 HTTP 代理。"""
from __future__ import annotations

import atexit
import contextlib
import hashlib
import logging
import os
import socket
import subprocess
import threading
import time
from dataclasses import dataclass
from pathlib import Path

from .config import ROOT
from .core.state import preserve
from .polite import PoliteSession

log = logging.getLogger("kebiao.vpn_tunnel")

CONNECTOR = Path(os.getenv("WEBVPN_CONNECTOR_PATH", str(ROOT / "vendor" / "zju-connect")))
# zju-connect 默认靠 VPN 下发的远端 DNS 保活；学校未下发 DNS 时该保活会整体关闭。
# 显式走教务登录页后，无论是否拿到远端 DNS，连接器都会每 60 秒通过隧道发一次请求。
KEEP_ALIVE_URL = os.getenv("WEBVPN_KEEP_ALIVE_URL", "https://jwxt.nufe.edu.cn/student/login")
IDLE_SECONDS = 1800
START_TIMEOUT = 15
VERIFY_TIMEOUT = 20


class TunnelError(Exception):
    pass


class TunnelSession(PoliteSession):
    via_vpn = True

    def __init__(self, proxy: str):
        super().__init__()
        self.proxies.update({"http": proxy, "https": proxy})


@dataclass
class Tunnel:
    uid: int
    process: subprocess.Popen
    port: int
    twfid_hash: str
    started_at: float
    last_used: float


_lock: threading.RLock = preserve(globals(), "_lock", threading.RLock)
_tunnels: dict[int, Tunnel] = preserve(globals(), "_tunnels", dict)
_user_locks: dict[int, threading.RLock] = preserve(globals(), "_user_locks", dict)


def _user_lock(uid: int) -> threading.RLock:
    """同一用户的冷启动串行化，避免并发请求互相 terminate 对方刚建的隧道。"""
    with _lock:
        lock = _user_locks.get(uid)
        if lock is None:
            lock = threading.RLock()
            _user_locks[uid] = lock
        return lock


def _twfid_hash(twfid: str) -> str:
    return hashlib.sha256(twfid.encode()).hexdigest()[:16]


def _free_port() -> int:
    with socket.socket(socket.AF_INET, socket.SOCK_STREAM) as sock:
        sock.bind(("127.0.0.1", 0))
        return int(sock.getsockname()[1])


def _stop(tunnel: Tunnel) -> None:
    process = tunnel.process
    if process.poll() is None:
        process.terminate()
        try:
            process.wait(timeout=4)
        except subprocess.TimeoutExpired:
            process.kill()
            with contextlib.suppress(subprocess.TimeoutExpired):
                process.wait(timeout=2)


def stop(uid: int) -> None:
    with _lock:
        tunnel = _tunnels.pop(uid, None)
        if tunnel:
            _stop(tunnel)


def stop_all() -> None:
    with _lock:
        tunnels = list(_tunnels.values())
        _tunnels.clear()
    for tunnel in tunnels:
        _stop(tunnel)


atexit.register(stop_all)


def _alive(tunnel: Tunnel) -> bool:
    return tunnel.process.poll() is None


def _wait_port(port: int, process: subprocess.Popen) -> None:
    deadline = time.monotonic() + START_TIMEOUT
    while time.monotonic() < deadline:
        if process.poll() is not None:
            raise TunnelError("VPN 隧道进程启动失败")
        with socket.socket(socket.AF_INET, socket.SOCK_STREAM) as sock:
            sock.settimeout(0.4)
            if sock.connect_ex(("127.0.0.1", port)) == 0:
                return
        time.sleep(0.2)
    raise TunnelError("VPN 隧道启动超时")


def _start(uid: int, twfid: str) -> Tunnel:
    if not CONNECTOR.is_file() or not os.access(CONNECTOR, os.X_OK):
        raise TunnelError("服务器未安装 VPN 隧道组件")
    port = _free_port()
    socks_port = _free_port()
    args = [
        str(CONNECTOR),
        "-server", "vpn.nufe.edu.cn",
        "-port", "443",
        "-twf-id", twfid,
        "-disable-zju-config",
        "-skip-domain-resource",
        "-remote-dns-server", "auto",
        "-keep-alive-url", KEEP_ALIVE_URL,
        "-disable-multi-line",
        "-socks-bind", f"127.0.0.1:{socks_port}",
        "-http-bind", f"127.0.0.1:{port}",
        "-proxy-all",
    ]
    process = subprocess.Popen(  # noqa: S603 - hash-verified local zju-connect binary
        args,
        stdin=subprocess.DEVNULL,
        stdout=subprocess.DEVNULL,
        stderr=subprocess.DEVNULL,
        close_fds=True,
    )
    try:
        _wait_port(port, process)
    except Exception:
        process.terminate()
        try:
            process.wait(timeout=3)
        except subprocess.TimeoutExpired:
            process.kill()
        raise
    now = db_now()
    return Tunnel(uid, process, port, _twfid_hash(twfid), now, now)


def db_now() -> float:
    from . import db  # noqa: PLC0415 - keeps tunnel helper decoupled at import time
    return db.now()


def _session(tunnel: Tunnel) -> TunnelSession:
    return TunnelSession(f"http://127.0.0.1:{tunnel.port}")


def start(uid: int, twfid: str) -> None:
    """启动并用真实教务请求验证隧道；失败时抛 TunnelError。"""
    if not twfid:
        raise TunnelError("VPN 会话缺少 TWFID")
    with _user_lock(uid):
        stop(uid)
        with _lock:
            tunnel = _start(uid, twfid)
            _tunnels[uid] = tunnel
        session = _session(tunnel)
        try:
            response = session.get("https://jwxt.nufe.edu.cn/student/login",
                                   allow_redirects=False, timeout=VERIFY_TIMEOUT)
            if response.status_code >= 500:
                raise TunnelError(f"VPN 隧道返回 HTTP {response.status_code}")
        except Exception as error:
            stop(uid)
            if isinstance(error, TunnelError):
                raise
            log.warning("user %s: vpn tunnel verification failed: %s", uid, type(error).__name__)
            raise TunnelError("VPN 隧道未能访问教务系统") from None


def session(uid: int, twfid: str) -> TunnelSession:
    now = time.time()
    with _lock:
        for other_uid, other in list(_tunnels.items()):
            if other_uid != uid and now - other.last_used > IDLE_SECONDS:
                _tunnels.pop(other_uid, None)
                _stop(other)
    with _user_lock(uid):
        # 必须在用户锁内重查：等待期间另一个请求可能已经完成了冷启动。
        with _lock:
            tunnel = _tunnels.get(uid)
            wanted = _twfid_hash(twfid)
            if tunnel and (not _alive(tunnel) or tunnel.twfid_hash != wanted):
                _tunnels.pop(uid, None)
                _stop(tunnel)
                tunnel = None
        if tunnel is None:
            start(uid, twfid)
        with _lock:
            tunnel = _tunnels[uid]
            tunnel.last_used = time.time()
            return _session(tunnel)
