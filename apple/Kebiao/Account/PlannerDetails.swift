import SwiftUI

struct RecoverCalendarButton: View {
    @Environment(AppModel.self) private var model
    let lessons: Bool
    let exams: Bool
    @State private var matches: [ExistingSchedule]?
    @State private var choice: ExistingSchedule?

    var body: some View {
        Button("接回已有的课表日历", systemImage: "calendar.badge.checkmark") {
            Task { matches = await model.planner.availableSchedules(model, lessons: lessons, exams: exams) }
        }
        .accessibilityIdentifier("planner.calendar.recover")
        .disabled(model.planner.busy || !model.allowsSystemWrites)
        .confirmationDialog(
            "选择原来的专用日历",
            isPresented: Binding(get: { matches != nil }, set: { if !$0 { matches = nil } }),
            titleVisibility: .visible, presenting: matches
        ) { results in
            ForEach(results) { option in
                Button(option.label) { choice = option }
            }
            Button("取消", role: .cancel) {}
        } message: { results in
            Text(
                results.isEmpty
                    ? "没有找到能核对来源、课次和名称的「南财课表 · 课程与考试」日历。请确认系统账户已完成同步、日历没有改名或复制重复日程。"
                    : "仅列出与当前安排相符、能核对来源的专用日历。")
        }
        .alert(
            "接回这个日历？",
            isPresented: Binding(get: { choice != nil }, set: { if !$0 { choice = nil } }),
            presenting: choice
        ) { option in
            Button("确认接回") { Task { await model.planner.recoverSchedule(option, model: model) } }
            Button("取消", role: .cancel) {}
        } message: { option in
            Text("\(option.label)\n首项为 \(option.first)。将更新匹配的未来日程，补写缺失安排，保留其他日程。为避免互相覆盖，请只在一台设备上写入这个日历。")
        }
    }
}

