import Foundation

/// 默认跟随下一项安排。多块周课表可分别选择本周和下周，翻页互不影响。
enum WidgetWeekStart: String, Codable, CaseIterable, Sendable {
    case upcoming, current, following
    var title: String {
        switch self {
        case .upcoming: "自动"
        case .current: "本周"
        case .following: "下周"
        }
    }

    func monday(for snapshot: WidgetSnapshot, now: Date) -> Date {
        switch self {
        case .upcoming: snapshot.suggestedMonday(now)
        case .current: Campus.monday(now)
        case .following: Campus.adding(7, to: Campus.monday(now))
        }
    }

    var fileName: String {
        switch self {
        case .upcoming: "WidgetWeek.json"
        case .current: "WidgetWeek-current.json"
        case .following: "WidgetWeek-following.json"
        }
    }
}

/// App 只共享布局选项。教师、考试座位、待办等字段仍由生成快照时的隐私开关控制。
struct WidgetDisplay: Codable, Equatable, Sendable {
    var scale: WidgetScale = .periods
    var day: WidgetDayMode = .upcoming
    var list = false
    var finished: FinishedLessons = .gray
    var week: WidgetWeekStart = .upcoming
    var weekends = false

    func resolved(in snapshot: WidgetSnapshot?, independent: Bool) -> Self {
        independent ? self : snapshot?.style ?? self
    }
}

enum WidgetPanel: String, CaseIterable, Identifiable, Sendable {
    case week, day, exams, tasks
    var id: Self { self }
    var title: String {
        switch self {
        case .week: "一周课表"
        case .day: "下一节课"
        case .exams: "考试倒计时"
        case .tasks: "待办"
        }
    }
    var kind: String { "wiki.nufe." + (self == .day ? "today" : rawValue) }
    var settingsLink: URL { URL(string: "nufetimetable://widgets?panel=\(rawValue)")! }

    init?(link url: URL) {
        guard url.scheme == "nufetimetable", url.host == "widgets",
            let value = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?.first(where: {
                $0.name == "panel"
            })?.value
        else { return nil }
        self.init(rawValue: value)
    }
}
