"""抢课委派。主站的 node_dispatch 行独占执行权，节点使用自己的选课表和执行器。"""

from __future__ import annotations

import hashlib
import logging
import sqlite3
import threading
from collections.abc import Iterator
from contextlib import contextmanager

import requests

from . import config, crypto, db, node_alerts, node_client, service
from . import course_selection as cs
from .core.state import preserve
from .selection import store
from .selection.models import MAX_EVENTS, SelectionError

log = logging.getLogger("kebiao.node.selection")

LEAD_SECONDS = 300
# 先持锁再打开写事务。撤回的 RPC 期间不能持有 SQLite 写锁。
dispatch_lock = preserve(globals(), "dispatch_lock", threading.RLock)
_PLAN_FIELDS = (
    "student_assoc", "turn_id", "semester_id", "start_at", "trigger_at", "end_at", "attempts",
    "selected_lesson_id", "selected_lesson_ids", "result_text", "last_error", "next_attempt_at",
    "pending_lesson_id", "pending_request_id", "pending_operation", "monitor_started",
    "recovery_lesson_id", "race_uncertain",
)
_TERMINAL = ("success", "failed", "monitoring")


def _fingerprint(row: sqlite3.Row) -> str:
    # 重新保存时会重新生成随机 nonce，即使 ID、选课批次与志愿全部相同，也能区分两次提交。
    return hashlib.sha256(row["payload_json"]).hexdigest()


def _matches(fingerprint: str, row: sqlite3.Row) -> bool:
    return fingerprint.partition(":")[0] == _fingerprint(row)


def delegated(c: sqlite3.Connection, plan_id: int) -> bool:
    return c.execute(
        "SELECT 1 FROM node_dispatch WHERE kind='selection' AND plan_id=?", (plan_id,),
    ).fetchone() is not None


@contextmanager
def edit(uid: int, *, turn_id: int | None = None, plan_id: int | None = None) -> Iterator[sqlite3.Connection]:
    """撤回后才允许改动。即便节点暂时失联，也不能把原计划当作已经取消。"""
    query = """SELECT d.job_id, d.fingerprint, d.sent, p.payload_json FROM node_dispatch d
               JOIN selection_plans p ON p.id=d.plan_id AND p.user_id=d.user_id
               WHERE d.kind='selection' AND d.user_id=? AND (p.id=? OR p.turn_id=?)"""
    args = (uid, plan_id, turn_id)
    job = db.connect().execute(query, args).fetchone()
    # 不在网络等待期间阻塞其他账号的助手认领与心跳。
    if job and (not _matches(job["fingerprint"], job) or
                (job["sent"] != node_client.UNSENT and not node_client.confirm_cancel(job["job_id"]))):
        raise SelectionError("抢课节点已开始执行或暂时无法确认撤回，请稍后查看计划结果", 409)
    with dispatch_lock, db.tx() as c:
        current = c.execute(query, args).fetchone()
        if current:
            if (not job or job["job_id"] != current["job_id"] or
                    (job["sent"] == node_client.UNSENT and current["sent"] != node_client.UNSENT)):
                raise SelectionError("抢课计划正在下发，请稍后重试", 409)
            c.execute("DELETE FROM node_dispatch WHERE job_id=?", (job["job_id"],))
            c.execute(
                """UPDATE selection_plans SET status='scheduled',executor=NULL WHERE user_id=? AND (id=? OR turn_id=?)
                   AND status='running' AND payload_json=? AND (executor='node' OR executor IS NULL)""",
                (*args, job["payload_json"]),
            )
        yield c


def reserve(c: sqlite3.Connection, plan_id: int, now: float) -> bool:
    """与主站和助手认领共用写事务。同一时刻只有一个执行方能成功。"""
    if not node_client.connected():
        return False
    row = c.execute(
        """SELECT p.*, u.selection_assistant_last_seen, u.selection_assistant_features, u.enc_cookies
           FROM selection_plans p JOIN users u ON u.id=p.user_id
           WHERE p.id=? AND p.status='scheduled' AND u.webvpn_enabled=0 AND p.direct_backup=0
           AND p.start_at<=? AND p.end_at>?""",
        (plan_id, now + LEAD_SECONDS, now),
    ).fetchone()
    if not row or delegated(c, plan_id) or cs._assistant_covers_plan(row, now):
        return False
    plan = store.decrypt_payload(row)
    if store.is_monitoring(row, plan):
        return False
    cookies = service.app_cookies(service._decode_cookies(row["user_id"], row["enc_cookies"]))
    if not cookies:
        return False
    node_client.reserve(
        c, kind="selection", user_id=row["user_id"], plan_id=plan_id,
        execute_at=max(now, row["start_at"] - cs.PREPARE_SECONDS), expires_at=row["end_at"],
        fingerprint=_fingerprint(row) + ":" + hashlib.sha256(row["enc_cookies"]).hexdigest(),
        payload={
            "plan": plan, "cookies": cookies, "pending": store.race_pending(plan_id),
            "fields": {key: row[key] for key in _PLAN_FIELDS},
        },
    )
    return True


