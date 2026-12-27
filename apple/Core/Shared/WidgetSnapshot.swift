import Foundation

/// 扩展只需要公开给桌面展示的字段，不传教师、备注、学号、考试座位或会话。
struct WidgetItem: Identifiable, Codable, Hashable, Sendable {
    var id: String
    var name: String
    var room: String
    var start: Date
    var end: Date
    var color: UInt32
    var exam: Bool
    var units: String
    var periods: ClosedRange<Int>?
    var currentDate: Date { Campus.day(start) }
    var hasTime: Bool { end > start }

    // 老版共享文件只有「第 1–2 节」这类展示文本。升级后首次打开主应用前仍能排课。
    var unitRange: ClosedRange<Int>? {
        guard !exam else { return nil }
        if let periods { return periods }
        let numbers = units.split { !$0.isNumber }.compactMap { Int($0) }
        guard let a = numbers.first, let b = numbers.last, a > 0, b >= a, b <= 48 else { return nil }
        return a...b
    }

    var roomCode: String {
        let last = room.split { $0.isWhitespace || $0 == "楼" }.last.map(String.init) ?? ""
        guard last.contains(where: \.isNumber), last.contains(where: { $0.isASCII && $0.isLetter }) else {
            return room
        }
        return last
    }

    func active(at now: Date) -> Bool { start <= now && now < end }
}

struct WidgetSnapshot: Codable, Sendable {
    var entries: [WidgetItem]
    var firstMonday: Date
    var updated: Date
    var expired: Bool
    var lastDay: Date?

    init(agenda: Agenda, exams: [Exam], expired: Bool, now: Date = .now) {
        firstMonday = agenda.term.firstMonday
        lastDay = agenda.term.range?.upperBound ?? agenda.term.lastDay
        updated = agenda.term.updated
        self.expired = expired
        let cutoff = Campus.monday(now)
        var items = agenda.meetings.compactMap { item -> WidgetItem? in
            guard item.day >= cutoff else { return nil }
            let c = item.course
            let units = c.startUnit > 0 && c.endUnit >= c.startUnit ? c.startUnit...c.endUnit : nil
            guard item.hasTime || units != nil else { return nil }
            // 仅有节次时用相同的日期边界标记未定时，不猜测钟点或生成倒计时。
            let start = item.hasTime ? item.start ?? item.day : item.day
            let end = item.hasTime ? item.end ?? item.day : item.day
            return WidgetItem(
                id: item.id, name: c.name, room: c.room, start: start, end: end, color: item.color,
                exam: false, units: c.units, periods: units)
        }
        for exam in exams where exam.end > cutoff {
            items.append(
                WidgetItem(
                    id: "exam" + exam.id, name: exam.name, room: exam.room, start: exam.start,
                    end: exam.end, color: 0xca5545, exam: true, units: exam.kind))
        }
        entries = items.sorted { $0.start < $1.start }
    }

    func next(_ now: Date) -> WidgetItem? { entries.first { $0.hasTime && $0.end > now } }

    func suggestedMonday(_ now: Date) -> Date {
        let today = Campus.day(now)
        let next = entries.first { $0.hasTime ? $0.end > now : $0.currentDate >= today }
        return Campus.monday(next?.start ?? now)
    }

    func week(_ now: Date, monday: Date? = nil) -> [WidgetItem] {
        let start = monday ?? suggestedMonday(now)
        let range = start..<Campus.adding(7, to: start)
        return entries.filter { range.contains($0.start) }
    }
    func timeline(from now: Date) -> [Date] {
        let end = Campus.adding(7, to: now)
        var moments = Set([now])
        for event in entries where event.hasTime && event.start < end {
            if event.start > now { moments.insert(event.start) }
            if event.end > now { moments.insert(event.end) }
        }
        for i in 1...7 { moments.insert(Campus.adding(i, to: Campus.day(now))) }
        return Array(moments.sorted().prefix(50))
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

    private static var pageURL: URL? {
        location?.deletingLastPathComponent().appendingPathComponent("WidgetWeek.json")
    }

    static func readPage() -> WeekPage? {
        guard let url = pageURL, let data = try? Data(contentsOf: url) else { return nil }
        return try? JSONDecoder().decode(WeekPage.self, from: data)
    }

    static func select(_ page: WeekPage) throws {
        guard let url = pageURL else { throw CocoaError(.fileWriteNoPermission) }
        try save(JSONEncoder().encode(page), to: url)
    }

    static func write(_ snapshot: WidgetSnapshot?) throws {
        guard let url = location else { throw CocoaError(.fileWriteNoPermission) }
        if let snapshot {
            try save(JSONEncoder().encode(snapshot), to: url)
        } else {
            if FileManager.default.fileExists(atPath: url.path) { try FileManager.default.removeItem(at: url) }
            if let pageURL, FileManager.default.fileExists(atPath: pageURL.path) {
                try FileManager.default.removeItem(at: pageURL)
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
