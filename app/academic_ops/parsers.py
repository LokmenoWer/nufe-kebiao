"""Strictly typed pure parsers and normalizers for NUFE jwxt academic pages/APIs."""
from __future__ import annotations

import ast
import datetime as dt
import html as html_lib
import re
from typing import Any

from .cache import AcademicError

_WEEKDAYS = {"一": 1, "二": 2, "三": 3, "四": 4, "五": 5, "六": 6, "日": 7, "天": 7}
_UNIT_TIMES = {
    1: ("08:20", "09:05"), 2: ("09:15", "10:00"), 3: ("10:15", "11:00"),
    4: ("11:10", "11:55"), 5: ("13:00", "13:45"), 6: ("13:55", "14:40"),
    7: ("14:55", "15:40"), 8: ("15:50", "16:35"), 9: ("16:45", "17:30"),
    10: ("18:30", "19:15"), 11: ("19:25", "20:10"), 12: ("20:20", "21:05"),
}
# 移动教务公布的节次。旧学期的教室排课也可能使用上方的作息。
_MOBILE_UNITS = {
    1: ("08:20", "09:00"), 2: ("09:05", "09:45"), 3: ("10:00", "10:40"),
    4: ("10:45", "11:25"), 5: ("11:35", "12:15"), 6: ("13:30", "14:10"),
    7: ("14:15", "14:55"), 8: ("15:10", "15:50"), 9: ("15:55", "16:35"),
    10: ("16:45", "17:25"), 11: ("18:30", "19:10"), 12: ("19:20", "20:00"),
    13: ("20:10", "20:50"),
}


def as_dict(value: Any) -> dict[str, Any]:
    return value if isinstance(value, dict) else {}


def _text(value: Any) -> str:
    if not isinstance(value, str):
        return ""
    value = value.strip()
    return "" if value.lower() == "null" else value


def normalize_classmates(rows: Any) -> list[dict[str, Any]]:
    """只保留名单显示字段。在跳过无效行前编号，同名学生仍是不同的记录。"""
    if not isinstance(rows, list):
        raise AcademicError("同学名单格式异常")
    result = []
    for position, raw in enumerate(rows, 1):
        record = as_dict(raw)
        name = _text(record.get("nameZh")) or _text(record.get("name"))
        if not name:
            continue
        value = record.get("code")
        code = str(value) if type(value) is int and value > 0 else _text(value)
        result.append({
            "name": name, "student_code": code or None,
            "position": position, "adminclass": _text(record.get("adminclass")) or None,
        })
    return result


def _positive(value: Any) -> int | None:
    if type(value) in (int, str) and re.fullmatch(r"[0-9]{1,10}", str(value)):
        number = int(value)
        return number if 0 < number <= 2_147_483_647 else None
    return None


def personal_lesson_ids(student: dict) -> set[int]:
    """只在已核对学号的个人课表内取 ID。lessonSearchVms 还包含未发布排课的课程。"""
    result = set()
    for field, key in (("activities", "lessonId"), ("lessonSearchVms", "id")):
        items = student.get(field)
        if not isinstance(items, list):
            continue
        for item in items:
            row = as_dict(item)
            value = row.get(key, row.get("lesson_id") if field == "activities" else None)
            if lid := _positive(value):
                result.add(lid)
    return result


