import SwiftUI
import UniformTypeIdentifiers

struct LocalSetup: View {
    @Environment(AppModel.self) var model
    @Environment(\.dismiss) private var dismiss
    let route: SetupRoute
    var addingTerm = false
    @State private var target = 0
    @State private var primary = false
    @State private var confirmUpdate = false
    @State private var changingFeed = false
    @State private var missingAnchor = false
    @State private var checkedAnchor = false
    @State private var name = "我的学期"
    @State private var anchor = Campus.monday(.now)
    @State private var weeks = 18
    @State private var link = ""
    @State private var select = false
    @State private var source: ImportedTerm?
    @State private var archive: Data?
    @State private var password = ""
    @State private var filename = ""
    @State private var error = ""
    @State private var busy = false
    @State private var operation: Task<Void, Never>?

    var body: some View {
        Form {
            switch route {
            case .local:
                Section("学期") {
                    TextField("学期名称", text: $name)
                    if name.trimmed.count > 80 { Text("名称最多 80 个字符。").foregroundStyle(.orange) }
                    Stepper("共 \(weeks) 周", value: $weeks, in: 1...60)
                }
                calendar
            case .feed:
                Section {
                    SecureField("https://…/widget/…​.json", text: $link).plainInput(url: true).privacySensitive()
                        .accessibilityIdentifier("setup.feedURL")
                } header: {
                    Text("小组件链接")
                } footer: {
                    Text("从网页设置中的「iOS 桌面小组件」复制 JSON 链接，仅可读取本周、下周及最近一场考试。链接包含访问凭据，请勿分享。")
                }
            default:
                Section {
                    Button {
                        select = true
                    } label: {
                        Label(filename.or("选择 JSON 课表"), systemImage: "doc")
                    }.accessibilityIdentifier("setup.filePicker")
                } footer: {
                    Text(
                        addingTerm
                            ? "选择课表 JSON 文件，导入为一个新学期，或更新开学日期相同的已有学期。加密备份请在「备份与恢复」中合并。"
                            : "支持命令行或课表服务导出的 JSON 和南财课表加密备份。文件只在本机解析。")
                }
                if archive != nil {
                    Section {
                        SecureField("输入备份密码", text: $password).accessibilityIdentifier("setup.unlock")
                    } header: {
                        Text("恢复加密备份")
                    } footer: {
                        Text("恢复为本机离线课表，默认关闭通知与小组件共享。")
                    }
                } else if let source {
                    Section("文件内容") {
                        LabeledContent("学期", value: source.term.name)
                        LabeledContent(
                            "课表",
                            value: "\(source.term.weeks) 周 · \(source.term.courses.reduce(0) { $0 + $1.weeks.count }) 次课")
                        if !source.term.waiting.isEmpty {
                            LabeledContent("时间待定", value: "\(source.term.waiting.count) 条")
                        }
                    }
                    calendar
                    if missingAnchor {
                        Toggle("我已核对第 1 周周一", isOn: $checkedAnchor)
                        Text("文件缺少有效校历。请核对开学日期，以免所有课次偏移。").foregroundStyle(.orange)
                    }
                    if addingTerm, let book = model.notebook {
                        let matches = book.books.values.filter { $0.term.range == nil && $0.term.firstMonday == anchor }
                            .sorted { $0.term.id < $1.term.id }
                        Section {
                            Picker("保存到", selection: $target) {
                                Text("新学期").tag(0)
                                ForEach(matches, id: \.term.id) { item in
                                    Text("更新「\(item.term.name)」").tag(item.term.id)
                                }
                            }
                            if target != book.primaryID { Toggle("设为常用学期", isOn: $primary) }
                        } header: {
                            Text("导入方式")
                        } footer: {
                            Text("常用学期会同步到小组件、日历和上课提醒。更新学期会保留自建课和个人编辑。")
                        }
                    }

                }
            }
            if !error.isEmpty { NoteBox(message: error, symbol: "exclamationmark.circle", color: .orange) }
            Section {
                PrimaryAction(title: route == .local ? "创建课表" : "导入课表", symbol: "checkmark", busy: busy) {
                    if target != 0 {
                        confirmUpdate = true
                    } else if route == .feed && model.kind == .feed {
                        changingFeed = true
                    } else {
                        run()
                    }
                }
                .disabled(
                    (route == .file && source == nil && (archive == nil || password.isEmpty))
                        || (route == .local && !(1...80).contains(name.trimmed.count))
                        || (source != nil && missingAnchor && !checkedAnchor) || (route == .feed && link.trimmed.isEmpty)
                )
                .accessibilityIdentifier("setup.confirm")
            }.listRowBackground(Color.clear)
        }
        .formStyle(.grouped).disabled(busy)
        .onChange(of: anchor) { _, _ in
            target = 0; checkedAnchor = false
        }
        .confirmationDialog("确认更新这个学期的排课？", isPresented: $confirmUpdate, titleVisibility: .visible) {
            Button("更新并保留个人编辑") { run() }
        } message: {
            Text("文件中的课表会替换已有排课和时间表。旧版文件或空课表不会覆盖已有课程。")
        }
        .confirmationDialog("更换订阅并保留本机个人安排？", isPresented: $changingFeed, titleVisibility: .visible) {
            Button("确认更换") { run() }
        } message: {
            Text("请确认新链接属于自己。本机待办、手动考试和系统联动设置会保留。同一学期的课程配色与备注会沿用。")
        }
        .fileImporter(isPresented: $select, allowedContentTypes: [.json]) { result in
            do {
                let url = try result.get()
                target = 0
                archive = nil
                source = nil
                filename = ""
                password = ""
                let raw = try LocalFile.read(url)
                let payload = try JSON.parse(raw)
                if payload["format"].text == PersonalArchive.marker {
                    guard !addingTerm else { throw CampusError.invalid("请在「我的 → 备份与恢复」中选择此加密备份。") }
                    archive = raw
                    filename = url.lastPathComponent
                    error = ""
                    return
                }
                let data = try TimetableImport.filePayload(payload)
                let declared = Campus.date(data["week1_monday"].text)
                let first =
                    declared.flatMap { Campus.weekday($0) == 1 ? $0 : nil }
                    ?? TimetableImport.override(
                        data["semester_name"].text, id: data["semester_id"].int ?? 0)
                missingAnchor = first == nil
                checkedAnchor = false
                anchor = first ?? Campus.monday(.now)
                source = try TimetableImport.timetable(data, monday: anchor)
                filename = url.lastPathComponent
                error = ""
            } catch { self.error = error.localizedDescription }
        }
        .onDisappear {
            operation?.cancel(); password = ""; link = ""
        }
    }

