import Foundation

/// 独立于学业缓存。只在更新失败时供浏览，不能用来判断能否提交或执行。
struct SelectionPreview: Codable, Sendable {
    private struct Catalog: Codable, Sendable {
        let student: Int
        let turn: Int
        let scope: String
        let data: AcademicCache
    }

    let owner: UUID
    let source: SourceKind
    private(set) var overview: AcademicCache?
    private var catalogs: [Catalog] = []
    static let overviewAge: TimeInterval = 7 * 86_400
    static let catalogAge: TimeInterval = 86_400
    static let limit = 6

    init(owner: UUID, source: SourceKind) {
        self.owner = owner
        self.source = source
    }

    var count: Int { catalogs.count + (overview == nil ? 0 : 1) }

    mutating func prune(at now: Date) {
        if overview?.canReuse(at: now, interval: Self.overviewAge) != true { overview = nil }
        catalogs.removeAll { !$0.data.canReuse(at: now, interval: Self.catalogAge) }
    }

    func local(_ request: AcademicRequest, now: Date) -> JSON? {
        let entry: AcademicCache?
        switch request {
        case .turns:
            guard overview?.canReuse(at: now, interval: Self.overviewAge) == true else { return nil }
            entry = overview
        case .catalog(let student, let turn, let scope):
            entry =
                catalogs.first {
                    $0.student == student && $0.turn == turn && $0.scope == scope
                        && $0.data.canReuse(at: now, interval: Self.catalogAge)
                }?.data
        default: return nil
        }
        guard let entry else { return nil }
        var fields = entry.value.fields
        fields["stale"] = true
        fields["preview_time"] = .number(entry.date.timeIntervalSince1970)
        return .object(fields)
    }

    mutating func store(_ request: AcademicRequest, value: JSON, now: Date) {
        guard !value["stale"].yes, (try? request.validate(value)) != nil else { return }
        prune(at: now)

        // 白名单只取界面展示所需的标量，避免存入登录票据、选课请求、回执和计划。
        func copy(_ data: JSON, keys: [String]) -> [String: JSON] {
            var result: [String: JSON] = [:]
            for key in keys {
                switch data[key] {
                case .number, .bool: result[key] = data[key]
                case .string(let text): result[key] = .string(String(text.prefix(320)))
                default: break
                }
            }
            return result
        }
        switch request {
        case .turns:
            let rows = value["turns"].list
            guard rows.count <= 300 else { return }
            let turns: [JSON] = rows.map { row in
                .object(
                    copy(
                        row,
                        keys: [
                            "student_id", "id", "name", "start_at", "end_at", "start_text", "limit_count",
                            "limit_count_known", "virtual_wallet",
                        ]))
            }
            overview = AcademicCache(value: ["turns": .array(turns)], date: now)
        case .catalog(let student, let turn, let scope):
            guard scope.utf8.count <= 80 else { return }
            var data = copy(value, keys: ["active_scope", "semester_name", "semester_id", "total", "truncated"])
            let rows = value["lessons"].list
            var lessons: [JSON] = []
            for row in rows.prefix(500) {
                var lesson = copy(
                    row,
                    keys: [
                        "id", "name", "course_name", "campus", "time", "code", "credits",
                        "limit_count", "selected_count", "selected",
                    ])
                lesson["teachers"] = .array(row["teachers"].strings.prefix(12).map { .string(String($0.prefix(50))) })
                lesson["course_pack"] = .bool(row.isCoursePack)
                lessons.append(.object(lesson))
            }
            data["lessons"] = .array(lessons)
            if rows.count > lessons.count { data["truncated"] = true }
            data["tabs"] = .array(value["tabs"].list.prefix(24).map { .object(copy($0, keys: ["id", "label"])) })
            guard let bytes = try? JSONEncoder().encode(data), bytes.count <= 640_000 else { return }
            let entry = AcademicCache(value: .object(data), date: now)
            catalogs.removeAll { $0.student == student && $0.turn == turn && $0.scope == scope }
            catalogs.insert(Catalog(student: student, turn: turn, scope: scope, data: entry), at: 0)
            if catalogs.count > Self.limit { catalogs.removeLast(catalogs.count - Self.limit) }
        default: break
        }
    }
}

extension AcademicRequest {
    var isSelectionList: Bool {
        switch self {
        case .turns, .catalog: true
        default: false
        }
    }
}

extension Notebook {
    mutating func keepSelectionPreview(_ request: AcademicRequest, result: JSON, now: Date = .now) {
        guard preferences.selectionOffline, request.isSelectionList, !result["stale"].yes else { return }
        if selectionPreview?.owner != id || selectionPreview?.source != kind {
            selectionPreview = SelectionPreview(owner: id, source: kind)
        }
        selectionPreview?.store(request, value: result, now: now)
    }

    func selectionFallback(for request: AcademicRequest, now: Date = .now) -> JSON? {
        guard preferences.selectionOffline, let preview = selectionPreview, preview.owner == id, preview.source == kind
        else { return nil }
        return preview.local(request, now: now)
    }
}

struct SelectionWindow: Equatable, Sendable {
    let name: String
    let opens: Date?
    let closes: Date?

    init(_ turn: JSON) {
        name = turn["name"].text.or("选课批次")
        opens = turn["start_at"].date
        closes = turn["end_at"].date
    }

    func milestones(after date: Date) -> [SelectionMilestone] {
        guard let opens, let closes, closes > opens else { return [] }
        return [
            SelectionMilestone(opening: true, date: opens, name: name),
            SelectionMilestone(opening: false, date: closes, name: name),
        ].filter { $0.date > date }
    }

    func status(at date: Date) -> String {
        if let closes, closes <= date { return "已结束" }
        guard let opens, let closes, closes > opens else { return "时间待核对" }
        return date < opens ? "未开始" : "开放中"
    }
}

struct SelectionMilestone: Identifiable, Equatable, Sendable {
    let opening: Bool
    var title: String { opening ? "开始选课" : "选课截止" }
    let date: Date
    let name: String
    var id: Date { date }
}

/// 批次检查只保存比对时间窗所需的数据，不含课程、志愿、姓名或学校访问令牌。
struct SelectionCheck: Codable, Equatable, Sendable {
    struct Window: Codable, Hashable, Sendable {
        let id: Int
        let start: Date?
        let end: Date?
    }
    let checked: Date
    let windows: Set<Window>

    init?(_ data: JSON, at now: Date) {
        guard !data["stale"].yes, data["turns"].isArray, data["turns"].list.count <= 300 else { return nil }
        var result = Set<Window>()
        for row in data["turns"].list {
            guard let id = row["id"].int, id > 0 else { return nil }
            let start = row["start_at"].date
            let end = row["end_at"].date
            if let start, let end, end <= start { return nil }
            result.insert(Window(id: id, start: start, end: end))
        }
        checked = now
        windows = result
    }

    func changed(from previous: Self?, at now: Date) -> Bool {
        guard let previous, previous.checked <= checked else { return false }
        func remaining(_ item: Window) -> Bool { (item.end ?? .distantFuture) > now }
        return windows.filter(remaining) != previous.windows.filter(remaining)
    }
}
