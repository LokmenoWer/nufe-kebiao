import SwiftUI

/// 按所选教学周统计实际落到各日的课次。日期按钮可直接切到日课表。
struct WeekSummary: View {
    let agenda: Agenda
    let selected: Date
    let now: Date
    let select: (Date) -> Void
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.dynamicTypeSize) private var fontSize

    var body: some View {
        let days = Campus.days(of: selected)
        let counts = days.map { agenda.on($0).count }
        let total = counts.reduce(0, +)
        let covered = counts.filter { $0 > 0 }.count
        let highest = max(counts.max() ?? 0, 1)
        let label = agenda.term.label(for: selected)
        VStack(alignment: .leading, spacing: 16) {
            let header =
                fontSize.isAccessibilitySize
                ? AnyLayout(VStackLayout(alignment: .leading, spacing: 5))
                : AnyLayout(HStackLayout(alignment: .firstTextBaseline))
            header {
                Text("每周安排").font(.headline)
                Spacer()
                Text("\(label) · \(total) 次课 · \(covered) 天有课").font(.subheadline).foregroundStyle(.secondary)
            }
            HStack(alignment: .bottom, spacing: 7) {
                ForEach(Array(days.enumerated()), id: \.offset) { index, day in
                    let selected = self.selected == day
                    let count = counts[index]
                    Button {
                        select(day)
                    } label: {
                        VStack(spacing: 6) {
                            Text("\(count)").font(.caption.monospacedDigit().weight(.medium))
                            Capsule().fill(selected ? Color.inkBlue : Color.inkBlue.opacity(count == 0 ? 0.13 : 0.46))
                                .frame(width: 16, height: count == 0 ? 4 : 9 + 34 * CGFloat(count) / CGFloat(highest))
                            Text(Campus.weekdays[index]).font(.caption.weight(selected ? .bold : .regular))
                        }
                        .frame(maxWidth: .infinity, minHeight: 48).foregroundStyle(selected ? Color.brand : Color.secondary)
                        .contentShape(Rectangle())
                    }.buttonStyle(.plain)
                        .accessibilityLabel("\(Campus.short(day)) \(Campus.weekdayText(day))，\(count) 次课")
                        .accessibilityAddTraits(selected ? .isSelected : [])
                }
            }
            .animation(reduceMotion ? nil : .smooth(duration: 0.22), value: counts)
            if agenda.term.range == nil {
                Divider()
                let duration = agenda.term.weeks * 7
                let elapsed = min(duration, max(0, Campus.distance(agenda.term.firstMonday, now)))
                let progress = Double(elapsed) / Double(duration)
                let detail =
                    Campus.day(now) < agenda.term.firstMonday
                    ? "尚未开学" : elapsed >= duration ? "学期已结束" : "还剩 \(duration - elapsed) 天"
                header {
                    Text("学期进度").font(.subheadline.weight(.medium))
                    Text(progress.formatted(.percent.precision(.fractionLength(0)))).font(.subheadline.monospacedDigit())
                        .foregroundStyle(Color.brand)
                    Spacer()
                    Text(detail).font(.footnote).foregroundStyle(.secondary)
                }
                ProgressView(value: progress).tint(.inkBlue).accessibilityLabel("学期进度")
            }
        }.panel(20, padding: fontSize.isAccessibilitySize ? 12 : 18)
    }
}
