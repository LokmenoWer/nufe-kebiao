@preconcurrency import EventKit
import Foundation

enum SystemArea: String, CaseIterable, Identifiable {
    case reminders = "提醒事项", calendar = "日历"
    var id: Self { self }
    var entity: EKEntityType { self == .reminders ? .reminder : .event }
    var title: String { self == .reminders ? "南财课表 · 待办" : "南财课表 · 课程与考试" }
    var status: EKAuthorizationStatus { EKEventStore.authorizationStatus(for: entity) }
    var authorized: Bool { status == .fullAccess }
    // 请求成功的回调与类方法的状态可能不同步。仅本次会话明确获准，
    // 且新的 EventKit 连接也能读到对应可写来源时，才认可这次授权。
    // 拒绝、受限、仅写入或尚未请求过时均不可用，授权结果不落盘。
    func hasAccess(afterGrant granted: Bool) -> Bool {
        switch status {
        case .fullAccess: return true
        case .notDetermined where granted:
            let fresh = EKEventStore()
            let readable = fresh.calendars(for: entity).contains { $0.allowsContentModifications }
            let current = status
            return current == .fullAccess || (current == .notDetermined && readable)
        default: return false
        }
    }

    var canRequest: Bool {
        switch status {
        case .notDetermined, .writeOnly: true
        default: false
        }
    }
    var permissionError: CampusError {
        if canRequest { return .invalid("需要“\(rawValue)”的完全访问权限。授权后可继续同步。") }
        return .invalid("请在系统设置中允许南财课表完全访问“\(rawValue)”。")
    }
    var unavailable: MissingPlannerDestination { MissingPlannerDestination(area: self) }

    func dedicatedName(_ name: String) -> Bool {
        if name == title { return true }
        let suffix = name.dropFirst(title.count + 1)
        return name.hasPrefix(title + " ") && !suffix.isEmpty && suffix.allSatisfy(\.isNumber)
    }
}

struct MissingPlannerDestination: LocalizedError {
    let area: SystemArea
    var missing = false
    var errorDescription: String? {
        "找不到原\(area == .reminders ? "清单" : "日历")，或已变为只读。请检查系统账户。原有本机记录已保留。"
    }
}

struct ExistingTaskList: Identifiable {
    var destination: PlannerDestination
    var account: String
    var id: String { destination.identifier }
}

@MainActor
final class PlannerStore {
    private var store = EKEventStore()
    private var confirmed = Set<SystemArea>()
    private(set) lazy var calendarWriter = CalendarWriter()

    private func hasAccess(_ area: SystemArea) -> Bool {
        let access = area.hasAccess(afterGrant: confirmed.contains(area))
        if !access || area.status != .notDetermined { confirmed.remove(area) }
        return access
    }

    func authorize(_ area: SystemArea) async throws {
        if hasAccess(area) { return }
        switch area.status {
        case .fullAccess: return
        case .notDetermined, .writeOnly: break
        default: throw area.permissionError
        }

        // 另一类数据可能已建立连接。分开申请权限，防止复用先前的授权状态。
        let request = EKEventStore()
        let allowed: Bool
        switch area {
        case .reminders: allowed = try await request.requestFullAccessToReminders()
        case .calendar: allowed = try await request.requestFullAccessToEvents()
        }
        try Task.checkCancellation()
        guard allowed else { throw area.permissionError }
        // 先用获准的实例建立新的读取会话，避免沿用授权前缓存的空列表。
        store.reset()
        store = request
        store.reset()
        for attempt in 0..<8 {
            if area.hasAccess(afterGrant: allowed) {
                let waiting = area.status == .notDetermined
                if waiting { confirmed.insert(area) }
                if area == .calendar { calendarWriter = CalendarWriter(granted: waiting) }
                return
            }
            let status = area.status
            if status == .denied || status == .restricted { throw area.permissionError }
            if attempt < 7 { try await Task.sleep(for: .milliseconds(180)) }
        }
        throw CampusError.invalid("系统已同意访问“\(area.rawValue)”，暂未找到可写的系统账户。请检查账户后重试。")
    }

    func existingTaskLists() throws -> [ExistingTaskList] {
        guard hasAccess(.reminders) else { throw SystemArea.reminders.permissionError }
        reset()
        return store.calendars(for: .reminder).compactMap { list in
            let title = list.title
            guard list.allowsContentModifications, SystemArea.reminders.dedicatedName(title) else { return nil }
            return ExistingTaskList(
                destination: PlannerDestination(identifier: list.calendarIdentifier, title: title),
                account: list.source?.title ?? "")
        }.sorted { $0.destination.title < $1.destination.title }
    }

