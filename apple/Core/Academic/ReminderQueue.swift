import Foundation

/// 通知中心并不提供整批提交。只重排尚未核实的条目，并把核对结果交给界面。
enum ReminderQueue {
    enum Failure: Error, Equatable {
        case denied
        case invalid(Int)
        case temporary(Int)
    }

    /// 同一轮排期仅延后核对三次。用户编辑、刷新或切换身份后丢弃，避免沿用旧内容或旧的拒收结果。
    struct FollowUp: Equatable {
        private static let delays = [5, 15, 40]
        private let step: Int
        var seconds: Int { Self.delays[step] }
        fileprivate let invalid: [String: Failure]

        fileprivate init?(after previous: FollowUp?, invalid: [String: Failure]) {
            step = (previous?.step ?? -1) + 1
            guard Self.delays.indices.contains(step) else { return nil }
            self.invalid = invalid
        }
    }

    struct Receipt: Equatable {
        /// 只交给界面已从系统核实且符合当前隐私偏好的条目。
        let scheduled: [ReminderPlan]
        var count: Int { scheduled.count }
        let missing: Int
        let obsolete: Int
        let failure: Failure?
        let followUp: FollowUp?

        var message: String? {
            if obsolete > 0 {
                let action = followUp == nil ? "请检查通知预览并重新排期。" : "将自动重试清理，请留意通知预览。"
                return "系统仍有 \(obsolete) 条旧提醒。" + action
            }
            if failure == .denied { return "本机提醒未开启。请在「通知与提醒」中允许系统通知。" }
            guard missing > 0 else { return nil }
            let detail: String
            switch failure {
            case .invalid(let code): detail = "请核对日期和内容（系统代码 \(code)）。"
            default:
                let action = followUp == nil ? "请在提醒明细中重新排期。" : "将自动核对并补排，也可在提醒明细中重新排期。"
                if case .temporary(let code) = failure {
                    detail = "系统暂未接受排期（代码 \(code)）。" + action
                } else {
                    detail = action
                }
            }
            return "有 \(missing) 条本机提醒尚未确认。" + detail
        }
    }

    private struct Delta {
        let remove: [String]
        let add: [ReminderPlan]
        let scheduled: [ReminderPlan]

        init(expected: [ReminderPlan], actual: [ReminderPlan], now: Date) {
            let wanted = expected.filter { $0.at > now }
            let byID = Dictionary(wanted.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
            var confirmed: [String: ReminderPlan] = [:]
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
                confirmed[row.id] = row
            }
            remove = expired
            add = wanted.filter { confirmed[$0.id] == nil }
            scheduled = confirmed.values.sorted { ($0.at, $0.id) < ($1.at, $1.id) }
        }
    }

    @MainActor
    static func reconcile(
        _ planned: [ReminderPlan], needsPermission: Bool, recentlyGranted: Bool = false,
        continuing previous: FollowUp? = nil, check: () throws -> Void,
        allowed: () async -> Bool, pending: () async -> [ReminderPlan],
        remove: ([String]) -> Void, add: (ReminderPlan) async throws -> Void,
        wait: (Int) async throws -> Void = { try await Task.sleep(for: .milliseconds($0)) }
    ) async throws -> Receipt {
        try check()
        var permitted = true
        if needsPermission || !planned.isEmpty { permitted = await allowed() }
        var failure: Failure? = permitted ? nil : .denied
        var rejected = previous?.invalid ?? [:]
        let target = Array(planned.prefix(ReminderPlan.capacity))
        // 首次允许后，系统可能已返回授权成功，但排期服务仍在拒收。仅这个窗口内
        // 的临时错误允许再等两次。每轮都重读系统队列，不重发已核实的条目。
        let delays = [240, 650, 1400, 2600]
        var attempts = 3
        for attempt in 0...(delays.count + 1) {
            try check()
            if attempt > 0, permitted, !target.isEmpty {
                permitted = await allowed()
                try check()
                if !permitted { failure = .denied }
            }
            let current = await pending()
            try check()
            var delta = Delta(expected: permitted ? target : [], actual: current, now: .now)
            let retry = delta.add.filter { rejected[$0.id] == nil }
            if attempt >= attempts || (retry.isEmpty && delta.remove.isEmpty) {
                // 最后一次读回时也可能刚撤权。无论写入预算是否耗尽，仍清掉旧正文。
                if !delta.remove.isEmpty {
                    remove(delta.remove)
                    let remaining = await pending()
                    try check()
                    delta = Delta(expected: permitted ? target : [], actual: remaining, now: .now)
                }
                let unconfirmed = delta.add.contains { rejected[$0.id] == nil }
                if permitted && !unconfirmed {
                    // 临时失败已恢复时，只报告仍未排入的无效记录。
                    failure = delta.add.first.flatMap { rejected[$0.id] }
                }
                let retryLater = permitted && (unconfirmed || !delta.remove.isEmpty)
                return Receipt(
                    scheduled: delta.scheduled, missing: delta.add.count, obsolete: delta.remove.count, failure: failure,
                    followUp: retryLater ? FollowUp(after: previous, invalid: rejected) : nil)
            }
            if !delta.remove.isEmpty { remove(delta.remove) }
            var interrupted = false
            var transient = false
            var consecutiveFailures = 0
            for item in retry {
                try check()
                guard item.at > .now else { continue }
                do {
                    try await add(item)
                    consecutiveFailures = 0
                } catch let error as Failure {
                    switch error {
                    case .invalid: rejected[item.id] = error
                    case .denied: failure = .denied; permitted = false; interrupted = true
                    case .temporary:
                        failure = error
                        transient = true
                        if recentlyGranted { attempts = delays.count + 1 }
                        consecutiveFailures += 1
                        // 从第三轮起，单条异常不阻塞后续有效通知。连续出错就停下本轮。
                        interrupted = attempt < 2 || consecutiveFailures >= 2
                    }
                    if interrupted { break }
                }
            }
            // 写入后立即读回。系统忙或返回不确定时给通知中心留出处理时间。
            if permitted && attempt < delays.count && (transient || (attempt == 1 && !retry.isEmpty)) {
                try check()
                try await wait(delays[attempt])
            }
        }
        throw CancellationError()
    }
}
