import Foundation

/// 仅携带桌面展示所需字段。教师名与考试座位分别授权，不传变动原文、备注、学号或会话。
struct WidgetItem: Identifiable, Codable, Hashable, Sendable {
    enum Change: String, Codable, Sendable {
        case added = "新增"
        case moved = "调课"
        case cancelled = "停课"
    }
    var id: String
    var name: String
    var room: String
    var start: Date
    var end: Date
    var color: UInt32
    var exam: Bool
    var units: String
    var periods: ClosedRange<Int>?
    var teacher: String?
    var seat: String?
    var change: Change?
    var former: String?
    var cancelled: Bool { change == .cancelled }
    var currentDate: Date { Campus.day(start) }
    var hasTime: Bool { end > start }

    // 交卷时刻不属于考试，恰好在周一零点结束时不要额外展开下一周。
    var lastDisplayDay: Date {
        guard exam, hasTime else { return currentDate }
        let day = Campus.day(end)
        return end == day ? Campus.adding(-1, to: day) : day
    }

    // 老版共享文件只有「第 1–2 节」这类展示文本。升级后首次打开主应用前仍能排课。
    var unitRange: ClosedRange<Int>? {
        guard !exam else { return nil }
        if let periods { return periods }
        let numbers = units.split { !$0.isNumber }.compactMap { Int($0) }
        guard let a = numbers.first, let b = numbers.last, a > 0, b >= a, b <= 48 else { return nil }
        return a...b
    }

    var roomCode: String {
        Self.shortRoom(room)
    }

    static func shortRoom(_ room: String) -> String {
        // “德业楼 Z4-102”可简写。“食工楼203”没有楼号前缀，单独写“203”会让人找错楼。
        let code = room.reversed().prefix { $0.isASCII && ($0.isLetter || $0.isNumber || "-_".contains($0)) }
        guard code.contains(where: \.isNumber), code.contains(where: \.isLetter) else { return room }
        return String(code.reversed())
    }

    func active(at now: Date) -> Bool { phase(at: now) == .active }
    func pending(at now: Date) -> Bool {
        if exam { return hasTime && end > now }
        return phase(at: now) != .finished
    }

    mutating func mark(_ edit: ScheduleChange) {
        change = edit.before.isEmpty ? .added : .moved
        if let old = edit.original {
            if old.day != currentDate {
                former = "原 " + Campus.numeric(old.day)
            } else if let time = old.start, time != Campus.minute(start) {
                former = "原 " + Campus.clock(time)
            } else if old.room != room && !old.room.isEmpty {
                former = "原 " + Self.shortRoom(old.room)
            }
        }
    }

    static func cancellation(_ edit: ScheduleChange, index: Int) -> Self {
        let slot = edit.original
        let periods = slot?.units
        let units =
            periods.map {
                $0.lowerBound == $0.upperBound ? "第 \($0.lowerBound) 节" : "第 \($0.lowerBound)–\($0.upperBound) 节"
            } ?? ""
        let start: Date, end: Date
        if let a = slot?.start, let b = slot?.end, b > a {
            start = Campus.at(a, on: edit.day)
            end = Campus.at(b, on: edit.day)
        } else {
            start = edit.day
            end = edit.day
        }
        return Self(
            id: "cancel-\(index)", name: edit.name, room: slot?.room ?? "", start: start, end: end,
            color: 0xd85f1d, exam: false, units: units, periods: periods, change: .cancelled)
    }
}

struct WidgetSnapshot: Codable, Sendable {
    var entries: [WidgetItem]
    var firstMonday: Date
    var updated: Date
    var expired: Bool
    var lastDay: Date?
    var synced: Bool?
    var failed: Bool?
    var subscription: Bool?
    var tasks: WidgetTasks?
    var semesterID: Int?
    var style: WidgetDisplay?