def _release(job: sqlite3.Row, *, unsent: bool) -> bool:
    # 仅凭主站的过期快照不能判断任务是否进入网络。和 _deliver 的状态变更互斥。
    with dispatch_lock, db.tx() as c:
        if not _owned(c, job):
            return False
        if not c.execute("DELETE FROM node_dispatch WHERE job_id=? AND (?=0 OR sent=?)",
                         (job["job_id"], int(unsent), node_client.UNSENT)).rowcount:
            return False
        c.execute(
            """UPDATE selection_plans SET status='scheduled', executor=NULL, direct_backup=1,
               attempts=CASE WHEN status='running' THEN MAX(0,attempts-1) ELSE attempts END,
               started_at=NULL,updated_at=? WHERE id=?""", (db.now(), job["plan_id"]),
        )
    return True


def accept_release(job: sqlite3.Row) -> bool:
    """节点已持久化撤回凭据，允许主站在撤回回执丢失后通过 poll 恢复。"""
    if not _release(job, unsent=False):
        return False
    node_alerts.clear(f"selection:{job['plan_id']}")
    return True


def _withdraw(job: sqlite3.Row) -> bool:
    if job["sent"] == node_client.UNSENT and _release(job, unsent=True):
        return True
    try:
        reply = node_client.call("withdraw", {"id": job["job_id"]}, timeout=1.0)
    except requests.RequestException:
        node_alerts.report(f"selection:{job['plan_id']}", "节点撤回未确认，保留原执行方，等待核对", critical=True)
        return False
    return reply.get("released") is True and accept_release(job)


def yield_preparing(c: sqlite3.Connection, row: sqlite3.Row) -> bool:
    """本地助手可接手主站尚未提交的预热，释放后旧线程无法通过开抢时的写入检查。"""
    return c.execute(
        """UPDATE selection_plans SET status='scheduled',executor=NULL,started_at=NULL,
           attempts=MAX(0,attempts-1),updated_at=? WHERE id=? AND payload_json=?
           AND status='running' AND executor='preparing' AND started_at=? AND attempts=?""",
        (db.now(), row["id"], row["payload_json"], row["started_at"], row["attempts"]),
    ).rowcount == 1


def prefer_local(uid: int) -> None:
    now = db.now()
    rows = db.connect().execute(
        """SELECT p.*,u.selection_assistant_last_seen,u.selection_assistant_features,
                  d.job_id,d.plan_id,d.fingerprint,d.sent
           FROM selection_plans p JOIN users u ON u.id=p.user_id
           LEFT JOIN node_dispatch d ON d.plan_id=p.id AND d.kind='selection'
           WHERE p.user_id=? AND p.status IN ('scheduled','running') AND p.end_at>?
             AND (d.job_id IS NOT NULL OR p.executor='preparing') ORDER BY p.start_at""",
        (uid, now),
    ).fetchall()
    for row in rows:
        if not cs._assistant_covers_plan(row, now):
            continue
        if row["job_id"]:
            if _matches(row["fingerprint"], row):
                _withdraw(row)
        else:
            with dispatch_lock, db.tx() as c:
                yield_preparing(c, row)


_DISCONNECTED = "已下发计划暂时失联，等待节点回报，避免重复提交"


def clear_disconnect(job: sqlite3.Row) -> None:
    node_alerts.clear(f"selection:{job['plan_id']}", matching=_DISCONNECTED)


def check_dispatches(now: float) -> None:
    """从抢课调度器执行，完全不等待 SSH 或 RPC，同步线程卡住也能接管未发出的计划。"""
    connected = node_client.connected()
    rows = db.connect().execute(
        """SELECT p.id,p.start_at,d.* FROM selection_plans p
           LEFT JOIN node_dispatch d ON d.plan_id=p.id AND d.kind='selection'
           WHERE p.status IN ('scheduled','running') OR (p.status='failed' AND p.finished_at>?)""",
        (now - 300,),
    ).fetchall()
    node_alerts.retain_plans({r["id"] for r in rows})
    for job in rows:
        if not job["job_id"]:
            continue
        key = f"selection:{job['id']}"
        if job["sent"] == node_client.UNSENT:
            if (not connected or job["start_at"] <= now + cs.PREPARE_SECONDS - 2) and _release(job, unsent=True):
                node_alerts.report(key, "节点计划未发出，已收回，优先等待本地助手，主站直连备用")
        elif not connected:
            node_alerts.report(key, _DISCONNECTED, critical=True)


