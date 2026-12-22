"""移动端上交的课表、登录态与小组件 Cookie 更新。此处只做校验和转换。"""

from __future__ import annotations

import datetime as dt
import math
import re
import sqlite3
from dataclasses import dataclass

from .. import cas, jwxt
from .timetable_store import json_list

_BAD_COOKIE_CHARS = re.compile(r"[\x00-\x1f\x7f;]")
APP_COOKIE_HOSTS = frozenset({cas.AUTH_HOST, "jwxt.nufe.edu.cn"})
APP_COOKIE_MAX = 40


def app_cookies(raw) -> list[dict]:
    """App 交来的学校 cookie：只收学校两个域名下的、格式干净的；其余一律丢弃。"""
    out = []
    for c in raw[:APP_COOKIE_MAX] if isinstance(raw, list) else []:
        if not isinstance(c, dict):
            continue
        name, value = c.get("name"), c.get("value")
        domain, path = str(c.get("domain") or "").lstrip("."), c.get("path") or "/"
        if (
            not isinstance(name, str)
            or not isinstance(value, str)
            or not isinstance(path, str)
            or domain not in APP_COOKIE_HOSTS
            or not name
            or len(name) > 128
            or len(value) > 4096
            or _BAD_COOKIE_CHARS.search(name + value)
            or not path.startswith("/")
        ):
            continue
        if name == "CASTGC" and domain != cas.AUTH_HOST:
            continue
        expires = c.get("expires")
        out.append(
            {
                "name": name,
                "value": value,
                "domain": domain,
                "path": path[:256],
                "secure": True,
                "expires": int(expires) if isinstance(expires, int | float) and 0 < expires < 2**63 else None,
            }
        )
    return out


def merge_phone_cookies(cookies: list[dict], updates) -> list[dict]:
    """手机收到的新 cookie 值：只更新已有的、教务域名下的同名 cookie，不接受新增名字、别的域名或控制字符。"""
    if not isinstance(updates, list):
        return cookies
    fresh = {}
    for u in updates[:50]:
        if (
            isinstance(u, dict)
            and isinstance(u.get("name"), str)
            and isinstance(u.get("value"), str)
            and len(u["value"]) <= 4096
            and not _BAD_COOKIE_CHARS.search(u["value"])
        ):
            fresh[u["name"]] = u["value"]
    out = []
    for ck in cookies:
        if (
            isinstance(ck, dict)
            and ck.get("name") in fresh
            and ck.get("name") != "CASTGC"
            and str(ck.get("domain", "")).lstrip(".") == "jwxt.nufe.edu.cn"
        ):
            out.append({**ck, "value": fresh[ck["name"]]})
        else:
            out.append(ck)
    return out


class DevicePushRejected(Exception):
    """手机推来的课表不能用：给 App 看的原因。"""


DEVICE_PUSH_MAX_ACTIVITIES = 600


@dataclass(frozen=True)
class DeviceTimetable:
    semester_id: int
    semester_name: str
    updated_at: float
    week1_monday: str | None
    student: dict
    activities: list[dict]

    def for_user(self, user: sqlite3.Row) -> dict | None:
        """事务内核对本人和新鲜度，沿用本站学期列表。旧推送返回 None。"""
        code = str(self.student.get("code") or "")
        if code and code != user["student_id"]:
            raise DevicePushRejected("课表不是本人的")
        if user["current_semester_id"] == self.semester_id and (user["last_success_at"] or 0) >= self.updated_at:
            return None
        semesters = [x for x in json_list(user["semesters_json"]) if isinstance(x, dict)]
        if not any(x.get("id") == self.semester_id for x in semesters):
            semesters.append({"id": self.semester_id, "name": self.semester_name})
        return {
            "semester_id": self.semester_id,
            "semester_name": self.semester_name,
            "current_semester_id": self.semester_id,
            "semesters": semesters,
            "week1_monday": self.week1_monday,
            "student": {**self.student, "code": user["student_id"]},
            "activities": self.activities,
        }


def _optional_monday(value: object) -> str | None:
    if not isinstance(value, str) or not re.fullmatch(r"\d{4}-\d{2}-\d{2}", value):
        return None
    try:
        day = dt.date.fromisoformat(value)
    except ValueError:
        return None
    return value if day.weekday() == 0 else None


def parse_device_timetable(body: dict, now: float) -> DeviceTimetable:
    """在加锁前规范化手机推送的原始排课，避免在写事务中做解析。"""
    sid = body.get("semester_id")
    name = body.get("semester_name")
    acts = body.get("activities")
    updated = body.get("updated_at")
    if (
        not isinstance(sid, int)
        or isinstance(sid, bool)
        or not 1 <= sid <= 2_000_000
        or not isinstance(name, str)
        or not 0 < len(name) <= 64
        or not isinstance(acts, list)
        or len(acts) > DEVICE_PUSH_MAX_ACTIVITIES
        or not isinstance(updated, int | float)
        or isinstance(updated, bool)
        or updated <= 0
        or (isinstance(updated, float) and not math.isfinite(updated))
    ):
        raise DevicePushRejected("课表格式不正确")
    student = body.get("student")
    if not isinstance(student, dict):
        student = {}
    try:
        normalized = jwxt.normalize(
            {
                "studentTableVms": [
                    {
                        "name": student.get("name"),
                        "code": student.get("code"),
                        "activities": acts,
                    }
                ]
            }
        )
    except (TypeError, ValueError, OverflowError):
        raise DevicePushRejected("课表格式不正确") from None
    return DeviceTimetable(
        semester_id=sid,
        semester_name=name,
        updated_at=float(min(updated, now)),
        week1_monday=_optional_monday(body.get("week1_monday")),
        student=normalized["student"],
        activities=normalized["activities"],
    )
