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
    let y = grid.positions
    #expect(y[1] == 0 && y[3] == 2.0 / 12 && y[6] == 5.0 / 12 && y[13] == 1)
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
    #expect(grid.positions[3] == 2.0 / 12)
    #expect(grid.positions[6] == 5.0 / 12)
    #expect(grid.positions[11] == 10.0 / 12)
    let next = WidgetWeek(data, now: monday, selection: Campus.adding(7, to: monday))
    #expect(next.grid.days.count == 5)
}

@Test func denseWidgetDoesNotUseDailyPrefixLimits() {
    let courses = (1...13).map { slot(6, $0...$0) }
    let grid = WidgetWeek(snapshot(courses), now: monday).grid
    #expect(grid.columns[5].count == 13)
    #expect(grid.columns[5].last?.bottom == 14)
    #expect(grid.bands.count == 13)
    #expect(grid.positions.values.allSatisfy { (0...1).contains($0) })
    #expect(Set(grid.positions.values).count == 14)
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
    #expect(grid.positions[515] == 0 && grid.positions[970] == 1)
    let edges = try [515, 565, 630, 900, 970].map { try #require(grid.positions[$0]) }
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
    #expect(week.grid.columns[0].count == 2)
    let collision = try #require(week.grid.columns[0].first)
    #expect(collision.items.count == 3)
    #expect(collision.top == 1 && collision.bottom == 6)
    #expect(week.reminders.count == 1 && week.reminders.first?.link.host == "exams")
    #expect(collision.items.first?.link.host == "day")
    #expect(WidgetWeek(snapshot([], exams: [exam]), now: monday).grid.bands.isEmpty)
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