def normalize_student_courses(data: Any) -> list[dict[str, Any]]:
    """学期课程含无固定节次的教学班。仅提取课程、教师、人数和上课日期地点。"""
    if not isinstance(data, list):
        raise AcademicError("移动教务课程列表格式异常")
    courses = []
    seen = set()
    for item in data:
        row = as_dict(item)
        lesson_id = _positive(row.get("id"))
        course = as_dict(row.get("course"))
        name = _text(course.get("nameZh")) or _text(row.get("nameZh"))
        if not lesson_id or lesson_id in seen or not name:
            continue
        seen.add(lesson_id)
        teachers = row.get("teacherAssignmentList")
        schedules = row.get("schedules")
        meetings = []
        for raw_slot in schedules if isinstance(schedules, list) else []:
            slot = as_dict(raw_slot)
            date = date_only(slot.get("date"))
            if not date:
                continue
            original = date_only(slot.get("originalDate"))
            meetings.append({
                "date": date, "original_date": original if original != date else None,
                "start": _school_time(slot.get("startTime")), "end": _school_time(slot.get("endTime")),
                "room": _text(as_dict(slot.get("room")).get("nameZh")) or _text(slot.get("customPlace")),
                "teacher": _text(slot.get("teacherName")),
            })
        credit = as_number(course.get("credits"))
        courses.append({
            "lesson_id": lesson_id, "name": name, "code": _text(row.get("code")),
            "course_type": _text(as_dict(row.get("courseType")).get("nameZh")),
            "credits": credit if credit is not None and 0 <= credit <= 1000 else None,
            "student_count": _positive(row.get("stdCount")),
            "teachers": [_text(t) for t in teachers if _text(t)] if isinstance(teachers, list) else [],
            "unpublished": row.get("scheduleState") == "unpublish",
            "meetings": sorted(meetings, key=lambda m: (m["date"], m["start"])),
        })
    return courses


def normalize_calendar(semesters: Any, events: Any, semester_id: int) -> dict[str, Any]:
    if not isinstance(semesters, list) or not isinstance(events, list):
        raise AcademicError("移动教务校历格式异常")
    semester = next((s for s in semesters if _positive(as_dict(s).get("id")) == semester_id), None)
    if not semester:
        raise AcademicError("校历中暂无这个学期", 404)
    start, end = date_only(semester.get("startDate")), date_only(semester.get("endDate"))
    weeks = semester.get("weekIndices")
    if not start or not end or start > end or not isinstance(weeks, list) or not 1 <= len(weeks) <= 60:
        raise AcademicError("学校未提供有效的学期起止日期或周次")
    items = []
    for raw in events:
        event = as_dict(raw)
        a, b = date_only(event.get("startDate")), date_only(event.get("endDate"))
        name = _text(event.get("nameZh")) or _text(event.get("name"))
        if a and b and a <= b and name:
            items.append({"name": name, "start": a, "end": b})
    return {
        "start": start, "end": end, "weeks": len(weeks), "sunday_first": semester.get("weekStartOnSunday") is True,
        "events": sorted(items, key=lambda event: event["start"]),
    }


def normalize_room_search(data: Any, page: int, page_size: int) -> dict[str, Any]:
    rows = as_dict(data).get("data")
    if not isinstance(rows, list):
        raise AcademicError("教室查询格式异常")
    rooms = []
    for row in rows:
        room = as_dict(row)
        rid = _positive(room.get("id"))
        name = _text(room.get("nameZh"))
        if rid is None or not name:
            continue
        building = as_dict(room.get("building"))
        rooms.append({
            "id": rid, "name": name, "building": _text(building.get("nameZh")),
            "campus": _text(as_dict(building.get("campus")).get("nameZh")),
            "seats": _positive(room.get("seatsForLesson")),
        })
    pagination = as_dict(data.get("_page_"))
    total = _positive(pagination.get("totalRows")) or _positive(data.get("total")) or _positive(data.get("totalRows"))
    more = page * page_size < total if total is not None else len(rows) >= page_size
    return {"rooms": rooms, "has_more": more}


def _school_time(value: Any) -> str:
    text = str(value).replace(":", "")
    if not re.fullmatch(r"[0-9]{3,4}", text):
        return ""
    h, m = divmod(int(text), 100)
    return f"{h:02d}:{m:02d}" if h < 24 and m < 60 else ""


