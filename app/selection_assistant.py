from __future__ import annotations

import hashlib
import io
import json
import re
import secrets
import zipfile
from collections.abc import Callable
from functools import wraps
from typing import ParamSpec, TypeVar
from urllib.parse import urlparse

from . import course_selection as cs
from . import db, node_selection, service
from .config import PUBLIC_BASE_URL, ROOT
from .selection import store

TOKEN_PREFIX = "nsa_"  # noqa: S105 - token format prefix, not a secret
TOKEN_RE = re.compile(r"nsa_[A-Za-z0-9_-]{40,50}")
PLAN_FEATURES = {"multiple", "preference_limit", "monitor_first", "auto_drop", "seat_swap", "active_sync", "race", "parallel_first", "turn_limit_scope"}
PLATFORMS = {
    "windows-amd64": ("selection-helper-windows-amd64.exe", "selection-helper.exe"),
    "macos-arm64": ("selection-helper-macos-arm64", "selection-helper"),
    "macos-amd64": ("selection-helper-macos-amd64", "selection-helper"),
    "linux-amd64": ("selection-helper-linux-amd64", "selection-helper"),
    "linux-arm64": ("selection-helper-linux-arm64", "selection-helper"),
}
README = """南财课表本地抢课助手

1. 解压本压缩包。
2. 保持 selection-helper.json 与程序在同一目录。
3. Windows 双击 selection-helper.exe；macOS/Linux 可运行“启动助手.command”，或在终端进入本目录后执行 ./selection-helper。
4. 程序运行期间会持续领取并执行你的抢课计划，按 r + 回车可随时主动刷新方案（也可在网页端点击“立即同步抢课方案”），无需重启。关闭窗口即可停止。
5. 普通计划停止后由服务器接管；自动退备选并抢第一志愿需重新运行本助手。达到限选门数或批次结束后可删除本目录。
6. 只有你在网页明确授权后，助手才会在检测到第一志愿空位时退掉备选；未抢到会自动恢复备选，恢复失败会立即报错。
7. 并行抢一门首轮会按列表发起所有志愿，每个志愿提交一次。学校可能同时选中多门，请核对结果。此模式不会自动退课。

注意：配置包含个人访问令牌，不要分享或上传。每次下载新配对包都会作废旧令牌。
本助手使用本机网络直连学校；如果学校仅允许内网访问，请连接学校 VPN 后再运行。
macOS 如提示无法打开，请右键程序或“启动助手.command”选择“打开”。程序不需要 Python、Go、Java 或浏览器驱动。
"""


def _hash(token: str) -> str:
    return hashlib.sha256(token.encode()).hexdigest()


def authenticate(token: str) -> int:
    if not TOKEN_RE.fullmatch(token):
        raise cs.SelectionError("本地助手配对已失效，请重新下载配对包", 401)
    row = db.connect().execute("SELECT id FROM users WHERE selection_assistant_hash=?", (_hash(token),)).fetchone()
    if not row:
        raise cs.SelectionError("本地助手配对已失效，请重新下载配对包", 401)
    return row["id"]


def assistant_features(value) -> set[str]:
    try:
        features = json.loads(value or "[]")
    except (TypeError, ValueError):
        return set()
    return {feature for feature in features if feature in PLAN_FEATURES} if isinstance(features, list) else set()


def status(uid: int) -> dict:
    row = db.connect().execute("""SELECT selection_assistant_at,selection_assistant_last_seen,
                               selection_assistant_features,selection_assistant_sync_seq,
                               selection_assistant_synced_seq,selection_assistant_synced_at
                               FROM users WHERE id=?""", (uid,)).fetchone()
    return {
        "enabled": bool(row and row["selection_assistant_at"]),
        "paired_at": row["selection_assistant_at"] if row else None,
        "last_seen_at": row["selection_assistant_last_seen"] if row else None,
        "features": sorted(assistant_features(row["selection_assistant_features"])) if row else [],
        "sync_seq": int(row["selection_assistant_sync_seq"] or 0) if row else 0,
        "synced_seq": int(row["selection_assistant_synced_seq"] or 0) if row else 0,
        "synced_at": row["selection_assistant_synced_at"] if row else None,
    }


def revoke(uid: int) -> None:
    with db.tx() as c:
        c.execute("""UPDATE users SET selection_assistant_hash=NULL,selection_assistant_at=NULL,
                     selection_assistant_last_seen=NULL,selection_assistant_features='[]',
                     selection_assistant_synced_seq=0,selection_assistant_synced_at=NULL WHERE id=?""", (uid,))


