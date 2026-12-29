import Foundation
import CryptoKit

struct CalendarExportOptions: Sendable, Equatable {
    var range: ClosedRange<Date>?
    var upcomingOnly = false
    var classes = true
    var custom = true
    var exams = true
    var locations = true
    var teachers = false
    var remarks = false
    var seats = false
    var reminderMinutes: Int?
}

struct CalendarExport: Sendable {
    struct Item: Sendable, Identifiable {
        let id: String
        let title: String
        let start: Date
        let end: Date
        let location: String
        let note: String
        let exam: Bool
        let alert: Int?
    }
    private(set) var events: [Item] = []
    private(set) var skipped = 0
    var exams: Int { events.filter(\.exam).count }

    init(agenda: Agenda, exams: [Exam], options: CalendarExportOptions, now: Date) {
        var keys = Set<String>()
        func accepted(_ instant: Date) -> Bool { options.range?.contains(Campus.day(instant)) != false }
        func add(
            _ source: String, _ title: String, _ start: Date, _ end: Date, _ location: String, _ note: String, _ exam: Bool
        ) {
            guard end > start, keys.insert(source).inserted else { return }
            let lead = options.reminderMinutes.flatMap { value in
                (1...120).contains(value) && start.addingTimeInterval(-Double(value) * 60) > now ? value : nil
            }
            events.append(
                Item(
                    id: source, title: title, start: start, end: end, location: options.locations ? location : "",
                    note: note, exam: exam, alert: lead))
        }
        if options.classes {
            for (source, row) in agenda.calendarMeetings where accepted(row.day) {
                let course = row.course
                guard options.custom || !course.custom else { continue }
                guard let start = row.start, let end = row.end, end > start else {
                    if !options.upcomingOnly || row.day >= Campus.day(now) { skipped += 1 }
                    continue
                }
                if options.upcomingOnly && end <= now { continue }
                let note = [options.teachers ? course.teachers : "", course.units, options.remarks ? course.remark : ""]
                    .joinedNonempty()
                add(source, course.name, start, end, course.location, note, false)
            }
        }
        if options.exams {
            for item in exams.pending(at: now) where accepted(item.start) {
                let note = options.seats && !item.seat.isEmpty ? "座位 " + item.seat : ""
                add("exam/\(item.id)", "[\(item.kind)] \(item.name)", item.start, item.end, item.room, note, true)
            }
        }
        events.sort { ($0.start, $0.title, $0.id) < ($1.start, $1.title, $1.id) }
    }
}

enum ScheduleExport {
    static func calendar(
        agenda: Agenda, exams: [Exam], options: CalendarExportOptions = CalendarExportOptions(), now: Date = .now
    ) -> Data {
        calendar(CalendarExport(agenda: agenda, exams: exams, options: options, now: now), now: now)
    }

    static func calendar(_ plan: CalendarExport, now: Date = .now) -> Data {
        let date = DateFormatter()
        date.locale = Locale(identifier: "en_US_POSIX")
        date.calendar = Calendar(identifier: .gregorian)
        date.timeZone = TimeZone(secondsFromGMT: 0)
        date.dateFormat = "yyyyMMdd'T'HHmmss'Z'"
        let stamp = date.string(from: now)
        var lines = ["BEGIN:VCALENDAR", "VERSION:2.0", "PRODID:-//NUFE Kebiao//Apple//ZH", "CALSCALE:GREGORIAN"]
        for row in plan.events {
            let uid = SHA256.hash(data: Data(row.id.utf8)).map { String(format: "%02x", $0) }.joined()
            lines += [
                "BEGIN:VEVENT", "UID:\(uid)@nufe-kebiao", "DTSTAMP:\(stamp)",
                "DTSTART:\(date.string(from:row.start))", "DTEND:\(date.string(from:row.end))",
                "SUMMARY:\(escaped(row.title))",
            ]
            if !row.location.isEmpty { lines.append("LOCATION:" + escaped(row.location)) }
            if !row.note.isEmpty { lines.append("DESCRIPTION:" + escaped(row.note)) }
            if let lead = row.alert {
                lines += ["BEGIN:VALARM", "TRIGGER:-PT\(lead)M", "ACTION:DISPLAY", "DESCRIPTION:南财课表提醒", "END:VALARM"]
            }
            lines.append("END:VEVENT")
        }
        lines.append("END:VCALENDAR")
        return Data((lines.map(fold).joined(separator: "\r\n") + "\r\n").utf8)
    }

    private static func escaped(_ text: String) -> String {
        text.replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: ";", with: "\\;")
            .replacingOccurrences(of: ",", with: "\\,")
            .replacingOccurrences(of: "\r\n", with: "\\n")
            .replacingOccurrences(of: "\r", with: "\\n")
            .replacingOccurrences(of: "\n", with: "\\n")
    }
    private static func fold(_ line: String) -> String {
        var result = "", count = 0
        for scalar in line.unicodeScalars {
            let size = scalar.utf8.count
            if count + size > 75 { result += "\r\n "; count = 1 }
            result.unicodeScalars.append(scalar)
            count += size
        }
        return result
    }

    static func grades(_ grades: [JSON]) -> Data {
        func quote(_ cell: String) -> String {
            let safe = cell.trimmed.first.map { "=+-@".contains($0) } == true ? "'" + cell : cell
            return "\"" + safe.replacingOccurrences(of: "\"", with: "\"\"") + "\""
        }
        let keys = ["semester_name", "course_code", "course_name", "course_property", "credits", "grade", "grade_point"]
        let lines = grades.map { row in
            keys.map { key in
                if !row["published"].yes && (key == "grade" || key == "grade_point") {
                    return quote(key == "grade" ? "待发布" : "")
                }
                return quote(row[key].text)
            }.joined(separator: ",")
        }
        return Data(("\u{FEFF}学期,课程代码,课程,性质,学分,成绩,绩点\r\n" + lines.joined(separator: "\r\n") + "\r\n").utf8)
    }
}