def _room_units(slot: dict) -> tuple[int, int, str, str] | None:
    first, last = _positive(slot.get("startUnit")), _positive(slot.get("endUnit"))
    start, end = _school_time(slot.get("startTime")), _school_time(slot.get("endTime"))
    # 带节次的调课以官方数据为准。补缺时只允许同一套作息，不能拼接两套时间。
    for table in (_MOBILE_UNITS, _UNIT_TIMES):
        a = first or next((k for k, (t, _) in table.items() if t == start), None)
        b = last or next((k for k, (_, t) in table.items() if t == end), None)
        if not a or not b or a > b or a not in table or b not in table:
            continue
        if (start and table[a][0] != start) or (end and table[b][1] != end):
            continue
        return a, b, table[a][0], table[b][1]
    if first and last and first <= last <= 24:
        return first, last, start, end
    return None


def _room_activity(lesson: dict, slot: dict, room_id: int) -> dict | None:
    # getLessons 中一门课可能在不同教室上课，须逐课次匹配教室。
    room = as_dict(slot.get("room"))
    if _positive(room.get("id")) != room_id:
        return None
    name = _text(as_dict(lesson.get("course")).get("nameZh")) or _text(lesson.get("nameZh"))
    day, week = _positive(slot.get("weekday")), _positive(slot.get("weekIndex"))
    if not name or day is None or day > 7 or week is None or week > 60:
        return None
    units = _room_units(slot)
    if units is None:
        return None
    first, last, start, end = units
    teacher = _text(slot.get("teacherName"))
    return {
        "courseName": name, "teachers": [teacher] if teacher else [],
        "weekday": day, "weekIndexes": [week], "weeksStr": str(week),
        "startUnit": first, "endUnit": last, "room": _text(room.get("nameZh")), "campus": "",
        "startTime": start, "endTime": end,
    }


def normalize_room_timetable(data: Any, room_id: int, monday: str | None) -> dict[str, Any]:
    if not isinstance(data, list):
        raise AcademicError("教室课表格式异常")
    activities = []
    for raw in data:
        lesson = as_dict(raw)
        schedules = lesson.get("schedules")
        if not isinstance(schedules, list):
            continue
        for slot in schedules:
            activity = _room_activity(lesson, as_dict(slot), room_id)
            if activity:
                activities.append(activity)
    current = None
    if monday:
        try:
            today = dt.datetime.now(dt.timezone(dt.timedelta(hours=8))).date()
            current = (today - dt.date.fromisoformat(monday)).days // 7 + 1
        except ValueError:
            pass
    weeks = max((a["weekIndexes"][0] for a in activities), default=0)
    return {
        "activities": activities, "week_indices": list(range(1, max(weeks, 18) + 1)),
        "current_week": current if current and 1 <= current <= max(weeks, 18) else None,
    }


def clean_html(value: Any) -> str:
    text = re.sub(r"(?s)<[^>]+>", " ", str(value or ""))
    return re.sub(r"\s+", " ", html_lib.unescape(text)).strip()


def date_only(value: Any) -> str | None:
    try:
        return dt.date.fromisoformat(str(value or "")[:10]).isoformat()
    except ValueError:
        return None


def as_number(value: Any) -> float | int | None:
    if isinstance(value, bool):
        return None
    if isinstance(value, int | float):
        return value
    try:
        number = float(str(value))
        return int(number) if number.is_integer() else number
    except (TypeError, ValueError):
        return None


def _iso_time(date_str: str, time_str: str) -> str | None:
    try:
        value = dt.datetime.strptime(f"{date_str} {time_str}", "%Y-%m-%d %H:%M")
        return value.replace(tzinfo=dt.timezone(dt.timedelta(hours=8))).isoformat()
    except (TypeError, ValueError):
        return None


def _skip_quoted(text: str, pos: int, quote: str) -> int:
    pos += 1
    while pos < len(text):
        ch = text[pos]
        if ch == "\\":
            pos += 2
            continue
        if ch == quote:
            return pos + 1
        pos += 1
    return len(text)


def _find_matching_bracket(text: str, start: int) -> int | None:
    opening = text[start]
    closing = "]" if opening == "[" else "}"
    depth = 0
    pos = start
    while pos < len(text):
        ch = text[pos]
        if ch in "'\"":
            pos = _skip_quoted(text, pos, ch)
            continue
        if ch == opening:
            depth += 1
        elif ch == closing:
            depth -= 1
            if depth == 0:
                return pos + 1
        pos += 1
    return None


