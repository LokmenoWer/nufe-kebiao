"""Academic assistant routes (exams, grades, notices, rooms, textbooks, classes)."""
from __future__ import annotations

from collections.abc import Callable
from typing import Any, TypeVar

from fastapi import APIRouter, Depends, HTTPException, Query, Response

from .. import academic, jwxt
from ..core import http
from ..schemas.academic import FreeRoomIn
from ..security import csrf_protected, current_session

T = TypeVar("T")
router = APIRouter()


def _run_academic(fn: Callable[[], T]) -> T:
    try:
        return fn()
    except jwxt.SessionExpired:
        raise HTTPException(401, "教务登录态已失效，请重新登录") from None


@router.get("/api/exams")
async def academic_exams(refresh: bool = False, sess: Any = Depends(current_session)) -> dict[str, Any]:
    return await http.upstream_call(lambda: _run_academic(lambda: academic.exams(sess["id"], refresh)))


@router.get("/api/grades")
async def academic_grades(
    semester_id: int | None = Query(None, ge=1),
    refresh: bool = False,
    sess: Any = Depends(current_session),
) -> dict[str, Any]:
    return await http.upstream_call(
        lambda: _run_academic(lambda: academic.grades(sess["id"], semester_id, refresh))
    )


@router.get("/api/grades/trend")
async def academic_grade_trend(refresh: bool = False, sess: Any = Depends(current_session)) -> dict[str, Any]:
    return await http.upstream_call(lambda: _run_academic(lambda: academic.grade_trend(sess["id"], refresh)))


@router.get("/api/grades/process")
async def academic_process_grade(
    lesson_id: int = Query(ge=1),
    grade_type_id: int = Query(ge=1),
    sess: Any = Depends(current_session),
) -> dict[str, Any]:
    return await http.upstream_call(
        lambda: _run_academic(lambda: academic.process_grade(sess["id"], lesson_id, grade_type_id))
    )


@router.get("/api/notices")
async def academic_notices(refresh: bool = False, sess: Any = Depends(current_session)) -> dict[str, Any]:
    return await http.upstream_call(lambda: _run_academic(lambda: academic.notices(sess["id"], refresh)))


@router.post("/api/notices/{notice_id}/read")
async def academic_notice_read(notice_id: int, sess: Any = Depends(csrf_protected)) -> dict[str, Any]:
    return await http.upstream_call(lambda: _run_academic(lambda: academic.mark_notice_read(sess["id"], notice_id)))


@router.get("/api/rooms/options")
async def academic_room_options(refresh: bool = False, sess: Any = Depends(current_session)) -> dict[str, Any]:
    return await http.upstream_call(lambda: _run_academic(lambda: academic.room_options(sess["id"], refresh)))


@router.post("/api/rooms/free")
async def academic_free_rooms(body: FreeRoomIn, sess: Any = Depends(csrf_protected)) -> dict[str, Any]:
    query = body.model_dump()
    return await http.upstream_call(lambda: _run_academic(lambda: academic.free_rooms(sess["id"], query)))


@router.get("/api/program-completion")
async def academic_program(refresh: bool = False, sess: Any = Depends(current_session)) -> dict[str, Any]:
    return await http.upstream_call(lambda: _run_academic(lambda: academic.program_completion(sess["id"], refresh)))


@router.get("/api/lessons/filters")
async def academic_lesson_filters(sess: Any = Depends(current_session)) -> dict[str, Any]:
    return await http.upstream_call(lambda: _run_academic(lambda: academic.lesson_filter_metadata(sess["id"])))


@router.get("/api/lessons")
async def academic_lessons(
    semester_id: int | None = Query(None, ge=1),
    q: str = Query("", max_length=80),
    refresh: bool = False,
    available_only: bool = False,
    no_conflict: bool = False,
    sess: Any = Depends(current_session),
) -> dict[str, Any]:
    return await http.upstream_call(
        lambda: _run_academic(
            lambda: academic.lesson_search(sess["id"], semester_id, q, refresh, available_only, no_conflict)
        )
    )


@router.get("/api/other-exams")
async def academic_other_exams(refresh: bool = False, sess: Any = Depends(current_session)) -> dict[str, Any]:
    return await http.upstream_call(lambda: _run_academic(lambda: academic.other_exams(sess["id"], refresh)))


@router.get("/api/textbooks")
async def academic_textbooks(
    semester_id: int | None = Query(None, ge=1),
    refresh: bool = False,
    sess: Any = Depends(current_session),
) -> dict[str, Any]:
    return await http.upstream_call(
        lambda: _run_academic(lambda: academic.textbooks(sess["id"], semester_id, refresh))
    )


@router.get("/api/student-info")
async def academic_student_info(refresh: bool = False, sess: Any = Depends(current_session)) -> dict[str, Any]:
    return await http.upstream_call(lambda: _run_academic(lambda: academic.student_info(sess["id"], refresh)))


@router.get("/api/student/avatar")
async def academic_student_avatar(sess: Any = Depends(current_session)) -> Response:
    content, media_type = await http.upstream_call(lambda: _run_academic(lambda: academic.student_avatar(sess["id"])))
    return Response(content, media_type=media_type, headers={"Cache-Control": "private, max-age=86400"})


@router.get("/api/adminclasses")
async def academic_adminclasses(
    grade: str = Query("", max_length=4),
    refresh: bool = False,
    sess: Any = Depends(current_session),
) -> dict[str, Any]:
    return await http.upstream_call(lambda: _run_academic(lambda: academic.adminclasses(sess["id"], grade, refresh)))


@router.get("/api/adminclasses/{adminclass_id}/timetable")
async def academic_adminclass_timetable(
    adminclass_id: int,
    semester_id: int | None = Query(None, ge=1),
    refresh: bool = False,
    sess: Any = Depends(current_session),
) -> dict[str, Any]:
    return await http.upstream_call(
        lambda: _run_academic(lambda: academic.adminclass_timetable(sess["id"], adminclass_id, semester_id, refresh))
    )
