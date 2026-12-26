"""学习助手解析与缓存测试；所有学校请求均打桩。"""
import json
from typing import ClassVar

import pytest

from app import academic, db, ics


def test_js_literal_and_nested_extraction():
    html = r"""<script>var model = {'name':'a}b', 'ok':true, 'empty':null,
      'nested':[{'value':'null', 'enabled':false}]};</script>"""
    value = academic._js_value(html, "model", dict)
    assert value == {"name": "a}b", "ok": True, "empty": None,
                     "nested": [{"value": "null", "enabled": False}]}


def test_parse_exams_and_optional_seats():
    html = """
    <table id="exams"><tbody>
    <tr data-finished="false"><td><div class="time">2027-01-10 08:40~10:40</div>
      <div><span>仙林校区</span><span>德业楼</span><span>德业楼Z4-101</span></div></td>
      <td><span style="font-weight: bold">测试课程</span><span class="tag-span type2">期末</span></td>
      <td>未开始</td></tr>
    <tr data-finished="true"><td><div class="time">2026-07-01 08:40~10:40</div>
      <div><span>仙林校区</span><span>德业楼</span><span>Z4-102</span></div></td>
      <td><span style="font-weight: bold">历史课程</span><span class="tag-span">期末</span></td><td>已结束</td></tr>
    </tbody></table><script>
    var isDisplaySeatNo = true;
    var studentExamList = [
      {'studentId':1,'seatMap':{'columns':8,'rows':6,'map':'1,2'},'id':101,'seatNo':12},
      {'studentId':1,'seatMap':null,'id':100,'seatNo':null}
    ];</script>"""
    data = academic.parse_exams(html)
    assert data["count"] == 2 and data["upcoming_count"] == 1
    assert data["next_exam"]["course"] == "测试课程"
    assert data["next_exam"]["seat_no"] == 12
    assert data["next_exam"]["start_at"] == "2027-01-10T08:40:00+08:00"
    assert data["exams"][1]["exam_id"] == 100


def test_exam_history_groups_by_semester_date_range(monkeypatch):
    db.init()
    semesters = [{"id": 161, "name": "2026-2027-1"}, {"id": 141, "name": "2025-2026-2"}]
    with db.tx() as c:
        c.execute("INSERT OR REPLACE INTO users(id, student_id, created_at, semesters_json) VALUES(9201, 'u9201', 1, ?)",
                  (json.dumps(semesters),))
    html = """<table>
    <tr data-finished="false"><td><div class="time">2027-01-17 08:40~10:40</div></td>
      <td><span style="font-weight: bold">本学期考试</span></td><td>未开始</td></tr>
    <tr data-finished="true"><td><div class="time">2026-07-12 08:40~10:40</div></td>
      <td><span style="font-weight: bold">上学期考试</span></td><td>已结束</td></tr>
    <tr data-finished="true"><td><div class="time">2026-08-01 08:40~10:40</div></td>
      <td><span style="font-weight: bold">范围外考试</span></td><td>已结束</td></tr>
    </table>"""
    details = {
        161: {"startDate": "2026-09-07T00:00:00+08:00", "endDate": "2027-01-17T23:59:59+08:00", "private": "drop"},
        141: {"startDate": "2026-02-23", "endDate": "2026-07-12"},
    }
    calls = []

    class Response:
        url = "https://jwxt.nufe.edu.cn/student/for-std/exam-arrange"

    def fake_json(session, path, **kwargs):
        sid = int(path.rsplit("/", 1)[1])
        calls.append(sid)
        return details[sid], ""

    monkeypatch.setattr(academic, "_session", lambda uid: object())
    monkeypatch.setattr(academic, "_request", lambda *args, **kwargs: (html, Response()))
    monkeypatch.setattr(academic, "_json", fake_json)
    data = academic.exams(9201, refresh=True)
    assert [x["semester_name"] for x in data["semester_groups"]] == ["2026-2027-1", "2025-2026-2"]
    assert data["semester_groups"][0]["exams"][0]["course"] == "本学期考试"
    assert data["semester_groups"][1]["exams"][0]["course"] == "上学期考试"
    assert [x["course"] for x in data["ungrouped_exams"]] == ["范围外考试"]
    assert "private" not in json.dumps(data, ensure_ascii=False)

    academic.exams(9201, refresh=True)
    assert calls == [161, 141]  # 已缓存的学期日期不重复请求


