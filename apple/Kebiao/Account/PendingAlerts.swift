import SwiftUI

struct PendingAlerts: View {
    @Environment(AppModel.self) private var model
    @Environment(\.scenePhase) private var phase
    @State private var local: [ReminderPlan] = []
    @State private var updating = false

    var body: some View {
        TimelineView(.everyMinute) { context in
            alerts(now: context.date)
        }
        .navigationTitle("提醒明细").compactTitle()
        .task(id: phase) { if phase == .active { await refresh() } }
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Button("重新排期", systemImage: "arrow.clockwise") { Task { await refresh() } }
                    .disabled(updating || !model.allowsSystemWrites)
            }
        }
    }

    private func alerts(now: Date) -> some View {
        let active = local.filter { $0.at > now }
        let days = Dictionary(grouping: active, by: { Campus.day($0.at) })
        let system = model.notebook?.confirmedTaskAlarms(at: now) ?? []
        return List {
            Section {
                if updating { ProgressView("正在核对系统通知…") }
                if let issue = model.reminderError { NoteBox(message: issue, color: .orange) }
                if !model.allowsSystemWrites { NoteBox(message: "隔离预览不安排系统通知。") }
                LabeledContent("本机通知", value: "\(active.count) / 60")
                if !active.isEmpty, let last = active.last {
                    LabeledContent("最后一条", value: Campus.stamp(last.at))
                }
                LabeledContent("系统待办闹钟", value: "\(system.count) 条")
            } footer: {
                Text("本机通知从系统队列读取，按北京时间显示。系统待办闹钟根据最近一次成功同步列出，请在“提醒事项”的通知设置中管理。")
            }
            if !system.isEmpty {
                Section("系统提醒事项") {
                    ForEach(system) { task in
                        Label {
                            LabeledContent(task.title, value: Campus.stamp(task.due))
                        } icon: {
                            Image(systemName: "checklist").foregroundStyle(.teal)
                        }
                    }
                }
            }
            if active.isEmpty && system.isEmpty && !updating {
                ContentUnavailableView("暂无已安排的提醒", systemImage: "bell.slash")
                    .listRowBackground(Color.clear)
            }
            ForEach(days.keys.sorted(), id: \.self) { day in
                Section(Campus.ymd(day) + " " + Campus.weekdayText(day)) {
                    ForEach(days[day] ?? []) { event in
                        HStack(alignment: .firstTextBaseline, spacing: 12) {
                            Text(Campus.clock(event.at)).font(.callout.monospacedDigit().weight(.medium))
                                .foregroundStyle(Color.brand)
                            VStack(alignment: .leading, spacing: 4) {
                                Text(event.title).font(.body.weight(.medium))
                                if !event.body.isEmpty { Text(event.body).font(.footnote).foregroundStyle(.secondary) }
                            }
                        }
                    }
                }
            }
        }.refreshable { await refresh() }.privacySensitive()
    }

    private func refresh() async {
        guard !updating else { return }
        updating = true
        defer { updating = false }
        await model.planner.waitForPendingWrites()
        local = await model.refreshAlerts()
    }
}
