"""存储课表和变动记录。所有写入都加入调用者的事务，不单独提交。"""

from __future__ import annotations

import datetime as dt
import json
import logging
import sqlite3
from collections.abc import Mapping

from .. import crypto, db, widget
from .diff import course_key, lesson_line, slot_key, timetable_diff

log = logging.getLogger("kebiao.service.timetable")

CHANGE_KEEP = 5


class UserGone(Exception):
    """刷新过程中账号被删除（或数据已不存在）。"""


def json_list(raw: str | None) -> list:
    try:
        value = json.loads(raw or "[]")
    except (TypeError, ValueError):
        return []
    return value if isinstance(value, list) else []


def encrypt_user_name(name: str | None, uid: int) -> bytes | None:
    if not name or not isinstance(name, str):
        return None
    return crypto.encrypt(name.encode(), "user_name", uid)


def decrypt_user_name(raw, uid: int) -> str | None:
    if raw is None:
        return None
    if isinstance(raw, str):
        return raw
    try:
        return crypto.decrypt(raw, "user_name", uid).decode()
    except (crypto.CryptoError, UnicodeDecodeError):
        return None


def encrypt_timetable_data(payload: dict, uid: int) -> bytes:
    return crypto.encrypt_json(payload, "timetable", uid)


def decrypt_timetable_data(raw, uid: int) -> dict | None:
    if isinstance(raw, str):
        try:
            payload = json.loads(raw)
        except (TypeError, ValueError):
            return None
        return payload if isinstance(payload, dict) else None
    if not isinstance(raw, bytes | bytearray | memoryview):
        return None
    try:
        payload = crypto.decrypt_json(bytes(raw), "timetable", uid)
    except crypto.CryptoError:
        return None
    return payload if isinstance(payload, dict) else None


def _old_activities(c: sqlite3.Connection, uid: int, semester_id) -> list | None:
    row = c.execute("SELECT data_json FROM timetables WHERE user_id=? AND semester_id=?", (uid, semester_id)).fetchone()
    if not row:
        return None
    payload = decrypt_timetable_data(row["data_json"], uid)
    acts = payload.get("activities") if payload else None
    return acts if isinstance(acts, list) else None


def _decrypt_changes(raw, uid: int) -> list:
    if isinstance(raw, bytes | bytearray | memoryview):
        try:
            value = crypto.decrypt_json(bytes(raw), "changes", uid)
        except crypto.CryptoError:
            return []
        return value if isinstance(value, list) else []
    return json_list(raw)


def _record_change(c: sqlite3.Connection, uid: int, now: float, changes: dict) -> None:
    """记下这次调课（改动前后的排课），小组件在课表上标出“调”和“停”。只留最近几次。"""
    row = c.execute("SELECT recent_changes_json FROM users WHERE id=?", (uid,)).fetchone()
    events = [
        ev
        for ev in _decrypt_changes(row["recent_changes_json"] if row else None, uid)
        if isinstance(ev, dict) and isinstance(ev.get("at"), int | float) and now - ev["at"] < widget.CHANGE_SHOW
    ]
    events.append(
        {"at": now, "semester_id": changes["semester_id"], "removed": changes["old"][:40], "added": changes["new"][:40]}
    )
    c.execute(
        "UPDATE users SET last_change_at=?, recent_changes_json=? WHERE id=?",
        (now, crypto.encrypt_json(events[-CHANGE_KEEP:], "changes", uid), uid),
    )


def recent_changes(uid: int) -> list:
    row = db.connect().execute("SELECT recent_changes_json FROM users WHERE id=?", (uid,)).fetchone()
    return _decrypt_changes(row["recent_changes_json"] if row else None, uid)


def _detail_start(detail) -> str | None:
    if not isinstance(detail, dict):
        return None
    for k in ("startDate", "beginDate", "startOn", "start"):
        v = detail.get(k)
        if isinstance(v, str) and len(v) >= 10:
            try:
                d = dt.date.fromisoformat(v[:10])
            except ValueError:
                continue
            return (d - dt.timedelta(days=d.weekday())).isoformat()  # 对齐到周一
    return None


