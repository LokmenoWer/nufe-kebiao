"""独立教务节点，在回环地址接收主站的 SSH 转发，离线时继续执行已落库计划。"""
from __future__ import annotations

import hmac
import logging
import math
import re
import sqlite3
import threading
from collections.abc import AsyncIterator
from contextlib import asynccontextmanager

import uvicorn
from fastapi import FastAPI, HTTPException, Request
from starlette.concurrency import run_in_threadpool

from . import config, course_selection, crypto, db, node_probe, node_refresh, node_selection, polite

log = logging.getLogger("kebiao.worker")
_stop = threading.Event()
_RETENTION = 86400
_ID = re.compile("[a-f0-9]{32}")
_MAX_BODY = 4 * 1024 * 1024


def _check_id(value: str) -> str:
    if not isinstance(value, str) or not _ID.fullmatch(value):
        raise ValueError
    return value


def _expired(kind: str) -> dict:
    if kind == "refresh":
        return {"error": "expired"}
    return {"error": "节点任务已过期或结果不可用，请到教务系统核对选课结果"}


def _finish(c: sqlite3.Connection, job_id: str, result: dict) -> None:
    encrypted = crypto.encrypt_json(result, "result-" + job_id, 0)
    c.execute("""UPDATE node_jobs SET enc_payload=NULL,state='done',enc_result=?,finished_at=?,local_id=NULL
                 WHERE job_id=?""", (encrypted, db.now(), job_id))


def put(data: dict) -> dict:
    job_id, kind = _check_id(data["id"]), data["kind"]
    at, end, payload = data["execute_at"], data["expires_at"], data["payload"]
    if kind not in ("refresh", "selection") or not all(math.isfinite(t) for t in (at, end)):
        raise ValueError
    if not isinstance(payload, dict) or not isinstance(payload.get("cookies"), list):
        raise ValueError
    with db.tx() as c:
        if c.execute("SELECT 1 FROM node_jobs WHERE job_id=?", (job_id,)).fetchone():
            # 投递回执丢失或撤销先到，均不允许重建任务。
            return {"accepted": True}
        encrypted = crypto.encrypt_json(payload, "job-" + job_id, 0) if kind == "refresh" else None
        c.execute("""INSERT INTO node_jobs(job_id,kind,execute_at,expires_at,enc_payload,state)
                     VALUES(?,?,?,?,?,'waiting')""", (job_id, kind, at, end, encrypted))
        if end <= db.now():
            _finish(c, job_id, _expired(kind))
        elif kind == "selection":
            if payload["fields"]["end_at"] != end:
                raise ValueError
            node_selection.install(c, job_id, payload)
    return {"accepted": True}


def cancel(job_id: str) -> dict:
    with db.tx() as c:
        job = c.execute("SELECT * FROM node_jobs WHERE job_id=?", (job_id,)).fetchone()
        if not job:
            now = db.now()
            c.execute("""INSERT INTO node_jobs(job_id,kind,execute_at,expires_at,state,finished_at)
                         VALUES(?,'cancelled',?,?,'cancelled',?)""", (job_id, now, now, now))
            return {"cancelled": True}
        if job["state"] == "cancelled":
            return {"cancelled": True}
        if job["state"] != "waiting":
            return {"cancelled": False}
        if job["kind"] == "selection" and not node_selection.cancel(c, job["local_id"]):
            return {"cancelled": False}
        c.execute("""UPDATE node_jobs SET state='cancelled',finished_at=?,local_id=NULL,enc_payload=NULL
                     WHERE job_id=?""", (db.now(), job_id))
        return {"cancelled": True}


def _purge_released(c: sqlite3.Connection, job_id: str, local_id: int) -> None:
    if node_selection.purge_released(c, local_id):
        c.execute("UPDATE node_jobs SET local_id=NULL WHERE job_id=?", (job_id,))


