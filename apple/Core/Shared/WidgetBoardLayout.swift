import Foundation

extension WidgetGrid.Block {
    func primary(at now: Date) -> WidgetItem {
        items.first { $0.active(at: now) } ?? items.first { !$0.cancelled && $0.pending(at: now) }
            ?? items.first { $0.pending(at: now) } ?? items[0]
    }
}

/// 先按全周统一的分界线测量每门课需要的最小空间，再把余量按节数或时长分配。
/// 只有全周都没课的时段才折叠，同一天的空课、相邻课和跨节课保持各自的位置。
struct WidgetBoardLayout {
    struct Cell: Identifiable {
        let block: WidgetGrid.Block
        let text: WidgetCard
        let pair: WidgetCard.Pair?
        let padding: CGFloat
        let y: CGFloat
        let height: CGFloat
        var id: String { block.id }
    }
    struct Axis: Identifiable {
        let band: WidgetGrid.Band
        let y: CGFloat
        let height: CGFloat
        let gap: CGFloat
        var id: Int { band.id }
    }

    let columns: [[Cell]]
    let labels: [Axis]
    let axis: CGFloat
    let width: CGFloat
    let gap: CGFloat
    let header: CGFloat

    init(grid: WidgetGrid, now: Date, width totalWidth: CGFloat, height totalHeight: CGFloat, compact: Bool) {
        let gap: CGFloat = compact ? 2 : 3
        let axis: CGFloat = compact ? 28 : 32
        let header: CGFloat = compact ? 17 : 23
        let width = max(1, (totalWidth - axis) / CGFloat(grid.days.count) - gap)
        let height = max(1, totalHeight - header)
        let line: CGFloat = compact ? 1 : 2
        let margin: CGFloat = compact ? 0 : (height < 242 ? 1.5 : 3)
        self.axis = axis
        self.width = width
        self.gap = gap
        self.header = header
        let cards = WidgetCard.Catalog(grid: grid, width: width, compact: compact, now: now)
        let rows = grid.bands.filter { !$0.empty }
        let breaks = rows.indices.map { i -> CGFloat in
            guard i > 0 else { return 0 }
            let previous = rows[i - 1], current = rows[i]
            let pause = (Campus.minute(current.startClock) ?? 0) - (Campus.minute(previous.endClock) ?? 1440)
            if current.id > previous.end || pause >= 30 {
                return compact ? 1 : (pause < 30 && grid.byTime ? 1 : 6)
            }
            return 0
        }
        let reserve = min(height / 3, breaks.reduce(0, +))
        let gapFactor = reserve / max(1, breaks.reduce(0, +))
        let sum = rows.reduce(0) { $0 + ($1.end - $1.id) }
        let point = (height - reserve) / CGFloat(max(1, sum))
        let ending = Dictionary(grouping: grid.columns.joined(), by: \.bottom)
        let starting = Set(grid.columns.joined().map(\.top))
        let labelSpace: CGFloat = compact ? 9.5 : 13

        /// 对每个下课边界，取按比例的下界及所有跨到这里的卡片高度下界中的最大值。
        func place(_ weight: CGFloat, needs: [String: CGFloat], alignLabels: Bool = true) -> [Axis] {
            var top: [Int: CGFloat] = [:]
            var sharedStart: [Int: (unit: Int, y: CGFloat)] = [:]
            var placements: [Axis] = []
            var y: CGFloat = 0
            var nextLabel: CGFloat = 0
            for (i, band) in rows.enumerated() {
                let spacer = breaks[i] * gapFactor
                y += spacer
                top[band.id] = y
                var end = y + CGFloat(band.end - band.id) * point * weight
                if alignLabels {
                    if starting.contains(band.id) { nextLabel = y + labelSpace }
                    if i == rows.count - 1 || starting.contains(rows[i + 1].id) {
                        end = max(end, nextLabel)
                    }
                }
                for block in ending[band.end] ?? [] {
                    if let minHeight = needs[block.id], let start = top[block.top] {
                        end = max(end, start + minHeight)
                        // 同一节开课、不同节下课时，不能把多出的一节全让给相邻课程的文字。
                        if !grid.byTime, let prev = sharedStart[block.top] {
                            end = max(end, prev.y + CGFloat(band.end - prev.unit) * point)
                        }
                    }
                }
                if !grid.byTime {
                    for block in ending[band.end] ?? [] {
                        sharedStart[block.top] = (band.end, end)
                    }
                }
                placements.append(Axis(band: band, y: y, height: end - y, gap: spacer))
                y = end
            }
            return placements
        }
        func fits(_ layout: [Axis]) -> Bool {
            guard let last = layout.last else { return true }
            return last.y + last.height <= height + 0.001
        }

        let proportional = place(1, needs: [:], alignLabels: false)
        var layout = proportional
        // 与文字方案的优先级一致。给每一段保留比例下限，防止长标题挤没相邻的单节课。
        let levels: [(WidgetCard.Detail, Int)] =
            compact
            ? [(.room, 0), (.room, 1), (.room, 2), (.room, 3), (.name, 0), (.name, 1), (.name, 2), (.name, 3)]
            : [
                (.interval, 0), (.interval, 1), (.until, 0), (.until, 1), (.interval, 2), (.until, 2), (.until, 3),
                (.axis, 0), (.axis, 1), (.axis, 2), (.room, 0), (.room, 1), (.room, 2), (.room, 3), (.name, 0), (.name, 1),
                (.name, 2),
            ]
        for (detail, step) in levels {
            var needs = cards.choices.mapValues { $0.height(detail, at: step) + line + margin }
            let regular = place(1, needs: needs)
            if fits(regular) { layout = regular; break }
            var lo: CGFloat = compact ? 0.58 : 0.55, hi: CGFloat = 1
            guard fits(place(lo, needs: needs)) else { continue }
            // 有个别长标题时，不用一张卡片的要求降级整张课表。同一时间段的课程一起争取教室行。
            if compact && detail == .name {
                let blocks = Dictionary(grouping: grid.columns.joined(), by: { [$0.top, $0.bottom] })
                for rows in blocks.values.sorted(by: {
                    $0.count == $1.count ? $0[0].top < $1[0].top : $0.count > $1.count
                }) {
                    var expanded = needs
                    for row in rows {
                        if let plans = cards.choices[row.id] {
                            let minRoom = plans.height(.room, at: 3)
                            expanded[row.id] = max(needs[row.id] ?? 0, minRoom + line + margin)
                        }
                    }
                    if fits(place(lo, needs: expanded)) { needs = expanded }
                }
            }
            for _ in 0..<12 {
                let mid = (lo + hi) / 2
                if fits(place(mid, needs: needs)) { lo = mid } else { hi = mid }
            }
            layout = place(lo, needs: needs)
            break
        }
        // 单元格的底边不一定是下一门课的起点。中号把整段空间留给相邻的开始时间。
        if compact {
            let marks = layout.filter { starting.contains($0.id) }
            let step = min(labelSpace, height / CGFloat(max(1, marks.count)))
            var last: CGFloat = -step
            labels = marks.enumerated().map { index, item in
                let y = min(max(item.y, last + step), height - step * CGFloat(marks.count - index))
                last = y
                return Axis(band: item.band, y: y, height: step, gap: item.gap)
            }
        } else {
            labels = layout
        }
        let starts = Dictionary(uniqueKeysWithValues: layout.map { ($0.band.id, $0.y) })
        let stops = Dictionary(uniqueKeysWithValues: layout.map { ($0.band.end, $0.y + $0.height) })
        columns = grid.columns.map { column in
            column.compactMap { block in
                guard let y = starts[block.top], let bottom = stops[block.bottom],
                    let options = cards.options[block.id], let candidates = cards.choices[block.id]
                else { return nil }
                let actual = max(1, bottom - y - line)
                let text = options.best(in: actual - margin + 0.01, from: candidates)
                let pair = compact ? nil : cards.pair(for: block, width: width, height: actual, now: now)
                return Cell(
                    block: block, text: pair?.first ?? text, pair: pair, padding: options.padding, y: y + line / 2,
                    height: actual)
            }
        }
    }
}
