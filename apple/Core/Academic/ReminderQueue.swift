import Foundation

/// 通知中心并不提供整批提交。只重排尚未核实的条目，并把核对结果交给界面。
enum ReminderQueue {
    enum Failure: Error, Equatable {
        case denied
        case invalid(Int)
        case temporary(Int)
    }

    struct Receipt: Equatable {
        let count: Int
        let missing: Int
        let obsolete: Int
        let failure: Failure?

        var message: String? {
            if obsolete > 0 {
                return "系统仍有 \(obsolete) 条旧提醒。请检查通知预览并重新排期。"
            }
            if failure == .denied { return "本机提醒未开启。请在「通知与提醒」中允许系统通知。" }
            guard missing > 0 else { return nil }
            let detail: String
            switch failure {
            case .invalid(let code): detail = "请核对日期和内容（系统代码 \(code)）。"
            case .temporary(let code): detail = "系统暂未接受排期（代码 \(code)）。请稍后在提醒明细中重新排期。"
            default: detail = "请在提醒明细中重新排期。"
            }
            return "有 \(missing) 条本机提醒尚未确认。" + detail
        }
    }

    private struct Delta {
        let remove: [String]
        let add: [ReminderPlan]
        let count: Int

        init(expected: [ReminderPlan], actual: [ReminderPlan], now: Date) {
            let wanted = expected.filter { $0.at > now }
            let byID = Dictionary(wanted.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
            var confirmed = Set<String>()
            var expired: [String] = []
            for row in actual where row.id.hasPrefix(ReminderPlan.prefix) {
                guard let planned = byID[row.id], planned.title == row.title, planned.body == row.body,
                    planned.target == row.target, planned.taskID == row.taskID,
                    Campus.day(planned.day) == Campus.day(row.day), abs(planned.at.timeIntervalSince(row.at)) < 1
                else {
                    // 即使 ID 相同，改为隐藏详情后也先移除旧正文，避免替换失败时继续显示详情。
                    expired.append(row.id)
                    continue
                }
                confirmed.insert(row.id)
            }
            remove = expired
            add = wanted.filter { !confirmed.contains($0.id) }
            count = confirmed.count
        }
    }

    @MainActor
    static func reconcile(
        _ planned: [ReminderPlan], needsPermission: Bool, check: () throws -> Void,
        allowed: () async -> Bool, pending: () async -> [ReminderPlan],
        remove: ([String]) -> Void, add: (ReminderPlan) async throws -> Void,
        wait: (Int) async throws -> Void = { try await Task.sleep(for: .milliseconds($0)) }
    ) async throws -> Receipt {
        try check()
        var permitted = true
        if needsPermission || !planned.isEmpty { permitted = await allowed() }
        var failure: Failure? = permitted ? nil : .denied
        var rejected = Set<String>()
        let target = Array(planned.prefix(ReminderPlan.capacity))
        for attempt in 0...3 {
            try check()
            let current = await pending()
            try check()
            let delta = Delta(expected: permitted ? target : [], actual: current, now: .now)
            let retry = delta.add.filter { !rejected.contains($0.id) }
            if attempt == 3 || (retry.isEmpty && delta.remove.isEmpty) {
                return Receipt(
                    count: delta.count, missing: delta.add.count, obsolete: delta.remove.count,
                    failure: (delta.add.isEmpty && permitted) ? nil : failure)
            }
            if !delta.remove.isEmpty { remove(delta.remove) }
            var interrupted = false
            var consecutiveFailures = 0
            for item in retry {
                try check()
                guard item.at > .now else { continue }
                do {
                    try await add(item)
                    consecutiveFailures = 0
                } catch let error as Failure {
                    failure = error
                    switch error {
                    case .invalid: rejected.insert(item.id)
                    case .denied: permitted = false; interrupted = true
                    case .temporary:
                        consecutiveFailures += 1
                        // 最后一次补排时，单条异常不阻塞后续有效通知。连续出错则停止。
                        interrupted = attempt < 2 || consecutiveFailures >= 2
                    }
                    if interrupted { break }
                }
            }
            // 写入后立即读回。系统忙或返回不确定时给通知中心留出处理时间。
            if attempt < 2 && (interrupted || attempt > 0) {
                try await wait(attempt == 0 ? 240 : 650)
            }
        }
        throw CancellationError()
    }
}
