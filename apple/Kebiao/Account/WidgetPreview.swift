import SwiftUI

struct WidgetPreview: View {
    let book: Notebook
    let expired: Bool
    private enum Kind { case week, day, exams, tasks }
    @State private var kind = Kind.week
    @State private var finished = FinishedLessons.gray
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
                    Picker("小组件", selection: $kind) {
                        Text("一周课表").tag(Kind.week)
                        Text("下一节课").tag(Kind.day)
                        Text("考试倒计时").tag(Kind.exams)
                        Text("待办").tag(Kind.tasks)
                    }
                    .pickerStyle(.segmented).accessibilityIdentifier("widgets.kind")
                    if kind == .week || kind == .day {
                        HStack {
                            if kind == .week {
                                Picker("排版", selection: $scale) {
                                    ForEach(WidgetScale.allCases, id: \.self) { item in Text(item.title).tag(item) }
                                }.accessibilityIdentifier("widgets.scale")
                            } else {
                                Picker("查看日期", selection: $mode) {
                                    ForEach(WidgetDayMode.allCases, id: \.self) { item in Text(item.title).tag(item) }
                                }.accessibilityIdentifier("widgets.day")
                            }
                            Menu {
                                Picker("已上完的课", selection: $finished) {
                                    ForEach(FinishedLessons.allCases, id: \.self) { option in
                                        Text(option.title).tag(option)
                                    }
                                }.pickerStyle(.inline)
                            } label: {
                                Label(finished.title, systemImage: "checkmark.circle")
                                    .font(.subheadline.weight(.medium)).fixedSize()
                            }
                            .accessibilityLabel("已上完的课").accessibilityValue(finished.title)
                            .accessibilityIdentifier("widgets.finished")
                        }
                        .pickerStyle(.segmented)
                    }
                    TimelineView(.everyMinute) { context in
                        let now = context.date
                        switch kind {
                        case .week:
                            let week = WidgetWeek(snapshot, now: now, selection: page, scale: scale, finished: finished)
                            board(week, now: now, compact: false).frame(height: width + 16)
                                .accessibilityIdentifier("widgets.week.large")
                            board(week, now: now, compact: true).frame(height: side)
                                .accessibilityIdentifier("widgets.week.medium")
                        case .day:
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
                        case .tasks:
                            WidgetTaskBoard(items: snapshot.tasks, now: now, size: .medium)
                                .panel(26, padding: 16).frame(height: side)
                            HStack(spacing: 16) {
                                WidgetTaskBoard(items: snapshot.tasks, now: now, size: .small)
                                    .panel(26, padding: 16).frame(width: side, height: side)
                                Text("只展示未完成事项。锁屏仅显示数量和最近一项的截止时间。")
                                    .font(.subheadline).foregroundStyle(.secondary)
                            }
                            WidgetTaskBoard(items: snapshot.tasks, now: now, size: .large)
                                .panel(26, padding: 16).frame(height: width + 16)
                        case .exams:
                            let plan = WidgetExamPlan(snapshot, now: now)
                            WidgetExamBoard(plan: plan, size: .medium).panel(26, padding: 16).frame(height: side)
                            HStack(spacing: 16) {
                                WidgetExamBoard(plan: plan, size: .small).panel(26, padding: 16).frame(
                                    width: side, height: side)
                                Text("小号突出最近一场，大号优先列出后续考试，有空间时还会显示考试当天的课。")
                                    .font(.subheadline).foregroundStyle(.secondary)
                            }
                            WidgetExamBoard(plan: plan, size: .large).panel(26, padding: 16).frame(height: width + 16)
                        }
                    }
                    .buttonStyle(.plain)
                    .privacySensitive()
                    .environment(\.openURL, OpenURLAction { _ in .discarded })
                    VStack(alignment: .leading, spacing: 8) {
                        Text(kind == .week ? "大号和中号" : "中号、大号和小号").font(.headline)
                        switch kind {
                        case .week:
                            Text("有周末课时自动扩到周六或周日。按时长铺满会折叠整周都空的时段，缺少钟点时按节次排。")
                        case .day:
                            Text("当天没有后续课程时会预告下次安排。小号可在有两项安排时切换为列表。")
                        case .tasks:
                            Text("中号和大号可点标题编辑、点加号新建。在主屏幕点圆圈完成待办，旧系统会打开应用处理。预览不会修改待办。")
                        case .exams:
                            Text("考试开始后倒数至交卷，结束后切换到下一场。已结束的记录可在「学业 → 考试安排 → 全部考试」查看。")
                        }
                        if kind == .week || kind == .day {
                            Text("已上完的课默认变灰，也可以隐藏或保留原色。已结束的考试会自动移出。")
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
        WidgetAgenda(snapshot: data, now: now, size: size, mode: mode, list: list, finished: finished)
            .panel(26, padding: 16)
    }
}
