"""从本地课表与活动状态计算刷新顺序，不执行上游请求。"""

from __future__ import annotations

import sqlite3
from collections.abc import Callable

from .. import config, db, refresh_policy
from .diff import course_key, lesson_line, slot_key
from .timetable_store import decrypt_timetable_data, json_list

SIGNAL_COLS = (
    "last_seen_at, last_success_at, last_change_at, next_class_at, refresh_requested_at, "
    "(enc_email IS NOT NULL AND notify_changes=1) AS subscribed"
)
NEXT_CLASS_RECHECK = 6 * 3600  # 两个月内都没课时，隔这么久再按已存课表重算一次（校历可能改了）
WIDGET_COLS = "widget_fetch, widget_fetch_ok_at, widget_fetch_fails, widget_fetch_pending_until"
WIDGET_HEALTHY_FOR = 86400  # 这么久内代抓成功过、且之后没失败：到期后服务器先等手机


def signals_of(row: sqlite3.Row, peer_checked_at: float | None = None) -> refresh_policy.Signals:
    return refresh_policy.Signals(
        last_seen_at=row["last_seen_at"],
        last_success_at=row["last_success_at"],
        last_change_at=row["last_change_at"],
        next_class_at=row["next_class_at"],
        refresh_requested_at=row["refresh_requested_at"],
        subscribed=bool(row["subscribed"]),
        peer_checked_at=peer_checked_at,
    )


def _peer_checked_at(conn: sqlite3.Connection, uid: int, semester_id, slots_json: str | None) -> float | None:
    """下一节课的每个 slot 都有同学（状态正常）刷到过：取其中最旧的那次；有一节没人上就是 None。

    同学刷新时若发现这节课变了，会直接把还停在旧安排的人排到队首（alert_classmates），
    所以“同学刚刷过、我没被叫醒”就等于这节课替我检查过了。
    """
    slots = [k for k in json_list(slots_json) if isinstance(k, str)]
    if not slots or semester_id is None:
        return None
    marks = ",".join("?" * len(slots))
    rows = conn.execute(
        f"""SELECT s.slot_key, MAX(t.fetched_at) AS at FROM lesson_slots s
            JOIN users u ON u.id = s.user_id
            JOIN timetables t ON t.user_id = s.user_id AND t.semester_id = s.semester_id
            WHERE s.semester_id=? AND s.slot_key IN ({marks}) AND s.user_id<>? AND u.status='ok'
            GROUP BY s.slot_key""",  # noqa: S608 - marks contains only '?' placeholders
        (semester_id, *slots, uid),
    ).fetchall()
    if len(rows) < len(slots):
        return None
    return min(r["at"] for r in rows)


def refresh_outlook(uid: int, now: float | None = None, row: sqlite3.Row | None = None) -> dict:
    """给界面展示：目标间隔、原因、预计下次刷新。"""
    now = db.now() if now is None else now
    if row is None:
        conn = db.connect()
        row = conn.execute(
            f"SELECT status, next_refresh_at, {SIGNAL_COLS} FROM users WHERE id=?",  # noqa: S608
            (uid,),
        ).fetchone()
    if not row:
        return {}
    sig = signals_of(row)
    tgt = refresh_policy.target(sig, now)
    why = refresh_policy.reason(sig, now)
    if row["status"] in ("needs_rebind", "captcha"):
        nxt = None
    elif row["status"] == "error":
        nxt = row["next_refresh_at"]
    else:
        nxt = refresh_policy.next_due(sig, now)
    pending = refresh_policy.requested(sig)
    return {
        "target_minutes": round(tgt.seconds / 60),
        "reason": why,
        "next_refresh_at": nxt,
        "pending": pending and row["status"] == "ok",
    }


def request_refresh(uid: int, reason: str, now: float | None = None, conn: sqlite3.Connection | None = None) -> None:
    """请求尽快刷新：调度器会把这个人排到队首（仍受全站预算约束）。"""
    now = db.now() if now is None else now
    sql = """UPDATE users SET refresh_requested_at=?, refresh_request_reason=?
              WHERE id=? AND status='ok' AND (refresh_requested_at IS NULL
                    OR refresh_requested_at <= COALESCE(last_success_at, 0))"""
    if conn is not None:
        conn.execute(sql, (now, reason, uid))
    else:
        with db.tx() as c:
            c.execute(sql, (now, reason, uid))


