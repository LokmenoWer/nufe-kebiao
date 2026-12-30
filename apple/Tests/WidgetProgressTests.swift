import Foundation
import SwiftUI
import Testing
@testable import KebiaoCore

private func moment(_ minutes: Int) -> Date { Campus.at(minutes, on: monday) }

private func exam(_ name: String, _ start: Int, _ end: Int, manual: Bool = true) -> Exam {
    Exam(
        id: name, name: name, start: moment(start), end: moment(end), room: "德正楼 Z3-101",
        seat: "私人座位", custom: manual)
}

private func lesson(_ name: String, _ units: ClosedRange<Int>, _ time: Range<Int>?, day: Int = 1) -> Course {
    Course(
        name: name, room: "博文楼 JA209", weekday: day, weeks: [1], startUnit: units.lowerBound, endUnit: units.upperBound,
        startMinute: time?.lowerBound, endMinute: time?.upperBound)
}

private func sample(_ rows: [Course] = [], exams: [Exam] = [], at now: Date = monday) -> WidgetSnapshot {
    let term = Term(semester: Semester(id: 1, name: "测试"), firstMonday: monday, weeks: 16, courses: rows, updated: monday)
    return WidgetSnapshot(agenda: Agenda(term), exams: exams, expired: false, now: now)
}

@Test func examExpiresEvenWhenSameDayHasMoreClasses() throws {
    let classes = [lesson("晚课", 11...12, 1110..<1200)]
    for manual in [true, false] {
        let exams = [exam("早考", 540, 660, manual: manual), exam("午考", 840, 930)]
        let data = sample(classes, exams: exams)
        let beforeEnd = moment(660).addingTimeInterval(-1)
        #expect(WidgetWeek(data, now: beforeEnd).exams.map(\.name) == ["早考", "午考"])
        #expect(WidgetWeek(data, now: beforeEnd).grid.columns[0].filter(\.exam).count == 2)
        for now in [moment(660), moment(680), moment(840)] {
            #expect(WidgetWeek(data, now: now).exams.map(\.name) == ["午考"])
            #expect(WidgetWeek(data, now: now).grid.columns[0].filter(\.exam).map { $0.items[0].name } == ["午考"])
            #expect(WidgetDay(data, from: now)?.items.map(\.name) == ["午考", "晚课"])
        }
        #expect(WidgetWeek(data, now: moment(930), selection: monday).exams.isEmpty)
        #expect(WidgetDay(data, from: moment(930))?.items.map(\.name) == ["晚课"])
        #expect(sample(classes, exams: exams, at: moment(930)).entries.allSatisfy { !$0.exam })
        let saved = try JSONEncoder().encode(data)
        let decoded = try JSONDecoder().decode(WidgetSnapshot.self, from: saved)
        #expect(WidgetWeek(decoded, now: moment(1080), selection: monday).exams.isEmpty)
        #expect(WidgetWeek(decoded, now: Campus.adding(1, to: monday), selection: monday).exams.isEmpty)
    }
}

@Test func completedChangesNoLongerRaiseOrangeWarning() {
    var data = sample([lesson("调课", 1...2, 500..<585), lesson("下午", 6...7, 810..<895)])
    data.entries[0].change = .moved
    #expect(WidgetWeek(data, now: moment(584)).hasChanges)
    #expect(!WidgetWeek(data, now: moment(585)).hasChanges)
    #expect(WidgetWeek(data, now: moment(585)).grid.columns[0].count == 2)
}

