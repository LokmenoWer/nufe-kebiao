import Foundation

/// 系统清单的关联仅保存在当前设备上的加密课表，不随备份或小组件跨设备传递。
struct PlannerDestination: Equatable, Codable, Sendable {
    let identifier: String
    var title: String
    var enabled = true
    var lastChange: Date?
    var skipped = 0
}

struct ReminderConnection: Equatable, Codable, Sendable {
    var list: PlannerDestination
    var links: [UUID: ReminderLink] = [:]
    var recovering: Bool?
    /// 关联的系统记录改成重复事项等不受支持的类型时，不再声称仍在双向同步。
    var unsupported: Set<UUID>?
    var specialAlarms: [UUID: Date]?
    var listMissing: Bool?

    func state(of task: Assignment) -> TaskSyncState {
        guard list.enabled else { return .paused }
        if listMissing == true { return .pending }
        if unsupported?.contains(task.id) == true { return .special }
        guard let row = links[task.id], !row.pendingDelete, !row.identifier.isEmpty, row.baseline == TaskFields(task) else {
            return .pending
        }
        return .current
    }
}

enum TaskSyncState: String, Sendable {
    case current = "已同步", pending = "等待同步", special = "仅本机编辑", paused = "已暂停"

    var symbol: String {
        switch self {
        case .current: "checkmark.circle"
        case .pending: "arrow.triangle.2.circlepath"
        case .special: "exclamationmark.triangle"
        case .paused: "pause.circle"
        }
    }
}

struct ReminderLink: Equatable, Codable, Sendable {
    var identifier: String
    var externalID: String?
    var baseline: TaskFields
    var pendingDelete = false
}

struct RemovedTask: Codable, Identifiable, Hashable, Sendable {
    var id = UUID()
    var task: Assignment
    var date: Date
    var conflict = false
}

extension Notebook {
    var hasSystemSync: Bool { taskList?.list.enabled == true || courseCalendar?.list.enabled == true }

    // 只在已确认同一时刻的系统闹钟后撤销本机通知。失败或尚未写入时保留本机排期。
    var locallyNotifiedTasks: [Assignment] {
        assignments.filter { task in
            guard let alarm = task.alarm else { return false }
            if taskList?.listMissing == true { return true }
            if taskList?.unsupported?.contains(task.id) == true {
                return taskList?.specialAlarms?[task.id] != Campus.at(Campus.minute(alarm), on: alarm)
            }
            guard let link = taskList?.links[task.id], !link.pendingDelete, link.baseline.remind,
                !link.baseline.done, case .time(let date) = link.baseline.date
            else { return true }
            return Campus.at(Campus.minute(alarm), on: alarm) != date
        }
    }

    func confirmedTaskAlarms(at now: Date) -> [Assignment] {
        let local = Set(locallyNotifiedTasks.map(\.id))
        return assignments.filter { task in
            !local.contains(task.id) && task.alarm.map { $0 > now } == true
        }.sorted(by: Assignment.ordered)
    }

    /// 断开后不再用旧关联阻止本机通知。默认让相同时间的已同步闹钟留在系统。
    mutating func unlinkReminders(keepLocalAlarms: Bool, now: Date) {
        if !keepLocalAlarms {
            let system = Set(confirmedTaskAlarms(at: now).map(\.id))
            for index in assignments.indices where system.contains(assignments[index].id) {
                assignments[index].remind = false
            }
        }
        taskList = nil
    }

    mutating func removeTask(_ id: UUID, now: Date = .now) {
        guard let index = assignments.firstIndex(where: { $0.id == id }) else { return }
        let item = assignments.remove(at: index)
        if taskList?.unsupported?.contains(id) == true {
            taskList?.links[id] = nil
            taskList?.specialAlarms?[id] = nil
            taskList?.unsupported?.remove(id)
        } else {
            taskList?.links[id]?.pendingDelete = true
        }
        keepRemoved([RemovedTask(task: item, date: now)], now: now)
    }

