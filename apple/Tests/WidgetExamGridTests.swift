import Foundation
import Testing
@testable import KebiaoCore

private func examOn(_ day: Int, _ name: String, _ minutes: Range<Int>, manual: Bool = false) -> Exam {
    let date = Campus.adding(day - 1, to: monday)
    return Exam(
        id: name, name: name, start: Campus.at(minutes.lowerBound, on: date), end: Campus.at(minutes.upperBound, on: date),
        room: "德正楼 Z3-117", seat: "座位私密", kind: "期末笔试", custom: manual)
}

private func snapshot(_ exams: [Exam], classes: [Course] = []) -> WidgetSnapshot {
    let term = Term(
        semester: Semester(id: 12, name: "考试周"), firstMonday: monday, weeks: 1, courses: classes, updated: monday)
    return WidgetSnapshot(agenda: Agenda(term), exams: exams, expired: false, now: monday, examSeats: true)
}

private func layout(_ week: WidgetWeek, compact: Bool) -> WidgetBoardLayout {
    WidgetBoardLayout(
        grid: week.grid, now: monday, width: compact ? 307 : 350, height: compact ? 116 : 337, compact: compact)
}

private func text(_ card: WidgetCard) -> String {
    [card.clock, card.title, card.room, card.extra].compactMap { $0?.text }.joined().replacingOccurrences(
        of: "\n", with: "")
}

@Test func examOnlyWeekExpandsWeekendAndRemovesPapersExactlyOnTime() throws {
    let manual = examOn(6, "手动", 543..<675, manual: true)
    let imported = examOn(7, "教务", 817..<905)
    let data = snapshot([manual, imported])
    for finished in FinishedLessons.allCases {
        let week = WidgetWeek(data, now: monday, finished: finished)
        #expect(week.grid.days.count == 7 && week.grid.byTime)
        #expect(week.grid.columns.prefix(5).allSatisfy { $0.isEmpty })
        #expect(week.grid.columns[5].first?.top == 543 && week.grid.columns[5].first?.bottom == 675)
        #expect(week.grid.columns[6].first?.top == 817 && week.grid.columns[6].first?.bottom == 905)
        #expect(week.reminders.isEmpty && week.progress.total == 0)
        #expect(week.exams.map(\.name) == ["手动", "教务"])
        #expect(WidgetWeek(data, now: manual.start).live?.name == manual.name)
        let atEnd = WidgetWeek(data, now: manual.end, finished: finished)
        #expect(atEnd.grid.columns[5].isEmpty && atEnd.grid.columns[6].count == 1)
        #expect(atEnd.live == nil)
        let after = WidgetWeek(data, now: imported.end, finished: finished)
        #expect(after.exams.isEmpty && after.grid.bands.isEmpty && after.reminders.isEmpty)
        #expect(after.grid.days.count == 5)
    }
    let saturday = WidgetWeek(snapshot([manual]), now: monday)
    #expect(saturday.grid.days.count == 6)
    for compact in [true, false] {
        let board = layout(saturday, compact: compact)
        let cell = try #require(board.columns[5].first)
        let item = cell.block.primary(at: monday)
        #expect(cell.y > 0 && cell.y + cell.height < (compact ? 116 : 337) - board.header)
        #expect(board.guides.count == 2)
        let content = text(cell.text)
        #expect(content.contains("考") && content.contains(manual.name))
        #expect(content.contains("09:03") && content.contains("11:15") && content.contains("Z3-117"))
        #expect(item.seat == manual.seat && !content.contains(manual.seat))
        let spoken = item.spoken(on: cell.block.day, at: monday)
        #expect(spoken.contains("周六") && spoken.contains("考试") && spoken.contains("09:03–11:15"))
        #expect(spoken.contains(manual.room) && !spoken.contains(manual.seat))
        #expect(item.link.absoluteString == "nufetimetable://exams?date=\(Campus.ymd(manual.start))")
    }
}

@Test func examEdgesAreSharedWithCoursesAndUntimedLessonsKeepTheirOwnRows() throws {
    let classes = [
        Course(name: "实验", weekday: 1, weeks: [1], startUnit: 1, endUnit: 2, startMinute: 500, endMinute: 585),
        Course(name: "只知节次", weekday: 1, weeks: [1], startUnit: 3, endUnit: 4),
        Course(name: "研讨课", weekday: 2, weeks: [1], startUnit: 0, endUnit: 0, startMinute: 539, endMinute: 655),
    ]
    let data = snapshot([examOn(1, "机考", 539..<655)], classes: classes)
    for scale in WidgetScale.allCases {
        let week = WidgetWeek(data, now: monday, scale: scale)
        #expect(week.grid.bands.filter { !$0.empty }.map(\.label) == ["08:20", "08:59", "09:45", "3–4"])
        #expect(week.grid.bands.last?.periodsOnly == true)
        #expect(week.grid.bands.last?.startClock == "")
        #expect(week.reminders.isEmpty)
        for compact in [true, false] {
            let board = layout(week, compact: compact)
            let day = board.columns[0]
            #expect(day.count == 3)
            let course = day[0], exam = day[1], untimed = day[2]
            let adjacentDay = try #require(board.columns[1].first)
            #expect(course.y < exam.y && exam.y < course.y + course.height)
            #expect(exam.y == adjacentDay.y && exam.height == adjacentDay.height)
            #expect(course.x + course.width < exam.x)
            #expect(exam.x + exam.width <= board.widths[0] + 0.01)
            #expect(untimed.y > exam.y + exam.height && untimed.width == board.widths[0])
            #expect(untimed.text.clock == nil && !text(untimed.text).contains("00:00"))
            #expect(exam.block.items.first?.link.host == "exams" && course.block.items.first?.link.host == "day")
        }
    }
}