@Test func completedLessonStylesAndProgressUseEndNotStart() throws {
    var data = sample(
        [
            lesson("高数", 1...2, 500..<585), lesson("英语", 3...4, 585..<680), lesson("体育", 6...7, 810..<895),
            lesson("已停课", 8...9, 910..<995),
        ], exams: [exam("考试", 540, 590)])
    data.entries[data.entries.count - 1].change = .cancelled
    let now = moment(585)
    let first = try #require(data.entries.first)
    #expect(first.phase(at: now.addingTimeInterval(-1)) == .active)
    #expect(first.phase(at: now) == .finished)
    #expect(first.muted(at: now, finished: .gray))
    #expect(!first.muted(at: now, finished: .original))
    #expect(first.spoken(at: now).hasSuffix("已下课"))
    for option in FinishedLessons.allCases {
        let week = WidgetWeek(data, now: now, finished: option)
        let day = try #require(WidgetDay(data, from: now, finished: option))
        #expect(week.progress.total == 3 && week.progress.completed == 1)
        #expect(week.progress.active?.name == "英语")
        #expect(week.progress.next?.name == "体育")
        #expect(week.live?.name == "考试")
        #expect(week.grid.columns[0].filter { !$0.exam }.count == (option == .hidden ? 3 : 4))
        #expect(week.grid.columns[0].filter(\.exam).map { $0.items[0].name } == ["考试"])
        #expect(day.items.contains(first) == (option != .hidden))
        #expect(day.focus(at: now)?.name == "考试")
        #expect(day.remaining(at: now).map(\.name) == ["考试", "英语", "体育"])
        #expect(WidgetWeek(data, now: moment(995), finished: option).exams.isEmpty)
        #expect(WidgetWeek(data, now: moment(995), finished: option).progress.completed == 3)
    }
    #expect(WidgetWeek(data, now: moment(995), finished: .hidden).empty == "本周的课都上完了")
}

@Test func unknownClocksOnlyFinishAtMidnight() throws {
    let data = sample([lesson("只知节次", 1...3, nil), lesson("明天", 1...2, 500..<585, day: 2)])
    let first = try #require(data.entries.first)
    let tomorrow = Campus.adding(1, to: monday)
    #expect(first.phase(at: tomorrow.addingTimeInterval(-1)) == .upcoming)
    #expect(!first.active(at: moment(500)))
    #expect(WidgetWeek(data, now: moment(1439), finished: .hidden).grid.columns[0].count == 1)
    #expect(first.muted(at: tomorrow, finished: .gray))
    #expect(WidgetWeek(data, now: tomorrow, finished: .hidden).grid.columns[0].isEmpty)
    #expect(WidgetDay(data, from: tomorrow)?.focus(at: tomorrow)?.name == "明天")
}

@Test func examHandsOverBetweenAdjacentAppointmentsAndEndsWithoutFallback() throws {
    let first = exam("手动", 540, 660)
    let second = exam("导入", 660, 780, manual: false)
    let data = sample(exams: [first, second])
    let waiting = WidgetExamPlan(data, now: moment(510))
    #expect(waiting.interval == moment(510)...moment(540))
    #expect(waiting.overlap == nil && waiting.label == "距开考")
    let live = WidgetExamPlan(data, now: moment(540))
    #expect(live.interval == moment(540)...moment(660))
    #expect(live.active && live.label == "距交卷")
    #expect(first.shows(on: monday, at: moment(659)))
    #expect(!first.shows(on: monday, at: moment(660)))
    #expect(second.shows(on: monday, at: moment(660)))
    #expect(WidgetExamPlan(data, now: moment(660)).exams.map(\.name) == ["导入"])
    #expect(WidgetExamPlan(data, now: moment(660)).interval == moment(660)...moment(780))
    let after = WidgetExamPlan(data, now: moment(780))
    #expect(after.exams.isEmpty && after.interval == nil && !after.active)
    #expect(WidgetDay(data, from: moment(780)) == nil)
    #expect(WidgetDay(data, from: monday)?.visible(at: moment(780), limit: 4).isEmpty == true)
    #expect(data.next(moment(780)) == nil)
    #expect(WidgetWeek(data, now: moment(780)).exams.isEmpty)
}

