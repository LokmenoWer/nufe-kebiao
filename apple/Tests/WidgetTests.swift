import Foundation
import Testing
@testable import KebiaoCore

private func slot(
    _ day: Int, _ units: ClosedRange<Int>, _ time: Range<Int>? = nil, name: String = "示例", room: String = "德业楼Z4-118"
) -> Course {
    Course(
        name: name, room: room, weekday: day, weeks: [1],
        startUnit: units.lowerBound, endUnit: units.upperBound, startMinute: time?.lowerBound, endMinute: time?.upperBound)
}

private func snapshot(_ courses: [Course], exams: [Exam] = []) -> WidgetSnapshot {
    let term = Term(
        semester: Semester(id: 1, name: "测试"), firstMonday: monday, weeks: 17, courses: courses, updated: monday)
    return WidgetSnapshot(agenda: Agenda(term), exams: exams, expired: false, now: monday)
}

private func render(_ grid: WidgetGrid, width: CGFloat = 350, height: CGFloat = 330, compact: Bool = false)
    -> WidgetBoardLayout
{
    WidgetBoardLayout(grid: grid, now: monday, width: width, height: height, compact: compact)
}

@Test func widgetPlacesAllClassesOnOneAxis() throws {
    let data = snapshot([
        slot(1, 1...2, 500..<585), slot(1, 3...5, 600..<735), slot(2, 3...4, 600..<685),
        slot(3, 6...7, 810..<895), slot(4, 11...12, 1110..<1200),
    ])
    let grid = WidgetWeek(data, now: monday).grid
    #expect(grid.days.count == 5)
    #expect(grid.columns[4].isEmpty)
    #expect(grid.columns[0][1].top == grid.columns[1][0].top)
    #expect(grid.columns[0][1].bottom == grid.columns[2][0].top)
    #expect(grid.columns[1][0].bottom == 5)
    #expect(grid.columns[3].first?.top == 11)
    let cells = render(grid).columns
    #expect(cells[0][1].y == cells[1][0].y)
    #expect(cells[0][1].height > 1.4 * cells[1][0].height)
    #expect(cells[2][0].y > cells[0][1].y + cells[0][1].height)
    #expect(cells[3][0].y - cells[2][0].y - cells[2][0].height <= 9)
    #expect(grid.bands.map(\.label) == ["1–2", "3–4", "5", "6–7", "8–10", "11–12"])
    #expect(grid.bands.first?.startClock == "08:20")
    #expect(grid.bands.first?.endClock == "09:45")
    #expect(grid.bands[4].empty)
}

@Test func sevenColumnsAndEveningClassesDoNotGetTruncated() {
    let term = SampleTerm.make(now: monday)
    let data = WidgetSnapshot(agenda: Agenda(term), exams: [], expired: false, now: monday)
    let grid = WidgetWeek(data, now: monday).grid
    #expect(grid.days.count == 7)
    #expect(grid.columns.map(\.count) == [3, 3, 3, 3, 2, 4, 2])
    #expect(grid.columns[5].last?.top == 11)
    #expect(grid.columns[5].last?.bottom == 13)
    #expect(grid.columns[2][1].bottom == grid.columns[2][2].top)
    #expect(grid.columns.flatMap { $0 }.flatMap(\.items).count == 20)
    let cells = render(grid).columns
    #expect(cells[1][0].y == cells[0][1].y)
    #expect(cells[5][3].y == cells[1][2].y)
    #expect(cells[2][1].y == cells[5][1].y)
    let next = WidgetWeek(data, now: monday, selection: Campus.adding(7, to: monday))
    #expect(next.grid.days.count == 5)
}

@Test func denseWidgetDoesNotUseDailyPrefixLimits() {
    let courses = (1...13).map { slot(6, $0...$0) }
    let grid = WidgetWeek(snapshot(courses), now: monday).grid
    #expect(grid.columns[5].count == 13)
    #expect(grid.columns[5].last?.bottom == 14)
    #expect(grid.bands.count == 13)
    let cells = render(grid).columns[5]
    #expect(cells.allSatisfy { $0.y >= 0 && $0.y + $0.height <= 307 })
    #expect(Set(cells.map(\.y)).count == 13)
}