def extract_js_value(text: str, name: str) -> str | None:
    match = re.search(rf"\b(?:var|let|const)\s+{re.escape(name)}\s*=", text)
    if not match:
        return None
    start = match.end()
    while start < len(text) and text[start].isspace():
        start += 1
    if start >= len(text) or text[start] not in "[{":
        return None
    end = _find_matching_bracket(text, start)
    return text[start:end] if end is not None else None


def _rewrite_js_atoms(segment: str) -> str:
    value = re.sub(r"\bnull\b", "None", segment)
    value = re.sub(r"\btrue\b", "True", value, flags=re.I)
    value = re.sub(r"\bfalse\b", "False", value, flags=re.I)
    return re.sub(r"\bundefined\b", "None", value)


def js_literal(raw: str) -> Any:
    """Parse JS object literals embedded in jwxt HTML; convert atoms outside strings."""
    result: list[str] = []
    pos = 0
    plain_start = 0
    while pos < len(raw):
        ch = raw[pos]
        if ch in "'\"":
            if pos > plain_start:
                result.append(_rewrite_js_atoms(raw[plain_start:pos]))
            end = _skip_quoted(raw, pos, ch)
            result.append(raw[pos:end])
            pos = end
            plain_start = end
        else:
            pos += 1
    if plain_start < len(raw):
        result.append(_rewrite_js_atoms(raw[plain_start:]))
    try:
        return ast.literal_eval("".join(result))
    except (SyntaxError, ValueError, TypeError, MemoryError, RecursionError):
        raise AcademicError("教务页面内嵌数据格式已变化") from None


def js_value(text: str, name: str, expected: type) -> Any:
    raw = extract_js_value(text, name)
    if raw is None:
        return expected()
    value = js_literal(raw)
    return value if isinstance(value, expected) else expected()


def extract_tables(html: str) -> list[dict[str, Any]]:
    output: list[dict[str, Any]] = []
    for table in re.findall(r"(?s)<table\b[^>]*>.*?</table>", html):
        rows = [
            cells
            for row in re.findall(r"(?s)<tr\b[^>]*>(.*?)</tr>", table)
            if (cells := [clean_html(x) for x in re.findall(r"(?s)<t[dh]\b[^>]*>(.*?)</t[dh]>", row)])
        ]
        if rows:
            output.append({"headers": rows[0], "rows": rows[1:]})
    return output


def parse_exams(html: str) -> dict[str, Any]:
    exam_list: list[dict[str, Any]] = []
    for attrs, row in re.findall(r"<tr\b([^>]*)>(.*?)</tr>", html, re.S):
        if "data-finished" not in attrs:
            continue
        cells = re.findall(r"<td\b[^>]*>(.*?)</td>", row, re.S)
        if len(cells) != 3:
            continue
        exam_list.append(_parse_exam_row(attrs, cells))
    seat_enabled = bool(re.search(r"\bisDisplaySeatNo\s*=\s*true", html))
    seat_records = _parse_seat_records(html)
    if seat_enabled and len(seat_records) == len(exam_list):
        for exam, seat in zip(exam_list, seat_records, strict=True):
            exam.update(seat)
    upcoming = sorted(
        (e for e in exam_list if not e["finished"] and e.get("start_at")),
        key=lambda e: str(e["start_at"]),
    )
    return {
        "exams": exam_list,
        "count": len(exam_list),
        "upcoming_count": len(upcoming),
        "next_exam": upcoming[0] if upcoming else None,
        "seat_display_enabled": seat_enabled,
        "seat_records": seat_records,
    }


