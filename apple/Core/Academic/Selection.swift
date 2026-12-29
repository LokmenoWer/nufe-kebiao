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
    private(set) var scopes: [Int: String] = [:]
    static let limit = 10

    init(previous: JSON? = nil) {
        guard let previous, !previous.planLocked else { return }
        mode = SelectionMode(rawValue: previous["mode"].text) ?? .single
        for row in previous["lessons"].list { toggle(row) }
    }

    mutating func reconcile(_ lessons: [JSON], scope: String) {
        let rows = Dictionary(
            lessons.compactMap { lesson -> (Int, JSON)? in
                guard let id = lesson["id"].int else { return nil }
                return (id, lesson)
            }, uniquingKeysWith: { first, _ in first })
        choices = choices.map { old in
            guard let id = old["id"].int, let latest = rows[id] else { return old }
            scopes[id] = scope
            return latest
        }
    }

    var ids: [Int] { choices.compactMap { $0["id"].int } }
    var issue: String? {
        if choices.isEmpty { return "请先添加志愿。" }
        if choices.contains(where: { $0["selected"].yes || $0.isCoursePack }) { return "志愿中有已选课程或课程包，请移除后再提交。" }
        if mode == .race && choices.count < 2 { return "并行提交至少需要两个志愿。" }
        return nil
    }

    @discardableResult
    mutating func toggle(_ row: JSON, scope: String = "") -> Bool {
        guard let id = row["id"].int, id > 0 else { return false }
        if let index = ids.firstIndex(of: id) {
            choices.remove(at: index)
            scopes[id] = nil
            return true
        }
        guard !row["selected"].yes, !row.isCoursePack, choices.count < Self.limit else { return false }
        scopes[id] = scope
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
            !turn["virtual_wallet"].yes, let start = turn["start_at"].date, let end = turn["end_at"].date, start < end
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

extension JSON {
    func matchesTurn(_ turn: JSON) -> Bool {
        guard let id = turn["id"].int, let student = turn["student_id"].int else { return false }
        return self["turn_id"].int == id && self["student_id"].int == student
    }
    var canCancelSelection: Bool {
        ["scheduled", "monitoring", "failed"].contains(self["status"].text) && !hasPendingSelection
    }
    func canRunSelection(at date: Date) -> Bool {
        guard let start = self["start_at"].date, let end = self["end_at"].date else { return false }
        return start <= date && date < end && ["scheduled", "failed"].contains(self["status"].text) && !planLocked
    }
    var remainingPlaces: Int? {
        guard let limit = self["limit_count"].int, limit > 0,
            let taken = self["selected_count"].int, taken >= 0
        else { return nil }
        return max(0, limit - taken)
    }
}

extension SelectionDraft {
    func validate(_ latest: JSON, scope: String) throws {
        guard !latest["stale"].yes, latest["lessons"].isArray else { throw CampusError.invalid("课程列表已失效，请先刷新。") }
        let already = Set(latest["selected_lesson_ids"].list.compactMap(\.int))
        for old in choices {
            guard let id = old["id"].int, scopes[id] == scope else { continue }
            let name = old.pick("name", "course_name", "code")
            guard let new = latest["lessons"].list.first(where: { $0["id"].int == id }) else {
                throw CampusError.invalid("未在当前范围查到「\(name)」，请切换到包含这门课的范围核对。")
            }
            guard !already.contains(id), !new["selected"].yes, !new.isCoursePack else {
                throw CampusError.invalid("「\(name)」已选中或需到学校办理，请重新核对。")
            }
            let changed = ["name", "code", "time", "teachers", "schedule_group_id"].contains { field in
                old[field] != .null && new[field] != old[field]
            }
            if changed { throw CampusError.invalid("「\(name)」的教学安排已变化，请刷新批次并核对。") }
        }
    }
}

/// PUT 已发出但未拿到可核实的回执。回到计划列表确认前不能重发。
struct UnconfirmedPlan: LocalizedError {
    let cause: any Error
    var errorDescription: String? { "保存结果尚未确认。" + cause.localizedDescription }
}

extension JSON {
    func confirmsPlan(_ previous: JSON) -> Bool {
        guard let id = previous["id"].int, id > 0, self["id"].int == id,
            let turn = previous["turn_id"].int, self["turn_id"].int == turn,
            let student = previous["student_id"].int, self["student_id"].int == student,
            self["mode"] == previous["mode"], !self["status"].text.isEmpty
        else { return false }
        let ids = previous["lessons"].list.compactMap { $0["id"].int }
        return !ids.isEmpty && ids.count == previous["lessons"].list.count
            && self["lessons"].list.count == ids.count && self["lessons"].list.compactMap { $0["id"].int } == ids
    }

    func confirmsSave(turn: JSON, draft: SelectionDraft, replacing previous: JSON?) -> Bool {
        guard self.matchesTurn(turn), let id = self["id"].int, id > 0, previous == nil || previous?["id"].int == id,
            self["mode"].text == draft.mode.rawValue, !self["status"].text.isEmpty,
            self["auto_drop"] == .bool(false), self["monitor_first"] == .bool(false),
            self["lessons"].list.count == draft.ids.count
        else { return false }
        return self["lessons"].list.compactMap { $0["id"].int } == draft.ids
    }
}

extension ServiceClient {
    func lessonCounts(_ ids: [Int]) async throws -> (counts: [Int: Int], date: Date) {
        guard !ids.isEmpty, ids.count <= 500, Set(ids).count == ids.count, ids.allSatisfy({ $0 > 0 }) else {
            throw CampusError.invalid("课程人数查询参数异常。")
        }
        var counts: [Int: Int] = [:]
        var date = Date.now
        for offset in stride(from: 0, to: ids.count, by: 180) {
            try Task.checkCancellation()
            let slice = ids[offset..<min(offset + 180, ids.count)]
            let data = try await call(
                "/api/course-selection/lesson-counts", query: ["lesson_ids": slice.map(String.init).joined(separator: ",")])
            guard case .object = data["counts"] else { throw CampusError.invalid("人数数据缺失，请刷新课程。") }
            for id in slice {
                if let count = data["counts"]["\(id)"].int, count >= 0 { counts[id] = count }
            }
            date = data["server_time"].date ?? .now
        }
        return (counts, date)
    }

    /// 校验用户实际看过的批次、志愿和计划。所有写入只发一次，超时由用户查回执。
    func saveSelection(turn: JSON, draft: SelectionDraft, replacing existing: JSON?) async throws -> JSON {
        guard !selectionWriteInFlight else { throw CampusError.invalid("上一项选课操作还未结束。") }
        selectionWriteInFlight = true
        defer { selectionWriteInFlight = false }
        let payload = try draft.body(for: turn)
        guard let id = turn["id"].int, let student = turn["student_id"].int, existing?.planLocked != true,
            existing?.matchesTurn(turn) != false
        else { throw CampusError.invalid("该批次或计划不可更改。") }
        for scope in Set(draft.scopes.values).sorted() {
            try Task.checkCancellation()
            let fresh = try await academic(.catalog(student, id, scope))
            try draft.validate(fresh, scope: scope)
            let actual = fresh["turn"]
            guard actual["id"].int == id, actual["student_id"].int == student, !actual["virtual_wallet"].yes,
                ["name", "rules", "limit_count", "limit_count_known"].allSatisfy({ actual[$0] == turn[$0] }),
                let start = actual["start_at"].date, let end = actual["end_at"].date,
                let wasStart = turn["start_at"].date, let wasEnd = turn["end_at"].date,
                abs(start.timeIntervalSince(wasStart)) < 60, abs(end.timeIntervalSince(wasEnd)) < 60
            else {
                throw CampusError.invalid("批次信息或规则已改变，请重新打开批次核对。")
            }
            if actual["limit_count_known"].yes, let limit = actual["limit_count"].int, limit > 0,
                Set(fresh["selected_lesson_ids"].list.compactMap(\.int)).count >= limit
            {
                throw CampusError.invalid("当前批次已达到限选门数，请先核对学校已选课程。")
            }
        }
        let latest = try await academic(.plans)
        let previous = latest["plans"].list.first { $0["turn_id"].int == id }
        guard !latest["stale"].yes, latest["plans"].isArray, previous == existing else {
            throw CampusError.invalid("当前计划已变化或不能修改。请返回刷新并核对计划。")
        }
        guard let end = turn["end_at"].date, end > (latest["server_time"].date ?? .now) else {
            throw CampusError.invalid("该选课批次已结束。")
        }
        try Task.checkCancellation()
        do {
            let receipt = try await call("/api/course-selection/plans", body: payload, put: true)
            guard receipt.confirmsSave(turn: turn, draft: draft, replacing: previous) else {
                throw CampusError.invalid("保存回执与确认的志愿不一致或缺少信息。")
            }
            return receipt
        } catch {
            throw UnconfirmedPlan(cause: error)
        }
    }

    enum PlanAction { case cancel, run }
    func changePlan(_ plan: JSON, action: PlanAction) async throws -> JSON {
        guard !selectionWriteInFlight, let id = plan["id"].int, id > 0 else {
            throw CampusError.invalid("请核对计划并等待上一项操作结束。")
        }
        selectionWriteInFlight = true
        defer { selectionWriteInFlight = false }
        let data = try await academic(.plans)
        let now = data["server_time"].date ?? .now
        guard !data["stale"].yes, let current = data["plans"].list.first(where: { $0["id"].int == id }), current == plan,
            action == .cancel ? current.canCancelSelection : current.canRunSelection(at: now)
        else { throw CampusError.invalid("计划状态或可操作时间已变化，请刷新后核对。") }
        try Task.checkCancellation()
        let path = action == .cancel ? "cancel" : "run"
        let result = try await call("/api/course-selection/plans/\(id)/\(path)", body: [:])
        if action == .cancel {
            guard result["ok"].yes else { throw CampusError.invalid("未能核对取消结果，请刷新计划。") }
            let updated = try await academic(.plans)
            guard !updated["stale"].yes, let row = updated["plans"].list.first(where: { $0["id"].int == id }),
                row.confirmsPlan(plan), row["status"].text == "cancelled"
            else {
                throw CampusError.invalid("已请求取消，尚未核实结果。请刷新计划。")
            }
            return row
        }
        guard result.confirmsPlan(plan) else { throw CampusError.invalid("未取得完整执行回执，请刷新核对，勿重复提交。") }
        return result
    }
}
