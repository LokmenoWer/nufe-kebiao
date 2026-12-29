import Foundation

extension AcademicCache {
    /// 上次向服务读取的时间与教务数据生成的时间可能不同，尤其在服务器回退到缓存时。
    var sourceDate: Date { value["fetched_at"].date ?? date }
    var stale: Bool { value["stale"].yes }
    func canReuse(at now: Date = .now, interval: TimeInterval = 300) -> Bool {
        let age = now.timeIntervalSince(date)
        return !stale && age >= 0 && age < interval
    }
}

extension AcademicRequest {
    /// 拒绝错学期和缺少列表的成功响应，避免把接口错误误报成零条或清空日历。
    func validate(_ response: JSON) throws {
        func require(_ ok: Bool) throws {
            guard ok else { throw CampusError.invalid("返回的数据格式异常，已保留本机记录。请稍后重试。") }
        }
        switch self {
        case .grades(let expected), .textbooks(let expected), .lessons(let expected, _, _, _, _, _),
            .courses(let expected), .calendar(let expected), .classTable(let expected, _), .roomTable(let expected, _):
            if let id = response["semester_id"].int ?? response["semester"]["id"].int, id != expected {
                throw CampusError.invalid("返回记录的学期与所选学期不一致，已保留原记录。")
            }
        default: break
        }
        let lists: [String]
        switch self {
        case .exams: lists = ["exams"]
        case .grades: lists = ["grades"]
        case .trend: lists = ["trend"]
        case .process: lists = ["rows", "titles"]
        case .notices: lists = ["notices"]
        case .todos: lists = ["todos"]
        case .courses: lists = ["courses"]
        case .calendar: lists = ["events"]
        case .classmates: lists = ["classmates"]
        case .program: lists = ["modules"]
        case .otherExams:
            try require(["arrangements", "scores", "signups"].contains { response[$0].isArray })
            return
        case .textbooks: lists = ["textbooks"]
        case .studentInfo:
            guard case .object = response["fields"] else { return try require(false) }
            return
        case .rooms, .free: lists = ["rooms"]
        case .roomOptions: lists = ["campuses", "units"]
        case .lessons: lists = ["lessons"]
        case .catalog(let student, let turn, let scope):
            if response["turn"] != .null {
                try require(response["turn"]["id"].int == turn && response["turn"]["student_id"].int == student)
            }
            if !scope.isEmpty && !response["active_scope"].text.isEmpty {
                try require(response["active_scope"].text == scope)
            }
            lists = ["lessons"]
        case .teachers: lists = ["teachers"]
        case .classes: lists = ["adminclasses"]
        case .roomTable, .classTable: lists = ["activities"]
        case .turns: lists = ["turns"]
        case .plans: lists = ["plans"]
        case .refreshLog: return try require(response.isArray)
        }
        for key in lists { try require(response[key].isArray) }
    }
}

extension Notebook {
    /// 未读提醒中的平台消息不一定支持回写，单独记录已在本机查看的项。
    static func noticeKey(_ row: JSON) -> String? {
        guard !row["force_confirm"].yes else { return nil }
        var parts = [row["kind"].text, row["id"].text, row["send_time"].text]
        if row["id"].text.isEmpty {
            guard !row["title"].text.isEmpty || !row["content"].text.isEmpty else { return nil }
            parts.append(row["title"].text)
            parts.append(row["content"].text)
        }
        return parts.joined(separator: "|")
    }

    func isRead(_ row: JSON) -> Bool {
        row["read"].yes || Self.noticeKey(row).map { localNoticeReads?.contains($0) == true } == true
    }

    mutating func markNotice(_ row: JSON, onServer: Bool) {
        guard let key = Self.noticeKey(row) else { return }
        if !onServer {
            var keys = localNoticeReads ?? []
            if !keys.insert(key).inserted { keys.remove(key) }
            localNoticeReads = keys
            return
        }
        guard var entry = cache["notices"] else { return }
        var fields = entry.value.fields
        let rows = entry.value["notices"].list.map { item -> JSON in
            guard Self.noticeKey(item) == key else { return item }
            var values = item.fields
            values["read"] = true
            return .object(values)
        }
        fields["notices"] = .array(rows)
        fields["unread"] = .int(rows.filter { !$0["read"].yes }.count)
        entry.value = .object(fields)
        cache["notices"] = entry
    }
}

extension Connection {
    func sessionChanged(_ newer: Connection) -> Bool {
        switch (self, newer) {
        case (.school(let old), .school(let next)): old.cookies != next.cookies
        case (.web(let old), .web(let next)): old.cookies != next.cookies || old.csrf != next.csrf
        default: false
        }
    }
}
