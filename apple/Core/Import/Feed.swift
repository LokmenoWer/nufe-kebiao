import Foundation

struct FeedImport: Sendable {
    let term: Term
    let exams: [Exam]
    let status: String
    let changes: [ScheduleChange]

    init(_ json: JSON, now: Date = .now) throws {
        guard json["has_calendar"].yes else { throw CampusError.invalid("链接中没有校历。请先确认网站上的学期设置。") }
        let invalid = CampusError.invalid("未识别到完整的南财课表小组件数据。")
        let blocks = [json["week"], json["next_week"]]
        let dates = blocks.flatMap { $0["days"].list }
        guard dates.count == 14, let monday = Campus.date(blocks[0]["monday"].text),
            Campus.weekday(monday) == 1
        else { throw invalid }
        let current = blocks[0]["week"].int
        let following = blocks[1]["week"].int
        guard blocks.allSatisfy({ $0["days"].list.count == 7 && ($0["week"] == .null || $0["week"].int != nil) }),
            current.map({ (0...60).contains($0) }) != false,
            following.map({ (1...61).contains($0) }) != false
        else { throw invalid }
        if let current, let following, current + 1 != following { throw invalid }
        // 开学前服务端会返回空周次。两周都未开学时把锚点放到订阅区间之后。
        let firstWeek = current ?? following.map { $0 - 1 } ?? -1
        let anchor = Campus.adding(7 * (1 - firstWeek), to: monday)
        var courses: [Course] = []
        var changes: [ScheduleChange] = []
        for (index, value) in dates.enumerated() {
            guard let date = Campus.date(value["date"].text), date == Campus.adding(index, to: monday),
                value["lessons"].isArray
            else { throw invalid }
            let week = Campus.week(date, since: anchor)
            for item in value["lessons"].list {
                guard let start = Campus.minute(item["start"].text), let end = Campus.minute(item["end"].text),
                    start < end, !item["name"].text.isEmpty, week >= 1
                else { throw invalid }
                let units = item["units"].text.split(whereSeparator: { !$0.isNumber }).compactMap { Int($0) }
                let first = units.first ?? 0, last = units.last ?? first
                guard first >= 0, last >= first, last <= 48 else { throw invalid }
                let color = UInt32(item["color"].text.trimmingCharacters(in: CharacterSet(charactersIn: "#")), radix: 16)
                let course = Course(
                    name: item["name"].text, teachers: item["teachers"].text, room: item["room"].text,
                    weekday: Campus.weekday(date), weeks: [week], startUnit: first, endUnit: last,
                    startMinute: start, endMinute: end, remark: item["was"].text, tint: color)
                courses.append(course)
                if item["changed"].yes {
                    changes.append(
                        ScheduleChange(
                            day: date, name: course.name, before: item["was"].text,
                            after: [course.clock, course.room].joinedNonempty(),
                            destination: .init(day: date, room: course.room, start: start, end: end, units: course.periods))
                    )
                }
            }
            for cancelled in value["cancelled"].list {
                changes.append(
                    ScheduleChange(
                        day: date, name: cancelled["name"].text,
                        before: [cancelled["start"].text, cancelled["room"].text].joinedNonempty(),
                        after: "",
                        original: .init(
                            day: date, room: cancelled["room"].text,
                            start: Campus.minute(cancelled["start"].text),
                            end: Campus.minute(cancelled["end"].text))))
            }
        }
        let semester = Semester(id: json["semester_id"].int ?? 1, name: json["semester"].text.or("订阅课表"))
        self.term = Term(
            semester: semester, firstMonday: anchor, weeks: max(17, firstWeek + 1),
            courses: courses, updated: json["updated_at"].date ?? now,
            range: monday...Campus.adding(13, to: monday))
        self.exams = Exam.parse(json["next_exam"]).map { [$0] } ?? []
        self.changes = changes
        self.status = json["status"].text
    }
}

extension Exam {
    static func parse(_ row: JSON) -> Exam? {
        let name = row.pick("course", "name")
        guard !name.isEmpty else { return nil }
        let start: Date, end: Date
        if let a = instant(row["start_at"].text), let b = instant(row["end_at"].text) {
            guard b > a else { return nil }
            (start, end) = (a, b)
        } else if let range = schedule(row["time"].text, day: row["date"].text) {
            (start, end) = range
        } else {
            return nil
        }
        let building = row["building"].text, room = row["room"].text
        let location = [row["campus"].text, room.hasPrefix(building) ? "" : building, room].joinedNonempty(" ")
        return Exam(
            id: row["exam_id"].text.or("\(name)-\(Int(start.timeIntervalSince1970))"),
            name: name, start: start, end: end, room: location, seat: row["seat_no"].text,
            kind: row["type"].text.or("考试"))
    }

    private static func instant(_ text: String) -> Date? {
        if text.isEmpty { return nil }
        let parser = ISO8601DateFormatter()
        if let value = parser.date(from: text) { return value }
        parser.formatOptions.insert(.withFractionalSeconds)
        if let value = parser.date(from: text) { return value }
        guard let m = text.matches(#"^(\d{4}-\d{1,2}-\d{1,2})[ T](\d{1,2}:\d\d(?::\d\d)?)$"#, limit: 1).first,
            let date = Campus.date(m[1]), let minute = Campus.minute(m[2])
        else { return nil }
        return Campus.at(minute, on: date)
    }

    static func schedule(_ text: String, day: String = "") -> (Date, Date)? {
        let clean = text.replacingOccurrences(of: "：", with: ":")
        guard
            let range = clean.matches(#"(?<![\d:])(\d{1,2}:\d\d)(?::\d\d)?\s*[~～–—至-]\s*(\d{1,2}:\d\d)(?!\d)"#, limit: 1)
                .first,
            let first = Campus.minute(range[1]), let last = Campus.minute(range[2]), last > first
        else { return nil }
        let stamp = clean.matches(#"(\d{4})[-/.年](\d{1,2})[-/.月](\d{1,2})"#, limit: 1).first
        guard let date = Campus.date(stamp.map { Array($0.dropFirst()).joined(separator: "-") } ?? day) else { return nil }
        return (Campus.at(first, on: date), Campus.at(last, on: date))
    }
}
