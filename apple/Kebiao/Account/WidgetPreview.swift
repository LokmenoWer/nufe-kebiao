import SwiftUI

struct WidgetPreview: View {
    let book: Notebook
    let expired: Bool
    @State private var weekly = true
    @State private var page: Date?
    @State private var scale = WidgetScale.periods
    @State private var mode = WidgetDayMode.upcoming

    var body: some View {
        let snapshot = book.widgetSnapshot(expired: expired)
        GeometryReader { geo in
            let width = max(1, min(378, geo.size.width * 0.89))
            let side = max(1, min(177, (width - 16) / 2))
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    Picker("小组件", selection: $weekly) {
                        Text("一周课表").tag(true)
                        Text("下一节课").tag(false)
                    }
                    .pickerStyle(.segmented).accessibilityIdentifier("widgets.kind")
                    HStack {
                        if weekly {
                            Picker("排版", selection: $scale) {
                                ForEach(WidgetScale.allCases, id: \.self) { item in Text(item.title).tag(item) }
                            }.accessibilityIdentifier("widgets.scale")
                        } else {
                            Picker("查看日期", selection: $mode) {
                                ForEach(WidgetDayMode.allCases, id: \.self) { item in Text(item.title).tag(item) }
                            }.accessibilityIdentifier("widgets.day")
                        }
                    }
                    .pickerStyle(.segmented)
                    TimelineView(.everyMinute) { context in
                        let now = context.date
                        if weekly {
                            let week = WidgetWeek(snapshot, now: now, selection: page, scale: scale)
                            board(week, now: now, compact: false).frame(height: width + 16)
                                .accessibilityIdentifier("widgets.week.large")
                            board(week, now: now, compact: true).frame(height: side)
                                .accessibilityIdentifier("widgets.week.medium")
                        } else {
                            daily(snapshot, now: now, size: .medium).frame(height: side)
                            HStack(spacing: 0) {
                                daily(snapshot, now: now, size: .small).frame(width: side, height: side)
                                Spacer(minLength: 0)
                                if let day = WidgetDay(snapshot, from: now, mode: mode), day.remaining(at: now).count >= 2 {
                                    daily(snapshot, now: now, size: .small, list: true).frame(width: side, height: side)
                                } else {
                                    Text("同一天还有两项安排时，小号也可以显示两节课。")
                                        .font(.subheadline).foregroundStyle(.secondary).frame(width: side)
                                }
                            }
                            daily(snapshot, now: now, size: .large).frame(height: width + 16)
                        }
                    }
                    .buttonStyle(.plain)
                    .privacySensitive()
                    .environment(\.openURL, OpenURLAction { _ in .discarded })
                    VStack(alignment: .leading, spacing: 8) {
                        Text(weekly ? "大号和中号" : "中号、大号和小号").font(.headline)
                        if weekly {
                            Text("有周末课时自动扩到周六或周日。按时长铺满会折叠整周都空的时段，缺少钟点时按节次排。")
                        } else {
                            Text("当天没有后续课程时会预告下次安排。小号可在有两项安排时切换为列表。")
                        }
                        Text("这里的选择只用于预览。长按主屏幕空白处，添加「南财课表」，再长按已添加的组件，选择「编辑小组件」设置排版。")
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

    private func daily(_ data: WidgetSnapshot, now: Date, size: WidgetAgenda.Size, list: Bool = false) -> some View {
        WidgetAgenda(snapshot: data, now: now, size: size, mode: mode, list: list)
            .panel(26, padding: 16)
    }
}
