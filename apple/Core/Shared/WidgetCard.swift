import CoreText
import Foundation

/// 测量一次版面内的文字，时间、楼号、中文和混排英文使用同一套系统字体。
/// 缓存只活到本次视图布局结束，不保留不同账号的课程。
private final class WidgetMeasure {
    private let font = CTFontCreateUIFontForLanguage(.emphasizedSystem, 12, nil)!
    private var widths: [String: CGFloat] = [:]

    func width(_ string: String) -> CGFloat {
        if let cached = widths[string] { return cached }
        let text = NSAttributedString(string: string, attributes: [.init(kCTFontAttributeName as String): font])
        let line = CTLineCreateWithAttributedString(text)
        let result = CGFloat(CTLineGetTypographicBounds(line, nil, nil, nil)) / 12
        widths[string] = result
        return result
    }

    /// 优先让完整词组留在同一行，尽量避免末行只剩一个汉字。
    func wrap(_ value: String, em: CGFloat) -> [String] {
        if value.utf8.count <= 320 && width(value) <= em { return [value] }
        let chars = Array(value.prefix(80))
        var lines: [String] = []
        var start = 0
        let closing = "：，、。）》】)]%•·"
        while start < chars.count && lines.count < 7 {
            var end = start, used: CGFloat = 0
            while end < chars.count {
                let w = width(String(chars[end]))
                if used + w > em && end > start { break }
                used += w
                end += 1
            }
            if end < chars.count {
                let last = end - 1
                if let colon = chars[start..<end].lastIndex(where: { "：:".contains($0) }),
                    colon > start, colon < last, end - colon <= 2, chars.count - colon - 1 <= end - start
                {
                    // 例如“创新创业 / 实践： / 财会视角”，不要把副标题首字挤在冒号后。
                    end = colon + 1
                } else if end - start >= 3, closing.contains(chars[end]) || "（《【(".contains(chars[last]) {
                    end -= 1
                } else if end - start > 2, end == chars.count - 1, !closing.contains(chars[last]) {
                    end -= 1
                } else if chars[last].isASCII && chars[end].isASCII {
                    let fragment = chars[start..<end]
                    if let br = fragment.lastIndex(where: { $0.isWhitespace || !$0.isASCII }), br > start {
                        end = br + 1
                    }
                }
            }
            let line = String(chars[start..<end]).trimmed
            if !line.isEmpty { lines.append(line) }
            start = end
        }
        if (start < chars.count || value.dropFirst(chars.count).first != nil), let last = lines.indices.last {
            lines[last] = String(lines[last].dropLast()) + "…"
        }
        return lines
    }
}

struct WidgetCard {
    struct Line {
        let text: String
        let size: CGFloat
        var height: CGFloat {
            let count = text.split(separator: "\n").count
            // 同一行上下的字体留白可以共用，换行仍需保留原生行距。
            let latin = text.allSatisfy(\.isASCII)
            return ceil(size * ((latin ? 1.00 : 1.14) + CGFloat(max(0, count - 1)) * (latin ? 1.20 : 1.40)) * 2) / 2
        }
    }

    let title: Line
    var clock: Line?
    var room: Line?
    var extra: Line?
    var gap: CGFloat = 0
    var inline = false
    var roomBadge = false
    var height: CGFloat {
        if inline { return max(title.height, room?.height ?? 0) }
        let lines = [clock, title, room, extra].compactMap { $0 }
        return lines.reduce(0) { $0 + $1.height } + CGFloat(lines.count - 1) * gap
    }

    enum Detail: Int {
        case interval, until, axis, room, name
    }

    struct Plans {
        var variants: [Detail: [WidgetCard]] = [:]
        var inline: WidgetCard?
        var order: [WidgetCard] = []

        func height(_ detail: Detail, at step: Int) -> CGFloat {
            let regular = variants[detail]?[step].height ?? .infinity
            return detail == .room ? min(regular, inline?.height ?? .infinity) : regular
        }

        mutating func prioritize(compact: Bool) {
            // 大号优先保留起止钟点，中号优先课名和地点。相同代价时，较大的字排在前面。
            let ranks: [(Detail, Int)] =
                compact
                ? [(.interval, 0), (.until, 4), (.axis, 2), (.room, 2), (.name, 16)]
                : [(.interval, 0), (.until, 2), (.axis, 10), (.room, 16), (.name, 24)]
            var ranked: [(Int, Int, WidgetCard)] = []
            for (key, rank) in ranks {
                for (step, card) in (variants[key] ?? []).enumerated() {
                    ranked.append((rank + step * 2, step, card))
                }
            }
            if let inline { ranked.append((inline.title.size < 8.2 ? 9 : 5, 0, inline)) }
            order = ranked.sorted { ($0.0, $0.1) < ($1.0, $1.1) }.map { $0.2 }
        }
    }

