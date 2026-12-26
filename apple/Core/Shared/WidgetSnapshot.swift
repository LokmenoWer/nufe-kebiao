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
    var currentDate: Date { Campus.day(start) }

    func active(at now: Date) -> Bool { start <= now && now < end }
}

struct WidgetSnapshot: Codable, Sendable {
    var entries: [WidgetItem]
    var firstMonday: Date
    var updated: Date
    var expired: Bool

    init(agenda: Agenda, exams: [Exam], expired: Bool, now: Date = .now) {
        firstMonday = agenda.term.firstMonday
        updated = agenda.term.updated
        self.expired = expired
        let cutoff = Campus.monday(now)
        var items = agenda.meetings.compactMap { item -> WidgetItem? in
            guard let start = item.start, let end = item.end, end > start, end > cutoff else { return nil }
            return WidgetItem(
                id: item.id, name: item.course.name, room: item.course.room,
                start: start, end: end, color: item.color, exam: false, units: item.course.units)
        }
        for exam in exams where exam.end > cutoff {
            items.append(
                WidgetItem(
                    id: "exam" + exam.id, name: exam.name, room: exam.room, start: exam.start,
                    end: exam.end, color: 0xca5545, exam: true, units: exam.kind))
        }
        entries = items.sorted { $0.start < $1.start }
    }

    func next(_ now: Date) -> WidgetItem? { entries.first { $0.end > now } }
    func week(_ now: Date) -> [WidgetItem] {
        let monday = Campus.monday(now), end = Campus.adding(7, to: monday)
        let date = next(now)?.start ?? now
        let start = date >= end ? Campus.monday(date) : monday
        let range = start..<Campus.adding(7, to: start)
        return entries.filter { range.contains($0.start) }
    }
    func timeline(from now: Date) -> [Date] {
        let end = Campus.adding(7, to: now)
        var moments = Set([now])
        for event in entries where event.start < end {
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

    static func write(_ snapshot: WidgetSnapshot?) throws {
        guard let url = location else { throw CocoaError(.fileWriteNoPermission) }
        if let snapshot {
            let data = try JSONEncoder().encode(snapshot)
            #if os(iOS)
            try data.write(to: url, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
            #else
            try data.write(to: url, options: .atomic)
            #endif
            var file = url
            var values = URLResourceValues()
            values.isExcludedFromBackup = true
            try? file.setResourceValues(values)
        } else if FileManager.default.fileExists(atPath: url.path) {
            try FileManager.default.removeItem(at: url)
        }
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