def _parse_exam_row(attrs: str, cells: list[str]) -> dict[str, Any]:
    time_match = re.search(r"class=.time[^>]*>(.*?)</div>", cells[0], re.S)
    time_text = clean_html(time_match.group(1)) if time_match else ""
    parts = re.fullmatch(r"(\d{4}-\d{2}-\d{2}) (\d{2}:\d{2})~(\d{2}:\d{2})", time_text)
    places = [clean_html(x) for x in re.findall(r"<span[^>]*>(.*?)</span>", cells[0], re.S)]
    course_match = re.search(r"<span[^>]*font-weight:\s*bold[^>]*>(.*?)</span>", cells[1], re.S)
    type_match = re.search(r"class=.[^>]*tag-span[^>]*>(.*?)</span>", cells[1], re.S)
    return {
        "time": time_text,
        "date": parts.group(1) if parts else "",
        "start_at": _iso_time(parts.group(1), parts.group(2)) if parts else None,
        "end_at": _iso_time(parts.group(1), parts.group(3)) if parts else None,
        "campus": places[0] if places else "",
        "building": places[1] if len(places) > 1 else "",
        "room": places[2] if len(places) > 2 else "",
        "course": clean_html(course_match.group(1)) if course_match else "",
        "type": clean_html(type_match.group(1)) if type_match else "",
        "finished": 'data-finished="true"' in attrs,
        "status": clean_html(cells[2]),
    }


def _parse_seat_records(html: str) -> list[dict[str, Any]]:
    records: list[dict[str, Any]] = []
    for item in js_value(html, "studentExamList", list):
        if not isinstance(item, dict):
            continue
        seat_map = as_dict(item.get("seatMap"))
        records.append({
            "exam_id": item.get("id") if isinstance(item.get("id"), int) else None,
            "seat_no": item.get("seatNo") if isinstance(item.get("seatNo"), str | int) else None,
            "seat_map": {"rows": seat_map.get("rows"), "columns": seat_map.get("columns")} if seat_map else None,
        })
    return records


def group_exams(exam_list: list[dict[str, Any]], ranges: list[dict[str, Any]]) -> dict[str, Any]:
    """Group exams by semester date range; boundary dates belong to the semester."""
    ordered = sorted(ranges, key=lambda x: (x["start_date"], x["semester_id"]), reverse=True)
    groups: list[dict[str, Any]] = [{**semester, "exams": []} for semester in ordered]
    ungrouped: list[dict[str, Any]] = []
    for exam in exam_list:
        date = date_only(exam.get("date") or exam.get("start_at"))
        group = next((x for x in groups if date and x["start_date"] <= date <= x["end_date"]), None)
        (group["exams"] if group else ungrouped).append(exam)
    return {"semester_groups": [x for x in groups if x["exams"]], "ungrouped_exams": ungrouped}


def _parse_grade_item(raw: dict[str, Any]) -> dict[str, Any]:
    detail = str(raw.get("gradeDetail") or "")
    lesson_match = re.search(r"data-lessonId=(?:\"|')?(\d+)", detail)
    type_match = re.search(r"data-typeid=(?:\"|')?(\d+)", detail, re.I)
    return {
        "id": raw.get("id"),
        "semester_id": raw.get("semesterId"),
        "semester_name": raw.get("semesterName"),
        "course_code": raw.get("courseCode"),
        "course_name": raw.get("courseName"),
        "course_name_en": raw.get("courseNameEn"),
        "lesson_code": raw.get("lessonCode"),
        "lesson_name": raw.get("lessonName"),
        "credits": as_number(raw.get("credits")),
        "course_type": raw.get("courseType"),
        "course_property": raw.get("courseProperty"),
        "grade": raw.get("gaGrade"),
        "grade_point": as_number(raw.get("gp")),
        "passed": bool(raw.get("passed")),
        "published": bool(raw.get("published")),
        "compulsory": bool(raw.get("compulsory")),
        "minor_course_code": raw.get("minorCourseCode"),
        "minor_course_name": raw.get("minorCourseName"),
        "process_available": 'data-process="true"' in detail or "data-process='true'" in detail,
        "process_lesson_id": int(lesson_match.group(1)) if lesson_match else None,
        "process_grade_type_id": int(type_match.group(1)) if type_match else None,
    }


