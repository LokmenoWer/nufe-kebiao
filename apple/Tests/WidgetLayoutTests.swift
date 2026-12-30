import Foundation
import Testing
@testable import KebiaoCore

/// 对齐 scripts/widget_preview.mjs 的三类周课表。使用系统字体测量后的实际排版方案验收。
private typealias Lesson = (Int, String, String, Int, Int, String, String)

private let afternoons: [Lesson] = [
    (1, "中外古典园林史", "", 11, 13, "18:30", "20:50"),
    (2, "创新创业实践：财会视角", "德业楼Z4-102", 6, 7, "13:30", "14:55"),
    (2, "财务审计", "德业楼Z4-116", 8, 10, "15:10", "17:25"),
    (4, "经济学前沿", "德经楼Z1-113", 6, 7, "13:30", "14:55"),
    (4, "信用管理学", "博文楼JA205", 8, 10, "15:10", "17:25"),
    (5, "成本管理会计", "德济楼Z2-113", 7, 9, "14:15", "16:35"),
    (6, "财务审计", "博文楼JA212", 7, 9, "14:15", "16:35"),
]
private let fullWeek: [Lesson] = [
    (1, "高等数学", "德业楼Z4-106", 1, 2, "08:20", "09:45"),
    (1, "概率论与数理统计", "德正楼Z3-117", 3, 5, "10:00", "12:15"),
    (1, "大学英语", "博文楼JA108", 7, 9, "14:15", "16:35"),
    (1, "微观经济学", "德经楼Z1-101", 11, 13, "18:30", "20:50"),
    (2, "宏观经济学", "德经楼Z1-113", 3, 5, "10:00", "12:15"),
    (2, "统计学", "德济楼Z2S206", 8, 9, "15:10", "16:35"),
    (2, "会计学原理", "德业楼Z4-201", 11, 13, "18:30", "20:50"),
    (3, "线性代数", "德正楼Z3-201", 2, 5, "09:05", "12:15"),
    (3, "金融学", "博远楼JC105", 7, 9, "14:15", "16:35"),
    (4, "管理学", "德业楼Z4-116", 6, 9, "13:30", "16:35"),
    (5, "税法", "德济楼Z2-113", 3, 4, "10:00", "11:25"),
    (5, "经济法", "博文楼JA212", 6, 7, "13:30", "14:55"),
    (5, "体育", "体育馆", 11, 12, "18:30", "20:00"),
]
private let conflicts: [Lesson] = [
    (1, "食品营养学（双语）", "德正楼Z3-117", 6, 7, "13:30", "14:55"),
    (1, "食品化学", "食工楼203", 6, 9, "13:30", "16:35"),
    (3, "数据结构", "德业楼Z4-106", 1, 2, "08:20", "09:45"),
    (6, "选修：中国传统文化", "博文楼JA108", 1, 2, "08:20", "09:45"),
    (7, "形势与政策", "博远楼JC105", 6, 7, "13:30", "14:55"),
]

private func board(_ tasks: [Lesson], mode: WidgetScale, width: CGFloat, height: CGFloat, compact: Bool)
    -> WidgetBoardLayout
{
    let courses = tasks.map { day, name, room, start, end, from, to in
        Course(
            name: name, room: room, weekday: day, weeks: [1], startUnit: start, endUnit: end,
            startMinute: Campus.minute(from), endMinute: Campus.minute(to))
    }
    let term = Term(
        semester: Semester(id: 7, name: "课表"), firstMonday: monday, weeks: 17, courses: courses, updated: monday)
    let snapshot = WidgetSnapshot(agenda: Agenda(term), exams: [], expired: false, now: monday)
    let week = WidgetWeek(snapshot, now: monday, scale: mode)
    return WidgetBoardLayout(
        grid: week.grid, now: monday, width: width - (compact ? 22 : 26),
        height: height - (compact ? 39 : 55), compact: compact)
}

private func unwrap(_ line: WidgetCard.Line?) -> String {
    (line?.text ?? "").replacingOccurrences(of: "\n", with: "")
}

