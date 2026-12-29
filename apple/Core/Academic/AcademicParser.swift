import Foundation

extension JSON {
    // 计算学分和绩点前排除异常的负数和超大指数，避免汇总结果溢出或无法写入缓存。
    var academicNumber: Double? { double.flatMap { (0...10_000).contains($0) ? $0 : nil } }
}

enum AcademicParser {
    static func literal(_ name: String, in html: String) throws -> JSON {
        guard let literal = html.assignedLiteral(name), literal.utf8.count <= 4_194_304 else {
            throw CampusError.invalid("学校页面中缺少所需数据。")
        }
        let decoder = JSONDecoder()
        decoder.allowsJSON5 = true
        guard let value = try? decoder.decode(JSON.self, from: Data(literal.utf8)) else {
            throw CampusError.invalid("暂时无法读取教务页面内容。")
        }
        return value
    }

    static func exams(_ html: String) throws -> JSON {
        let rows = html.matches(#"(?is)<tr\b([^>]*data-finished[^>]*)>(.*?)</tr>"#)
        let display = html.range(of: #"\bisDisplaySeatNo\s*=\s*true"#, options: .regularExpression) != nil
        let seats = (try? literal("studentExamList", in: html).list) ?? []
        guard !rows.isEmpty || html.contains("studentExamList") || html.contains("暂无考试") else {
            throw CampusError.invalid("考试安排页面格式异常。")
        }
        var result: [JSON] = []
        for (index, row) in rows.enumerated() {
            let cells = row[2].matches(#"(?is)<td\b[^>]*>(.*?)</td>"#).map { $0[1] }
            guard cells.count >= 3 else { throw CampusError.invalid("考试记录缺少字段。") }
            let places = cells[0].matches(#"(?is)<span[^>]*>(.*?)</span>"#).map { $0[1].plainHTML }
            let time =
                cells[0].matches(#"(?is)class\s*=\s*['"][^'"]*\btime\b[^>]*>(.*?)</(?:div|span)>"#, limit: 1).first?[1]
                .plainHTML ?? cells[0].plainHTML
            let parts = Exam.schedule(time)
            let name = cells[1].matches(#"(?is)<span[^>]*font-weight:\s*bold[^>]*>(.*?)</span>"#, limit: 1).first?[1]
                .plainHTML
            let kind = cells[1].matches(#"(?is)class=['"][^>]*tag-span[^>]*>(.*?)</span>"#, limit: 1).first?[1].plainHTML
            let record: JSON = seats.count == rows.count ? seats[index] : .null
            let seat: JSON = display ? record : .null
            let place = JSON.array(places.map(JSON.string))
            let clock = ISO8601DateFormatter()
            clock.timeZone = Campus.calendar.timeZone
            let start = parts.map { clock.string(from: $0.0) } ?? ""
            let end = parts.map { clock.string(from: $0.1) } ?? ""
            result.append([
                "course": .string(name ?? cells[1].plainHTML), "type": .string(kind ?? "考试"),
                "time": .string(time), "start_at": .string(start), "end_at": .string(end),
                "campus": place[0], "building": place[1], "room": place[2],
                "status": .string(cells[2].plainHTML), "seat_no": seat["seatNo"], "exam_id": record["id"],
                "seat_map": seat["seatMap"],
                "finished": .bool(!row[1].matches(#"(?i)\bdata-finished\s*=\s*['"]?true\b"#, limit: 1).isEmpty),
            ])
        }
        return ["exams": .array(result)]
    }

    static func grades(_ value: JSON, semester: Int) throws -> JSON {
        let groups = value["semesterId2studentGrades"]
        guard case .object = groups, groups.fields.isEmpty || groups[String(semester)].isArray else {
            throw CampusError.invalid("未找到成绩列表。")
        }
        let rows = groups[String(semester)].list.map { row -> JSON in
            let detail = row["gradeDetail"].text
            func identifier(_ key: String) -> JSON {
                let match = detail.matches("(?i)data-\(key)\\s*=\\s*['\"]?(\\d+)", limit: 1).first
                return match.flatMap { Int($0[1]) }.map(JSON.int) ?? .null
            }
            return [
                "id": row["id"], "semester_id": .int(semester), "semester_name": row["semesterName"],
                "course_code": row["courseCode"], "lesson_code": row["lessonCode"], "course_name": row["courseName"],
                "course_property": row["courseProperty"], "credits": row["credits"], "grade": row["gaGrade"],
                "grade_point": row["gp"], "passed": row["passed"], "published": row["published"],
                "lesson_name": row["lessonName"], "course_type": row["courseType"], "course_name_en": row["courseNameEn"],
                "minor_course_name": row["minorCourseName"], "minor_course_code": row["minorCourseCode"],
                "compulsory": row["compulsory"],
                "process_available": .bool(!detail.matches(#"(?i)\bdata-process\s*=\s*['"]?true\b"#, limit: 1).isEmpty),
                "process_lesson_id": identifier("lessonId"), "process_grade_type_id": identifier("typeid"),
            ]
        }
        return ["grades": .array(rows), "stats": gradeStats(rows)]
    }

    static func gradeStats(_ grades: [JSON]) -> JSON {
        let published = grades.filter { $0["published"].yes }
        let passed = published.filter { $0["passed"].yes }
        var credits = 0.0, weighted = 0.0
        for row in published {
            if let credit = row["credits"].academicNumber, let gp = row["grade_point"].academicNumber, credit > 0 {
                credits += credit
                weighted += gp * credit
            }
        }
        let earned = passed.reduce(0.0) { $0 + ($1["credits"].academicNumber ?? 0) }
        let average: JSON = credits > 0 ? .number((weighted / credits * 1000).rounded() / 1000) : .null
        return [
            "published": .int(published.count), "passed_credits": .number(earned),
            "passed_count": .int(passed.count),
            "failed_count": .int(published.filter { $0["passed"] != .null && !$0["passed"].yes }.count),
            "total_credits": .number(published.reduce(0.0) { $0 + ($1["credits"].academicNumber ?? 0) }),
            "weighted_grade_point": average,
        ]
    }

    static func program(_ html: String) throws -> JSON {
        let model = try literal("model", in: html)
        guard model["moduleList"].isArray else { throw CampusError.invalid("未找到培养方案模块。") }
        let modules = model["moduleList"].list.map { module -> JSON in
            var seen = Set<String>()
            var courses: [JSON] = []
            func collect(_ node: JSON, depth: Int) {
                guard depth <= 24 else { return }
                let children = [
                    "children", "childrenModuleList", "childModuleList", "subModuleList", "subModules", "moduleList",
                ]
                for key in children where !node[key].list.isEmpty {
                    for child in node[key].list { collect(child, depth: depth + 1) }
                    break
                }
                let keys = ["allCourseList", "courseList", "planCourseList", "requireCourseList", "moduleCourseList"]
                guard let key = keys.first(where: { !node[$0].list.isEmpty }) else { return }
                for row in node[key].list {
                    let id = row["id"].text.or(row["code"].text + "|" + row["nameZh"].text)
                    guard seen.insert(id).inserted else { continue }
                    func status(_ key: String) -> JSON { .string(row[key]["$name"].text.or(row[key].text)) }
                    let substitutes = row["substituteCourses"].list.map { item -> JSON in
                        ["code": item["code"], "name": item["nameZh"], "credits": item["credits"]]
                    }
                    courses.append([
                        "id": row["id"], "code": row["code"], "name": row["nameZh"], "credits": row["credits"],
                        "grade": row["gradeStr"], "term": row["termsContent"],
                        "result": status("resultType"), "system_result": status("systemResultType"),
                        "final_result": status("finalResultType"),
                        "grade_point": row["gp"], "compulsory": row["compulsory"], "substitutes": .array(substitutes),
                    ])
                }
            }
            collect(module, depth: 0)
            return ["name": module["nameZh"], "courses": .array(courses)]
        }
        let fields = [
            "passedCredits", "failedCredits", "inCredits", "takingCredits", "recognizedCredits",
            "requireCredits", "requiredCredits", "planCredits", "totalCredits",
        ]
        func gap(_ node: JSON, depth: Int) -> JSON {
            guard depth < 20, !node.fields.isEmpty else { return .null }
            let courses = node["courseList"].list.map { item -> JSON in
                ["code": item["code"], "name": item["nameZh"], "credits": item["credits"]]
            }
            return [
                "name": node["nameZh"], "failed_credits": node["failedCredits"], "courses": .array(courses),
                "children": .array(node["childrenModuleList"].list.map { gap($0, depth: depth + 1) }),
            ]
        }
        let summary = model["completionSummary"].fields.filter { fields.contains($0.key) }
        return [
            "summary": .object(summary), "modules": .array(modules),
            "incomplete": gap(model["incompletePreviewModule"], depth: 0),
        ]
    }

    static func table(_ html: String) -> [[String]] {
        html.matches(#"(?is)<tr\b[^>]*>(.*?)</tr>"#).map { row in
            row[1].matches(#"(?is)<t[dh]\b[^>]*>(.*?)</t[dh]>"#).map { $0[1].plainHTML }
        }
    }

}

struct Graduation: Sendable {
    let earned: Double
    let taking: Double
    let required: Double?
    let estimate: Bool
    let knowsEarned: Bool, knowsTaking: Bool

    init(_ data: JSON) {
        let summary = data["summary"]
        knowsEarned = summary["passedCredits"].academicNumber != nil
        earned = max(0, summary["passedCredits"].academicNumber ?? 0)
        let reported = ["inCredits", "takingCredits"].compactMap { summary[$0].academicNumber }.first { $0 > 0 }
        var keys: Set<String> = []
        var inferred = 0.0
        for course in data["modules"].list.flatMap({ $0["courses"].list }) where course.studyStatus == "TAKING" {
            let key = course["id"].text.or(course["code"].text + "|" + course["name"].text)
            if keys.insert(key).inserted { inferred += max(0, course["credits"].academicNumber ?? 0) }
        }
        knowsTaking =
            reported != nil || inferred > 0 || summary["inCredits"].academicNumber == 0
            || summary["takingCredits"].academicNumber == 0
        taking = reported ?? inferred
        let explicit = ["requireCredits", "requiredCredits", "planCredits", "totalCredits"]
            .compactMap { summary[$0].academicNumber }.first { $0 > 0 }
        let gap = summary["failedCredits"].academicNumber ?? 0
        estimate = explicit == nil && gap > 0 && gap == data["incomplete"]["failed_credits"].double && earned > 0
        required = explicit ?? (estimate ? earned + gap : nil)
    }
}