_PROBE_MESSAGES = {
    "ok": "教务会话可用", "slow": "节点访问教务系统较慢", "session": "节点教务会话不可用",
    "network": "节点访问教务系统失败", "cooldown": "教务系统要求暂停，等待恢复",
}


def observe_probe(job: sqlite3.Row, probe: dict) -> None:
    code = probe.get("code")
    if code not in _PROBE_MESSAGES or not _owned(db.connect(), job):
        return
    key = f"selection:{job['plan_id']}"
    message = _PROBE_MESSAGES[code]
    node_alerts.record_probe(code == "ok", probe.get("latency_ms"), message, checked_at=probe.get("checked_at"))
    if code == "ok":
        node_alerts.clear(key)
    elif code == "cooldown":
        node_alerts.report(key, message)
    elif _withdraw(job):
        node_alerts.report(key, message + "，已撤回，优先等待本地助手，主站直连备用")
    elif _owned(db.connect(), job):
        node_alerts.report(key, message + "，撤回未确认，保留原执行方", critical=True)


def schedule() -> None:
    if not config.SCHOOL_NODE_PLANS or not node_client.connected():
        return
    now = db.now()
    rows = db.connect().execute(
        """SELECT p.*, d.job_id,d.fingerprint,d.sent,d.plan_id,u.webvpn_enabled,u.selection_assistant_last_seen,
                  u.selection_assistant_features
           FROM selection_plans p JOIN users u ON u.id=p.user_id
           LEFT JOIN node_dispatch d ON d.kind='selection' AND d.plan_id=p.id
           WHERE p.status IN ('scheduled','running') AND p.start_at<=? AND p.end_at>? AND u.enc_cookies IS NOT NULL
           AND ((d.job_id IS NULL AND p.status='scheduled' AND p.direct_backup=0 AND u.webvpn_enabled=0)
             OR (d.job_id IS NOT NULL AND (u.webvpn_enabled=1 OR u.selection_assistant_last_seen>=?)))
           ORDER BY p.start_at,p.id""",
        (now + LEAD_SECONDS, now, now - cs.ASSISTANT_ONLINE_SECONDS),
    ).fetchall()
    for row in rows:
        try:
            if row["webvpn_enabled"] or cs._assistant_covers_plan(row, now):
                if row["job_id"] and _matches(row["fingerprint"], row):
                    _withdraw(row)
                continue
            if not row["job_id"]:
                with dispatch_lock, db.tx() as c:
                    reserve(c, row["id"], db.now())
        except SelectionError:
            log.warning("selection plan=%s unreadable", row["id"])


def _save_pending(c: sqlite3.Connection, plan_id: int, pending: dict) -> None:
    c.execute("DELETE FROM selection_race_pending WHERE plan_id=?", (plan_id,))
    c.executemany(
        "INSERT INTO selection_race_pending(plan_id,lesson_id,request_id) VALUES(?,?,?)",
        ((plan_id, int(lesson), request) for lesson, request in pending.items()),
    )


def install(c: sqlite3.Connection, job_id: str, payload: dict) -> None:
    """节点为每个计划创建独立临时用户。学校密码、站点密钥、真实学号均无需同步。"""
    now = db.now()
    uid = c.execute(
        "INSERT INTO users(student_id,created_at) VALUES(?,?)", (f"node-selection-{job_id}", now),
    ).lastrowid
    if uid is None:
        raise RuntimeError("节点临时用户创建失败")
    c.execute("UPDATE users SET enc_cookies=? WHERE id=?",
              (crypto.encrypt_json(payload["cookies"], "cookies", uid), uid))
    plan_id = c.execute(
        """INSERT INTO selection_plans(
               user_id,student_assoc,turn_id,semester_id,start_at,trigger_at,end_at,payload_json,attempts,
               selected_lesson_id,selected_lesson_ids,result_text,last_error,created_at,updated_at,
               next_attempt_at,pending_lesson_id,pending_request_id,pending_operation,monitor_started,
               recovery_lesson_id,race_uncertain)
           VALUES(:uid,:student_assoc,:turn_id,:semester_id,:start_at,:trigger_at,:end_at,:encrypted,:attempts,
               :selected_lesson_id,:selected_lesson_ids,:result_text,:last_error,:now,:now,
               :next_attempt_at,:pending_lesson_id,:pending_request_id,:pending_operation,:monitor_started,
               :recovery_lesson_id,:race_uncertain)""",
        {"trigger_at": None, **payload["fields"], "uid": uid, "now": now,
         "encrypted": crypto.encrypt_json(payload["plan"], "selection_plan", uid)},
    ).lastrowid
    if plan_id is None:
        raise RuntimeError("节点计划创建失败")
    _save_pending(c, plan_id, payload["pending"])
    c.execute("UPDATE node_jobs SET local_id=? WHERE job_id=?", (uid, job_id))