    private func run() {
        guard !busy else { return }
        operation?.cancel()
        operation = Task { await submit() }
    }

    private var calendar: some View {
        Section {
            DatePicker(
                "第 1 周周一", selection: Binding(get: { anchor }, set: { anchor = Campus.monday($0) }),
                displayedComponents: .date)
        } footer: {
            Text("选择学期开始所在周的任意一天，会自动对齐到周一。")
        }
    }

    @MainActor private func submit() async {
        guard !busy, !Task.isCancelled else { return }
        let owner = model.notebook?.id
        busy = true
        error = ""
        defer { busy = false }
        do {
            let book: Notebook
            switch route {
            case .local:
                let term = Term(
                    semester: Semester(id: 1, name: name.trimmed), firstMonday: anchor,
                    weeks: weeks, courses: [], updated: .now)
                book = Notebook(ImportedTerm(term: term, student: Student(), semesters: []), connection: .manual)
            case .feed:
                let url = try ServiceAddress.feed(link)
                let result = try await ServiceClient.feed(url)
                var value = model.kind == .feed ? model.notebook : nil
                if value == nil {
                    value = Notebook(
                        ImportedTerm(term: result.term, student: Student(), semesters: []), connection: .feed(url))
                }
                guard var candidate = value else { return }
                try candidate.updateFeed(result, url: url, changingLink: true)
                book = candidate
            default:
                if let archive {
                    let key = password
                    book = try await Task.detached(priority: .userInitiated) {
                        try PersonalArchive.open(archive, password: key)
                    }.value
                    password = ""
                } else if var source {
                    source.term.firstMonday = anchor
                    if addingTerm {
                        guard var existing = model.notebook, existing.id == owner else { return }
                        try existing.importLocalTerm(source, replacing: target == 0 ? nil : target, primary: primary)
                        if model.change({ $0 = existing }) {
                            model.selectedDay = existing.current.term.closestDay(to: .now)
                            dismiss()
                        }
                        return
                    }
                    book = Notebook(source, connection: .file)
                } else {
                    return
                }
            }
            try Task.checkCancellation()
            guard owner == model.notebook?.id else { return }
            try model.install(book)
            dismiss()
        } catch is CancellationError { return } catch { self.error = error.localizedDescription }
    }
}
