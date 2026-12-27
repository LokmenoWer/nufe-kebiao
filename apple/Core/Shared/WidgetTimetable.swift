import SwiftUI

/// 主应用预览和 WidgetKit 共同使用这一张表，按组件的可用尺寸排版。
struct WidgetTimetable<Controls: View>: View {
    let week: WidgetWeek
    let now: Date
    let compact: Bool
    @ViewBuilder let navigate: (Date, WidgetWeekButton) -> Controls

    var body: some View {
        VStack(spacing: compact ? 2 : 5) {
            header
            if !week.grid.bands.isEmpty {
                WeeklyBoard(grid: week.grid, now: now, compact: compact)
            }
            if !week.reminders.isEmpty {
                supplementary
            } else if week.grid.bands.isEmpty {
                VStack(spacing: 6) {
                    Image(systemName: "calendar").font(.title2).foregroundStyle(.tertiary)
                    Text("这周没有排课").font(.subheadline.weight(.medium)).foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .padding(.horizontal, compact ? 11 : 13)
        .padding(.top, compact ? 6 : 11)
        .padding(.bottom, compact ? 10 : 14)
    }

    private var header: some View {
        HStack(spacing: compact ? 6 : 9) {
            Text(week.number > 0 ? "第 \(week.number) 周" : "一周课表")
                .font(.system(size: compact ? 14 : 18, weight: .bold))
                .layoutPriority(1)
            Text("\(Campus.numeric(week.monday)) – \(Campus.numeric(week.sunday))")
                .font(.system(size: compact ? 11 : 13, weight: .medium, design: .rounded))
                .foregroundStyle(.secondary)
            if week.expired {
                Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
                    .font(.caption).accessibilityLabel("请重新登录")
            }
            Spacer(minLength: 0)
            HStack(spacing: 0) {
                navigation(week.previous, label: "上一周", icon: "chevron.left")
                navigation(week.current, label: week.monday == week.current ? "本周" : "回本周")
                navigation(week.following, label: "下一周", icon: "chevron.right")
            }
            .buttonStyle(.plain)
            .foregroundStyle(Color.accentColor)
            .background(Color.accentColor.opacity(0.09), in: Capsule())
        }
        .lineLimit(1).minimumScaleFactor(0.8)
        .padding(.leading, compact ? 5 : 4)
        .padding(.trailing, 3)
        .frame(height: compact ? 23 : 29)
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
        let first = rows.firstIndex { $0.end > now } ?? 0
        let index = min(first, max(0, rows.count - limit))
        let visible = rows.dropFirst(index).prefix(limit)
        return VStack(alignment: .leading, spacing: expanded ? 7 : 2) {
            ForEach(visible) { item in
                Link(destination: item.link) {
                    HStack(spacing: compact ? 5 : 7) {
                        Text(item.exam ? "考试" : "课程")
                            .fontWeight(.semibold)
                            .foregroundStyle(item.exam ? Color.red : .inkBlue)
                            .padding(.vertical, 1).padding(.horizontal, 4)
                            .background((item.exam ? Color.red : .inkBlue).opacity(0.11), in: Capsule())
                        Text(Campus.weekdayText(item.start))
                        Text(Campus.interval(item.start, item.end)).monospacedDigit()
                        Text(item.name).fontWeight(.semibold).layoutPriority(0.1)
                        Spacer(minLength: 0)
                        if rows.count > visible.count && item.id == visible.last?.id {
                            Text("共 \(rows.count) 项").foregroundStyle(.secondary)
                        } else if !item.room.isEmpty {
                            Text(item.roomCode).foregroundStyle(.secondary)
                        }
                    }
                    .font(.system(size: expanded ? (compact ? 12 : 14) : (compact ? 10 : 12)))
                    .foregroundStyle(.primary).lineLimit(1).minimumScaleFactor(0.8)
                    .accessibilityElement(children: .ignore).accessibilityLabel(item.spoken)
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

    var body: some View {
        GeometryReader { geo in
            let gap: CGFloat = compact ? 2 : 3
            let axis: CGFloat = compact ? (grid.byTime ? 29 : 25) : 36
            let width = max(1, (geo.size.width - axis) / CGFloat(grid.days.count) - gap)
            let dayHeight: CGFloat = compact ? 15 : 24
            let height = max(1, geo.size.height - dayHeight)
            ZStack(alignment: .topLeading) {
                ForEach(grid.bands) { band in
                    let y = (grid.positions[band.id] ?? 0) * height
                    let end = (grid.positions[band.end] ?? 0) * height
                    Rectangle()
                        .fill(Color.primary.opacity(!grid.byTime && [6, 11].contains(band.id) ? 0.16 : 0.07))
                        .frame(height: 0.5)
                        .offset(y: dayHeight + y)
                    axisLabel(band, height: end - y)
                        .frame(width: axis, height: max(0, end - y))
                        .offset(y: dayHeight + y)
                }
                HStack(alignment: .top, spacing: gap) {
                    Text(grid.byTime ? "时间" : "节次")
                        .font(.system(size: compact ? 9 : 11, weight: .semibold))
                        .foregroundStyle(.secondary).frame(width: axis, height: dayHeight)
                    ForEach(grid.days.indices, id: \.self) { i in
                        let day = grid.days[i]
                        let today = day == Campus.day(now)
                        VStack(spacing: 0) {
                            dateHeader(day, today: today, width: width).frame(height: dayHeight)
                            ZStack(alignment: .topLeading) {
                                RoundedRectangle(cornerRadius: 5)
                                    .fill(today ? Color.inkBlue.opacity(0.07) : Color.primary.opacity(0.025))
                                ForEach(grid.columns[i]) { block in
                                    let y = (grid.positions[block.top] ?? 0) * height
                                    let end = (grid.positions[block.bottom] ?? 0) * height
                                    let h = max(1, end - y - (compact ? 1 : 2))
                                    WidgetLessonBlock(block: block, now: now, width: width, height: h)
                                        .offset(y: y + (compact ? 0.5 : 1))
                                }
                            }
                            .frame(width: width, height: height)
                        }
                        .frame(width: width)
                    }
                }
            }
            .frame(width: geo.size.width, height: geo.size.height, alignment: .topLeading)
        }
    }

    private func dateHeader(_ day: Date, today: Bool, width: CGFloat) -> some View {
        let number = Campus.calendar.component(.day, from: day)
        let prefix = width >= 40 ? Campus.weekdayText(day) : Campus.weekdays[Campus.weekday(day) - 1]
        return Text("\(prefix) \(number)")
            .font(
                .system(size: compact ? 10 : (width < 48 ? 10.5 : 12), weight: today ? .bold : .semibold, design: .rounded)
            )
            .lineLimit(1).minimumScaleFactor(0.8)
            .foregroundStyle(today ? Color.white : Color.primary.opacity(0.78))
            .padding(.horizontal, today ? 3 : 1)
            .frame(width: width, height: compact ? 14 : 20)
            .background(today ? Color.inkBlue : .clear, in: Capsule())
            .accessibilityLabel("\(Campus.short(day)) \(Campus.weekdayText(day))")
    }

    private func axisLabel(_ band: WidgetGrid.Band, height: CGFloat) -> some View {
        let small = !compact && !grid.byTime && height < 28 && band.end == band.id + 1
        return HStack(spacing: 1) {
            if height >= 6 {
                let label = Text(band.label)
                    .font(.system(size: compact ? min(9, height + 1.3) : 11, weight: .semibold, design: .rounded))
                    .foregroundStyle(.primary.opacity(band.empty ? 0.5 : 0.76))
                    .fixedSize(horizontal: false, vertical: true)
                if small && !band.startClock.isEmpty && !band.endClock.isEmpty {
                    label
                    clocks(band, height: height, small: true)
                } else if small && height >= 19 {
                    VStack(spacing: 0) {
                        label
                        clocks(band, height: height, small: true)
                    }
                } else {
                    VStack(spacing: 1) {
                        label
                        if !compact && !grid.byTime && height >= 27 {
                            clocks(band, height: height, small: false)
                        }
                    }
                }
            }
        }
        .lineLimit(1).minimumScaleFactor(0.78)
    }

    private func clocks(_ band: WidgetGrid.Band, height: CGFloat, small: Bool) -> some View {
        VStack(spacing: 0) {
            if !band.startClock.isEmpty { Text(band.startClock) }
            if !band.endClock.isEmpty && (band.startClock.isEmpty || height >= (small ? 20 : 39)) {
                Text(band.startClock.isEmpty ? "–" + band.endClock : band.endClock)
            }
        }
        .font(.system(size: small ? 8.5 : 9.5, weight: .medium, design: .rounded))
        .foregroundStyle(.secondary)
    }
}

private struct WidgetLessonBlock: View {
    @Environment(\.colorScheme) private var scheme
    let block: WidgetGrid.Block
    let now: Date
    let width: CGFloat
    let height: CGFloat

    private var fontSize: CGFloat {
        if height < 12 { return min(9, height + 0.5) }
        if height < 21 { return width < 35 ? 9.5 : 10 }
        if height < 43 && width < 64 { return 10.5 }
        if width < 47 { return 11 }
        return width < 70 ? 12 : 13
    }

    var body: some View {
        let row = block.items.first { $0.active(at: now) } ?? block.items[0]
        let active = row.active(at: now)
        let tint = Color(rgb: row.color)
        let ink = row.ink(scheme)
        let shape = RoundedRectangle(cornerRadius: min(height / 4, 6), style: .continuous)
        let nameSize = fontSize
        let roomSize: CGFloat = width < 40 ? 8.5 : (width < 47 ? 9.5 : 10.5)
        let info = block.items.count > 1 ? "另 \(block.items.count - 1) 门" : row.roomCode
        let longName = CGFloat(row.name.count) * nameSize > width * 1.12
        let showRoom = height >= (longName ? 36 : 25) && !info.isEmpty
        let showTime = height >= 64 && row.hasTime && width >= 58
        let space = height - (showRoom ? roomSize + 3 : 0) - (showTime ? 13 : 0)
        let nameLines = max(space >= 18 ? 2 : 1, min(4, Int(space / (nameSize * 0.95))))
        VStack(spacing: height < 40 ? 0 : 1) {
            let title = !showRoom && block.items.count > 1 ? "+\(block.items.count - 1) \(row.name)" : row.name
            Text(title).font(.system(size: longName && height < 21 ? min(9, nameSize) : nameSize, weight: .semibold))
                .lineLimit(nameLines).minimumScaleFactor(0.8)
            if showRoom {
                Text(info)
                    .font(.system(size: roomSize, weight: .medium, design: .rounded))
                    .lineLimit(1).minimumScaleFactor(0.77)
                    .foregroundStyle(ink.opacity(0.94))
            }
            if showTime {
                Text(Campus.interval(row.start, row.end))
                    .font(.system(size: 9.5, design: .rounded))
                    .lineLimit(1).minimumScaleFactor(0.76)
            }
        }
        .multilineTextAlignment(.center)
        .foregroundStyle(ink)
        .padding(.horizontal, 1)
        .frame(width: width, height: height)
        .background(tint.opacity(scheme == .dark ? 0.32 : 0.16))
        .clipShape(shape)
        .overlay { if active { shape.strokeBorder(tint, lineWidth: 2) } }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(block.items.map(\.spoken).joinedNonempty("，同一时段，"))
    }
}

extension WidgetItem {
    var spoken: String {
        [Campus.weekdayText(start), units, name, hasTime ? Campus.interval(start, end) : "", room].joinedNonempty()
    }
    var link: URL {
        URL(string: "nufetimetable://\(exam ? "exams" : "day")?date=\(Campus.ymd(start))")!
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
