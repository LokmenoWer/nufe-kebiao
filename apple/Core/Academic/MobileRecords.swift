import Foundation

enum MobileRecords {
    static let invalid = CampusError.invalid("移动教务返回格式异常，请稍后重试。")
    static let periods = [
        (500, 540), (545, 585), (600, 640), (645, 685), (695, 735),
        (810, 850), (855, 895), (910, 950), (955, 995), (1005, 1045),
        (1110, 1150), (1160, 1200), (1210, 1250),
    ]
    private static let oldPeriods = [
        (500, 545), (555, 600), (615, 660), (670, 715), (780, 825), (835, 880),
        (895, 940), (950, 995), (1005, 1050), (1110, 1155), (1165, 1210), (1220, 1265),
    ]

    static func time(_ number: JSON) -> String {
        let digits = number.text.replacingOccurrences(of: ":", with: "")
        guard (3...4).contains(digits.count), let hhmm = Int(digits), hhmm >= 0,
            hhmm / 100 < 24, hhmm % 100 < 60
        else { return "" }
        return Campus.clock(hhmm / 100 * 60 + hhmm % 100)
    }

    static func date(_ value: JSON) -> String? {
        let text = String(value.text.prefix(10))
        return Campus.date(text).map(Campus.ymd)
    }

    static func validatesLesson(in data: JSON, student: String, lesson: Int) -> Bool {
        let tables = data["studentTableVms"].list
        guard !student.isEmpty, lesson > 0, tables.count == 1, let table = tables.first,
            table["code"].text == student, data["success"] != .bool(false)
        else { return false }
        return table["activities"].list.contains { ($0["lessonId"].int ?? $0["lesson_id"].int) == lesson }
            || table["lessonSearchVms"].list.contains { $0["id"].int == lesson }
    }

    static func classmates(_ data: JSON) throws -> JSON {
        guard data.isArray else { throw invalid }
        return [
            "classmates": .array(
                data.list.enumerated().compactMap { index, row in
                    let name = row.pick("nameZh", "name")
                    guard !name.isEmpty && name.lowercased() != "null" else { return nil }
                    return [
                        "name": .string(name), "position": .int(index + 1), "student_code": .string(row["code"].text),
                        "adminclass": .string(row["adminclass"].text),
                    ]
                })
        ]
    }

    static func courses(_ data: JSON) throws -> JSON {
        guard data.isArray else { throw invalid }
        var seen = Set<Int>()
        let courses = data.list.compactMap { row -> JSON? in
            let name = row["course"]["nameZh"].text.or(row["nameZh"].text)
            guard let id = row["id"].int, id > 0, !name.isEmpty, seen.insert(id).inserted else { return nil }
            let slots = row["schedules"].list.compactMap { slot -> JSON? in
                guard let day = date(slot["date"]) else { return nil }
                let original = date(slot["originalDate"])
                return [
                    "date": .string(day), "original_date": original == day ? .null : original.map(JSON.string) ?? .null,
                    "start": .string(time(slot["startTime"])), "end": .string(time(slot["endTime"])),
                    "room": .string(slot["room"]["nameZh"].text.or(slot["customPlace"].text)),
                    "teacher": .string(slot["teacherName"].text),
                ]
            }.sorted { ($0["date"].text, $0["start"].text) < ($1["date"].text, $1["start"].text) }
            let teachers = row["teacherAssignmentList"].list.map { JSON.string($0.text.or($0["person"]["nameZh"].text)) }
            return [
                "lesson_id": .int(id), "name": .string(name), "code": .string(row["code"].text),
                "course_type": .string(row["courseType"]["nameZh"].text),
                "credits": row["course"]["credits"].double.map(JSON.number) ?? .null,
                "student_count": row["stdCount"].int.map(JSON.int) ?? .null, "teachers": .array(teachers),
                "unpublished": .bool(row["scheduleState"].text == "unpublish"), "meetings": .array(slots),
            ]
        }
        return ["courses": .array(courses)]
    }

