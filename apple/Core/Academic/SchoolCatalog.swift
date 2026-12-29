import Foundation

enum SchoolCatalog {
    static func turn(_ row: JSON, student: Int) -> JSON? {
        guard let id = row["id"].int, id > 0 else { return nil }
        let range = row["selectDateTimeRange"]
        let parser = DateFormatter()
        parser.calendar = Campus.calendar
        parser.locale = Locale(identifier: "en_US_POSIX")
        parser.timeZone = Campus.zone
        parser.dateFormat = "yyyy-MM-dd HH:mm:ss"
        func epoch(_ key: String) -> JSON {
            guard let date = parser.date(from: range[key].text) else { return .null }
            return .number(date.timeIntervalSince1970)
        }
        return [
            "student_id": .int(student), "id": .int(id), "name": .string(row["name"].text.or("选课批次 \(id)")),
            "start_at": epoch("startDateTime"), "end_at": epoch("endDateTime"), "start_text": row["selectDateTimeText"],
            "rules": .array(row["addRulesText"].strings.map(JSON.string)), "limit_count": row["limitCount"],
            "limit_count_known": .bool((row["limitCount"].int ?? 0) > 0),
            "virtual_wallet": .bool(row["turnMode"]["enableVirtualWallet"].yes),
        ]
    }

    static func tabs(_ options: JSON) -> [JSON] {
        let flags = options["turn"]["turnTab"]
        let types = [
            ("plan", "Plan", "方案内课程"), ("public", "PublicCourse", "公选课"), ("retake", "Retake", "重修课程"),
            ("cross", "AcrossMajor", "跨专业课程"), ("all", "AllCourse", "全部课程"),
        ]
        return types.compactMap { id, flag, fallback in
            guard flags["show" + flag + "Tab"].yes else { return nil }
            let key = flag.prefix(1).lowercased() + flag.dropFirst() + "TabName"
            return ["id": .string(id), "label": .string(flags[key].text.or(fallback))]
        }
    }

    static func planIDs(_ modules: JSON) -> Set<Int> {
        var ids = Set<Int>()
        var nodes = modules.list
        while let row = nodes.popLast() {
            ids.formUnion(row["planCourses"].list.compactMap { $0["id"].int }.filter { $0 > 0 })
            nodes.append(contentsOf: row["children"].list)
        }
        return ids
    }

    static func retakeIDs(_ courses: JSON, substitutes: Bool) -> Set<Int> {
        var ids = Set(courses.list.compactMap { $0["id"].int }.filter { $0 > 0 })
        if substitutes {
            for item in courses.list {
                let rows = item["substituteCourseProfileVms"].list
                ids.formUnion(rows.compactMap { $0["substituteCourse"]["id"].int }.filter { $0 > 0 })
            }
        }
        return ids
    }

    static func count(_ value: JSON) -> Int? {
        let text = value.text.components(separatedBy: "-").first ?? ""
        guard let value = Int(text), value >= 0 else { return nil }
        return value
    }

    static func lesson(_ row: JSON, id: Int, selected: Bool) -> JSON {
        let course = row["course"]["nameZh"].text
        let name = row["minorCourse"]["nameZh"].text.or(course.or(row["nameZh"].text))
        let teachers = row["teachers"].list.map { $0["nameZh"] }
        return [
            "id": .int(id), "code": row["code"], "name": .string(name), "course_name": .string(course),
            "credits": row["course"]["credits"], "course_pack": row["coursePackAssoc"],
            "course_id": row["course"]["id"], "time": row["dateTimePlace"]["textZh"], "campus": row["campus"]["nameZh"],
            "teachers": .array(teachers), "limit_count": row["limitCount"], "selected": .bool(selected),
            "selected_count": count(row["selectedCount"]).map(JSON.int) ?? .null,
        ]
    }
}
