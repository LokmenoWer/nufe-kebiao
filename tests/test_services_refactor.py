"""本地业务回归，不依赖学校网络或系统当前日期。"""

from __future__ import annotations

import datetime as dt
import json
import threading
from concurrent.futures import ThreadPoolExecutor
from types import SimpleNamespace
from zoneinfo import ZoneInfo

import pytest

from app import crypto, db, jwxt, service
from app.services import calendar, timetable_store, widget_tasks

MONDAY = dt.datetime(2026, 9, 7, tzinfo=ZoneInfo(calendar.TIMEZONE))
NOW = MONDAY.timestamp()
COURSE = {
    "courseName": "统计学",
    "weekday": 1,
    "startUnit": 1,
    "endUnit": 2,
    "weekIndexes": [1, 2],
    "startTime": "08:20",
    "endTime": "09:45",
}


@pytest.fixture
def user(tmp_path, monkeypatch):
    monkeypatch.setattr(db, "DB_PATH", str(tmp_path / "service.db"))
    monkeypatch.setattr(db, "_local", threading.local())
    monkeypatch.setattr(service, "semester_overrides", dict)
    monkeypatch.setattr(service, "_ics_cache", {})
    monkeypatch.setattr(service, "_locks", {1: threading.Lock()})
    db.init()
    cookies = [{"name": "SESSION", "value": "example", "domain": "jwxt.nufe.edu.cn", "path": "/"}]
    with db.tx() as conn:
        conn.execute(
            """INSERT INTO users(id, student_id, created_at, current_semester_id, enc_cookies, refresh_requested_at)
               VALUES (1, 'S123', ?, 161, ?, ?)""",
            (NOW - 86400, crypto.encrypt_json(cookies, "cookies", 1), NOW - 1),
        )
    yield 1
    db.connect().close()


def _push_body():
    return {
        "semester_id": 161,
        "semester_name": "秋学期",
        "student": {"code": "S123"},
        "updated_at": NOW - 30,
        "week1_monday": "2026-09-07",
        "activities": [COURSE],
    }


def test_new_device_calendar_and_freshness_apply_to_first_push(user, monkeypatch):
    monkeypatch.setattr(db, "now", lambda: NOW)
    assert service.accept_device_push(user, _push_body()) == {"ok": True, "stored": True}
    row = db.connect().execute("SELECT next_class_at, last_success_at FROM users").fetchone()
    assert row["next_class_at"] == MONDAY.replace(hour=8, minute=20).timestamp()
    assert row["last_success_at"] == NOW - 30
    assert service.timetable_view(user, None)["week1_monday"] == "2026-09-07"
    # 新学期首次只有设备提供了日期。之后修改校历时，网页和日历需同时生效，且学期名优先于编号。
    first_etag, first = service.ics_body(user, "S123")
    assert "20260907T082000" in first
    monkeypatch.setattr(service, "semester_overrides", lambda: {"161": "2026-09-21", "秋学期": "2026-09-14"})
    new_etag, new = service.ics_body(user, "S123")
    assert first_etag != new_etag and "20260907T082000" not in new
    assert service.timetable_view(user, 161)["week1_monday"] == "2026-09-14"
    assert service.ics_body(user, "S123") == (new_etag, new)


def test_overlapping_classes_are_deduplicated_and_sorted():
    other = {**COURSE, "courseName": "微积分"}
    view = {"semester_id": 161, "week1_monday": "2026-09-07", "activities": [COURSE, other, COURSE]}
    at, slots = calendar.next_class(view, NOW)
    assert at == MONDAY.replace(hour=8, minute=20).timestamp()
    assert slots == sorted(service.slot_key(161, c) for c in (other, COURSE))
    assert calendar.next_class(view, at) == (at + 7 * 86400, slots)


def test_timetable_and_indexes_rollback_together(user):
    body = _push_body()
    with pytest.raises(RuntimeError, match="rollback"):
        with db.tx() as conn:
            timetable_store.save_timetable(conn, user, body, NOW)
            assert timetable_store.read_view(conn, user, None, {})["activities"] == [COURSE]
            assert conn.execute("SELECT COUNT(*) FROM lesson_slots").fetchone()[0] == 1
            raise RuntimeError("rollback")
    assert service.timetable_view(user, None) is None
    assert db.connect().execute("SELECT COUNT(*) FROM lesson_slots").fetchone()[0] == 0


