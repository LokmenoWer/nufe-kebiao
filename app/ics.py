"""把课表导出为 iCalendar（每个排课 × 每个上课周 → 一个事件）。"""
from __future__ import annotations

import datetime as dt
import hashlib
import logging
from typing import Any

from .config import TIMEZONE

log = logging.getLogger("kebiao.ics")

_VTIMEZONE = [
    "BEGIN:VTIMEZONE", f"TZID:{TIMEZONE}",
    "BEGIN:STANDARD", "DTSTART:19700101T000000", "TZOFFSETFROM:+0800", "TZOFFSETTO:+0800", "TZNAME:CST",
    "END:STANDARD", "END:VTIMEZONE",
]


def _esc(s: str) -> str:
    return (str(s).replace("\\", "\\\\").replace(";", "\\;").replace(",", "\\,")
            .replace("\r\n", "\\n").replace("\n", "\\n").replace("\r", "\\n"))


def _fold(line: str) -> str:
    """RFC5545：每行最多 75 字节，续行以空格开头（不在 UTF-8 字符中间切断）。"""
    if len(line.encode()) <= 75:
        return line
    out: list[str] = []
    cur = b""
    for ch in line:
        b = ch.encode()
        if len(cur) + len(b) > (75 if not out else 74):
            out.append(cur.decode())
            cur = b""
        cur += b
    out.append(cur.decode())
    return "\r\n ".join(out)


def _hm(s: Any) -> tuple[int, int] | None:
    try:
        h_str, m_str = str(s).split(":")[:2]
        h, m = int(h_str), int(m_str)
    except (ValueError, AttributeError, TypeError):
        return None
    if 0 <= h <= 23 and 0 <= m <= 59:
        return h, m
    return None


def unit_times(activities: list[dict[str, Any]]) -> dict[int, tuple[str, str]]:
    """从已知时间的课推出 '第 n 节' 的起止时间，给缺时间的课兜底。"""
    starts: dict[int, str] = {}
    ends: dict[int, str] = {}
    for a in activities:
        su, eu = a.get("startUnit"), a.get("endUnit")
        if isinstance(su, int) and a.get("startTime"):
            starts.setdefault(su, str(a["startTime"]))
        if isinstance(eu, int) and a.get("endTime"):
            ends.setdefault(eu, str(a["endTime"]))
    return {u: (starts.get(u, ""), ends.get(u, "")) for u in set(starts) | set(ends)}


ALARM_MAX = 120


def parse_alarm(value: Any) -> int:
    """订阅链接里的 ?alarm=N：上课前 N 分钟提醒。缺省、非法或 0 都是不提醒。"""
    try:
        n = int(str(value).strip())
    except (TypeError, ValueError):
        return 0
    return n if 0 < n <= ALARM_MAX else 0


def _alarm(minutes: int, summary: str) -> list[str]:
    return ["BEGIN:VALARM", "ACTION:DISPLAY", f"TRIGGER:-PT{minutes}M",
            f"DESCRIPTION:{_esc(summary)}", "END:VALARM"]


def _semester_events(
    student_id: str,
    stamp: str,
    tt: dict[str, Any],
    week1: str,
    alarm_minutes: int,
) -> list[str]:
    try:
        monday = dt.date.fromisoformat(week1)
    except (TypeError, ValueError):
        log.warning("skip semester %s: invalid week1 date %r", tt.get("semester_id"), week1)
        return []
    activities = tt.get("activities") or []
    units = unit_times(activities)
    lines: list[str] = []
    for a in activities:
        weekday = a.get("weekday")
        if not isinstance(weekday, int) or not 1 <= weekday <= 7:
            continue
        st = _hm(a.get("startTime") or units.get(a.get("startUnit"), ("", ""))[0])
        et = _hm(a.get("endTime") or units.get(a.get("endUnit"), ("", ""))[1])
        if not st or not et or (et[0], et[1]) <= (st[0], st[1]):
            continue
        loc = " ".join(x for x in (a.get("campus", ""), a.get("room") or a.get("building", "")) if x)
        desc = f"{'、'.join(a.get('teachers') or [])}\n第{a.get('startUnit')}-{a.get('endUnit')}节  {a.get('weeksStr', '')}周"
        course_name = str(a.get("courseName", ""))
        for w in a.get("weekIndexes") or []:
            if not isinstance(w, int) or not 1 <= w <= 60:
                continue
            day = monday + dt.timedelta(weeks=w - 1, days=weekday - 1)
            uid_raw = f"{student_id}|{tt.get('semester_id')}|{course_name}|{weekday}|{a.get('startUnit')}|{w}"
            uid = hashlib.sha1(uid_raw.encode()).hexdigest()  # noqa: S324 - stable RFC5545 UID
            lines += [
                "BEGIN:VEVENT", f"UID:{uid}@nufe-kebiao", f"DTSTAMP:{stamp}",
                f"DTSTART;TZID={TIMEZONE}:{day:%Y%m%d}T{st[0]:02d}{st[1]:02d}00",
                f"DTEND;TZID={TIMEZONE}:{day:%Y%m%d}T{et[0]:02d}{et[1]:02d}00",
                f"SUMMARY:{_esc(course_name)}", f"LOCATION:{_esc(loc)}",
                f"DESCRIPTION:{_esc(desc)}",
                *(_alarm(alarm_minutes, course_name) if alarm_minutes > 0 else []),
                "END:VEVENT",
            ]
    return lines