@Test func examOverMidnightStaysVisibleOnlyUntilEnd() {
    let eve = exam("跨日", 1410, 1485)
    let data = sample(exams: [eve])
    let next = moment(1440)
    #expect(WidgetDay(data, from: moment(1400), mode: .tomorrow) == nil)
    #expect(WidgetDay(data, from: next)?.date == next)
    #expect(WidgetDay(data, from: next)?.focus(at: next)?.name == eve.name)
    #expect(WidgetExamPlan(data, now: next).interval == next...moment(1485))
    #expect(WidgetExamPlan(data, now: next).focus?.examTime == "23:30–次日 00:45")
    #expect(eve.shows(on: next, at: next))
    #expect(!eve.shows(on: next, at: moment(1485)))
    #expect(WidgetWeek(data, now: moment(1485)).exams.isEmpty)
}

@Test func examOverlapsIgnoreCancellationsUnknownTimesAndFinishedRows() {
    var data = sample(
        [
            lesson("停课", 1...2, 540..<660), lesson("英语", 1...2, 500..<585), lesson("未定", 3...4, nil),
            lesson("紧接", 5...6, 660..<745),
        ], exams: [exam("笔试", 540, 660)])
    if let i = data.entries.firstIndex(where: { $0.name == "停课" }) { data.entries[i].change = .cancelled }
    let plan = WidgetExamPlan(data, now: moment(550))
    #expect(plan.overlap?.name == "英语")
    #expect(WidgetExamPlan(data, now: moment(585)).overlap == nil)
    #expect(WidgetExamPlan(data, now: moment(585)).lessons.map(\.name) == ["未定", "紧接"])
    let conflict = sample(exams: [exam("笔试", 540, 660), exam("口试", 555, 585)])
    #expect(WidgetExamPlan(conflict, now: moment(540)).overlap?.name == "口试")
    #expect(WidgetExamPlan(conflict, now: moment(555)).focus?.name == "口试")
    #expect(WidgetExamPlan(conflict, now: moment(585)).focus?.name == "笔试")
}

@Test func widgetTimelineRetainsExamBoundariesOnBusyDay() {
    let courses = (1...12).map { n in lesson("课 \(n)", n...n, (n * 40)..<(n * 40 + 30)) }
    let data = sample(courses, exams: [exam("晚考", 1080, 1200)])
    for examsOnly in [true, false] {
        let times = data.timeline(from: monday, examsOnly: examsOnly)
        #expect(times == Set(times).sorted())
        #expect(times.contains(moment(1080)) && times.contains(moment(1200)))
        #expect(data.timeline(from: moment(1200), examsOnly: examsOnly).contains(moment(1440)))
    }
}

@Test func examSeatIsOptInAndNeverIncludedInLessonOrLockScreenText() throws {
    var book = Sample.notebook(now: monday)
    book.exams = [exam("税法", 540, 660)]
    func snapshot() -> WidgetSnapshot { book.widgetSnapshot(expired: false, now: monday) }
    let original = try JSONEncoder().encode(snapshot())
    #expect(!String(decoding: original, as: UTF8.self).contains("私人座位"))
    #expect(try JSONDecoder().decode(WidgetSnapshot.self, from: original).entries.allSatisfy { $0.seat == nil })
    book.preferences.widgetExamSeats = true
    let data = snapshot()
    let item = try #require(WidgetExamPlan(data, now: monday).focus)
    #expect(item.seat == "私人座位" && item.examRoom(short: true).contains("私人座位"))
    #expect(!item.spoken.contains("私人座位") && !WidgetGlance(item, now: monday).title.contains("私人座位"))
    #expect(data.entries.filter { !$0.exam }.allSatisfy { $0.seat == nil })
    #expect(data.entries.allSatisfy { $0.teacher == nil })
    #expect(!item.link.absoluteString.contains("seat"))
    book.preferences.widget = false
    #expect(snapshot().entries.allSatisfy { $0.seat == nil })
    #expect(!book.widgetSnapshot(expired: false, now: moment(660)).entries.contains { $0.exam })
    #expect(book.exams.first?.seat == "私人座位")
}

