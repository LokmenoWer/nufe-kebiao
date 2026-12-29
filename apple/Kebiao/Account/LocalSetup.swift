import SwiftUI
import UniformTypeIdentifiers

struct LocalSetup: View {
    @Environment(AppModel.self) var model
    @Environment(\.dismiss) private var dismiss
    let route: SetupRoute
    @State private var name = "我的学期"
    @State private var anchor = Campus.monday(.now)
    @State private var weeks = 18
    @State private var link = ""
    @State private var select = false
    @State private var source: JSON?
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
                    Stepper("共 \(weeks) 周", value: $weeks, in: 1...60)
                }
                calendar
            case .feed:
                Section {
                    SecureField("https://…/widget/…​.json", text: $link).plainInput(url: true)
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
                    }
                } footer: {
                    Text("支持项目命令行、课表 API 返回的 JSON 文件和南财课表加密备份。文件只在本机解析。")
                }
                if archive != nil {
                    Section {
                        SecureField("输入备份密码", text: $password)
                    } header: {
                        Text("恢复加密备份")
                    } footer: {
                        Text("恢复为本机离线课表，默认关闭通知与小组件共享。")
                    }
                } else if let source {
                    Section("已选择") {
                        LabeledContent("学期", value: source["semester_name"].text)
                        LabeledContent("排课", value: "\(source["activities"].list.count) 条")
                    }
                    calendar
                }
            }
            if !error.isEmpty { NoteBox(message: error, symbol: "exclamationmark.circle", color: .orange) }
            Section {
                PrimaryAction(title: route == .local ? "创建课表" : "导入课表", symbol: "checkmark", busy: busy) {
                    operation = Task { await submit() }
                }
                .disabled(
                    (route == .file && source == nil && (archive == nil || password.isEmpty))
                        || (route == .local && name.trimmed.isEmpty) || (route == .feed && link.trimmed.isEmpty)
                )
                .accessibilityIdentifier("setup.confirm")
            }.listRowBackground(Color.clear)
        }
        .formStyle(.grouped)
        .fileImporter(isPresented: $select, allowedContentTypes: [.json]) { result in
            do {
                let url = try result.get()
                archive = nil
                source = nil
                filename = ""
                password = ""
                let raw = try LocalFile.read(url)
                let data = try JSON.parse(raw)
                if data["format"].text == PersonalArchive.marker {
                    archive = raw
                    filename = url.lastPathComponent
                    error = ""
                    return
                }
                guard data["activities"].isArray else { throw CampusError.invalid("未找到排课列表。") }
                source = data
                filename = url.lastPathComponent
                anchor =
                    Campus.date(data["week1_monday"].text) ?? TimetableImport.override(
                        data["semester_name"].text, id: data["semester_id"].int ?? 0) ?? Campus.monday(.now)
                error = ""
            } catch { self.error = error.localizedDescription }
        }
        .onDisappear { operation?.cancel() }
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
        busy = true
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
                var value = Notebook(
                    ImportedTerm(term: result.term, student: Student(), semesters: []), connection: .feed(url))
                if let existing = model.notebook, existing.kind == .feed {
                    value.preferences = existing.preferences
                    value.id = existing.id
                    value.assignments = existing.assignments
                    value.taskList = existing.taskList
                    value.courseCalendar = existing.courseCalendar
                    value.removedTasks = existing.removedTasks
                    value.current.notes = existing.current.notes
                    value.current.colors = existing.current.colors
                    value.exams = existing.exams.filter(\.custom) + result.exams
                } else {
                    value.exams = result.exams
                }
                value.status = result.status
                value.current.importChanges(result.changes, now: .now)
                book = value
            default:
                if let archive {
                    let key = password
                    book = try await Task.detached(priority: .userInitiated) {
                        try PersonalArchive.open(archive, password: key)
                    }.value
                    password = ""
                } else if let source {
                    book = try Notebook(TimetableImport.timetable(source, monday: anchor), connection: .file)
                } else {
                    return
                }
            }
            try Task.checkCancellation()
            try model.install(book)
            dismiss()
        } catch is CancellationError { return } catch { self.error = error.localizedDescription }
    }
}
