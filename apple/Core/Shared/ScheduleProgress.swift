import Foundation

/// 课程、考试和所有桌面视图统一采用 [开始, 结束)。只有节次的课当天不猜测下课时间。
enum SchedulePhase: Sendable {
    case upcoming, active, finished

    init(start: Date, end: Date, now: Date) {
        if end <= start {
            self = Campus.day(start) < Campus.day(now) ? .finished : .upcoming
        } else if end <= now {
            self = .finished
        } else {
            self = start <= now ? .active : .upcoming
        }
    }
}

extension Meeting {
    func phase(at now: Date) -> SchedulePhase {
        SchedulePhase(start: start ?? day, end: hasTime ? end ?? day : day, now: now)
    }
}

extension Exam {
    func phase(at now: Date) -> SchedulePhase {
        SchedulePhase(start: start, end: end, now: now)
    }

    func isPending(at now: Date) -> Bool { end > start && end > now }

    func shows(on date: Date, at now: Date) -> Bool {
        let day = Campus.day(date)
        return isPending(at: now) && (Campus.day(start) == day || (day == Campus.day(now) && start < day))
    }
}

// 有多场考试同时进行时，先显示即将交卷的一场。其余场次按开考时间排列。
extension Array where Element == WidgetItem {
    func activeExam(at now: Date) -> WidgetItem? {
        lazy.filter { $0.exam && $0.active(at: now) }.min { $0.end < $1.end }
    }
}

extension Array where Element == Exam {
    func pending(at now: Date) -> [Exam] {
        filter { $0.isPending(at: now) }.sorted {
            if $0.start <= now && $1.start <= now { return $0.end < $1.end }
            return ($0.start, $0.end) < ($1.start, $1.end)
        }
    }
}

enum FinishedLessons: String, Sendable, CaseIterable, Codable {
    case gray, hidden, original
    var title: String {
        switch self {
        case .gray: "变灰"
        case .hidden: "隐藏"
        case .original: "保留原色"
        }
    }
}

extension WidgetItem {
    func placedBefore(_ other: WidgetItem, at now: Date) -> Bool {
        if active(at: now) && other.active(at: now) { return end < other.end }
        return (start, end) < (other.start, other.end)
    }

    func phase(at now: Date) -> SchedulePhase {
        let phase = SchedulePhase(start: start, end: end, now: now)
        return cancelled && phase == .active ? .upcoming : phase
    }

    /// 课程可留作今天的进度，考试与停课仅在仍有效时展示。每个时间线条目重新判断，不能依赖 App 下次写文件。
    func visible(at now: Date, finished: FinishedLessons) -> Bool {
        if exam { return pending(at: now) }
        return (!cancelled && finished != .hidden) || pending(at: now)
    }

    func displayDay(at now: Date) -> Date {
        exam && active(at: now) ? Campus.day(now) : currentDate
    }

    func muted(at now: Date, finished: FinishedLessons) -> Bool {
        finished == .gray && phase(at: now) == .finished
    }

    func spoken(at now: Date) -> String {
        let state: String
        switch phase(at: now) {
        case .active: state = exam ? "考试中" : "上课中"
        case .finished: state = exam ? "已交卷" : "已下课"
        case .upcoming: state = ""
        }
        return [spoken, state].joinedNonempty()
    }
}

/// 进度按上课次数计算，排除考试和停课。隐藏已上完的课时，分母仍然是当天的完整课程数。
struct LessonProgress {
    let total: Int
    let completed: Int
    let active: WidgetItem?
    let next: WidgetItem?

    init(_ items: [WidgetItem], at now: Date) {
        let today = Campus.day(now)
        let lessons = items.filter { !$0.exam && !$0.cancelled && $0.currentDate == today }
        total = lessons.count
        completed = lessons.filter { !$0.pending(at: now) }.count
        active = lessons.first { $0.active(at: now) }
        next = lessons.first { $0.hasTime && $0.start > now }
    }
}
