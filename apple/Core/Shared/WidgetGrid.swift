import Foundation

/// 各列共用一组分界，区间左闭右开。考试不参与撞课合并，每一场都保留自己的点击目标。
struct WidgetGrid {
    struct Block: Identifiable {
        let id: String
        let day: Date
        let top: Int
        var bottom: Int
        var items: [WidgetItem]
        var lane = 0
        var lanes = 1
        var exam: Bool { items[0].exam }
    }

    struct Band: Identifiable {
        let id: Int
        let end: Int
        let label: String
        let startClock: String
        let endClock: String
        let empty: Bool
        let weight: CGFloat
        let periodsOnly: Bool
    }

    let days: [Date]
    let byTime: Bool
    let columns: [[Block]]
    let bands: [Band]
    let hasExams: Bool
    let onlyExams: Bool

    // 分钟轴在 24:00 结束。没有钟点的课单独按节次排在表尾，不虚构它们和考试的先后或冲突。
    private static let midnight = 24 * 60

    init(
        courses: [WidgetItem], exams: [WidgetItem], monday: Date, now: Date,
        byTime: Bool, scale: WidgetScale, weekends: Bool
    ) {
        self.byTime = byTime
        hasExams = !exams.isEmpty
        onlyExams = hasExams && courses.isEmpty
        let week = Campus.days(of: monday)
        var grouped = Dictionary(grouping: courses, by: \.currentDate)
        let today = Campus.day(now)
        for item in exams {
            for day in week where day >= today && item.currentDate <= day && day < item.end {
                grouped[day, default: []].append(item)
            }
        }
        days = Array(week.prefix(max(weekends ? 7 : 5, grouped.keys.map(Campus.weekday).max() ?? 0)))
        var boundaries = Set<Int>()
        var starts: [Int: Set<String>] = [:], ends: [Int: Set<String>] = [:]
        var placed: [[Block]] = []
        for (index, day) in days.enumerated() {
            var spans: [Block] = []
            for item in grouped[day] ?? [] {
                let top: Int, bottom: Int
                if byTime && item.hasTime {
                    top = item.start < day ? 0 : Campus.minute(item.start)
                    let end = Campus.day(item.end) == day ? Campus.minute(item.end) : Self.midnight
                    bottom = max(top + 1, end)
                } else if let units = item.unitRange {
                    let offset = byTime ? Self.midnight : 0
                    top = offset + units.lowerBound
                    bottom = offset + units.upperBound + 1
                } else {
                    continue
                }
                guard bottom > top else { continue }
                boundaries.insert(top)
                boundaries.insert(bottom)
                if item.hasTime {
                    starts[top, default: []].insert(byTime ? Campus.clock(top) : Campus.clock(item.start))
                    ends[bottom, default: []].insert(byTime ? Campus.clock(bottom) : Campus.clock(item.end))
                }
                spans.append(Block(id: "\(index)-\(item.id)", day: day, top: top, bottom: bottom, items: [item]))
            }
            placed.append(Self.arrange(spans))
        }
        columns = placed
        let edges = boundaries.sorted()
        let blocks = placed.flatMap { $0 }
        let units = hasExams && scale == .periods ? Self.periodWeights(courses, edges: edges) : [:]
        var rows: [Band] = []
        for (a, b) in zip(edges, edges.dropFirst()) {
            let empty = !blocks.contains { $0.top <= a && b <= $0.bottom }
            let untimed = byTime && a > Self.midnight
            let first = untimed ? a - Self.midnight : a
            let last = first + (b - a) - 1
            let name = byTime && !untimed ? Campus.clock(a) : (first == last ? "\(first)" : "\(first)–\(last)")
            let rate = untimed ? 45 : (units[a] ?? 1)
            rows.append(
                Band(
                    id: a, end: b, label: name,
                    startClock: starts[a]?.count == 1 ? starts[a]?.first ?? "" : "",
                    endClock: ends[b]?.count == 1 ? ends[b]?.first ?? "" : "", empty: empty,
                    weight: CGFloat(b - a) * rate, periodsOnly: untimed))
        }
        bands = rows
    }