def recover() -> None:
    """仅在节点进程启动时调用。保留尝试次数和学校请求编号，执行器会先核对或续查。"""
    with db.tx() as c:
        c.execute(
            """UPDATE selection_plans SET status='scheduled'
               WHERE status='running' AND user_id IN
               (SELECT local_id FROM node_jobs WHERE kind='selection' AND state='waiting')"""
        )


def withdraw(c: sqlite3.Connection, local_id: int) -> bool:
    """节点与开抢动作在同一写锁上竞争。已提交、恢复中或无法判断的任务绝不交给另一端。"""
    return c.execute(
        """UPDATE selection_plans SET status='cancelled',executor=NULL WHERE user_id=? AND (
             (status='scheduled' AND started_at IS NULL AND attempts=0) OR
             (status='running' AND executor='preparing' AND attempts=1))
           AND pending_request_id IS NULL AND pending_lesson_id IS NULL AND recovery_lesson_id IS NULL
           AND race_uncertain=0 AND selected_lesson_id IS NULL AND selected_lesson_ids='[]'
           AND NOT EXISTS (SELECT 1 FROM selection_race_pending WHERE plan_id=selection_plans.id)""",
        (local_id,),
    ).rowcount == 1


def purge_released(c: sqlite3.Connection, local_id: int) -> bool:
    row = c.execute("SELECT id,status FROM selection_plans WHERE user_id=?", (local_id,)).fetchone()
    if not row:
        return True
    if row["status"] != "cancelled" or row["id"] in cs._inflight:
        return False
    c.execute("DELETE FROM users WHERE id=?", (local_id,))
    return True


def cancel(c: sqlite3.Connection, local_id: int) -> bool:
    row = c.execute("SELECT id FROM selection_plans WHERE user_id=?", (local_id,)).fetchone()
    if not row or row["id"] in cs._inflight:
        return False
    return c.execute(
        """DELETE FROM users WHERE id=? AND EXISTS (
               SELECT 1 FROM selection_plans p WHERE p.user_id=users.id AND p.status='scheduled'
               AND (p.started_at IS NULL OR p.next_attempt_at IS NOT NULL) AND p.pending_request_id IS NULL
               AND NOT EXISTS (SELECT 1 FROM selection_race_pending WHERE plan_id=p.id))""",
        (local_id,),
    ).rowcount == 1


def _local_plan(local_id: int) -> sqlite3.Row | None:
    return db.connect().execute("SELECT * FROM selection_plans WHERE user_id=?", (local_id,)).fetchone()


def progress(local_id: int) -> dict | None:
    row = _local_plan(local_id)
    if not row or row["status"] in _TERMINAL or row["started_at"] is None:
        return None
    return {key: row[key] for key in (
        "status", "attempts", "started_at", "updated_at", "next_attempt_at", "last_error", "result_text",
        "selected_lesson_id", "selected_lesson_ids",
    )}


def result(local_id: int) -> dict | None:
    row = _local_plan(local_id)
    if not row:
        return {"error": "节点未找到原计划，请到教务系统核对选课结果"}
    if row["status"] not in _TERMINAL or row["id"] in cs._inflight:
        return None
    # monitoring 属于本地助手，节点不接管第一志愿监控和自动换课。
    return {
        "fields": {key: row[key] for key in (*_PLAN_FIELDS, "status", "started_at", "finished_at", "updated_at")},
        "pending": store.race_pending(row["id"]),
        "events": store.load_events(row["id"]),
        "cookies": service.app_cookies(service._stored_cookies(local_id)),
    }


def _owned(c: sqlite3.Connection, job: sqlite3.Row) -> bool:
    row = c.execute(
        """SELECT p.payload_json FROM node_dispatch d JOIN selection_plans p
               ON p.id=d.plan_id AND p.user_id=d.user_id
           WHERE d.kind='selection' AND d.job_id=? AND d.plan_id=? AND d.user_id=?
           AND p.status IN ('scheduled','running')""",
        (job["job_id"], job["plan_id"], job["user_id"]),
    ).fetchone()
    return bool(row and _matches(job["fingerprint"], row))