@Test func chainedExamsReuseSpaceAndRemainIndependentlyReadable() throws {
    let rows = [
        examOn(1, "笔试", 540..<660), examOn(1, "口试", 545..<550), examOn(1, "答辩", 550..<620),
        examOn(1, "补考", 660..<710), examOn(1, "夜考", 1080..<1220),
    ]
    let week = WidgetWeek(snapshot(rows), now: monday)
    let blocks = week.grid.columns[0]
    #expect(blocks.map(\.lanes) == [2, 2, 2, 1, 1])
    #expect(blocks.map(\.lane) == [0, 1, 1, 0, 0])
    #expect(blocks.allSatisfy { $0.items.count == 1 && $0.exam })
    #expect(Set(blocks.map(\.id)).count == rows.count)
    for compact in [true, false] {
        let board = layout(week, compact: compact)
        let cells = board.columns[0]
        #expect(cells.count == rows.count)
        for (index, cell) in cells.enumerated() {
            #expect(text(cell.text).contains(rows[index].name))
            #expect(text(cell.text).contains("考"))
            #expect(cell.height >= cell.text.height - 0.1)
            #expect(cell.y + cell.height + board.header <= (compact ? 116 : 337) + 0.1)
            let frame = CGRect(x: cell.x, y: cell.y, width: cell.width, height: cell.height)
            for other in cells.prefix(index) {
                let otherFrame = CGRect(x: other.x, y: other.y, width: other.width, height: other.height)
                #expect(frame.intersection(otherFrame).isEmpty)
            }
        }
    }
}

@Test func overnightSlicesStayOnTheirCalendarDaysAndUseDistinctLinks() throws {
    let overnight = examOn(5, "跨日", 1410..<1485, manual: true)
    let data = snapshot([overnight])
    let week = WidgetWeek(data, now: monday)
    #expect(week.exams.count == 1 && week.grid.days.count == 6)
    let first = try #require(week.grid.columns[4].first)
    let second = try #require(week.grid.columns[5].first)
    #expect(first.id != second.id && first.items == second.items)
    #expect(first.top == 1410 && first.bottom == 1440 && second.top == 0 && second.bottom == 45)
    let row = first.items[0]
    #expect(row.link(on: first.day).absoluteString.hasSuffix(Campus.ymd(first.day)))
    #expect(row.link(on: second.day).absoluteString.hasSuffix(Campus.ymd(second.day)))
    #expect(row.spoken(on: first.day, at: monday).contains("次日 00:45"))
    #expect(row.spoken(on: second.day, at: monday).contains("周六"))
    let board = layout(week, compact: false)
    #expect(text(board.columns[4][0].text).contains("24:00"))
    #expect(text(board.columns[5][0].text).contains("续考"))
    let midnight = WidgetWeek(data, now: second.day)
    #expect(midnight.grid.columns[4].isEmpty && midnight.grid.columns[5].count == 1)
    #expect(midnight.live?.id == row.id)
    #expect(WidgetWeek(data, now: overnight.end).grid.bands.isEmpty)
    let exact = WidgetWeek(snapshot([examOn(5, "零点交卷", 1410..<1440)]), now: monday)
    #expect(exact.grid.days.count == 5)
}

@Test func sundayMidnightExamExtendsPagingOnlyForAnActualContinuation() throws {
    let next = Campus.adding(7, to: monday)
    let data = snapshot([examOn(7, "周日", 1420..<1460)])
    let sunday = WidgetWeek(data, now: monday)
    #expect(sunday.following == next)
    let preview = WidgetWeek(data, now: next.addingTimeInterval(-1), selection: next)
    #expect(preview.monday == next && preview.live == nil)
    #expect(preview.grid.columns[0].first?.top == 0 && preview.grid.columns[0].first?.bottom == 20)
    let exact = WidgetWeek(snapshot([examOn(7, "零点交卷", 1420..<1440)]), now: monday)
    #expect(exact.last == monday && exact.following == nil)
}

@Test func denseWeekKeepsAllCourseNamesAndExamOnSmallPhones() throws {
    let now = Campus.adding(2, to: monday)
    let data = WidgetSnapshot(
        agenda: Agenda(SampleTerm.make(now: now)), exams: SampleTerm.exams(now: now), expired: false, now: now)
    for scale in WidgetScale.allCases {
        let week = WidgetWeek(data, now: now, scale: scale)
        let board = WidgetBoardLayout(grid: week.grid, now: now, width: 307, height: 116, compact: true)
        #expect(board.columns.joined().count == 21)
        for cell in board.columns.joined() {
            let item = cell.block.primary(at: now)
            #expect(text(cell.text).contains(item.name))
            #expect(cell.text.height <= cell.height + 0.1)
        }
        let paper = try #require(board.columns[5].first { $0.block.exam })
        #expect(paper.x > 0 && text(paper.text).contains("考") && text(paper.text).contains("Z3-117"))
        #expect(board.labels.contains { $0.band.startClock == "09:00" })
    }
}

