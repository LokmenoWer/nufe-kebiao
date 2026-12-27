import SwiftUI

/// 小号突出一门课。中号显示同一天的课程，大号空间足够时再列下一个有安排的日期。
struct WidgetAgenda: View {
    enum Size { case small, medium, large }
    let snapshot: WidgetSnapshot
    let now: Date
    let size: Size
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        if let day = WidgetDay(snapshot, from: now), let focus = day.focus(at: now) {
            if size == .small {
                focusCard(focus)
            } else {
                agenda(day, focus: focus)
            }
        } else {
            VStack(alignment: .leading, spacing: 9) {
                Label("南财课表", systemImage: "calendar").font(.headline).foregroundStyle(Color.accentColor)
                Text("暂无后续安排").font(.subheadline.weight(.medium))
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
        }
    }

    private func focusCard(_ row: WidgetItem) -> some View {
        let active = row.active(at: now)
        let same = row.currentDate == Campus.day(now)
        let tint = row.ink(scheme)
        return VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 5) {
                Circle().fill(Color(rgb: row.color)).frame(width: 7, height: 7)
                Text(active ? (row.exam ? "考试中" : "上课中") : Campus.relative(row.start, now: now))
                    .foregroundStyle(tint)
                Spacer(minLength: 0)
                Text(row.exam ? "考试" : Campus.weekdayText(row.start)).foregroundStyle(.secondary)
                warning
            }
            .font(.system(size: 12, weight: .semibold))
            Spacer(minLength: 0)
            Text(row.name).font(.system(size: 20, weight: .bold)).lineLimit(2).minimumScaleFactor(0.72)
            place(row, font: 13)
            Text(row.hasTime ? Campus.interval(row.start, row.end) : row.units)
                .font(.system(size: 13, weight: .medium, design: .rounded))
            Spacer(minLength: 0)
            if same && row.hasTime {
                timer(row)
            } else {
                Text(row.hasTime ? row.units : "时间待定")
                    .font(.system(size: 12, weight: .bold)).foregroundStyle(tint)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
        .lineLimit(1).minimumScaleFactor(0.8)
    }

