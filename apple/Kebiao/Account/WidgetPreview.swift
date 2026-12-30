import SwiftUI
import WidgetKit

struct WidgetPreview: View {
    @Environment(AppModel.self) private var model
    @Environment(\.scenePhase) private var phase
    let book: Notebook
    let expired: Bool
    @State private var kind: WidgetPanel
    @State private var style: WidgetDisplay
    @State private var page: Date?
    @State private var installed: [String: Int]?
    @State private var receipt: String?

    init(book: Notebook, expired: Bool, panel: WidgetPanel = .week) {
        self.book = book
        self.expired = expired
        _kind = State(initialValue: panel)
        _style = State(initialValue: book.preferences.widgetDisplay ?? WidgetDisplay())
    }

    private var current: Notebook { model.notebook ?? book }
    private var mode: WidgetDayMode { style.day }
    private var scale: WidgetScale { style.scale }
    private var finished: FinishedLessons { style.finished }
    private var enabled: Bool { model.hasGroup && current.preferences.widget }
    private var changed: Bool { (current.preferences.widgetDisplay ?? .init()) != style }

    var body: some View {
        let snapshot = current.widgetSnapshot(expired: model.requiresLogin || expired)
        GeometryReader { geo in
            let width = max(1, min(378, geo.size.width * 0.89))
            let side = max(1, min(177, (width - 16) / 2))
            ScrollView {
                VStack(spacing: 18) {
                    VStack(alignment: .leading, spacing: 12) {
                        Picker("小组件", selection: $kind) {
                            ForEach(WidgetPanel.allCases) { item in Text(item.title).tag(item) }
                        }
                        .pickerStyle(.segmented).accessibilityIdentifier("widgets.kind")
                        if !model.hasGroup {
                            NoteBox(message: "这个构建未启用共享容器。你可以在这里预览排版。")
                        } else if !current.preferences.widget {
                            Toggle("允许桌面小组件读取安排", isOn: model.setting(\.widget, schedule: true))
                        } else if kind == .tasks {
                            Toggle("小组件显示待办", isOn: model.setting(\.widgetTasks, schedule: true))
                        } else if kind == .exams {
                            Toggle("主屏幕显示考试座位", isOn: model.setting(\.widgetExamSeats, schedule: true))
                        }
                        if kind == .week || kind == .day { controls }
                        if model.widgetWarning {
                            NoteBox(message: "写入失败，请检查存储空间和共享权限后重试。", color: .orange)
                        } else if let receipt {
                            Text(receipt).font(.footnote).foregroundStyle(.secondary)
                        }
                    }.frame(width: width)
                    TimelineView(.everyMinute) { context in
                        let now = context.date
                        VStack(spacing: 16) {
                            if kind == .week && geo.size.width >= 660 {
                                let week = weekView(snapshot, now: now)
                                board(week, now: now, compact: false)
                                    .frame(width: min(760, geo.size.width - 64), height: 366)
                                    .accessibilityIdentifier("widgets.week.wide")
                            }
                            home(snapshot, now: now, width: width, side: side).frame(width: width)
                            #if os(iOS)
                            if kind != .week {
                                lock(snapshot, now: now).frame(width: width)
                            }
                            #endif
                        }
                    }
                    .buttonStyle(.plain)
                    .privacySensitive()
                    .environment(\.openURL, OpenURLAction { _ in .discarded })
                    instructions.frame(width: width)
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 16)
            }
        }
        .background(Color.canvas)
        .navigationTitle("小组件预览").compactTitle()
        .toolbar {
            if enabled {
                ToolbarItem(placement: .primaryAction) {
                    Button(changed ? "应用到桌面" : "刷新组件") { publish() }
                        .accessibilityIdentifier("widgets.apply")
                }
            }
        }
        .task(id: phase) { if phase == .active { await checkInstalled() } }
        .onChange(of: style.week) { _, _ in page = nil }
        .onChange(of: style) { _, _ in receipt = nil }
        .onChange(of: current.primaryID) { _, _ in page = nil }
    }

