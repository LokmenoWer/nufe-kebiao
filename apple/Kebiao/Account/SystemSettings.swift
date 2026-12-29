import SwiftUI

struct SystemIntegrationLink: View {
    @Environment(AppModel.self) private var model
    var tasksOnly = false

    var body: some View {
        let planner = model.planner
        let linked = model.notebook?.taskList?.list.enabled == true
        let issue = tasksOnly ? planner.problems[.reminders] != nil : !planner.problems.isEmpty
        NavigationLink {
            SystemSettings()
        } label: {
            HStack {
                Label(tasksOnly ? "系统提醒事项" : "提醒事项与日历", systemImage: "list.bullet.circle")
                Spacer()
                if planner.busy {
                    ProgressView().controlSize(.small)
                } else if issue {
                    Label("需处理", systemImage: "exclamationmark.circle.fill")
                        .font(.subheadline).foregroundStyle(.orange)
                } else if tasksOnly {
                    Text(linked ? "双向同步" : model.notebook?.taskList != nil ? "已暂停" : "连接")
                        .font(.subheadline).foregroundStyle(linked ? Color.brand : .secondary)
                }
            }
        }
        .accessibilityIdentifier("planner.settings")
    }
}

struct SystemSettings: View {
    @Environment(AppModel.self) private var model
    @State private var connect: SystemArea?
    @State private var replace = false
    @State private var lessons = true
    @State private var exams = true
    @State private var removeSchedule = false
    @State private var existing: [ExistingTaskList]?
    @State private var choice: ExistingTaskList?

    private var planner: SystemPlanner { model.planner }

