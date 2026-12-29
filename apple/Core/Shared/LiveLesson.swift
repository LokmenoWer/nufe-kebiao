import Foundation
import CryptoKit

extension Meeting {
    func canShowLive(at date: Date) -> Bool {
        guard let start, let end, start < end else { return false }
        return start.timeIntervalSince(date) <= 3600 && end > date
    }

    var liveItem: WidgetItem? {
        guard hasTime, let start, let end else { return nil }
        return WidgetItem(
            id: id, name: course.name, room: course.room, start: start, end: end, color: color, exam: false,
            units: course.units)
    }
}

extension WidgetItem {
    fileprivate static func lessonKey(_ name: String) -> String {
        SHA256.hash(data: Data(name.utf8)).prefix(12).map { String(format: "%02x", $0) }.joined()
    }
    var lessonURL: URL? {
        var url = URLComponents()
        url.scheme = "nufetimetable"
        url.host = "lesson"
        url.queryItems = [
            URLQueryItem(name: "date", value: Campus.ymd(start)),
            URLQueryItem(name: "id", value: id),
            URLQueryItem(name: "at", value: String(Campus.minute(start))),
            URLQueryItem(name: "key", value: Self.lessonKey(name)),
        ]
        return url.url
    }

    /// 导入时 UUID 可能重建。只允许有唯一对应关系的同一课次更新教室、配色或结束时间。
    func currentLesson(in agenda: Agenda, at now: Date) -> Meeting? {
        let rows = agenda.on(start).filter { $0.canShowLive(at: now) }
        if let exact = rows.first(where: { $0.id == id && $0.start == start }) { return exact }
        let matches = rows.filter { $0.start == start && $0.course.name == name }
        return matches.count == 1 ? matches[0] : nil
    }
}

extension Agenda {
    func lesson(from url: URL) -> Meeting? {
        guard url.scheme == "nufetimetable", url.host == "lesson",
            let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems
        else { return nil }
        func field(_ name: String) -> String? { items.first(where: { $0.name == name })?.value }
        guard let day = field("date").flatMap(Campus.date), let id = field("id") else { return nil }
        let rows = on(day)
        if let exact = rows.first(where: { $0.id == id }) { return exact }
        guard let a = field("at").flatMap(Int.init), let key = field("key") else { return nil }
        let matching = rows.filter { $0.course.startMinute == a && WidgetItem.lessonKey($0.course.name) == key }
        return matching.count == 1 ? matching[0] : nil
    }
}

#if os(iOS) && !SWIFT_PACKAGE
import ActivityKit
import AppIntents

struct EndLessonActivity: LiveActivityIntent {
    static var title: LocalizedStringResource { "结束下课倒计时" }
    static var isDiscoverable: Bool { false }
    @Parameter(title: "活动") var identifier: String
    init() {}
    init(id: String) { identifier = id }

    func perform() async throws -> some IntentResult {
        if let active = Activity<LessonAttributes>.activities.first(where: { $0.id == identifier }) {
            await active.end(nil, dismissalPolicy: .immediate)
        }
        return .result()
    }
}
#endif