    /// 每一档都先尝试写全课名、房间和时间。窄列有对齐的起始时间时，只需再写下课时间。
    struct Options {
        let row: WidgetItem
        let name: String
        let overflow: Int
        let compact: Bool
        let width: CGFloat
        let padding: CGFloat
        let hasStart: Bool
        let hasEnd: Bool
        let blockDay: Date
        private let measure: WidgetMeasure

        fileprivate init(
            row: WidgetItem, count: Int, width: CGFloat, compact: Bool,
            start: Bool, end: Bool, day: Date, measure: WidgetMeasure
        ) {
            let tag = row.cancelled ? "停 " : (row.change == .added ? "新 " : row.change == .moved ? "调 " : "")
            let label = row.name.split(whereSeparator: \.isWhitespace).joined(separator: " ")
            name = tag + label + (count > 1 ? " +\(count - 1)" : "")
            overflow = count - 1
            self.row = row
            self.compact = compact
            self.measure = measure
            padding = compact ? (width < 40 ? 1 : 2) : (width < 46 ? 2 : 3.5)
            self.width = max(1, width - 2 * padding)
            hasStart = start
            hasEnd = end
            blockDay = day
        }

        func candidates() -> Plans {
            let title: CGFloat = compact ? 10.5 : (width >= 75 ? 14 : (width >= 50 ? 12.5 : 11.5))
            let detail: CGFloat = compact ? 9.0 : (width >= 50 ? 10.5 : 10)
            var plans = Plans()
            for scale: CGFloat in [1, 0.92, 0.84, 0.76] {
                let size = title * scale
                let small = max(7, detail * scale)
                let line = splitTitle(size)
                let code = roomLine(row.exam ? row.roomCode.or("考场待定") : row.roomCode, size: small)
                if row.exam {
                    let full = examClock(size: small, short: false)
                    let short = hasStart ? examClock(size: small, short: true) : full
                    let tagged = splitTitle(size, prefix: examTag + "·")
                    plans.variants[.interval, default: []].append(WidgetCard(title: line, clock: full, room: code))
                    plans.variants[.until, default: []].append(WidgetCard(title: line, clock: short, room: code))
                    plans.variants[.axis, default: []].append(WidgetCard(title: tagged, room: code))
                    let regular = WidgetCard(title: tagged, room: code)
                    var brief = regular
                    // 两行的小格优先保住完整科目名和考场。考字可以和短楼号共用一行。
                    if compact, !row.roomCode.isEmpty {
                        let full = examTag + " " + row.roomCode
                        let label = measure.width(full) * 6.75 > width ? examTag + row.roomCode : full
                        let fit = min(small, width / measure.width(label))
                        if fit >= 6.5 {
                            let badge = WidgetCard(title: line, room: Line(text: label, size: fit), roomBadge: true)
                            if badge.height <= regular.height { brief = badge }
                        }
                    }
                    plans.variants[.room, default: []].append(brief)
                    plans.variants[.name, default: []].append(WidgetCard(title: tagged))
                    continue
                }
                let time = timeLine(size: small, short: false)
                let shortTime = hasStart ? timeLine(size: small, short: true) : time
                let shared = hasStart && (compact || hasEnd) ? nil : shortTime
                plans.variants[.interval, default: []].append(WidgetCard(title: line, clock: time, room: code))
                plans.variants[.until, default: []].append(WidgetCard(title: line, clock: shortTime, room: code))
                plans.variants[.axis, default: []].append(WidgetCard(title: line, clock: shared, room: code))
                plans.variants[.room, default: []].append(WidgetCard(title: line, room: code))
                plans.variants[.name, default: []].append(WidgetCard(title: line))
            }
            if compact && !row.exam { plans.inline = inlineRoom() }
            plans.prioritize(compact: compact && !row.exam)
            return plans
        }

        // 中号只有一行空间时，用实测的字宽判断教室能否与课名并列。楼号和课名都不能截断。
        private func inlineRoom() -> WidgetCard? {
            let code = row.roomCode
            guard !code.isEmpty else { return nil }
            let scale = min(1, (width - 2) / (measure.width(name) * 10 + measure.width(code) * 8.8))
            guard scale >= 0.77 else { return nil }
            return WidgetCard(
                title: Line(text: name, size: 10 * scale),
                room: Line(text: code, size: 8.8 * scale), gap: 2, inline: true)
        }

        private var examTag: String { row.start < blockDay ? "续考" : "考" }

