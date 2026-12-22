"""按校历计算下一节课和 iCalendar 订阅内容。"""

from __future__ import annotations

import datetime as dt
import hashlib
import logging
from collections import defaultdict
from collections.abc import Mapping
from zoneinfo import ZoneInfo

from .. import db, ics, widget
from ..academic_ops import cache as academic_cache
from ..config import TIMEZONE
from .diff import slot_key
from .timetable_store import decrypt_timetable_data, resolve_monday

log = logging.getLogger("kebiao.service.calendar")

NEXT_CLASS_LOOKAHEAD_DAYS = 60


def _group_lessons_by_weekday(view: dict) -> dict[int, list[tuple[dt.time, str, set[int]]]]:
    acts = [a for a in (view.get("activities") or []) if isinstance(a, dict)]
    units = ics.unit_times(acts)
    sid = view["semester_id"]
    by_weekday: dict[int, list[tuple[dt.time, str, set[int]]]] = defaultdict(list)
    for a in acts:
        wd = a.get("weekday")
        weeks = {w for w in (a.get("weekIndexes") or []) if isinstance(w, int)}
        if not isinstance(wd, int) or not 1 <= wd <= 7 or not weeks:
            continue
        lesson = widget._lesson(a, units, {})
        if not lesson:
            continue
        h, m = map(int, lesson["start"].split(":"))
        by_weekday[wd].append((dt.time(h, m), slot_key(sid, a), weeks))
    return by_weekday


def next_class(view: dict | None, now: float) -> tuple[float | None, list[str]]:
    """列出下一次开课的时刻和该时刻开始的全部课程标识。"""
    if not view or not view.get("week1_monday"):
        return None, []
    try:
        week1 = dt.date.fromisoformat(view["week1_monday"])
    except (TypeError, ValueError):
        return None, []
    by_weekday = _group_lessons_by_weekday(view)
    if not by_weekday:
        return None, []
    tz = ZoneInfo(TIMEZONE)
    today = dt.datetime.fromtimestamp(now, tz).date()
    for i in range(NEXT_CLASS_LOOKAHEAD_DAYS):
        day = today + dt.timedelta(days=i)
        day_items = by_weekday.get(day.isoweekday())
        if not day_items:
            continue
        week = widget.week_of(day, week1)
        starts = [
            (at, sk)
            for t_start, sk, weeks in day_items
            if week in weeks and (at := dt.datetime.combine(day, t_start, tz).timestamp()) > now
        ]
        if starts:
            first = min(at for at, _k in starts)
            return first, sorted({k for at, k in starts if at == first})
    return None, []


def ics_body(
    uid: int,
    student_id: str,
    alarm_minutes: int,
    overrides: Mapping[str, str],
    cache: dict[int, tuple[tuple, str, str]],
) -> tuple[str, str]:
    """一次查出全部学期。按影响正文的全部输入缓存，返回 (正文哈希/ETag, 正文)。"""
    conn = db.connect()
    rows = conn.execute(
        """SELECT t.semester_id, t.semester_name, t.data_json, t.fetched_at, s.week1_monday AS db_week1
           FROM timetables t LEFT JOIN semesters s ON s.semester_id = t.semester_id
           WHERE t.user_id=? ORDER BY t.semester_id""",
        (uid,),
    ).fetchall()
    # 校历可能被 semesters.json 或别的用户刷新改掉；把影响正文的输入都放进缓存键
    exam_data = academic_cache.cache_get(uid, "exams", "default") or {}
    exam_rows = exam_data.get("exams") or []
    key = (
        student_id,
        tuple((r["semester_id"], r["semester_name"], r["db_week1"], r["fetched_at"]) for r in rows),
        tuple(sorted(overrides.items())),
        alarm_minutes,
        exam_data.get("fetched_at"),
        len(exam_rows),
    )
    cached = cache.get(uid)
    if cached and cached[0] == key:
        return cached[1], cached[2]
    sems = []
    for r in rows:
        name = r["semester_name"]
        week1 = resolve_monday(r["semester_id"], name, r["db_week1"], overrides)
        if not week1:
            continue
        try:
            payload = decrypt_timetable_data(r["data_json"], uid)
            if not isinstance(payload, dict):
                raise ValueError("not an object")
            dt.date.fromisoformat(week1)  # 坏日期跳过，不影响其他学期
        except (TypeError, ValueError):
            log.warning("user %s semester %s: skip invalid stored timetable/week1", uid, r["semester_id"])
            continue
        view = {
            "semester_id": r["semester_id"],
            "semester_name": name,
            **payload,
        }
        sems.append((view, week1))
    body = ics.build(student_id, sems, alarm_minutes, exams=exam_rows)
    # ETag 必须跟随正文（校历/学期数据变化时正文会变），不能只看 fetched_at
    version = hashlib.sha256(body.encode()).hexdigest()[:24]
    cache[uid] = (key, version, body)
    return version, body