@Test func widgetHandlesLegacyUntimedAndMixedLessons() throws {
    let data = snapshot([
        slot(2, 6...8, name: "未定时"), slot(3, 1...2, 500..<585, name: "另一门"),
        slot(3, 0...0, 815..<900, name: "按时间"),
    ])
    let week = WidgetWeek(data, now: monday)
    #expect(week.grid.columns[1].first?.top == 6)
    #expect(week.grid.columns[1].first?.bottom == 9)
    #expect(data.next(monday)?.name == "另一门")
    #expect(week.reminders.map(\.name) == ["按时间"])
    #expect(WidgetDay(data, from: monday)?.focus(at: monday)?.hasTime == false)
    #expect(WidgetDay(data, from: monday)?.date == Campus.adding(1, to: monday))
    #expect(data.entries.first?.spoken.contains("00:00") == false)
    #expect(data.entries[0].roomCode == "Z4-118")
    var legacy = data
    legacy.entries[1].periods = nil
    legacy.lastDay = nil
    let json = try JSONEncoder().encode(legacy)
    let decoded = try JSONDecoder().decode(WidgetSnapshot.self, from: json)
    #expect(decoded.entries[1].unitRange == 1...2)
    #expect(WidgetWeek(decoded, now: monday).grid.columns[2].first?.top == 1)
    #expect(WidgetWeek(decoded, now: monday).following == nil)
}

@Test func timeGridKeepsMinutePrecisionAndAdjacentClasses() throws {
    let data = snapshot([
        slot(1, 0...0, 515..<565), slot(1, 0...0, 565..<630), slot(2, 1...2, 515..<630),
        slot(3, 0...0, 900..<970),
    ])
    let grid = WidgetWeek(data, now: monday).grid
    #expect(grid.byTime)
    #expect(grid.bands.first?.label == "08:35")
    #expect(grid.columns[0].count == 2)
    #expect(grid.columns[0][1].top == 565)
    #expect(grid.columns[0][0].top == grid.columns[1][0].top)
    let layout = render(grid)
    let edges = layout.labels.map(\.y)
    #expect(layout.labels.map(\.id) == [515, 565, 900])
    #expect(edges.first == 0)
    #expect(layout.labels.last?.gap == 6)
    #expect(edges.sorted() == edges)
    #expect(Set(edges).count == edges.count)
}

@Test func widgetCollisionsAndExamsDoNotOverwriteLessons() throws {
    let exam = Exam(id: "e", name: "考试", start: Campus.at(540, on: monday), end: Campus.at(660, on: monday))
    let data = snapshot(
        [
            slot(1, 1...2, 500..<585), slot(1, 2...4, 545..<685), slot(1, 4...5, 645..<735),
            slot(1, 6...7, 810..<895),
        ], exams: [exam])
    let week = WidgetWeek(data, now: monday)
    #expect(week.grid.columns[0].count == 3)
    let collision = try #require(week.grid.columns[0].first)
    #expect(collision.items.count == 3)
    #expect(collision.top == 500 && collision.bottom == 735)
    let paper = try #require(week.grid.columns[0].first { $0.exam })
    #expect(paper.top == 540 && paper.bottom == 660)
    #expect(collision.lanes == 2 && paper.lanes == 2 && collision.lane != paper.lane)
    #expect(week.grid.columns[0].last?.lanes == 1)
    #expect(week.reminders.isEmpty && paper.items.first?.link.host == "exams")
    #expect(collision.items.first?.link.host == "day")
    let only = WidgetWeek(snapshot([], exams: [exam]), now: monday)
    #expect(only.grid.bands.count == 1 && only.grid.columns[0].first?.exam == true)
}

@Test func widgetWeekFollowsChangesResetsAtMidnightAndLimitsPaging() {
    let sample = SampleTerm.make(now: monday)
    let data = WidgetSnapshot(agenda: Agenda(sample), exams: [], expired: false, now: monday)
    let sunday = Campus.adding(6, to: monday)
    let lastMinute = Campus.at(994, on: sunday)
    let finished = Campus.at(995, on: sunday)
    #expect(WidgetWeek(data, now: lastMinute).number == 8)
    #expect(WidgetWeek(data, now: finished).number == 9)
    let page = WeekPage(monday: monday, chosenOn: finished, firstMonday: sample.firstMonday)
    let manual = WidgetWeek(data, now: finished, selection: page.selected(at: finished, in: data))
    #expect(manual.number == 8 && manual.previous == nil)
    #expect(manual.following == Campus.adding(7, to: monday))
    #expect(page.selected(at: Campus.adding(1, to: sunday), in: data) == nil)
    #expect(page.selected(at: finished, in: snapshot([])) == nil)
    #expect(WidgetWeek(data, now: finished, selection: Campus.adding(365, to: monday)).number == 18)
    #expect(WidgetWeek(data, now: finished, selection: Campus.adding(-90, to: monday)).number == 8)
    let empty = WidgetWeek(snapshot([]), now: monday)
    #expect(empty.grid.bands.isEmpty && empty.reminders.isEmpty)
}