def test_group_exams_keeps_missing_dates_and_includes_boundaries():
    ranges = [{"semester_id": 161, "semester_name": "2026-2027-1",
               "start_date": "2026-09-07", "end_date": "2027-01-17"}]
    exams = [{"course": "开始日", "date": "2026-09-07"}, {"course": "结束日", "date": "2027-01-17"},
             {"course": "无日期", "date": ""}]
    data = academic.group_exams(exams, ranges)
    assert [x["course"] for x in data["semester_groups"][0]["exams"]] == ["开始日", "结束日"]
    assert [x["course"] for x in data["ungrouped_exams"]] == ["无日期"]


def test_normalize_grades_stats_and_process_ids():
    body = {"semesterId2studentGrades": {"141": [
        {"id": 1, "semesterId": 141, "semesterName": "2025-2026-2", "courseCode": "A",
         "courseName": "课程甲", "credits": 4, "gp": 4.0, "gaGrade": "90", "passed": True,
         "published": True, "compulsory": True,
         "gradeDetail": '<span data-process="true" data-lessonId=11 data-typeid=22></span>'},
        {"id": 2, "semesterId": 141, "courseCode": "B", "courseName": "课程乙", "credits": 2,
         "gp": 1.0, "gaGrade": "50", "passed": False, "published": True, "gradeDetail": None},
        {"id": 3, "courseName": "未发布", "credits": 10, "published": False},
    ]}}
    data = academic.normalize_grades(body)
    assert data["count"] == 3
    assert data["stats"]["total_credits"] == 6
    assert data["stats"]["passed_credits"] == 4
    assert data["stats"]["failed_count"] == 1
    assert data["stats"]["weighted_grade_point"] == 3.0
    assert data["grades"][0]["process_available"] is True
    assert data["grades"][0]["process_lesson_id"] == 11
    assert data["grades"][0]["process_grade_type_id"] == 22


def test_program_normalization():
    model = {
        "completionSummary": {"passedCredits": 20, "failedCredits": 3, "inCredits": 2},
        "moduleList": [{"nameZh": "公共基础课", "allCourseList": [{
            "code": "A", "nameZh": "课程", "credits": 2, "gradeStr": "80", "gp": 3,
            "resultType": {"$name": "PASSED"}, "substituteCourses": []}]}],
        "incompletePreviewModule": {"nameZh": None, "failedCredits": 3, "courseList": [],
            "childrenModuleList": [{"nameZh": "专业课", "failedCredits": 3,
                                    "courseList": [{"code": "B", "nameZh": "待修", "credits": 3}]}]},
    }
    data = academic.normalize_program(model)
    assert data["summary"]["passedCredits"] == 20
    assert data["modules"][0]["courses"][0]["result"] == "PASSED"
    assert data["incomplete"]["children"][0]["courses"][0]["name"] == "待修"


def test_program_derives_taking_credits_when_school_summary_is_zero():
    model = {
        "completionSummary": {"inCredits": 0, "takingCredits": 0},
        "moduleList": [{"nameZh": "本学期课程", "allCourseList": [
            {"code": "A", "nameZh": "在读一", "credits": 3, "resultType": {"$name": "TAKING"}},
            {"code": "B", "nameZh": "在读二", "credits": 0.25, "systemResultType": {"$name": "TAKING"}},
            {"code": "C", "nameZh": "已通过", "credits": 10, "finalResultType": {"$name": "PASSED"}},
            {"code": "D", "nameZh": "待修", "credits": 8, "resultType": {"$name": "UNREPAIRED"}},
        ]}],
    }
    data = academic.normalize_program(model)
    assert data["summary"]["inCredits"] == 3.25
    assert data["summary"]["inProgressCount"] == 2


