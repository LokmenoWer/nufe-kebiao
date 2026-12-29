import Foundation
import Testing
@testable import KebiaoCore

private func course(_ name: String = "课一", id: Int = 1, day: Int = 1, units: Int = 1, start: Int? = 500, end: Int? = 540)
    -> Course
{
    Course(
        name: name, room: "101", weekday: day, weeks: [1, 2], startUnit: units, endUnit: units, startMinute: start,
        endMinute: end, lessonID: id)
}
private func timetable(_ courses: [Course]) -> Term {
    Term(semester: Semester(id: 1, name: "学期"), firstMonday: monday, weeks: 17, courses: courses, updated: monday)
}

@Test func consecutiveChangesKeepSeparateUnreadHistoryAndExpireIndividually() throws {
    var a = course(), b = course("课二", id: 2, day: 2)
    var entry = TermBook(term: timetable([a, b]))
    a.room = "102"
    let first = try entry.replace(timetable([a, b]), now: monday)
    #expect(first.count == 2)
    entry.markRead(first[0].id)
    b.room = "103"
    let second = try entry.replace(timetable([a, b]), now: Campus.adding(1, to: monday))
    #expect(second.count == 2 && entry.changes.count == 3)
    #expect(entry.history(at: Campus.adding(1, to: monday)).count == 4)
    #expect(!entry.changes.contains(first[0]))
    entry.expireChanges(at: Campus.adding(7, to: monday).addingTimeInterval(60))
    #expect(entry.changes == second)
    entry.markRead()
    #expect(entry.changes.isEmpty && entry.history(at: Campus.adding(7, to: monday).addingTimeInterval(60)).count == 2)
    let stored = try JSONEncoder().encode(entry)
    #expect(try JSONDecoder().decode(TermBook.self, from: stored).recentChanges?.count == 2)
    entry.expireChanges(at: Campus.adding(9, to: monday))
    #expect(entry.recentChanges?.isEmpty == true)
}

@Test func restoringCancelledClassRemovesStaleWidgetCancellation() throws {
    let a = course(), b = course("课二", id: 2, day: 2)
    var entry = TermBook(term: timetable([a, b]))
    let removed = try entry.replace(timetable([b]), now: monday)
    #expect(removed.allSatisfy { $0.kind == "停课" })
    _ = try entry.replace(timetable([a, b]), now: monday.addingTimeInterval(20))
    #expect(!entry.changes.contains { $0.after.isEmpty })
    #expect(entry.history(at: monday).count == 4)
    let snapshot = WidgetSnapshot(agenda: entry.agenda, exams: [], expired: false, now: monday, changes: entry.changes)
    #expect(!snapshot.entries.contains { $0.cancelled })
}

@Test func minuteBoundariesPreserveAdjacentAndUnscheduledClasses() {
    let a = course(units: 0, start: 481, end: 500)
    let b = course("课二", id: 2, units: 0, start: 500, end: 510)
    let c = course("待定", id: 3, units: 4, start: nil, end: nil)
    let agenda = Agenda(timetable([a, b, c]))
    let layout = WeekLayout(agenda: agenda, selected: monday, hideWeekend: true)
    #expect(layout.byTime && layout.columns[monday]?.count == 3)
    #expect(layout.periods[0].start == "08:01" && layout.periods[1].end == "08:30")
    #expect(agenda.focus(on: monday, at: Campus.at(500, on: monday))?.course == b)
    #expect(agenda.focus(on: monday, at: Campus.at(700, on: monday))?.course == c)
    #expect(agenda.on(monday).last?.phase(at: Campus.at(700, on: monday)) == .upcoming)
    #expect(agenda.on(monday).last?.phase(at: Campus.adding(1, to: monday)) == .finished)
}

@Test func editedClockOverridesCoincidentalPeriodNumber() {
    let a = course(units: 1, start: 481, end: 505)
    let b = course("课二", id: 2, units: 1, start: 505, end: 525)
    let separate = WeekLayout(agenda: Agenda(timetable([a, b])), selected: monday, hideWeekend: false)
    #expect(separate.byTime && separate.columns[monday]?.count == 2)
    let c = course("课三", id: 3, units: 2, start: 500, end: 530)
    let together = WeekLayout(agenda: Agenda(timetable([a, c])), selected: monday, hideWeekend: false)
    #expect(together.byTime && together.columns[monday]?.first?.meetings.count == 2)
}

@Test func deletingOneLocalMeetingPreservesCourseAndTaskIdentity() throws {
    var local = course()
    local.custom = true
    var book = Sample.notebook(now: monday)
    book.current.term = timetable([])
    book.current.additions = [local]
    book.current.notes[local.identity] = "保留"
    book.current.colors[local.identity] = 0x105050
    let linked = TaskCourse(local, term: 1)
    book.assignments = [Assignment(title: "准备", due: monday, course: linked)]
    let meetings = book.current.agenda.meetings
    let first = book.removeOccurrence(meetings[0], term: 1)
    #expect(first && book.current.additions[0].weeks == [2])
    #expect(book.current.notes[local.identity] == "保留" && book.current.colors[local.identity] == 0x105050)
    #expect(book.assignments[0].course == linked)
    let again = book.removeOccurrence(meetings[0], term: 1)
    #expect(!again)
    let last = book.removeOccurrence(meetings[1], term: 1)
    #expect(last && book.current.additions.isEmpty && book.current.notes.isEmpty && book.current.colors.isEmpty)
    #expect(book.assignments[0].course == nil)
}

