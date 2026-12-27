import Foundation

/// 桌面上手动翻周只在当天有效，隔天重新跟随课程。不能翻到共享文件未覆盖的历史周或订阅区间外。
struct WidgetWeek {
    let monday: Date
    let number: Int
    let current: Date
    let last: Date
    let grid: WidgetGrid
    let reminders: [WidgetItem]
    let expired: Bool
    var sunday: Date { Campus.adding(6, to: monday) }
    var previous: Date? { monday > current ? Campus.adding(-7, to: monday) : nil }
    var following: Date? { monday < last ? Campus.adding(7, to: monday) : nil }

    init(_ snapshot: WidgetSnapshot, now: Date, selection: Date? = nil) {
        current = Campus.monday(now)
        last = Campus.monday(max(snapshot.lastDay ?? now, snapshot.entries.last?.start ?? now, now))
        let requested = selection.map(Campus.monday) ?? snapshot.suggestedMonday(now)
        monday = min(max(current, requested), last)
        number = Campus.week(monday, since: snapshot.firstMonday)
        expired = snapshot.expired
        let items = snapshot.week(now, monday: monday)
        let courses = items.filter { !$0.exam }
        // 订阅有时只提供钟点。能统一用时间时按分钟排；遇到只有节次的课，单列无节次的安排。
        let byTime = courses.contains { $0.unitRange == nil } && courses.allSatisfy(\.hasTime)
        grid = WidgetGrid(courses, monday: monday, byTime: byTime)
        reminders = items.filter { $0.exam || (!byTime && $0.unitRange == nil) }
    }
}

/// 各列共用一组分界，课程占据 [起点, 终点)。仅同一天、实际相交的安排合并。
struct WidgetGrid {
    struct Block: Identifiable {
        var id: String { items[0].id }
        let top: Int
        var bottom: Int
        var items: [WidgetItem]
    }

    struct Band: Identifiable {
        let id: Int
        let end: Int
        let label: String
        let startClock: String
        let endClock: String
        let empty: Bool
    }

    let days: [Date]
    let byTime: Bool
    let columns: [[Block]]
    let bands: [Band]
    let positions: [Int: Double]

    init(_ courses: [WidgetItem], monday: Date, byTime: Bool) {
        self.byTime = byTime
        let week = Campus.days(of: monday)
        let grouped = Dictionary(grouping: courses, by: \.currentDate)
        days = grouped.keys.contains { Campus.weekday($0) > 5 } ? week : Array(week.prefix(5))
        var boundaries = Set<Int>()
        var starts: [Int: Set<String>] = [:], ends: [Int: Set<String>] = [:]
        var placed: [[Block]] = []
        for day in days {
            var spans: [Block] = []
            for item in grouped[day] ?? [] {
                let top: Int, bottom: Int
                if byTime {
                    top = Campus.minute(item.start)
                    bottom = item.currentDate == Campus.day(item.end) ? Campus.minute(item.end) : 1440
                } else if let units = item.unitRange {
                    top = units.lowerBound
                    bottom = units.upperBound + 1
                } else {
                    continue
                }
                guard bottom > top else { continue }
                boundaries.insert(top)
                boundaries.insert(bottom)
                if item.hasTime {
                    starts[top, default: []].insert(Campus.clock(item.start))
                    ends[bottom, default: []].insert(Campus.clock(item.end))
                }
                spans.append(Block(top: top, bottom: bottom, items: [item]))
            }
            var blocks: [Block] = []
            for span in spans.sorted(by: { $0.top < $1.top }) {
                if let i = blocks.indices.last, span.top < blocks[i].bottom {
                    blocks[i].bottom = max(blocks[i].bottom, span.bottom)
                    blocks[i].items.append(contentsOf: span.items)
                } else {
                    blocks.append(span)
                }
            }
            placed.append(blocks)
        }
        columns = placed
        if !byTime && !boundaries.isEmpty {
            boundaries.formUnion([1, 6, 11])
        }
        let edges = boundaries.sorted()
        let blocks = placed.flatMap { $0 }
        var rows: [Band] = [], offsets: [Int: Double] = [:]
        var extent = 0.0
        for (a, b) in zip(edges, edges.dropFirst()) {
            let empty = !blocks.contains { $0.top <= a && b <= $0.bottom }
            let length = Double(b - a)
            offsets[a] = extent
            // 节次始终等高。纯钟点课表只压缩整周都空着的长空档。
            extent += byTime && empty ? min(length, 35) : length
            let name = byTime ? Campus.clock(a) : (b == a + 1 ? "\(a)" : "\(a)–\(b - 1)")
            rows.append(
                Band(
                    id: a, end: b, label: name,
                    startClock: starts[a]?.count == 1 ? starts[a]?.first ?? "" : "",
                    endClock: ends[b]?.count == 1 ? ends[b]?.first ?? "" : "", empty: empty))
        }
        if let end = edges.last { offsets[end] = extent }
        bands = rows
        positions = offsets.mapValues { $0 / max(extent, 1) }
    }
}

struct WeekPage: Codable, Sendable {
    let monday: Date
    let chosenOn: Date
    let firstMonday: Date

    func selected(at date: Date, in snapshot: WidgetSnapshot?) -> Date? {
        guard Campus.day(date) == Campus.day(chosenOn), firstMonday == snapshot?.firstMonday else { return nil }
        return monday
    }
}
