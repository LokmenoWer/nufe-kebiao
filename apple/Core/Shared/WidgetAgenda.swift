import SwiftUI

/// 小号突出一门课。中号显示同一天的课程，大号空间足够时再列下一个有安排的日期。
struct WidgetAgenda: View {
    enum Size { case small, medium, large }
    let snapshot: WidgetSnapshot
    let now: Date
    let size: Size
    var mode: WidgetDayMode = .upcoming
    var list = false
    var finished: FinishedLessons = .gray
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        if let day = WidgetDay(snapshot, from: now, mode: mode, finished: finished) {
            let focus = day.focus(at: now)
            if size != .small {
                agenda(day, focus: focus)
            } else if list && (day.remaining(at: now).count >= 2 || mode == .today && day.items.count >= 2) {
                smallList(day)
            } else if let focus {
                focusCard(focus, day: day)
            } else {
                completed(day)
            }
        } else {
            VStack(alignment: .leading, spacing: 9) {
                Label("南财课表", systemImage: "calendar").font(.headline).foregroundStyle(Color.accentColor)
                Text(snapshot.notice(at: now) ?? snapshot.emptyText(at: now, mode: mode)).font(.subheadline.weight(.medium))
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
        }
    }

    private func completed(_ day: WidgetDay) -> some View {
        let classes = day.items.filter { !$0.cancelled && !$0.exam }
        return VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 5) {
                Text("今天").fontWeight(.semibold)
                Text(Campus.numeric(day.date)).foregroundStyle(.secondary)
                Spacer(minLength: 1)
                Image(systemName: "checkmark.circle.fill").foregroundStyle(.secondary)
            }.font(.system(size: 12, design: .rounded))
            Spacer(minLength: 1)
            Text(classes.isEmpty ? "今天停课" : "\(classes.count) 次课已结束").font(.system(size: 17, weight: .bold))
            if let last = classes.max(by: { $0.end < $1.end }) ?? day.items.last {
                Text(last.name).font(.system(size: 13, weight: .medium))
                    .foregroundStyle(last.muted(at: now, finished: finished) ? Color.secondary : last.ink(scheme))
            }
            Spacer(minLength: 1)
            if let notice = snapshot.notice(at: now) {
                Text(notice).font(.caption2).foregroundStyle(.orange)
            } else if let last = classes.max(by: { $0.end < $1.end }) {
                Text("最后下课 · " + (last.hasTime ? Campus.clock(last.end) : last.units))
                    .font(.system(size: 12, weight: .medium, design: .rounded)).foregroundStyle(.secondary)
            }
        }
        .lineLimit(1).minimumScaleFactor(0.8)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
    }

    private func smallList(_ day: WidgetDay) -> some View {
        let remaining = day.remaining(at: now)
        let rows =
            mode == .today && remaining.count < 2 ? Array(day.visible(at: now, limit: 2)) : Array(remaining.prefix(2))
        return VStack(alignment: .leading, spacing: 3) {
            HStack {
                Text(Campus.relative(day.date, now: now)).fontWeight(.bold)
                Spacer(minLength: 0)
                if let notice = snapshot.notice(at: now) {
                    Text(notice).foregroundStyle(.orange)
                } else if day.items.contains(where: \.cancelled) {
                    Text("有停课").foregroundStyle(.orange)
                } else {
                    Text(
                        remaining.isEmpty
                            ? "已结束" : remaining.count > 2 ? "另有 \(remaining.count - 2) 项" : Campus.weekdayText(day.date)
                    )
                    .foregroundStyle(.secondary)
                }
            }.font(.system(size: 12))
            ForEach(rows) { row in
                let muted = row.muted(at: now, finished: finished)
                Spacer(minLength: 1)
                HStack(spacing: 6) {
                    Capsule().fill(muted ? Color.gray : Color(rgb: row.color)).frame(width: 3, height: 31)
                    VStack(alignment: .leading, spacing: 2) {
                        Text([row.change?.rawValue ?? (row.exam ? "考试" : ""), row.name].joinedNonempty(" "))
                            .font(.system(size: 14, weight: .semibold)).foregroundStyle(muted ? Color.secondary : .primary)
                        Text([row.hasTime ? Campus.clock(row.start) : row.units, row.roomCode].joinedNonempty())
                            .font(.system(size: 12, weight: .medium, design: .rounded)).foregroundStyle(
                                muted ? Color.secondary : row.ink(scheme))
                    }
                }.accessibilityElement(children: .ignore).accessibilityLabel(row.spoken(at: now))
            }
        }
        .lineLimit(1).minimumScaleFactor(0.78)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
    }

    private func focusCard(_ row: WidgetItem, day: WidgetDay) -> some View {
        let active = row.active(at: now)
        let same = day.date == Campus.day(now)
        let tint = row.ink(scheme)
        return VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 5) {
                Circle().fill(Color(rgb: row.color)).frame(width: 7, height: 7)
                Text(
                    row.change?.rawValue
                        ?? (active
                            ? (row.exam ? "考试中" : "上课中")
                            : same ? (row.exam ? "下一场" : "下一节") : Campus.relative(row.start, now: now))
                )
                .foregroundStyle(tint)
                Spacer(minLength: 0)
                Text(row.exam && !active ? "考试" : Campus.weekdayText(day.date)).foregroundStyle(.secondary)
                warning
            }
            .font(.system(size: 12, weight: .semibold))
            Spacer(minLength: 0)
            Text(row.hasTime ? Campus.interval(row.start, row.end) : row.units)
                .font(.system(size: 17, weight: .bold, design: .rounded))
            Text(row.name).font(.system(size: 17, weight: .semibold)).lineLimit(2).minimumScaleFactor(0.72)
            place(row, font: 13)
            Spacer(minLength: 0)
            if row.cancelled || day.items.contains(where: \.cancelled) {
                Text(row.cancelled ? "点击查看变动" : "当天有停课").font(.system(size: 12, weight: .semibold)).foregroundStyle(.orange)
            } else if same && row.hasTime {
                timer(row)
            } else {
                Text(row.hasTime ? (day.note ?? row.units) : "时间待定")
                    .font(.system(size: 12, weight: .bold)).foregroundStyle(tint)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
        .lineLimit(1).minimumScaleFactor(0.8)
    }

    private func agenda(_ day: WidgetDay, focus: WidgetItem?) -> some View {
        let large = size == .large
        let previewNext = large ? day.items.count <= 3 : day.items.count == 1 && day.date == Campus.day(now)
        let second =
            mode != .today && previewNext ? WidgetDay(snapshot, from: day.date, mode: .tomorrow, finished: finished) : nil
        return GeometryReader { geo in
            let header: CGFloat = large ? 30 : 23
            let gap: CGFloat = large ? 5 : 3
            let available = geo.size.height - header - (second == nil ? 0 : header + 10)
            let limit = large ? max(4, Int(available / 39)) : (geo.size.height >= 119 ? 4 : 3)
            let firstLimit = min(day.items.count, limit)
            let nextLimit = min(large ? max(0, limit - firstLimit) : 1, second?.items.count ?? 0)
            let height =
                min(large ? 76 : firstLimit == 1 ? 100 : 60, available / CGFloat(max(1, firstLimit + nextLimit))) - gap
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
                if (focus != nil || mode == .today), let notice = snapshot.notice(at: now) {
                    Text(notice).foregroundStyle(.orange).font(.system(size: 12, weight: .semibold))
                } else if let focus, focus.hasTime, !focus.cancelled, day.date == Campus.day(now) {
                    timer(focus)
                } else if focus != nil, let note = day.note {
                    Text(note).font(.system(size: 12, weight: .medium)).foregroundStyle(.secondary)
                } else if mode == .today && focus == nil {
                    Text("今天已结束").font(.system(size: 12, weight: .medium)).foregroundStyle(.secondary)
                } else if visible.count == day.items.count {
                    Text(
                        day.items.contains { $0.exam || $0.cancelled } ? "\(day.items.count) 项安排" : "\(day.items.count) 次课"
                    )
                    .font(.system(size: 12, weight: .medium)).foregroundStyle(.secondary)
                }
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
        let ended = row.phase(at: now) == .finished
        let muted = row.muted(at: now, finished: finished)
        let gray = CompletedPalette(scheme)
        let tint = muted ? gray.accent : Color(rgb: row.color)
        return HStack(spacing: tall ? 10 : 7) {
            if tall && row.hasTime {
                VStack(alignment: .leading, spacing: 1) {
                    Text(Campus.clock(row.start)).font(.system(size: 15, weight: .semibold, design: .rounded))
                    Text(Campus.clock(row.end)).font(.system(size: 12, design: .rounded)).foregroundStyle(
                        muted ? gray.text : Color.secondary)
                }
                .frame(width: 48)
            } else {
                Text(row.hasTime ? Campus.interval(row.start, row.end) : row.units)
                    .font(.system(size: 12, weight: .medium, design: .rounded))
                    .frame(width: 79, alignment: .leading)
            }
            Capsule().fill(tint).frame(width: 3, height: min(max(height - 5, 1), 36))
            VStack(alignment: .leading, spacing: 1) {
                Text(row.name).strikethrough(row.cancelled).font(.system(size: height >= 38 ? 15 : 14, weight: .semibold))
                    .lineLimit(height >= 57 ? 2 : 1)
                if tall { place(row, font: height >= 38 ? 12 : 11) }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            if ended && !tall {
                Image(systemName: "checkmark.circle.fill").font(.system(size: 10)).foregroundStyle(gray.accent)
            } else if ended || row.change != nil || row.exam || (tall && !row.units.isEmpty) {
                Text(ended ? "已下课" : row.change?.rawValue ?? (row.exam ? (row.active(at: now) ? "考试中" : "考试") : row.units))
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(muted ? gray.text : row.change != nil && !ended ? Color.orange : row.ink(scheme))
                    .padding(.horizontal, 6).padding(.vertical, 3)
                    .background(tint.opacity(0.13), in: Capsule())
            }
            if !tall && !row.room.isEmpty {
                Text(row.roomCode).font(.system(size: 12, weight: .medium)).foregroundStyle(
                    muted ? gray.text : Color.secondary
                )
                .frame(maxWidth: 73, alignment: .trailing)
            }
        }
        .padding(.horizontal, 6)
        .frame(height: height)
        .foregroundStyle(muted ? gray.text : Color.primary)
        .lineLimit(1).minimumScaleFactor(0.8)
        .background(
            muted ? gray.background : selected || row.exam ? tint.opacity(0.13) : Color.primary.opacity(0.035),
            in: RoundedRectangle(cornerRadius: 8)
        )
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(row.spoken(at: now))
    }

    @ViewBuilder private var warning: some View {
        if let note = snapshot.notice(at: now) {
            Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
                .font(.caption).accessibilityLabel(note)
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
            Text([row.room.or("地点待定"), row.former ?? row.teacher ?? ""].joinedNonempty()).fixedSize()
            Text([row.roomCode, row.former ?? row.teacher ?? ""].joinedNonempty()).fixedSize()
            Text(row.room.or("地点待定")).fixedSize()
            Text(row.roomCode.or("地点待定"))
        }
        .font(.system(size: font, weight: .medium)).lineLimit(1).foregroundStyle(
            row.muted(at: now, finished: finished) ? CompletedPalette(scheme).text : Color.secondary)
    }
}