def _numeric_float(value: Any) -> float:
    return float(value) if isinstance(value, int | float) and not isinstance(value, bool) else 0.0


def normalize_grades(body: Any) -> dict[str, Any]:
    if not isinstance(body, dict):
        raise AcademicError("成绩接口格式异常")
    grouped = body.get("semesterId2studentGrades")
    if not isinstance(grouped, dict):
        raise AcademicError("成绩接口缺少成绩列表")
    items = [
        _parse_grade_item(raw)
        for group in grouped.values()
        if isinstance(group, list)
        for raw in group
        if isinstance(raw, dict)
    ]
    published = [x for x in items if x["published"]]
    credited = [x for x in published if isinstance(x["credits"], int | float)]
    passed = [x for x in credited if x["passed"]]
    gp_rows = [x for x in credited if isinstance(x["grade_point"], int | float) and x["credits"]]
    total_credits = sum(_numeric_float(x["credits"]) for x in credited)
    gp_credits = sum(_numeric_float(x["credits"]) for x in gp_rows)
    weighted_gp = (
        sum(_numeric_float(x["grade_point"]) * _numeric_float(x["credits"]) for x in gp_rows) / gp_credits
        if gp_rows and gp_credits
        else None
    )
    return {
        "grades": items,
        "count": len(items),
        "stats": {
            "published": len(published),
            "total_credits": round(total_credits, 2),
            "passed_credits": round(sum(_numeric_float(x["credits"]) for x in passed), 2),
            "passed_count": len(passed),
            "failed_count": len([x for x in published if not x["passed"]]),
            "weighted_grade_point": round(weighted_gp, 3) if weighted_gp is not None else None,
            "calculation_note": "学分加权绩点由本站按已发布记录计算，学校最终口径以教务为准",
        },
    }


def _result_name(value: Any) -> str:
    return str(value.get("$name") or "") if isinstance(value, dict) else str(value or "")


def _program_course(raw: dict[str, Any]) -> dict[str, Any]:
    return {
        "code": raw.get("code"),
        "name": raw.get("nameZh"),
        "credits": as_number(raw.get("credits")),
        "grade": raw.get("gradeStr"),
        "grade_point": as_number(raw.get("gp")),
        "compulsory": bool(raw.get("compulsory")),
        "term": raw.get("termsContent"),
        "result": _result_name(raw.get("resultType")),
        "system_result": _result_name(raw.get("systemResultType")),
        "final_result": _result_name(raw.get("finalResultType")),
        "substitutes": [
            {"code": x.get("code"), "name": x.get("nameZh"), "credits": as_number(x.get("credits"))}
            for x in raw.get("substituteCourses") or []
            if isinstance(x, dict)
        ],
    }


def _incomplete_module(raw: dict[str, Any]) -> dict[str, Any]:
    return {
        "name": raw.get("nameZh"),
        "failed_credits": as_number(raw.get("failedCredits")),
        "courses": [
            {"code": x.get("code"), "name": x.get("nameZh"), "credits": as_number(x.get("credits"))}
            for x in raw.get("courseList") or []
            if isinstance(x, dict)
        ],
        "children": [_incomplete_module(x) for x in raw.get("childrenModuleList") or [] if isinstance(x, dict)],
    }