    func create(_ area: SystemArea) throws -> PlannerDestination {
        guard hasAccess(area) else { throw area.permissionError }
        let existing = store.calendars(for: area.entity)
        let preferred = area == .reminders ? store.defaultCalendarForNewReminders() : store.defaultCalendarForNewEvents
        guard
            let source = preferred?.source ?? existing.first(where: \.allowsContentModifications)?.source
                ?? store.sources.first(where: { $0.sourceType == .local })
        else { throw CampusError.invalid("请先在系统“\(area.rawValue)”中启用可写的账户，再回来连接。") }
        let calendar = EKCalendar(for: area.entity, eventStore: store)
        calendar.source = source
        var title = area.title
        var index = 1
        while existing.contains(where: { $0.title == title }) {
            index += 1
            title = "\(area.title) \(index)"
        }
        calendar.title = title
        calendar.cgColor = CGColor(red: 0.09, green: 0.51, blue: 0.50, alpha: 1)
        try store.saveCalendar(calendar, commit: true)
        return PlannerDestination(identifier: calendar.calendarIdentifier, title: title)
    }

    func destination(_ target: PlannerDestination, area: SystemArea) throws -> EKCalendar {
        guard hasAccess(area) else { throw area.permissionError }
        return try store.writableCalendar(target, area: area)
    }

    // 前台恢复后同一个 store 可能仍然返回旧对象。每轮批量修改独立提交，轮次间不保留 EK 对象。
    func reset() { store.reset() }

    func fetch(_ target: PlannerDestination) async throws -> [SystemReminder] {
        reset()
        let list = try destination(target, area: .reminders)
        let predicate = store.predicateForReminders(in: [list])
        let values: [SystemReminder]? = await withCheckedContinuation { continuation in
            _ = store.fetchReminders(matching: predicate) { items in
                continuation.resume(returning: items?.map(SystemReminder.init))
            }
        }
        try Task.checkCancellation()
        _ = try destination(target, area: .reminders)
        guard let values else { throw CampusError.invalid("暂时无法读取提醒事项，请稍后重试。") }
        return values
    }

    func apply(_ merge: inout ReminderMerge, to target: PlannerDestination, original: [SystemReminder]) throws {
        let list = try destination(target, area: .reminders)
        guard !merge.writes.isEmpty || !merge.deletes.isEmpty else { return }
        let snapshot = Dictionary(uniqueKeysWithValues: original.map { ($0.identifier, $0) })
        func existing(_ identifier: String) throws -> EKReminder {
            guard let row = store.calendarItem(withIdentifier: identifier) as? EKReminder,
                row.calendar.calendarIdentifier == target.identifier,
                let prior = snapshot[identifier], prior.fields != nil, SystemReminder(row).fields == prior.fields
            else { throw CampusError.invalid("系统待办刚刚发生变化，请重新同步。") }
            return row
        }
        var written: [UUID: EKReminder] = [:]
        for task in merge.writes {
            guard let link = merge.links[task.id] else { continue }
            let item: EKReminder
            if link.identifier.isEmpty {
                item = EKReminder(eventStore: store)
                item.calendar = list
                item.url = task.url
            } else {
                item = try existing(link.identifier)
            }
            item.apply(link.baseline, previous: snapshot[link.identifier]?.fields)
            try store.save(item, commit: false)
            written[task.id] = item
        }
        for id in merge.deletes { try store.remove(existing(id), commit: false) }
        try store.commit()
        for (id, item) in written {
            merge.links[id]?.identifier = item.calendarItemIdentifier
            merge.links[id]?.externalID = item.calendarItemExternalIdentifier
        }
    }

}

private extension SystemReminder {
    init(_ item: EKReminder) {
        identifier = item.calendarItemIdentifier
        externalID = item.calendarItemExternalIdentifier
        marker = Assignment.linkID(item.url)
        let title = item.title ?? ""
        var value = Assignment(title: title, due: .distantPast, note: item.notes ?? "", done: item.isCompleted)
        value.priorityValue = TaskPriority(systemValue: item.priority)
        if let components = item.dueDateComponents {
            var calendar = Campus.calendar
            if components.hour != nil { calendar.timeZone = components.timeZone ?? Campus.zone }
            var date = components
            date.calendar = calendar
            date.timeZone = calendar.timeZone
            guard date.year != nil, date.month != nil, date.day != nil, let due = calendar.date(from: date) else {
                fields = nil
                return
            }
            value.due = due
            if components.hour == nil { value.dateMode = .allDay }
            value.remind = item.alarms?.contains { $0.isDueAlarm(at: due) } == true
        } else {
            value.dateMode = .undated
        }
        if item.hasRecurrenceRules || title.trimmed.isEmpty {
            fields = nil
            specialAlarm = value.alarm.map { Campus.at(Campus.minute($0), on: $0) }
        } else {
            fields = TaskFields(value)
        }
    }
}