def test_late_device_upload_rechecks_freshness_after_lock(user, monkeypatch):
    """模拟推送等待用户锁时，服务器恰好完成了更新。"""
    lock = service._locks[user]

    def acquire(*, timeout):
        with db.tx() as conn:
            conn.execute("UPDATE users SET last_success_at=?", (NOW,))
        return lock.acquire(timeout=timeout)

    monkeypatch.setitem(service._locks, user, SimpleNamespace(acquire=acquire, release=lock.release))
    assert service.accept_device_push(user, _push_body(), now=NOW)["stored"] is False
    assert db.connect().execute("SELECT last_success_at FROM users").fetchone()[0] == NOW
    assert not lock.locked()


@pytest.mark.parametrize("updated_at", [True, float("nan"), float("inf")])
def test_device_invalid_timestamp_rejected_before_writing(user, updated_at):
    with pytest.raises(service.DevicePushRejected):
        service.accept_device_push(user, {**_push_body(), "updated_at": updated_at}, now=NOW)
    assert service.timetable_view(user, None) is None


def test_concurrent_widget_requests_share_task_and_expiry(user, monkeypatch):
    barrier = threading.Barrier(2)
    original = widget_tasks._steps

    def simultaneous_steps(uid, row):
        steps = original(uid, row)
        barrier.wait(timeout=5)
        return steps

    def fetch_task():
        try:
            return service.widget_fetch_task(user, now=NOW)
        finally:
            db.connect().close()

    with monkeypatch.context() as patch, ThreadPoolExecutor(max_workers=2) as pool:
        patch.setattr(widget_tasks, "_steps", simultaneous_steps)
        futures = [pool.submit(fetch_task) for _ in range(2)]
        first, second = [future.result(timeout=10) for future in futures]
    assert first["id"] == second["id"]
    assert db.connect().execute("SELECT COUNT(*) FROM widget_tasks").fetchone()[0] == 1
    again = service.widget_fetch_task(user, now=NOW + 40)
    assert again["id"] == first["id"] and again["expires_in"] == first["expires_in"] - 40
    replacement = service.widget_fetch_task(user, now=NOW + first["expires_in"])
    assert replacement["id"] != first["id"]
    assert db.connect().execute("SELECT widget_fetch_fails FROM users").fetchone()[0] == 1


@pytest.mark.parametrize("cookies", [None, []])
def test_expired_widget_without_usable_session_releases_server_refresh(user, cookies):
    with db.tx() as conn:
        conn.execute("UPDATE users SET last_success_at=?, widget_fetch_ok_at=?", (NOW - 3600, NOW - 3600))
    task = service.widget_fetch_task(user, now=NOW)
    expired = NOW + task["expires_in"]
    encrypted = crypto.encrypt_json(cookies, "cookies", user) if cookies is not None else None
    with db.tx() as conn:
        conn.execute("UPDATE users SET enc_cookies=?", (encrypted,))
    assert not service.still_due(user, NOW + 1)
    for _ in range(2):
        assert service.widget_fetch_task(user, now=expired) is None
    row = db.connect().execute("SELECT widget_fetch_fails, widget_fetch_pending_until FROM users").fetchone()
    assert tuple(row) == (1, None)
    assert not service.has_active_widget_task(user)
    assert service.still_due(user, expired)


def _upload_body(task):
    return {
        "id": task["id"],
        "course_html": '<script>var personId = 1; var currentSemester = {"id": 161};</script>',
        "print_data": json.dumps({"studentTableVms": [{"code": "S123", "activities": [COURSE]}]}),
    }


