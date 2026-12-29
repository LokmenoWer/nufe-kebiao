import Foundation

enum WidgetScale: String, CaseIterable, Sendable, Codable {
    case periods, duration
    var title: String { self == .periods ? "按节次" : "按时长铺满" }
}

/// 桌面上手动翻周只在当天有效，隔天重新跟随课程。不能翻到共享文件未覆盖的历史周或订阅区间外。
struct WidgetWeek {
    let monday: Date
    let number: Int
    let title: String
    let current: Date
    let last: Date
    let grid: WidgetGrid
    let reminders: [WidgetItem]
    let notice: String?
    let countdown: String?
    let empty: String
    let hasChanges: Bool
    let live: WidgetItem?
    let finished: FinishedLessons
    let progress: LessonProgress
    var sunday: Date { Campus.adding(6, to: monday) }
    var previous: Date? { monday > current ? Campus.adding(-7, to: monday) : nil }
    var following: Date? { monday < last ? Campus.adding(7, to: monday) : nil }

    init(
        _ snapshot: WidgetSnapshot, now: Date, selection: Date? = nil, scale: WidgetScale = .periods,
        finished: FinishedLessons = .gray, weekStart: WidgetWeekStart = .upcoming, weekends: Bool = false
    ) {
        current = Campus.monday(now)
        let preferred = weekStart.monday(for: snapshot, now: now)
        last = Campus.monday(max(snapshot.lastDay ?? now, snapshot.entries.last?.start ?? now, now, preferred))
        let requested = selection.map(Campus.monday) ?? preferred
        monday = min(max(current, requested), last)
        number = Campus.week(monday, since: snapshot.firstMonday)
        title = monday > (snapshot.lastDay ?? .distantFuture) || number < 1 ? "一周课表" : "第 \(number) 周"
        notice = snapshot.notice(at: now)
        countdown = snapshot.beforeTerm(at: now)
        self.finished = finished
        let all = snapshot.week(now, monday: monday)
        progress = LessonProgress(all, at: now)
        let items = finished == .hidden ? all.filter { $0.pending(at: now) } : all
        if !all.isEmpty && items.isEmpty {
            empty = "本周的课都上完了"
        } else if snapshot.subscription == true, monday > (snapshot.lastDay ?? .distantFuture) {
            empty = "这周超出订阅范围"
        } else {
            empty = snapshot.emptyText(at: max(monday, now), weekly: true)
        }
        hasChanges = items.contains { $0.change != nil && $0.pending(at: now) }
        live = items.activeExam(at: now) ?? progress.active
        var courses = items.filter { !$0.exam && ($0.hasTime || $0.unitRange != nil) }
        if courses.contains(where: { $0.unitRange == nil }) { Self.fillUnits(&courses) }
        // 课时缺失时不能按分钟臆测位置。反之，有准确时间且节次无法补齐时改用时间轴。
        let byTime = courses.allSatisfy(\.hasTime) && (scale == .duration || Self.requiresClock(courses))
        grid = WidgetGrid(courses, monday: monday, byTime: byTime, weekends: weekends)
        let inGrid = Set(grid.columns.joined().flatMap { $0.items.map(\.id) })
        reminders = items.filter { !inGrid.contains($0.id) }.sorted {
            if $0.exam != $1.exam { return $0.exam }
            if $0.exam { return $0.placedBefore($1, at: now) }
            if $0.pending(at: now) != $1.pending(at: now) { return $0.pending(at: now) }
            return $0.start < $1.start
        }
    }

    /// 同一天内两套作息有可能把不同时段标为同一节，或把同一时段标成相邻两节。
    /// 如果按节次和按时间得到的冲突分组不同，以真实上课时间为准。
    private static func requiresClock(_ courses: [WidgetItem]) -> Bool {
        for column in Dictionary(grouping: courses, by: \.currentDate).values {
            var end = Date.distantPast, lastUnit = 0, lastStart = 0
            for item in column.sorted(by: { $0.start < $1.start }) {
                guard let units = item.unitRange else { return true }
                if units.lowerBound < lastStart || (item.start < end) != (units.lowerBound <= lastUnit) { return true }
                lastStart = units.lowerBound
                end = max(end, item.end)
                lastUnit = max(lastUnit, units.upperBound)
            }
        }
        return false
    }

    /// 仅在同周排课的起止钟点各自对应唯一节次时补齐，避免把两套不同的作息表强行合并。
    private static func fillUnits(_ rows: inout [WidgetItem]) {
        var starts: [Int: Set<Int>] = [:], ends: [Int: Set<Int>] = [:]
        for row in rows where row.hasTime {
            if let range = row.unitRange {
                starts[Campus.minute(row.start), default: []].insert(range.lowerBound)
                ends[Campus.minute(row.end), default: []].insert(range.upperBound)
            }
        }
        for i in rows.indices where rows[i].hasTime && rows[i].unitRange == nil {
            guard let a = starts[Campus.minute(rows[i].start)], a.count == 1, let start = a.first,
                let b = ends[Campus.minute(rows[i].end)], b.count == 1, let end = b.first, end >= start
            else { continue }
            rows[i].periods = start...end
        }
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

    init(_ courses: [WidgetItem], monday: Date, byTime: Bool, weekends: Bool = false) {
        self.byTime = byTime
        let week = Campus.days(of: monday)
        let grouped = Dictionary(grouping: courses, by: \.currentDate)
        days = Array(week.prefix(max(weekends ? 7 : 5, grouped.keys.map(Campus.weekday).max() ?? 0)))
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
            for span in spans.sorted(by: { ($0.top, $0.bottom) < ($1.top, $1.bottom) }) {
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
        let edges = boundaries.sorted()
        let blocks = placed.flatMap { $0 }
        var rows: [Band] = []
        for (a, b) in zip(edges, edges.dropFirst()) {
            let empty = !blocks.contains { $0.top <= a && b <= $0.bottom }
            let name = byTime ? Campus.clock(a) : (b == a + 1 ? "\(a)" : "\(a)–\(b - 1)")
            rows.append(
                Band(
                    id: a, end: b, label: name,
                    startClock: starts[a]?.count == 1 ? starts[a]?.first ?? "" : "",
                    endClock: ends[b]?.count == 1 ? ends[b]?.first ?? "" : "", empty: empty))
        }
        bands = rows
    }
}

struct WeekPage: Codable, Sendable {
    let monday: Date
    let chosenOn: Date
    let firstMonday: Date
    var semesterID: Int?

    func selected(at date: Date, in snapshot: WidgetSnapshot?) -> Date? {
        guard Campus.day(date) == Campus.day(chosenOn), firstMonday == snapshot?.firstMonday,
            semesterID == nil || semesterID == snapshot?.semesterID
        else { return nil }
        return monday
    }
}
