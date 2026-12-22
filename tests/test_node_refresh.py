"""离线测试：主站只发计划和收结果，节点访问教务的步骤全用本地桩。"""

from __future__ import annotations

import datetime as dt
import threading
from collections import defaultdict
from contextlib import contextmanager
from zoneinfo import ZoneInfo

import pytest
from cryptography.hazmat.primitives.ciphers.aead import AESGCM

from app import cas, config, crypto, db, jwxt, node_client, node_refresh, node_server, polite, scheduler, service

NOW = dt.datetime(2026, 9, 7, 10, tzinfo=ZoneInfo("Asia/Shanghai")).timestamp()
COOKIES = [
    {"name": "SESSION", "value": "jw-test", "domain": "jwxt.nufe.edu.cn", "path": "/"},
    {"name": "CASTGC", "value": "tgc-test", "domain": cas.AUTH_HOST, "path": "/"},
    {"name": "other", "value": "unrelated", "domain": "example.org", "path": "/"},
]
DATA = {
    "student": {"code": "S1"}, "semester_id": 161, "current_semester_id": 161,
    "semester_name": "秋学期", "semesters": [{"id": 161, "name": "秋学期"}], "activities": [],
}


def _user(uid=1, *, due_in=0):
    last = NOW - 86400 + due_in
    db.connect().execute(
        """INSERT INTO users(id, student_id, created_at, enc_cookies, last_seen_at, last_success_at,
                             last_refresh_at, next_class_checked_at, current_semester_id)
           VALUES(?, ?, ?, ?, ?, ?, ?, ?, 161)""",
        (uid, f"S{uid}", NOW - 86400 * 3, crypto.encrypt_json(COOKIES, "cookies", uid), NOW, last, last, NOW),
    )


@pytest.fixture(autouse=True)
def isolated(monkeypatch, tmp_path):
    monkeypatch.setattr(db, "DB_PATH", str(tmp_path / "test.db"))
    monkeypatch.setattr(db, "_local", threading.local())
    monkeypatch.setattr(db, "now", lambda: NOW)
    monkeypatch.setattr(service, "_locks", defaultdict(threading.Lock))
    monkeypatch.setattr(service, "_ics_cache", {})
    monkeypatch.setattr(config, "SCHOOL_NODE_PLANS", True)
    monkeypatch.setattr(scheduler, "_stop", threading.Event())
    monkeypatch.setattr(scheduler._stop, "wait", lambda _t: False)
    monkeypatch.setattr(scheduler, "last_tick", None)
    monkeypatch.setattr(polite, "health", lambda: (0, 0))
    monkeypatch.setattr(polite.PoliteSession, "send", lambda *a, **kw: pytest.fail("不应访问学校"))
    db.init()
    yield
    db.connect().close()


def _tick(tokens=1):
    budget = scheduler.Budget(max_rps=0.25, tick=10)
    budget.tokens = tokens - 1
    return scheduler.run_once(budget)


def _job():
    return db.connect().execute("SELECT * FROM node_dispatch WHERE kind='refresh'").fetchone()


def _payload(job):
    return crypto.decrypt_json(job["enc_payload"], "dispatch-" + job["job_id"], job["user_id"])


def test_offline_worker_executes_persisted_plan_and_main_acks_result(monkeypatch, tmp_path):
    _user(due_in=90)
    assert _tick() == 1
    job = _job()
    node_db = str(tmp_path / "worker.db")
    node_cipher = AESGCM(AESGCM.generate_key(bit_length=256))

    @contextmanager
    def on_worker():
        with monkeypatch.context() as patch:
            patch.setattr(config, "SCHOOL_NODE_PLANS", False)
            patch.setattr(db, "DB_PATH", node_db)
            patch.setattr(db, "_local", threading.local())
            patch.setattr(crypto, "_aes", node_cipher)
            try:
                yield
            finally:
                db.connect().close()

    def rpc(action, body):
        with on_worker():
            return node_server.dispatch(action, body)

    with on_worker():
        db.init()
    monkeypatch.setattr(node_client, "call", rpc)
    node_client.sync_once()
    assert _job()["sent"] == 1 and _job()["enc_payload"] is None
    # 节点重新打开自己的 SQLite 文件，断开主站，单独按时钟执行。
    with on_worker():
        assert not db.connect().execute("SELECT 1 FROM users").fetchone()
        assert not node_server.refresh_once()
        with monkeypatch.context() as patch:
            patch.setattr(db, "now", lambda: NOW + 90)
            patch.setattr(jwxt, "fetch_timetable", lambda _session: DATA)
            patch.setattr(node_client, "call", lambda *a, **kw: pytest.fail("断线期间不能依赖主站"))
            assert node_server.refresh_once() and not node_server.refresh_once()
        row = db.connect().execute("SELECT state, enc_payload, enc_result FROM node_jobs").fetchone()
        assert row["state"] == "done" and row["enc_payload"] is None and b"jw-test" not in row["enc_result"]
    assert service.timetable_view(1, None) is None
    monkeypatch.setattr(db, "now", lambda: NOW + 900)
    node_client.sync_once()
    assert not _job() and service.timetable_view(1, None)["fetched_at"] == NOW + 90
    with on_worker():
        row = db.connect().execute("SELECT state, enc_result FROM node_jobs WHERE job_id=?", (job["job_id"],)).fetchone()
        assert tuple(row) == ("ack", None)