def request_if_stale(uid: int, now: float | None = None, row: sqlite3.Row | None = None) -> bool:
    """有人打开页面 / 小组件时：数据已经比他的目标间隔还旧，就排一次后台刷新。返回是否排了。"""
    now = db.now() if now is None else now
    if row is None:
        row = db.connect().execute(f"SELECT status, {SIGNAL_COLS} FROM users WHERE id=?", (uid,)).fetchone()  # noqa: S608
    if not row or row["status"] != "ok":
        return False
    sig = signals_of(row)
    if refresh_policy.requested(sig):
        return True  # 已经在排队
    if refresh_policy.overdue(sig, now) < 1:
        return False
    request_refresh(uid, "打开时数据已过期", now)
    return True


def _widget_data_fresh(last_success_at: float | None, now: float) -> bool:
    """小组件和网页各自判断数据新鲜度，读取当前配置。"""
    return bool(last_success_at and now - last_success_at < config.MANUAL_REFRESH_FRESH_SECONDS)


def widget_refresh_state(uid: int, now: float | None = None) -> dict:
    """小组件 JSON 里的 refresh：是否在排队、是否刚刷过、策略上是否已经逾期。"""
    now = db.now() if now is None else now
    row = db.connect().execute(f"SELECT status, {SIGNAL_COLS} FROM users WHERE id=?", (uid,)).fetchone()  # noqa: S608
    if not row:
        return {"pending": False, "due": False, "fresh": False}
    sig = signals_of(row)
    pending = row["status"] == "ok" and refresh_policy.requested(sig)
    fresh = _widget_data_fresh(sig.last_success_at, now)
    due = row["status"] == "ok" and not pending and not fresh and refresh_policy.overdue(sig, now) >= 1
    return {"pending": pending, "due": due, "fresh": fresh}


def widget_poll_after(uid: int, now: float | None = None) -> int | None:
    """小组件 JSON 里的 poll_after（秒）：开了代抓、状态正常的人才给，其余照脚本自己的节奏。"""
    now = db.now() if now is None else now
    row = db.connect().execute(f"SELECT status, widget_fetch, {SIGNAL_COLS} FROM users WHERE id=?", (uid,)).fetchone()  # noqa: S608
    if not row or row["status"] != "ok" or not row["widget_fetch"]:
        return None
    return round(refresh_policy.widget_poll_after(signals_of(row), now))


def push_widget_refresh(uid: int, now: float | None = None) -> dict:
    """小组件明确要求刷新：状态正常、没在排队、也不是刚刚同步过，就插到队首。

    不看目标间隔。脚本只在快上课或用户点了“刷新课表”时才调用；两分钟内刚成功过则跳过，
    避免和网站上的手动刷新抢学校。真正访问学校仍走调度器的全站预算。
    """
    now = db.now() if now is None else now
    state = widget_refresh_state(uid, now)
    if state["pending"] or state["fresh"]:
        return state
    # request_refresh 将状态检查和写入合并到同一条语句，避免先读再写。
    request_refresh(uid, "小组件请求刷新", now)
    return widget_refresh_state(uid, now)


def widget_fetch_healthy(row, now: float) -> bool:
    return bool(
        row["widget_fetch"]
        and row["widget_fetch_ok_at"]
        and not row["widget_fetch_fails"]
        and now - row["widget_fetch_ok_at"] < WIDGET_HEALTHY_FOR
    )


def _candidate_rows(conn: sqlite3.Connection, now: float) -> list[sqlite3.Row]:
    return conn.execute(
        f"""SELECT id, status, next_refresh_at, next_class_checked_at, next_class_slots, current_semester_id,
                   {WIDGET_COLS}, {SIGNAL_COLS}
            FROM users WHERE cred_mode<>'device'
              AND NOT EXISTS (SELECT 1 FROM node_dispatch WHERE kind='refresh' AND user_id=users.id)
              AND (status='ok' OR (status='error' AND next_refresh_at IS NOT NULL AND next_refresh_at <= ?))""",  # noqa: S608
        (now,),
    ).fetchall()


def candidates(
    now: float,
    limit: int,
    store_next_class: Callable[[sqlite3.Connection, int, float], float | None],
) -> list[tuple[float, int]]:
    """懒更新已过期的下一节课，然后按逾期程度排序。"""
    conn = db.connect()
    rows = _candidate_rows(conn, now)
    stale_next = [
        row["id"]
        for row in rows
        if (row["next_class_at"] and row["next_class_at"] <= now)
        or (not row["next_class_at"] and now - (row["next_class_checked_at"] or 0) > NEXT_CLASS_RECHECK)
    ]
    if stale_next:
        with db.tx() as c:
            for uid in stale_next:
                store_next_class(c, uid, now)
        # 批量重读，避免逐行重建集合和一次性绑定大量 SQL 参数。
        rows = _candidate_rows(conn, now)

    out = []
    for r in rows:
        if r["status"] == "error":
            # 失败退避已到期的人按“该刷了”处理，但排在主动请求之后
            out.append((max(refresh_policy.overdue(signals_of(r), now), 1.0), r["id"]))
            continue
        score = _score(conn, r, now)
        if score >= 1:
            out.append((score, r["id"]))
    out.sort(reverse=True)
    return out[:limit]


