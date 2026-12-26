import Foundation
import Testing
@testable import KebiaoCore

@Test func schoolExamsRespectSeatVisibility() throws {
    let html = """
        <table id="exams"><tr data-finished="false"><td><div class="time">2027-01-10 08:40~10:40</div>
        <div><span>仙林校区</span><span>德业楼</span><span>德业楼Z4-101</span></div></td>
        <td><span style="font-weight: bold">统计学</span><span class="tag-span type2">期末</span></td>
        <td>未开始</td></tr></table><script>
        var isDisplaySeatNo = true;
        var studentExamList = [{'studentId':77,'id':101,'seatNo':12}];</script>
        """
    let data = try AcademicParser.exams(html)
    let exam = try #require(Exam.parse(data["exams"][0]))
    #expect(exam.room == "仙林校区 德业楼Z4-101")
    #expect(exam.name == "统计学" && exam.seat == "12" && exam.kind == "期末")
    #expect(Campus.clock(exam.start) == "08:40")
    #expect(Campus.ymd(exam.end) == "2027-01-10")
    let hidden = try AcademicParser.exams(html.replacingOccurrences(of: "true;", with: "false;"))
    #expect(hidden["exams"][0]["seat_no"] == .null)
    #expect(throws: CampusError.self) { try AcademicParser.exams("<html>请登录</html>") }
}

@Test func schoolGradesAndProgress() throws {
    let input: JSON = [
        "semesterId2studentGrades": [
            "141": [
                [
                    "courseCode": "A", "courseName": "甲", "credits": 4, "gp": 4, "gaGrade": "90", "passed": true,
                    "published": true,
                    "gradeDetail": "<span data-process=\"true\" data-lessonId=11 data-typeid=22></span>",
                ],
                [
                    "courseCode": "B", "courseName": "乙", "credits": 2, "gp": 1, "gaGrade": "50", "passed": false,
                    "published": true,
                ],
                ["courseName": "丙", "credits": 10, "published": false],
            ]
        ]
    ]
    let data = try AcademicParser.grades(input, semester: 141)
    #expect(data["stats"]["published"].int == 2)
    #expect(data["stats"]["passed_credits"].int == 4)
    #expect(data["stats"]["weighted_grade_point"].double == 3)
    #expect(data["grades"][0]["process_available"].yes)
    #expect(data["grades"][0]["process_lesson_id"].int == 11)
    #expect(data["grades"][0]["process_grade_type_id"].int == 22)
    let exact = Graduation(["summary": ["passedCredits": 50, "inCredits": 0, "takingCredits": 5, "requiredCredits": 100]])
    #expect(exact.earned == 50 && exact.taking == 5 && exact.required == 100)
    #expect(!exact.estimate)
    let program = try AcademicParser.program(
        """
        <script>var model = {completionSummary: {passedCredits:20, failedCredits:3},
        incompletePreviewModule: {failedCredits:3},moduleList:[{nameZh:'核心', children:[
        {courseList: [{code:'M1',nameZh:'数学',credits:2,finalResultType:{'$name':'TAKING'}}]}]}]};</script>
        """)
    let estimated = Graduation(program)
    #expect(estimated.taking == 2 && estimated.estimate && estimated.required == 23)
    let unknown = Graduation(["summary": ["passedCredits": 10, "failedCredits": 2], "incomplete": ["failed_credits": 3]])
    #expect(unknown.required == nil && !unknown.estimate)
}

@Test func checkPersonalRosterAndNormalize() throws {
    let student: JSON = ["code": "001", "activities": [["lessonId": 3]], "lessonSearchVms": [["id": 9]]]
    let data: JSON = ["studentTableVms": [student]]
    #expect(MobileRecords.validatesLesson(in: data, student: "001", lesson: 3))
    #expect(MobileRecords.validatesLesson(in: data, student: "001", lesson: 9))
    #expect(!MobileRecords.validatesLesson(in: data, student: "002", lesson: 9))
    #expect(!MobileRecords.validatesLesson(in: data, student: "001", lesson: 10))
    #expect(!MobileRecords.validatesLesson(in: ["studentTableVms": [student, student]], student: "001", lesson: 3))
    #expect(AcademicRequest.classmates(161, 3).cacheKey == nil)
    let records = try MobileRecords.classmates([["nameZh": "甲", "code": "0012", "phone": "private"], [:], ["nameZh": "甲"]])
    #expect(records["classmates"].list.count == 2)
    #expect(records["classmates"][1]["position"].int == 3)
    #expect(records["classmates"][0]["student_code"].text == "0012")
    #expect(records["classmates"][0]["phone"] == .null)
    let todos = try MobileRecords.todos([
        ["todoCount": "3", "item": "评教", "appUrl": "private"], ["todoCount": 0, "item": "作业"],
    ])
    #expect(todos == ["todos": [["name": "评教", "count": 3]]])
}