    mutating func keepRemoved(_ new: [RemovedTask], now: Date) {
        let cutoff = Campus.adding(-30, to: now)
        let entries = new + (removedTasks ?? []).filter { $0.date > cutoff }
        removedTasks = entries.isEmpty ? nil : entries
    }

    mutating func restoreTask(_ id: UUID, now: Date = .now) {
        guard let item = removedTasks?.first(where: { $0.id == id }), item.date > Campus.adding(-30, to: now) else {
            return
        }
        var task = item.task
        if assignments.contains(where: { $0.id == task.id }) { task.id = UUID() }
        if task.alarm.map({ $0 <= now }) == true { task.remind = false }
        taskList?.links[task.id]?.pendingDelete = false
        assignments.append(task)
        removedTasks?.removeAll { $0.id == id }
    }
}

/// 仅比较双方都能表达的字段。无日期不会变成今天零点，全天不会变成闹钟。
struct TaskFields: Codable, Hashable, Sendable {
    enum Deadline: Codable, Hashable, Sendable {
        case none, day(Date), time(Date)
    }

    var title: String
    var note: String
    var date: Deadline
    var priority: TaskPriority
    var done: Bool
    var remind: Bool

    init(_ task: Assignment) {
        title = task.title
        note = task.note
        date =
            switch task.timing {
            case .undated: .none
            case .allDay: .day(Campus.day(task.due))
            case .timed: .time(Campus.at(Campus.minute(task.due), on: task.due))
            }
        priority = task.priority
        done = task.done
        remind = task.timing == .timed && task.remind
    }

    var recoveryKey: Self {
        var key = self
        // 从加密备份恢复时提醒默认关闭，首次重连应采用系统中的闹钟。
        key.remind = false
        return key
    }

    func assignment(id: UUID, preserving old: Assignment?, now: Date) -> Assignment {
        if let old, TaskFields(old) == self { return old }
        var value = old ?? Assignment(id: id, title: title, due: Campus.day(now))
        value.title = title
        value.note = note
        value.done = done
        value.priorityValue = priority == .none ? nil : priority
        value.remind = false
        switch date {
        case .none: value.dateMode = .undated
        case .day(let day): value.dateMode = .allDay; value.due = day
        case .time(let date): value.dateMode = nil; value.due = date; value.remind = remind
        }
        return value
    }

    /// 同步前后按字段合并，保留同时在一端勾选、另一端编辑的结果。
    func merging(remote: Self, since base: Self) -> (fields: Self, conflict: Bool) {
        var conflict = false
        func choose<T: Equatable>(_ key: KeyPath<Self, T>) -> T {
            let a = self[keyPath: key], b = remote[keyPath: key], before = base[keyPath: key]
            if a == before { return b }
            if b != before && a != b { conflict = true }
            return a
        }
        var result = self
        result.title = choose(\.title)
        result.note = choose(\.note)
        result.date = choose(\.date)
        result.priority = choose(\.priority)
        result.done = choose(\.done)
        if case .time = result.date {
            result.remind = choose(\.remind)
        } else {
            result.remind = false
        }
        return (result, conflict)
    }
}

struct SystemReminder: Equatable, Sendable {
    let identifier: String
    var externalID: String?
    var marker: UUID?
    // 循环事项或无法识别的日期仍占用原关联，不能当成删除或新建。
    var fields: TaskFields?
    var specialAlarm: Date?
}

struct ReminderMerge: Sendable {
    var tasks: [Assignment] = []
    var removed: [RemovedTask] = []
    var links: [UUID: ReminderLink] = [:]
    var writes: [Assignment] = []
    var deletes: [String] = []
    var skipped = 0
    var unsupported = Set<UUID>()
    var specialAlarms: [UUID: Date] = [:]

