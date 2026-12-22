"""Pure parsers, validators, error classifiers, and cURL formatter for course selection."""
from __future__ import annotations

import json
import re
from datetime import datetime
from typing import Any

from ..polite import USER_AGENT
from .models import API_BASE, TZ, SelectionError


def epoch(value: str | None) -> float | None:
    if not value:
        return None
    try:
        return datetime.strptime(value.strip(), "%Y-%m-%d %H:%M:%S").replace(tzinfo=TZ).timestamp()
    except ValueError:
        return None


def int_id(value: Any) -> int | None:
    if isinstance(value, bool):
        return None
    if isinstance(value, int):
        return value
    if isinstance(value, str):
        text = value.strip()
        if text.isdigit():
            return int(text)
    return None


def taken_count(value: Any) -> int | None:
    if isinstance(value, bool):
        return None
    if isinstance(value, int):
        return value if value >= 0 else None
    if isinstance(value, float) and value.is_integer():
        return int(value) if value >= 0 else None
    if isinstance(value, str):
        head = value.strip().split("-", 1)[0]
        if head.isdigit():
            return int(head)
    return None


def message_value(value: Any) -> str:
    if isinstance(value, str):
        return value.strip()
    if isinstance(value, dict):
        for key in ("textZh", "text", "textEn", "message", "msg", "detail", "reason"):
            text = message_value(value.get(key))
            if text:
                return text
    if isinstance(value, list):
        return "；".join(text for item in value if (text := message_value(item)))
    return ""


def upstream_message(body: Any) -> str:
    if isinstance(body, str):
        return body.strip()
    if not isinstance(body, dict):
        return ""
    for key in ("errorMessage", "errMsg", "errorMsg", "message", "msg", "error", "errors", "detail"):
        text = message_value(body.get(key))
        if text:
            return text
    return ""


def short_message(value: str, fallback: str) -> str:
    text = re.sub(r"\s+", " ", value).strip()
    return (text or fallback)[:500]


def error_message(data: Any) -> str:
    message = upstream_message(data)
    if message:
        return short_message(message, "选课失败")
    if isinstance(data, dict) and data:
        return short_message(json.dumps(data, ensure_ascii=False, default=str), "学校未返回选课结果")
    return "学校未返回选课结果"


def capacity_error(message: str) -> bool:
    return bool(re.search(
        r"人数.{0,8}(?:满|超)|(?:名额|容量|余量).{0,6}(?:不足|已满|为零|为0)|剩余.{0,6}(?:不足|0|零)|\bfull\b",
        message,
        re.I,
    ))


def turn_from_raw(raw: dict[str, Any], student_id: int) -> dict[str, Any] | None:
    turn_id = raw.get("id")
    if not isinstance(turn_id, int):
        return None
    date_range = raw.get("selectDateTimeRange") or {}
    return {
        "id": turn_id,
        "student_id": student_id,
        "name": str(raw.get("name") or f"选课批次 {turn_id}"),
        "start_at": epoch(date_range.get("startDateTime")),
        "end_at": epoch(date_range.get("endDateTime")),
        "start_text": raw.get("selectDateTimeText"),
        "allow_enter": bool(raw.get("allowEnter")),
        "limit_count": int(raw.get("limitCount") or 1),
        "limit_count_known": int(raw.get("limitCount") or 0) > 0,
        "rules": [str(x) for x in raw.get("addRulesText") or []],
        "virtual_wallet": bool((raw.get("turnMode") or {}).get("enableVirtualWallet")),
    }


def parse_lesson(raw: dict[str, Any], selected: set[int]) -> dict[str, Any] | None:
    lesson_id = int_id(raw.get("id"))
    if lesson_id is None:
        return None
    groups = [
        {"id": gid, "no": g.get("no"), "default": bool(g.get("default"))}
        for g in raw.get("scheduleGroups") or []
        if isinstance(g, dict) and (gid := int_id(g.get("id"))) is not None
    ]
    schedule_group_id = _pick_schedule_group(groups, raw.get("scheduleGroupAssoc"))
    course = raw.get("course") or {}
    minor = raw.get("minorCourse") or {}
    campus = raw.get("campus") or {}
    return {
        "id": lesson_id,
        "course_id": int_id(course.get("id")),
        "code": str(raw.get("code") or ""),
        "name": str(minor.get("nameZh") or raw.get("nameZh") or course.get("nameZh") or ""),
        "course_name": str(course.get("nameZh") or ""),
        "teachers": [str(t.get("nameZh") or "") for t in raw.get("teachers") or [] if isinstance(t, dict)],
        "time": str((raw.get("dateTimePlace") or {}).get("textZh") or ""),
        "campus": str(campus.get("nameZh") or ""),
        "limit_count": raw.get("limitCount"),
        "selected_count": None,
        "credits": course.get("credits"),
        "schedule_group_id": schedule_group_id,
        "schedule_groups": groups,
        "course_pack": raw.get("coursePackAssoc"),
        "selected": lesson_id in selected,
    }


