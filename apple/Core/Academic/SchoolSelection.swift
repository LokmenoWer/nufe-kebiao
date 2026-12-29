import Foundation

/// 学校直连只浏览本人可见的批次、分类、教学班及人数。计划提交仅由用户选定的服务处理。
extension SchoolClient {
    private func selectionKey() async throws -> String {
        if let selectionSession, selectionSession.expires > .now { return selectionSession.key }
        let document = try await html("/student/for-std/course-select")
        guard let embedded = document.matches(#"/course-selection/\?token=([^'"<>\s&]+)"#, limit: 1).first?[1],
            let key = embedded.removingPercentEncoding, (100...4096).contains(key.utf8.count),
            key.wholeMatch(of: /[A-Za-z0-9_-]+\.[A-Za-z0-9_-]+\.[A-Za-z0-9_-]+/) != nil
        else {
            throw CampusError.invalid("学校未开放选课入口，或选课会话已失效。")
        }
        selectionSession = (key, Date(timeIntervalSinceNow: 600))
        return key
    }

    private func readSelection(_ path: String, query: JSON? = nil, counts: [Int] = []) async throws -> JSON {
        var parts = URLComponents()
        parts.scheme = "https"
        parts.host = School.host
        parts.path = "/course-selection-api/api/v1/student/course-select" + path
        if !counts.isEmpty {
            parts.queryItems = [URLQueryItem(name: "lessonIds", value: counts.map(String.init).joined(separator: ","))]
        }
        guard let url = parts.url, query == nil || path.hasPrefix("/query-lesson/") else { throw CampusError.unavailable }
        for attempt in 0...1 {
            try Task.checkCancellation()
            let key = try await selectionKey()
            var request = http.request(url)
            request.setValue("application/json", forHTTPHeaderField: "Accept")
            request.setValue(key, forHTTPHeaderField: "Authorization")
            if let query {
                request.httpMethod = "POST"
                request.setValue("application/json", forHTTPHeaderField: "Content-Type")
                request.httpBody = try JSONEncoder().encode(query)
            }
            let (data, response) = try await http.session().send(request)
            if [401, 403].contains(response.statusCode) {
                if selectionSession?.key == key { selectionSession = nil }
                if attempt == 0 { continue }
            }
            if response.statusCode == 429 || response.statusCode >= 500 {
                throw CampusError.schoolHTTP(response.statusCode, feature: "选课查询")
            }
            guard response.statusCode == 200 else { throw CampusError.invalid("学校选课服务暂时不可用。") }
            let envelope = try JSON.parse(data)
            guard [.null, .int(0), "0", false].contains(envelope["result"]), envelope["data"] != .null else {
                throw CampusError.invalid("学校未返回选课数据，请确认该批次的开放时间和权限。")
            }
            return envelope["data"]
        }
        throw CampusError.unavailable
    }

    func selectionTurns() async throws -> JSON {
        let students = try await readSelection("/students")
        guard students.isArray else { throw CampusError.invalid("学校未返回选课身份列表。") }
        var turns: [JSON] = []
        for profile in students.list.prefix(10) {
            guard let id = profile["id"].int, id > 0 else { continue }
            let data = try await readSelection("/open-turns/\(id)")
            guard data.isArray else { throw CampusError.invalid("批次列表格式异常。") }
            turns += data.list.compactMap { SchoolCatalog.turn($0, student: id) }
        }
        return ["turns": .array(turns), "server_time": .number(Date.now.timeIntervalSince1970)]
    }

    func selectionCatalog(student: Int, turn: Int, category: String) async throws -> JSON {
        guard student > 0, turn > 0 else { throw CampusError.invalid("批次信息异常。") }
        let suffix = "/\(turn)/\(student)"
        let options = try await readSelection("/\(student)/turn/\(turn)/select")
        guard let semester = options["semester"]["id"].int, semester > 0 else {
            throw CampusError.invalid("学校未返回本批次学期。")
        }
        let choices = try await readSelection("/selected-lessons" + suffix)
        guard choices.isArray else { throw CampusError.invalid("无法核实已选课程。") }
        let selected = Set(choices.list.compactMap { $0["id"].int })
        let tabs = SchoolCatalog.tabs(options)
        let active = category.isEmpty ? (tabs.first?["id"].text ?? "default") : category
        guard tabs.contains(where: { $0["id"].text == active }) || (tabs.isEmpty && active == "default") else {
            throw CampusError.invalid("本批次未开放该课程分类。")
        }
        var params: [String: JSON] = [
            "turnId": .int(turn), "studentId": .int(student), "semesterId": .int(semester),
            "pageNo": 1, "pageSize": 500, "canSelect": 1,
        ]
        var courseFilter: Set<Int>?
        switch active {
        case "public": params["flag"] = "PUBLIC"
        case "cross":
            params["inProgram"] = false
            let plan = try await readSelection("/major-plan" + suffix)
            if let id = plan["programId"].int { params["programId"] = .int(id) }
        case "plan", "retake":
            if active == "plan" {
                let plan = try await readSelection("/major-plan" + suffix)
                courseFilter = SchoolCatalog.planIDs(plan["courseModules"])
            } else {
                let courses = try await readSelection("/repaired-courses" + suffix)
                courseFilter = SchoolCatalog.retakeIDs(courses, substitutes: options["substituteCourseRetake"].yes)
            }
        default: break
        }
        var truncated = false
        var empty = false
        if let filter = courseFilter {
            let plain = try await readSelection("/simplest-lessons/\(turn)")
            if plain.list.contains(where: { $0["courseId"].int != nil }) {
                let matched = plain.list.compactMap { row in
                    filter.contains(row["courseId"].int ?? -1) ? row["id"].int : nil
                }
                empty = matched.isEmpty
                truncated = matched.count > 500
                params["ids"] = .array(matched.prefix(500).map(JSON.int))
                courseFilter = nil
            } else {
                empty = filter.isEmpty
            }
        }
        if params["ids"] == nil && !["public", "cross"].contains(active), let campus = options["campusId"].int, campus > 0 {
            params["campusId"] = .int(campus)
        }
        let response: JSON =
            empty ? ["lessons": []] : try await readSelection("/query-lesson/\(student)/\(turn)", query: .object(params))
        guard let rows = ["lessons", "lessonList", "rows", "list"].map({ response[$0] }).first(where: \.isArray) else {
            throw CampusError.invalid("未读取到选课教学班。")
        }
        var seen = Set<Int>()
        var lessons = rows.list.prefix(500).compactMap { row -> JSON? in
            if let courseFilter, !courseFilter.contains(row["course"]["id"].int ?? -1) { return nil }
            guard let id = row["id"].int, id > 0, seen.insert(id).inserted else { return nil }
            return SchoolCatalog.lesson(row, id: id, selected: selected.contains(id))
        }
        for start in stride(from: 0, to: lessons.count, by: 200) {
            let range = start..<min(start + 200, lessons.count)
            let ids = lessons[range].compactMap { $0["id"].int }
            guard let values = try? await readSelection("/std-count", counts: ids) else { continue }
            for index in range {
                var item = lessons[index].fields
                if let count = SchoolCatalog.count(values[lessons[index]["id"].text]) {
                    item["selected_count"] = .int(count)
                }
                lessons[index] = .object(item)
            }
        }
        try Task.checkCancellation()
        let total = response["pageInfo"]["totalRows"].int ?? rows.list.count
        return [
            "lessons": .array(lessons), "tabs": .array(tabs), "active_scope": .string(active),
            "semester_name": options["semester"]["nameZh"], "semester_id": .int(semester), "total": .int(total),
            "selected_lesson_ids": .array(lessons.filter { $0["selected"].yes }.map { $0["id"] }),
            "truncated": .bool(truncated || total > min(500, rows.list.count)),
        ]
    }
}
