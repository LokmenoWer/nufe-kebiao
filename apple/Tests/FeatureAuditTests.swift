import Foundation
import Testing
@testable import KebiaoCore

@Test func staleAndWrongSemesterCannotOverwriteUsefulRecords() throws {
    var book = Sample.notebook(now: monday)
    let id = book.selectedID
    let request = AcademicRequest.grades(id)
    let at = Int(monday.timeIntervalSince1970)
    try book.store(["fetched_at": .int(at), "grades": [["course_name": "高数"]]], for: request, now: monday)
    let saved = try #require(book.cache["grades.\(id)"])
    #expect(saved.sourceDate == monday)
    #expect(saved.canReuse(at: monday))
    #expect(!saved.canReuse(at: Campus.adding(-1, to: monday)))
    #expect(!saved.canReuse(at: Campus.adding(1, to: monday)))
    for bad: JSON in [
        ["stale": true, "grades": []], ["semester_id": .int(id + 1), "grades": []],
        ["fetched_at": .int(at - 1), "grades": []], ["message": "错误"],
    ] {
        #expect(throws: CampusError.self) { try book.store(bad, for: request) }
    }
    #expect(book.cache["grades.\(id)"]?.value == saved.value)
    #expect(AcademicRequest.studentInfo.cacheKey == nil)
    #expect(AcademicRequest.classmates(id, 2).cacheKey == nil)
}

@Test func localRemoteAndRequiredReadsRemainIndependent() throws {
    let local: JSON = ["kind": "notification", "id": 4, "send_time": "9:00"]
    let ordinary: JSON = ["kind": "notice", "id": 4, "send_time": "9:00"]
    let required: JSON = ["kind": "notice", "id": 9, "force_confirm": true]
    var book = Sample.notebook(now: monday)
    try book.store(["notices": [local, ordinary, required]], for: .notices)
    book.markNotice(local, onServer: false)
    book.markNotice(required, onServer: false)
    #expect(book.isRead(local) && !book.isRead(ordinary) && !book.isRead(required))
    book.markNotice(ordinary, onServer: true)
    let results = try #require(book.cache["notices"]?.value)
    #expect(results["unread"].int == 2 && results["notices"][1]["read"].yes)
    try book.store(["notices": [ordinary]], for: .notices)
    #expect(!book.isRead(local))
}

