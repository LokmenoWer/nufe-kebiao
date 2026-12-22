"""主站到单个教务出口的 SSH 隧道、可靠投递与结果确认。"""
from __future__ import annotations

import base64
import contextlib
import http.client
import json
import logging
import secrets
import socket
import sqlite3
import subprocess
import tempfile
import threading
import time
from collections.abc import Iterator
from pathlib import Path

import requests

from . import config, crypto, db
from .core.errors import AppError
from .core.state import preserve, preserve_value

log = logging.getLogger("kebiao.node")
_stop: threading.Event = preserve(globals(), "_stop", threading.Event)
_thread: threading.Thread | None = preserve_value(globals(), "_thread", None)
_rpc_path: str = preserve_value(globals(), "_rpc_path", "")
_last_ok: float = preserve_value(globals(), "_last_ok", 0.0)
_rtt: float = preserve_value(globals(), "_rtt", 0.0)
_MAX_RESPONSE = 16 * 1024 * 1024
_BATCH = 32


class _TunnelHTTP(http.client.HTTPConnection):
    # 主站端用私有 Unix socket，防止断线时把会话送给抢占本机端口的服务。
    def connect(self) -> None:
        self.sock = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM)
        self.sock.settimeout(self.timeout)
        self.sock.connect(_rpc_path)


class _Rejected(requests.RequestException):
    """节点明确拒绝本次投递。"""


def call(action: str, data: dict, *, timeout: float = 6) -> dict:
    if not _rpc_path or not config.SCHOOL_NODE_TOKEN:
        raise requests.ConnectionError("教务节点未连接")
    conn = _TunnelHTTP("localhost", timeout=timeout)
    try:
        conn.request("POST", "/v1/" + action, json.dumps(data, ensure_ascii=False).encode(), {
            "Authorization": f"Bearer {config.SCHOOL_NODE_TOKEN}", "Content-Type": "application/json",
        })
        response = conn.getresponse()
        if response.status in (400, 413):
            raise _Rejected("节点拒绝任务格式")
        if response.status != 200:
            raise ValueError
        raw = response.read(_MAX_RESPONSE + 1)
        if len(raw) > _MAX_RESPONSE:
            raise ValueError
        result = json.loads(raw)
        if not isinstance(result, dict):
            raise ValueError
        return result
    except _Rejected:
        raise
    except (OSError, http.client.HTTPException, ValueError):
        raise requests.ConnectionError("教务节点通信失败") from None
    finally:
        conn.close()


def reserve(c: sqlite3.Connection, *, kind: str, user_id: int, plan_id: int | None,
            execute_at: float, expires_at: float, fingerprint: str, payload: dict) -> str:
    """与业务校验共用 BEGIN IMMEDIATE，先持久化唯一所有者，再允许网络操作。"""
    job_id = secrets.token_hex(16)
    encrypted = crypto.encrypt_json(payload, "dispatch-" + job_id, user_id)
    c.execute("""INSERT INTO node_dispatch(job_id,kind,user_id,plan_id,execute_at,expires_at,fingerprint,enc_payload)
                 VALUES(?,?,?,?,?,?,?,?)""",
              (job_id, kind, user_id, plan_id, execute_at, expires_at, fingerprint, encrypted))
    return job_id


def cancel(job_id: str) -> bool:
    """先拿到节点的撤销确认。即使 sent=0，也可能只是投递回执丢失。"""
    try:
        if not call("cancel", {"id": job_id}).get("cancelled"):
            return False
    except requests.RequestException:
        return False
    with db.tx() as c:
        c.execute("DELETE FROM node_dispatch WHERE job_id=?", (job_id,))
    return True


