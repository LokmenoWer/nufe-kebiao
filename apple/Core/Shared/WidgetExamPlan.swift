import Foundation

/// 只在读到的本地课表范围内检查时间重叠。未知钟点、已下课和停课不会制造误报。
struct WidgetExamPlan {
    let now: Date
    let exams: [WidgetItem]
    let lessons: [WidgetItem]
    let notice: String?

    init(_ snapshot: WidgetSnapshot, now: Date) {
        self.now = now
        notice = snapshot.notice(at: now)
        exams = snapshot.entries.filter { $0.exam && $0.pending(at: now) }.sorted {
            $0.placedBefore($1, at: now)
        }
        if let first = exams.first {
            lessons = snapshot.entries.filter {
                !$0.exam && !$0.cancelled && $0.currentDate >= first.currentDate
                    && $0.currentDate < first.end && $0.pending(at: now)
            }
        } else {
            lessons = []
        }
    }

    var focus: WidgetItem? { exams.first }
    var active: Bool { focus?.active(at: now) == true }
    var interval: ClosedRange<Date>? {
        guard let focus, active || focus.currentDate == Campus.day(now) else { return nil }
        return now...(active ? focus.end : focus.start)
    }

    var label: String {
        guard let focus else { return "暂无待考科目" }
        if active { return "距交卷" }
        let days = Campus.distance(now, focus.start)
        return days == 0 ? "距开考" : days == 1 ? "明天开考" : "还有 \(days) 天"
    }

    func overlaps(_ item: WidgetItem) -> Bool {
        guard let focus, item.id != focus.id else { return false }
        return item.hasTime && item.start < focus.end && item.end > focus.start
    }

    var overlap: WidgetItem? {
        exams.dropFirst().first(where: overlaps) ?? lessons.first(where: overlaps)
    }

    /// 大号首先保留后续考试。空间还能放下标题和至少一行时，补上当天的课，优先显示重叠安排。
    struct Section: Identifiable {
        let title: String
        let rows: [WidgetItem]
        let total: Int
        var id: String { title }
    }

    func sections(height: CGFloat) -> [Section] {
        var remaining = height
        var sections: [Section] = []
        func append(_ title: String, rows: [WidgetItem]) {
            let count = min(rows.count, Int((remaining - 32) / 44))
            guard count > 0 else { return }
            sections.append(Section(title: title, rows: Array(rows.prefix(count)), total: rows.count))
            remaining -= 32 + CGFloat(count) * 44
        }
        append("后续考试", rows: Array(exams.dropFirst()))
        let ordered = lessons.filter(overlaps) + lessons.filter { !overlaps($0) }
        append("考试当天的课", rows: ordered)
        return sections
    }
}

extension WidgetItem {
    var examTime: String {
        if Campus.day(start) != Campus.day(end) { return "\(Campus.clock(start))–次日 \(Campus.clock(end))" }
        return Campus.interval(start, end)
    }

    func examRoom(short: Bool) -> String {
        [(short ? roomCode : room).or("考场待定"), seat.map { "\($0) 号座" } ?? ""].joinedNonempty()
    }
}