    private func publish() {
        guard enabled, model.notebook?.id == book.id else { return }
        if changed {
            guard model.change({ $0.preferences.widgetDisplay = style }, schedule: false) else { return }
        }
        model.publishWidgets()
        if model.allowsSystemWrites {
            receipt = "已请求刷新。单独设置的组件保留自己的排版，桌面更新时间由系统决定。"
            Task { await checkInstalled() }
        } else {
            receipt = "当前是隔离预览，排版仅在本次运行中生效。"
        }
    }

    private func checkInstalled() async {
        guard model.hasGroup && model.allowsSystemWrites else { return }
        let values: [String: Int]? = await withCheckedContinuation { continuation in
            WidgetCenter.shared.getCurrentConfigurations { result in
                switch result {
                case .success(let rows):
                    continuation.resume(returning: Dictionary(grouping: rows, by: \.kind).mapValues(\.count))
                case .failure: continuation.resume(returning: nil)
                }
            }
        }
        if !Task.isCancelled { installed = values }
    }

    @ViewBuilder
    private var controls: some View {
        HStack {
            if kind == .week {
                Picker("排版", selection: $style.scale) {
                    ForEach(WidgetScale.allCases, id: \.self) { item in Text(item.title).tag(item) }
                }.accessibilityIdentifier("widgets.scale")
            } else {
                Picker("查看日期", selection: $style.day) {
                    ForEach(WidgetDayMode.allCases, id: \.self) { item in Text(item.title).tag(item) }
                }.accessibilityIdentifier("widgets.day")
            }
            Menu {
                Picker("已上完的课", selection: $style.finished) {
                    ForEach(FinishedLessons.allCases, id: \.self) { option in Text(option.title).tag(option) }
                }.pickerStyle(.inline)
            } label: {
                Label(finished.title, systemImage: "checkmark.circle")
                    .font(.subheadline.weight(.medium)).fixedSize()
            }
            .accessibilityLabel("已上完的课").accessibilityValue(finished.title)
            .accessibilityIdentifier("widgets.finished")
        }
        .pickerStyle(.segmented)
        if kind == .week {
            HStack {
                Picker("默认教学周", selection: $style.week) {
                    ForEach(WidgetWeekStart.allCases, id: \.self) { item in Text(item.title).tag(item) }
                }
                .accessibilityIdentifier("widgets.week.start")
                .pickerStyle(.menu)
                Spacer()
                Toggle("完整七天", isOn: $style.weekends).fixedSize()
                    .accessibilityIdentifier("widgets.weekends")
            }.font(.subheadline)
        } else {
            Toggle("小号显示两项安排", isOn: $style.list).font(.subheadline).accessibilityIdentifier("widgets.list")
        }
    }

    private func weekView(_ snapshot: WidgetSnapshot, now: Date) -> WidgetWeek {
        WidgetWeek(
            snapshot, now: now, selection: page, scale: scale, finished: finished,
            weekStart: style.week, weekends: style.weekends)
    }

