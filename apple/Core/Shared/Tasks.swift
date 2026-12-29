import Foundation

enum TaskDateMode: String, Codable, CaseIterable, Sendable {
    case timed = "具体时间", allDay = "全天", undated = "无日期"
}

enum TaskPriority: Int, Codable, CaseIterable, Sendable {
    case none = 0, low = 9, medium = 5, high = 1

    init(systemValue: Int) {
        switch systemValue {
        case 1...4: self = .high
        case 5: self = .medium
        case 6...9: self = .low
        default: self = .none
        }
    }

    var label: String {
        switch self {
        case .none: "无"
        case .low: "低"
        case .medium: "中"
        case .high: "高"
        }
    }

    var symbol: String {
        switch self {
        case .none: ""
        case .low: "!"
        case .medium: "!!"
        case .high: "!!!"
        }
    }
}

struct TaskCourse: Codable, Hashable, Identifiable, Sendable {
    var term: Int
    var identity: String
    var name: String
    var id: String { "\(term)-\(identity)" }

    init(_ course: Course, term: Int) {
        self.term = term
        identity = course.identity
        name = course.name
    }
}

extension Assignment {
    // 旧版本只有按分钟设置的待办。无日期时 due 只保留编辑器上次选中的日期。
    var timing: TaskDateMode { dateMode ?? .timed }
    var priority: TaskPriority { priorityValue ?? .none }
    var day: Date? { timing == .undated ? nil : Campus.day(due) }
    var alarm: Date? { timing == .timed && remind && !done ? due : nil }
    var deadline: Date? {
        switch timing {
        case .undated: nil
        case .allDay: Campus.adding(1, to: Campus.day(due))
        case .timed: due
        }
    }
    var timeText: String { timing == .timed ? Campus.clock(due) : timing.rawValue }
    func isOverdue(at now: Date) -> Bool { !done && deadline.map { $0 <= now } == true }
    func dueText(at now: Date) -> String {
        guard let day else { return timing.rawValue }
        let text = Campus.relative(day, now: now)
        return timing == .timed ? "\(text) \(Campus.clock(due))" : text
    }
    var url: URL { URL(string: "nufetimetable://tasks?task=\(id.uuidString)")! }

    static func linkID(_ url: URL?) -> UUID? {
        guard let url, url.scheme == "nufetimetable", url.host == "tasks" else { return nil }
        let query = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems
        return query?.first { $0.name == "task" }?.value.flatMap(UUID.init(uuidString:))
    }

    static func ordered(_ lhs: Assignment, _ rhs: Assignment) -> Bool {
        if lhs.done != rhs.done { return !lhs.done }
        let a = lhs.deadline ?? .distantFuture
        let b = rhs.deadline ?? .distantFuture
        if a != b { return a < b }
        if lhs.priority != rhs.priority {
            return (lhs.priority == .none ? 10 : lhs.priority.rawValue)
                < (rhs.priority == .none ? 10 : rhs.priority.rawValue)
        }
        if lhs.title != rhs.title { return lhs.title < rhs.title }
        return lhs.id.uuidString < rhs.id.uuidString
    }
}

extension Collection where Element == Assignment {
    func pendingTasks() -> [Assignment] { filter { !$0.done }.sorted(by: Assignment.ordered) }
}
