"""Pure timetable diffing and lesson slot/course identity keys."""
from __future__ import annotations

import hashlib
from typing import Any

from .. import widget

lesson_line = widget.lesson_line


def slot_key(semester_id: Any, a: dict[str, Any]) -> str:
    """Identity of a lesson slot (excludes room and clock time, which may change)."""
    teachers = ",".join(sorted(t for t in (a.get("teachers") or []) if isinstance(t, str)))
    weeks = a.get("weeksStr") or ",".join(str(w) for w in (a.get("weekIndexes") or []))
    raw = f"{semester_id}|{a.get('courseName')}|{teachers}|{a.get('weekday')}|{a.get('startUnit')}|{weeks}"
    return hashlib.sha1(raw.encode()).hexdigest()[:24]  # noqa: S324 - non-crypto grouping key


def course_key(semester_id: Any, a: dict[str, Any]) -> str:
    """Identity of a course (course name + teachers) for detecting added/make-up sessions."""
    teachers = ",".join(sorted(t for t in (a.get("teachers") or []) if isinstance(t, str)))
    return hashlib.sha1(f"{semester_id}|{a.get('courseName')}|{teachers}".encode()).hexdigest()[:24]  # noqa: S324


def timetable_diff(old: list[Any], new: list[Any]) -> tuple[list[str], list[str]]:
    """Return (added, removed) display lines; changed lessons appear on both sides."""
    old_lines = {lesson_line(a) for a in old if isinstance(a, dict)}
    new_lines = {lesson_line(a) for a in new if isinstance(a, dict)}
    return sorted(new_lines - old_lines), sorted(old_lines - new_lines)