@Test func sharedWeekOnlyShowsOptedInExamsWithoutSeatsOrPastEntries() {
    let agenda = Agenda(timetable([course()]))
    let exam = Exam(
        id: "exam", name: "英语", start: Campus.at(520, on: monday), end: Campus.at(610, on: monday), room: "A", seat: "99")
    let hidden = SharedWeek(agenda, date: monday, showRooms: false, includeCustom: false)
    #expect(hidden.count == 1 && !hidden.includesExams)
    let photo = SharedWeek(agenda, date: monday, showRooms: false, includeCustom: false, exams: [exam], now: monday)
    #expect(photo.includesExams && photo.count == 2 && photo.days[0].lessons.last?.room == "")
    #expect(!String(describing: photo).contains("99 号座"))
    let finished = SharedWeek(agenda, date: monday, showRooms: true, includeCustom: false, exams: [exam], now: exam.end)
    #expect(!finished.includesExams && finished.count == 1)
}

@Test func liveLessonsUpdateOnlyTheSameUnambiguousOccurrence() throws {
    let meeting = try #require(Agenda(timetable([course()])).on(monday).first)
    let original = try #require(meeting.liveItem)
    let url = try #require(original.lessonURL)
    let now = Campus.at(510, on: monday)
    #expect(!url.absoluteString.contains("101"))
    #expect(!meeting.canShowLive(at: Campus.at(439, on: monday)))
    #expect(meeting.canShowLive(at: Campus.at(440, on: monday)))
    #expect(meeting.canShowLive(at: now))
    #expect(!meeting.canShowLive(at: Campus.at(540, on: monday)))
    var revised = course(end: 560)
    revised.room = "新教室"
    let agenda = Agenda(timetable([revised]))
    #expect(original.currentLesson(in: agenda, at: now)?.course.room == "新教室")
    #expect(agenda.lesson(from: url)?.end == Campus.at(560, on: monday))
    let collision = Agenda(timetable([course(), course(id: 2)]))
    #expect(original.currentLesson(in: collision, at: now) == nil)
    #expect(collision.lesson(from: url) == nil)
    let replacement = Agenda(timetable([course("新课程")]))
    #expect(replacement.lesson(from: url) == nil)
    #expect(original.currentLesson(in: replacement, at: now) == nil)
    #expect(original.currentLesson(in: agenda, at: Campus.at(560, on: monday)) == nil)
    #expect(original.currentLesson(in: Agenda(timetable([])), at: now) == nil)
}

@Test func dateAndChangeShortcutsRespectCoverageAndPrivacy() throws {
    var initial = course("课程A", id: 1, day: 2)
    initial.teachers = "私有姓名"
    initial.remark = "私有内容"
    let pending = course("未定课", id: 2, start: nil, end: nil)
    var notebook = Notebook(
        ImportedTerm(term: timetable([initial, pending]), student: Student(), semesters: []), connection: .file)
    initial.room = "新教室"
    _ = try notebook.current.replace(timetable([initial, pending]), now: monday)
    let result = QuickLookups.changes.describe(notebook, at: monday)
    #expect(result.contains("新教室") && result.contains("调课") && !result.contains("私有"))
    #expect(QuickLookups.changes.describe(notebook, at: Campus.adding(8, to: monday)).contains("没有未读"))
    #expect(QuickLookups.thisWeek.describe(notebook, at: monday).contains("共 2 次"))
    #expect(QuickLookups.tomorrow.describe(notebook, at: monday).contains("课程A"))
    #expect(QuickLookups.nextLesson.describe(notebook, at: monday).contains("未定课"))
    var term = notebook.current.term
    term.range = monday...Campus.adding(3, to: monday)
    notebook.current.term = term
    notebook.status = "error"
    let partial = QuickLookups.thisWeek.describe(notebook, at: monday)
    #expect(partial.contains("4 天") && partial.contains("刷新失败"))
    let out = QuickLookups.day(Campus.adding(4, to: monday)).describe(notebook, at: monday)
    #expect(out.contains("范围") && !out.contains("没有排课"))
}

@Test func shortcutTasksValidateAlarmsWithoutLosingNotes() throws {
    let task = try Assignment.shortcut(
        title: "  交报告 ", note: "  备注 ", due: Campus.at(20, on: monday).addingTimeInterval(15), remind: true, now: monday)
    #expect(task.title == "交报告" && task.note == "备注" && task.alarm == Campus.at(20, on: monday))
    let open = try Assignment.shortcut(title: "读书", note: nil, due: nil, remind: false, now: monday)
    #expect(open.day == nil && open.alarm == nil)
    #expect(throws: CampusError.self) { try Assignment.shortcut(title: "  ", note: nil, due: nil, remind: false) }
    #expect(throws: CampusError.self) { try Assignment.shortcut(title: "缺日期", note: nil, due: nil, remind: true) }
    #expect(throws: CampusError.self) {
        try Assignment.shortcut(title: "已经过去", note: nil, due: monday, remind: true, now: monday)
    }
}

@Test func queueShowsOverflowOnlyForUnconfirmedLocalAlarms() {
    var book = Notebook(ImportedTerm(term: timetable([]), student: Student(), semesters: []), connection: .file)
    #expect(!book.needsNotifications)
    book.assignments = (1...68).map { Assignment(title: "事项\($0)", due: Campus.at($0, on: monday), remind: true) }
    #expect(book.needsNotifications && book.allReminders(at: monday).count - ReminderPlan.capacity == 8)
    #expect(book.allReminders(at: Campus.at(8, on: monday)).count == ReminderPlan.capacity)
    book.assignments.removeAll()
    book.preferences.reminders.academics = true
    #expect(!book.needsNotifications)
    book.preferences.reminders.classes = true
    #expect(book.needsNotifications)
}