def withdraw(job_id: str) -> dict:
    """只有节点确认已放弃执行权，主站或本地助手才能接手同一份计划。"""
    with db.tx() as c:
        job = c.execute("SELECT * FROM node_jobs WHERE job_id=?", (job_id,)).fetchone()
        if not job:
            # 投递可能仍在路上。先占住任务号，防止后到的 put 再次创建计划。
            now = db.now()
            c.execute("""INSERT INTO node_jobs(job_id,kind,execute_at,expires_at,state,finished_at)
                         VALUES(?,'selection',?,?,'released',?)""", (job_id, now, now, now))
            return {"released": True}
        if job["state"] == "released":
            return {"released": True}
        if job["kind"] != "selection" or job["state"] != "waiting":
            return {"released": False}
        if not node_selection.withdraw(c, job["local_id"]):
            return {"released": False}
        c.execute("UPDATE node_jobs SET state='released',finished_at=? WHERE job_id=?", (db.now(), job_id))
        # 若预热线程尚未退出，暂留临时用户，避免新的计划复用其行号。
        _purge_released(c, job_id, job["local_id"])
        return {"released": True}


def _poll(job_id: str) -> dict:
    job = db.connect().execute("SELECT * FROM node_jobs WHERE job_id=?", (job_id,)).fetchone()
    if not job or job["state"] in ("ack", "cancelled"):
        return {"gone": True}
    if job["state"] == "released":
        return {"released": True}
    if job["state"] == "done":
        return {"result": crypto.decrypt_json(job["enc_result"], "result-" + job_id, 0)}
    if job["kind"] == "selection":
        progress = node_selection.progress(job["local_id"])
        if progress:
            return {"progress": progress}
        if probe := node_probe.read(job_id):
            return {"probe": probe}
    return {}


def dispatch(action: str, data: dict) -> dict:
    if action == "ping":
        return {"protocol": 1, "now": db.now(), "cooldown": polite.cooldown_remaining()}
    if action == "acquire":
        return polite.remote_acquire(data)
    if action == "release":
        return polite.remote_release(data)
    if action == "put":
        return put(data)
    if action == "cancel":
        return cancel(_check_id(data["id"]))
    if action == "withdraw":
        return withdraw(_check_id(data["id"]))
    if action not in ("poll", "ack") or not isinstance(data["ids"], list) or len(data["ids"]) > 32:
        raise ValueError
    ids = [_check_id(key) for key in data["ids"]]
    if action == "poll":
        # 保持任务与临时用户的读取一致，避免收尾后临时用户行号被另一份计划复用。
        with db.tx():
            return {key: _poll(key) for key in ids}
    with db.tx() as c:
        c.executemany("UPDATE node_jobs SET state='ack',enc_result=NULL WHERE job_id=? AND state='done'",
                      [(key,) for key in ids])
    return {"ok": True}


def refresh_once() -> bool:
    now = db.now()
    with db.tx() as c:
        job = c.execute("""SELECT * FROM node_jobs WHERE kind='refresh' AND state='waiting'
                           AND execute_at<=? ORDER BY execute_at,rowid LIMIT 1""", (now,)).fetchone()
        if not job:
            return False
        job_id = job["job_id"]
        if job["expires_at"] <= now:
            _finish(c, job_id, _expired("refresh"))
            return True
        c.execute("UPDATE node_jobs SET state='running' WHERE job_id=?", (job_id,))
    try:
        payload = crypto.decrypt_json(job["enc_payload"], "job-" + job_id, 0)
        result = node_refresh.execute(payload)
    except polite.UpstreamYield:
        with db.tx() as c:
            c.execute("UPDATE node_jobs SET state='waiting',execute_at=? WHERE job_id=?",
                      (db.now() + max(1.0, polite.cooldown_remaining()), job_id))
        return False
    except Exception as exc:
        log.warning("节点刷新失败 %s", type(exc).__name__)
        result = {"error": "failed"}
    with db.tx() as c:
        _finish(c, job_id, result)
    return True


