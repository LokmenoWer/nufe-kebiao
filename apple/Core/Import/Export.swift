import Foundation
import CryptoKit

enum ScheduleExport {
    static func calendar(agenda: Agenda, exams: [Exam], now: Date = .now) -> Data {
        let date = DateFormatter()
        date.locale = Locale(identifier: "en_US_POSIX")
        date.calendar = Calendar(identifier: .gregorian)
        date.timeZone = TimeZone(secondsFromGMT: 0)
        date.dateFormat = "yyyyMMdd'T'HHmmss'Z'"
        let stamp = date.string(from: now)
        var lines = ["BEGIN:VCALENDAR", "VERSION:2.0", "PRODID:-//NUFE Kebiao//Apple//ZH", "CALSCALE:GREGORIAN"]
        var ids = Set<String>()
        func event(_ key: String, _ title: String, _ start: Date, _ end: Date, _ location: String, _ notes: String) {
            let uid = SHA256.hash(data: Data(key.utf8)).map { String(format: "%02x", $0) }.joined()
            guard ids.insert(uid).inserted else { return }
            lines += [
                "BEGIN:VEVENT", "UID:\(uid)@nufe-kebiao", "DTSTAMP:\(stamp)",
                "DTSTART:\(date.string(from: start))", "DTEND:\(date.string(from: end))",
                "SUMMARY:\(escaped(title))", "LOCATION:\(escaped(location))",
                "DESCRIPTION:\(escaped(notes))", "END:VEVENT",
            ]
        }
        for meeting in agenda.meetings {
            guard let start = meeting.start, let end = meeting.end, end > start else { continue }
            let c = meeting.course
            let key = "\(agenda.term.id)/\(c.identity)/\(start.timeIntervalSince1970)/\(c.location)"
            event(key, c.name, start, end, c.location, [c.teachers, c.units, c.remark].joinedNonempty())
        }
        for exam in exams where exam.end > now {
            event(
                "exam/\(exam.id)/\(exam.start.timeIntervalSince1970)", "[\(exam.kind)] \(exam.name)",
                exam.start, exam.end, exam.room, exam.seat.isEmpty ? "" : "座位 \(exam.seat)")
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