struct PlannerDetails: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    let area: SystemArea
    @State private var query = ""
    @State private var editing: Assignment?
    @State private var disconnect = false
    private var linkedAlarms: Int {
        area == .reminders ? model.notebook?.confirmedTaskAlarms(at: .now).count ?? 0 : 0
    }

    var body: some View {
        List {
            if let book = model.notebook {
                Section {
                    if let issue = model.planner.problems[area] {
                        NoteBox(message: issue.message, color: .orange)
                    }
                    if book.hasSystemSync {
                        Button("立即核对", systemImage: "arrow.triangle.2.circlepath") {
                            Task { await model.planner.refresh(model) }
                        }.disabled(model.planner.busy)
                    }
                    Button("断开关联", role: .destructive) { disconnect = true }
                        .accessibilityIdentifier("planner.disconnect")
                        .disabled(model.planner.busy || !model.allowsSystemWrites)
                } footer: {
                    Text("明细按上次成功同步的结果显示。断开会忘记本机的关联，系统记录和本机安排都会保留。")
                }
                if area == .reminders, let link = book.taskList {
                    tasks(book, link: link)
                } else if area == .calendar, let link = book.courseCalendar {
                    calendar(book, link: link)
                }
            }
        }
        .privacySensitive()
        .navigationTitle(area == .reminders ? "待办同步明细" : "日程写入明细").compactTitle()
        .searchable(text: $query, prompt: area == .reminders ? "按标题、备注或课程搜索" : "按名称或地点搜索")
        .sheet(item: $editing) { task in NavigationStack { TaskEditor(value: task) }.modalSize() }
        .confirmationDialog("断开系统\(area.rawValue)关联？", isPresented: $disconnect, titleVisibility: .visible) {
            Button(linkedAlarms == 0 ? "断开并保留记录" : "仅保留系统闹钟", role: .destructive) { unlink(false) }
            if linkedAlarms > 0 {
                Button("断开并保留两边的提醒") { unlink(true) }
            }
            Button("取消", role: .cancel) {}
        } message: {
            if linkedAlarms > 0 {
                Text("有 \(linkedAlarms) 个待办已设系统闹钟。仅保留系统闹钟会关闭这些待办的本机提醒。保留两边的提醒可能会收到两次通知。")
            } else {
                Text("双方已有记录都会保留，尚未同步的改动不会继续发送。若只是暂时停用，可返回上页暂停同步。")
            }
        }
    }

    private func unlink(_ keep: Bool) {
        model.planner.disconnect(area, model: model, keepLocalAlarms: keep)
        let gone = area == .reminders ? model.notebook?.taskList == nil : model.notebook?.courseCalendar == nil
        if gone { dismiss() }
    }

    @ViewBuilder
    private func tasks(_ book: Notebook, link: ReminderConnection) -> some View {
        let rows = book.assignments.filter {
            query.trimmed.isEmpty
                || [$0.title, $0.note, $0.course?.name ?? ""].joinedNonempty()
                    .localizedCaseInsensitiveContains(query.trimmed)
        }.sorted(by: Assignment.ordered)
        let deleting = link.links.values.filter(\.pendingDelete)
        Section {
            LabeledContent("专用清单", value: link.list.title)
            if !deleting.isEmpty { LabeledContent("等待确认删除", value: "\(deleting.count) 项") }
            if link.list.skipped > 0 {
                Text("\(link.list.skipped) 条重复或特殊事项保留在系统中。对应本机副本的编辑和删除不会写回这些事项。")
                    .font(.footnote).foregroundStyle(.orange)
            }
        }
        Section("本机待办 · \(rows.count)") {
            ForEach(rows) { item in
                Button {
                    editing = item
                } label: {
                    let state = link.state(of: item)
                    VStack(alignment: .leading, spacing: 5) {
                        Text(item.title).strikethrough(item.done).lineLimit(2)
                        HStack {
                            Label(state.rawValue, systemImage: state.symbol)
                                .foregroundStyle(state == .special ? Color.orange : .secondary)
                            Spacer()
                            Text(item.dueText(at: .now)).foregroundStyle(.secondary)
                        }.font(.caption)
                    }.frame(maxWidth: .infinity, alignment: .leading).contentShape(Rectangle())
                }.buttonStyle(.plain)
                    .accessibilityIdentifier("planner.task").accessibilityLabel(item.title)
                    .accessibilityValue(link.state(of: item).rawValue)
            }
        }
    }

    @ViewBuilder
    private func calendar(_ book: Notebook, link: CalendarConnection) -> some View {
        let plan = CalendarPlan(book: book, connection: link, now: .now)
        let rows = plan.desired.values.filter {
            query.trimmed.isEmpty
                || [$0.title, $0.location].joinedNonempty().localizedCaseInsensitiveContains(query.trimmed)
        }.sorted { ($0.start, $0.title) < ($1.start, $1.title) }
        let days = Dictionary(grouping: rows, by: { Campus.day($0.start) })
        Section {
            LabeledContent("专用日历", value: link.list.title)
            LabeledContent("课次与考试", value: "\(plan.desired.count) 项")
            if !plan.obsolete.isEmpty { LabeledContent("待移除", value: "\(plan.obsolete.count) 项") }
            if plan.skipped > 0 { LabeledContent("时间待定", value: "\(plan.skipped) 项") }
        }
        ForEach(days.keys.sorted(), id: \.self) { day in
            Section(Campus.ymd(day) + " " + Campus.weekdayText(day)) {
                ForEach(days[day] ?? [], id: \.key) { item in
                    let written = link.events[item.key]?.published == item
                    VStack(alignment: .leading, spacing: 4) {
                        Text(item.title).font(.headline)
                        Text([Campus.clock(item.start) + "–" + Campus.clock(item.end), item.location].joinedNonempty())
                            .font(.subheadline).foregroundStyle(.secondary)
                        Label(
                            written ? "已写入" : link.list.enabled ? "待写入" : "已暂停",
                            systemImage: written ? "checkmark.circle" : "clock"
                        )
                        .font(.caption).foregroundStyle(written ? Color.brand : .secondary)
                    }.padding(.vertical, 2)
                }
            }
        }
    }
}