def package(uid: int, platform: str) -> bytes:
    public = urlparse(PUBLIC_BASE_URL)
    if public.scheme != "https" and public.hostname not in ("localhost", "127.0.0.1", "::1"):
        raise cs.SelectionError("本地助手传输学校会话，必须先将本站配置为 HTTPS", 409)
    if platform not in PLATFORMS:
        raise cs.SelectionError("不支持的助手平台", 404)
    filename, executable = PLATFORMS[platform]
    path = ROOT / "assistant" / "dist" / filename
    if not path.is_file():
        raise cs.SelectionError("该平台的助手尚未构建，请先运行 assistant/build.sh", 503)
    token = TOKEN_PREFIX + secrets.token_urlsafe(32)
    now = db.now()
    with db.tx() as c:
        changed = c.execute("""UPDATE users SET selection_assistant_hash=?,selection_assistant_at=?,
                             selection_assistant_last_seen=NULL,selection_assistant_features='[]',selection_assistant_synced_seq=0,
                             selection_assistant_synced_at=NULL WHERE id=?""", (_hash(token), now, uid)).rowcount
    if not changed:
        raise cs.SelectionError("本站登录态已失效，请重新登录", 401)
    config = {
        "server": PUBLIC_BASE_URL,
        "token": token,
        "workers": 6,
        "requests_per_second": 12,
        "retry_milliseconds": 200,
        "poll_milliseconds": 250,
    }
    buffer = io.BytesIO()
    with zipfile.ZipFile(buffer, "w", zipfile.ZIP_DEFLATED) as archive:
        archive.write(path, executable)
        archive.writestr("selection-helper.json", json.dumps(config, ensure_ascii=False, indent=2))
        archive.writestr("使用说明.txt", README)
        if not platform.startswith("windows"):
            launcher = zipfile.ZipInfo("启动助手.command")
            launcher.external_attr = 0o100755 << 16
            archive.writestr(launcher, "#!/bin/bash\ncd \"$(dirname \"$0\")\"\nexec ./selection-helper\n")
    return buffer.getvalue()


_P = ParamSpec("_P")
_R = TypeVar("_R")


def _guard_report(fn: Callable[_P, _R]) -> Callable[_P, _R]:
    """从检查归属到写入回报期间，不允许超时回收和新一轮认领插队。"""
    @wraps(fn)
    def guarded(*args: _P.args, **kwargs: _P.kwargs) -> _R:
        with node_selection.dispatch_lock:
            return fn(*args, **kwargs)

    return guarded


def _running_plan(uid: int, plan_id: int):
    # 兼容升级前已在执行、尚未记录 executor 的本地助手。
    row = db.connect().execute(
        """SELECT * FROM selection_plans WHERE id=? AND user_id=?
           AND (executor='assistant' OR executor IS NULL) AND NOT EXISTS
           (SELECT 1 FROM node_dispatch WHERE kind='selection' AND plan_id=selection_plans.id)""",
        (plan_id, uid),
    ).fetchone()
    if not row or row["status"] != "running":
        raise cs.SelectionError("计划已由其他执行器接管或已经结束", 409)
    return row


def _sync_state(uid: int) -> tuple[int, list[dict]]:
    user_row = db.connect().execute("SELECT selection_assistant_sync_seq FROM users WHERE id=?", (uid,)).fetchone()
    sync_seq = int(user_row["selection_assistant_sync_seq"] or 0) if user_row else 0
    rows = db.connect().execute("""SELECT * FROM selection_plans
                                WHERE user_id=? AND status IN ('scheduled','running','monitoring')
                                ORDER BY start_at,id LIMIT 20""", (uid,)).fetchall()
    summaries: list[dict] = []
    for row in rows:
        try:
            payload = cs._payload(row)
        except cs.SelectionError:
            continue
        summaries.append({
            "id": row["id"],
            "turn_name": payload.get("turn_name") or f"批次 {row['turn_id']}",
            "status": row["status"],
            "mode": cs._mode(payload),
            "monitor_first": bool(payload.get("monitor_first")),
            "start_at": row["start_at"],
            "end_at": row["end_at"],
            "next_attempt_at": row["next_attempt_at"],
            "lesson_count": len(payload.get("lessons") or []),
            "selected_count": len(cs._selected_ids(row)),
        })
    return sync_seq, summaries