def test_program_preserves_nonzero_school_taking_summary():
    model = {
        "completionSummary": {"inCredits": 0, "takingCredits": 6},
        "moduleList": [{"nameZh": "本学期课程", "allCourseList": [
            {"code": "A", "nameZh": "在读", "credits": 3, "resultType": {"$name": "TAKING"}},
        ]}],
    }
    data = academic.normalize_program(model)
    assert data["summary"]["inCredits"] == 6
    assert data["summary"]["inProgressCount"] == 1


def test_normalize_lessons_whitelist_and_remaining():
    body = {"data": [{"id": 1, "code": "A.001", "nameZh": "班级",
                      "course": {"id": 2, "code": "A", "nameZh": "课程", "credits": 2},
                      "openDepartment": {"nameZh": "学院"},
                      "scheduleText": {"dateTimePlacePersonText": {"textZh": "1~17周 星期一 1~2节 A101 教师"}},
                      "teacherAssignmentList": [{"person": {"nameZh": "教师", "private": "drop"}}],
                      "limitCount": 60, "stdCount": 45,
                      "requiredPeriodInfo": {"total": 32, "secret": "drop"},
                      "studentAssocList": [1, 2]}]}
    item = academic.normalize_lessons(body)[0]
    assert item["remaining"] == 15 and item["teachers"] == ["教师"]
    assert item["periods"] == {"total": 32, "weeks": None, "theory": None,
                               "experiment": None, "practice": None, "periodsPerWeek": None}
    assert "studentAssocList" not in item and "private" not in json.dumps(item)


def test_parse_other_exam_tables():
    html = """
    <table><tr><th>学期</th><th>科目</th><th>考试时间</th><th>考试地点</th><th>准考证号</th></tr>
    <tr><td>2026-2027-1</td><td>CET-6</td><td>2026-12-20</td><td>A101</td><td>K123</td></tr></table>
    <table><tr><th>学期</th><th>科目</th><th>成绩</th><th>是否通过</th><th>证书编号</th></tr>
    <tr><td>2025-2026-2</td><td>CET-4</td><td>500</td><td>通过</td><td>CERT</td></tr></table>"""
    data = academic.parse_other_exams(html)
    assert data["arrangements"][0]["admission_no"] == "K123"
    assert data["scores"][0]["score"] == "500"


def test_textbooks(monkeypatch):
    db.init()
    with db.tx() as c:
        c.execute("INSERT OR REPLACE INTO users(id, student_id, created_at) VALUES(999, 'u999', 1)")
    monkeypatch.setattr(academic, "person_id", lambda uid, session: 99)
    monkeypatch.setattr(academic, "_session", lambda uid: object())
    body = {"data": [{"semester": {"nameZh": "2025-2026-2"}, "studentTextbooks": [{
        "count": 1, "receiveCount": None, "orderType": "SELF", "textbook": {
            "nameZh": "教材", "author": "作者", "isbn": "9780000000000", "publishingHouse": "出版社",
            "edition": "1", "dates": "2025-01", "textbookType": {"nameZh": "基本教材"}}}]}]}
    monkeypatch.setattr(academic, "_json", lambda *args, **kwargs: (body, ""))
    data = academic.textbooks(999, 141, refresh=True)
    assert data["count"] == 1 and data["textbooks"][0]["isbn"] == "9780000000000"


