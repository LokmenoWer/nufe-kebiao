import Foundation
import Testing
@testable import KebiaoCore

private func lesson(_ weekday: Int = 1, room: String = "Z3-117", weeks: [Int] = [1, 3]) -> Course {
    Course(
        name: "课，程;A", teachers: "示例教师", room: room, weekday: weekday, weeks: weeks, startUnit: 1,
        endUnit: 2, startMinute: 500, endMinute: 585, lessonID: 9, remark: "示例备注")
}
private func semester(_ courses: [Course]) -> Term {
    Term(
        semester: Semester(id: 161, name: "2026-2027-1"), firstMonday: monday, weeks: 18, courses: courses, updated: monday)
}

@Test func compareChangesByDateAndLesson() throws {
    let old = semester([lesson()])
    let split = semester([lesson(weeks: [3]), lesson(weeks: [1])])
    #expect(ScheduleChange.compare(old, split, after: monday).isEmpty)
    let moved = semester([lesson(3, room: "JB404", weeks: [1])])
    let changes = ScheduleChange.compare(old, moved, after: monday)
    #expect(changes.count == 2)
    #expect(changes[0].kind == "调课")
    #expect(changes[0].before.contains("Z3") && changes[0].after.contains("JB404"))
    #expect(changes[1].kind == "停课")
    #expect(ScheduleChange.compare(moved, old, after: Campus.adding(10, to: monday)).first?.kind == "新增")
    var book = TermBook(term: old)
    let empty = semester([])
    #expect(throws: CampusError.self) { try book.replace(empty, now: monday) }
    #expect(book.term == old)
    var stale = moved
    stale.updated = monday.addingTimeInterval(-60)
    #expect(throws: CampusError.self) { try book.replace(stale, now: monday) }
    _ = try book.replace(moved, now: monday)
    #expect(book.changes == changes)
    _ = try book.replace(moved, now: Campus.adding(8, to: monday))
    #expect(book.changes.isEmpty)
}

@Test func overlappingTimetableAndWeekend() throws {
    let first = lesson()
    var second = lesson()
    second.startUnit = 2
    second.startMinute = 545
    second.endUnit = 3
    second.endMinute = 640
    var adjacent = lesson()
    adjacent.startMinute = 640
    adjacent.endMinute = 685
    adjacent.startUnit = 4
    adjacent.endUnit = 4
    let agenda = Agenda(semester([first, second, adjacent, lesson(6, weeks: [3])]))
    let week = WeekLayout(agenda: agenda, selected: monday, hideWeekend: true)
    #expect(week.days.count == 5)
    #expect(week.columns[monday]?.count == 2)
    #expect(week.columns[monday]?.first?.meetings.count == 2)
    #expect(agenda.conflicts(with: agenda.meetings[1]).count == 1)
    #expect(WeekLayout(agenda: agenda, selected: Campus.adding(14, to: monday), hideWeekend: true).days.count == 7)
    let now = Campus.at(585, on: monday)
    #expect(agenda.next(after: now)?.course.id == second.id)
    let uncertain = Course(name: "时间待定", weekday: 1, weeks: [1], startUnit: 1, endUnit: 2)
    let noTime = Agenda(semester([uncertain]))
    #expect(noTime.on(monday).count == 1)
    #expect(noTime.next(after: monday) == nil)
    #expect(ScheduleExport.calendar(agenda: noTime, exams: []).range(of: Data("BEGIN:VEVENT".utf8)) == nil)
}

@Test func localTermManagement() throws {
    var local = Notebook(ImportedTerm(term: semester([lesson()]), student: Student(), semesters: []), connection: .file)
    #expect(throws: CampusError.self) {
        try local.saveTerm(id: 161, name: "新名称", monday: monday, length: 2, primary: false)
    }
    try local.saveTerm(id: 161, name: "重新排课", monday: Campus.adding(7, to: monday), length: 4, primary: false)
    #expect(local.current.agenda.meetings.first?.day == Campus.adding(7, to: monday))
    try local.saveTerm(id: nil, name: "下一学期", monday: Campus.adding(140, to: monday), length: 16, primary: true)
    #expect(local.books.count == 2 && local.primaryID == local.selectedID)
    #expect(local.primary.term.name == "下一学期")
    local.removeTerm(local.primaryID)
    #expect(local.books.count == 2)
    local.removeTerm(161)
    #expect(local.books.count == 1)
    try local.validate()
}

