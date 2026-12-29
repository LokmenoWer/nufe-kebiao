import CryptoKit
import Foundation

struct CalendarConnection: Codable, Equatable, Sendable {
    var list: PlannerDestination
    var owner = UUID()
    var lessons = true
    var exams = true
    var events: [String: CalendarReference] = [:]
}

struct CalendarReference: Codable, Equatable, Sendable {
    let identifier: String
    let end: Date
    var externalID: String?
    var published: CalendarEntry?
}

struct CalendarEntry: Equatable, Sendable, Codable {
    let key: String
    let title: String
    let location: String
    let start: Date
    let end: Date
    let url: URL

    init(source: String, title: String, location: String, start: Date, end: Date, owner: UUID, exam: Bool) {
        key = SHA256.hash(data: Data(source.utf8)).prefix(16).map { String(format: "%02x", $0) }.joined()
        self.title = title
        self.location = location
        self.start = start
        self.end = end
        let host = exam ? "exams" : "day"
        url = URL(string: "nufetimetable://\(host)?date=\(Campus.ymd(start))&calendar=\(owner)&event=\(key)")!
    }

    static func reference(_ url: URL?) -> (owner: UUID, key: String)? {
        guard let url, url.scheme == "nufetimetable", url.host == "day" || url.host == "exams",
            let query = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems,
            query.filter({ $0.name == "calendar" }).count == 1,
            query.filter({ $0.name == "event" }).count == 1,
            let owner = query.first(where: { $0.name == "calendar" })?.value.flatMap(UUID.init(uuidString:)),
            let key = query.first(where: { $0.name == "event" })?.value,
            key.utf8.count == 32, key.allSatisfy(\.isHexDigit)
        else { return nil }
        return (owner, key)
    }

    static func ownedKey(_ url: URL?, owner: UUID) -> String? {
        guard let label = reference(url), label.owner == owner else { return nil }
        return label.key
    }
}

/// 日历只接收常用学期的安排。既往日程保留，未来取消的课次和考试才会移除。
struct CalendarPlan: Sendable {
    var desired: [String: CalendarEntry] = [:]
    var obsolete: [String: CalendarReference] = [:]
    var skipped = 0

    init(book: Notebook, connection: CalendarConnection, now: Date) {
        if connection.lessons {
            for (source, meeting) in book.primary.agenda.calendarMeetings {
                let course = meeting.course
                guard let start = meeting.start, let end = meeting.end, end > start else {
                    if meeting.day >= Campus.day(now) { skipped += 1 }
                    continue
                }
                guard end > now else { continue }
                let entry = CalendarEntry(
                    source: source, title: course.name, location: course.location,
                    start: start, end: end, owner: connection.owner, exam: false)
                desired[entry.key] = entry
            }
        }
        if connection.exams {
            for exam in book.exams.pending(at: now) {
                let entry = CalendarEntry(
                    source: "exam/\(exam.id)", title: "【\(exam.kind)】\(exam.name)",
                    location: exam.room, start: exam.start, end: exam.end, owner: connection.owner, exam: true)
                desired[entry.key] = entry
            }
        }
        obsolete = connection.events.filter { $0.value.end > now && desired[$0.key] == nil }
    }
}

extension Agenda {
    /// 导出与系统同步使用相同的课次编号。即使切换导出范围、改时间或换教室也保持稳定。
    var calendarMeetings: [(String, Meeting)] {
        var seen = Set<String>()
        var occurrences: [String: Int] = [:]
        return meetings.compactMap { meeting in
            if let range = term.range, !range.contains(meeting.day) { return nil }
            let course = meeting.course
            let group = "lesson/\(term.id)/\(course.identity)/\(term.week(meeting.day))"
            guard let start = meeting.start, let end = meeting.end, end > start else { return ("", meeting) }
            let slot = "\(group)/\(start.timeIntervalSince1970)/\(end.timeIntervalSince1970)/\(course.location)"
            guard seen.insert(slot).inserted else { return nil }
            let index = occurrences[group, default: 0]
            occurrences[group] = index + 1
            return ("\(group)/\(index)", meeting)
        }
    }
}