@Test func largeExamBoardBalancesOtherExamsWithSameDayLessons() throws {
    let data = sample(
        [
            lesson("过早", 1...2, 400..<510), lesson("同一时间", 3...4, 605..<685), lesson("晚课", 9...10, 970..<1055),
        ], exams: [exam("第一场", 540, 660), exam("第二场", 1560, 1620)])
    let board = WidgetExamPlan(data, now: monday)
    let large = board.sections(height: 200)
    #expect(large.map(\.title) == ["后续考试", "考试当天的课"])
    #expect(large[0].rows.map(\.name) == ["第二场"])
    #expect(large[1].rows.map(\.name) == ["同一时间", "过早"])
    #expect(large[1].total == 3)
    #expect(board.sections(height: 120).map(\.title) == ["后续考试"])
    #expect(board.sections(height: 40).isEmpty)
    let next = WidgetExamPlan(data, now: moment(660))
    #expect(next.label == "明天开考" && next.interval == nil)
    #expect(next.sections(height: 200).isEmpty)
}

@Test func cancelledInvalidAndLateExamDataDoNotReappear() throws {
    let ended = exam("已考", 540, 660)
    let malformed = exam("无效", 540, 500)
    let data = sample(exams: [ended, malformed], at: moment(660))
    #expect(data.entries.isEmpty)
    var old = sample(exams: [ended])
    old.entries[0].end = old.entries[0].start
    #expect(WidgetExamPlan(old, now: monday).focus == nil)
    #expect(WidgetWeek(old, now: monday).exams.isEmpty)
    #expect(WidgetDay(old, from: monday) == nil)
}

@Test func simultaneousExamsPickEarliestHandInAcrossSurfaces() throws {
    let first = exam("上午笔试", 520, 660)
    let second = exam("口试", 560, 600, manual: false)
    let rows = [lesson("正在上课", 1...4, 500..<685)]
    var book = Sample.notebook(now: monday)
    book.exams = [first, second]
    let data = sample(rows, exams: book.exams)
    for (t, expected) in [(520, first), (560, second), (599, second), (600, first)] {
        let now = moment(t)
        #expect(book.exams.pending(at: now).first == expected)
        #expect(QuickLookups.nextExam.describe(book, at: now).contains(expected.name))
        #expect(data.next(now)?.name == expected.name)
        #expect(WidgetDay(data, from: now)?.focus(at: now)?.name == expected.name)
        #expect(WidgetDay(data, from: now)?.remaining(at: now).first?.name == expected.name)
        #expect(WidgetWeek(data, now: now).exams.first?.name == expected.name)
        #expect(WidgetWeek(data, now: now).live?.name == expected.name)
        #expect(WidgetExamPlan(data, now: now).focus?.name == expected.name)
    }
    #expect(book.exams.pending(at: moment(660)).isEmpty)
    #expect(data.next(moment(660))?.name == "正在上课")
    #expect(!QuickLookups.nextExam.describe(book, at: moment(660)).contains(first.name))
}

@Test func completedPaletteIsNeutralOpaqueAndReadable() {
    for scheme in [ColorScheme.light, .dark] {
        let palette = CompletedPalette(scheme)
        var env = EnvironmentValues()
        env.colorScheme = scheme
        for component in [palette.accent, palette.background, palette.text] {
            let resolved = component.resolve(in: env)
            #expect(resolved.opacity == 1)
            #expect(abs(resolved.red - resolved.green) < 0.001)
            #expect(abs(resolved.green - resolved.blue) < 0.001)
        }
        let background = palette.background.resolve(in: env).linearRed
        let text = palette.text.resolve(in: env).linearRed
        let ratio = (max(background, text) + 0.05) / (min(background, text) + 0.05)
        #expect(ratio >= 4.5)
    }
}

@Test func crossWeekExamFollowsMidnightIntoNewWeek() throws {
    let sunday = Campus.adding(6, to: monday)
    let nextMonday = Campus.adding(1, to: sunday)
    let overnight = Exam(
        id: "night", name: "跨周考试", start: Campus.at(1420, on: sunday), end: Campus.at(20, on: nextMonday), custom: true)
    let data = sample(exams: [overnight])
    let before = nextMonday.addingTimeInterval(-1)
    #expect(WidgetWeek(data, now: before).monday == monday)
    let newWeek = WidgetWeek(data, now: nextMonday)
    #expect(newWeek.monday == nextMonday && newWeek.live?.name == overnight.name)
    #expect(WidgetDay(data, from: nextMonday)?.date == nextMonday)
    #expect(WidgetWeek(data, now: overnight.end).exams.isEmpty)
    #expect(WidgetDay(data, from: overnight.end) == nil)
    #expect(data.timeline(from: before, examsOnly: true).contains(overnight.end))
}