def test_plan_before_due_and_collect_once_after_disconnect(monkeypatch):
    _user(due_in=180)
    assert not service.candidates()
    assert _tick() == 1 and scheduler.last_tick["planned"] == 1
    job = _job()
    assert job["execute_at"] == NOW + 180
    assert b"jw-test" not in job["enc_payload"]
    payload = _payload(job)
    assert set(payload) == {"cookies"}
    assert [ck["name"] for ck in payload["cookies"]] == ["SESSION", "CASTGC"]

    # 在途任务不会被调度器、保活、安卓协助或小组件重复领走。
    monkeypatch.setattr(db, "now", lambda: NOW + 180)
    service.request_refresh(1, "测试")
    assert _tick() == 0 and not service.keepalive_candidates()
    assert not service.still_due(1) and not service.candidates() and not service.widget_fetch_task(1)

    def fetch(session):
        if session.cookies["SESSION"] == "jw-test":
            raise jwxt.SessionExpired()
        return DATA

    def renew(session):
        assert session.cookies["CASTGC"] == "tgc-test"
        session.cookies.set("SESSION", "new", domain="jwxt.nufe.edu.cn", path="/")
        return True

    monkeypatch.setattr(jwxt, "fetch_timetable", fetch)
    monkeypatch.setattr(cas, "renew_with_tgc", renew)
    result = node_refresh.execute(payload)
    assert result["renewed"] and result["fetched_at"] == NOW + 180

    monkeypatch.setattr(db, "now", lambda: NOW + 1800)
    with service._refresh_lock(1):
        assert not node_refresh.apply(job, result)
    assert _job()
    db.connect().execute("UPDATE node_dispatch SET sent=1")
    assert node_refresh.apply(job, result) and not _job()
    assert node_refresh.apply(job, result)
    assert service.timetable_view(1, None)["fetched_at"] == NOW + 180
    assert service._stored_cookies(1)[0]["value"] == "new"
    row = db.connect().execute("SELECT last_success_at, sso_touched_at FROM users").fetchone()
    assert tuple(row) == (NOW + 180, NOW + 180)
    assert db.connect().execute("SELECT trigger FROM refresh_log").fetchall()[0][0] == "scheduled"
    assert db.connect().execute("SELECT COUNT(*) FROM refresh_log").fetchone()[0] == 1
    assert db.connect().execute("SELECT job_id FROM node_acks").fetchone()[0] == job["job_id"]


@pytest.mark.parametrize("change", [
    "DELETE FROM users", "UPDATE users SET created_at=1", "UPDATE users SET last_refresh_at=2",
    "UPDATE users SET webvpn_enabled=1", "UPDATE users SET enc_cookies=NULL",
    "UPDATE users SET refresh_requested_at=2000000000",
])
def test_obsolete_results_are_consumed_without_writes(change):
    _user()
    assert node_refresh.reserve(1)
    job = _job()
    db.connect().execute(change)
    assert node_refresh.apply(job, {"data": DATA, "cookies": COOKIES, "fetched_at": NOW})
    assert not _job() and not db.connect().execute("SELECT 1 FROM refresh_log").fetchone()
    assert not service.timetable_view(1, None)


def test_expired_session_retries_with_password_only_on_main(monkeypatch):
    _user()
    db.connect().execute("UPDATE users SET cred_mode='password', enc_password=?",
                         (crypto.encrypt_password(b"test-only", 1, "S1"),))
    assert _tick() == 1
    job = _job()
    payload = _payload(job)
    assert set(payload) == {"cookies"}
    logins = []

    def login(_s, username, password, _device):
        logins.append((username, password))

    def fetch(_s, _semester=None):
        if not logins:
            raise jwxt.SessionExpired()
        return DATA

    monkeypatch.setattr(service, "PASSWORD_STORAGE_ENABLED", True)
    monkeypatch.setattr(jwxt, "fetch_timetable", fetch)
    monkeypatch.setattr(cas, "renew_with_tgc", lambda _: False)
    monkeypatch.setattr(cas, "login", login)
    assert node_refresh.apply(job, node_refresh.execute(payload))
    assert not _job() and not logins
    assert _tick() == 1
    assert not _job() and logins == [("S1", "test-only")]
    assert service.timetable_view(1, None)["student"]["code"] == "S1"