    init(
        agenda: Agenda, exams: [Exam], expired: Bool, now: Date = .now, changes: [ScheduleChange] = [],
        teachers: Bool = false, examSeats: Bool = false, synced: Bool = false, failed: Bool = false
    ) {
        semesterID = agenda.term.id
        firstMonday = agenda.term.firstMonday
        lastDay = agenda.term.range?.upperBound ?? agenda.term.lastDay
        updated = agenda.term.updated
        self.expired = expired
        self.synced = synced ? true : nil
        self.failed = failed ? true : nil
        subscription = agenda.term.range == nil ? nil : true
        let cutoff = Campus.monday(now)
        let edits = Dictionary(grouping: changes.filter { !$0.after.isEmpty }, by: \.day)
        var items = agenda.meetings.compactMap { item -> WidgetItem? in
            guard item.day >= cutoff else { return nil }
            let c = item.course
            let units = c.periods
            guard item.hasTime || units != nil else { return nil }
            // 仅有节次时用相同的日期边界标记未定时，不猜测钟点或生成倒计时。
            let start = item.hasTime ? item.start ?? item.day : item.day
            let end = item.hasTime ? item.end ?? item.day : item.day
            var row = WidgetItem(
                id: item.id, name: c.name, room: c.room, start: start, end: end, color: item.color,
                exam: false, units: c.units, periods: units, teacher: teachers && !c.teachers.isEmpty ? c.teachers : nil)
            if !c.custom,
                let edit = edits[item.day]?.first(where: {
                    $0.name == c.name && ($0.destination == nil || $0.destination == .init(item))
                })
            {
                row.mark(edit)
            }
            return row
        }
        for (index, edit) in changes.enumerated() where edit.after.isEmpty && edit.day >= Campus.day(now) {
            items.append(.cancellation(edit, index: index))
        }
        for exam in exams where exam.isPending(at: now) {
            items.append(
                WidgetItem(
                    id: "exam" + exam.id, name: exam.name, room: exam.room, start: exam.start,
                    end: exam.end, color: 0xca5545, exam: true, units: exam.kind,
                    seat: examSeats && !exam.seat.isEmpty ? exam.seat : nil))
        }
        entries = items.sorted { a, b in
            if a.start != b.start { return a.start < b.start }
            if a.exam != b.exam { return a.exam }
            return a.end < b.end
        }
    }

    func next(_ now: Date) -> WidgetItem? {
        entries.activeExam(at: now)
            ?? entries.first { !$0.cancelled && $0.hasTime && $0.end > now }
    }

    func notice(at now: Date) -> String? {
        if expired { return "需重新登录" }
        if failed == true { return "同步失败" }
        if subscription == true, let lastDay, Campus.day(now) > lastDay { return "订阅待刷新" }
        if synced == true, now.timeIntervalSince(updated) >= 2 * 86400 {
            return "\(Campus.distance(updated, now)) 天未更新"
        }
        return nil
    }

    func beforeTerm(at now: Date) -> String? {
        let days = Campus.distance(now, firstMonday)
        return subscription != true && days > 0 ? "距开学还有 \(days) 天" : nil
    }

    func emptyText(at now: Date, weekly: Bool = false, mode: WidgetDayMode = .upcoming) -> String {
        if subscription != true {
            if let note = beforeTerm(at: now) { return note }
            if let lastDay, Campus.day(now) > lastDay { return "本学期已结束" }
        }
        if weekly { return "这周没有排课" }
        if mode == .tomorrow { return "明天没课" }
        let today = entries.filter { $0.currentDate == Campus.day(now) && !$0.cancelled && !$0.exam }
        if !today.isEmpty && !today.contains(where: { $0.pending(at: now) }) {
            return "今天的课都上完了"
        }
        return mode == .today ? "今天没课" : "暂无后续安排"
    }

    func suggestedMonday(_ now: Date) -> Date {
        let next = entries.first { $0.pending(at: now) }
        return Campus.monday(next?.displayDay(at: now) ?? now)
    }