@Test func largeWeekShowsTitlesRoomsAndTimes() {
    for mode in WidgetScale.allCases {
        for (width, height) in [(376.0, 390.0), (329, 345), (292, 311), (634, 305)] {
            for tasks in [afternoons, fullWeek, conflicts] {
                let layout = board(tasks, mode: mode, width: width, height: height, compact: false)
                #expect(layout.columns.count == tasks.map(\.0).max())
                let all = layout.columns.joined()
                #expect(all.flatMap(\.block.items).count == tasks.count)
                for cell in all {
                    let row = cell.block.primary(at: monday)
                    #expect(unwrap(cell.text.title).hasPrefix(row.name))
                    if !row.room.isEmpty { #expect(unwrap(cell.text.room).hasSuffix(row.roomCode)) }
                    let clock = unwrap(cell.text.clock)
                    let axis = layout.labels.first { $0.id == cell.block.top }
                    #expect(clock.hasPrefix(Campus.clock(row.start)) || axis?.band.startClock == Campus.clock(row.start))
                    #expect(clock.hasSuffix(Campus.clock(row.end)))
                    #expect(cell.text.height <= cell.height + 0.1)
                    #expect(cell.y + cell.height <= height - layout.header - 55 + 0.1)
                }
            }
        }
    }
}

@Test func compactWeekKeepsSeparateClockMarksAndRooms() {
    for mode in WidgetScale.allCases {
        let board = board(fullWeek, mode: mode, width: 376, height: 170, compact: true)
        let labels = board.labels.map(\.band.startClock)
        #expect(labels == ["08:20", "09:05", "10:00", "13:30", "14:15", "15:10", "18:30"])
        for (a, b) in zip(board.labels, board.labels.dropFirst()) {
            #expect(a.y + a.height <= b.y + 0.01)
        }
        for cell in board.columns.joined() {
            let row = cell.block.primary(at: monday)
            #expect(unwrap(cell.text.title) == row.name)
            #expect(unwrap(cell.text.room).hasSuffix(row.roomCode))
            #expect(cell.text.height <= cell.height + 0.1)
        }
    }
}

@Test func sixDayScheduleUsesAllTheVerticalSpace() {
    let normal = board(afternoons, mode: .periods, width: 376, height: 390, compact: false)
    let full = board(afternoons, mode: .duration, width: 376, height: 390, compact: false)
    #expect(normal.columns.count == 6 && normal.columns[2].isEmpty)
    #expect(normal.labels.first?.id == 6)
    #expect(full.labels.first?.id == Campus.minute("13:30"))
    #expect(normal.columns[1][0].y == normal.columns[3][0].y)
    #expect(normal.columns[0][0].y > normal.columns[1][1].y)
    #expect(normal.columns[1][0].y < 2 && full.columns[1][0].y < 2)
    #expect(normal.labels.last?.gap == 6 && full.labels.last?.gap == 6)
}

@Test func durationModeAllocatesActualMinutesWhenTextFits() {
    // 都是两节课，钟点分别为 60、120 分钟。短课名不会触发保留全文所需的最小高度。
    let rows: [Lesson] = [
        (1, "会计", "A101", 1, 2, "08:20", "09:20"),
        (2, "数学", "A102", 3, 4, "10:00", "12:00"),
    ]
    let equal = board(rows, mode: .periods, width: 376, height: 390, compact: false)
    let full = board(rows, mode: .duration, width: 376, height: 390, compact: false)
    #expect(abs(equal.labels[0].height - equal.labels[1].height) < 0.01)
    #expect(abs(full.labels[0].height * 2 - full.labels[1].height) < 0.01)
    #expect(full.columns[0][0].height < equal.columns[0][0].height)
}

@Test func overlappingClassesShowBothRoomsWhenSpacePermits() throws {
    let big = board(conflicts, mode: .periods, width: 376, height: 390, compact: false)
    let pair = try #require(big.columns[0][0].pair)
    #expect(unwrap(pair.first.title) == "食品营养学（双语）")
    #expect(unwrap(pair.second.title) == "食品化学")
    #expect(unwrap(pair.second.room) == "食工楼203")
    #expect(unwrap(pair.second.clock) == "13:30–16:35")
    let small = board(conflicts, mode: .periods, width: 376, height: 170, compact: true)
    #expect(small.columns[0][0].pair == nil)
    #expect(unwrap(small.columns[0][0].text.title).contains("+1"))
}

@Test func tinyCollisionStillShowsItsCount() throws {
    let rows: [Lesson] = [
        (1, "国际经济与贸易专业综合课程实践研讨会", "Z3-117", 1, 2, "08:20", "09:45"),
        (1, "数理统计", "Z3-118", 1, 2, "08:20", "09:45"),
        (7, "大学英语", "Z3-116", 3, 13, "10:00", "20:50"),
    ]
    let layout = board(rows, mode: .periods, width: 292, height: 141, compact: true)
    let cell = try #require(layout.columns.first?.first)
    #expect(cell.text.title.text.hasPrefix("+1"))
    #expect(cell.text.title.text.hasSuffix("…"))
}

@Test func denseSevenDayWeekRetainsNamesOnMiniAndRoomsOnLarge() {
    let term = SampleTerm.make(now: monday)
    let data = WidgetSnapshot(agenda: Agenda(term), exams: [], expired: false, now: monday)
    for mode in WidgetScale.allCases {
        let week = WidgetWeek(data, now: monday, scale: mode)
        for compact in [true, false] {
            let board = WidgetBoardLayout(
                grid: week.grid, now: monday,
                width: 329 - (compact ? 22 : 26), height: compact ? 155 - 39 : 345 - 55, compact: compact)
            let cells = board.columns.joined()
            #expect(cells.count == 20)
            for cell in cells {
                let item = cell.block.primary(at: monday)
                #expect(unwrap(cell.text.title) == item.name)
                #expect(cell.text.height <= cell.height + 0.1)
                if !compact {
                    #expect(unwrap(cell.text.clock).hasSuffix(Campus.clock(item.end)))
                    #expect(unwrap(cell.text.room).hasSuffix(item.roomCode))
                }
            }
        }
    }
}

@Test func fiveDayWeekLeavesRoomForAnExamWithoutDroppingClassrooms() {
    let term = SampleTerm.make(now: monday)
    let wednesday = Campus.adding(9, to: monday)
    let exam = Exam(
        id: "exam", name: "线性代数", start: Campus.at(540, on: wednesday),
        end: Campus.at(660, on: wednesday), room: "德正楼 Z3-117")
    let data = WidgetSnapshot(agenda: Agenda(term), exams: [exam], expired: false, now: monday)
    for mode in WidgetScale.allCases {
        let week = WidgetWeek(data, now: monday, selection: wednesday, scale: mode)
        #expect(week.reminders.isEmpty)
        let board = WidgetBoardLayout(grid: week.grid, now: monday, width: 376 - 22, height: 170 - 39, compact: true)
        let cells = board.columns.joined()
        #expect(cells.filter { !$0.block.exam }.count == 14)
        #expect(board.columns[2].filter { $0.block.exam }.count == 1)
        for cell in cells {
            let item = cell.block.primary(at: monday)
            if item.exam {
                #expect(unwrap(cell.text.title).hasSuffix("线性代数"))
                #expect((unwrap(cell.text.clock) + unwrap(cell.text.title) + unwrap(cell.text.room)).contains("考"))
            } else {
                #expect(unwrap(cell.text.title) == item.name)
            }
            #expect(unwrap(cell.text.room).hasSuffix(item.roomCode))
            #expect(cell.text.height <= cell.height + 0.1)
        }
    }
}

@Test func simultaneousStartsKeepExtraPeriodVisibleWithExamInGrid() throws {
    let term = SampleTerm.make(now: monday)
    let data = WidgetSnapshot(agenda: Agenda(term), exams: SampleTerm.exams(now: monday), expired: false, now: monday)
    let week = WidgetWeek(data, now: monday)
    for available in [CGFloat(111), 116, 120, 123, 127] {
        let board = WidgetBoardLayout(grid: week.grid, now: monday, width: 356, height: available, compact: true)
        let long = try #require(board.columns[0].first { $0.block.top == 600 })
        let short = try #require(board.columns[1].first { $0.block.top == 600 })
        #expect(long.y == short.y)
        #expect(long.height > short.height * 1.4)
        for cell in board.columns.joined() {
            #expect(cell.y + cell.height + board.header <= available + 0.01)
            #expect(cell.text.height <= cell.height + 0.1)
        }
    }
}
