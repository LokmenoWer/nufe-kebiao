import Foundation
import Testing
@testable import KebiaoCore

private func pendingBook() throws -> Notebook {
    let data: JSON = [
        "semester_id": 32, "semester_name": "实践学期", "week1_monday": "2026-09-07", "weeks": 8,
        "activities": [
            [
                "courseName": "创新实践", "lessonId": 81, "lessonCode": "P01", "weekday": .null, "startUnit": 6,
                "endUnit": 7, "startTime": "13:40", "endTime": "15:05", "weeksStr": "1-5(单)", "room": "201",
                "campus": "实践园", "teachers": ["张老师（编号）"],
            ]
        ],
    ]
    let imported = try TimetableImport.timetable(data)
    var book = Notebook(imported, connection: .file)
    let row = try #require(book.current.term.waiting.first)
    let local = row.draft(in: imported.term, on: imported.term.firstMonday)
    book.current.additions = [local]
    return book
}

@Test func draftKeepsKnownPartsAndDoesNotMergeParallelClasses() throws {
    let book = try pendingBook()
    let local = try #require(book.current.additions.first)
    #expect(local.name == "创新实践" && local.teachers == "张老师" && local.location == "实践园 201")
    #expect(local.weeks == [1, 3, 5] && local.weekday == 1 && local.periods == 6...7)
    #expect(local.startMinute == 820 && local.endMinute == 905)
    let mobile: [JSON] = [
        ["lesson_id": 81, "name": "创新实践", "unpublished": true],
        ["lesson_id": 82, "name": "创新实践", "code": "P01", "unpublished": true],
        ["lesson_id": 83, "name": "创新实践", "meetings": [["date": "2026-09-14"]]],
    ]
    let pending = book.current.term.pendingCourses(mobile: mobile)
    #expect(pending.map(\.lessonID) == [81, 82])
    #expect(pending.first?.weeks == [1, 3, 5])
    let copy = try JSONDecoder().decode(Notebook.self, from: JSONEncoder().encode(book))
    #expect(copy.current.additions == [local] && copy.current.term.waiting == book.current.term.waiting)
}

private func officialCourse(_ id: Int = 81) -> Course {
    Course(
        name: "创新实践", room: "新教室", weekday: 1, weeks: [1, 3, 4], startUnit: 6, endUnit: 7,
        startMinute: 820, endMinute: 905, lessonID: id, code: "P01")
}

@Test func partialPublicationDeduplicatesOnlyCoveredWeeksEverywhere() throws {
    var book = try pendingBook()
    let old = try #require(book.current.additions.first)
    let now = book.current.term.firstMonday
    var calendar = CalendarConnection(list: PlannerDestination(identifier: "local", title: "测试"))
    let before = CalendarPlan(book: book, connection: calendar, now: now)
    for (key, entry) in before.desired { calendar.events[key] = CalendarReference(identifier: key, end: entry.end) }
    var term = book.current.term
    term.courses = [officialCourse()]
    term.unscheduled = nil
    _ = try book.current.replace(term, now: now)
    let agenda = book.current.agenda
    #expect(old.coveredWeeks(in: term) == [1, 3])
    #expect(agenda.meetings.map { term.week($0.day) } == [1, 3, 4, 5])
    #expect(agenda.meetings.map(\.course.custom) == [false, false, false, true])
    #expect(book.current.additions == [old])
    let next = book.nextMeeting(for: TaskCourse(old, term: term.id), at: now)
    #expect(next?.course.identity == "lesson-81" && next?.day == now)
    let snapshot = WidgetSnapshot(agenda: agenda, exams: [], expired: false, now: now)
    #expect(snapshot.entries.count == 4)
    #expect(
        ReminderPlan.build(now: now, agenda: agenda, exams: [], tasks: [], preferences: Reminders(classes: true)).count == 4
    )
    let plan = CalendarPlan(book: book, connection: calendar, now: now)
    #expect(plan.desired.count == 4 && plan.obsolete.count == 2)
}

@Test func unrelatedCoursesUnconfirmedNamesAndSeparateTimesAreNeverSuppressed() throws {
    var book = try pendingBook()
    book.current.term.courses = [officialCourse(82)]
    #expect(book.current.agenda.meetings.count == 6)
    book.current.term.courses = [officialCourse()]
    book.current.term.courses[0].startMinute = 821
    #expect(book.current.agenda.meetings.count == 6)
    book.current.term.courses = [officialCourse()]
    book.current.additions[0].waitingSource?.lessonID = nil
    #expect(book.current.agenda.meetings.count == 4)
    book.current.term.courses.append(officialCourse(82))
    #expect(book.current.agenda.meetings.count == 9)
    book.current.term.courses = [officialCourse()]
    book.current.additions[0].waitingSource?.code = ""
    #expect(book.current.agenda.meetings.count == 6)
    book.current.additions[0].waitingSource = nil
    #expect(book.current.agenda.meetings.count == 6)
}

@Test func adoptionRechecksPublicationAndMovesEvenRecentlyDeletedTaskReferences() throws {
    var book = try pendingBook()
    let old = try #require(book.current.additions.first)
    let official = officialCourse()
    let id = book.selectedID
    book.current.term.courses = [official]
    book.current.notes[old.identity] = "本机备注"
    book.current.notes[official.identity] = "原正式备注"
    book.current.colors[old.identity] = 0x3344CC
    book.assignments = ["在用", "已删"].map { Assignment(title: $0, due: monday, course: TaskCourse(old, term: id)) }
    book.removeTask(book.assignments[1].id, now: monday)
    let wrongTerm = book.adoptPublished(old, term: id + 1, expected: [official])
    #expect(!wrongTerm)
    let stale = book.adoptPublished(old, term: id, expected: [officialCourse()])
    #expect(!stale)
    let missing = book.adoptPublished(old, term: id, expected: [])
    #expect(!missing)
    #expect(book.current.additions == [old])
    let merged = book.adoptPublished(old, term: id, expected: [official])
    #expect(merged)
    #expect(book.current.additions.isEmpty && book.current.term.courses == [official])
    #expect(book.current.notes == [official.identity: "原正式备注\n本机备注"])
    #expect(book.current.colors == [official.identity: 0x3344CC])
    let linked = TaskCourse(official, term: id)
    #expect(book.assignments.first?.course == linked)
    #expect(book.removedTasks?.first?.task.course == linked)
    let repeated = book.adoptPublished(old, term: id, expected: [official])
    #expect(!repeated)
}

@Test func semesterQueryNarrowsIndividualRecordsBeforeApplyingChangesFilter() {
    let courses: [JSON] = [
        [
            "name": "创新实践", "teachers": ["张老师"],
            "meetings": [
                ["date": "2026-09-07", "room": "301", "start": "08:20"],
                ["date": "2026-09-14", "room": "202", "original_date": "2026-09-15"],
            ],
        ]
    ]
    func search(_ value: String, _ changes: Bool = false) -> [JSON] {
        MobileCourseResult.filter(courses, query: value, changesOnly: changes).flatMap(\.records)
    }
    #expect(search("张老师").count == 2 && search("实践", true).count == 1)
    #expect(search("301").count == 1 && search("301", true).isEmpty)
    #expect(search("09-15").first?["date"].text == "2026-09-14")
    #expect(search("08:20").count == 1)
}