def normalize_program(model: dict[str, Any]) -> dict[str, Any]:
    summary_raw = as_dict(model.get("completionSummary"))
    summary: dict[str, Any] = {
        key: as_number(summary_raw.get(key))
        for key in (
            "passedCredits", "failedCredits", "inCredits", "takingCredits", "recognizedCredits",
            "skipCredits", "failedSubModuleNum", "passedSubModuleNum", "skipSubModuleNum",
        )
    }
    modules: list[dict[str, Any]] = [
        {
            "name": raw.get("nameZh"),
            "courses": [_program_course(x) for x in raw.get("allCourseList") or [] if isinstance(x, dict)],
        }
        for raw in model.get("moduleList") or []
        if isinstance(raw, dict)
    ]
    taking = [
        course
        for module in modules
        for course in module["courses"]
        if (course["final_result"] or course["result"] or course["system_result"]) == "TAKING"
    ]
    calculated = sum(_numeric_float(course["credits"]) for course in taking)
    reported = next(
        (
            v
            for key in ("inCredits", "takingCredits")
            if isinstance((v := summary.get(key)), int | float) and v > 0
        ),
        None,
    )
    summary["inCredits"] = reported if reported is not None else (calculated if taking else summary.get("inCredits"))
    summary["inProgressCount"] = len(taking)
    incomplete = model.get("incompletePreviewModule")
    return {
        "summary": summary,
        "modules": modules,
        "incomplete": _incomplete_module(incomplete) if isinstance(incomplete, dict) else None,
        "note": "完成状态沿用学校系统检查结果，最终毕业审核结论以教务为准",
    }


def _extract_teachers(raw: dict[str, Any]) -> list[str]:
    teachers: list[str] = []
    for assignment in raw.get("teacherAssignmentList") or []:
        if not isinstance(assignment, dict):
            continue
        person = as_dict(assignment.get("person"))
        if person.get("nameZh"):
            teachers.append(str(person["nameZh"]))
    return teachers


def normalize_lessons(body: Any) -> list[dict[str, Any]]:
    rows = body.get("data") if isinstance(body, dict) else None
    if not isinstance(rows, list):
        raise AcademicError("开课查询接口格式异常")
    result: list[dict[str, Any]] = []
    for raw in rows:
        if not isinstance(raw, dict):
            continue
        course = as_dict(raw.get("course"))
        schedule = as_dict(raw.get("scheduleText"))
        text = as_dict(schedule.get("dateTimePlacePersonText"))
        period = as_dict(raw.get("requiredPeriodInfo"))
        limit_count = raw.get("limitCount")
        std_count = raw.get("stdCount")
        remaining = limit_count - std_count if isinstance(limit_count, int) and isinstance(std_count, int) else None
        result.append({
            "id": raw.get("id"),
            "code": raw.get("code"),
            "name": raw.get("nameZh"),
            "course_id": course.get("id"),
            "course_code": course.get("code"),
            "course_name": course.get("nameZh"),
            "credits": as_number(course.get("credits")),
            "department": as_dict(raw.get("openDepartment")).get("nameZh"),
            "course_type": as_dict(raw.get("courseType")).get("nameZh"),
            "course_property": as_dict(raw.get("courseProperty")).get("nameZh"),
            "schedule": text.get("textZh"),
            "teachers": _extract_teachers(raw),
            "limit_count": limit_count,
            "selected_count": std_count,
            "remaining": remaining,
            "exam_mode": as_dict(raw.get("examMode")).get("nameZh"),
            "periods": {k: period.get(k) for k in ("total", "weeks", "theory", "experiment", "practice", "periodsPerWeek")},
        })
    return result


def parse_other_exams(html: str) -> dict[str, list[dict[str, str]]]:
    result: dict[str, list[dict[str, str]]] = {"signups": [], "arrangements": [], "scores": []}
    for table in extract_tables(html):
        joined = "|".join(table["headers"])
        if "证书编号" in joined:
            kind, keys = "scores", ["semester", "subject", "score", "passed", "certificate_no"]
        elif "准考证号" in joined:
            kind, keys = "arrangements", ["semester", "subject", "exam_time", "place", "admission_no"]
        elif "考试费用" in joined or "金额" in joined:
            kind, keys = "signups", ["semester", "subject", "exam_time", "fee", "fee_type", "amount"]
        else:
            continue
        for row in table["rows"]:
            result[kind].append({key: row[i] if i < len(row) else "" for i, key in enumerate(keys)})
    return result