    var body: some View {
        Form {
            if let book = model.notebook {
                if !model.allowsSystemWrites {
                    NoteBox(message: "当前为隔离预览，无法连接系统账户。")
                } else if model.demo {
                    NoteBox(message: "正在使用示例课表。开启后，示例安排也会写入系统。", color: .orange)
                }
                Section {
                    status(
                        .reminders, book.taskList?.list,
                        count: book.assignments.filter { book.taskList?.state(of: $0) == .current }.count)
                    controls(.reminders, book.taskList?.list)
                    if book.taskList != nil { details(.reminders) }
                    if book.taskList == nil
                        || planner.problems[.reminders]?.missingDestination == true
                    {
                        Button("连接已有的课表清单", systemImage: "list.bullet.rectangle") {
                            Task { existing = await planner.availableTaskLists(model) }
                        }
                        .accessibilityIdentifier("planner.recover")
                        .disabled(planner.busy || !model.allowsSystemWrites)
                    }
                } header: {
                    Label("待办双向同步", systemImage: "checklist")
                } footer: {
                    Text("只同步专用清单里的普通待办。两边都能新增、编辑、勾选和删除。已删除的内容和冲突副本在待办列表中保留 30 天。重复事项留在系统中。")
                }

                Section {
                    status(
                        .calendar, book.courseCalendar?.list,
                        count: book.courseCalendar?.events.values.filter { $0.end > .now }.count ?? 0)
                    if book.courseCalendar == nil || book.courseCalendar?.list.enabled == true {
                        Toggle("常用学期课程", isOn: calendarFlag(\.lessons, fallback: $lessons))
                            .disabled(!(book.courseCalendar?.exams ?? exams) || planner.busy)
                        Toggle("考试安排", isOn: calendarFlag(\.exams, fallback: $exams))
                            .accessibilityIdentifier("planner.exams")
                            .disabled(!(book.courseCalendar?.lessons ?? lessons) || planner.busy)
                    }
                    controls(.calendar, book.courseCalendar?.list)
                    if book.courseCalendar == nil
                        || planner.problems[.calendar]?.missingDestination == true
                    {
                        RecoverCalendarButton(
                            lessons: book.courseCalendar?.lessons ?? lessons, exams: book.courseCalendar?.exams ?? exams)
                    }
                    if book.courseCalendar != nil {
                        details(.calendar)
                        Button("移除已同步的未来日程", role: .destructive) { removeSchedule = true }
                            .disabled(
                                planner.busy || !model.allowsSystemWrites || book.courseCalendar?.events.isEmpty == true)
                    }
                } header: {
                    Label("课表写入日历", systemImage: "calendar")
                } footer: {
                    Text("只更新专用日历中尚未结束的日程，取消勾选会移除对应的未来安排。请在课表中改时间和地点。日历不含座位号、教师和私人备注。已订阅或导入日历时请留意重复。")
                }

                Section {
                    #if os(iOS)
                    if book.hasSystemSync && !model.canSync {
                        Toggle("允许后台刷新", isOn: model.setting(\.background, schedule: true))
                    }
                    #endif
                    DisclosureGroup("同步和隐私") {
                        Text("开启一项时才会单独申请对应权限。专用清单和日历建在系统默认可写账户中，内容可能随账户同步到其他设备。")
                        Text("修改本机记录、回到前台或系统数据变化时检查同步。系统到时提醒由“提醒事项”发送，通知预览遵循它的系统设置。")
                        #if os(iOS)
                        Text("后台刷新时间由系统安排。")
                        #endif
                        Text("暂停会保留两边的记录和已有提醒。恢复后会合并期间的改动。退出课表不会清除系统记录。")
                    }
                    .font(.subheadline)
                }
            }
        }
        .formStyle(.grouped)
        .navigationTitle("提醒事项与日历").compactTitle()
        .toolbar {
            if model.notebook?.hasSystemSync == true {
                ToolbarItem(placement: .primaryAction) {
                    Button {
                        Task { await planner.refresh(model) }
                    } label: {
                        if planner.refreshing {
                            ProgressView().controlSize(.small)
                        } else {
                            Label("立即同步", systemImage: "arrow.triangle.2.circlepath")
                        }
                    }
                    .accessibilityLabel("立即同步")
                    .accessibilityIdentifier("planner.refresh")
                    .disabled(planner.busy || !model.allowsSystemWrites)
                }
            }
        }
        .confirmationDialog(
            connect == .reminders ? "连接系统提醒事项？" : "连接系统日历？",
            isPresented: Binding(get: { connect != nil }, set: { if !$0 { connect = nil } }),
            titleVisibility: .visible, presenting: connect
        ) { area in
            Button(replace ? "新建并重新连接" : "继续") {
                let fresh = replace
                Task { await planner.connect(area, model: model, recreate: fresh, lessons: lessons, exams: exams) }
            }
            Button("取消", role: .cancel) {}
        } message: { area in
            let message =
                area == .reminders
                ? "会新建「南财课表 · 待办」清单，双向同步标题、备注、截止时间、优先级、到时提醒和完成状态。删除也会同步。"
                : "会新建「南财课表 · 课程与考试」日历，并随课表更新名称、时间和地点。"
            Text(message + "内容可能通过系统账户同步。" + (replace ? "原有系统记录会保留，可能出现重复。" : ""))
        }
        .confirmationDialog(
            "选择已有的课表清单",
            isPresented: Binding(get: { existing != nil }, set: { if !$0 { existing = nil } }), titleVisibility: .visible,
            presenting: existing
        ) { choices in
            ForEach(choices) { list in
                Button([list.destination.title, list.account].joinedNonempty()) { choice = list }
            }
            Button("取消", role: .cancel) {}
        } message: { choices in
            Text(choices.isEmpty ? "没有找到可写的「南财课表 · 待办」清单。请确认系统账户已同步，或新建专用清单。" : "只列出系统里保留默认名称的南财课表清单。")
        }
        .alert(
            "连接并合并现有清单？", isPresented: Binding(get: { choice != nil }, set: { if !$0 { choice = nil } }),
            presenting: choice
        ) { list in
            Button("连接并合并") { Task { await planner.connect(.reminders, model: model, reuse: list) } }
            Button("取消", role: .cancel) {}
        } message: { list in
            Text("「\(list.destination.title)」和本机待办会互相补充。同一条待办有差异时先用系统版本，本机副本可在最近删除中找回。此后的编辑和删除也会同步。")
        }
        .confirmationDialog("停止同步并移除未来日程？", isPresented: $removeSchedule, titleVisibility: .visible) {
            Button("移除并停止", role: .destructive) { planner.removeFutureEvents(model) }
        } message: {
            Text("只移除本机已写入专用日历且还未结束的安排。过去的日程、其他日程和课表都保留。")
        }
    }

