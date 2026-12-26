import Foundation

enum SelectionMode: String, CaseIterable, Sendable {
    case single, multiple, race
    var title: String {
        switch self {
        case .single: "按顺序选一门"
        case .multiple: "按顺序选多门"
        case .race: "并行提交"
        }
    }
    var detail: String {
        switch self {
        case .single: "依次尝试，选中一门即停止。"
        case .multiple: "按志愿顺序尝试，可能选中多门，受批次剩余名额限制。"
        case .race: "多个志愿同时提交，无法保证优先顺序，可能选中多门。不会自动退课。"
        }
    }
}

struct SelectionDraft: Sendable {
    var mode = SelectionMode.single
    private(set) var choices: [JSON] = []
    static let limit = 10

    var ids: [Int] { choices.compactMap { $0["id"].int } }
    var issue: String? {
        if choices.isEmpty { return "请先添加志愿。" }
        if mode == .race && choices.count < 2 { return "并行提交至少需要两个志愿。" }
        return nil
    }

    @discardableResult
    mutating func toggle(_ row: JSON) -> Bool {
        guard let id = row["id"].int, id > 0 else { return false }
        if let index = ids.firstIndex(of: id) {
            choices.remove(at: index)
            return true
        }
        guard !row["selected"].yes, !row.isCoursePack, choices.count < Self.limit else { return false }
        choices.append(row)
        return true
    }

    mutating func move(_ index: Int, by step: Int) {
        guard choices.indices.contains(index), [-1, 1].contains(step), choices.indices.contains(index + step) else {
            return
        }
        choices.swapAt(index, index + step)
    }

    func body(for turn: JSON) throws -> JSON {
        if let issue { throw CampusError.invalid(issue) }
        guard let student = turn["student_id"].int, let id = turn["id"].int, student > 0, id > 0,
            !turn["virtual_wallet"].yes, turn["start_at"].date != nil, turn["end_at"].date != nil
        else {
            throw CampusError.invalid("该批次需要在学校选课系统操作。")
        }
        return [
            "student_id": .int(student), "turn_id": .int(id), "lesson_ids": .array(ids.map(JSON.int)),
            "mode": .string(mode.rawValue), "monitor_first": false, "auto_drop": false,
        ]
    }
}

extension JSON {
    var isCoursePack: Bool {
        self["course_pack"].yes || (self["course_pack"].int ?? 0) > 0 || !self["course_pack"].fields.isEmpty
    }
    var planStatus: String {
        switch self["status"].text {
        case "scheduled": "等待执行"
        case "running": "执行中"
        case "monitoring": "监控中"
        case "success": "已成功"
        case "failed": "执行失败"
        case "cancelled": "已取消"
        case "expired": "已结束"
        default: self["status"].text.or("待确认")
        }
    }
    var hasPendingSelection: Bool {
        self["pending_lesson_id"].int != nil || !self["pending_lesson_ids"].list.isEmpty
    }
    var planLocked: Bool {
        hasPendingSelection || self["auto_drop"].yes || self["monitor_first"].yes
            || !["scheduled", "failed", "cancelled"].contains(self["status"].text)
    }
}

extension ServiceClient {
    /// 保存会替换同一批次的计划。确认后重新核对版本，避免直接覆盖在其他设备上的修改。
    func saveSelection(turn: JSON, draft: SelectionDraft, replacing existing: JSON?) async throws -> JSON {
        let payload = try draft.body(for: turn)
        let latest = try await academic(.plans)
        let previous = latest["plans"].list.first { $0["turn_id"].int == turn["id"].int }
        guard latest["plans"].isArray, previous == existing, previous?.planLocked != true else {
            throw CampusError.invalid("当前计划已变化或不能修改。请返回刷新并核对计划。")
        }
        guard let end = turn["end_at"].date, end > (latest["server_time"].date ?? .now) else {
            throw CampusError.invalid("该选课批次已结束。")
        }
        try Task.checkCancellation()
        let receipt = try await call("/api/course-selection/plans", body: payload, put: true)
        guard receipt["turn_id"].int == turn["id"].int, receipt["id"].int != nil else {
            throw CampusError.invalid("请在「我的计划」里核对保存结果。")
        }
        return receipt
    }
}
