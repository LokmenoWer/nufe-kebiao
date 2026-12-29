import Foundation

/// 重叠的排课组成一组，窄列标明剩余数量；每一门都可从冲突列表打开。
struct WeekLayout {
    struct Block: Identifiable {
        let top: Int
        var bottom: Int
        var meetings: [Meeting]
        var id: String { meetings[0].id }
    }

    struct Period: Identifiable {
        let id: Int
        var start: String
        var end: String
    }

    let days: [Date]
    var columns: [Date: [Block]] = [:]
    var periods: [Period] = []
    var byTime = false

    init(agenda: Agenda, selected: Date, hideWeekend: Bool) {
        let dates = Campus.days(of: selected)
        let rows = agenda.week(of: selected)
        let hasWeekend = rows.contains { $0.course.weekday > 5 }
        days = (hideWeekend && !hasWeekend) ? Array(dates.prefix(5)) : dates
        byTime = Self.needsClock(rows)
        var places = [String: (Int, Int)]()
        if byTime {
            // 用真实的分钟边界排版。只显示有课的区间，同一小时内前后相邻的课程不折叠。
            let timed = rows.filter(\.hasTime)
            let edges = Set(timed.flatMap { [$0.course.startMinute, $0.course.endMinute].compactMap { $0 } }).sorted()
            var top = [Int: Int](), bottom = [Int: Int]()
            var latestEnd = 0
            let stops = Dictionary(grouping: timed, by: { $0.course.startMinute ?? 0 })
                .mapValues { $0.compactMap(\.course.endMinute).max() ?? 0 }
            for (a, b) in zip(edges, edges.dropFirst()) {
                latestEnd = max(latestEnd, stops[a] ?? 0)
                guard b <= latestEnd else { continue }
                let index = periods.count + 1
                periods.append(Period(id: index, start: Campus.clock(a), end: Campus.clock(b)))
                top[a] = index
                bottom[b] = index
            }
            for row in timed {
                if let a = row.course.startMinute, let b = row.course.endMinute, let first = top[a], let last = bottom[b] {
                    places[row.id] = (first, last)
                }
            }
            // 部分课程只有节次，另列一行，不猜测钟点，也不因为使用时间轴而漏掉。
            var unknown = [String: Int]()
            for row in rows where !row.hasTime {
                let label = row.course.units.or("时间待定")
                let index = unknown[label] ?? periods.count + 1
                if unknown[label] == nil {
                    periods.append(Period(id: index, start: label.replacingOccurrences(of: " ", with: ""), end: "待定"))
                    unknown[label] = index
                }
                places[row.id] = (index, index)
            }
        } else {
            let all = agenda.term.courses + rows.map(\.course)
            let last = max(10, rows.map(\.course.endUnit).max() ?? 0)
            for unit in 1...last {
                let starts = Set(all.filter { $0.startUnit == unit }.compactMap(\.startMinute))
                let ends = Set(all.filter { $0.endUnit == unit }.compactMap(\.endMinute))
                let start = starts.count == 1 ? starts.first.map(Campus.clock) ?? "" : ""
                let end = ends.count == 1 ? ends.first.map(Campus.clock) ?? "" : ""
                periods.append(Period(id: unit, start: start, end: end))
            }
            for row in rows { places[row.id] = (row.course.startUnit, row.course.endUnit) }
        }
        for date in days {
            var blocks = [Block]()
            let ordered = agenda.on(date).sorted { (places[$0.id]?.0 ?? 0) < (places[$1.id]?.0 ?? 0) }
            for meeting in ordered {
                guard let (start, end) = places[meeting.id], start >= 1, end >= start else { continue }
                if let last = blocks.indices.last, blocks[last].bottom >= start {
                    blocks[last].bottom = max(end, blocks[last].bottom)
                    blocks[last].meetings.append(meeting)
                } else {
                    blocks.append(Block(top: start, bottom: end, meetings: [meeting]))
                }
            }
            columns[date] = blocks
        }
    }

    private static func needsClock(_ rows: [Meeting]) -> Bool {
        if rows.contains(where: { $0.course.periods == nil }) { return true }
        for items in Dictionary(grouping: rows.filter(\.hasTime), by: \.day).values {
            var lastStart = 0, lastEnd = 0, lastUnit = 0
            for row in items.sorted(by: { ($0.course.startMinute ?? 0) < ($1.course.startMinute ?? 0) }) {
                let c = row.course
                guard let a = c.startMinute, let b = c.endMinute else { continue }
                if c.startUnit < lastStart || (a < lastEnd) != (c.startUnit <= lastUnit) { return true }
                lastStart = c.startUnit
                lastEnd = max(lastEnd, b)
                lastUnit = max(lastUnit, c.endUnit)
            }
        }
        return false
    }
}