@Test func fixedDayKeepsOnlyFinishedLessonsUntilMidnight() throws {
    let data = sample(
        [
            lesson("第一门", 1...1, 460..<505), lesson("第二门", 4...4, 620..<665), lesson("第三门", 7...8, 830..<910),
            lesson("明天上", 2...3, 540..<620, day: 2),
        ], exams: [exam("已交卷", 690, 800)])
    let end = moment(910)
    #expect(WidgetDay(data, from: end)?.date == moment(1440))
    let pinned = try #require(WidgetDay(data, from: end, mode: .today))
    #expect(pinned.date == monday && pinned.items.map(\.name) == ["第一门", "第二门", "第三门"])
    #expect(pinned.visible(at: end, limit: 2).map(\.name) == ["第二门", "第三门"])
    #expect(pinned.focus(at: end) == nil)
    #expect(pinned.items.allSatisfy { $0.muted(at: end, finished: .gray) })
    #expect(WidgetDay(data, from: end, mode: .today, finished: .hidden) == nil)
    #expect(WidgetDay(data, from: moment(1440), mode: .today)?.items.map(\.name) == ["明天上"])
    #expect(data.emptyText(at: moment(1450 + 1440), mode: .today) == "今天没课")
}

@Test func widgetPlacementAndLocalChoicesDoNotLeakAcrossTerms() throws {
    var data = sample([lesson("本周", 1...2, 500..<585)])
    let now = moment(601)
    let first = WidgetWeek(data, now: now, weekStart: .current)
    let second = WidgetWeek(data, now: now, weekStart: .following, weekends: true)
    #expect(first.number == 1 && first.grid.days.count == 5)
    #expect(second.number == 2 && second.grid.days.count == 7)
    #expect(first.progress.completed == 1 && second.progress.completed == 0)
    #expect(Set(WidgetWeekStart.allCases.map(\.fileName)).count == WidgetWeekStart.allCases.count)
    let page = WeekPage(monday: second.monday, chosenOn: now, firstMonday: monday, semesterID: 1)
    #expect(page.selected(at: now, in: data) == second.monday)
    #expect(page.selected(at: Campus.adding(1, to: now), in: data) == nil)
    data.semesterID = 2
    #expect(page.selected(at: now, in: data) == nil)
    for item in WidgetPanel.allCases { #expect(WidgetPanel(link: item.settingsLink) == item) }
    #expect(WidgetPanel(link: URL(string: "https://widgets?panel=tasks")!) == nil)
}

@Test func widgetStylesCanFollowAppOrRemainIndependentWithoutGrantingVisibility() throws {
    var book = Sample.notebook(now: monday)
    let user = WidgetDisplay(
        scale: .duration, day: .today, list: true, finished: .original, week: .following, weekends: true)
    let standalone = WidgetDisplay(scale: .periods, day: .tomorrow, list: false, finished: .hidden)
    let before = book.widgetSnapshot(expired: false, now: monday)
    #expect(standalone.resolved(in: before, independent: false) == standalone)
    book.preferences.widgetDisplay = user
    let saved = book.widgetSnapshot(expired: false, now: monday)
    let data = try JSONDecoder().decode(WidgetSnapshot.self, from: JSONEncoder().encode(saved))
    #expect(standalone.resolved(in: data, independent: false) == user)
    #expect(standalone.resolved(in: data, independent: true) == standalone)
    #expect(data.tasks == nil && data.entries.allSatisfy { $0.teacher == nil && $0.seat == nil })
    #expect(try JSONDecoder().decode(Notebook.self, from: JSONEncoder().encode(book)).preferences.widgetDisplay == user)
}