def apply_progress(job: sqlite3.Row, progress: dict) -> None:
    if progress.get("status") not in ("running", "scheduled"):
        return
    with db.tx() as c:
        if _owned(c, job):
            c.execute(
                """UPDATE selection_plans SET status=:status,executor='node',attempts=:attempts,started_at=:started_at,
                       updated_at=:updated_at, next_attempt_at=:next_attempt_at, last_error=:last_error,
                       result_text=:result_text, selected_lesson_id=:selected_lesson_id,
                       selected_lesson_ids=:selected_lesson_ids
                   WHERE id=:id AND (attempts<:attempts OR (attempts=:attempts AND updated_at<:updated_at))""",
                {**progress, "id": job["plan_id"]},
            )


def _save_events(c: sqlite3.Connection, plan_id: int, events: list[dict]) -> None:
    c.executemany(
        """INSERT INTO selection_events(plan_id,lesson_id,stage,outcome,message,request_id,created_at)
           VALUES(:id,:lesson_id,:stage,:status,:message,:request_id,:time)""",
        ({**event, "id": plan_id} for event in events[-MAX_EVENTS:]),
    )
    c.execute(
        """DELETE FROM selection_events WHERE plan_id=? AND id NOT IN (
               SELECT id FROM selection_events WHERE plan_id=? ORDER BY id DESC LIMIT ?)""",
        (plan_id, plan_id, MAX_EVENTS * 2),
    )


def _save_cookies(c: sqlite3.Connection, job: sqlite3.Row, result: dict) -> None:
    uid = job["user_id"]
    current = c.execute("SELECT enc_cookies FROM users WHERE id=?", (uid,)).fetchone()["enc_cookies"]
    if current and hashlib.sha256(current).hexdigest() == job["fingerprint"].partition(":")[2]:
        cookies = service.app_cookies(result.get("cookies"))
        if cookies and cookies != service.app_cookies(service._decode_cookies(uid, current)):
            c.execute("UPDATE users SET enc_cookies=? WHERE id=?",
                      (crypto.encrypt_json(cookies, "cookies", uid), uid))


def apply(job: sqlite3.Row, result: dict) -> bool:
    """终态写入和释放执行权同事务完成，重复收取、取消后迟到、账号 ID 重用均不覆盖新计划。"""
    with db.tx() as c:
        if _owned(c, job):
            key = f"selection:{job['plan_id']}"
            fields = result.get("fields", {})
            if result.get("error"):
                now = db.now()
                node_alerts.report(key, "节点未能返回完整选课结果，请到教务系统核对", critical=True)
                c.execute(
                    """UPDATE selection_plans SET status='failed',executor='node',updated_at=?,finished_at=?,
                           next_attempt_at=NULL,last_error=? WHERE id=?""",
                    (now, now, str(result["error"])[:500], job["plan_id"]),
                )
            elif fields.get("status") in _TERMINAL:
                c.execute(
                    """UPDATE selection_plans SET status=:status,executor='node',attempts=:attempts,trigger_at=:trigger_at,
                           selected_lesson_id=:selected_lesson_id,selected_lesson_ids=:selected_lesson_ids,
                           result_text=:result_text,last_error=:last_error,started_at=:started_at,
                           finished_at=:finished_at,updated_at=:updated_at,next_attempt_at=:next_attempt_at,
                           pending_lesson_id=:pending_lesson_id,pending_request_id=:pending_request_id,
                           pending_operation=:pending_operation,monitor_started=:monitor_started,
                           recovery_lesson_id=:recovery_lesson_id,race_uncertain=:race_uncertain
                       WHERE id=:id""",
                    {"trigger_at": None, **fields, "id": job["plan_id"]},
                )
                if fields["status"] == "failed":
                    node_alerts.report(key, "节点抢课未成功，请查看计划详情并核对教务系统")
                else:
                    node_alerts.clear(key)
                _save_pending(c, job["plan_id"], result["pending"])
                _save_events(c, job["plan_id"], result["events"])
                _save_cookies(c, job, result)
                if fields["status"] in ("success", "monitoring") or fields["selected_lesson_ids"] != "[]":
                    service.request_refresh(job["user_id"], "节点抢课结果", conn=c)
            else:
                return False
        c.execute("DELETE FROM node_dispatch WHERE job_id=?", (job["job_id"],))
    return True
