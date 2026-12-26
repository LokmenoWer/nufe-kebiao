"""供 demo_server 安装的离线教务数据。保留真实的解析、筛选、缓存与冲突检查。"""
import json
from datetime import datetime, timedelta, timezone
from functools import partial
from pathlib import Path
from types import SimpleNamespace

from app import db

_SAMPLE = json.loads((Path(__file__).resolve().parents[1] / "examples/sample_timetable.json").read_text("utf-8"))
_SEMESTERS = {s["id"]: s["name"] for s in _SAMPLE["semesters"]}
_TODAY = datetime.now(timezone(timedelta(hours=8))).date()
_READ_USERS = set()

# 代码、课程、学分、总评（None 表示待发布）
_GRADES = [
    ("MA101", "高等数学", 4, 93),
    ("EN102", "大学英语", 2, 88),
    ("EC203", "宏观经济学", 3, 91),
    ("CS104", "程序设计基础", 3, 86),
    ("ST105", "统计学", 3, 84),
    ("MA106", "线性代数", 2, None),
]


def _date(days):
    return (_TODAY + timedelta(days=days)).isoformat()


def _exams():
    rows, seats = [], []
    for i, (days, course, time, building, room, seat) in enumerate([
        (-182, "经济学原理", "09:00~11:00", "德正楼", "Z3-103", 15),
        (-12, "程序设计基础", "14:00~16:00", "德业楼", "Z4-202", 6),
        (2, "线性代数", "09:00~11:00", "德正楼", "Z3-117", 18),
        (5, "财务管理", "14:00~16:00", "德业楼", "Z4-118", 24),
        (8, "概率论与数理统计", "09:00~11:00", "德正楼", "Z3-206", 9),
    ], 1):
        rows.append(
            f'<tr data-finished="{str(days < 0).lower()}"><td><div class="time">{_date(days)} {time}</div>'
            f'<span>仙林校区</span><span>{building}</span><span>{room}</span></td>'
            f'<td><span style="font-weight:bold">{course}</span><span class="tag-span">期末考试</span></td>'
            f'<td>{"已结束" if days < 0 else "已安排"}</td></tr>'
        )
        seats.append({"id": i, "seatNo": seat})
    return "".join(rows) + f"var isDisplaySeatNo=true; var studentExamList={json.dumps(seats)};"


def _grades(sid):
    rows = []
    for i, (code, course, credit, base_score) in enumerate(_GRADES, 1):
        # 不同学期使用不同分数，便于预览同步后的趋势图。
        score = base_score if sid == _SAMPLE["current_semester_id"] else (base_score or 87) - sid % 9
        lesson_id = sid * 100 + i
        rows.append({
            "id": lesson_id, "semesterId": sid, "semesterName": _SEMESTERS.get(sid, str(sid)),
            "courseName": course, "courseCode": code, "lessonCode": f"{code}.01", "courseProperty": "必修", "compulsory": True,
            "credits": credit, "gaGrade": score, "gp": round((score - 50) / 10, 1) if score else None,
            "published": score is not None, "passed": score is not None,
            "gradeDetail": f'data-process="true" data-lessonId="{lesson_id}" data-typeid="1"' if score else "",
        })
    return rows