def _ack_sync(uid: int, sync_seq: int, *, force: bool = False) -> None:
    now = db.now()
    with db.tx() as c:
        if force:
            c.execute("""UPDATE users SET selection_assistant_synced_seq=MAX(selection_assistant_synced_seq, ?),
                         selection_assistant_synced_at=? WHERE id=?""", (sync_seq, now, uid))
        else:
            c.execute("""UPDATE users SET selection_assistant_synced_seq=MAX(selection_assistant_synced_seq, ?),
                         selection_assistant_synced_at=? WHERE id=? AND selection_assistant_synced_seq<?""",
                      (sync_seq, now, uid, sync_seq))


def request_sync(uid: int) -> dict:
    with db.tx() as c:
        c.execute("UPDATE users SET selection_assistant_sync_seq=selection_assistant_sync_seq+1 WHERE id=?", (uid,))
    return status(uid)


def _announce(uid: int, supported: set[str] | None) -> None:
    # 只有领取、同步和有效的执行心跳证明助手可用。能力与在线时间一起提交，
    # 避免旧助手重连时沿用上一次配对或上一版本的能力，误撤回它无法处理的计划。
    encoded = json.dumps(sorted(supported)) if supported is not None else None
    with db.tx() as c:
        c.execute("""UPDATE users SET selection_assistant_last_seen=?,
                     selection_assistant_features=COALESCE(?,selection_assistant_features) WHERE id=?""",
                  (db.now(), encoded, uid))
    node_selection.prefer_local(uid)


def sync(uid: int, features: list[str] | None = None) -> dict:
    _announce(uid, assistant_features(json.dumps(features)) if features is not None else None)
    sync_seq, plans = _sync_state(uid)
    _ack_sync(uid, sync_seq, force=True)
    return {"ok": True, "sync_seq": sync_seq, "plans": plans, "server_time": db.now()}


def claim(uid: int, features: list[str] | None = None) -> dict:
    supported = assistant_features(json.dumps(features or []))
    _announce(uid, supported)
    now = db.now()
    sync_seq, upcoming = _sync_state(uid)
    _ack_sync(uid, sync_seq)
    rows = db.connect().execute("""SELECT * FROM selection_plans WHERE user_id=? AND status IN ('scheduled','monitoring')
                                AND start_at<=? AND end_at>=? AND (next_attempt_at IS NULL OR next_attempt_at<=?)
                                AND NOT EXISTS (SELECT 1 FROM node_dispatch WHERE kind='selection' AND plan_id=selection_plans.id)
                                ORDER BY start_at,id LIMIT 20""", (uid, now + cs.PREPARE_SECONDS, now, now)).fetchall()
    row = None
    payload = None
    for candidate in rows:
        candidate_payload = cs._payload(candidate)
        if cs._required_features(candidate_payload) - supported:
            continue
        row = cs._claim(candidate["id"], uid, manual=False, assistant=True, expected_payload=candidate["payload_json"])
        if row:
            payload = candidate_payload
            break
    if not row:
        return {"plan": None, "server_time": now, "sync_seq": sync_seq, "upcoming": upcoming}
    try:
        cookies = service._stored_cookies(uid)
        if not cookies:
            raise cs.SelectionError("学校登录态已失效，请重新登录", 401)
    except Exception:
        cs._finish(row["id"], "failed", message="本地助手无法读取计划或学校登录态")
        raise
    if payload is None:
        raise cs.SelectionError("本地助手无法读取计划数据", 409)
    # 旧助手会用整学期已选数比较 limit_count，只下发已扣除本批次占用的目标门数。
    scoped = "turn_limit_scope" in supported
    return {
        "plan": {
            "id": row["id"], "student_id": row["student_assoc"], "turn_id": row["turn_id"],
            "semester_id": row["semester_id"], "start_at": row["trigger_at"] or row["start_at"], "end_at": row["end_at"],
            "attempts": row["attempts"], "pending_lesson_id": row["pending_lesson_id"],
            "pending_request_id": row["pending_request_id"], "pending_operation": row["pending_operation"],
            "pending_requests": store.race_pending(row["id"]) if cs._mode(payload) == "race" else {},
            "monitoring": cs._monitoring(row),
            "recovery_lesson_id": row["recovery_lesson_id"],
            "selected_lesson_ids": sorted(cs._selected_ids(row)),
            "mode": cs._mode(payload), "limit_count": payload.get("limit_count") if scoped else None,
            "turn_lesson_ids": payload.get("turn_lesson_ids", []) if scoped else [],
            "target_count": cs._target_count(payload), "monitor_first": bool(payload.get("monitor_first")),
            "auto_drop": bool(payload.get("auto_drop")), "lessons": payload.get("lessons") or [],
        },
        "cookies": cookies,
        "entry_url": cs.ENTRY_URL,
        "api_base": cs.API_BASE,
        "server_time": now,
        "sync_seq": sync_seq,
        "upcoming": upcoming,
    }