@Test func mixedWeeksKeepExamRoomsAndNeverClipLongOrShortClasses() {
    for today in Campus.days(of: monday) {
        let now = Campus.at(17 * 60, on: today)
        let data = WidgetSnapshot(
            agenda: Agenda(SampleTerm.make(now: now)), exams: SampleTerm.exams(now: now), expired: false, now: now)
        for scale in WidgetScale.allCases {
            for start in [monday, Campus.adding(7, to: monday)] {
                let week = WidgetWeek(data, now: now, selection: start, scale: scale)
                guard !week.exams.isEmpty else { continue }
                let sizes: [(CGFloat, CGFloat, Bool)] = [
                    (307, 116, true), (336, 126, true), (356, 138, true),
                    (303, 290, false), (350, 337, false), (660, 281, false),
                ]
                for (width, height, compact) in sizes {
                    let board = WidgetBoardLayout(grid: week.grid, now: now, width: width, height: height, compact: compact)
                    let cells = board.columns.joined()
                    #expect(cells.filter { $0.block.exam }.count == week.exams.count)
                    #expect(
                        abs(board.widths.reduce(0, +) + board.axis + CGFloat(board.columns.count) * board.gap - width)
                            < 0.01)
                    for cell in cells {
                        let item = cell.block.primary(at: now)
                        let value = text(cell.text)
                        #expect(value.contains(item.name))
                        #expect(cell.y >= 0 && cell.y + cell.height <= height - board.header + 0.01)
                        #expect(cell.text.height <= cell.height + 0.1)
                        if item.exam {
                            #expect(value.contains("考") && value.contains(item.roomCode))
                            if !compact { #expect(value.contains(Campus.clock(item.end))) }
                        }
                    }
                }
            }
        }
    }
}

@Test func simultaneousManualAndImportedExamsRemainDistinctFromTheirCourse() throws {
    let course = Course(name: "上机课", weekday: 1, weeks: [1], startUnit: 1, endUnit: 2, startMinute: 500, endMinute: 585)
    let a = examOn(1, "IELTS", 540..<660, manual: true)
    let b = examOn(1, "线性代数", 540..<660)
    let data = snapshot([a, b], classes: [course])
    let grid = WidgetWeek(data, now: monday).grid
    #expect(grid.columns[0].map(\.lanes) == [3, 3, 3])
    let board = WidgetBoardLayout(grid: grid, now: monday, width: 350, height: 337, compact: false)
    let exams = board.columns[0].filter { $0.block.exam }
    #expect(exams.count == 2)
    #expect(exams[0].y == exams[1].y && exams[0].height == exams[1].height)
    #expect(exams[0].x + exams[0].width < exams[1].x)
    #expect(exams.allSatisfy { text($0.text).contains($0.block.items[0].name) && $0.pair == nil })
    let after = WidgetWeek(data, now: a.end, selection: monday)
    #expect(after.grid.columns[0].map(\.lanes) == [1] && !after.grid.hasExams)
}

@Test func shortExamCodesKeepTheirRoomNumberIntactInCrowdedColumns() throws {
    let now = Campus.at(17 * 60, on: Campus.adding(2, to: monday))
    var exams = SampleTerm.exams(now: now)
    var manual = exams[0]
    manual.id = "local-room"
    manual.name = "IELTS"
    manual.room = "德经楼 Z1-206"
    manual.custom = true
    exams.append(manual)
    let data = WidgetSnapshot(agenda: Agenda(SampleTerm.make(now: now)), exams: exams, expired: false, now: now)
    let week = WidgetWeek(data, now: now)
    let sizes: [(CGFloat, CGFloat, Bool)] = [
        (307, 116, true), (350, 134, true), (314, 290, false), (337, 337, false), (372, 355, false),
    ]
    for (width, height, compact) in sizes {
        let board = WidgetBoardLayout(grid: week.grid, now: now, width: width, height: height, compact: compact)
        let group = board.columns[5].filter { $0.block.lanes == 3 }
        #expect(group.count == 3)
        let cell = try #require(group.first { $0.block.items[0].name == "IELTS" })
        #expect(cell.text.title.text.contains("IELTS"))
        #expect(cell.text.height <= cell.height + 0.1)
        if compact && width < 350 { continue }
        let room = try #require(cell.text.room)
        #expect(room.text.contains("206"))
        #expect(room.text.replacingOccurrences(of: "\n", with: "").contains("Z1-206"))
        if width >= 337 { #expect(room.text.contains("Z1-206")) }
        if !compact {
            let clock = try #require(cell.text.clock)
            #expect(clock.text.contains("09:00") && clock.text.contains("11:00"))
        }
    }
}