    func week(_ now: Date, monday: Date? = nil, finished: FinishedLessons = .gray) -> [WidgetItem] {
        let start = monday ?? suggestedMonday(now)
        let range = start..<Campus.adding(7, to: start)
        return entries.filter {
            if $0.exam {
                return $0.pending(at: now) && $0.start < range.upperBound && $0.end > start
                    && now < range.upperBound
            }
            return range.contains($0.start) && $0.visible(at: now, finished: finished)
        }
    }

    static let regularTimelineCount = 14

    /// 逐个预排开始、结束与南京零点。课表特别密集时也保留未来一天的考试边界。
    func timeline(from now: Date, examsOnly: Bool = false) -> [Date] {
        let end = Campus.adding(7, to: now)
        let tomorrow = Campus.adding(1, to: now)
        var moments = Set([now])
        var exams = Set<Date>()
        // 考试组件还有考试当天的课程及重叠提示，课程结束时也要更新。
        var examDates = Set<Date>()
        if examsOnly {
            for exam in entries where exam.exam && exam.pending(at: now) && exam.start < end {
                examDates.insert(exam.currentDate)
                examDates.insert(Campus.day(exam.end))
            }
        }
        for event in entries where event.hasTime && event.start < end && event.end > now {
            if examsOnly && !event.exam && !examDates.contains(event.currentDate) { continue }
            for date in [event.start, event.end] where date > now && date <= end {
                moments.insert(date)
                if event.exam && date <= tomorrow { exams.insert(date) }
            }
        }
        for i in 1...7 { moments.insert(Campus.adding(i, to: Campus.day(now))) }
        let first = moments.sorted().prefix(Self.regularTimelineCount)
        return Array(Set(first).union(exams).sorted().prefix(32))
    }
}

enum WidgetFile {
    static var location: URL? {
        guard let id = Bundle.main.object(forInfoDictionaryKey: "AppGroupID") as? String, !id.isEmpty else { return nil }
        return FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: id)?
            .appendingPathComponent("Timetable-v1.json")
    }

    static func read() -> WidgetSnapshot? {
        guard let url = location, let data = try? Data(contentsOf: url) else { return nil }
        return try? JSONDecoder().decode(WidgetSnapshot.self, from: data)
    }

    private static func pageURL(_ mode: WidgetWeekStart) -> URL? {
        location?.deletingLastPathComponent().appendingPathComponent(mode.fileName)
    }
    static func readPage(for mode: WidgetWeekStart = .upcoming) -> WeekPage? {
        guard let url = pageURL(mode), let data = try? Data(contentsOf: url) else { return nil }
        return try? JSONDecoder().decode(WeekPage.self, from: data)
    }

    static func select(_ page: WeekPage, for mode: WidgetWeekStart = .upcoming) throws {
        guard let url = pageURL(mode) else { throw CocoaError(.fileWriteNoPermission) }
        try save(JSONEncoder().encode(page), to: url)
    }

    static func write(_ snapshot: WidgetSnapshot?) throws {
        guard let url = location else { throw CocoaError(.fileWriteNoPermission) }
        if let snapshot {
            try save(JSONEncoder().encode(snapshot), to: url)
        } else {
            if FileManager.default.fileExists(atPath: url.path) { try FileManager.default.removeItem(at: url) }
            for mode in WidgetWeekStart.allCases {
                if let file = pageURL(mode), FileManager.default.fileExists(atPath: file.path) {
                    try FileManager.default.removeItem(at: file)
                }
            }
        }
    }

    private static func save(_ data: Data, to url: URL) throws {
        #if os(iOS)
        try data.write(to: url, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
        #else
        try data.write(to: url, options: .atomic)
        #endif
        var file = url
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try? file.setResourceValues(values)
    }
}

#if os(iOS) && canImport(ActivityKit)
import ActivityKit
struct LessonAttributes: ActivityAttributes {
    struct ContentState: Codable, Hashable {
        var item: WidgetItem
    }
}
#endif