def _exam_events(student_id: str, stamp: str, exams: list[dict[str, Any]], alarm_minutes: int) -> list[str]:
    now = dt.datetime.now(dt.timezone.utc)
    lines: list[str] = []
    for exam in exams:
        if not isinstance(exam, dict):
            continue
        try:
            start = dt.datetime.fromisoformat(str(exam.get("start_at") or ""))
            end = dt.datetime.fromisoformat(str(exam.get("end_at") or ""))
        except ValueError:
            continue
        if start.tzinfo is None or end.tzinfo is None or end <= start or end <= now:
            continue
        course = str(exam.get("course") or "未命名考试")
        summary = f"[{exam.get('type') or '考试'}] {course}"
        location = " ".join(str(x) for x in (exam.get("campus"), exam.get("room") or exam.get("building")) if x)
        seat = exam.get("seat_no")
        description = f"{exam.get('type') or '考试'}\n{course}" + (f"\n座位号：{seat}" if seat not in (None, "") else "")
        uid = hashlib.sha1(f"{student_id}|exam|{exam.get('exam_id')}|{course}|{start.isoformat()}".encode()).hexdigest()  # noqa: S324
        lines += [
            "BEGIN:VEVENT", f"UID:{uid}@nufe-kebiao", f"DTSTAMP:{stamp}",
            f"DTSTART:{start.astimezone(dt.timezone.utc):%Y%m%dT%H%M%SZ}",
            f"DTEND:{end.astimezone(dt.timezone.utc):%Y%m%dT%H%M%SZ}",
            f"SUMMARY:{_esc(summary)}", f"LOCATION:{_esc(location)}", f"DESCRIPTION:{_esc(description)}",
            *(_alarm(alarm_minutes, summary) if alarm_minutes > 0 else []),
            "END:VEVENT",
        ]
    return lines


def build(
    student_id: str,
    semesters: list[tuple[dict[str, Any], str]],
    alarm_minutes: int = 0,
    exams: list[dict[str, Any]] | None = None,
) -> str:
    """semesters: [(timetable_view, week1_monday_iso)]；exams 为可选的考试事件。"""
    stamp = dt.datetime.now(dt.timezone.utc).strftime("%Y%m%dT%H%M%SZ")
    lines = [
        "BEGIN:VCALENDAR", "VERSION:2.0", "PRODID:-//nufe-kebiao//CN", "CALSCALE:GREGORIAN",
        "METHOD:PUBLISH", "X-WR-CALNAME:南财课表", "X-WR-CALDESC:南京财经大学课表（非官方）",
        f"X-WR-TIMEZONE:{TIMEZONE}", "REFRESH-INTERVAL;VALUE=DURATION:PT1H", *_VTIMEZONE,
    ]
    for tt, week1 in semesters:
        lines.extend(_semester_events(student_id, stamp, tt, week1, alarm_minutes))
    if exams:
        lines.extend(_exam_events(student_id, stamp, exams, alarm_minutes))
    lines.append("END:VCALENDAR")
    return "\r\n".join(_fold(line) for line in lines) + "\r\n"