def test_feed_during_widget_upload_only_reuses_the_same_task(user, monkeypatch):
    task = service.widget_fetch_task(user, now=NOW)
    parse = jwxt.parse_course_page

    def fetch_during_parse(html):
        again = service.widget_fetch_task(user, now=NOW + 1)
        assert again["id"] == task["id"]
        return parse(html)

    monkeypatch.setattr(jwxt, "parse_course_page", fetch_during_parse)
    assert service.accept_widget_upload(user, _upload_body(task), now=NOW) == {"ok": True}
    # 即便 feed 带着完成前的 pending 快照，也不可签发新任务。
    assert service.widget_fetch_task(user, now=NOW + 2, pending=True) is None
    assert not service.has_active_widget_task(user)
    with pytest.raises(service.WidgetUploadRejected, match="任务不存在"):
        service.accept_widget_upload(user, _upload_body(task), now=NOW + 3)


def test_widget_upload_invalidated_by_newer_device_update(user, monkeypatch):
    task = service.widget_fetch_task(user, now=NOW)
    parse = jwxt.parse_course_page

    def push_during_parse(html):
        body = {**_push_body(), "activities": [{**COURSE, "room": "新教室"}]}
        assert service.accept_device_push(user, body, now=NOW)["stored"]
        return parse(html)

    monkeypatch.setattr(jwxt, "parse_course_page", push_during_parse)
    with pytest.raises(service.WidgetUploadRejected, match="任务不存在"):
        service.accept_widget_upload(user, _upload_body(task), now=NOW)
    assert service.timetable_view(user, None)["activities"][0]["room"] == "新教室"
    assert not service.has_active_widget_task(user)
    assert db.connect().execute("SELECT widget_fetch_pending_until FROM users").fetchone()[0] is None


def test_late_widget_failure_cannot_clear_replacement_task(user, monkeypatch):
    task = service.widget_fetch_task(user, now=NOW)
    expired = NOW + task["expires_in"]

    def fail_after_expiry(html):
        replacement = service.widget_fetch_task(user, now=expired)
        assert replacement["id"] != task["id"]
        raise ValueError("旧课表无法解析")

    monkeypatch.setattr(jwxt, "parse_course_page", fail_after_expiry)
    with pytest.raises(service.WidgetUploadRejected, match="任务不存在"):
        service.accept_widget_upload(user, _upload_body(task), now=NOW)
    row = db.connect().execute("SELECT widget_fetch_fails, widget_fetch_pending_until FROM users").fetchone()
    assert tuple(row) == (1, expired + service.WIDGET_TASK_TTL)
    assert service.has_active_widget_task(user)
    assert not service.still_due(user, expired + 1)


def test_disabling_during_widget_request_prevents_issuance(user, monkeypatch):
    original = widget_tasks._steps

    def disable_after_preparation(uid, row):
        steps = original(uid, row)
        service.set_widget_fetch(uid, False)
        return steps

    monkeypatch.setattr(widget_tasks, "_steps", disable_after_preparation)
    assert service.widget_fetch_task(user, now=NOW) is None
    assert not service.has_active_widget_task(user)


def test_switching_to_device_source_skips_an_already_queued_refresh(user):
    assert service.candidates(NOW)[0][1] == user
    service.forget_session_from_app(user)
    assert not service.still_due(user, NOW)
    assert service.candidates(NOW) == []


def test_widget_upload_rejects_invalid_urls_and_releases_the_queue(user):
    task = service.widget_fetch_task(user, now=NOW)
    with pytest.raises(service.WidgetUploadRejected):
        service.accept_widget_upload(user, {"id": task["id"], "final_urls": 123}, now=NOW)
    assert not service.has_active_widget_task(user)
    assert service.still_due(user, NOW)


def test_cancelled_qr_login_discards_late_results(monkeypatch):
    monkeypatch.setattr(service, "_pending", {})
    monkeypatch.setattr(service, "_completed", {})
    flow = SimpleNamespace(stage="qr", qr_status="waiting", wipe_password=lambda: None)
    pending = service.PendingLogin("key", flow, "secret", db.now() + 60)
    service._track(pending)
    service.login_cancel("key")
    service._need(pending)
    service._stash_completed(pending, {"uid": 1})
    assert not service._pending and not service._completed
    assert pending.password_to_store is None
    with pytest.raises(service.LoginRejected):
        service.login_qr_poll("key")