    private func agenda(_ day: WidgetDay, focus: WidgetItem) -> some View {
        let large = size == .large
        let second = large && day.items.count <= 3 ? WidgetDay(snapshot, from: Campus.adding(1, to: day.date)) : nil
        return GeometryReader { geo in
            let header: CGFloat = large ? 30 : 23
            let gap: CGFloat = large ? 5 : 3
            let available = geo.size.height - header - (second == nil ? 0 : header + 10)
            let limit = large ? max(4, Int(available / 39)) : (geo.size.height >= 119 ? 4 : 3)
            let firstLimit = min(day.items.count, limit)
            let nextLimit = min(max(0, limit - firstLimit), second?.items.count ?? 0)
            let height = min(large ? 76 : 60, available / CGFloat(max(1, firstLimit + nextLimit))) - gap
            VStack(spacing: 0) {
                group(day, focus: focus, limit: firstLimit, height: height, header: header, gap: gap)
                if let second {
                    Spacer(minLength: 10)
                    group(second, focus: nil, limit: nextLimit, height: height, header: header, gap: gap)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        }
    }

    private func group(
        _ day: WidgetDay, focus: WidgetItem?, limit: Int, height: CGFloat, header: CGFloat, gap: CGFloat
    ) -> some View {
        let visible = day.visible(at: now, limit: limit)
        let relative = Campus.relative(day.date, now: now)
        let close = Campus.distance(now, day.date) <= 2
        return VStack(spacing: gap) {
            HStack(spacing: 7) {
                Text(relative).font(.system(size: size == .large ? 19 : 17, weight: .bold))
                Text([close ? Campus.numeric(day.date) : "", Campus.weekdayText(day.date)].joinedNonempty(" "))
                    .font(.system(size: 12, weight: .medium, design: .rounded)).foregroundStyle(.secondary)
                Spacer(minLength: 0)
                if visible.count < day.items.count {
                    Text("\(visible.count)/\(day.items.count)")
                        .font(.system(size: 11, weight: .medium, design: .rounded)).foregroundStyle(.secondary)
                        .accessibilityLabel("显示 \(visible.count) 项，共 \(day.items.count) 项")
                }
                if let focus, focus.hasTime, day.date == Campus.day(now) {
                    timer(focus)
                } else if visible.count == day.items.count {
                    Text(day.items.contains(where: \.exam) ? "\(day.items.count) 项安排" : "\(day.items.count) 次课")
                        .font(.system(size: 12, weight: .medium)).foregroundStyle(.secondary)
                }
                if focus != nil { warning }
            }
            .lineLimit(1).minimumScaleFactor(0.8)
            .frame(height: header)
            ForEach(visible) { row in
                Link(destination: row.link) {
                    line(row, height: max(1, height), selected: focus?.id == row.id && day.date == Campus.day(now))
                }
            }
        }
    }

    private func line(_ row: WidgetItem, height: CGFloat, selected: Bool) -> some View {
        let tall = height >= 34
        let ended = row.hasTime && row.end <= now
        let tint = Color(rgb: row.color)
        return HStack(spacing: tall ? 10 : 7) {
            if tall && row.hasTime {
                VStack(alignment: .leading, spacing: 1) {
                    Text(Campus.clock(row.start)).font(.system(size: 15, weight: .semibold, design: .rounded))
                    Text(Campus.clock(row.end)).font(.system(size: 12, design: .rounded)).foregroundStyle(.secondary)
                }
                .frame(width: 48)
            } else {
                Text(row.hasTime ? Campus.interval(row.start, row.end) : row.units)
                    .font(.system(size: 12, weight: .medium, design: .rounded))
                    .frame(width: 79, alignment: .leading)
            }
            Capsule().fill(tint).frame(width: 3, height: min(max(height - 5, 1), 36))
            VStack(alignment: .leading, spacing: 1) {
                Text(row.name).font(.system(size: height >= 38 ? 15 : 14, weight: .semibold))
                    .lineLimit(height >= 57 ? 2 : 1)
                if tall { place(row, font: height >= 38 ? 12 : 11) }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            if row.exam || (tall && !row.units.isEmpty) {
                Text(row.exam ? "考试" : row.units)
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(row.ink(scheme))
                    .padding(.horizontal, 6).padding(.vertical, 3)
                    .background(tint.opacity(0.13), in: Capsule())
            }
            if !tall && !row.room.isEmpty {
                Text(row.roomCode).font(.system(size: 12, weight: .medium)).foregroundStyle(.secondary)
                    .frame(maxWidth: 73, alignment: .trailing)
            }
        }
        .padding(.horizontal, 6)
        .frame(height: height)
        .foregroundStyle(.primary)
        .lineLimit(1).minimumScaleFactor(0.8)
        .background(selected ? tint.opacity(0.13) : Color.primary.opacity(0.035), in: RoundedRectangle(cornerRadius: 8))
        .opacity(ended ? 0.65 : 1)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(row.spoken)
    }

    @ViewBuilder private var warning: some View {
        if snapshot.expired {
            Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
                .font(.caption).accessibilityLabel("请重新登录")
        }
    }

    private func timer(_ row: WidgetItem) -> some View {
        let active = row.active(at: now)
        return HStack(spacing: 4) {
            Text(active ? (row.exam ? "距交卷" : "距下课") : (row.exam ? "距开考" : "距上课"))
            Text(timerInterval: now...(active ? row.end : row.start), countsDown: true)
                .monospacedDigit().frame(width: 63, alignment: .leading)
        }
        .font(.system(size: 13, weight: .semibold, design: .rounded)).foregroundStyle(row.ink(scheme))
    }

    private func place(_ row: WidgetItem, font: CGFloat) -> some View {
        ViewThatFits(in: .horizontal) {
            Text(row.room.or("地点待定")).fixedSize()
            Text(row.roomCode)
        }
        .font(.system(size: font, weight: .medium)).lineLimit(1).foregroundStyle(.secondary)
    }
}