@Test func dayWidgetNeverStitchesDifferentDatesIntoOneDay() throws {
    let data = snapshot([
        slot(1, 1...2, 500..<585), slot(1, 3...5, 600..<735), slot(1, 6...7, 810..<895),
        slot(1, 8...9, 910..<995), slot(1, 11...12, 1110..<1200), slot(2, 3...4, 600..<685),
    ])
    let now = Campus.at(910, on: monday)
    let day = try #require(WidgetDay(data, from: now))
    let visible = day.visible(at: now, limit: 3)
    #expect(day.items.count == 5 && visible.count == 3)
    #expect(visible.allSatisfy { $0.currentDate == monday })
    #expect(visible.contains { $0.active(at: now) })
    #expect(visible.last?.unitRange == 11...12)
    let tomorrow = try #require(WidgetDay(data, from: Campus.at(1200, on: monday)))
    #expect(tomorrow.date == Campus.adding(1, to: monday))
    #expect(tomorrow.items.count == 1)
    #expect(WidgetDay(data, from: Campus.adding(2, to: monday)) == nil)
}

@Test func widgetUsesOnlyUnambiguousPeriodInformation() {
    let inferred = snapshot([slot(1, 3...4, 600..<685), slot(2, 0...0, 600..<685)])
    let week = WidgetWeek(inferred, now: monday)
    #expect(!week.grid.byTime)
    #expect(week.grid.columns[1][0].top == 3)
    #expect(week.grid.columns[1][0].bottom == 5)
    let mixed = snapshot([slot(1, 3...4, 600..<685), slot(2, 4...5, 600..<685), slot(3, 0...0, 600..<685)])
    #expect(WidgetWeek(mixed, now: monday).grid.byTime)
    let split = snapshot([slot(2, 3...4, 600..<640), slot(2, 3...4, 645..<685)])
    let precise = WidgetWeek(split, now: monday)
    #expect(precise.grid.byTime && precise.grid.columns[1].count == 2)
    let incomplete = snapshot([slot(2, 1...2), slot(2, 3...4, 600..<685)])
    #expect(!WidgetWeek(incomplete, now: monday, scale: .duration).grid.byTime)
}

@Test func teachersAreOptInAndPrivateChangeDescriptionsStayInApp() throws {
    var first = slot(1, 1...2, 500..<585, name: "数学", room: "德正楼 Z3-201")
    first.teachers = "原教师"
    first.remark = "内部备注"
    let cancelled = slot(1, 3...4, 600..<685, name: "语文")
    let old = Term(
        semester: Semester(id: 8, name: "学期"), firstMonday: monday, weeks: 17,
        courses: [first, cancelled], updated: monday)
    var current = old
    first.room = "德业楼 Z4-113"
    first.teachers = "调整后教师"
    first.remark = "内部教学说明"
    current.courses = [first, slot(1, 6...7, 810..<895, name: "地理")]
    var book = Notebook(ImportedTerm(term: old, student: Student(), semesters: []), connection: .file)
    _ = try book.current.replace(current, now: monday)
    let data = book.widgetSnapshot(expired: false, now: monday)
    let moved = try #require(data.entries.first { $0.name == first.name })
    #expect(moved.change == .moved && moved.former == "原 Z3-201")
    #expect(data.entries.last?.change == .added)
    let stop = try #require(data.entries.first { $0.name == cancelled.name })
    #expect(stop.cancelled && stop.unitRange == 3...4 && stop.link.host == "changes")
    let now = Campus.at(620, on: monday)
    #expect(!stop.active(at: now))
    #expect(WidgetDay(data, from: now)?.focus(at: now)?.name == "地理")
    #expect(WidgetDay(data, from: now)?.remaining(at: now).count == 1)
    #expect(data.next(now)?.name == "地理")
    #expect(WidgetWeek(data, now: now).hasChanges)
    #expect(WidgetWeek(data, now: Campus.at(700, on: monday)).grid.columns[0].count == 2)
    let raw = String(decoding: try JSONEncoder().encode(data), as: UTF8.self)
    #expect(!raw.contains("教师") && !raw.contains("内部"))
    book.preferences.widgetTeachers = true
    let allowed = book.widgetSnapshot(expired: false, now: monday)
    #expect(allowed.entries.first?.teacher == "调整后教师")
    #expect(allowed.entries.first?.spoken.contains("调整后教师") == true)
    let json = String(decoding: try JSONEncoder().encode(allowed), as: UTF8.self)
    #expect(!json.contains("原教师") && !json.contains("内部"))
    book.preferences.widget = false
    #expect(book.widgetSnapshot(expired: false, now: monday).entries.allSatisfy { $0.teacher == nil })
    book.current.changes = []
    let read = book.widgetSnapshot(expired: false, now: monday)
    #expect(read.entries.count == 2 && !WidgetWeek(read, now: now).hasChanges)
}

