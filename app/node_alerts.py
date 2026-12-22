"""教务节点和选课计划的当前告警。只保存在主站内存，热重载保留。"""
from __future__ import annotations

import logging
import threading

from . import db
from .core.state import preserve, preserve_value

log = logging.getLogger("kebiao.node.alerts")
_lock: threading.Lock = preserve(globals(), "_lock", threading.Lock)
_active: dict[str, dict] = preserve(globals(), "_active", dict)
_probe: dict | None = preserve_value(globals(), "_probe", None)


def report(key: str, message: str, *, critical: bool = False) -> None:
    """仅传入本站固定提示，不记录内部键、学校原文或用户信息。"""
    with _lock:
        previous = _active.get(key)
        if previous and previous["message"] == message and previous["critical"] == critical:
            return
        already_reported = any(a["message"] == message and a["critical"] == critical for a in _active.values())
        _active[key] = {"message": message, "critical": critical, "since": db.now()}
    if not already_reported:
        log.log(logging.ERROR if critical else logging.WARNING, "教务告警 · %s", message)


def clear(key: str, *, matching: str | None = None) -> None:
    with _lock:
        if matching and _active.get(key, {}).get("message") != matching:
            return
        previous = _active.pop(key, None)
        if not previous or any(a["message"] == previous["message"] for a in _active.values()):
            return
    log.info("教务告警已解除 · %s", previous["message"])


def retain_plans(active: set[int]) -> None:
    """计划结束或已删除时停止提醒，节点连接告警只在恢复时清理。"""
    keep = {f"selection:{plan_id}" for plan_id in active}
    with _lock:
        expired = [key for key in _active if key.startswith("selection:") and key not in keep]
        for key in expired:
            del _active[key]
    if expired:
        log.info("已移除 %d 条已结束计划的教务告警", len(expired))


def record_probe(ok: bool, latency_ms: int | None, message: str = "", *, checked_at: float | None = None) -> None:
    """汇报最近一次预检。单个计划通过不代表其他计划已经恢复。"""
    global _probe
    with _lock:
        if checked_at is not None and _probe and checked_at < _probe["at"]:
            return
        _probe = {"ok": ok, "latency_ms": latency_ms, "message": message, "at": checked_at or db.now()}


def snapshot() -> dict:
    """同一类异常只占一行。运行中的计划各自保留独立告警与恢复状态。"""
    with _lock:
        alerts = list(_active.values())
        probe = _probe.copy() if _probe else None
    grouped: dict[tuple[bool, str], dict] = {}
    for alert in alerts:
        key = (alert["critical"], alert["message"])
        item = grouped.setdefault(key, {**alert, "count": 0})
        item["count"] += 1
        item["since"] = min(item["since"], alert["since"])
    ordered = sorted(grouped.values(), key=lambda item: (item["critical"], item["since"]), reverse=True)
    return {"alerts": ordered, "probe": probe}