@contextlib.contextmanager
def revoke(uid: int) -> Iterator[sqlite3.Connection]:
    """先撤销远程任务，再在无新委派的事务内删除用户或清空会话。"""
    from . import node_selection  # noqa: PLC0415

    with node_selection.dispatch_lock:
        jobs = db.connect().execute("SELECT job_id FROM node_dispatch WHERE user_id=?", (uid,)).fetchall()
        if any(not cancel(job["job_id"]) for job in jobs):
            raise AppError("教务节点尚未确认停止任务，请稍后重试", 409)
        with db.tx() as c:
            if c.execute("SELECT 1 FROM node_dispatch WHERE user_id=?", (uid,)).fetchone():
                raise AppError("有新的教务计划正在下发，请稍后重试", 409)
            yield c


def _deliver(job: sqlite3.Row) -> None:
    job_id = job["job_id"]
    try:
        payload = crypto.decrypt_json(job["enc_payload"], "dispatch-" + job_id, job["user_id"])
        response = call("put", {"id": job_id, "kind": job["kind"], "execute_at": job["execute_at"],
                                "expires_at": job["expires_at"], "payload": payload})
    except (crypto.CryptoError, _Rejected):
        # 超限或损坏时不重新创建任务，按原编号向节点核对，避免一次失败挡住其他人。
        log.error("节点未能接收 %s 任务，将核对节点状态", job["kind"])
        _collect([job])
        return
    if response.get("accepted"):
        with db.tx() as c:
            c.execute("UPDATE node_dispatch SET sent=1,enc_payload=NULL WHERE job_id=?", (job_id,))


def _collect(jobs: list[sqlite3.Row]) -> None:
    from . import node_refresh, node_selection  # noqa: PLC0415

    # 主站不能因断线或收不到回执自动接管选课。只有已确认销毁/过期的任务可以收尾。
    states = call("poll", {"ids": [job["job_id"] for job in jobs]})
    for job in jobs:
        state = states.get(job["job_id"], {})
        try:
            if state.get("gone"):
                with node_selection.dispatch_lock:
                    if job["kind"] == "selection":
                        node_selection.apply(job, {"error": "节点上已无此任务，请到教务系统核对选课结果"})
                    else:
                        node_refresh.apply(job, {"error": "expired"})
            elif "result" in state:
                handler = node_selection if job["kind"] == "selection" else node_refresh
                handler.apply(job, state["result"])
            elif "progress" in state:
                node_selection.apply_progress(job, state["progress"])
        except Exception as exc:
            log.error("node %s result rejected: %s", job["kind"], type(exc).__name__)


def _acknowledge() -> None:
    ids = [r[0] for r in db.connect().execute("SELECT job_id FROM node_acks LIMIT ?", (_BATCH,))]
    if ids and call("ack", {"ids": ids}).get("ok"):
        with db.tx() as c:
            c.executemany("DELETE FROM node_acks WHERE job_id=?", [(job_id,) for job_id in ids])


def sync_once() -> None:
    from . import node_refresh, node_selection  # noqa: PLC0415

    node_selection.schedule()
    c = db.connect()
    jobs = c.execute("SELECT * FROM node_dispatch ORDER BY kind DESC, execute_at").fetchall()
    sent, pending = [], []
    for job in jobs:
        if job["kind"] == "refresh":
            user = c.execute("SELECT * FROM users WHERE id=?", (job["user_id"],)).fetchone()
            if not user or user["webvpn_enabled"] or node_refresh.fingerprint(user) != job["fingerprint"]:
                if not cancel(job["job_id"]):
                    sent.append(job)  # 可能已经执行，只收取并丢弃旧结果，绝不重新下发旧会话
                continue
        if job["sent"]:
            sent.append(job)
        else:
            pending.append(job)
    # 优先投递即将开抢的计划，其余任务不会延迟上一轮的结果回收。
    for job in pending:
        if job["kind"] == "selection":
            _deliver(job)
    for offset in range(0, len(sent), _BATCH):
        _collect(sent[offset:offset + _BATCH])
    _acknowledge()
    for job in pending:
        if job["kind"] == "refresh":
            _deliver(job)


def connected() -> bool:
    return bool(_rpc_path and db.now() - _last_ok < 20)