        /// 标记和时间共用一行。窄列把起止时间分行，或让左侧刻度承担开考时间。
        private func examClock(size: CGFloat, short: Bool) -> Line {
            let from = row.start < blockDay ? "00:00" : Campus.clock(row.start)
            let to = Campus.day(row.end) > blockDay ? "24:00" : Campus.clock(row.end)
            let fullTag = examTag == "考" ? "考试" : examTag
            let interval = short ? "至\(to)" : "\(from)–\(to)"
            for tag in [fullTag, examTag] {
                let text = "\(tag) \(interval)"
                let fit = width / measure.width(text)
                if fit >= min(7.5, size) { return Line(text: text, size: min(size, fit)) }
            }
            if short {
                let text = "\(examTag) 至\(to)"
                let fit = width / measure.width(text)
                if fit >= 6.8 { return Line(text: text, size: min(size, fit)) }
            }
            // 同一时段多场考试并排时，先省空格，再按较宽的一行缩放。
            let first = "\(examTag) \(from)", last = "至 \(to)"
            let tight = max(measure.width(first), measure.width(last)) * 7 > width
            let a = tight ? examTag + from : first
            let b = tight ? "至" + to : last
            let fit = width / max(measure.width(a), measure.width(b))
            return Line(text: a + "\n" + b, size: min(size, fit))
        }

        private func splitTitle(_ base: CGFloat, prefix: String = "") -> Line {
            let name = prefix + self.name
            let em = measure.width(name)
            // 英文考试简称尽量不从中间截开。极窄时将“考”字独立成行。
            if row.exam, !self.name.isEmpty, self.name.allSatisfy(\.isASCII) {
                let fit = width / max(1, measure.width(self.name))
                if prefix.isEmpty, fit >= 8 { return Line(text: name, size: min(base, fit)) }
                if !prefix.isEmpty, em * base * 0.9 > width, fit >= 7.5 {
                    return Line(text: examTag + "\n" + self.name, size: min(base, fit))
                }
            }
            let count = max(1, ceil(em * base * 0.9 / width))
            let size = max(base * 0.90, min(base, width / max(1, ceil(em / count))))
            return Line(text: measure.wrap(name, em: width / size + 0.02).joined(separator: "\n"), size: size)
        }

        private func roomLine(_ value: String, size: CGFloat) -> Line? {
            guard !value.isEmpty else { return nil }
            let fit = width / max(1, measure.width(value))
            if fit >= 0.8 * size { return Line(text: value, size: min(size, fit)) }
            if row.exam, value == row.roomCode, value.allSatisfy(\.isASCII), value.contains(where: \.isNumber) {
                // 并排的场次先让楼号和房间号留在一行。再窄时只在分隔符处换行，避免把 206 拆成 2 和 06。
                if fit >= 6.5 { return Line(text: value, size: min(size, fit)) }
                if let mark = value.lastIndex(where: { $0 == "-" || $0 == "_" }), mark != value.startIndex {
                    let building = String(value[...mark]), number = String(value[value.index(after: mark)...])
                    let splitFit = width / max(1, measure.width(building), measure.width(number))
                    if !number.isEmpty, splitFit >= 6.5 {
                        return Line(text: building + "\n" + number, size: min(size, splitFit))
                    }
                }
            }
            let lines = measure.wrap(value, em: width / size)
            return Line(text: lines.joined(separator: "\n"), size: size)
        }

        private func timeLine(size: CGFloat, short: Bool) -> Line? {
            guard row.hasTime else { return nil }
            let start = Campus.clock(row.start), end = Campus.clock(row.end)
            let text = short ? "至 " + end : "\(start)–\(end)"
            let fit = width / measure.width(text)
            if fit >= 7.8 || short { return Line(text: text, size: min(size, fit)) }
            let part = start + "–"
            return Line(text: part + "\n" + end, size: min(size, width / measure.width(part)))
        }