    static func calendar(_ terms: JSON, events: JSON, semester: Int) throws -> JSON {
        guard let term = terms.list.first(where: { $0["id"].int == semester }),
            let start = date(term["startDate"]), let end = date(term["endDate"]), start <= end,
            (1...60).contains(term["weekIndices"].list.count), events.isArray
        else { throw invalid }
        let entries = events.list.compactMap { row -> JSON? in
            let title = row.pick("nameZh", "name")
            guard !title.isEmpty, let a = date(row["startDate"]), let b = date(row["endDate"]), a <= b else { return nil }
            return ["name": .string(title), "start": .string(a), "end": .string(b)]
        }.sorted { $0["start"].text < $1["start"].text }
        return [
            "start": .string(start), "end": .string(end), "weeks": .int(term["weekIndices"].list.count),
            "sunday_first": .bool(term["weekStartOnSunday"].yes), "events": .array(entries),
        ]
    }

    static func todos(_ data: JSON) throws -> JSON {
        guard data.isArray else { throw invalid }
        return [
            "todos": .array(
                data.list.compactMap { row in
                    guard let count = row["todoCount"].int, (1...9_999_999).contains(count), !row["item"].text.isEmpty
                    else { return nil }
                    return ["name": .string(row["item"].text), "count": .int(count)]
                })
        ]
    }

    static func rooms(_ data: JSON, page: Int) throws -> JSON {
        guard data["data"].isArray, (1...1000).contains(page) else { throw invalid }
        let rows = data["data"].list
        let total = data["_page_"]["totalRows"].int ?? data["total"].int ?? data["totalRows"].int
        let result = rows.compactMap { row -> JSON? in
            guard let id = row["id"].int, id > 0, !row["nameZh"].text.isEmpty else { return nil }
            return [
                "id": .int(id), "name": row["nameZh"], "building": row["building"]["nameZh"],
                "campus": row["building"]["campus"]["nameZh"], "seats": row["seatsForLesson"],
            ]
        }
        return ["rooms": .array(result), "has_more": .bool(total.map { page * 30 < $0 } ?? (rows.count >= 30))]
    }

    private static func units(_ slot: JSON) -> (Int, Int, String, String)? {
        let begin = time(slot["startTime"]), finish = time(slot["endTime"])
        let a = slot["startUnit"].int, b = slot["endUnit"].int
        for table in [periods, oldPeriods] {
            let first = a ?? table.firstIndex { Campus.clock($0.0) == begin }.map { $0 + 1 }
            let last = b ?? table.firstIndex { Campus.clock($0.1) == finish }.map { $0 + 1 }
            guard let first, let last, first > 0, first <= last, last <= table.count else { continue }
            let start = Campus.clock(table[first - 1].0), end = Campus.clock(table[last - 1].1)
            if (begin.isEmpty || start == begin) && (finish.isEmpty || end == finish) { return (first, last, start, end) }
        }
        guard let a, let b, a > 0, b >= a, b <= 24 else { return nil }
        return (a, b, begin, finish)
    }

    static func roomSchedule(_ rows: JSON, id: Int) throws -> JSON {
        guard rows.isArray else { throw invalid }
        var slots: [JSON] = []
        var partial = false
        for row in rows.list {
            let name = row["course"]["nameZh"].text.or(row["nameZh"].text)
            for item in row["schedules"].list where item["room"]["id"].int == id {
                guard !name.isEmpty, let weekday = item["weekday"].int, (1...7).contains(weekday),
                    let week = item["weekIndex"].int, (1...60).contains(week),
                    let (a, b, start, end) = units(item)
                else { partial = true; continue }
                slots.append([
                    "courseName": .string(name), "weekday": .int(weekday), "weekIndexes": [.int(week)],
                    "startUnit": .int(a), "endUnit": .int(b), "room": item["room"]["nameZh"],
                    "startTime": .string(start), "endTime": .string(end), "teachers": [item["teacherName"]],
                ])
            }
        }
        return ["activities": .array(slots), "partial": .bool(partial)]
    }
}
