import SwiftUI

/// 主应用预览和 WidgetKit 共同使用这一张表，按组件的可用尺寸排版。
struct WidgetTimetable<Controls: View>: View {
    @Environment(\.colorScheme) private var scheme
    let week: WidgetWeek
    let now: Date
    let compact: Bool
    @ViewBuilder let navigate: (Date, WidgetWeekButton) -> Controls

    var body: some View {
        VStack(spacing: compact ? 1 : 3) {
            header
            if !week.grid.bands.isEmpty {
                WeeklyBoard(
                    grid: week.grid, now: now, compact: compact, finished: week.finished,
                    nextID: week.live == nil ? week.progress.next?.id : nil)
            }
            if !week.reminders.isEmpty {
                supplementary
            } else if week.grid.bands.isEmpty {
                VStack(spacing: 6) {
                    Image(systemName: "calendar").font(.title2).foregroundStyle(.tertiary)
                    Text(week.empty).font(.subheadline.weight(.medium)).foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .padding(.horizontal, compact ? 11 : 13)
        .padding(.top, compact ? 6 : 10)
        .padding(.bottom, compact ? 8 : 13)
    }

    private var header: some View {
        HStack(spacing: compact ? 6 : 9) {
            Text(week.title)
                .font(.system(size: compact ? 15 : 18, weight: .bold))
                .layoutPriority(1)
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 7) {
                    dateRange; status
                }.fixedSize()
                if week.notice != nil || week.hasChanges || week.countdown != nil || week.live != nil
                    || week.progress.total > 0 || !week.exams.isEmpty
                {
                    status
                } else {
                    dateRange
                }
            }
            .layoutPriority(1)
            Spacer(minLength: 0)
            HStack(spacing: 0) {
                navigation(week.previous, label: "上一周", icon: "chevron.left")
                navigation(week.current, label: week.monday == week.current ? "本周" : "回本周")
                navigation(week.following, label: "下一周", icon: "chevron.right")
            }
            .buttonStyle(.plain)
            .foregroundStyle(.blue)
            .fixedSize()
            .background(Color.primary.opacity(0.045), in: Capsule())
        }
        .lineLimit(1).minimumScaleFactor(0.8)
        .padding(.leading, compact ? 5 : 4)
        .padding(.trailing, 3)
        .frame(height: compact ? 24 : 29)
    }

    private var dateRange: some View {
        Text("\(Campus.numeric(week.monday))–\(Campus.numeric(week.sunday))")
            .font(.system(size: compact ? 11 : 13, weight: .medium, design: .rounded))
            .foregroundStyle(.secondary)
    }

    @ViewBuilder private var status: some View {
        if let notice = week.notice {
            Label(notice, systemImage: "exclamationmark.triangle.fill").foregroundStyle(.orange)
                .font(.system(size: compact ? 10 : 11, weight: .medium))
        } else if week.hasChanges {
            Link(destination: URL(string: "nufetimetable://changes")!) {
                Text("排课变动").foregroundStyle(.orange).font(.system(size: compact ? 10 : 11, weight: .semibold))
            }
        } else if let active = week.live {
            HStack(spacing: 4) {
                Circle().frame(width: 5, height: 5)
                Text(active.exam ? "距交卷" : "距下课")
                Text(timerInterval: now...active.end, countsDown: true)
                    .monospacedDigit().frame(
                        width: active.end.timeIntervalSince(now) >= 3600 ? 50 : 34, alignment: .leading)
            }
            .foregroundStyle(active.exam ? Color.red : .blue)
            .font(.system(size: compact ? 10 : 11, weight: .semibold))
        } else if let exam = week.exams.first, exam.start <= (week.progress.next?.start ?? .distantFuture) {
            let count = week.exams.count
            let weekday = Campus.weekdayText(exam.start)
            let label =
                exam.start < week.monday
                ? "周一续考至 \(Campus.clock(exam.end))"
                : count == 1 ? "考试 \(weekday) \(exam.examTime)" : "\(count) 场考试 · 首场\(weekday) \(Campus.clock(exam.start))"
            Text(label)
                .font(.system(size: compact ? 10 : 11, weight: .semibold, design: .rounded))
                .foregroundStyle(exam.ink(scheme))
        } else if let countdown = week.countdown, !week.grid.bands.isEmpty || !week.reminders.isEmpty {
            Text(countdown).foregroundStyle(.secondary).font(.system(size: compact ? 10 : 11, weight: .medium))
        } else if week.progress.total > 0 {
            let progress = week.progress
            HStack(spacing: 6) {
                if let next = progress.next {
                    Text("下节 \(Campus.clock(next.start))").foregroundStyle(.blue).fontWeight(.semibold)
                }
                Text(progress.completed == progress.total ? "今天已上完" : "已上 \(progress.completed)/\(progress.total)")
                    .foregroundStyle(.secondary)
                    .accessibilityLabel("今天共 \(progress.total) 次课，已上完 \(progress.completed) 次")
            }
            .font(.system(size: compact ? 10 : 11, weight: .medium, design: .rounded))
        }
    }

    @ViewBuilder
    private func navigation(_ date: Date?, label: String, icon: String? = nil) -> some View {
        let content = WidgetWeekButton(label: label, icon: icon, compact: compact)
        if let date {
            navigate(date, content).accessibilityLabel(icon == nil ? "回到本周" : label)
        } else {
            content.opacity(0.25).accessibilityHidden(true)
        }
    }

    private var supplementary: some View {
        let expanded = week.grid.bands.isEmpty
        let limit = expanded ? (compact ? 4 : 8) : (compact ? 1 : 2)
        let rows = week.reminders
        let visible = rows.prefix(limit)
        return VStack(alignment: .leading, spacing: expanded ? 7 : 2) {
            ForEach(visible) { item in
                let muted = item.muted(at: now, finished: week.finished)
                let gray = CompletedPalette(scheme)
                let tint = muted ? gray.text : Color.inkBlue
                Link(destination: item.link) {
                    HStack(spacing: compact ? 5 : 7) {
                        Text(muted ? "已下课" : item.change?.rawValue ?? "课程")
                            .fontWeight(.semibold)
                            .foregroundStyle(tint)
                            .padding(.vertical, 1).padding(.horizontal, 4)
                            .background(tint.opacity(0.11), in: Capsule())
                        Text(Campus.weekdayText(item.start))
                        Text(item.hasTime ? Campus.interval(item.start, item.end) : item.units).monospacedDigit()
                        Text(item.name).fontWeight(.semibold).layoutPriority(0.1)
                        Spacer(minLength: 0)
                        if rows.count > visible.count && item.id == visible.last?.id {
                            Text("共 \(rows.count) 项").foregroundStyle(.secondary)
                        } else if !item.room.isEmpty {
                            Text(item.roomCode).foregroundStyle(.secondary)
                        }
                    }
                    .font(.system(size: expanded ? (compact ? 12 : 14) : (compact ? 10 : 12)))
                    .foregroundStyle(muted ? gray.text : Color.primary).lineLimit(1).minimumScaleFactor(0.8)
                    .accessibilityElement(children: .ignore).accessibilityLabel(item.spoken(at: now))
                    .padding(.horizontal, 4)
                }
            }
            if expanded { Spacer(minLength: 0) }
        }
        .padding(.top, expanded ? 6 : 0)
    }
}

struct WidgetWeekButton: View {
    let label: String
    let icon: String?
    let compact: Bool

