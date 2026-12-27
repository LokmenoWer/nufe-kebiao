import Foundation

struct WidgetDay {
    let date: Date
    let items: [WidgetItem]

    init?(_ snapshot: WidgetSnapshot, from now: Date) {
        let today = Campus.day(now)
        guard let first = snapshot.entries.first(where: { $0.hasTime ? $0.end > now : $0.start >= today }) else {
            return nil
        }
        let start = first.currentDate
        date = start
        let range = start..<Campus.adding(1, to: start)
        let rows = snapshot.entries.filter { range.contains($0.start) }
        if rows.contains(where: { !$0.hasTime }) && rows.allSatisfy({ $0.unitRange != nil }) {
            items = rows.sorted { ($0.unitRange?.lowerBound ?? 0) < ($1.unitRange?.lowerBound ?? 0) }
        } else {
            items = rows
        }
    }

    func focus(at now: Date) -> WidgetItem? {
        items.first { $0.active(at: now) } ?? items.first { $0.hasTime && $0.end > now }
            ?? items.first { !$0.hasTime }
    }

    /// 当天排课很多时，优先保留当前和紧随的安排。余位用来显示刚结束的课。
    func visible(at now: Date, limit: Int) -> ArraySlice<WidgetItem> {
        let focus = focus(at: now)
        let first = items.firstIndex { $0.id == focus?.id } ?? 0
        let start = min(first, max(0, items.count - limit))
        return items.dropFirst(start).prefix(limit)
    }
}
