import SwiftUI

struct PendingAlerts: View {
    @Environment(AppModel.self) private var model
    @Environment(\.scenePhase) private var phase
    @State private var local: [ReminderPlan] = []
    @State private var reading: UUID?
    private var updating: Bool { reading != nil }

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
                if model.notebook?.taskList?.listMissing == true {
                    NoteBox(message: "找不到系统清单，已改由本机尝试排期。请核对通知权限和下方的实际队列。", color: .orange)
                } else if !system.isEmpty && model.planner.problems[.reminders] != nil {
                    NoteBox(message: "暂时无法核对系统闹钟，下方显示上次同步的结果。", color: .orange)
                }
                if !updating { LabeledContent("本机通知", value: "\(active.count) / \(ReminderPlan.capacity)") }
                if model.reminderOverflow > 0 {
                    Text("另有 \(model.reminderOverflow) 条较晚的提醒等待补排。打开应用或刷新后，会按时间补入空位。").font(.footnote).foregroundStyle(
                        .secondary)
                }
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
                        Button {
                            model.open(task.url)
                        } label: {
                            Label {
                                LabeledContent(task.title, value: Campus.stamp(task.due))
                            } icon: {
                                Image(systemName: "checklist").foregroundStyle(.teal)
                            }
                        }.buttonStyle(.plain)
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
                        alertRow(event)
                    }
                }
            }
        }.refreshable { await refresh() }.privacySensitive()
    }

    private func alertRow(_ event: ReminderPlan) -> some View {
        Button {
            open(event)
        } label: {
            HStack(alignment: .firstTextBaseline, spacing: 12) {
                Text(Campus.clock(event.at)).font(.callout.monospacedDigit().weight(.medium))
                    .foregroundStyle(Color.brand)
                VStack(alignment: .leading, spacing: 4) {
                    Text(event.title).font(.body.weight(.medium))
                    if !event.body.isEmpty { Text(event.body).font(.footnote).foregroundStyle(.secondary) }
                }
            }.frame(maxWidth: .infinity, alignment: .leading).padding(.vertical, 3).contentShape(Rectangle())
        }.buttonStyle(.plain)
    }

    private func open(_ item: ReminderPlan) {
        if let id = item.taskID, let task = model.notebook?.assignments.first(where: { $0.id == id }) {
            model.open(task.url)
        } else if let url = URL(string: "nufetimetable://\(item.target)?date=\(Campus.ymd(item.day))") {
            model.open(url)
        }
    }

    private func refresh() async {
        let ticket = UUID()
        reading = ticket
        defer { if reading == ticket { reading = nil } }
        await model.planner.waitForPendingWrites()
        guard reading == ticket, !Task.isCancelled else { return }
        let result = await model.refreshAlerts()
        if reading == ticket, !Task.isCancelled { local = result }
    }
}
