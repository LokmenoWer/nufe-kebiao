import Foundation

extension WidgetGrid.Block {
    func width(in column: CGFloat, gap: CGFloat) -> CGFloat {
        max(1, (column + gap) / CGFloat(lanes) - gap)
    }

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
        let x: CGFloat
        let width: CGFloat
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
    let guides: [CGFloat]
    let axis: CGFloat
    let widths: [CGFloat]
    let gap: CGFloat
    let header: CGFloat

    init(grid: WidgetGrid, now: Date, width totalWidth: CGFloat, height totalHeight: CGFloat, compact: Bool) {
        let gap: CGFloat = compact ? 2 : 3
        let axis: CGFloat = compact ? 28 : 32
        let header: CGFloat = compact ? 17 : 23
        let laneGap: CGFloat = compact ? 1 : 2
        let usable = totalWidth - axis - CGFloat(grid.days.count) * gap
        // 撞考当天需要给每个独立按钮留出文字宽度。仅在有考试的页面调整，优先借用空白日。
        let weights: [CGFloat] = grid.columns.map { column in
            guard grid.hasExams else { return 1 }
            if column.isEmpty { return 0.78 }
            let lanes = column.map(\.lanes).max() ?? 1
            if lanes > 2 || (lanes == 2 && compact && usable < 285) { return CGFloat(lanes) }
            if lanes == 2 { return 1.88 }
            return column.contains(where: \.exam) ? 1.14 : 1
        }
        let unit = usable / weights.reduce(0, +)
        var widths = weights.map { max(1, $0 * unit) }
        if compact && grid.hasExams {
            widths = WidgetCard.fittingTitles(grid: grid, widths: widths, gap: laneGap, now: now)
        }
        let height = max(1, totalHeight - header)
        let line: CGFloat = compact ? 1 : 2
        let margin: CGFloat = compact ? 0 : (height < 242 ? 1.5 : 3)
        self.axis = axis
        self.widths = widths
        self.gap = gap
        self.header = header
        let cards = WidgetCard.Catalog(grid: grid, widths: widths, gap: laneGap, compact: compact, now: now)
        let rows = grid.displayBands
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
        var cumulative: [Int: CGFloat] = [:]
        var sum: CGFloat = 0
        for band in rows {
            sum += band.weight
            cumulative[band.end] = sum
        }
        let point = (height - reserve) / max(1, sum)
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
                var end = y + band.weight * point * weight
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
                        if let prev = sharedStart[block.top], let from = cumulative[prev.unit],
                            let to = cumulative[band.end]
                        {
                            end = max(end, prev.y + (to - from) * point)
                        }
                    }
                }
                if !grid.byTime || grid.hasExams {
                    for block in ending[band.end] ?? [] where !block.exam {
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

        func maximize(from lower: CGFloat, needs: [String: CGFloat], alignLabels: Bool = true) -> [Axis] {
            var lo = lower, hi: CGFloat = 1
            for _ in 0..<12 {
                let mid = (lo + hi) / 2
                if fits(place(mid, needs: needs, alignLabels: alignLabels)) { lo = mid } else { hi = mid }
            }
            return place(lo, needs: needs, alignLabels: alignLabels)
        }

        var layout: [Axis] = []
        // 与文字方案的优先级一致。给每一段保留比例下限，防止长标题挤没相邻的单节课。
        let levels: [(WidgetCard.Detail, Int)] =
            compact
            ? [(.room, 0), (.room, 1), (.room, 2), (.room, 3), (.name, 0), (.name, 1), (.name, 2), (.name, 3)]
            : [
                (.interval, 0), (.interval, 1), (.until, 0), (.until, 1), (.interval, 2), (.until, 2), (.until, 3),
                (.axis, 0), (.axis, 1), (.axis, 2), (.room, 0), (.room, 1), (.room, 2), (.room, 3), (.name, 0), (.name, 1),
                (.name, 2),
            ]
        let papers = grid.columns.joined().filter(\.exam)
        for (detail, step) in levels {
            var needs = cards.choices.mapValues { $0.height(detail, at: step) + line + margin }
            if !compact {
                for paper in papers {
                    if let plans = cards.choices[paper.id] {
                        needs[paper.id] = max(needs[paper.id] ?? 0, plans.height(.until, at: 3) + line + 1)
                    }
                }
            }
            let regular = place(1, needs: needs)
            if fits(regular) { layout = regular; break }
            let lo: CGFloat = grid.hasExams && detail == .name ? 0.25 : (compact ? 0.58 : 0.55)
            guard fits(place(lo, needs: needs)) else { continue }
            // 有个别长标题时，不用一张卡片的要求降级整张课表。同一时间段的课程一起争取教室行。
            if compact && detail == .name {
                let blocks = Dictionary(grouping: grid.columns.joined(), by: { [$0.top, $0.bottom] })
                for rows in blocks.values.sorted(by: {
                    if $0.count != $1.count { return $0.count > $1.count }
                    return ($0[0].top, $0[0].bottom) < ($1[0].top, $1[0].bottom)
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
            layout = maximize(from: lo, needs: needs)
            break
        }
        if layout.isEmpty, grid.hasExams {
            // 短口试或密集考试不可退化成一条线。先为考名争取两行，刻度再独立让位。
            let blocks = grid.columns.joined()
            for (exam, lesson): (CGFloat, CGFloat) in [(23, 21), (21, 11), (16, 10), (11, 9), (9, 7)] {
                var needs: [String: CGFloat] = [:]
                for block in blocks {
                    let name = cards.choices[block.id]?.height(.name, at: 3) ?? lesson
                    needs[block.id] = (block.exam ? exam : min(lesson, name)) + line
                }
                let lo: CGFloat = 0.15
                guard fits(place(lo, needs: needs, alignLabels: false)) else { continue }
                layout = maximize(from: lo, needs: needs, alignLabels: false)
                break
            }
        }
        if layout.isEmpty { layout = place(1, needs: [:], alignLabels: false) }
        // 时间靠得很近时只移动刻度。保留其他时段的结束钟点，课块和考试块仍按共同边界对齐。
        if compact && !grid.onlyExams || grid.hasExams {
            let brief = compact && !grid.onlyExams
            let marks = layout.filter { starting.contains($0.id) || ($0.band.empty && !$0.band.startClock.isEmpty) }
            let step = min(labelSpace, height / CGFloat(max(1, marks.count)))
            var last: CGFloat = 0
            var remaining = marks.count
            labels = layout.compactMap { item in
                let mark = starting.contains(item.id) || (item.band.empty && !item.band.startClock.isEmpty)
                if brief && !mark { return nil }
                let y = min(max(last, item.y), height - step * CGFloat(remaining))
                if mark {
                    remaining -= 1
                    last = y + step
                }
                let limit = height - step * CGFloat(remaining)
                let bottom = brief ? last : min(limit, max(last, item.y + item.height))
                return Axis(band: item.band, y: y, height: max(0, bottom - y), gap: item.gap)
            }
        } else {
            labels = layout
        }
        guides = grid.onlyExams ? Set(layout.filter { !$0.band.empty }.flatMap { [$0.y, $0.y + $0.height] }).sorted() : []
        let starts = Dictionary(uniqueKeysWithValues: layout.map { ($0.band.id, $0.y) })
        let stops = Dictionary(uniqueKeysWithValues: layout.map { ($0.band.end, $0.y + $0.height) })
        columns = grid.columns.enumerated().map { index, column in
            column.compactMap { block in
                guard let y = starts[block.top], let bottom = stops[block.bottom],
                    let options = cards.options[block.id], let candidates = cards.choices[block.id]
                else { return nil }
                let actual = max(1, bottom - y - line)
                let width = block.width(in: widths[index], gap: laneGap)
                let x = CGFloat(block.lane) * (width + laneGap)
                let inset = block.exam ? min(1, margin) : margin
                let text = options.best(in: actual - inset + 0.01, from: candidates)
                let pair = compact ? nil : cards.pair(for: block, width: width, height: actual, now: now)
                return Cell(
                    block: block, text: pair?.first ?? text, pair: pair, padding: options.padding, x: x, width: width,
                    y: y + line / 2,
                    height: actual)
            }
        }
    }
}