def week_indexes(expression: str) -> list[int]:
    weeks: set[int] = set()
    for raw_part in re.split(r"[,，]", expression):
        part = raw_part.strip()
        parity = 1 if "单" in part else 2 if "双" in part else 0
        match = re.fullmatch(r"(\d+)(?:~(\d+))?(?:\([^)]*\))?", part)
        if not match:
            continue
        start = int(match.group(1))
        end = int(match.group(2) or start)
        if not (1 <= start <= end <= 60):
            continue
        for week in range(start, end + 1):
            if not parity or (week % 2 == 1 if parity == 1 else week % 2 == 0):
                weeks.add(week)
    return sorted(weeks)


def schedule_activities(text: str, course_name: str, lesson_id: Any = None) -> list[dict[str, Any]]:
    activities: list[dict[str, Any]] = []
    for raw_segment in re.split(r"[;；]\s*|\r?\n", text or ""):
        match = re.search(r"([^ ]+?)周\s+星期([一二三四五六日天])\s+(\d+)~(\d+)节(?:\s+(.*))?$", raw_segment.strip())
        if not match:
            continue
        weeks_text, day_text, start, end, tail = match.groups()
        tail_parts = (tail or "").split()
        teachers = tail_parts[-1] if tail_parts else ""
        place = tail_parts[:-1]
        campus = next((x for x in place if x.endswith("校区")), "")
        room = next((x for x in reversed(place) if not x.endswith("校区")), "")
        start_unit, end_unit = int(start), int(end)
        activities.append({
            "lesson_id": lesson_id,
            "courseName": course_name,
            "teachers": [teachers] if teachers else [],
            "weekday": _WEEKDAYS[day_text],
            "startUnit": start_unit,
            "endUnit": end_unit,
            "weeksStr": weeks_text,
            "weekIndexes": week_indexes(weeks_text),
            "room": room,
            "campus": campus,
            "startTime": _UNIT_TIMES.get(start_unit, ("", ""))[0],
            "endTime": _UNIT_TIMES.get(end_unit, ("", ""))[1],
        })
    return activities


def normalize_adminclass_timetable(body: Any) -> dict[str, Any]:
    if not isinstance(body, dict) or not isinstance(body.get("lessons"), list):
        raise AcademicError("班级课表接口格式异常")
    class_raw = as_dict(body.get("adminclass"))
    lessons: list[dict[str, Any]] = []
    activities: list[dict[str, Any]] = []
    semester: dict[str, Any] | None = None
    for raw in body["lessons"]:
        if not isinstance(raw, dict):
            continue
        course = as_dict(raw.get("course"))
        schedule = as_dict(raw.get("scheduleText"))
        full = as_dict(schedule.get("dateTimePlacePersonText"))
        classes = [x.get("nameZh") for x in raw.get("adminclassVms") or [] if isinstance(x, dict)]
        schedule_str = str(full.get("textZh") or "")
        course_name = str(course.get("nameZh") or "")
        lesson = {
            "id": raw.get("id"),
            "code": raw.get("code"),
            "name": raw.get("nameZh"),
            "course_code": course.get("code"),
            "course_name": course.get("nameZh"),
            "credits": as_number(course.get("credits")),
            "schedule": full.get("textZh"),
            "teachers": _extract_teachers(raw),
            "adminclasses": classes,
            "selected_count": raw.get("stdCount"),
            "limit_count": raw.get("limitCount"),
        }
        lessons.append(lesson)
        activities.extend(schedule_activities(schedule_str, course_name, lesson["id"]))
        if semester is None and isinstance(raw.get("semester"), dict):
            sem = raw["semester"]
            semester = {
                "id": sem.get("id"),
                "name": sem.get("nameZh"),
                "start_date": sem.get("startDate"),
                "end_date": sem.get("endDate"),
            }
    return {
        "adminclass": {
            "id": class_raw.get("id"),
            "name": class_raw.get("nameZh"),
            "code": class_raw.get("code"),
            "grade": class_raw.get("grade"),
            "student_count": class_raw.get("stdCount"),
        },
        "semester": semester,
        "week_indices": body.get("weekIndices") or [],
        "current_week": body.get("currentWeek"),
        "lessons": lessons,
        "activities": activities,
        "count": len(lessons),
    }