def test_week_expression_and_schedule_parse():
    assert academic.week_indexes("1~5(单),7,8~10(双)") == [1, 3, 5, 7, 8, 10]
    activities = academic.schedule_activities(
        "1~3(单),6~17周 星期二 3~5节 仙林校区 德正楼Z3-209 蒋老师; \n8周 星期一 7~9节 仙林校区 Z3-114 蒋老师",
        "测试课", 12)
    assert len(activities) == 2
    assert activities[0]["weekday"] == 2 and activities[0]["startUnit"] == 3
    assert activities[0]["weekIndexes"] == [1, 3, *range(6, 18)]
    assert activities[0]["room"] == "德正楼Z3-209"
    assert activities[0]["startTime"] == "10:15"
    assert activities[1]["weekIndexes"] == [8]


def test_adminclass_response_is_whitelisted():
    body = {"adminclass": {"id": 3422, "nameZh": "经济2401", "studentAssocList": [1, 2]},
            "weekIndices": [1, 2], "currentWeek": 1, "lessons": [{
                "id": 1, "code": "A.001", "nameZh": "经济2401", "course": {"code": "A", "nameZh": "课程", "credits": 2},
                "scheduleText": {"dateTimePlacePersonText": {"textZh": "1~2周 星期一 1~2节 仙林校区 A101 教师"}},
                "teacherAssignmentList": [{"person": {"nameZh": "教师"}}],
                "adminclassVms": [{"id": 3422, "nameZh": "经济2401"}], "stdCount": 10, "limitCount": 50,
                "semester": {"id": 161, "nameZh": "2026-2027-1", "startDate": "2026-09-07"}}]}
    data = academic.normalize_adminclass_timetable(body)
    assert data["adminclass"]["name"] == "经济2401" and data["count"] == 1
    assert data["activities"][0]["weekIndexes"] == [1, 2]
    assert "studentAssocList" not in json.dumps(data, ensure_ascii=False)


def test_academic_cache_is_encrypted_and_user_bound():
    db.init()
    with db.tx() as c:
        c.execute("INSERT OR REPLACE INTO users(id, student_id, created_at) VALUES(?, ?, ?)", (9101, "u9101", 1))
        c.execute("INSERT OR REPLACE INTO users(id, student_id, created_at) VALUES(?, ?, ?)", (9102, "u9102", 1))
    academic.cache_set(9101, "exams", "default", {"next_exam": {"course": "私有数据"}})
    assert academic.cache_get(9101, "exams")["next_exam"]["course"] == "私有数据"
    assert academic.cache_get(9102, "exams") is None
    raw = db.connect().execute("SELECT data_json FROM academic_cache WHERE user_id=9101").fetchone()[0]
    assert isinstance(raw, bytes) and "私有数据".encode() not in raw


def test_stale_cache_is_returned_on_upstream_error(monkeypatch):
    db.init()
    with db.tx() as c:
        c.execute("INSERT OR REPLACE INTO users(id, student_id, created_at) VALUES(9103, 'u9103', 1)")
    academic.cache_set(9103, "notices", "default", {"notices": [], "unread": 0})
    monkeypatch.setattr(academic, "_session", lambda uid: (_ for _ in ()).throw(academic.AcademicError("down")))
    data = academic.notices(9103, refresh=True)
    assert data["stale"] is True and data["cached"] is True


def test_free_rooms_payload_and_response(monkeypatch):
    captured = {}
    monkeypatch.setattr(academic, "_session", lambda uid: object())
    body = {"roomList": [{"id": 1, "nameZh": "A101", "floor": 1, "seatsForLesson": 60,
                          "building": {"nameZh": "博文楼", "campus": {"nameZh": "仙林校区"}},
                          "roomType": {"nameZh": "多媒体"}, "remark": None}]}
    def fake_json(session, path, **kwargs):
        captured.update(kwargs)
        return body, ""
    monkeypatch.setattr(academic, "_json", fake_json)
    data = academic.free_rooms(1, {"date": "2026-12-12", "units": [10, 11], "campus_id": 2, "min_seats": 30})
    assert data["count"] == 1 and data["rooms"][0]["name"] == "A101"
    assert captured["method"] == "POST"
    assert captured["payload"]["dateTimeSegmentCmd"]["units"] == ["10", "11"]
    assert captured["payload"]["seatsForLessonGte"] == 30


