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
        byTime = rows.contains { $0.course.startUnit == 0 }
        var offset = 0
        if byTime {
            offset = (rows.compactMap(\.course.startMinute).min() ?? 480) / 60
            let last = ((rows.compactMap(\.course.endMinute).max() ?? 1200) - 1) / 60
            for hour in offset...max(offset, last) {
                periods.append(Period(id: hour - offset + 1, start: Campus.clock(hour * 60), end: ""))
            }
        } else {
            let all = agenda.term.courses + rows.map(\.course)
            let last = max(10, rows.map(\.course.endUnit).max() ?? 0)
            for unit in 1...last {
                let start = all.first { $0.startUnit == unit && $0.startMinute != nil }?.startMinute
                let end = all.first { $0.endUnit == unit && $0.endMinute != nil }?.endMinute
                periods.append(Period(id: unit, start: start.map(Campus.clock) ?? "", end: end.map(Campus.clock) ?? ""))
            }
        }
        for date in days {
            var blocks: [Block] = []
            let ordered = agenda.on(date).sorted {
                byTime
                    ? ($0.course.startMinute ?? 0) < ($1.course.startMinute ?? 0)
                    : $0.course.startUnit < $1.course.startUnit
            }
            for meeting in ordered {
                let c = meeting.course
                let start = byTime ? (c.startMinute ?? 0) / 60 - offset + 1 : c.startUnit
                let end = byTime ? ((c.endMinute ?? 1) - 1) / 60 - offset + 1 : c.endUnit
                guard start >= 1, end >= start else { continue }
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
}