    @ViewBuilder
    private func home(_ snapshot: WidgetSnapshot, now: Date, width: CGFloat, side: CGFloat) -> some View {
        VStack(spacing: 16) {
            switch kind {
            case .week:
                let week = weekView(snapshot, now: now)
                board(week, now: now, compact: false).frame(height: width + 16)
                    .accessibilityIdentifier("widgets.week.large")
                board(week, now: now, compact: true).frame(height: side)
                    .accessibilityIdentifier("widgets.week.medium")
            case .day:
                daily(snapshot, now: now, size: .medium).frame(height: side)
                HStack(spacing: 0) {
                    daily(snapshot, now: now, size: .small, list: style.list).frame(width: side, height: side)
                    Spacer(minLength: 0)
                    if let day = WidgetDay(snapshot, from: now, mode: mode, finished: finished),
                        day.remaining(at: now).count >= 2 || mode == .today && day.items.count >= 2
                    {
                        daily(snapshot, now: now, size: .small, list: !style.list).frame(width: side, height: side)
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
    }

    #if os(iOS)
    private func lock(_ snapshot: WidgetSnapshot, now: Date) -> some View {
        let next = WidgetDay(snapshot, from: now, mode: mode, finished: finished)?.focus(at: now)
        let empty = snapshot.notice(at: now) ?? snapshot.emptyText(at: now, mode: mode)
        return VStack(alignment: .leading, spacing: 10) {
            Text("锁屏预览").font(.headline)
            VStack(alignment: .leading, spacing: 12) {
                switch kind {
                case .day:
                    WidgetLessonAccessory(
                        family: .accessoryInline, next: next, empty: empty,
                        now: now, notice: snapshot.notice(at: now)
                    )
                    .lineLimit(1).font(.subheadline)
                    HStack(spacing: 20) {
                        WidgetLessonAccessory(
                            family: .accessoryRectangular, next: next, empty: empty,
                            now: now, notice: snapshot.notice(at: now)
                        )
                        .frame(maxWidth: 178, minHeight: 64, alignment: .leading)
                        WidgetLessonAccessory(
                            family: .accessoryCircular, next: next, empty: empty,
                            now: now, notice: snapshot.notice(at: now)
                        )
                        .frame(width: 64, height: 64).background(.white.opacity(0.14), in: Circle())
                    }
                case .exams:
                    WidgetExamAccessory(plan: WidgetExamPlan(snapshot, now: now)).frame(maxWidth: 178, minHeight: 64)
                case .tasks: WidgetTaskAccessory(items: snapshot.tasks, now: now).frame(minHeight: 64)
                case .week: EmptyView()
                }
            }
            .foregroundStyle(.white)
            .padding(18)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Color(rgb: 0x20353f).gradient, in: RoundedRectangle(cornerRadius: 22))
        }
    }
    #endif

    private var instructions: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(kind == .week ? "大号和中号" : "中号、大号和小号").font(.headline)
            if let installed {
                Text("系统已添加「\(kind.title)」\(installed[kind.kind, default: 0]) 个。")
            }
            switch kind {
            case .week:
                Text("考试按开考和交卷时间画成红色格子，和课程重叠时并排显示。点桌面上的考试块查看当天考场。交卷后，组件刷新时会移除该场考试。")
                Text("自动模式跟随下一项安排。本周、下周和自动三种默认周分别记住当天翻页位置。周末有课或考试时自动展开，开启完整七天可保留空白的周末。按时长铺满会压缩课间，时间待定时按节次排。")
            case .day:
                Text("自动模式预告下一项安排。今天模式保留当天课表到午夜。明天模式从明天起找下一次安排。小号左侧为所选样式，有两项可显示时右侧可对照另一种样式。")
            case .tasks:
                Text("中号和大号可点标题编辑、点加号新建。在主屏幕点圆圈完成待办，旧系统会打开应用处理。预览不会修改待办。")
            case .exams:
                Text("考试开始后倒数至交卷，结束后切换到下一场。已结束的记录可在「学业 → 考试安排 → 全部考试」查看。锁屏不显示座位号。")
            }
            if kind == .week || kind == .day {
                Text("已结束的课默认变灰，可隐藏或保留原色。点击“应用到桌面”会同时保存日、周排版，预览中临时翻到的周次不会保存。")
                if changed {
                    Button("还原为已保存的排版") {
                        style = current.preferences.widgetDisplay ?? WidgetDisplay()
                        page = nil
                    }
                }
            }
            if model.hasGroup {
                #if os(iOS)
                Text("长按主屏幕空白处，添加「南财课表」。想让两块显示不同内容，长按某个组件并选择“编辑小组件”，打开“单独设置此组件”。")
                #else
                Text("在桌面选择“编辑小组件”添加南财课表。可以单独设置不同组件的排版。")
                #endif
            }
        }
        .font(.subheadline).foregroundStyle(.secondary).frame(maxWidth: .infinity, alignment: .leading)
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