def harvest() -> None:
    """只依赖本机时钟与 SQLite。主站离线也要收尾、移除临时用户的会话。"""
    rows = db.connect().execute(
        "SELECT job_id,local_id FROM node_jobs WHERE kind='selection' AND state='waiting'"
    ).fetchall()
    for row in rows:
        with db.tx() as c:
            if not c.execute("SELECT 1 FROM node_jobs WHERE job_id=? AND state='waiting'", (row["job_id"],)).fetchone():
                continue
            result = node_selection.result(row["local_id"])
            if result is not None:
                _finish(c, row["job_id"], result)
                c.execute("DELETE FROM users WHERE id=?", (row["local_id"],))
    now = db.now()
    with db.tx() as c:
        released = c.execute(
            "SELECT job_id,local_id FROM node_jobs WHERE state='released' AND local_id IS NOT NULL"
        ).fetchall()
        for row in released:
            _purge_released(c, row["job_id"], row["local_id"])
        c.execute("UPDATE node_jobs SET enc_result=NULL,state='ack' WHERE state='done' AND finished_at<?",
                  (now - _RETENTION,))
        c.execute("""DELETE FROM node_jobs WHERE state IN ('ack','cancelled','released')
                     AND local_id IS NULL AND finished_at<? AND expires_at<?""", (now - _RETENTION, now))


def _loop(refresh: bool) -> None:
    while not _stop.is_set():
        try:
            if refresh:
                if refresh_once():
                    continue
            else:
                harvest()
        except Exception as exc:
            log.error("节点调度出错 %s", type(exc).__name__)
        _stop.wait(0.5)


def _probe_loop() -> None:
    while not _stop.is_set():
        try:
            node_probe.run_once()
        except Exception as exc:
            log.warning("节点开抢预检失败 %s", type(exc).__name__)
        _stop.wait(1)


@asynccontextmanager
async def _lifespan(_app: FastAPI) -> AsyncIterator[None]:
    if not config.SCHOOL_NODE_WORKER or not config.SCHOOL_NODE_TOKEN:
        raise RuntimeError("节点必须使用独立环境与数据库")
    db.init()
    node_selection.recover()
    with db.tx() as c:
        # 刷新是只读操作，中断后仍在时间窗内即可重新抓取。
        c.execute("UPDATE node_jobs SET state='waiting' WHERE kind='refresh' AND state='running'")
    _stop.clear()
    course_selection.start()
    threads = [threading.Thread(target=_loop, args=(refresh,), daemon=True) for refresh in (False, True)]
    threads.append(threading.Thread(target=_probe_loop, name="node-probe", daemon=True))
    for t in threads:
        t.start()
    try:
        yield
    finally:
        _stop.set()
        course_selection.stop()
        for t in threads:
            t.join(timeout=2)


app = FastAPI(lifespan=_lifespan, docs_url=None, redoc_url=None, openapi_url=None)


@app.post("/v1/{action}")
async def rpc(action: str, request: Request) -> dict:
    auth = request.headers.get("Authorization", "").encode()
    if not config.SCHOOL_NODE_TOKEN or not hmac.compare_digest(auth, f"Bearer {config.SCHOOL_NODE_TOKEN}".encode()):
        raise HTTPException(403)
    if not 0 < int(request.headers.get("content-length", "0")) <= _MAX_BODY:
        raise HTTPException(413)
    try:
        data = await request.json()
        if not isinstance(data, dict):
            raise ValueError
        return await run_in_threadpool(dispatch, action, data)
    except (ValueError, TypeError, KeyError, OverflowError):
        raise HTTPException(400) from None
    except Exception as exc:
        log.error("节点请求失败 %s", type(exc).__name__)
        raise HTTPException(503) from None


if __name__ == "__main__":
    uvicorn.run(app, host="127.0.0.1", port=18971, workers=1, access_log=False, proxy_headers=False)