def status() -> dict:
    pending = dict(db.connect().execute("SELECT kind,COUNT(*) FROM node_dispatch GROUP BY kind"))
    return {"enabled": bool(config.SCHOOL_NODE_HOST), "plans": config.SCHOOL_NODE_PLANS,
            "connected": connected(),
            "last_sync_at": _last_ok or None, "rtt_ms": round(_rtt),
            "selection": pending.get("selection", 0), "refresh": pending.get("refresh", 0)}


def _sync_loop(proc: subprocess.Popen) -> None:
    global _last_ok, _rtt
    online = False
    while not _stop.is_set() and proc.poll() is None:
        try:
            start_at = time.monotonic()
            ping = call("ping", {})
            _rtt = (time.monotonic() - start_at) * 1000
            if ping.get("protocol") != 1 or abs(ping["now"] - db.now()) > 5:
                raise RuntimeError("教务节点时钟或协议异常")
            _last_ok = db.now()
            if not online:
                log.info("教务节点已连接，计划模式=%s", config.SCHOOL_NODE_PLANS)
                online = True
            if config.SCHOOL_NODE_PLANS or db.connect().execute("SELECT 1 FROM node_dispatch LIMIT 1").fetchone():
                sync_once()
        except Exception as exc:
            if online or not isinstance(exc, requests.ConnectionError):
                log.warning("教务节点同步失败 %s", type(exc).__name__)
            online = False
        _stop.wait(1 if config.SCHOOL_NODE_PLANS else 5)


@contextlib.contextmanager
def tunnel() -> Iterator[subprocess.Popen]:
    global _rpc_path
    with tempfile.TemporaryDirectory(prefix="kebiao-") as directory:
        folder = Path(directory)
        key = folder / "identity"
        key.write_bytes(base64.b64decode(config.SCHOOL_NODE_SSH_KEY))
        key.chmod(0o600)
        known = folder / "known_hosts"
        known.write_text(f"{config.SCHOOL_NODE_HOST} ssh-ed25519 {config.SCHOOL_NODE_HOST_KEY}\n")
        path = str(folder / "control.sock")
        cmd = ["/usr/bin/ssh", "-F", "/dev/null", "-NT", "-i", str(key),
               "-o", "BatchMode=yes", "-o", "IdentitiesOnly=yes", "-o", "ExitOnForwardFailure=yes",
               "-o", "StrictHostKeyChecking=yes", "-o", f"UserKnownHostsFile={known}",
               "-o", "GlobalKnownHostsFile=/dev/null", "-o", "ConnectTimeout=8",
               "-o", "ServerAliveInterval=10", "-o", "ServerAliveCountMax=2",
               "-D", "127.0.0.1:18972", "-L", f"{path}:127.0.0.1:18971",
               f"kebiao-bridge@{config.SCHOOL_NODE_HOST}"]
        with subprocess.Popen(cmd, stdin=subprocess.DEVNULL, env={"PATH": "/usr/bin:/bin"}) as proc:  # noqa: S603
            _rpc_path = path
            try:
                yield proc
            finally:
                _rpc_path = ""
                proc.terminate()
                try:
                    proc.wait(timeout=2)
                except subprocess.TimeoutExpired:
                    proc.kill()


def _run() -> None:
    while not _stop.is_set():
        try:
            with tunnel() as proc:
                _sync_loop(proc)
        except OSError as exc:
            log.error("教务隧道启动失败 %s", type(exc).__name__)
        if not _stop.is_set():
            log.warning("教务隧道已断开，稍后重连")
            _stop.wait(3)


def start() -> None:
    global _thread
    if not config.SCHOOL_NODE_HOST or (_thread and _thread.is_alive()):
        return
    _stop.clear()
    _thread = threading.Thread(target=_run, name="school-node", daemon=True)
    _thread.start()


def stop() -> None:
    _stop.set()
    if _thread:
        _thread.join(timeout=4)