def test_free_rooms_week_query_keeps_units(monkeypatch):
    captured = {}
    monkeypatch.setattr(academic, "_session", lambda uid: object())
    monkeypatch.setattr(academic, "_json", lambda session, path, **kwargs: captured.update(kwargs) or ({"roomList": []}, ""))
    data = academic.free_rooms(1, {"date": "2026-12-12", "units": [1, 2], "weeks": [1, 3],
                                  "weekdays": [1, 3], "campus_id": 2})
    segment = captured["payload"]["dateTimeSegmentCmd"]
    assert segment["units"] == ["1", "2"]
    assert segment["weeks"] == ["1", "3"] and segment["weekdays"] == [1, 3]
    assert "startDateTime" not in segment and "endDateTime" not in segment
    assert data["count"] == 0


def test_free_rooms_validate_input():
    with pytest.raises(academic.AcademicError):
        academic.free_rooms(1, {"date": "2026-02-30", "units": [1]})
    with pytest.raises(academic.AcademicError):
        academic.free_rooms(1, {"date": "2026-12-12", "units": [99]})
    with pytest.raises(academic.AcademicError, match="选择节次"):
        academic.free_rooms(1, {"date": "2026-12-12", "weeks": [1], "weekdays": [1]})


def test_ics_includes_future_exam():
    body = ics.build("student", [], 30, exams=[{
        "exam_id": 1, "course": "期末考试", "type": "期末", "room": "A101", "campus": "仙林校区",
        "start_at": "2099-01-10T08:40:00+08:00", "end_at": "2099-01-10T10:40:00+08:00",
        "seat_no": 12,
    }])
    assert "SUMMARY:[期末] 期末考试" in body
    assert "DTSTART:20990110T004000Z" in body
    assert "LOCATION:仙林校区 A101" in body
    assert "座位号：12" in body
    assert "TRIGGER:-PT30M" in body


def test_lesson_query_uses_upstream_filters_and_merges(monkeypatch):
    monkeypatch.setattr(academic, "_session", lambda uid: object())
    monkeypatch.setattr(academic, "person_id", lambda uid, session: 99)
    calls = []

    def fake_json(session, path, **kwargs):
        params = kwargs.get("params") or {}
        calls.append((path, params))
        if path == "/student/ws/teacher/query-by-term":
            return [{"id": 7}], ""
        lesson_id = 7 if "teacherAssoc" in params else 1
        return {"data": [{"id": lesson_id, "course": {"nameZh": "测试"},
                          "teacherAssignmentList": [{"person": {"nameZh": "测试"}}], "scheduleText": {}}]}, ""
    monkeypatch.setattr(academic, "_json", fake_json)
    data = academic.lesson_search(999, 161, "测试", refresh=True)
    assert {x["id"] for x in data["lessons"]} == {1, 7}
    assert len(calls) == 5  # 课程名、课程代码、教学班、教师搜索、教师 ID 对应课程
    assert all(call[1].get("queryPage__") == "1,100" for call in calls if "lesson-search" in call[0])


def test_avatar_uses_magic_bytes_instead_of_upstream_content_type(monkeypatch):
    class Response:
        content = b"\x89PNG\r\n\x1a\n" + b"fake"
        headers: ClassVar[dict[str, str]] = {"Content-Type": "application/octet-stream"}
        url = "https://jwxt.nufe.edu.cn/student/picture/common/avatar/test"
        def raise_for_status(self):
            return None
        def close(self):
            return None
    class Session:
        def get(self, *args, **kwargs):
            return Response()
    monkeypatch.setattr(academic, "student_info", lambda uid: {"has_avatar": True})
    monkeypatch.setattr(academic, "_session", lambda uid: Session())
    monkeypatch.setattr(academic, "_request", lambda *args, **kwargs: (
        '<img src="/student/picture/common/avatar/test">', None))
    content, media_type = academic.student_avatar(1)
    assert media_type == "image/png" and content.startswith(b"\x89PNG")