private extension EKAlarm {
    func isDueAlarm(at date: Date) -> Bool {
        guard structuredLocation == nil, proximity == .none else { return false }
        if let absoluteDate { return abs(absoluteDate.timeIntervalSince(date)) < 60 }
        return relativeOffset == 0
    }
}

private extension EKReminder {
    func apply(_ value: TaskFields, previous: TaskFields?) {
        if value.title != previous?.title { title = value.title }
        if value.note != previous?.note { notes = value.note.isEmpty ? nil : value.note }
        if value.priority != previous?.priority { priority = value.priority.rawValue }
        if value.date != previous?.date || value.remind != previous?.remind {
            if case .time(let old) = previous?.date {
                for alarm in alarms ?? [] where alarm.isDueAlarm(at: old) { removeAlarm(alarm) }
            }
            if value.date != previous?.date {
                var components: DateComponents?
                switch value.date {
                case .none: break
                case .day(let day):
                    components = Campus.calendar.dateComponents([.year, .month, .day], from: day)
                case .time(let date):
                    components = Campus.calendar.dateComponents([.year, .month, .day, .hour, .minute], from: date)
                    components?.timeZone = Campus.zone
                }
                components?.calendar = Campus.calendar
                startDateComponents = components
                dueDateComponents = components
            }
            if value.remind, case .time(let date) = value.date {
                addAlarm(EKAlarm(absoluteDate: date))
            }
        }
        if value.done != isCompleted { isCompleted = value.done }
    }
}

private extension EKEventStore {
    func writableCalendar(_ target: PlannerDestination, area: SystemArea) throws -> EKCalendar {
        guard let list = calendar(withIdentifier: target.identifier) else {
            throw MissingPlannerDestination(area: area, missing: true)
        }
        guard list.allowsContentModifications,
            list.allowedEntityTypes.contains(area == .reminders ? .reminder : .event)
        else { throw area.unavailable }
        return list
    }

}

struct ExistingSchedule: Identifiable, Sendable {
    let connection: CalendarConnection
    let account: String
    let first: String
    var id: String { connection.list.identifier + "/" + connection.owner.uuidString }
    var label: String {
        [connection.list.title, account, "可接回 \(connection.events.count) 项"].joinedNonempty()
    }
}

private extension EKEvent {
    var reference: CalendarReference {
        CalendarReference(identifier: calendarItemIdentifier, end: endDate, externalID: calendarItemExternalIdentifier)
    }
}