@Test func onlyExactMobileCallbacks() throws {
    let home = MobilePortal.home
    let allowed = try MobilePortal.redirect(home + "?state=fixture", to: home)
    #expect(allowed == ["state": "fixture"])
    for invalid in [
        "https://example.org/path?state=fixture", home + "#abc", home + "?key=abc&key=def", home + "/any?key=a",
    ] {
        #expect(throws: CampusError.self) { try MobilePortal.redirect(invalid, to: home) }
    }
}

@Test func roomActivitiesStayWithinRoomAndPeriodTable() throws {
    let rows: JSON = [
        [
            "course": ["nameZh": "示例课"],
            "schedules": [
                ["weekday": 1, "weekIndex": 1, "room": ["id": 55, "nameZh": "Z3"], "startTime": 820, "endTime": 945],
                ["weekday": 1, "weekIndex": 2, "room": ["id": 60, "nameZh": "Z4"], "startTime": 820, "endTime": 945],
                [
                    "weekday": 3, "weekIndex": 2, "room": ["id": 55, "nameZh": "Z3"], "startTime": "09:15",
                    "endTime": "11:25",
                ],
            ],
        ]
    ]
    let result = try MobileRecords.roomSchedule(rows, id: 55)
    #expect(result["activities"].list.count == 1)
    #expect(result["activities"][0]["endUnit"].int == 2)
    #expect(result["partial"].yes)
    let table = try ReferenceSchedule(result, base: Sample.notebook(now: monday).primary.term)
    #expect(table.unoccupied(monday) == nil)
    #expect(MobileRecords.time(2399).isEmpty)
    let calendar = try MobileRecords.calendar(
        [
            ["id": 3, "startDate": "2026-09-07T08:20:00+08:00", "endDate": "2026-09-20", "weekIndices": [1, 2]]
        ], events: [["nameZh": "假期", "startDate": "2026-09-13", "endDate": "2026-09-14"]], semester: 3)
    #expect(calendar["events"][0]["name"].text == "假期")
}

@Test func selectionBoundariesAndSchoolCatalog() throws {
    let data: JSON = [
        "id": 22, "name": "批次",
        "selectDateTimeRange": [
            "startDateTime": "2026-09-07 12:00:00", "endDateTime": "2026-09-07 12:30:00",
        ],
    ]
    let turn = try #require(SchoolCatalog.turn(data, student: 3))
    #expect(turn["start_at"].date == Campus.at(720, on: monday))
    #expect(SchoolCatalog.count("36-1") == 36)
    #expect(SchoolCatalog.count(-3) == nil)
    #expect(SchoolCatalog.planIDs([["children": [["planCourses": [["id": 1], ["id": 5]]]]]]) == [1, 5])
    #expect(SchoolCatalog.tabs(["turn": ["turnTab": ["showPublicCourseTab": true]]])[0]["id"] == "public")
    var draft = SelectionDraft()
    draft.mode = .race
    draft.toggle(["id": 1, "selected": true])
    draft.toggle(["id": 2, "course_pack": 5])
    #expect(draft.ids.isEmpty)
    draft.toggle(["id": 3])
    let single = draft
    #expect(throws: CampusError.self) { try single.body(for: turn) }
    for id in 4...15 { draft.toggle(["id": .int(id)]) }
    #expect(draft.choices.count == 10)
    draft.move(0, by: 1)
    let body = try draft.body(for: turn)
    #expect(body["lesson_ids"][0].int == 4)
    #expect(!body["auto_drop"].yes && !body["monitor_first"].yes)
    #expect(AcademicRequest.catalog(3, 22, "public").cacheKey == nil)
}

@Test func gradeStatsIgnoreInvalidCreditsAndPoints() throws {
    let rows: [JSON] = [
        ["published": true, "passed": true, "credits": 3, "grade_point": 4],
        ["published": true, "passed": true, "credits": -1, "grade_point": 5],
        ["published": true, "passed": false, "credits": 2, "grade_point": "1e301"],
        ["published": true, "passed": true, "credits": "1e300", "grade_point": "1e300"],
    ]
    let stats = AcademicParser.gradeStats(rows)
    #expect(stats["passed_credits"].double == 3)
    #expect(stats["weighted_grade_point"].double == 4)
    _ = try JSONEncoder().encode(stats)
}