def test_free_rooms_supports_week_and_clock_modes(monkeypatch):
    captured = []
    monkeypatch.setattr(academic, "_session", lambda uid: object())
    monkeypatch.setattr(academic, "_json", lambda *args, **kwargs: captured.append(kwargs["payload"]) or ({"roomList": []}, ""))
    academic.free_rooms(1, {"date": "2026-12-12", "weeks": [14], "weekdays": [1, 2], "units": [1, 2]})
    assert captured[0]["dateTimeSegmentCmd"]["weeks"] == ["14"]
    assert captured[0]["dateTimeSegmentCmd"]["units"] == ["1", "2"]
    assert "startDateTime" not in captured[0]["dateTimeSegmentCmd"]
    academic.free_rooms(1, {"date": "2026-12-12", "start_time": "08:00", "end_time": "10:00"})
    assert captured[1]["dateTimeSegmentCmd"]["startTime"] == "08:00"
    with pytest.raises(academic.AcademicError):
        academic.free_rooms(1, {"date": "2026-12-12", "start_time": "10:00", "end_time": "08:00"})


def test_mobile_classmates_keep_order_and_only_display_fields():
    from app.academic_ops.parsers import normalize_classmates

    data = [
        {"nameZh": " 乙 ", "code": "0012", "adminclass": "示例班", "telephone": "private", "gender": "private"},
        {"nameZh": None, "code": "0013"},
        {"nameZh": "甲", "code": "  ", "id": 1212},
        {"nameZh": "甲", "code": None},
        {"nameZh": "丙", "code": 10001},
    ]
    assert normalize_classmates(data) == [
        {"name": "乙", "student_code": "0012", "adminclass": "示例班", "position": 1},
        {"name": "甲", "student_code": None, "adminclass": None, "position": 3},
        {"name": "甲", "student_code": None, "adminclass": None, "position": 4},
        {"name": "丙", "student_code": "10001", "adminclass": None, "position": 5},
    ]
    assert normalize_classmates([]) == []
    with pytest.raises(academic.AcademicError):
        normalize_classmates({"stdCount": 5})


def test_mobile_room_lessons_filter_other_rooms_and_preserve_school_times():
    from app.academic_ops.parsers import normalize_room_search, normalize_room_timetable

    building = {"nameZh": "德正楼", "campus": {"nameZh": "仙林校区"}}
    room = {"id": 3, "nameZh": "Z3-101", "seatsForLesson": 99, "building": building}
    assert normalize_room_search({"data": [room], "total": 2}, 1, 1) == {
        "rooms": [{"id": 3, "name": "Z3-101", "campus": "仙林校区", "building": "德正楼", "seats": 99}],
        "has_more": True,
    }
    slot = {"room": room, "startTime": 820, "endTime": 1000, "teacherName": "甲", "weekday": 4, "weekIndex": 19}
    body = [{"course": {"nameZh": "高数"}, "schedules": [
        slot, {**slot, "room": {"id": 9}}, {**slot, "room": None}, {**slot, "weekday": 9},
        {**slot, "startTime": "08:30", "startUnit": 1, "endUnit": 2, "weekIndex": 1},
    ]}]
    result = normalize_room_timetable(body, 3, None)
    assert result["week_indices"] == list(range(1, 20))
    assert result["current_week"] is None
    first, second = result["activities"]
    assert first["weekIndexes"] == [19]
    assert (first["room"], first["startUnit"], first["endUnit"]) == ("Z3-101", 1, 2)
    assert (second["teachers"], second["startTime"], second["endTime"]) == (["甲"], "08:30", "10:00")