@Test func remindersAreOrderedLimitedAndPrivate() throws {
    let agenda = Agenda(semester([lesson()]))
    let start = Campus.at(510, on: Campus.adding(1, to: monday))
    let exam = Exam(id: "1", name: "线性代数", start: start, end: start.addingTimeInterval(7200), room: "教室", seat: "99")
    let task = Assignment(title: "提交", due: Campus.at(480, on: monday), remind: true)
    var ignored = task
    ignored.done = true
    var prefs = Reminders(classes: true, exams: true)
    let plan = ReminderPlan.build(now: monday, agenda: agenda, exams: [exam], tasks: [task, ignored], preferences: prefs)
    #expect(plan.count == 5)
    #expect(
        plan[0].target == "day" && plan[0].at == Campus.at(480, on: monday)
            || plan[1].target == "day" && plan[1].at == Campus.at(480, on: monday))
    #expect(plan[2].at == Campus.at(1200, on: monday))
    #expect(plan[3].at == start.addingTimeInterval(-45 * 60))
    #expect(plan.map(\.at) == plan.map(\.at).sorted())
    prefs.privateText = true
    let hidden = ReminderPlan.build(now: monday, agenda: agenda, exams: [exam], tasks: [task], preferences: prefs, limit: 4)
    #expect(hidden.count == 4)
    #expect(hidden.map(\.id) == Array(plan.prefix(4).map(\.id)))
    #expect(hidden.allSatisfy { $0.title == "南财课表" && !$0.body.contains("99") && !$0.body.contains("Z3") })
    #expect(ReminderPlan.build(now: monday, agenda: agenda, exams: [], tasks: [ignored], preferences: Reminders()).isEmpty)
    let full = ReminderPlan.build(
        now: monday, agenda: Sample.notebook(now: monday).primary.agenda, exams: [], tasks: [], preferences: prefs)
    #expect(full.count == 60)
    #expect(Set(full.map(\.id)).count == 60)
}

@Test func widgetsAndShortcutsCarryNoPrivateFields() throws {
    let term = semester([lesson()])
    var book = Notebook(
        ImportedTerm(term: term, student: Student(name: "身份字段", code: "学号字段"), semesters: []), connection: .file)
    let start = Campus.at(490, on: monday)
    book.exams = [Exam(id: "1", name: "期末考试", start: start, end: Campus.at(600, on: monday), seat: "私人座位号")]
    book.current.notes["lesson-9"] = "私人记录"
    let snapshot = WidgetSnapshot(agenda: book.primary.agenda, exams: book.exams, expired: false, now: monday)
    #expect(snapshot.next(monday)?.exam == true)
    #expect(snapshot.week(monday).count == 2)
    #expect(snapshot.week(Campus.at(601, on: monday)).first?.start == Campus.at(500, on: Campus.adding(14, to: monday)))
    #expect(snapshot.timeline(from: monday).contains(Campus.at(500, on: monday)))
    #expect(snapshot.timeline(from: monday).contains(Campus.at(585, on: monday)))
    let text = String(decoding: try JSONEncoder().encode(snapshot), as: UTF8.self)
    let today = QuickLookups.today.describe(book, at: monday)
    let focus = QuickLookups.nextLesson.describe(book, at: Campus.at(510, on: monday))
    let exam = QuickLookups.nextExam.describe(book, at: monday)
    #expect(focus.contains("正在上课") && today.contains("Z3-117"))
    #expect(exam.contains("期末考试"))
    for privateValue in ["私人记录", "示例教师", "私人座位号", "示例备注", "学号字段", "身份字段"] {
        #expect(!(text + today + focus + exam).contains(privateValue))
    }
}

@Test func icsUsesUTCAndFoldsUTF8Safely() throws {
    var one = lesson()
    one.remark = String(repeating: "会计,审计;报表\n", count: 25)
    let term = semester([one, one])
    let data = ScheduleExport.calendar(
        agenda: Agenda(term), exams: [], options: CalendarExportOptions(remarks: true), now: monday)
    let text = try #require(String(data: data, encoding: .utf8))
    #expect(text.hasSuffix("END:VCALENDAR\r\n"))
    #expect(text.components(separatedBy: "\r\n").allSatisfy { $0.utf8.count <= 75 })
    #expect(text.components(separatedBy: "BEGIN:VEVENT").count == 3)
    #expect(text.contains("DTSTART:20260907T002000Z"))
    #expect(text.contains("会计\\,审计\\;报表\\n"))
    let csv = String(decoding: ScheduleExport.grades([["course_name": "=A1", "course_code": "@test"]]), as: UTF8.self)
    #expect(csv.contains("'=A1") && csv.contains("'@test"))
}

@Test func sharedWeekIsRedactedAndKeepsCollisions() {
    var local = lesson(2, room: "私人活动地点", weeks: [1])
    local.custom = true
    local.name = "个人日程"
    let agenda = Agenda(semester([lesson(), lesson(room: "同一节次"), local]))
    let redacted = SharedWeek(agenda, date: monday, showRooms: false, includeCustom: false)
    #expect(redacted.days.count == 7 && redacted.count == 2)
    #expect(redacted.days.first?.lessons.count == 2)
    let description = String(describing: redacted)
    for field in ["个人日程", "私人活动地点", "同一节次", "Z3-117", "示例教师", "示例备注"] {
        #expect(!description.contains(field))
    }
    let full = SharedWeek(agenda, date: monday, showRooms: true, includeCustom: true)
    #expect(full.days[1].lessons.first?.room == "私人活动地点")
    #expect(full.count == 3)
    #expect(SharedWeek(agenda, date: Campus.adding(7, to: monday), showRooms: false, includeCustom: true).count == 0)
}

