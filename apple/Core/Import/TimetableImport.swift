import Foundation

struct Student: Codable, Sendable, Equatable {
    var name = ""
    var code = ""
}

struct ImportedTerm: Sendable {
    var term: Term
    var student: Student
    var semesters: [Semester]
}

enum TimetableImport {
    static func weeks(_ expression: String) throws -> [Int] {
        var value = expression.filter { !$0.isWhitespace && $0 != "第" && $0 != "周" }
        for (from, to) in [("（", "("), ("）", ")"), ("，、；;", ","), ("～~—–至", "-")] {
            for character in from { value = value.replacingOccurrences(of: String(character), with: to) }
        }
        value = value.replacingOccurrences(of: #"([单双])(?=,|$)"#, with: "($1)", options: .regularExpression)
        func parity(_ part: inout String) -> Int? {
            guard part.hasSuffix("(单)") || part.hasSuffix("(双)") else { return nil }
            let n = part.hasSuffix("(单)") ? 1 : 0
            part.removeLast(3)
            return n
        }
        let global = value.filter { $0 == "(" }.count == 1 ? parity(&value) : nil
        var result: Set<Int> = []
        for item in value.components(separatedBy: ",") {
            var part = item
            let p = parity(&part) ?? global
            let ends = part.components(separatedBy: "-")
            guard ends.count <= 2, let lower = Int(ends[0]), let upper = Int(ends.last ?? ""),
                lower >= 1, upper <= 60, lower <= upper
            else {
                throw CampusError.invalid("无法识别周次，请使用 1–60 之间的节段，例如 1-8,10-16(单)。")
            }
            for w in lower...upper where p == nil || w % 2 == p { result.insert(w) }
        }
        guard !result.isEmpty else { throw CampusError.invalid("排课周次为空，请核对单双周。") }
        return result.sorted()
    }

    static func semesterList(_ value: JSON) -> [Semester] {
        var ids = Set<Int>()
        return value.list.compactMap {
            guard let id = $0["id"].int, (1...2_000_000).contains(id), ids.insert(id).inserted else { return nil }
            return Semester(id: id, name: $0.pick("name", "nameZh").or("\(id)"))
        }
    }

    static func filePayload(_ file: JSON) throws -> JSON {
        let value = file["activities"].isArray ? file : file["timetable"]
        guard value["activities"].isArray else { throw CampusError.invalid("未找到排课列表，请使用导出的课表 JSON 或加密备份。") }
        return value
    }

    private static func instructors(_ values: JSON) -> String {
        Set(
            values.list.map { teacher in
                let raw = teacher.text.or(teacher.pick("name", "teacherName", "nameZh"))
                return String(raw.prefix { $0 != "(" && $0 != "（" }).trimmed
            }
        ).sorted().joinedNonempty("、")
    }

    private static func waiting(_ data: JSON) -> [UnscheduledCourse]? {
        var seen = Set<UnscheduledCourse>()
        let result = data.list.compactMap { row -> UnscheduledCourse? in
            let reason: String
            if (row["weekday"].int ?? 0) == 0 {
                reason = "上课日未定"
            } else if (row["startUnit"].int ?? 0) == 0
                && (Campus.minute(row["startTime"].text) == nil || Campus.minute(row["endTime"].text) == nil)
            {
                reason = "节次未定"
            } else if row["weekIndexes"].list.isEmpty && row["weeksStr"].text.isEmpty {
                reason = "教学周未定"
            } else {
                return nil
            }
            let indices = row["weekIndexes"].list
            let supplied = indices.compactMap(\.int)
            var knownWeeks: [Int]?
            if indices.isEmpty {
                knownWeeks = try? weeks(row["weeksStr"].text)
            } else if indices.count == supplied.count && supplied.allSatisfy({ (1...60).contains($0) }) {
                knownWeeks = Set(supplied).sorted()
            }
            let location = [row["campus"].text, row.pick("room", "building")].joinedNonempty(" ")
            let value = UnscheduledCourse(
                name: row["courseName"].text, code: row["lessonCode"].text,
                teachers: instructors(row["teachers"]), lessonID: row["lessonId"].int ?? row["lesson_id"].int,
                reason: reason, weekday: row["weekday"].int.flatMap { (1...7).contains($0) ? $0 : nil },
                weeks: knownWeeks, startUnit: row["startUnit"].int, endUnit: row["endUnit"].int,
                startMinute: Campus.minute(row["startTime"].text), endMinute: Campus.minute(row["endTime"].text),
                location: location.isEmpty ? nil : location)
            return seen.insert(value).inserted ? value : nil
        }
        return result.isEmpty ? nil : result
    }

    static func courses(_ value: JSON, counts: [Int: Int] = [:], remarks: [Int: String] = [:]) throws -> [Course] {
        guard case .array(let rows) = value, rows.count <= 2_000 else {
            throw CampusError.invalid("缺少排课列表或条目过多。")
        }
        var courses: [Course] = []
        var starts: [Int: Set<Int>] = [:], ends: [Int: Set<Int>] = [:]
        var total = 0
        for (index, row) in rows.enumerated() {
            let malformed = CampusError.invalid("第 \(index + 1) 条排课格式不正确。")
            let name = row["courseName"].text
            guard !name.isEmpty, name.count <= 300, row.fields["weekday"] != nil, row.fields["startUnit"] != nil else {
                throw malformed
            }
            if row["weekday"] == .null { continue }
            guard let day = row["weekday"].int, let first = (row["startUnit"] == .null ? 0 : row["startUnit"].int),
                (0...7).contains(day), (0...48).contains(first)
            else { throw malformed }
            if day == 0 { continue }
            if first == 0 && (Campus.minute(row["startTime"].text) == nil || Campus.minute(row["endTime"].text) == nil) {
                continue
            }
            let last = first == 0 || row["endUnit"] == .null ? first : row["endUnit"].int ?? -1
            guard (first...48).contains(last) else { throw malformed }
            let values = row["weekIndexes"]
            guard values == .null || values.isArray else { throw malformed }
            let terms: [Int]
            if !values.list.isEmpty {
                terms = try Set(
                    values.list.map { item -> Int in
                        guard let n = item.int, (1...60).contains(n) else { throw malformed }
                        return n
                    }
                ).sorted()
            } else if !row["weeksStr"].text.isEmpty {
                terms = try weeks(row["weeksStr"].text)
            } else if values.isArray {
                continue
            } else {
                throw malformed
            }
            total += terms.count
            guard total <= 12_000 else { throw CampusError.invalid("课次数量异常，请检查文件。") }
            let teacherValues = row["teachers"]
            guard teacherValues == .null || teacherValues.isArray else { throw malformed }
            let teachers = instructors(teacherValues)
            let lesson = row["lessonId"].int ?? row["lesson_id"].int
            let start = Campus.minute(row["startTime"].text), end = Campus.minute(row["endTime"].text)
            if let start { starts[first, default: []].insert(start) }
            if let end { ends[last, default: []].insert(end) }
            let note = row.pick("remark", "scheduleRemark", "activityRemark").or(lesson.flatMap { remarks[$0] } ?? "")
            let course = Course(
                name: name, teachers: teachers, room: row.pick("room", "building"),
                campus: row["campus"].text, weekday: day, weeks: terms,
                startUnit: first, endUnit: last, startMinute: start, endMinute: end,
                lessonID: lesson, code: row["lessonCode"].text,
                studentCount: row["stdCount"].int ?? lesson.flatMap { counts[$0] },
                credits: row["credits"].text, remark: note)
            courses.append(course)
        }
        // 只用同一份课表中实际出现过的节次边界补缺。未知时间仍保留节次，跳过定时提醒。
        for i in courses.indices {
            let c = courses[i]
            if c.startMinute == nil, let choices = starts[c.startUnit], choices.count == 1 {
                courses[i].startMinute = choices.first
            }
            if c.endMinute == nil, let choices = ends[c.endUnit], choices.count == 1 {
                courses[i].endMinute = choices.first
            }
            if let start = courses[i].startMinute, let end = courses[i].endMinute, end <= start {
                throw CampusError.invalid("「\(c.name)」的结束时间早于或等于开始时间。")
            }
        }
        return courses
    }

    /// 服务端暂缺校历时只沿用同一学期的本机设置，防止跨学期后整张课表错位。
    static func service(_ data: JSON, monday: Date?, previous: Term?) throws -> ImportedTerm {
        let same = previous?.id == data["semester_id"].int
        let fallback = monday ?? (same ? previous?.firstMonday : nil)
        let declared = Campus.date(data["week1_monday"].text)
        let valid = declared.map { Campus.weekday($0) == 1 } == true
        return try timetable(data, monday: valid ? nil : fallback)
    }

    static func timetable(_ data: JSON, monday: Date? = nil, now: Date = .now) throws -> ImportedTerm {
        guard let id = data["semester_id"].int, (1...2_000_000).contains(id) else {
            throw CampusError.invalid("未找到有效的学期编号。请选择南财课表导出的 JSON 文件。")
        }
        let name = data["semester_name"].text.or("\(id)")
        let parsed = try courses(data["activities"])
        let calendar = data["week1_monday"].text
        let first = monday ?? Campus.date(calendar) ?? (calendar.isEmpty ? override(name, id: id) : nil)
        guard let first, Campus.weekday(first) == 1 else { throw CampusError.missingCalendar(name) }
        let declared = data["weeks"].int.flatMap { (1...60).contains($0) ? $0 : nil }
        let term = Term(
            semester: Semester(id: id, name: name), firstMonday: Campus.day(first),
            weeks: max(declared ?? 17, parsed.flatMap(\.weeks).max() ?? 1),
            courses: parsed, updated: min(now, data["fetched_at"].date ?? now), unscheduled: waiting(data["activities"]))
        let student = data["student"]
        return ImportedTerm(
            term: term, student: Student(name: student["name"].text, code: student["code"].text),
            semesters: semesterList(data["semesters"]))
    }

    static func override(_ name: String, id: Int) -> Date? {
        guard let url = Bundle.main.url(forResource: "semesters", withExtension: "json"),
            let data = try? Data(contentsOf: url), let value = try? JSON.parse(data)
        else { return nil }
        return Campus.date(value.pick(name, "\(id)"))
    }

    static func school(
        page: SchoolPage, semester: Semester, printData: JSON, detail: JSON,
        monday: Date? = nil, remarks: [Int: String] = [:], now: Date = .now
    ) throws -> ImportedTerm {
        guard printData.fields["success"] == nil || printData["success"].yes,
            [JSON.null, false, ""].contains(printData["error"]),
            let table = printData["studentTableVms"].list.first,
            detail["id"] == .null || detail["id"].int == semester.id
        else {
            throw CampusError.invalid("学校未返回当前学生的课表或学期不一致。")
        }
        var counts: [Int: Int] = [:]
        for lesson in table["lessonSearchVms"].list + table["arrangedLessonSearchVms"].list {
            if let key = lesson["id"].int ?? lesson["lessonId"].int, let n = lesson["stdCount"].int, n >= 0 {
                counts[key] = n
            }
        }
        let rows = try courses(table["activities"], counts: counts, remarks: remarks)
        let begin = Campus.date(String(detail.pick("startDate", "beginDate", "startOn", "start").prefix(10)))
        guard let first = override(semester.name, id: semester.id) ?? begin.map(Campus.monday) ?? monday,
            Campus.weekday(first) == 1
        else { throw CampusError.missingCalendar(semester.name) }
        let length = Campus.date(String(detail["endDate"].text.prefix(10))).map { Campus.week($0, since: first) }
        let weeks = max(length.flatMap { (1...60).contains($0) ? $0 : nil } ?? 17, rows.flatMap(\.weeks).max() ?? 1)
        let term = Term(
            semester: semester, firstMonday: first, weeks: weeks, courses: rows, updated: now,
            unscheduled: waiting(table["activities"]))
        return ImportedTerm(
            term: term, student: Student(name: table["name"].text, code: table["code"].text),
            semesters: page.semesters)
    }
}
