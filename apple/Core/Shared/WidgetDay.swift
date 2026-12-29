import Foundation

enum WidgetDayMode: String, CaseIterable, Sendable, Codable {
    case upcoming, today, tomorrow
    var title: String {
        switch self {
        case .upcoming: "自动"
        case .today: "今天"
        case .tomorrow: "明天"
        }
    }
}

/// 锁屏空间有限，明日和跨日预告要与今天的倒计时区分开。
struct WidgetGlance {
    let label: String
    let time: String
    let date: String
    let title: String
    let countdown: ClosedRange<Date>?

    init(_ item: WidgetItem, now: Date) {
        let active = item.active(at: now)
        let target = active ? item.end : item.start
        let today = item.displayDay(at: now) == Campus.day(now)
        date = today ? "" : Campus.relative(item.start, now: now)
        title = [item.change?.rawValue ?? (item.exam ? "考试" : ""), item.name].joinedNonempty(" ")
        if item.cancelled {
            label = "停课"
        } else if !today {
            label = Campus.distance(now, item.start) <= 2 ? date : Campus.numeric(item.start)
        } else if item.exam {
            label = active ? "交卷" : "开考"
        } else {
            label = active ? "下课" : "上课"
        }
        time = item.hasTime ? Campus.clock(target) : item.units.or("待定")
        countdown = today && item.hasTime && !item.cancelled && target > now ? now...target : nil
    }
}

struct WidgetDay {
    let date: Date
    let items: [WidgetItem]
    let note: String?

    init?(_ snapshot: WidgetSnapshot, from now: Date, mode: WidgetDayMode = .upcoming, finished: FinishedLessons = .gray) {
        let today = Campus.day(now)
        let target = mode == .tomorrow ? Campus.adding(1, to: today) : now
        let start: Date
        if mode == .today {
            start = today
        } else {
            guard
                let first = snapshot.entries.first(where: {
                    $0.pending(at: target) && (mode != .tomorrow || $0.start >= target)
                })
            else { return nil }
            start = first.displayDay(at: target)
        }
        date = start
        if start > Campus.day(target) {
            let done = snapshot.entries.contains { $0.currentDate == today && !$0.cancelled && !$0.exam }
            note = snapshot.beforeTerm(at: now) ?? (mode == .tomorrow ? "明天没课" : (done ? "今天已结束" : "今天没课"))
        } else {
            note = nil
        }
        let range = start..<Campus.adding(1, to: start)
        let rows = snapshot.entries.filter {
            range.contains($0.exam ? $0.displayDay(at: now) : $0.start)
                && (mode != .tomorrow || $0.start >= target) && $0.visible(at: target, finished: finished)
        }
        guard !rows.isEmpty else { return nil }
        if rows.contains(where: { !$0.hasTime }) && rows.allSatisfy({ $0.unitRange != nil }) {
            items = rows.sorted { ($0.unitRange?.lowerBound ?? 0) < ($1.unitRange?.lowerBound ?? 0) }
        } else {
            items = rows
        }
    }

    func focus(at now: Date) -> WidgetItem? {
        items.activeExam(at: now) ?? items.first { $0.active(at: now) }
            ?? items.first { !$0.cancelled && $0.hasTime && $0.end > now }
            ?? items.first { !$0.cancelled && !$0.hasTime && $0.pending(at: now) }
            ?? items.first { $0.cancelled && $0.pending(at: now) }
    }

    /// 当天排课很多时，优先保留当前和紧随的安排。余位用来显示刚结束的课。
    func visible(at now: Date, limit: Int) -> ArraySlice<WidgetItem> {
        let rows = items.filter { $0.visible(at: now, finished: .gray) }
        let focus = focus(at: now)
        let first = rows.firstIndex { $0.id == focus?.id } ?? rows.count
        let start = min(first, max(0, rows.count - limit))
        return rows.dropFirst(start).prefix(limit)
    }

    func remaining(at now: Date) -> [WidgetItem] {
        var remaining = items.filter { $0.pending(at: now) && !$0.cancelled }
        if let exam = remaining.activeExam(at: now), let index = remaining.firstIndex(of: exam), index > 0 {
            remaining.insert(remaining.remove(at: index), at: 0)
        }
        return remaining
    }
}
