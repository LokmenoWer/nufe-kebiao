import SwiftUI

struct WeekGrid: View {
    let agenda: Agenda
    let selected: Date
    let now: Date
    var hideWeekend: Bool
    var rowHeight: CGFloat
    let dayAction: (Date) -> Void
    let open: (Meeting) -> Void
    var readOnly = false
    @State private var overlap: WeekLayout.Block?
    @Environment(\.colorScheme) private var scheme
    @ScaledMetric(relativeTo: .caption) private var scale = 1.0
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        if typeSize.isAccessibilitySize {
            let layout = WeekLayout(agenda: agenda, selected: selected, hideWeekend: hideWeekend)
            VStack(alignment: .leading, spacing: 16) {
                ForEach(layout.days, id: \.self) { day in
                    let rows = agenda.on(day)
                    VStack(spacing: 0) {
                        Button {
                            dayAction(day)
                        } label: {
                            VStack(alignment: .leading, spacing: 6) {
                                Text(Campus.weekdayText(day) + " " + Campus.short(day)).font(.headline)
                                Text(rows.isEmpty ? "当天没有排课" : "\(rows.count) 次课")
                                    .font(.subheadline).foregroundStyle(.secondary)
                            }
                            .interactiveArea().padding()
                        }.buttonStyle(.plain).foregroundStyle(day == selected ? Color.brand : Color.primary)
                        ForEach(rows) { row in
                            Divider()
                            Button {
                                open(row)
                            } label: {
                                CourseRow(
                                    meeting: row, now: now, conflicts: !agenda.conflicts(with: row).isEmpty,
                                    showTeacher: false, note: false)
                            }.buttonStyle(ScheduleTapStyle(bottom: row.id == rows.last?.id ? 18 : 0))
                        }
                    }
                    .background(Color.panel, in: RoundedRectangle(cornerRadius: 18))
                }
            }
        } else {
            grid
        }
    }

    private var grid: some View {
        let layout = WeekLayout(agenda: agenda, selected: selected, hideWeekend: hideWeekend)
        let height = rowHeight * min(max(1, scale), 1.6)
        let total = height * CGFloat(layout.periods.count)
        let header: CGFloat = 47
        let gap: CGFloat = 3
        let axis: CGFloat = 37
        return GeometryReader { geo in
            let width = max(1, (geo.size.width - axis - gap * CGFloat(layout.days.count)) / CGFloat(layout.days.count))
            HStack(alignment: .top, spacing: gap) {
                VStack(spacing: 0) {
                    Text(layout.byTime ? "时间" : "节次")
                        .font(.caption2.weight(.medium)).foregroundStyle(.secondary).lineLimit(1).minimumScaleFactor(0.65)
                        .frame(height: header)
                    ForEach(layout.periods) { period in
                        VStack(spacing: 2) {
                            if !layout.byTime {
                                Text(String(period.id)).font(.system(size: 12, weight: .semibold, design: .rounded))
                            }
                            if !period.start.isEmpty { Text(period.start).font(.system(size: 9, design: .rounded)) }
                            if !period.end.isEmpty {
                                Text(period.end).font(.system(size: 9, design: .rounded)).opacity(0.8)
                            }
                        }
                        .foregroundStyle(.secondary)
                        .frame(width: axis, height: height)
                    }
                }
                .frame(width: axis)

                ForEach(layout.days, id: \.self) { day in
                    let today = Campus.day(now) == day
                    VStack(spacing: 0) {
                        Button {
                            dayAction(day)
                        } label: {
                            VStack(spacing: 3) {
                                Text(Campus.weekdayText(day)).font(.caption2.weight(.medium))
                                Text("\(Campus.calendar.component(.day, from: day))")
                                    .font(.system(.subheadline, design: .rounded, weight: .semibold))
                            }
                            .lineLimit(1).minimumScaleFactor(0.64)
                            .foregroundStyle(today ? .white : day == selected ? Color.brand : Color.primary)
                            .frame(width: width, height: header - 5)
                            .background(today ? Color.inkBlue : Color.clear, in: RoundedRectangle(cornerRadius: 11))
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(ScheduleTapStyle(shape: .rect))
                        .frame(height: header).accessibilityLabel("查看\(Campus.short(day))")
                        ZStack(alignment: .topLeading) {
                            Color.primary.opacity(day == selected ? 0.042 : 0.018)
                                .clipShape(RoundedRectangle(cornerRadius: 9))
                            VStack(spacing: 0) {
                                ForEach(layout.periods) { period in
                                    Divider().opacity(period.id == 6 || period.id == 11 ? 0.95 : 0.35)
                                        .frame(height: height, alignment: .top)
                                }
                            }
                            ForEach(layout.columns[day] ?? []) { block in
                                cell(block, width: width, height: CGFloat(block.bottom - block.top + 1) * height - gap)
                                    .offset(y: CGFloat(block.top - 1) * height + 1)
                            }
                        }.frame(width: width, height: total)
                    }.frame(width: width)
                }
            }
        }
        .frame(height: total + header)
        .sheet(item: $overlap) { group in
            NavigationStack {
                List(group.meetings) { row in
                    NavigationLink {
                        if readOnly {
                            PublicCourse(meeting: row)
                        } else {
                            CourseDetail(meeting: row, agenda: agenda, nested: true)
                        }
                    } label: {
                        VStack(alignment: .leading, spacing: 4) {
                            Text(row.course.name).font(.headline)
                            Text([row.course.clock.or(row.course.units), row.course.summary].joinedNonempty())
                                .font(.subheadline).foregroundStyle(.secondary)
                        }
                    }
                }
                .modifier(SheetTitle(title: "同一时段的课程"))
            }.modalSize()
        }
    }

    private func cell(_ group: WeekLayout.Block, width: CGFloat, height: CGFloat) -> some View {
        let item =
            group.meetings.first { $0.isCurrent(now) } ?? group.meetings.first { $0.phase(at: now) != .finished }
            ?? group.meetings[0]
        let active = item.isCurrent(now)
        let past = item.phase(at: now) == .finished
        let gray = CompletedPalette(scheme)
        let c = item.course
        let tint = past ? gray.accent : Color(rgb: item.color)
        let activeText: Color = CourseColors.darkText(on: item.color) ? .black : .white
        let narrow = width < 65
        let room = narrow ? compactRoom(c.room) : c.room
        let textSize: CGFloat = min(max(11, width / 4.8), 14)
        let shape = RoundedRectangle(cornerRadius: 8, style: .continuous)
        return Button {
            if group.meetings.count == 1 { open(item) } else { overlap = group }
        } label: {
            VStack(alignment: .leading, spacing: 3) {
                Text(c.name).font(.system(size: textSize, weight: .semibold))
                    .lineLimit(max(1, Int((height - 20) / 16))).minimumScaleFactor(0.82)
                    .multilineTextAlignment(.leading)
                if height > 51, !room.isEmpty {
                    Text(room).font(.system(size: min(11, textSize - 1), weight: .medium))
                        .lineLimit(2).minimumScaleFactor(0.77).multilineTextAlignment(.leading)
                }
                if width >= 64 && height > 83 {
                    Text(c.clock).font(.system(size: 10, design: .rounded)).lineLimit(1).minimumScaleFactor(0.74)
                }
                if group.meetings.count > 1 {
                    Text("+\(group.meetings.count - 1)").font(.caption2.bold())
                        .padding(.horizontal, 4).background(
                            (past ? gray.accent : Color.orange).opacity(0.28), in: Capsule())
                }
            }
            .padding(.horizontal, narrow ? 4 : 6).padding(.vertical, 6)
            .frame(width: width, height: height, alignment: .topLeading)
            .foregroundStyle(past ? gray.text : active ? activeText : Color.primary)
            .background(past ? gray.background : active ? tint : tint.opacity(scheme == .dark ? 0.32 : 0.145))
            .overlay(alignment: .top) { Capsule().fill(tint).frame(height: 3).padding(.horizontal, 3) }
            .clipShape(shape)
        }
        .buttonStyle(ScheduleTapStyle(shape: shape))
        .accessibilityLabel(
            [
                Campus.weekdayText(item.day), c.units, c.name, c.clock, c.room,
                group.meetings.count > 1 ? "另有 \(group.meetings.count - 1) 门" : "",
                past ? "已下课" : active ? "上课中" : "",
            ].joinedNonempty())
    }

    private func compactRoom(_ room: String) -> String {
        let suffix = room.split { $0 == " " || $0 == "楼" }.last.map(String.init)
        if let suffix, suffix.contains(where: \.isNumber), suffix.contains(where: { $0.isLetter }) { return suffix }
        return room
    }
}