@Test func readSubscriptionChangesStayRead() {
    let a = ScheduleChange(day: monday, name: "课程甲", before: "甲楼", after: "乙楼")
    let b = ScheduleChange(day: Campus.adding(1, to: monday), name: "课程乙", before: "丙楼", after: "")
    let past = ScheduleChange(day: Campus.adding(-1, to: monday), name: "课程丙", before: "", after: "甲楼")
    var entry = TermBook(term: semester([]))
    #expect(entry.importChanges([a, a, past], now: monday) == [a])
    #expect(entry.changes.count == 2)
    #expect(entry.importChanges([a, past], now: monday).isEmpty)
    entry.changes.removeAll()
    #expect(entry.importChanges([a, b, past], now: monday) == [b])
    #expect(entry.changes == [b])
    #expect(entry.importChanges([b], now: monday).isEmpty)
    #expect(entry.changes == [b])
}

@Test func calendarExportMatchesChoicesAndNeverEmitsPastAlarmsOrExams() throws {
    var first = lesson()
    first.remark = "明细不要默认输出"
    var extra = lesson(2)
    extra.name = "讨论课"
    extra.custom = true
    var missing = lesson(3)
    missing.startMinute = nil
    missing.endMinute = nil
    let agenda = Agenda(semester([first, extra, missing]))
    let end = Campus.at(700, on: monday)
    let exams = [
        Exam(id: "open", name: "测验", start: Campus.at(600, on: monday), end: end, room: "1号考场", seat: "33"),
        Exam(id: "old", name: "往期考试", start: Campus.at(330, on: monday), end: Campus.at(410, on: monday), custom: true),
    ]
    let now = Campus.at(500, on: monday)
    var options = CalendarExportOptions(
        range: monday...Campus.adding(6, to: monday), custom: false, locations: false, reminderMinutes: 20)
    let preview = CalendarExport(agenda: agenda, exams: exams, options: options, now: now)
    #expect(preview.events.count == 2 && preview.exams == 1 && preview.skipped == 1)
    let file = String(decoding: ScheduleExport.calendar(preview, now: now), as: UTF8.self)
    #expect(file.components(separatedBy: "BEGIN:VALARM").count == 2)
    #expect(file.contains("TRIGGER:-PT20M") && file.contains("测验"))
    for text in ["示例教师", first.remark, "座位", "往期考试", "LOCATION:", "讨论课"] { #expect(!file.contains(text)) }
    options.seats = true
    options.remarks = true
    options.locations = true
    options.teachers = true
    let detailed = String(
        decoding: ScheduleExport.calendar(agenda: agenda, exams: exams, options: options, now: now), as: UTF8.self)
    #expect(
        detailed.contains("座位 33") && detailed.contains("示例教师") && detailed.contains("1号考场")
            && detailed.contains(first.remark))
    let ended = CalendarExport(agenda: agenda, exams: exams, options: CalendarExportOptions(upcomingOnly: true), now: end)
    #expect(ended.exams == 0 && !ended.events.contains { $0.end <= end })
    first.room = "新教室"
    let changed = CalendarExport(agenda: Agenda(semester([first])), exams: [], options: options, now: now)
    #expect(changed.events.first?.id == preview.events.first?.id)
}

@Test func pinnedSemesterStaysForRemindersAndWidgetsAcrossLoginAndChanges() throws {
    var first = semester([lesson()])
    first.semester = Semester(id: 161, name: "当前学期")
    var other = first
    other.semester = Semester(id: 141, name: "短学期")
    other.firstMonday = Campus.adding(21, to: monday)
    let all = [first.semester, other.semester]
    let latest = ImportedTerm(term: first, student: Student(), semesters: all)
    var book = Notebook(latest, connection: .web(ServiceCredentials(address: .primary, cookies: [], csrf: "")))
    #expect(book.requestedSemester(161) == nil)
    #expect(book.requestedSemester(141) == 141)
    _ = try book.merge(ImportedTerm(term: other, student: Student(), semesters: all), primary: false, now: monday)
    book.selectedID = 141
    #expect(book.primaryID == 161 && !book.semesterPinned)
    book.useSelectedSemester()
    #expect(book.primaryID == 141 && book.requestedSemester(141) == 141)
    #expect(book.widgetSnapshot(expired: false, now: monday).firstMonday == other.firstMonday)
    _ = try book.merge(latest, primary: true, now: monday)
    #expect(book.primaryID == 141 && book.semesterPinned)
    #expect(try JSONDecoder().decode(Notebook.self, from: JSONEncoder().encode(book)).semesterPinned)
    var damaged = latest
    damaged.term.courses = []
    #expect(throws: CampusError.self) {
        try book.merge(damaged, primary: true, now: monday, followingSchool: true)
    }
    #expect(book.primaryID == 141 && book.semesterPinned)
    #expect(book.requestedSemester(141, followingSchool: true) == nil)
    _ = try book.merge(latest, primary: true, now: monday, followingSchool: true)
    #expect(!book.semesterPinned && book.primaryID == 161 && book.selectedID == 161)
    #expect(book.books[141]?.term.name == "短学期")
}