def _process_grade(lesson_id):
    grade = next((g for g in _grades(lesson_id // 100) if g["id"] == lesson_id and g["published"]), None)
    if not grade:
        return {}
    score = grade["gaGrade"]
    return {"codeAndAdminClass": grade["lessonCode"], "title": "考核项目,占比,成绩",
            "grades": [f"平时成绩,40%,{score + 3}", f"期末成绩,60%,{score - 2}"]}


def activities(sid):
    lessons = {}
    result = []
    for activity in _SAMPLE["activities"]:
        number = lessons.setdefault(activity["courseName"], len(lessons) + 1)
        result.append({
            **activity, "lessonId": sid * 100 + number, "lessonCode": f"DEMO{number:02d}.01", "stdCount": 3,
        })
    return result


def print_data(uid, sid):
    code = db.connect().execute("SELECT student_id FROM users WHERE id=?", (uid,)).fetchone()[0]
    return {"studentTableVms": [{"code": code, "activities": activities(sid), "lessonSearchVms": [{"id": sid * 100 + 99}]}]}


def _mobile_data(uid, csrf, path, **params):
    if path.startswith("/lesson/student/course-table/"):
        sid = int(path.rsplit("/", 1)[-1])
        rows = {}
        for a in activities(sid):
            row = rows.setdefault(a["lessonId"], {
                "id": a["lessonId"], "code": a["lessonCode"], "stdCount": 3,
                "course": {"nameZh": a["courseName"], "credits": a.get("credits")},
                "teacherAssignmentList": a.get("teachers", []), "scheduleState": "published", "schedules": [],
            })
            row["schedules"].append({"date": _date(a["weekday"] - 1 - _TODAY.weekday()),
                                     "startTime": a.get("startTime"), "endTime": a.get("endTime"),
                                     "room": {"nameZh": a.get("room")}, "teacherName": "教师甲"})
        return [*rows.values(), {"id": sid * 100 + 99, "code": "DEMO99.01", "stdCount": 3,
                                  "course": {"nameZh": "社会实践", "credits": 1},
                                  "scheduleState": "unpublish", "schedules": []}]
    if path == "/calendar/get-all-semesters":
        monday = _TODAY - timedelta(days=_TODAY.weekday() + 35)
        return [{"id": sid, "weekIndices": list(range(1, 20)), "startDate": monday.isoformat(),
                 "endDate": (monday + timedelta(days=132)).isoformat()} for sid in _SEMESTERS]
    if path == "/calendar/get-calendar-event":
        return [{"nameZh": "教学实践周", "startDate": _date(4), "endDate": _date(8)}]
    if path == "/todo/getTodos":
        return [{"item": "总结性评教", "todoCount": 2}]
    if path.startswith("/lesson/student/class-mates/"):
        return [{"nameZh": "周雨桐", "code": "00991002", "adminclass": "示例一班"},
                {"nameZh": "陈晨", "adminclass": "示例二班"}, {"nameZh": "林可", "code": "00991008"}]
    if path == "/lesson/room/searchRooms":
        rooms = [
            {"id": number, "nameZh": f"Z3-{number}", "seatsForLesson": 90,
             "building": {"nameZh": "德正楼", "campus": {"nameZh": "仙林校区"}}}
            for number in (101, 102, 201, 202) if params["name"].lower() in f"z3-{number}"
        ]
        return {"data": rooms, "total": len(rooms)}
    if path == "/lesson/room/getLessons":
        room_id = params["roomAssoc"]
        return [{"course": {"nameZh": "高等数学"}, "schedules": [
            {"weekIndex": week, "weekday": 2, "startUnit": 1, "endUnit": 2, "teacherName": "教师甲",
             "room": {"id": room_id, "nameZh": f"Z3-{room_id}"}} for week in range(1, 19)
        ]}]
    raise ValueError("演示模式未实现的移动教务接口")


def _lessons():
    # 混合已有课程与不冲突的周末选修课，便于组合使用余量和冲突筛选。
    elective = {"courseName": "数据可视化", "credits": 2, "examMode": "考查", "teachers": ["教师H"], "weeksStr": "1~16",
                "weekday": 6, "startUnit": 3, "endUnit": 4, "campus": "仙林校区", "room": "德业楼Z4-203"}
    return [
        {
            "id": i, "code": f"DEMO{i:02}", "course": {"nameZh": a["courseName"], "credits": a.get("credits")},
            "limitCount": 60, "stdCount": 60 if i % 3 == 0 else 45 + i, "openDepartment": {"nameZh": "示例学院"},
            "teacherAssignmentList": [{"person": {"nameZh": t}} for t in a["teachers"]],
            "examMode": {"nameZh": a.get("examMode", "考试")},
            "scheduleText": {"dateTimePlacePersonText": {"textZh":
                f'{a["weeksStr"]}周 星期{"一二三四五六日"[a["weekday"] - 1]} {a["startUnit"]}~{a["endUnit"]}节 '
                f'{a["campus"]} {a["room"]} {"、".join(a["teachers"])}'}},
        }
        for i, a in enumerate([*_SAMPLE["activities"][:7], elective], 1)
    ]


def _classes():
    return [{"id": i, "code": f"DEMO-{i:02}", "nameZh": name, "grade": str(_TODAY.year - 2), "stdCount": 32 + i}
            for i, name in enumerate(("经济学一班", "金融学一班", "会计学二班"), 1)]


def _pages(path):
    if path.endswith("/exam-arrange"):
        return _exams()
    if path.endswith("/student-info"):
        return ("<table><tr><td>姓名</td><td>示例同学</td><td>学历层次</td><td>本科</td></tr>"
                "<tr><td>专业院系</td><td>示例学院</td><td>行政班</td><td>示例班级</td></tr></table>")
    if path.endswith("/other-exam-signup"):
        return ("<table><tr><th>证书编号</th></tr><tr><td>2025-2026-2</td><td>大学英语四级</td>"
                "<td>536</td><td>通过</td><td>DEMO-001</td></tr></table>"
                "<table><tr><th>准考证号</th></tr><tr><td>2026-2027-1</td><td>大学英语六级</td>"
                f"<td>{_date(15)} 15:00</td><td>德业楼 Z4-118</td><td>DEMO-002</td></tr></table>")
    if path.endswith("/lesson-search"):
        return '<form><input name="courseNameZhLike" placeholder="课程名称"></form>'
    if path.endswith("/room-free"):
        units = [{"value": i, "name": f"第 {i} 节"} for i in range(1, 13)]
        return ('var _campusList=[{"value":2,"text":"仙林校区"}];'
                'var _roomTypeList=[{"value":1,"text":"多媒体教室"}];'
                f'var _units={json.dumps(units)};')
    if path.endswith("/program-completion-preview"):
        courses = [{"code": code, "nameZh": name, "credits": credit, "gradeStr": str(score) if score else None,
                    "resultType": "PASSED" if score else "TAKING", "termsContent": "TERM_5"}
                   for code, name, credit, score in _GRADES]
        model = {"completionSummary": {"passedCredits": 15, "failedCredits": 0, "recognizedCredits": 0},
                 "moduleList": [{"nameZh": "学科基础课", "allCourseList": courses}],
                 "incompletePreviewModule": {"nameZh": "学科基础课", "failedCredits": 2, "courseList": courses[-1:]}}
        return f"var model={json.dumps(model)};"
    raise ValueError(f"演示模式未实现的教务页面：{path}")


def _data(uid, path, params, payload):
    if "/semester/get/" in path:
        sid = int(path.rsplit("/", 1)[1])
        offset = -180 * list(_SEMESTERS).index(sid)
        return {"startDate": _date(offset - 130), "endDate": _date(offset + 30)}
    if "/grade/sheet/info/" in path:
        sid = params["semester"]
        return {"semesterId2studentGrades": {sid: _grades(sid)}}
    if path.endswith("/get-process-grade"):
        return _process_grade(params["lessonId"])
    if path.endswith("/get-notices"):
        return {"notices": [
            {"id": 1, "title": "期末考试安排已发布", "content": "请在考试安排中核对考场和座位号，提前到场。",
             "sendDateTime": f"{_date(-1)} 14:30", "read": uid in _READ_USERS},
            {"id": 2, "title": "自习教室开放提醒", "content": "可在学习助手中查询空闲教室。",
             "sendDateTime": f"{_date(-4)} 09:00", "read": True},
        ]}
    if path.endswith("/get-alert-notifications"):
        return {"alertNotifications": []}
    if path.endswith("/free-list"):
        return {"roomList": [
            {"id": num, "nameZh": f"Z3-{num}", "floor": num // 100, "seatsForLesson": seats,
             "roomType": {"nameZh": "多媒体教室"}, "building": {"nameZh": "德正楼", "campus": {"nameZh": "仙林校区"}}}
            for num, seats in [(106, 48), (203, 80), (305, 120)] if seats >= (payload["seatsForLessonGte"] or 0)
        ]}
    if path.endswith("/my-textbook/search"):
        return {"data": [{"semester": {"nameZh": _SEMESTERS.get(params["semesterAssoc"])}, "studentTextbooks": [
            {"textbook": {"nameZh": title, "author": "示例编写组", "publishingHouse": "示例出版社", "edition": "第 2 版",
                          "textbookType": {"nameZh": "主教材"}, "isbn": f"DEMO-ISBN-{i:03}"},
             "count": 1, "receiveCount": 1} for i, title in enumerate(("大学英语综合教程", "线性代数", "统计学基础"), 1)
        ]}]}
    if path.endswith("/teacher/query-by-term"):
        return []
    if "/lesson-search/semester/" in path:
        return {"data": _lessons()}
    if path.endswith("/search-adminclass"):
        return [c for c in _classes() if not params.get("grades[]") or c["grade"] == params["grades[]"]]
    if path.endswith("/get-all-course-data"):
        cid = params["adminclassId"]
        return {"adminclass": next((c for c in _classes() if c["id"] == cid), {}),
                "lessons": _lessons()[cid - 1:], "currentWeek": 6, "weekIndices": list(range(1, 18))}
    raise ValueError(f"演示模式未实现的教务接口：{path}")


def _request(uid, method, path, *, params=None, payload=None, form=None, limit=None):
    if method == "POST" and path.endswith("/update-notice-state"):
        if form["noticeIds"] == 1:
            _READ_USERS.add(uid)
        text = ""
    elif path.startswith("/student/for-std/") and path.count("/") == 3:
        text = _pages(path)
    else:
        text = json.dumps(_data(uid, path, dict(params or {}), payload))
    return text, SimpleNamespace(url=path)


def install(academic):
    """仅在演示进程中启用，不创建教务会话或发出网络请求。"""
    academic._session = lambda uid: uid
    academic.mobile.fetch = lambda uid, csrf, operation: operation(partial(_mobile_data, uid, csrf))
    academic.person_id = lambda uid, session: uid
    academic._request = _request