    var body: some View {
        Group {
            if let icon {
                Image(systemName: icon).font(.system(size: compact ? 11 : 13, weight: .bold))
                    .frame(width: compact ? 31 : 35)
            } else {
                Text(label).font(.system(size: compact ? 11 : 12, weight: .semibold))
                    .frame(width: compact ? 38 : 44)
            }
        }
        .frame(height: compact ? 23 : 29).contentShape(Rectangle())
    }
}

private struct WeeklyBoard: View {
    let grid: WidgetGrid
    let now: Date
    let compact: Bool
    let finished: FinishedLessons
    let nextID: String?

    var body: some View {
        GeometryReader { geo in
            let layout = WidgetBoardLayout(
                grid: grid, now: now, width: geo.size.width, height: geo.size.height, compact: compact)
            let height = max(1, geo.size.height - layout.header)
            let showDates = !compact && (layout.widths.min() ?? 0) >= 34
            HStack(alignment: .top, spacing: layout.gap) {
                VStack(spacing: 0) {
                    Text("时间").font(.system(size: compact ? 9 : 10, weight: .medium))
                        .foregroundStyle(.secondary).frame(height: layout.header)
                    ZStack(alignment: .topLeading) {
                        ForEach(layout.labels) { slot in
                            axisLabel(slot).frame(width: layout.axis, height: slot.height, alignment: .top)
                                .offset(y: slot.y)
                        }
                    }.frame(width: layout.axis, height: height, alignment: .topLeading)
                }
                ForEach(grid.days.indices, id: \.self) { i in
                    let date = grid.days[i]
                    let today = date == Campus.day(now)
                    let width = layout.widths[i]
                    VStack(spacing: 0) {
                        Link(destination: WidgetItem.dayLink(date)) {
                            dateHeader(date, today: today, width: width, showDate: showDates)
                                .frame(width: width, height: layout.header)
                                .contentShape(Rectangle())
                        }
                        ZStack(alignment: .topLeading) {
                            RoundedRectangle(cornerRadius: 6, style: .continuous)
                                .fill(
                                    today
                                        ? Color.inkBlue.opacity(0.055)
                                        : grid.onlyExams ? Color.primary.opacity(0.022) : .clear)
                            ForEach(layout.guides.indices, id: \.self) { line in
                                Rectangle().fill(Color.primary.opacity(0.105)).frame(width: width, height: 0.5)
                                    .offset(y: layout.guides[line])
                            }
                            ForEach(layout.columns[i]) { cell in
                                let row = cell.block.primary(at: now)
                                Link(destination: row.link(on: date)) {
                                    WidgetLessonBlock(
                                        cell: cell, row: row, now: now, width: cell.width, finished: finished,
                                        next: row.id == nextID)
                                }
                                .accessibilityElement(children: .ignore)
                                .accessibilityLabel(
                                    cell.block.items.map { $0.spoken(on: date, at: now) }.joinedNonempty("，同一时段，")
                                )
                                .offset(x: cell.x, y: cell.y)
                            }
                        }
                        .frame(width: width, height: height, alignment: .topLeading)
                    }
                    .frame(width: width)
                }
            }
            .buttonStyle(.plain)
            .frame(width: geo.size.width, height: geo.size.height, alignment: .topLeading)
        }
    }