def test_yield_expiry_and_failure_are_distinct(monkeypatch):
    _user()
    assert node_refresh.reserve(1)
    job = _job()

    def busy(_session):
        raise polite.UpstreamYield()

    monkeypatch.setattr(jwxt, "fetch_timetable", busy)
    with pytest.raises(polite.UpstreamYield):
        node_refresh.execute(_payload(job))
    assert node_refresh.apply(job, {"error": "expired"})
    assert not _job() and service.still_due(1)
    assert node_refresh.reserve(1)
    job = _job()
    assert node_refresh.apply(job, {"error": "failed"})
    assert node_refresh.apply(job, {"error": "failed"})
    row = db.connect().execute("SELECT status, fail_count, next_refresh_at FROM users").fetchone()
    assert row["status"] == "error" and row["fail_count"] == 1 and row["next_refresh_at"] > NOW
    assert not service.still_due(1)
    monkeypatch.setattr(db, "now", lambda: row["next_refresh_at"] - 60)
    assert _tick() == 1 and _job()["execute_at"] == row["next_refresh_at"]


def test_invalid_student_never_overwrites_timetable():
    _user()
    assert node_refresh.reserve(1)
    result = {"data": {**DATA, "student": {"code": "wrong"}}, "cookies": COOKIES, "fetched_at": NOW}
    assert node_refresh.apply(_job(), result)
    assert not _job() and not service.timetable_view(1, None)


def test_recovery_after_write_error_does_not_lose_or_repeat_change(monkeypatch):
    _user()
    with db.tx() as c:
        service.timetable_store.save_timetable(c, 1, DATA, NOW - 86400)
    assert node_refresh.reserve(1)
    job = _job()
    activity = {"courseName": "统计", "weekday": 1, "startUnit": 1, "endUnit": 2, "weekIndexes": [1]}
    result = {"data": {**DATA, "activities": [activity]}, "cookies": COOKIES, "fetched_at": NOW}
    saved = service._save_success

    def interrupt(*args, **kwargs):
        saved(*args, **kwargs)
        raise RuntimeError("interrupted")

    with monkeypatch.context() as patch:
        patch.setattr(service, "_save_success", interrupt)
        with pytest.raises(RuntimeError, match="interrupted"):
            node_refresh.apply(job, result)
    assert _job() and not service.timetable_view(1, None)["activities"]
    changes = []
    monkeypatch.setattr(service, "_after_change", lambda *args: changes.append(args))
    assert node_refresh.apply(job, result) and node_refresh.apply(job, result)
    assert len(changes) == 1 and changes[0][:2] == (1, "scheduled")
    assert service.timetable_view(1, None)["activities"] == [activity]


def test_current_jobs_precede_plans_and_use_same_budget():
    _user(1, due_in=30)
    _user(2)
    _user(3, due_in=node_refresh.LOOKAHEAD + 1)
    db.connect().execute("UPDATE users SET keepalive_at=?", (NOW,))
    assert _tick() == 1 and _job()["user_id"] == 2
    assert _tick() == 1 and _tick() == 0
    assert {r[0] for r in db.connect().execute("SELECT user_id FROM node_dispatch")} == {1, 2}


def test_vpn_no_cookies_device_and_widget_remain_on_original_paths(monkeypatch):
    for uid in range(1, 5):
        _user(uid)
    c = db.connect()
    c.execute("UPDATE users SET keepalive_at=?", (NOW,))
    c.execute("UPDATE users SET webvpn_enabled=1 WHERE id=1")
    c.execute("UPDATE users SET enc_cookies=NULL WHERE id=2")
    c.execute("UPDATE users SET cred_mode='device' WHERE id=3")
    c.execute("UPDATE users SET widget_fetch_ok_at=? WHERE id=4", (NOW - 10,))
    local = []

    def refresh(uid, trigger):
        local.append((uid, trigger))
        return {"ok": True}

    monkeypatch.setattr(service, "refresh_user", refresh)
    assert _tick(5) == 2 and not _job()
    assert set(local) == {(1, "scheduled"), (2, "scheduled")}