/// 整学期的 EventKit 批量查询与提交不占用界面线程，只有值类型的计划和结果跨越隔离边界。
actor CalendarWriter {
    private let store = EKEventStore()
    private let granted: Bool

    init(granted: Bool = false) { self.granted = granted }

    /// 仅查询有本地排课的时间段和用户确认的专用日历。跨段的日程按系统标识去重。
    private func published(in list: EKCalendar, plan: CalendarPlan, now: Date) throws -> [String: EKEvent] {
        var result: [String: EKEvent] = [:]
        guard var start = plan.desired.values.map(\.start).min(), let end = plan.desired.values.map(\.end).max()
        else { return result }
        start = min(start, now)
        while start < end {
            try Task.checkCancellation()
            let until = min(end, Campus.adding(1000, to: start))
            guard until > start else { throw CampusError.invalid("日程日期范围无效。") }
            let query = store.predicateForEvents(withStart: start, end: until, calendars: [list])
            for item in store.events(matching: query) where item.endDate > now {
                if CalendarEntry.reference(item.url) != nil { result[item.calendarItemIdentifier] = item }
            }
            start = until
        }
        return result
    }

    /// 退出或换机后，不从任何备份继承写权限。要用户选择同名专用日历，并逐项核对来源、课次和名称。
    func schedules(for book: Notebook, lessons: Bool, exams: Bool, now: Date) throws -> [ExistingSchedule] {
        guard SystemArea.calendar.hasAccess(afterGrant: granted) else { throw SystemArea.calendar.permissionError }
        store.reset()
        defer { store.reset() }
        var choices: [ExistingSchedule] = []
        let prototype = CalendarConnection(
            list: PlannerDestination(identifier: "", title: ""), lessons: lessons, exams: exams)
        let plan = CalendarPlan(book: book, connection: prototype, now: now)
        guard !plan.desired.isEmpty else {
            throw CampusError.invalid("没有可核对的未来日程。请先更新常用学期或勾选要接回的安排。")
        }
        for list in store.calendars(for: .event)
        where list.allowsContentModifications
            && SystemArea.calendar.dedicatedName(list.title)
        {
            let items = try published(in: list, plan: plan, now: now)
            var matches: [UUID: [String: CalendarReference]] = [:]
            var invalid = Set<UUID>()
            for item in items.values {
                guard let label = CalendarEntry.reference(item.url), let entry = plan.desired[label.key] else { continue }
                if entry.title != item.title || item.hasRecurrenceRules || matches[label.owner]?[label.key] != nil {
                    invalid.insert(label.owner)
                    continue
                }
                matches[label.owner, default: [:]][label.key] = item.reference
            }
            for (owner, events) in matches where !invalid.contains(owner) {
                guard let item = events.keys.compactMap({ plan.desired[$0] }).min(by: { $0.start < $1.start }) else {
                    continue
                }
                let link = CalendarConnection(
                    list: PlannerDestination(identifier: list.calendarIdentifier, title: list.title),
                    owner: owner, lessons: lessons, exams: exams, events: events)
                choices.append(
                    ExistingSchedule(
                        connection: link, account: list.source?.title ?? "",
                        first: [Campus.stamp(item.start), item.title].joinedNonempty()))
            }
        }
        return choices.sorted { ($0.label, $0.id) < ($1.label, $1.id) }
    }

    func writeCalendar(_ book: Notebook, connection: CalendarConnection, now: Date) throws -> CalendarConnection {
        try Task.checkCancellation()
        store.reset()
        defer { store.reset() }
        guard SystemArea.calendar.hasAccess(afterGrant: granted) else { throw SystemArea.calendar.permissionError }
        let list = try store.writableCalendar(connection.list, area: .calendar)
        let plan = CalendarPlan(book: book, connection: connection, now: now)
        var lookup: [String: [EKEvent]] = [:]
        for item in try published(in: list, plan: plan, now: now).values {
            if let key = CalendarEntry.ownedKey(item.url, owner: connection.owner) { lookup[key, default: []].append(item) }
        }
        let conflict = CampusError.invalid("日历中有日程重复或无法核对来源。请检查专用日历，暂未覆盖或重复写入。")
        func linked(_ key: String, editing: Bool) throws -> EKEvent? {
            let old = connection.events[key]
            var match: EKEvent?
            if let old, old.end > now {
                // 系统重建本机数据库后，旧的本地编号可能失效。只有外部编号和专用日历仍一致时才核对来源。
                if let direct = lookup[key]?.first(where: { $0.calendarItemIdentifier == old.identifier })
                    ?? store.calendarItem(withIdentifier: old.identifier) as? EKEvent,
                    direct.calendar.calendarIdentifier == list.calendarIdentifier
                {
                    match = direct
                } else if let external = old.externalID, !external.isEmpty {
                    let candidates = store.calendarItems(withExternalIdentifier: external)
                        .compactMap { $0 as? EKEvent }
                        .filter {
                            $0.calendar.calendarIdentifier == list.calendarIdentifier
                                && CalendarEntry.ownedKey($0.url, owner: connection.owner) == key
                        }
                    if candidates.count > 1 { throw conflict }
                    match = candidates.first
                }
            }
            if let match {
                guard match.endDate > now else { return nil }
                guard !match.hasRecurrenceRules, CalendarEntry.ownedKey(match.url, owner: connection.owner) == key else {
                    if editing { throw conflict }
                    return nil
                }
                return match
            }
            // 删除时严格限制到有历史关联的本机或外部编号，不接管同链接的手动副本。
            guard editing, let rows = lookup[key] else { return nil }
            guard rows.count == 1, let item = rows.first, !item.hasRecurrenceRules else { throw conflict }
            return item
        }
        var changed = false
        var saved: [String: EKEvent] = [:]
        for (key, entry) in plan.desired {
            try Task.checkCancellation()
            let item = try linked(key, editing: true) ?? EKEvent(eventStore: store)
            if item.calendar == nil { item.calendar = list }
            if item.title != entry.title || item.location ?? "" != entry.location || item.startDate != entry.start
                || item.endDate != entry.end || item.url != entry.url || item.isAllDay
            {
                item.title = entry.title
                item.location = entry.location.isEmpty ? nil : entry.location
                item.isAllDay = false
                item.timeZone = Campus.zone
                item.startDate = entry.start
                item.endDate = entry.end
                item.url = entry.url
                try store.save(item, span: .thisEvent, commit: false)
                changed = true
            }
            saved[key] = item
        }
        for key in plan.obsolete.keys {
            try Task.checkCancellation()
            guard let item = try linked(key, editing: false), item.endDate > now else { continue }
            try store.remove(item, span: .thisEvent, commit: false)
            changed = true
        }
        try Task.checkCancellation()
        if changed { try store.commit() }
        var result = connection
        result.list.title = list.title
        result.list.skipped = plan.skipped
        result.events = saved.mapValues(\.reference)
        for (key, value) in plan.desired { result.events[key]?.published = value }
        if changed || result != connection || connection.list.lastChange == nil { result.list.lastChange = now }
        return result
    }
}