    private func details(_ area: SystemArea) -> some View {
        NavigationLink {
            PlannerDetails(area: area)
        } label: {
            Label(area == .calendar ? "日程写入明细" : "待办同步明细", systemImage: "list.bullet.rectangle")
        }.accessibilityIdentifier(area == .calendar ? "planner.calendar.details" : "planner.reminders.details")
    }

    @ViewBuilder
    private func status(_ area: SystemArea, _ target: PlannerDestination?, count: Int) -> some View {
        if let target {
            VStack(alignment: .leading, spacing: 5) {
                HStack {
                    Text(target.title).font(.headline)
                    Spacer()
                    Text(target.enabled ? "\(count) 项" : "已暂停").font(.subheadline).foregroundStyle(.secondary)
                }
                if target.enabled {
                    if let date = planner.checked[area] ?? target.lastChange {
                        Text("上次同步 \(Campus.stamp(date))").font(.footnote).foregroundStyle(.secondary)
                    } else {
                        Text("等待首次同步").font(.footnote).foregroundStyle(.secondary)
                    }
                    if target.skipped > 0 {
                        let detail = area == .reminders ? "重复或格式特殊的事项" : "尚未确定时间的课次"
                        Text("已跳过 \(target.skipped) 项\(detail)").font(.footnote).foregroundStyle(.orange)
                    }
                }
            }.padding(.vertical, 3)
        }
        if let issue = planner.problems[area] {
            NoteBox(message: issue.message, color: .orange)
            if !issue.missingDestination && !area.authorized && area.canRequest, target?.enabled == true {
                Button("重新授权并同步", systemImage: "hand.raised") {
                    Task { await planner.connect(area, model: model) }
                }
                .accessibilityIdentifier(area == .calendar ? "planner.calendar.request" : "planner.reminders.request")
                .disabled(planner.busy || !model.allowsSystemWrites)
            }
            if !issue.missingDestination && !area.authorized {
                #if os(iOS)
                if let url = URL(string: UIApplication.openSettingsURLString) {
                    Link("打开系统设置", destination: url)
                        .accessibilityIdentifier(
                            area == .calendar ? "planner.calendar.settings" : "planner.reminders.settings")
                }
                #else
                Text("请前往系统设置的“隐私与安全性”，允许访问\(area.rawValue)。")
                    .font(.footnote).foregroundStyle(.secondary)
                #endif
            } else if issue.missingDestination && target != nil {
                Button("重新建立专用\(area == .reminders ? "清单" : "日历")") {
                    replace = true; connect = area
                }
                .disabled(planner.busy || !model.allowsSystemWrites)
            }
        }
    }

    @ViewBuilder
    private func controls(_ area: SystemArea, _ target: PlannerDestination?) -> some View {
        let active = target?.enabled == true
        let action = target == nil ? "连接系统\(area.rawValue)" : active ? "暂停同步" : "恢复同步"
        Button {
            if active {
                planner.pause(area, model: model)
            } else if target != nil {
                Task { await planner.connect(area, model: model) }
            } else {
                replace = false; connect = area
            }
        } label: {
            HStack {
                Label(action, systemImage: active ? "pause.circle" : "link")
                if planner.connecting == area { Spacer(); ProgressView().controlSize(.small) }
            }
        }
        .accessibilityIdentifier(area == .reminders ? "planner.reminders" : "planner.calendar")
        .disabled(planner.busy || !model.allowsSystemWrites)
    }

    private func calendarFlag(_ path: WritableKeyPath<CalendarConnection, Bool>, fallback: Binding<Bool>) -> Binding<Bool> {
        Binding(
            get: { model.notebook?.courseCalendar?[keyPath: path] ?? fallback.wrappedValue },
            set: { value in
                if model.notebook?.courseCalendar != nil {
                    model.change { $0.courseCalendar?[keyPath: path] = value }
                } else {
                    fallback.wrappedValue = value
                }
            })
    }
}
