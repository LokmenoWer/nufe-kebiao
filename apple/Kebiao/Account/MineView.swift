import SwiftUI
import UniformTypeIdentifiers

struct MineView: View {
    @Environment(AppModel.self) var model
    let book: Notebook
    #if os(macOS)
    @AppStorage("showMenuBar") private var showMenuBar = true
    #endif
    @State private var exit = false
    @State private var replaceDemo = false
    @State private var confirmLocal = false
    @State private var performing = false

    private var isPhonePlatform: Bool {
        #if os(iOS)
        true
        #else
        false
        #endif
    }

    var body: some View {
        Form {
            Section {
                HStack(spacing: 16) {
                    Circle().fill(Color.inkBlue.gradient).frame(width: 58, height: 58)
                        .overlay { Image(systemName: "graduationcap.fill").font(.system(size: 24)).foregroundStyle(.white) }
                    VStack(alignment: .leading, spacing: 5) {
                        Text(book.student.name.or(book.kind.rawValue)).font(.title2.bold())
                        Text(
                            [book.kind.rawValue, book.student.code.isEmpty ? "" : "尾号 " + book.student.code.suffix(4)]
                                .joinedNonempty()
                        )
                        .font(.callout).foregroundStyle(.secondary)
                    }
                    Spacer()
                    if model.loading || performing { ProgressView().controlSize(.small) }
                }.padding(.vertical, 6).privacySensitive()
                LabeledContent(book.semesterPinned ? "已固定常用学期" : "常用学期", value: book.primary.term.name)
                if model.canSync {
                    LabeledContent("上次更新", value: Campus.stamp(book.primary.term.updated))
                    if let message = model.syncMessage { NoteBox(message: message, color: .orange) }
                    if model.kind != .feed {
                        Button(model.requiresLogin ? "重新登录" : "更新登录会话", systemImage: "person.badge.key") {
                            model.modal = .connect
                        }
                    } else {
                        Button("更换订阅地址") { model.modal = .connect }
                    }
                    Button("刷新常用课表", systemImage: "arrow.clockwise") { Task { await model.refresh(primaryOnly: true) } }
                        .disabled(
                            model.loading)
                    NavigationLink {
                        ConnectionLog()
                    } label: {
                        Label("本机连接记录", systemImage: "waveform.path.ecg")
                    }.accessibilityIdentifier("connections.open")
                } else if model.demo {
                    Button("连接自己的课表", systemImage: "person.crop.circle.badge.plus") { replaceDemo = true }
                        .alert("用自己的课表替换示例？", isPresented: $replaceDemo) {
                            Button("继续连接") { if model.demo, model.notebook?.id == book.id { model.modal = .connect } }
                            Button("先导出备份") { model.modal = .backup }
                            Button("取消", role: .cancel) {}
                        } message: {
                            Text("连接、创建或导入成功后，示例及其自建安排会被替换。可以先备份，再在新课表中选择合并需要的内容。")
                        }
                }
                if model.canSync || (isPhonePlatform && book.hasSystemSync) {
                    Toggle(model.canSync ? "自动刷新" : "后台同步系统安排", isOn: model.setting(\.background, schedule: true))
                    #if os(iOS)
                    if let warning = model.backgroundIssue, model.prefs.background {
                        NoteBox(message: warning, color: .orange)
                        if let url = URL(string: UIApplication.openSettingsURLString) { Link("打开系统设置", destination: url) }
                    }
                    #endif
                }
            } footer: {
                #if os(iOS)
                if model.canSync || book.hasSystemSync {
                    Text("开启后，系统允许时会在后台尝试刷新，时间由系统决定。连接的日历和提醒事项在打开应用时都会核对。")
                }
                #else
                if model.canSync { Text("打开应用和返回前台时检查更新。系统日历和提醒事项的同步开关独立管理。") }
                #endif
            }

            if case .web(let credentials) = book.connection {
                Section("账号服务") {
                    NavigationLink {
                        CloudAccount(address: credentials.address)
                    } label: {
                        Label("同步、订阅与账号管理", systemImage: "person.badge.key")
                    }.accessibilityIdentifier("cloud.settings")
                    NavigationLink {
                        RefreshHistory()
                    } label: {
                        Label("刷新记录", systemImage: "clock.arrow.circlepath")
                    }.accessibilityIdentifier("cloud.history")
                }
            }
            Section("课表与显示") {
                if book.localTerms {
                    NavigationLink {
                        LocalTermsView()
                    } label: {
                        Label("本机学期", systemImage: "calendar.badge.clock")
                    }
                }
                SystemIntegrationLink()
                NavigationLink {
                    ReminderSettings()
                } label: {
                    Label("通知与提醒", systemImage: "bell.badge")
                }.accessibilityIdentifier("alerts.settings")
                if let warning = model.reminderError { NoteBox(message: warning, color: .orange) }
                NavigationLink {
                    ShortcutGuide()
                } label: {
                    Label("快捷指令与 Siri", systemImage: "square.stack.3d.up")
                }.accessibilityIdentifier("shortcuts.guide")
                Picker("外观", selection: model.setting(\.appearance)) {
                    ForEach(["系统", "浅色", "深色"], id: \.self) { Text($0) }
                }
                #if os(iOS)
                Toggle("默认打开周课表", isOn: model.setting(\.weekFirst))
                #else
                Toggle("在菜单栏显示课表", isOn: $showMenuBar)
                #endif
                Toggle("日课表显示教师", isOn: model.setting(\.showTeachers))
                Toggle("周末无课时隐藏周末", isOn: model.setting(\.hideWeekend))
                Toggle("默认隐藏成绩", isOn: model.setting(\.redactScores))
                    .accessibilityHint("再次进入成绩页面或从后台返回后隐藏成绩")
            }
            Section {
                if model.hasGroup {
                    Toggle("允许桌面小组件读取安排", isOn: model.setting(\.widget, schedule: true))
                    if book.preferences.widget {
                        Toggle("小组件显示教师", isOn: model.setting(\.widgetTeachers, schedule: true))
                        Toggle("小组件显示考试座位", isOn: model.setting(\.widgetExamSeats, schedule: true))
                        Toggle("小组件显示待办", isOn: model.setting(\.widgetTasks, schedule: true))
                            .accessibilityIdentifier("widgets.tasks")
                    }
                    if model.widgetWarning { NoteBox(message: "小组件快照未能保存。请在预览页重试，必要时先移除桌面小组件。", color: .orange) }
                }
                NavigationLink {
                    WidgetPreview(book: book, expired: model.requiresLogin)
                } label: {
                    Label("小组件预览", systemImage: "rectangle.grid.2x2")
                }
                .accessibilityIdentifier("widgets.preview")
                NavigationLink {
                    BackupCenter()
                } label: {
                    Label("备份与恢复", systemImage: "lock.doc")
                }.accessibilityIdentifier("backup.center")
                NavigationLink {
                    CalendarExportView()
                } label: {
                    Label("导出日历文件", systemImage: "calendar.badge.plus")
                }.accessibilityIdentifier("ics.export")
            } header: {
                Text("桌面与日历")
            } footer: {
                if model.hasGroup {
                    Text("小组件使用常用学期。待办只共享前八项未完成事项的标题、时间和优先级。座位号仅在主屏幕「考试倒计时」中显示。")
                } else {
                    Text("此构建未启用共享容器。导出日历时可预览日程并选择包含的字段。")
                }
            }
            Section {
                NavigationLink {
                    PrivacyInfo(allowActions: true)
                } label: {
                    Label("使用说明与隐私", systemImage: "hand.raised")
                }.accessibilityIdentifier("account.info")
                LabeledContent(
                    "南财课表 · 非官方",
                    value: Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "1.0")
                Button(model.demo ? "退出示例" : "退出并清除本机数据", role: .destructive) { exit = true }
                    .disabled(performing).accessibilityIdentifier("account.exit")
            }
        }
        .formStyle(.grouped)
        .navigationTitle("我的")
        .alert("清除本机课表、待办、会话和提醒？", isPresented: $exit) {
            Button("先导出备份") { model.modal = .backup }
            Button("退出并清除", role: .destructive) { Task { await logout() } }
            Button("取消", role: .cancel) {}
        } message: {
            Text("本机自建的安排和备注将无法恢复。系统提醒事项、日历、其他设备和学校记录会保留。")
        }
        .confirmationDialog("暂时无法注销网站会话。仍要清除此设备？", isPresented: $confirmLocal, titleVisibility: .visible) {
            Button("只清除本机", role: .destructive) { model.erase() }
        }
    }

    private func logout() async {
        guard !performing, let owner = model.notebook?.id else { return }
        performing = true
        defer { performing = false }
        if let web = model.web {
            do {
                let value = try await web.call("/api/logout", body: [:])
                guard value["ok"].yes else { throw CampusError.invalid("没有收到本站退出回执。") }
            } catch CampusError.server(401, _) {} catch {
                if model.notebook?.id == owner { confirmLocal = true }
                return
            }
        }
        guard model.notebook?.id == owner else { return }
        model.erase()
    }
}

struct ExportFile: FileDocument {
    static var readableContentTypes: [UTType] { [.calendarEvent, .commaSeparatedText, .json, .png] }
    var data: Data
    init(data: Data) { self.data = data }
    init(configuration: ReadConfiguration) throws {
        guard let value = configuration.file.regularFileContents else { throw CocoaError(.fileReadCorruptFile) }
        data = value
    }
    func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper { FileWrapper(regularFileWithContents: data) }
}
