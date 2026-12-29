import Foundation

enum LessonSearchKey: Hashable, Sendable {
    case name, courseCode, code, teacher(Int)

    func params(_ query: String, page: Int) throws -> [String: String] {
        guard (1...1000).contains(page), query.trimmed.count <= 80 else { throw CampusError.invalid("页码或关键词过长。") }
        var params = ["queryPage__": "\(page),100"]
        switch self {
        case .name: if !query.trimmed.isEmpty { params["courseNameZhLike"] = query.trimmed }
        case .courseCode: params["courseCodeLike"] = query.trimmed
        case .code: params["codeLike"] = query.trimmed
        case .teacher(let id):
            guard id > 0 else { throw CampusError.invalid("请先选择教师。") }
            params["teacherAssoc"] = "\(id)"
        }
        return params
    }
}

extension AcademicParser {
    static func lesson(_ row: JSON) -> JSON {
        var names = row["teacherAssignmentList"].list.compactMap {
            $0["person"]["nameZh"].text.isEmpty ? nil : $0["person"]["nameZh"]
        }
        if names.isEmpty { names = row["teachers"].list.map { .string($0["nameZh"].text.or($0.text)) } }
        let left = row["limitCount"].int.flatMap { limit -> Int? in
            guard limit >= 0, let taken = row["stdCount"].int, taken >= 0 else { return nil }
            return limit - taken
        }
        let periods = row["requiredPeriodInfo"].fields.filter {
            ["total", "weeks", "theory", "experiment", "practice", "periodsPerWeek"].contains($0.key)
        }
        let course = row["course"]
        let schedule = row["scheduleText"]["dateTimePlacePersonText"]["textZh"].text.or(row["scheduleText"].text)
        return [
            "id": row["id"], "code": row["code"], "course_name": .string(course["nameZh"].text.or(row["nameZh"].text)),
            "name": row["nameZh"], "course_id": course["id"], "course_code": course["code"],
            "credits": course["credits"], "department": row["openDepartment"]["nameZh"],
            "course_type": row["courseType"]["nameZh"], "course_property": row["courseProperty"]["nameZh"],
            "schedule": .string(schedule), "teachers": .array(names), "periods": .object(periods),
            "selected_count": row["stdCount"], "limit_count": row["limitCount"], "remaining": left.map(JSON.int) ?? .null,
            "exam_mode": row["examMode"]["nameZh"],
        ]
    }

    static func segments(_ lesson: JSON) -> [String] {
        lesson["schedule"].text.components(separatedBy: CharacterSet(charactersIn: ";；\n\r"))
            .map(\.trimmed).filter { !$0.isEmpty }
    }

    static func activities(_ lesson: JSON) -> [JSON] {
        let pattern =
            #"^第?\s*([\d,\s，、\(\)（）单双~～至—–-]+?)\s*周\s*(?:星期|周|礼拜)\s*([一二三四五六日天1-7])\s*第?\s*(\d+)(?:\s*[~～至—–-]\s*(\d+))?\s*节(?:\s*(.*))?$"#
        return segments(lesson).compactMap { segment in
            guard let parts = segment.matches(pattern, limit: 1).first,
                let day = Int(parts[2]) ?? Campus.weekdays.firstIndex(of: parts[2] == "天" ? "日" : parts[2]).map({ $0 + 1 }),
                let start = Int(parts[3]), let end = Int(parts[4].or(parts[3])), (1...48).contains(start),
                (start...48).contains(end),
                let weeks = try? TimetableImport.weeks(parts[1]), !weeks.isEmpty
            else { return nil }
            var tail = parts[5].split(whereSeparator: \.isWhitespace).map(String.init)
            let campus = tail.first { $0.hasSuffix("校区") } ?? ""
            tail.removeAll { $0 == campus }
            let names = lesson["teachers"].strings
            let room = tail.filter { token in !names.contains { name in token == name || token.contains(name + "（") } }
            return [
                "lesson_id": lesson["id"], "courseName": lesson["course_name"], "teachers": lesson["teachers"],
                "weekday": .int(day), "startUnit": .int(start), "endUnit": .int(end),
                "weekIndexes": .array(weeks.map(JSON.int)), "room": .string(room.first ?? ""), "campus": .string(campus),
                "credits": lesson["credits"], "lessonCode": lesson["code"], "stdCount": lesson["selected_count"],
            ]
        }
    }
}

struct LessonMatch: Sendable {
    let record: JSON
    let courses: [Course]
    let uncertain: Bool
    var clear: Bool { !uncertain && !record["has_conflict"].yes }

    init(_ row: JSON, term: Term, periods: [CampusPeriod], exams: [Exam] = []) {
        let slots = AcademicParser.activities(row)
        var conflicts = Set(row["conflicts"].strings)
        var details = (try? TimetableImport.courses(.array(slots))) ?? []
        var unknown = details.isEmpty || details.count != AcademicParser.segments(row).count
        for index in details.indices {
            var slot = details[index]
            slot.startMinute = periods.first { $0.id == slot.startUnit }?.start
            slot.endMinute = periods.first { $0.id == slot.endUnit }?.end
            if slot.weeks.contains(where: { $0 > term.weeks }) { unknown = true }
            for course in term.courses
            where course.weekday == slot.weekday && !Set(course.weeks).isDisjoint(with: slot.weeks) {
                if let units = slot.periods, let other = course.periods, units.overlaps(other) {
                    conflicts.insert(course.name)
                } else if let a = slot.startMinute, let b = slot.endMinute, let x = course.startMinute,
                    let y = course.endMinute
                {
                    if a < y && x < b { conflicts.insert(course.name) }
                } else if course.periods == nil {
                    unknown = true
                }
            }
            if !exams.isEmpty {
                if let a = slot.startMinute, let b = slot.endMinute {
                    for week in slot.weeks {
                        let day = Campus.adding(slot.weekday - 1, to: term.monday(week))
                        let start = Campus.at(a, on: day), end = Campus.at(b, on: day)
                        for exam in exams where exam.start < end && start < exam.end {
                            conflicts.insert("考试 · " + exam.name)
                        }
                    }
                } else {
                    unknown = true
                }
            }
            details[index] = slot
        }
        var result = row.fields
        result["has_conflict"] = .bool(!conflicts.isEmpty || row["has_conflict"].yes)
        result["conflicts"] = .array(conflicts.sorted().map(JSON.string))
        result["uncertain"] = .bool(unknown)
        self.record = .object(result)
        uncertain = unknown
        courses = details
    }

    func matches(_ filter: String, day: Int, available: Bool, avoid: Bool) -> Bool {
        if available && (record["remaining"].int ?? 0) <= 0 { return false }
        if avoid && !clear { return false }
        if day > 0 && !courses.contains(where: { $0.weekday == day }) { return false }
        let q = filter.trimmed
        if q.isEmpty { return true }
        let fields = [
            "course_name", "name", "code", "course_code", "department", "course_type", "course_property", "exam_mode",
            "schedule",
        ]
        return (fields.map { record[$0].text } + record["teachers"].strings).contains {
            $0.localizedCaseInsensitiveContains(q)
        }
    }
}