        func best(in height: CGFloat, from plans: Plans) -> WidgetCard {
            guard var chosen = plans.order.first(where: { $0.height <= height }) else {
                let minSize: CGFloat = compact ? 8.5 : 9.5
                let font = max(6, min(minSize, height / 1.4))
                let limit = max(1, Int(height / (font * 1.40)))
                // 极密的一行也要保留撞课数量，不能把尾部的 +1 随课名一起省略。
                let short = overflow > 0 ? "+\(overflow) " + String(name.dropLast(" +\(overflow)".count)) : name
                if overflow == 0 {
                    // 并排位置极窄时，先尝试略缩一档保住科目名，再考虑省略。
                    let label = row.exam ? examTag + short : short
                    for size: CGFloat in [8.5, 8, 7.5, 7, 6.5] where size <= font + 0.5 {
                        let value = measure.wrap(label, em: width / (size * 0.92)).joined(separator: "\n")
                        let candidate = Line(text: value, size: size)
                        if candidate.height <= height { return WidgetCard(title: candidate) }
                    }
                }
                let lines = measure.wrap(row.exam ? examTag + short : short, em: width / font)
                var title = lines.prefix(limit).joined(separator: "\n")
                if lines.count > limit {
                    if title.count > (row.exam ? 2 : 1) { title.removeLast() }
                    title += "…"
                }
                return WidgetCard(title: Line(text: title, size: font))
            }
            if !compact, let room = chosen.room, row.room != row.roomCode, !room.text.contains("\n") {
                let building = String(row.room.dropLast(row.roomCode.count)).trimmed
                let full = building + row.roomCode
                let value = measure.width(full) * room.size <= width ? full : building + "\n" + row.roomCode
                if measure.width(building) * room.size <= width {
                    var richer = chosen
                    richer.room = Line(text: value, size: room.size)
                    if richer.height <= height { chosen = richer }
                }
            }
            let detail = row.exam ? (row.units == "考试" ? nil : row.units) : row.former ?? row.teacher
            if !compact, let more = detail, !more.isEmpty {
                var richer = chosen
                richer.extra = roomLine(more, size: min(10, chosen.title.size * 0.86))
                if richer.height <= height { chosen = richer }
            }
            let lineCount = [chosen.clock, chosen.room, chosen.extra].compactMap { $0 }.count
            if lineCount > 0 && !chosen.inline {
                chosen.gap = max(0, min(2, (height - chosen.height - 3) / CGFloat(lineCount)))
            }
            return chosen
        }

    }

    /// 密集的中号表格中，若别的日期还有余量，先借给只差几个点就能省下一行的长课名。
    static func fittingTitles(grid: WidgetGrid, widths: [CGFloat], gap: CGFloat, now: Date) -> [CGFloat] {
        let measure = WidgetMeasure()
        let targets: [CGFloat] = zip(grid.columns, widths).map { column, width in
            let required =
                column.map { block in
                    let label = block.primary(at: now).name
                    let line = ceil(measure.width(label) * 10.5 * 0.76 * 0.9)
                    let cell = line + (line < 38 ? 2 : 4)
                    return (cell + gap) * CGFloat(block.lanes) - gap
                }.max() ?? 0
            return max(width * 0.85, required)
        }
        let spare = zip(widths, targets).reduce(CGFloat.zero) { $0 + max(0, $1.0 - $1.1) }
        let need = zip(widths, targets).reduce(CGFloat.zero) { $0 + max(0, $1.1 - $1.0) }
        guard need > 0, spare >= need else { return widths }
        return zip(widths, targets).map { width, target in
            target >= width ? target : width - (width - target) * need / spare
        }
    }

    struct Pair {
        let first: WidgetCard
        let second: WidgetCard
        let other: WidgetItem
    }

    struct Catalog {
        let options: [String: Options]
        let choices: [String: Plans]
        private let measure = WidgetMeasure()

        init(grid: WidgetGrid, widths: [CGFloat], gap: CGFloat, compact: Bool, now: Date) {
            var options: [String: Options] = [:]
            let start = Dictionary(uniqueKeysWithValues: grid.bands.map { ($0.id, $0.startClock) })
            let end = Dictionary(uniqueKeysWithValues: grid.bands.map { ($0.end, $0.endClock) })
            for (width, column) in zip(widths, grid.columns) {
                for block in column {
                    let row = block.primary(at: now)
                    options[block.id] = Options(
                        row: row, count: block.items.count, width: block.width(in: width, gap: gap), compact: compact,
                        start: start[block.top] == Campus.clock(row.start),
                        end: end[block.bottom] == Campus.clock(row.end), day: block.day, measure: measure)
                }
            }
            self.options = options
            choices = options.mapValues { $0.candidates() }
        }

        // 宽裕的大格可把两门冲突课程分别写全；没有足够空间时保留数量，点按可查看全部。
        func pair(for block: WidgetGrid.Block, width: CGFloat, height: CGFloat, now: Date) -> Pair? {
            guard height >= 90, block.items.count == 2, block.items.allSatisfy({ $0.hasTime && !$0.cancelled })
            else { return nil }
            let primary = block.primary(at: now)
            let other = block.items[0].id == primary.id ? block.items[1] : block.items[0]
            func full(_ item: WidgetItem) -> [WidgetCard] {
                let options = Options(
                    row: item, count: 1, width: width, compact: false, start: false, end: false, day: block.day,
                    measure: measure)
                return options.candidates().variants[.interval] ?? []
            }
            for (first, second) in zip(full(primary), full(other)) where first.height + second.height + 26 <= height {
                return Pair(first: first, second: second, other: other)
            }
            return nil
        }
    }
}