    private func dateHeader(_ day: Date, today: Bool, width: CGFloat, showDate: Bool) -> some View {
        let number = Campus.calendar.component(.day, from: day)
        let text = Campus.weekdayText(day) + (showDate ? " \(number)" : "")
        return Text(text)
            .font(.system(size: compact ? 10 : showDate ? min(11.5, width / 3.9) : 11.5, weight: today ? .bold : .medium))
            .lineLimit(1).minimumScaleFactor(0.84)
            .foregroundStyle(today ? Color.white : Color.primary.opacity(0.72))
            .frame(width: width, height: compact ? 14 : 19)
            .background(today ? Color.inkBlue : .clear, in: RoundedRectangle(cornerRadius: 6, style: .continuous))
            .accessibilityLabel("\(Campus.short(day)) \(Campus.weekdayText(day))")
    }

    @ViewBuilder private func axisLabel(_ slot: WidgetBoardLayout.Axis) -> some View {
        let band = slot.band
        let height = slot.height
        let onlyEnd = band.startClock.isEmpty && !band.endClock.isEmpty
        let first =
            !band.startClock.isEmpty
            ? band.startClock : (grid.byTime && !band.periodsOnly) || onlyEnd ? "" : band.label + "节"
        let showEnd = (!compact || grid.onlyExams) && !band.endClock.isEmpty && height >= (onlyEnd ? 12 : 26)
        VStack(spacing: 1) {
            if height >= (compact ? 6.5 : 10), !first.isEmpty {
                Text(first).font(.system(size: compact ? min(8.8, height) : 10.5, weight: .semibold, design: .rounded))
                    .foregroundStyle(.primary.opacity(0.80))
                    .padding(.top, height >= 18 ? 2 : 0)
            }
            if !compact && !grid.byTime && !band.startClock.isEmpty && height > (showEnd ? 40 : 28) {
                Text("第\(band.id)节")
                    .font(.system(size: 9, weight: .medium)).foregroundStyle(.secondary)
            }
            if showEnd {
                Spacer(minLength: 0)
                Text(band.endClock)
                    .font(.system(size: 9.5, weight: .medium, design: .rounded))
                    .foregroundStyle(.secondary)
                    .padding(.bottom, 2)
            }
        }.lineLimit(1).minimumScaleFactor(0.78)
    }
}

private struct WidgetLessonBlock: View {
    @Environment(\.colorScheme) private var scheme
    let cell: WidgetBoardLayout.Cell
    let row: WidgetItem
    let now: Date
    let width: CGFloat
    let finished: FinishedLessons
    let next: Bool