@_guard_report
def heartbeat(uid: int, plan_id: int) -> dict:
    _running_plan(uid, plan_id)
    cs._touch_running(plan_id)
    with db.tx() as c:
        c.execute("UPDATE users SET selection_assistant_last_seen=? WHERE id=?", (db.now(), uid))
    row = db.connect().execute("SELECT selection_assistant_sync_seq FROM users WHERE id=?", (uid,)).fetchone()
    sync_seq = int(row["selection_assistant_sync_seq"] or 0) if row else 0
    return {"ok": True, "sync_seq": sync_seq}


@_guard_report
def pending(uid: int, plan_id: int, lesson_id: int, request_id: str, operation: str = "add") -> None:
    payload = cs._payload(_running_plan(uid, plan_id))
    if not request_id or len(request_id) > 256:
        raise cs.SelectionError("学校请求编号格式不正确", 422)
    if operation not in ("add", "drop_predicate", "drop", "restore"):
        raise cs.SelectionError("请求类型不正确", 422)
    if cs._mode(payload) == "race":
        if operation != "add" or not any(item["id"] == lesson_id for item in payload["lessons"]):
            raise cs.SelectionError("仅可登记本计划内志愿的选课请求", 422)
        store.set_race_pending(plan_id, lesson_id, request_id)
        return
    cs._set_pending(plan_id, lesson_id, request_id, operation)


@_guard_report
def clear_pending(uid: int, plan_id: int, lesson_id: int | None = None, request_id: str | None = None) -> None:
    payload = cs._payload(_running_plan(uid, plan_id))
    if cs._mode(payload) == "race":
        if lesson_id is None or not any(item["id"] == lesson_id for item in payload["lessons"]):
            raise cs.SelectionError("请指定本计划内待确认的志愿", 422)
        store.clear_race_pending(plan_id, lesson_id, request_id)
        return
    cs._clear_pending(plan_id)


@_guard_report
def event(uid: int, plan_id: int, lesson_id: int | None, stage: str, outcome: str,
          message: str, request_id: str | None) -> None:
    _running_plan(uid, plan_id)
    if stage not in ("submit", "poll", "result", "reconcile", "schedule", "internal", "drop", "restore"):
        raise cs.SelectionError("事件阶段不正确", 422)
    if outcome not in ("started", "accepted", "resume", "success", "retryable", "rejected", "retry", "failed"):
        raise cs.SelectionError("事件状态不正确", 422)
    cs._record_event(plan_id, stage, outcome, lesson_id=lesson_id, message=message, request_id=request_id)


@_guard_report
def finish(uid: int, plan_id: int, outcome: str, lesson_id: int | None, message: str,
           request_id: str | None, *, turn_full: bool = False, uncertain_submission: bool = False) -> dict:
    row = _running_plan(uid, plan_id)
    payload = cs._payload(row)
    if cs._mode(payload) == "race" and outcome in ("dropped", "removed"):
        raise cs.SelectionError("并行抢一门不支持退课", 409)
    if outcome == "race_done" and cs._mode(payload) == "race":
        cs._finish_race_round(plan_id, message, turn_full=turn_full, uncertain_submission=uncertain_submission)
    elif outcome == "retry":
        cs._retry(plan_id, message or "本地助手将持续自动重试")
    elif outcome == "failed":
        cs._record_event(plan_id, "result", "failed", lesson_id=lesson_id, message=message, request_id=request_id)
        cs._finish(plan_id, "failed", message=message or "本地助手执行失败")
    elif outcome in ("success", "dropped", "removed"):
        lesson = next((item for item in payload.get("lessons") or [] if item["id"] == lesson_id), None)
        if not lesson:
            raise cs.SelectionError("结果课程不属于当前计划", 422)
        if outcome in ("dropped", "removed"):
            if outcome == "dropped" and not cs._monitoring(row):
                raise cs.SelectionError("当前计划不允许自动退课", 409)
            cs._record_drop(row, lesson, request_id, track_recovery=outcome == "dropped")
            service.request_refresh(uid, "本地助手退选备选课程" if outcome == "dropped" else "本地助手检测到课程已退选")
            return {"ok": True, "continue": True}
        status = cs._record_success(row, lesson, request_id)
        if status != "running":
            service.request_refresh(uid, "本地助手抢课成功")
        return {"ok": True, "continue": status == "running"}
    else:
        raise cs.SelectionError("完成状态不正确", 422)
    return {"ok": True, "continue": False}