def _pick_schedule_group(groups: list[dict[str, Any]], fallback: Any) -> int | None:
    non_default = [g for g in groups if not g["default"]]
    if len(groups) > 1 and len(non_default) == 1:
        return int(non_default[0]["id"])
    if groups:
        default = next((g for g in groups if g["default"]), groups[0])
        return int(default["id"])
    return int_id(fallback)


def turn_tabs(options: dict[str, Any]) -> list[dict[str, str]]:
    turn_tab = (options.get("turn") or {}).get("turnTab") or {}
    if not isinstance(turn_tab, dict):
        return []
    spec = (
        ("showPlanTab", "plan", "planTabName", "方案内课程"),
        ("showPublicCourseTab", "public", "publicCourseTabName", "公选课"),
        ("showRetakeTab", "retake", "retakeTabName", "重修课程"),
        ("showAcrossMajorTab", "cross", "acrossMajorTabName", "跨专业课程"),
    )
    tabs = [
        {"id": tab_id, "label": str(turn_tab.get(name_key) or default_label)}
        for flag, tab_id, name_key, default_label in spec
        if turn_tab.get(flag)
    ]
    if turn_tab.get("showAllCourseTab"):
        tabs.append({"id": "all", "label": "全部课程"})
    return tabs


def resolve_target_scopes(tab_ids: list[str], scope: str | None) -> tuple[list[str], str]:
    if scope is not None:
        cleaned = scope.strip()
        if cleaned not in ("default", "plan", "public", "retake", "cross", "all"):
            raise SelectionError("该选课批次未开放所选课程分类", 400)
        if cleaned != "default" and tab_ids and cleaned not in tab_ids:
            raise SelectionError("该选课批次未开放所选课程分类", 400)
        if cleaned != "default":
            return [cleaned], cleaned
    if not tab_ids:
        return ["default"], "default"
    personal = [t for t in tab_ids if t in ("plan", "public", "retake")]
    if personal:
        return personal, personal[0] if len(personal) == 1 else "default"
    return [tab_ids[0]], tab_ids[0]


def extract_plan_course_ids(data: Any) -> tuple[list[int], int | None]:
    if not isinstance(data, dict):
        return [], None
    program_id = int_id(data.get("programId"))
    course_ids: list[int] = []
    seen: set[int] = set()

    def walk(modules: Any) -> None:
        if not isinstance(modules, list):
            return
        for mod in modules:
            if not isinstance(mod, dict):
                continue
            for course in mod.get("planCourses") or []:
                if not isinstance(course, dict):
                    continue
                cid = int_id(course.get("id"))
                if cid is not None and cid not in seen:
                    seen.add(cid)
                    course_ids.append(cid)
            walk(mod.get("children"))

    walk(data.get("courseModules"))
    return course_ids, program_id


def extract_retake_course_ids(data: Any, *, include_substitute: bool = False) -> list[int]:
    if not isinstance(data, list):
        return []
    course_ids: list[int] = []
    seen: set[int] = set()
    for item in data:
        if not isinstance(item, dict):
            continue
        cid = int_id(item.get("id"))
        if cid is not None and cid not in seen:
            seen.add(cid)
            course_ids.append(cid)
        if include_substitute:
            for sub in item.get("substituteCourseProfileVms") or []:
                if not isinstance(sub, dict):
                    continue
                sub_cid = int_id((sub.get("substituteCourse") or {}).get("id"))
                if sub_cid is not None and sub_cid not in seen:
                    seen.add(sub_cid)
                    course_ids.append(sub_cid)
    return course_ids


def shell_quote(value: str) -> str:
    cleaned = value.replace("\r", "").replace("\n", "")
    return "'" + cleaned.replace("'", "'\\''") + "'"


def format_add_request_curl(
    student_id: int,
    turn_id: int,
    lesson_id: int,
    *,
    token: str,
    schedule_group_id: int | None = None,
    course_pack: int | None = None,
    cookie_header: str = "",
    user_agent: str | None = None,
) -> str:
    url = API_BASE + "/add-request"
    request_dto: dict[str, Any] = {"lessonAssoc": lesson_id, "virtualCost": None}
    if schedule_group_id is not None:
        request_dto["scheduleGroupAssoc"] = schedule_group_id
    payload = {
        "studentAssoc": student_id,
        "courseSelectTurnAssoc": turn_id,
        "requestMiddleDtos": [request_dto],
        "coursePackAssoc": course_pack,
    }
    body = json.dumps(payload, ensure_ascii=False, separators=(",", ":"))
    headers = [
        ("Content-Type", "application/json"),
        ("Accept", "application/json, text/plain, */*"),
        ("Authorization", token),
        ("Origin", "https://jwxt.nufe.edu.cn"),
        ("Referer", "https://jwxt.nufe.edu.cn/course-selection/"),
        ("Accept-Language", "zh-CN,zh;q=0.9"),
        ("User-Agent", user_agent or USER_AGENT),
    ]
    if cookie_header:
        headers.append(("Cookie", cookie_header))
    parts = [f"curl {shell_quote(url)}", "-X 'POST'"]
    parts.extend(f"-H {shell_quote(f'{k}: {v}')}" for k, v in headers)
    parts.append(f"--data-raw {shell_quote(body)}")
    return " \\\n".join(parts)