@Test func legacyNotebookAndSubscriptionCancellationsDoNotInventTimes() throws {
    let data = try JSONEncoder().encode(Preferences())
    let legacy = try JSONDecoder().decode(Preferences.self, from: data)
    #expect(!legacy.widgetTeachers)
    let raw = ScheduleChange(day: monday, name: "实验课", before: "原教室 · 私人备注", after: "")
    let term = Term(semester: Semester(id: 7, name: "学期"), firstMonday: monday, weeks: 17, courses: [], updated: monday)
    let snapshot = WidgetSnapshot(agenda: Agenda(term), exams: [], expired: false, now: monday, changes: [raw])
    let item = try #require(snapshot.entries.first)
    #expect(item.cancelled && !item.hasTime)
    #expect(!item.spoken.contains("00:00") && !item.spoken.contains("私人"))
    #expect(snapshot.next(monday) == nil)
    #expect(WidgetWeek(snapshot, now: monday).reminders.first?.cancelled == true)
}

@Test func widgetDaySelectionAndStatusUseCampusTime() {
    let data = snapshot([
        slot(1, 1...2, 500..<585, name: "早课"), slot(1, 3...4, 600..<685, name: "第二节"),
        slot(3, 6...7, 810..<895, name: "周三课"),
    ])
    let today = WidgetDay(data, from: monday)
    #expect(today?.remaining(at: monday).count == 2)
    let tomorrow = WidgetDay(data, from: monday, mode: .tomorrow)
    #expect(tomorrow?.note == "明天没课" && tomorrow?.date == Campus.adding(2, to: monday))
    #expect(WidgetDay(data, from: Campus.at(700, on: monday))?.note == "今天已结束")
    #expect(WidgetDay(data, from: Campus.adding(1, to: monday))?.note == "今天没课")
    #expect(data.emptyText(at: Campus.adding(-3, to: monday)) == "距开学还有 3 天")
    #expect(data.emptyText(at: Campus.adding(130, to: monday)) == "本学期已结束")
    #expect(data.notice(at: Campus.adding(5, to: monday)) == nil)
    var sync = data
    sync.synced = true
    #expect(sync.notice(at: Campus.adding(3, to: monday)) == "3 天未更新")
    sync.expired = true
    #expect(sync.notice(at: Campus.adding(3, to: monday)) == "需重新登录")
}

@Test func tomorrowAndLockScreenDoNotConfuseDifferentDates() throws {
    let day = snapshot([slot(1, 1...2, 500..<585, name: "数学")])
    let row = try #require(day.entries.first)
    let next = WidgetGlance(row, now: monday)
    #expect(next.label == "上课" && next.time == "08:20" && next.countdown?.upperBound == row.start)
    let live = WidgetGlance(row, now: Campus.at(510, on: monday))
    #expect(live.label == "下课" && live.time == "09:45" && live.countdown?.upperBound == row.end)
    let future = WidgetGlance(row, now: Campus.adding(-1, to: monday))
    #expect(future.label == "明天" && future.countdown == nil)
    #expect(WidgetDay(day, from: monday, mode: .tomorrow) == nil)
    #expect(day.emptyText(at: monday, mode: .tomorrow) == "明天没课")
    #expect(day.emptyText(at: Campus.at(600, on: monday)) == "今天的课都上完了")
}

@Test func cancellationWithOneMissingTimeHasNoTimer() {
    for (start, end) in [(nil, 585), (500, nil), (585, 500)] as [(Int?, Int?)] {
        let change = ScheduleChange(
            day: monday, name: "英语", before: "英语课", after: "",
            original: .init(day: monday, room: "", start: start, end: end))
        let row = WidgetItem.cancellation(change, index: 1)
        let info = WidgetGlance(row, now: monday)
        #expect(!row.hasTime && row.currentDate == monday)
        #expect(info.countdown == nil && info.label == "停课" && info.time == "待定")
    }
}
