import SwiftUI
import UserNotifications

struct ReminderSettings: View {
    @Environment(AppModel.self) var model
    @Environment(\.scenePhase) private var phase
    @State private var issue = ""
    @State private var permission: UNAuthorizationStatus = .notDetermined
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
                    LabeledContent("已安排本机提醒", value: "\(model.scheduledCount) 条")
                }
                .accessibilityIdentifier("alerts.queue")
                if permission == .notDetermined && model.allowsSystemWrites {
                    Button("申请通知权限") {
                        Task { if await requestPermission() { _ = await model.refreshAlerts() } }
                    }
                }
                if permission == .denied {
                    #if os(iOS)
                    if let url = URL(string: UIApplication.openSettingsURLString) { Link("打开系统设置", destination: url) }
                    #else
                    Text("请在系统设置的「通知」中允许南财课表发送通知。").foregroundStyle(.secondary)
                    #endif
                }
                if let error = model.reminderError { NoteBox(message: error, color: .orange) }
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
        .task(id: phase) { if phase == .active { await check(); _ = await model.refreshAlerts() } }
    }

    private var permissionText: String {
        switch permission {
        case .notDetermined: "尚未请求"
        case .denied: "已关闭"
        case .provisional: "仅静默通知"
        default: "已允许"
        }
    }

    private func check() async {
        permission = await UNUserNotificationCenter.current().notificationSettings().authorizationStatus
    }

    private func requestPermission() async -> Bool {
        issue = ""
        guard model.allowsSystemWrites else { return false }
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
                    guard let owner = model.notebook?.id else { return }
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
