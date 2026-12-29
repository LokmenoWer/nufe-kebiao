import Foundation

/// 共享容器只保存桌面可显示的前几条未完成事项，不含备注、关联课程或系统清单标识。
struct WidgetTasks: Codable, Equatable, Sendable {
    struct Row: Codable, Equatable, Sendable, Identifiable {
        let id: UUID
        let title: String
        let due: Date?
        let allDay: Bool
        let priority: TaskPriority
        var link: URL { URL(string: "nufetimetable://tasks?task=\(id)")! }
        var deadline: Date? {
            guard let due else { return nil }
            return allDay ? Campus.adding(1, to: Campus.day(due)) : due
        }

        func overdue(_ now: Date) -> Bool { deadline.map { $0 <= now } == true }
        func label(at now: Date) -> String {
            guard let due else { return "无日期" }
            let day = Campus.relative(due, now: now)
            let when = allDay ? day : "\(day) \(Campus.clock(due))"
            return overdue(now) ? "逾期 · \(when)" : when
        }
    }

    let count: Int
    let rows: [Row]

    init(_ assignments: [Assignment]) {
        let pending = assignments.pendingTasks()
        count = pending.count
        rows = pending.prefix(8).map { item in
            Row(
                id: item.id, title: String(item.title.prefix(90)), due: item.timing == .undated ? nil : item.due,
                allDay: item.timing == .allDay, priority: item.priority)
        }
    }

    func timeline(from now: Date) -> [Date] {
        let week = Campus.adding(7, to: now)
        var moments = Set([now])
        for item in rows {
            if let end = item.deadline, end > now, end <= week { moments.insert(end) }
        }
        for i in 1...7 { moments.insert(Campus.adding(i, to: Campus.day(now))) }
        return moments.sorted()
    }
}
