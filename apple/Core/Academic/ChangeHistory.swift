import Foundation

struct ChangeEntry: Identifiable, Codable, Sendable {
    var change: ScheduleChange
    var recorded: Date
    var id: String { change.id }
}

extension TermBook {
    private var log: [ChangeEntry] {
        recentChanges ?? changes.map { ChangeEntry(change: $0, recorded: changedAt ?? term.updated) }
    }

    /// 旧存档只含未读项。迁移后分别保留发现时间，避免一次新同步让整批旧提醒延期。
    mutating func registerChanges(_ incoming: [ScheduleChange], now: Date) {
        guard !incoming.isEmpty || !changes.isEmpty || recentChanges?.isEmpty == false else { return }
        var unique = Set<String>()
        let additions = incoming.map { ChangeEntry(change: $0, recorded: now) }
        let limit = Campus.adding(-7, to: now)
        recentChanges = (additions + log).filter { row in row.recorded >= limit && unique.insert(row.id).inserted }
        changedAt = recentChanges?.first?.recorded
    }

    func history(at now: Date) -> [ChangeEntry] {
        let limit = Campus.adding(-7, to: now)
        return log.filter { $0.recorded >= limit }
    }

    mutating func markRead(_ id: String? = nil) {
        if recentChanges == nil { recentChanges = log }
        if let id { changes.removeAll { $0.id == id } } else { changes.removeAll() }
    }

    func hasExpiredChanges(at now: Date) -> Bool {
        guard let oldest = log.last else { return false }
        return oldest.recorded < Campus.adding(-7, to: now)
    }

    mutating func expireChanges(at now: Date) {
        guard hasExpiredChanges(at: now) else { return }
        registerChanges([], now: now)
        let ids = Set(log.map(\.id))
        changes.removeAll { !ids.contains($0.id) }
    }
}

extension ScheduleChange {
    /// 新调整沿用了上一条的目标课次，或已经撤销停课。旧详情在历史中保留，不再标成当前状态。
    func replaces(_ previous: ScheduleChange) -> Bool {
        if id == previous.id { return true }
        guard name == previous.name else { return false }
        if let original, let prior = previous.destination, original == prior { return true }
        if previous.after.isEmpty, let prior = previous.original, let destination {
            return prior.day == destination.day && prior.start == destination.start && prior.units == destination.units
        }
        return false
    }
}
