import SwiftUI
import UserNotifications

struct ReminderSettings: View {
    @Environment(AppModel.self) var model
    @Environment(\.scenePhase) private var phase
    @State private var issue = ""
    @State private var permission: UNAuthorizationStatus?
    @State private var requesting = false
    @State private var lastCheck = UUID()
    @State private var slowResponse = false
    private var checkingPermission: Bool { permission == nil || requesting }
    var body: some View {
        Form {
            Section {
                SystemIntegrationLink()
            }
            Section {
                Toggle("上课提醒", isOn: toggle(\.classes)).accessibilityIdentifier("alerts.lessons")
                if model.prefs.reminders.classes {
                    Stepper(
                        "提前 \(model.prefs.reminders.classLead) 分钟",
                        value: model.setting(\.reminders.classLead, schedule: true), in: 1...120)
                }
                if model.canSync { Toggle("课表变动提醒", isOn: toggle(\.changes)) }
            } header: {
                Text("课程")
            } footer: {
                Text("按常用学期已知的北京时间排期。若已使用日历或 Scriptable 提醒，建议只保留一个渠道。")
            }
            Section("考试与学业") {
                Toggle("考前提醒", isOn: toggle(\.exams))
                if model.prefs.reminders.exams {
                    Stepper(
                        "提前 \(model.prefs.reminders.examLead) 分钟",
                        value: model.setting(\.reminders.examLead, schedule: true), in: 1...120)
                    Toggle("前一天 20:00 汇总次日考试", isOn: model.setting(\.reminders.evening, schedule: true))
                }
                if model.kind == .web || model.kind == .school {
                    Toggle("新成绩、考试变动和教务通知", isOn: toggle(\.academics))
                    Toggle("选课批次变动提醒", isOn: toggle(\.watchSelection)).accessibilityIdentifier("alerts.selection")
                    if model.prefs.reminders.watchSelection {
                        if let date = model.notebook?.selectionCheck?.checked {
                            LabeledContent("批次核对时间", value: Campus.stamp(date))
                        }
                        Text("首次核对只建立记录。之后发现批次或开放时间变化时提醒。自动检查需要开启自动刷新，后台时机由系统决定。不会提交志愿。")
                            .font(.footnote).foregroundStyle(.secondary)
                    }
                }
            }
            Section {
                Toggle("隐藏提醒详情", isOn: model.setting(\.reminders.privateText, schedule: true)).accessibilityIdentifier(
                    "alerts.private")
                LabeledContent("系统通知权限", value: permissionText)
                NavigationLink {
                    PendingAlerts()
                } label: {
                    TimelineView(.everyMinute) { context in
                        let count = model.scheduledAlerts?.filter { $0.at > context.date }.count
                        LabeledContent("已安排本机提醒", value: count.map { "\($0) 条" } ?? "正在核对…")
                    }
                }
                .accessibilityIdentifier("alerts.queue")
                if requesting {
                    ProgressView("正在等待系统确认通知权限…").accessibilityIdentifier("alerts.requesting")
                } else if model.allowsSystemWrites && (permission == nil || permission == .notDetermined) {
                    Button("申请通知权限") {
                        Task { if await requestPermission() { await model.refreshAlerts() } }
                    }
                }
                if slowResponse && checkingPermission {
                    NoteBox(message: "系统还没有返回通知权限。可以先使用其他功能，稍后回到这里重新核对。", color: .orange)
                }
                if permission == .denied || (slowResponse && checkingPermission) {
                    #if os(iOS)
                    if let url = URL(string: UIApplication.openSettingsURLString) { Link("打开系统设置", destination: url) }
                    #else
                    Text("请在系统设置的「通知」中允许南财课表发送通知。").foregroundStyle(.secondary)
                    #endif
                }
                if !requesting, let error = model.reminderError { NoteBox(message: error, color: .orange) }
                if let last = model.announcementError { NoteBox(message: last, color: .orange) }
                if !model.allowsSystemWrites { NoteBox(message: "预览不会申请通知权限或写入通知。") }
                if !issue.isEmpty { NoteBox(message: issue, color: .orange) }
            } header: {
                Text("本机与隐私")
            } footer: {
                Text("优先安排最近 60 条课程、考试和待办提醒。打开应用或刷新后会补排。点按查看已排期的通知。已同步的待办闹钟由“提醒事项”发送，不占用本机通知名额。隐藏详情只影响南财课表的通知。")
            }
        }
        .formStyle(.grouped).navigationTitle("通知与提醒").compactTitle()
        .task(id: phase) { if phase == .active { await check(); await model.refreshAlerts() } }
        .task(id: checkingPermission) {
            slowResponse = false
            guard checkingPermission, model.allowsSystemWrites else { return }
            do { try await Task.sleep(for: .seconds(6)) } catch { return }
            if !Task.isCancelled { slowResponse = true }
        }
    }

    private var permissionText: String {
        switch permission {
        case nil: requesting ? "等待确认" : "正在查询…"
        case .notDetermined: requesting ? "等待确认" : "尚未请求"
        case .denied: "已关闭"
        case .provisional: "仅静默通知"
        default: "已允许"
        }
    }

    private func check() async {
        let ticket = UUID()
        lastCheck = ticket
        let latest = await model.reminders.authorization()
        if ticket == lastCheck, !Task.isCancelled { permission = latest }
    }

    private func requestPermission() async -> Bool {
        guard !requesting, model.allowsSystemWrites else { return false }
        requesting = true
        defer { requesting = false }
        issue = ""
        do { try await model.reminders.request() } catch { issue = error.localizedDescription }
        await check()
        return issue.isEmpty
    }

    private func toggle(_ key: WritableKeyPath<Reminders, Bool>) -> Binding<Bool> {
        Binding(
            get: { model.prefs.reminders[keyPath: key] },
            set: { value in
                Task {
                    issue = ""
                    guard !requesting, let owner = model.notebook?.id else { return }
                    if value, !(await requestPermission()) { return }
                    guard owner == model.notebook?.id else { return }
                    guard
                        model.change({ book in
                            book.preferences.reminders[keyPath: key] = value
                            if !book.preferences.reminders.watchSelection { book.selectionCheck = nil }
                        })
                    else { return }
                    if key == \Reminders.watchSelection && value {
                        do { _ = try await model.academic(.turns, force: true) } catch {
                            if owner == model.notebook?.id && !Task.isCancelled {
                                issue = "批次提醒已启用，首次核对未完成。" + error.localizedDescription
                            }
                        }
                    }
                    await check()
                }
            })
    }
}