    /// 纯考试周没有其他课程提供时间参照。给首尾各留一个相邻的整点，避免单场考试撑满一整天。
    var displayBands: [Band] {
        let filled = bands.filter { !$0.empty }
        guard onlyExams, let first = filled.first?.id, let last = filled.last?.end else { return filled }
        let lower = max(0, (first - 30) / 60 * 60)
        let upper = min(Self.midnight, (last + 89) / 60 * 60)
        var result = filled
        if lower < first {
            result.insert(
                Band(
                    id: lower, end: first, label: Campus.clock(lower), startClock: Campus.clock(lower), endClock: "",
                    empty: true, weight: CGFloat(first - lower), periodsOnly: false),
                at: 0)
        }
        if last < upper {
            result.append(
                Band(
                    id: last, end: upper, label: Campus.clock(last), startClock: "", endClock: Campus.clock(upper),
                    empty: true, weight: CGFloat(upper - last), periodsOnly: false))
        }
        return result
    }

    /// 按节次时，在已知的节次边界之间按分钟插值。考试切入一门课不会额外占掉一节课的高度。
    /// 没课的时段、作息有歧义的时段仍按实际时长分配空间。
    private static func periodWeights(_ courses: [WidgetItem], edges: [Int]) -> [Int: CGFloat] {
        var anchors: [Int: Set<Int>] = [:]
        for course in courses where course.hasTime {
            guard let units = course.unitRange else { continue }
            anchors[Campus.minute(course.start), default: []].insert(units.lowerBound)
            anchors[Campus.minute(course.end), default: []].insert(units.upperBound + 1)
        }
        let clocks = anchors.keys.sorted()
        var result: [Int: CGFloat] = [:]
        for (a, b) in zip(clocks, clocks.dropFirst()) {
            guard anchors[a]?.count == 1, anchors[b]?.count == 1, let lower = anchors[a]?.first,
                let upper = anchors[b]?.first, upper > lower,
                courses.contains(where: { $0.hasTime && Campus.minute($0.start) <= a && Campus.minute($0.end) >= b })
            else { continue }
            let rate = CGFloat(45 * (upper - lower)) / CGFloat(b - a)
            for edge in edges where a <= edge && edge < b { result[edge] = rate }
        }
        return result
    }

    /// 先沿用课程之间的撞课显示，再给每个连续重叠区间分配最少的并排位置。
    /// 相接的两场可复用同一位置，离开重叠区间后恢复整列。
    private static func arrange(_ spans: [Block]) -> [Block] {
        func earlier(_ a: Block, _ b: Block) -> Bool {
            if a.top != b.top { return a.top < b.top }
            if a.exam != b.exam { return a.exam }
            // 相同起止时间沿用快照顺序，避免随机课程 ID 改变撞课时的主标题。
            return a.bottom < b.bottom
        }
        var blocks: [Block] = []
        for span in spans.filter({ !$0.exam }).sorted(by: earlier) {
            if let i = blocks.indices.last, span.top < blocks[i].bottom {
                blocks[i].bottom = max(blocks[i].bottom, span.bottom)
                blocks[i].items.append(contentsOf: span.items)
            } else {
                blocks.append(span)
            }
        }
        let exams = spans.filter(\.exam)
        guard !exams.isEmpty else { return blocks }
        blocks.append(contentsOf: exams)
        blocks.sort(by: earlier)
        var first = 0
        while first < blocks.count {
            var end = blocks[first].bottom, next = first
            var lanes: [Int] = []
            while next < blocks.count && blocks[next].top < end {
                let block = blocks[next]
                let lane = lanes.firstIndex(where: { $0 <= block.top }) ?? lanes.count
                if lane == lanes.count { lanes.append(block.bottom) } else { lanes[lane] = block.bottom }
                blocks[next].lane = lane
                end = max(end, block.bottom)
                next += 1
            }
            for i in first..<next { blocks[i].lanes = lanes.count }
            first = next
        }
        return blocks
    }
}