    var body: some View {
        let active = row.active(at: now) && (!row.exam || cell.block.day == Campus.day(now))
        let past = row.muted(at: now, finished: finished)
        let gray = CompletedPalette(scheme)
        let dark = scheme == .dark
        let shape = RoundedRectangle(cornerRadius: min(cell.height / 3, 7), style: .continuous)
        let tint = Color(rgb: row.color)
        Group {
            if let pair = cell.pair {
                VStack(alignment: .leading, spacing: 3) {
                    Text("撞课").font(.system(size: 9, weight: .bold))
                        .foregroundStyle(past ? gray.text : .orange).frame(maxWidth: .infinity, alignment: .leading)
                    content(pair.first, row: row)
                    Rectangle().fill(Color.primary.opacity(0.18)).frame(height: 1)
                    content(pair.second, row: pair.other)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background {
                            if pair.other.muted(at: now, finished: finished) {
                                gray.background.padding(.horizontal, -cell.padding).padding(.vertical, -3)
                            }
                        }
                }
            } else {
                content(cell.text, row: row)
            }
        }
        .multilineTextAlignment(.leading)
        .padding(.horizontal, cell.padding)
        .frame(width: width, height: cell.height, alignment: .leading)
        .background(past ? gray.background : tint.opacity(row.cancelled ? 0.05 : (dark ? 0.28 : 0.145)))
        .clipShape(shape)
        .overlay {
            if active {
                shape.strokeBorder(tint, lineWidth: cell.height < 38 ? 1 : 1.8)
            } else if row.exam {
                shape.strokeBorder(tint.opacity(0.8), lineWidth: 1)
            } else if row.pending(at: now) && (row.change != nil || cell.pair != nil) {
                shape.strokeBorder(.orange, style: StrokeStyle(lineWidth: 1.1, dash: row.cancelled ? [3, 2] : []))
            } else if next {
                shape.strokeBorder(tint, style: StrokeStyle(lineWidth: 1.1, dash: [4, 2]))
            }
        }
        .contentShape(Rectangle())
    }

    private func content(_ card: WidgetCard, row: WidgetItem) -> some View {
        let muted = row.muted(at: now, finished: finished)
        let gray = CompletedPalette(scheme)
        let ink = muted ? gray.text : row.ink(scheme)
        let dark = scheme == .dark
        return VStack(alignment: .leading, spacing: card.gap) {
            if let clock = card.clock ?? (card.roomBadge ? card.room : nil) {
                if row.exam {
                    line(clock, weight: .bold, rounded: true)
                        .foregroundStyle(.white)
                        .frame(maxWidth: .infinity)
                        .background(Color(rgb: 0xab352a), in: RoundedRectangle(cornerRadius: 3))
                } else {
                    line(clock, weight: .semibold, rounded: true).foregroundStyle(ink)
                }
            }
            if card.inline, let room = card.room {
                HStack(spacing: card.gap) {
                    line(card.title, weight: .semibold).foregroundStyle(muted ? gray.text : Color.primary)
                    line(room, weight: .medium).foregroundStyle(ink)
                }
            } else {
                line(card.title, weight: row.exam ? .bold : .semibold)
                    .foregroundStyle(
                        row.exam ? ink : muted ? gray.text : row.cancelled ? Color.orange : Color.primary.opacity(0.93))
                if let room = card.room, !card.roomBadge {
                    line(room, weight: .medium).foregroundStyle(
                        muted ? gray.text : Color.primary.opacity(dark ? 0.82 : 0.73))
                }
            }
            if let extra = card.extra { line(extra, weight: .regular).foregroundStyle(muted ? gray.text : Color.secondary) }
        }
    }

    private func line(_ text: WidgetCard.Line, weight: Font.Weight, rounded: Bool = false) -> some View {
        Text(verbatim: text.text)
            .font(.system(size: text.size, weight: weight, design: rounded ? .rounded : .default))
            .lineLimit(max(1, text.text.split(separator: "\n").count))
            .minimumScaleFactor(0.84)
            .fixedSize(horizontal: false, vertical: true)
            .frame(height: text.height)
    }
}

extension WidgetItem {
    func spoken(on day: Date, at now: Date) -> String {
        guard exam, day > currentDate else { return spoken(at: now) }
        return [
            Campus.weekdayText(day), "跨日考试", name, "至 " + Campus.clock(end), room.or("考场待定"),
            active(at: now) && day == Campus.day(now) ? "考试中" : "",
        ].joinedNonempty()
    }

    var spoken: String {
        if exam {
            return [Campus.weekdayText(start), "考试", name, units == "考试" ? "" : units, examTime, room.or("考场待定")]
                .joinedNonempty()
        }
        return [
            Campus.weekdayText(start), units, name, hasTime ? Campus.interval(start, end) : "", room,
            teacher ?? "", change?.rawValue ?? "", former ?? "",
        ].joinedNonempty()
    }

    static func dayLink(_ date: Date) -> URL { URL(string: "nufetimetable://day?date=\(Campus.ymd(date))")! }

    var link: URL { link(on: start) }

    func link(on day: Date) -> URL {
        if cancelled { return URL(string: "nufetimetable://changes")! }
        if exam { return URL(string: "nufetimetable://exams?date=\(Campus.ymd(day))")! }
        return Self.dayLink(start)
    }

    // 浅色底压暗文字，深色底提亮文字，避免自定义课程使用纯黄、白色等浅色时看不清。
    func ink(_ scheme: ColorScheme) -> Color {
        func channel(_ shift: Int) -> Double {
            let c = Double((color >> shift) & 255) / 255
            return scheme == .dark ? 0.68 + c * 0.32 : c * 0.57
        }
        return Color(.sRGB, red: channel(16), green: channel(8), blue: channel(0))
    }
}
