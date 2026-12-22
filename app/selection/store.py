"""Plan/event payload helpers and SQLite serialization for course selection."""
from __future__ import annotations

import json
import sqlite3
from typing import Any

from .. import crypto, db
from .models import MAX_EVENTS, SelectionError
from .parser import short_message


def decrypt_payload(row: sqlite3.Row) -> dict[str, Any]:
    try:
        value = crypto.decrypt_json(row["payload_json"], "selection_plan", row["user_id"])
    except crypto.CryptoError:
        raise SelectionError("抢课计划已无法读取，请重新设置", 409) from None
    if not isinstance(value, dict):
        raise SelectionError("抢课计划数据异常，请重新设置", 409)
    return value


def selected_ids(row: sqlite3.Row) -> set[int]:
    try:
        values = json.loads(row["selected_lesson_ids"] or "[]")
    except (TypeError, ValueError):
        values = []
    result = {value for value in values if isinstance(value, int) and not isinstance(value, bool)}
    if row["selected_lesson_id"] is not None:
        result.add(row["selected_lesson_id"])
    return result


def plan_mode(payload: dict[str, Any]) -> str:
    mode = payload.get("mode")
    return mode if mode in ("multiple", "race") else "single"


def race_pending(plan_id: int) -> dict[int, str]:
    rows = db.connect().execute(
        "SELECT lesson_id, request_id FROM selection_race_pending WHERE plan_id=?", (plan_id,)
    )
    return {row["lesson_id"]: row["request_id"] for row in rows}


def set_race_pending(plan_id: int, lesson_id: int, request_id: str) -> None:
    with db.tx() as c:
        row = c.execute("SELECT * FROM selection_plans WHERE id=? AND status='running'", (plan_id,)).fetchone()
        if not row:
            raise SelectionError("计划已结束", 409)
        if lesson_id in selected_ids(row):
            return
        check_race_request(plan_id, lesson_id, request_id)
        inserted = c.execute(
            "INSERT OR IGNORE INTO selection_race_pending(plan_id,lesson_id,request_id) VALUES(?,?,?)",
            (plan_id, lesson_id, request_id),
        ).rowcount
    if inserted:
        record_event(plan_id, "submit", "accepted", lesson_id=lesson_id, request_id=request_id, message="学校已受理")


def check_race_request(plan_id: int, lesson_id: int, request_id: str | int | None) -> None:
    previous = race_pending(plan_id).get(lesson_id)
    if previous is not None and request_id is not None and previous != str(request_id):
        raise SelectionError("志愿的待确认请求已变更", 409)


def clear_race_pending(plan_id: int, lesson_id: int, request_id: str | None = None) -> None:
    with db.tx() as c:
        check_race_request(plan_id, lesson_id, request_id)
        c.execute("DELETE FROM selection_race_pending WHERE plan_id=? AND lesson_id=?", (plan_id, lesson_id))


def target_count(payload: dict[str, Any]) -> int:
    if plan_mode(payload) == "race":
        return 1
    value = payload.get("target_count")
    if isinstance(value, int) and not isinstance(value, bool) and value > 0:
        return value
    return max(1, len(payload.get("lessons") or []))


def required_features(payload: dict[str, Any]) -> set[str]:
    required: set[str] = set()
    if plan_mode(payload) == "race":
        required.add("race")
    if plan_mode(payload) == "multiple":
        required.add("multiple")
        if "target_count" in payload:
            required.add("preference_limit")
    if payload.get("auto_drop"):
        required.add("seat_swap")
    elif payload.get("monitor_first"):
        required.add("monitor_first")
    return required


def is_monitoring(row: sqlite3.Row, payload: dict[str, Any] | None = None) -> bool:
    data = payload if payload is not None else decrypt_payload(row)
    lessons = data.get("lessons") or []
    selected = selected_ids(row)
    return bool(
        plan_mode(data) == "single"
        and data.get("monitor_first")
        and lessons
        and (selected or row["monitor_started"])
        and lessons[0]["id"] not in selected
    )


def load_events(plan_id: int) -> list[dict[str, Any]]:
    rows = db.connect().execute(
        """SELECT * FROM (
               SELECT * FROM selection_events WHERE plan_id=? ORDER BY id DESC LIMIT 50
           ) ORDER BY id""",
        (plan_id,),
    ).fetchall()
    return [
        {
            "time": row["created_at"],
            "lesson_id": row["lesson_id"],
            "stage": row["stage"],
            "status": row["outcome"],
            "message": row["message"],
            "request_id": row["request_id"],
        }
        for row in rows
    ]


def serialize_plan(row: sqlite3.Row, payload: dict[str, Any] | None = None) -> dict[str, Any]:
    data = payload if payload is not None else decrypt_payload(row)
    chosen_ids = selected_ids(row)
    mode = plan_mode(data)
    pending_ids = [row["pending_lesson_id"]] if row["pending_lesson_id"] is not None else []
    if mode == "race":
        pending = race_pending(row["id"])
        pending_ids = [item["id"] for item in data["lessons"] if item["id"] in pending]
    return {
        "id": row["id"],
        "student_id": row["student_assoc"],
        "turn_id": row["turn_id"],
        "semester_id": row["semester_id"],
        "turn_name": data.get("turn_name"),
        "start_at": row["start_at"],
        "end_at": row["end_at"],
        "status": row["status"],
        "attempts": row["attempts"],
        "selected_lesson_id": row["selected_lesson_id"],
        "selected_lesson_ids": [lesson["id"] for lesson in data.get("lessons") or [] if lesson["id"] in chosen_ids],
        "mode": mode,
        "limit_count": data.get("limit_count") if mode in ("multiple", "race") else None,
        "target_count": target_count(data) if mode == "multiple" else 1,
        "monitor_first": bool(data.get("monitor_first")),
        "auto_drop": bool(data.get("auto_drop")),
        "monitor_started": bool(row["monitor_started"]),
        "recovery_lesson_id": row["recovery_lesson_id"],
        "result_text": row["result_text"],
        "last_error": row["last_error"],
        "created_at": row["created_at"],
        "updated_at": row["updated_at"],
        "started_at": row["started_at"],
        "finished_at": row["finished_at"],
        "next_attempt_at": row["next_attempt_at"],
        "pending_lesson_id": pending_ids[0] if pending_ids else None,
        "pending_lesson_ids": pending_ids,
        "events": load_events(row["id"]),
        "lessons": [{k: v for k, v in lesson.items() if k != "request"} for lesson in data.get("lessons") or []],
    }


def record_event(
    plan_id: int,
    stage: str,
    outcome: str,
    *,
    lesson_id: int | None = None,
    message: str = "",
    request_id: Any = None,
) -> None:
    with db.tx() as c:
        c.execute(
            """INSERT INTO selection_events(plan_id,lesson_id,stage,outcome,message,request_id,created_at)
               VALUES(?,?,?,?,?,?,?)""",
            (
                plan_id,
                lesson_id,
                stage,
                outcome,
                short_message(message, "") or None,
                str(request_id) if request_id is not None else None,
                db.now(),
            ),
        )
        c.execute(
            """DELETE FROM selection_events WHERE plan_id=? AND id NOT IN (
                   SELECT id FROM selection_events WHERE plan_id=? ORDER BY id DESC LIMIT ?
               )""",
            (plan_id, plan_id, MAX_EVENTS * 2),
        )


def result_text(payload: dict[str, Any], selected: set[int]) -> str:
    names = [lesson["name"] for lesson in payload.get("lessons") or [] if lesson["id"] in selected]
    return f"已选中 {'、'.join(names)}"