def _save_semester(c: sqlite3.Connection, data: dict) -> None:
    week1 = _detail_start(data.get("semester_detail"))
    c.execute(
        """INSERT INTO semesters(semester_id, name, week1_monday) VALUES(?,?,?)
           ON CONFLICT(semester_id) DO UPDATE SET name=excluded.name,
           week1_monday=COALESCE(excluded.week1_monday, semesters.week1_monday)""",
        (data["semester_id"], data["semester_name"], week1),
    )
    # 手机给出的日期仅用来补齐缺失校历，不覆盖教务系统的值。
    if data.get("week1_monday"):
        c.execute(
            "UPDATE semesters SET week1_monday=? WHERE semester_id=? AND week1_monday IS NULL",
            (data["week1_monday"], data["semester_id"]),
        )


def resolve_monday(semester_id: int, name: str | None, stored: str | None, overrides: Mapping[str, str]) -> str | None:
    """网页、下一节课与日历遵循同一优先级：学期名、学期编号、教务校历。"""
    if name and name in overrides:
        return overrides[name]
    return overrides.get(str(semester_id), stored)


def week1_monday(
    conn: sqlite3.Connection, semester_id: int, name: str | None, overrides: Mapping[str, str]
) -> str | None:
    value = resolve_monday(semester_id, name, None, overrides)
    if value is not None:
        return value
    row = conn.execute("SELECT week1_monday FROM semesters WHERE semester_id=?", (semester_id,)).fetchone()
    return row["week1_monday"] if row else None


def read_view(
    conn: sqlite3.Connection,
    uid: int,
    semester_id: int | None,
    overrides: Mapping[str, str],
) -> dict | None:
    """从同一条查询的快照读取课表和周一锚点，支持事务内读取刚写入的数据。"""
    row = conn.execute(
        """SELECT t.semester_id, t.semester_name, t.data_json, t.fetched_at, s.week1_monday
           FROM timetables t
           JOIN users u ON u.id = t.user_id
           LEFT JOIN semesters s ON s.semester_id = t.semester_id
           WHERE t.user_id = ? AND t.semester_id = COALESCE(?, u.current_semester_id)""",
        (uid, semester_id or None),
    ).fetchone()
    if not row:
        return None
    payload = decrypt_timetable_data(row["data_json"], uid)
    if not payload:
        log.warning("user %s semester %s: stored timetable is corrupt", uid, row["semester_id"])
        return None
    return {
        "semester_id": row["semester_id"],
        "semester_name": row["semester_name"],
        "week1_monday": resolve_monday(row["semester_id"], row["semester_name"], row["week1_monday"], overrides),
        "fetched_at": row["fetched_at"],
        **payload,
    }


def _store_slots(c: sqlite3.Connection, uid: int, semester_id, activities: list) -> None:
    keys = {(slot_key(semester_id, a), course_key(semester_id, a)) for a in activities if isinstance(a, dict)}
    c.execute("DELETE FROM lesson_slots WHERE user_id=? AND semester_id=?", (uid, semester_id))
    c.executemany(
        "INSERT OR IGNORE INTO lesson_slots(user_id, semester_id, slot_key, course_key) VALUES(?,?,?,?)",
        [(uid, semester_id, k, ck) for k, ck in keys],
    )


def save_timetable(c: sqlite3.Connection, uid: int, data: dict, now: float) -> dict | None:
    """更新一个学期的课表及其检索索引，仅在已存安排变化时生成调课记录。"""
    if not c.execute("SELECT 1 FROM users WHERE id=?", (uid,)).fetchone():
        raise UserGone(uid)
    old = _old_activities(c, uid, data["semester_id"])
    _save_semester(c, data)
    c.execute(
        """INSERT INTO timetables(user_id, semester_id, semester_name, data_json, fetched_at) VALUES(?,?,?,?,?)
           ON CONFLICT(user_id, semester_id) DO UPDATE SET semester_name=excluded.semester_name,
           data_json=excluded.data_json, fetched_at=excluded.fetched_at""",
        (
            uid,
            data["semester_id"],
            data["semester_name"],
            encrypt_timetable_data({"student": data["student"], "activities": data["activities"]}, uid),
            now,
        ),
    )

    _store_slots(c, uid, data["semester_id"], data["activities"])
    if old is None:
        return None

    added, removed = timetable_diff(old, data["activities"])
    if not added and not removed:
        return None
    gone, came = set(removed), set(added)
    changes = {
        "semester_name": data["semester_name"],
        "semester_id": data["semester_id"],
        "added": added,
        "removed": removed,
        "old": [a for a in old if isinstance(a, dict) and lesson_line(a) in gone],
        "new": [a for a in data["activities"] if isinstance(a, dict) and lesson_line(a) in came],
    }
    _record_change(c, uid, now, changes)
    return changes