@Test func examTimeSourcesAndHiddenSeats() throws {
    let input = #"""
        <tr data-finished='true'><td><div class="compact time">2026年9月7日 9：00 至 11：00</div></td>
        <td><span style="font-weight:bold">大学英语</span></td><td>已结束</td></tr>
        <script>var studentExamList = [{"id":8,"seatNo":77}]; var isDisplaySeatNo = false;</script>
        """#
    let row = try AcademicParser.exams(input)["exams"][0]
    #expect(row["finished"].yes && row["exam_id"].int == 8 && row["seat_no"] == .null)
    let parsed = try #require(Exam.parse(row))
    #expect(parsed.start == Campus.at(540, on: monday) && parsed.end == Campus.at(660, on: monday))
    let fallback = Exam.parse(["course": "测试", "date": "2026-09-07", "time": "9:00~11:00"])
    #expect(fallback?.start == parsed.start)
    #expect(
        Exam.parse(["course": "A", "start_at": "2026-09-07T09:00:00.000+08:00", "end_at": "2026-09-07T11:00:00.000+08:00"])?
            .start == parsed.start)
    #expect(Exam.parse(["course": "测试", "time": "2026-09-07 09:00~08:00"]) == nil)
}

@Test func examArchiveRetainsManualHistoryAndMarksOverlap() throws {
    var book = Sample.notebook(now: monday)
    let earlier = Exam(
        id: "local", name: "实验", start: Campus.at(600, on: monday), end: Campus.at(630, on: monday), custom: true)
    let late = Exam(
        id: "cross", name: "晚考", start: Campus.at(1420, on: monday), end: Campus.at(1470, on: monday), custom: true)
    book.exams = [earlier, late]
    let record: JSON = ["exam_id": 5, "course": "数学", "time": "2026-09-07 9:00~10:30", "room": "A101"]
    let unconfirmed: JSON = ["course": "英语", "time": "待定"]
    try book.store(
        [
            "exams": [record, record, unconfirmed],
            "semester_groups": [["semester_id": 111, "semester_name": "特别学期", "exams": [record]]],
        ], for: .exams, now: monday)
    #expect(book.exams.count == 3)
    let pending = ExamArchive(book: book, all: false, now: earlier.end)
    #expect(pending.groups.flatMap(\.exams) == [late] && pending.undated.count == 1)
    let groups = ExamArchive(book: book, all: true, query: "A101", now: earlier.end).groups
    #expect(groups.first?.name == "特别学期" && groups.first?.exams.count == 1)
    #expect(earlier.conflicts(in: book).contains("考试 · 数学"))
    #expect(late.timeText.contains("2026-09-08"))
    let tuesday = Campus.adding(1, to: monday)
    let focus = ExamArchive(book: book, all: false, day: tuesday, now: tuesday)
    #expect(focus.groups.flatMap(\.exams) == [late] && focus.undated.isEmpty)
    #expect(ExamArchive(book: book, all: false, day: tuesday, now: late.end).groups.isEmpty)
    #expect(ExamArchive(book: book, all: true, day: tuesday, now: late.end).groups.flatMap(\.exams) == [late])
    #expect(late.preparationTime(at: monday) > monday)
}

@Test func gradesRedactionAndIrregularProcessColumns() {
    let rows: [JSON] = [
        ["course_name": "统计", "published": true, "credits": 2, "grade": 78, "grade_point": .number(2.8), "passed": true],
        ["course_name": "数学", "published": true, "credits": 3, "grade": 50, "grade_point": 0, "passed": false],
        ["course_name": "英语", "published": false, "credits": 2, "grade": 99, "grade_point": .number(4.9), "passed": false],
    ]
    let data: JSON = ["grades": .array(rows)]
    let masked = GradeSheet(data, semester: 1, scope: .failed, order: .score, revealed: false)
    #expect(masked.shown == rows)
    #expect(masked.stats["weighted_grade_point"].double == 1.12)
    #expect(GradeSheet(data, semester: 1, scope: .failed).shown == [rows[1]])
    #expect(GradeSheet(data, semester: 1, scope: .pending).shown == [rows[2]])
    #expect(GradeSheet(data, semester: 1, order: .points).shown.last == rows[2])
    #expect(GradeSheet.processFields(row: ["测验", 88], titles: ["项目"]).last?.1 == "88")
    #expect(GradeSheet.processFields(row: ["测验"], titles: ["项目", "分数"]).last?.1 == "—")
    let csv = String(decoding: ScheduleExport.grades(rows), as: UTF8.self)
    #expect(csv.contains("待发布") && !csv.contains("99") && !csv.contains("4.9"))
    let grade: JSON = ["semesterId2studentGrades": ["1": [["gradeDetail": "<span data-process='false'>"]]]]
    #expect((try? AcademicParser.grades(grade, semester: 1)["grades"][0]["process_available"].yes) == false)
}

@Test func programResultsRespectFinalDecisionAndShowAlternatives() throws {
    let course: JSON = [
        "code": "X", "name": "金融", "result": "FAILED", "final_result": "TAKING", "credits": 3,
        "term": "TERM_5", "substitutes": [["code": "C2", "name": "投资"]],
    ]
    let data: JSON = ["modules": [["name": "必修", "courses": [course]], ["name": "其他", "courses": [course]]]]
    let details = StudyModule.matching(data, status: "TAKING", query: "投资")
    #expect(details.first?.taking == 3 && details.count == 2)
    #expect(Graduation(data).taking == 3 && !Graduation(data).knowsEarned)
    #expect(StudyModule.matching(data, status: "FAILED", query: "").isEmpty)
    #expect(course.recommendedTerm == "建议第 5 学期")
    let html =
        #"var model = {"moduleList":[],"incompletePreviewModule":{"nameZh":"一级","childrenModuleList":[{"nameZh":"实习","failedCredits":2,"courseList":[{"nameZh":"实习一"}]}]}};"#
    let gap = try AcademicParser.program(html)["incomplete"]
    #expect(MissingModule.items(gap).first?.title == "一级 › 实习")
    #expect(MissingModule.items(gap).first?.courses.first?["name"].text == "实习一")
}

@Test func campusRecordsRetainAllSectionsAndOnlyAllowedStudentFields() throws {
    let html = """
        <table><tr><th>学期</th><th>科目</th><th>准考证号</th><th>考试时间</th><th>考场</th></tr>
        <tr><td>2026</td><td>四级</td><td>111</td><td>2026-09-07 09:00</td><td>一楼</td></tr></table>
        """
    let rows = AcademicParser.otherExams(html + html)["arrangements"].list
    #expect(rows.count == 2 && rows[0]["admission_no"].text == "111")
    let draft = try #require(ExamSuggestion(rows[0]))
    #expect(draft.exam.start == Campus.at(540, on: monday) && draft.needsDuration && draft.exam.seat.isEmpty)
    let info = try AcademicParser.studentInfo(
        "<tr><th>学号：</th><td>1</td><th>证件号</th><td>2</td><th>专业方向</th><td>计算机</td></tr>")
    #expect(info["fields"].fields.count == 2)
    #expect(info["fields"]["证件号"] == .null)
    #expect(AcademicParser.avatarPath(in: #"<img src="/student/picture/common/avatar/../../abc">"#) == nil)
    let books: JSON = [
        "data": [
            [
                "semester": ["id": 1],
                "studentTextbooks": [
                    ["textbook": ["nameZh": "统计", "dates": "2024"], "orderType": "统一", "count": 2, "receiveCount": 1]
                ],
            ]
        ]
    ]
    #expect(throws: CampusError.self) { try AcademicParser.textbooks(books, semester: 2) }
    let row = try AcademicParser.textbooks(books, semester: 1)["textbooks"][0]
    #expect(row["published"].text == "2024" && row["order_type"].text == "统一")
    #expect(TextbookOrder(row: row).remaining == 1)
    #expect(TextbookOrder(row: ["count": 1]).remaining == nil)
}

@Test func selectionReviewRestoresOrderAndBlocksChanges() throws {
    let a: JSON = ["id": 41, "name": "体育", "code": "A", "time": "1-5周 星期二 1-2节", "limit_count": 20, "selected_count": 18]
    let b: JSON = ["id": 42, "name": "科技", "code": "B", "selected_count": 19]
    let plan: JSON = [
        "id": 1, "turn_id": 3, "student_id": 4, "lessons": [a, b], "mode": "multiple", "status": "scheduled",
        "start_at": .number(monday.timeIntervalSince1970), "end_at": .number(monday.timeIntervalSince1970 + 3600),
    ]
    #expect(plan.matchesTurn(["id": 3, "student_id": 4]) && !plan.matchesTurn(["id": 3, "student_id": 5]))
    #expect(plan.canRunSelection(at: monday) && !plan.canRunSelection(at: Campus.at(60, on: monday)))
    #expect(plan.canCancelSelection && a.remainingPlaces == 2 && b.remainingPlaces == nil)
    var draft = SelectionDraft(previous: plan)
    #expect(draft.ids == [41, 42] && draft.mode == .multiple)
    draft.reconcile([b], scope: "public")
    #expect(draft.scopes[42] == "public")
    try draft.validate(["lessons": [a]], scope: "")
    try draft.validate(["lessons": [b]], scope: "public")
    let snapshot = draft
    for data: JSON in [
        ["lessons": []], ["lessons": [a], "stale": true], ["lessons": [a], "selected_lesson_ids": [41]],
        ["lessons": [["id": 41, "name": "体育", "code": "C", "time": "变更"]]],
    ] {
        #expect(throws: CampusError.self) { try snapshot.validate(data, scope: "") }
    }
    let inFlight: JSON = ["status": "scheduled", "pending_lesson_ids": [41], "lessons": [a]]
    #expect(inFlight.planLocked && !inFlight.canCancelSelection && SelectionDraft(previous: inFlight).ids.isEmpty)
    let auto: JSON = ["status": "scheduled", "auto_drop": true, "lessons": [a]]
    #expect(auto.planLocked)
}

@Test func courseTintsIdentifyEveryPresetAndKeepLightOrDarkTextLegible() {
    #expect(Set(CourseColors.names).count == CourseColors.palette.count)
    #expect(CourseColors.name(0xfe2301) == "#FE2301")
    #expect(CourseColors.darkText(on: 0xffff00))
    #expect(CourseColors.darkText(on: 0xffffff))
    #expect(!CourseColors.darkText(on: 0))
    #expect(!CourseColors.darkText(on: 0x290b67))
    #expect(CourseColors.rgb(-1, .nan, 2) == 255)
    for item in CourseColors.palette {
        let components = [16, 8, 0].map { Float((item >> $0) & 255) / 255 }
        #expect(CourseColors.rgb(components[0], components[1], components[2]) == item)
        #expect(!CourseColors.name(item).contains("#"))
    }
}

@Test func menuDaySeparatesNextExamFromSelectedDateAndCompletedTasks() throws {
    var book = Sample.notebook(now: monday)
    let today = MenuDay(book, selection: nil, now: monday)
    #expect(today.exams.count == 1 && today.tasks.count == 2)
    let next = Campus.adding(1, to: monday)
    let tomorrow = MenuDay(book, selection: next, now: monday)
    #expect(tomorrow.exams.isEmpty && tomorrow.next == nil)
    #expect(tomorrow.totalPending == 2 && tomorrow.tasks.count == 1)
    #expect(tomorrow.tasks.first?.day == next && tomorrow.lessons.allSatisfy { $0.day == next })
    book.assignments[1].done = true
    #expect(MenuDay(book, selection: next, now: monday).tasks.isEmpty)
    let exam = try #require(book.exams.first)
    #expect(MenuDay(book, selection: exam.start, now: monday).exams == [exam])
    #expect(MenuDay(book, selection: exam.start, now: exam.end).exams.first?.name == book.exams.last?.name)
}

@Test func noticeOriginSeparatesMissingFieldsAndPreservesSchoolOnlyLinks() throws {
    let primary: JSON = [
        "id": 9, "title": "通知", "item": "补充", "content": "<p>考试安排</p>", "archived": true, "read": true,
    ]
    let alert: JSON = [
        "id": 9, "title": "提醒", "infoUrl": "/student/for-std/grade/sheet?a=2&b=3", "content": "消息",
    ]
    let result = try SchoolNotice.combine(["notices": [primary]], ["alertNotifications": [alert]])
    let rows = result["notices"].list
    #expect(result["unread"].int == 1)
    #expect(rows[0]["kind"].text == "notice" && rows[0]["title"].text == "通知")
    #expect(rows[1]["kind"].text == "notification" && rows[1]["title"].text == "提醒")
    #expect(NoticeScope.alerts.includes(rows[1]) && NoticeScope.archived.includes(rows[0]))
    #expect(!NoticeScope.confirmation.includes(rows[1]))
    #expect(
        SchoolNotice.original(rows[1])?.absoluteString == "https://jwxt.nufe.edu.cn/student/for-std/grade/sheet?a=2&b=3")
    for invalid in [
        "//other.example/student/test", "http://jwxt.nufe.edu.cn/student/a", "https://other.example/student/a",
        "/student/login", "",
    ] {
        #expect(SchoolNotice.original(["info_url": .string(invalid)]) == nil)
    }
    #expect(throws: CampusError.self) {
        try SchoolNotice.combine(["notices": [primary]], ["alertNotifications": [.null]])
    }
    let noID: JSON = ["title": "图书馆", "send_time": "2026-09-05", "kind": "notification"]
    var book = Sample.notebook(now: monday)
    book.markNotice(noID, onServer: false)
    #expect(book.isRead(noID))
    book.markNotice(noID, onServer: false)
    #expect(!book.isRead(noID))
}

@Test func receiptRequiresMatchingAccountTurnModeAndExactLessonOrder() {
    let plan: JSON = [
        "id": 3, "turn_id": 5, "student_id": 4, "status": "scheduled", "mode": "single", "auto_drop": false,
        "monitor_first": false, "lessons": [["id": 10], ["id": 11]],
    ]
    let draft = SelectionDraft(previous: plan)
    let turn: JSON = ["id": 5, "student_id": 4]
    #expect(plan.confirmsSave(turn: turn, draft: draft, replacing: plan))
    #expect(plan.confirmsPlan(plan))
    for (key, value) in [
        ("id", JSON.int(4)), ("turn_id", .int(1)), ("student_id", .int(33)), ("mode", "race"),
        ("lessons", [["id": 11], ["id": 10]]), ("lessons", [["id": 10], ["id": 11], [:]]), ("status", .null),
    ] {
        var fields = plan.fields
        fields[key] = value
        let response = JSON.object(fields)
        #expect(!response.confirmsPlan(plan))
        #expect(!response.confirmsSave(turn: turn, draft: draft, replacing: plan))
    }
}
