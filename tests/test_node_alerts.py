"""管理员节点告警去重、恢复与页面数据。"""
from __future__ import annotations

import logging
import threading
from concurrent.futures import ThreadPoolExecutor

import pytest

from app import admin, db, node_alerts, node_client


@pytest.fixture(autouse=True)
def isolate(monkeypatch):
    monkeypatch.setattr(node_alerts, "_active", {})
    monkeypatch.setattr(node_alerts, "_probe", None)
    monkeypatch.setattr(db, "now", lambda: 1000.0)


def test_reports_are_deduplicated_and_do_not_expose_internal_keys(caplog):
    caplog.set_level(logging.INFO, logger=node_alerts.log.name)
    with ThreadPoolExecutor(max_workers=4) as pool:
        list(pool.map(lambda _: node_alerts.report("selection:98765", "预检失败"), range(25)))
    assert [r.levelno for r in caplog.records] == [logging.WARNING]
    node_alerts.report("selection:98765", "需要人工核对", critical=True)
    active = node_alerts.snapshot()
    assert active["alerts"] == [{"critical": True, "message": "需要人工核对", "since": 1000.0, "count": 1}]
    assert "98765" not in str(active)
    node_alerts.clear("selection:98765")
    node_alerts.clear("selection:98765")
    assert [r.levelno for r in caplog.records] == [logging.WARNING, logging.ERROR, logging.INFO]
    assert "98765" not in caplog.text and not node_alerts.snapshot()["alerts"]


def test_retire_only_finished_plans_and_keep_critical_alerts_first(monkeypatch):
    node_alerts.report("selection:1", "已交主站执行")
    monkeypatch.setattr(db, "now", lambda: 1010.0)
    node_alerts.report("selection:2", "已交主站执行")
    node_alerts.report("node-link", "节点失联", critical=True)
    alerts = node_alerts.snapshot()["alerts"]
    assert [a["message"] for a in alerts] == ["节点失联", "已交主站执行"]
    assert alerts[1]["count"] == 2 and alerts[1]["since"] == 1000
    node_alerts.retain_plans({2})
    remaining = node_alerts.snapshot()["alerts"]
    assert remaining[1]["count"] == 1 and remaining[1]["since"] == 1010
    node_alerts.retain_plans(set())
    assert node_alerts.snapshot()["alerts"] == [alerts[0]]


def test_identical_plan_alerts_log_until_last_recovery(caplog):
    caplog.set_level(logging.INFO, logger=node_alerts.log.name)
    node_alerts.report("selection:1", "已切换备用线路")
    node_alerts.report("selection:2", "已切换备用线路")
    node_alerts.clear("selection:1")
    assert [r.levelno for r in caplog.records] == [logging.WARNING]
    node_alerts.clear("selection:2")
    assert [r.levelno for r in caplog.records] == [logging.WARNING, logging.INFO]


def test_probe_and_alerts_reach_both_admin_pages(monkeypatch, tmp_path):
    monkeypatch.setattr(db, "_local", threading.local())
    monkeypatch.setattr(db, "DB_PATH", str(tmp_path / "isolated.db"))
    monkeypatch.setattr(node_client, "status", lambda: {"enabled": True, "plans": True, "connected": True})
    db.init()
    node_alerts.report("selection:1", "学校登录状态已过期")
    node_alerts.record_probe(False, None, "未连接")
    probe = admin.overview()["scheduler"]["node"]["probe"]
    assert probe["latency_ms"] is None and not probe["ok"]
    node_alerts.record_probe(True, 480)
    node = admin.schedule()["scheduler"]["node"]
    assert node["connected"] and node["probe"]["ok"] and node["probe"]["latency_ms"] == 480
    assert node["alerts"][0]["message"] == "学校登录状态已过期"
    node["probe"]["ok"] = False
    node["alerts"].clear()
    assert admin.overview()["scheduler"]["node"] != node
    db.connect().close()