def _score(conn: sqlite3.Connection, row, now: float) -> float:
    """逾期程度。只有卡在检查点上的人才去查同班同学（一条按 slot 的索引查询）。

    手机正在代抓、或这个人的小组件最近都能代抓时，到期后先给手机留一段宽限（见 refresh_policy），
    宽限内返回 0：服务器不碰学校。
    """
    sig, score = _overdue(conn, row, now)
    if score >= 1 and _waiting_for_widget(row, sig, now):
        return 0.0
    return score


def _overdue(conn: sqlite3.Connection, row, now: float) -> tuple[refresh_policy.Signals, float]:
    sig = signals_of(row)
    cp = refresh_policy.checkpoint(sig, now)
    if cp and now >= cp[0] and not refresh_policy.requested(sig):
        peer = _peer_checked_at(conn, row["id"], row["current_semester_id"], row["next_class_slots"])
        if peer:
            sig = signals_of(row, peer)
    return sig, refresh_policy.overdue(sig, now)


def waiting_for_phone(conn, row, now: float) -> bool:
    """已经到期，但服务器正让给手机代抓（管理员页展示用）。"""
    if row["status"] != "ok":
        return False
    sig, score = _overdue(conn, row, now)
    return score >= 1 and _waiting_for_widget(row, sig, now)


def _waiting_for_widget(row, sig: refresh_policy.Signals, now: float) -> bool:
    if not row["widget_fetch"]:
        return False
    if (row["widget_fetch_pending_until"] or 0) > now:
        return True  # 任务刚交给手机，它正在向学校要
    if not widget_fetch_healthy(row, now):
        return False
    grace = refresh_policy.widget_grace_until(sig, now)
    return grace is not None and now < grace


def still_due(uid: int, now: float | None = None) -> bool:
    """真正开刷前再看一眼：期间可能有人手动刷过了。"""
    now = db.now() if now is None else now
    conn = db.connect()
    row = conn.execute(
        f"""SELECT id, status, next_refresh_at, next_class_slots, current_semester_id, {WIDGET_COLS}, {SIGNAL_COLS}
            FROM users WHERE id=? AND cred_mode<>'device'
              AND NOT EXISTS (SELECT 1 FROM node_dispatch WHERE kind='refresh' AND user_id=users.id)""",  # noqa: S608
        (uid,),
    ).fetchone()
    if not row:
        return False
    if row["status"] == "error":
        return bool(row["next_refresh_at"]) and row["next_refresh_at"] <= now
    # 同一个 tick 里同班同学可能刚替他检查过下一节课
    return row["status"] == "ok" and _score(conn, row, now) >= 1


def alert_classmates(uid: int, semester_id, old: list, new: list) -> int:
    """课表变了：同班里还停在旧安排的人，请求他尽快刷新。返回人数。"""
    old = [a for a in old if isinstance(a, dict)]
    new = [a for a in new if isinstance(a, dict)]
    stale_lines = {lesson_line(a) for a in old}
    slots = sorted({slot_key(semester_id, a) for a in old})
    touched = {course_key(semester_id, a) for a in old}
    extra: dict[str, set[str]] = {}
    for a in new:
        ck = course_key(semester_id, a)
        if ck not in touched:
            extra.setdefault(ck, set()).add(lesson_line(a))
    if not slots and not extra:
        return 0
    now = db.now()
    alerted = 0
    with db.tx() as c:
        rows = c.execute(
            f"""SELECT DISTINCT s.user_id, t.data_json FROM lesson_slots s
                JOIN timetables t ON t.user_id = s.user_id AND t.semester_id = s.semester_id
                WHERE s.semester_id=? AND s.user_id<>?
                  AND (s.slot_key IN ({",".join("?" * len(slots))}) OR s.course_key IN ({",".join("?" * len(extra))}))""",  # noqa: S608
            (semester_id, uid, *slots, *extra),
        ).fetchall()
        for r in rows:
            payload = decrypt_timetable_data(r["data_json"], r["user_id"])
            acts = [a for a in (payload.get("activities") if payload else None) or [] if isinstance(a, dict)]
            lines = {lesson_line(a) for a in acts}
            mine = {course_key(semester_id, a) for a in acts}
            missing = any(ck in mine and not want <= lines for ck, want in extra.items())
            if lines & stale_lines or missing:
                request_refresh(r["user_id"], "同班同学的课表有变动", now, conn=c)
                alerted += 1
    return alerted
