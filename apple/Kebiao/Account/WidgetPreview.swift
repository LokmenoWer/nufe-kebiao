import SwiftUI

struct WidgetPreview: View {
    let book: Notebook
    let expired: Bool
    @State private var weekly = true
    @State private var page: Date?

    var body: some View {
        let snapshot = WidgetSnapshot(agenda: book.primary.agenda, exams: book.exams, expired: expired)
        GeometryReader { geo in
            let width = max(1, min(378, geo.size.width - 32))
            let side = width * 0.47
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    Picker("小组件", selection: $weekly) {
                        Text("一周课表").tag(true)
                        Text("下一节课").tag(false)
                    }
                    .pickerStyle(.segmented).accessibilityIdentifier("widgets.kind")
                    TimelineView(.everyMinute) { context in
                        let now = context.date
                        if weekly {
                            let week = WidgetWeek(snapshot, now: now, selection: page)
                            board(week, now: now, compact: false).frame(height: width + 16)
                                .accessibilityIdentifier("widgets.week.large")
                            board(week, now: now, compact: true).frame(height: side)
                                .accessibilityIdentifier("widgets.week.medium")
                        } else {
                            daily(snapshot, now: now, size: .medium).frame(height: side)
                            daily(snapshot, now: now, size: .large).frame(height: width + 16)
                            daily(snapshot, now: now, size: .small).frame(width: side, height: side)
                        }
                    }
                    .buttonStyle(.plain)
                    .privacySensitive()
                    .environment(\.openURL, OpenURLAction { _ in .discarded })
                    VStack(alignment: .leading, spacing: 8) {
                        Text(weekly ? "大号和中号" : "中号、大号和小号").font(.headline)
                        if weekly {
                            Text("周末有课时会显示周六、周日。可用箭头翻周，这里的预览不会改变桌面的周次。")
                        } else {
                            Text("按最近有安排的日期显示。课前和上课时可查看倒计时。")
                        }
                        Text("预览使用常用学期的安排。长按主屏幕空白处，在小组件图库搜索「南财课表」即可添加。")
                    }
                    .font(.subheadline).foregroundStyle(.secondary)
                }
                .frame(width: width).frame(maxWidth: .infinity)
                .padding(.vertical, 16)
            }
        }
        .background(Color.canvas)
        .navigationTitle("小组件预览").compactTitle()
    }

    private func board(_ week: WidgetWeek, now: Date, compact: Bool) -> some View {
        WidgetTimetable(week: week, now: now, compact: compact) { date, label in
            Button {
                page = date
            } label: {
                label
            }
        }
        .panel(26, padding: 0)
    }

    private func daily(_ data: WidgetSnapshot, now: Date, size: WidgetAgenda.Size) -> some View {
        WidgetAgenda(snapshot: data, now: now, size: size)
            .panel(26, padding: 16)
    }
}