    init(local: [Assignment], remote: [SystemReminder], previous: [UUID: ReminderLink], now: Date, recovering: Bool = false)
        throws
    {
        let byID = Dictionary(grouping: remote, by: \.identifier)
        guard byID.values.allSatisfy({ $0.count == 1 }), !byID.keys.contains(""),
            local.count == Set(local.map(\.id)).count
        else { throw CampusError.invalid("待办标识重复，已停止本轮同步。") }
        let byMarker = Dictionary(grouping: remote.filter { $0.marker != nil }, by: \.marker)
        let byExternal = Dictionary(grouping: remote.filter { $0.externalID?.isEmpty == false }, by: \.externalID)
        let knownIDs = Set(local.map(\.id)).union(previous.keys)
        var used = Set<String>()
        var matches: [UUID: SystemReminder] = [:]
        // 优先使用精确的设备标识，再用清单内唯一的稳定标识恢复全量同步后改变的标识。
        func match(_ id: UUID, _ candidates: [SystemReminder]?) {
            guard matches[id] == nil, let candidates, candidates.count == 1,
                let row = candidates.first, used.insert(row.identifier).inserted
            else { return }
            matches[id] = row
        }
        for (id, link) in previous { match(id, byID[link.identifier]) }
        for (id, link) in previous { match(id, byExternal[link.externalID]) }
        for id in knownIDs { match(id, byMarker[id]) }
        if recovering {
            // 仅在用户明确选中已有清单时，对两端各自唯一、字段相同的记录去重。
            let originals = Dictionary(grouping: local.filter { matches[$0.id] == nil }, by: { TaskFields($0).recoveryKey })
            let rows = Dictionary(grouping: remote.filter { !used.contains($0.identifier) }, by: { $0.fields?.recoveryKey })
            for (fields, tasks) in originals where tasks.count == 1 { match(tasks[0].id, rows[fields]) }
        }

        func record(_ task: Assignment, remote row: SystemReminder?) {
            let fields = TaskFields(task)
            tasks.append(task)
            if fields != row?.fields { writes.append(task) }
            links[task.id] = ReminderLink(
                identifier: row?.identifier ?? "", externalID: row?.externalID, baseline: fields)
        }

        for task in local {
            let old = previous[task.id]
            guard let row = matches[task.id] else {
                if let old, !old.pendingDelete, old.baseline == TaskFields(task) {
                    removed.append(RemovedTask(task: task, date: now))
                } else {
                    record(task, remote: nil)
                }
                continue
            }
            guard let fields = row.fields else {
                tasks.append(task)
                unsupported.insert(task.id)
                specialAlarms[task.id] = row.specialAlarm
                links[task.id] = old
                continue
            }
            if recovering && old == nil {
                if fields.recoveryKey != TaskFields(task).recoveryKey {
                    removed.append(RemovedTask(task: task, date: now, conflict: true))
                }
                record(fields.assignment(id: task.id, preserving: task, now: now), remote: row)
                continue
            }
            let result = TaskFields(task).merging(remote: fields, since: old?.baseline ?? fields)
            if result.conflict {
                removed.append(
                    RemovedTask(
                        task: fields.assignment(id: task.id, preserving: task, now: now), date: now, conflict: true))
            }
            record(result.fields.assignment(id: task.id, preserving: task, now: now), remote: row)
        }
        let localIDs = Set(local.map(\.id))
        for (id, link) in previous where !localIDs.contains(id) {
            guard let row = matches[id] else { continue }
            guard let fields = row.fields else {
                unsupported.insert(id)
                links[id] = link
                continue
            }
            // 只接受显式删除。系统端刚编辑过的内容优先于旧的删除请求。
            if link.pendingDelete && fields == link.baseline {
                deletes.append(row.identifier)
            } else {
                record(fields.assignment(id: id, preserving: nil, now: now), remote: row)
            }
        }
        for row in remote where !used.contains(row.identifier) {
            guard let fields = row.fields else { continue }
            let id = row.marker.flatMap { knownIDs.contains($0) || links[$0] != nil ? nil : $0 } ?? UUID()
            record(fields.assignment(id: id, preserving: nil, now: now), remote: row)
        }
        skipped = remote.filter { $0.fields == nil }.count
    }
}
