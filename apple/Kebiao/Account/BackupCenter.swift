import SwiftUI
import UniformTypeIdentifiers

enum LocalFile {
    static func read(_ url: URL) throws -> Data {
        let granted = url.startAccessingSecurityScopedResource()
        defer { if granted { url.stopAccessingSecurityScopedResource() } }
        let values = try url.resourceValues(forKeys: [.fileSizeKey, .isRegularFileKey])
        guard values.isRegularFile == true, let size = values.fileSize, size <= PersonalArchive.maxBytes else {
            throw CampusError.invalid("请选择不超过 8 MB 的 JSON 文件。")
        }
        return try Data(contentsOf: url)
    }
}

struct BackupCenter: View {
    @Environment(AppModel.self) private var model
    @State private var exporting = false
    @State private var selecting = false
    @State private var file: ExportFile?
    @State private var selectedFile: Data?
    @State private var filename = ""
    @State private var secret = ""
    @State private var repeated = ""
    @State private var unlock = ""
    @State private var busy = false
    @State private var confirm = false
    @State private var issue = ""
    @State private var message = ""

    var body: some View {
        Form {
            Section {
                SecureField("备份密码，至少 8 个字符", text: $secret)
                SecureField("再次输入密码", text: $repeated)
                if !repeated.isEmpty && repeated != secret { Text("两次输入的密码不同。").foregroundStyle(.orange) }
                Button("导出加密备份", systemImage: "square.and.arrow.up") { Task { await export() } }
                    .disabled(!(8...256).contains(secret.count) || secret != repeated)
            } header: {
                Text("导出到文件")
            } footer: {
                Text("备份包含本机已有学期的课表、颜色、备注、考试和待办。不会导出登录凭证、账号资料、成绩、系统清单关联、最近删除或学业缓存。请单独保管密码，遗失后无法找回。")
            }

            Section {
                Button(filename.or("选择加密备份"), systemImage: "doc") { selecting = true }
                if selectedFile != nil {
                    SecureField("原备份密码", text: $unlock)
                    Button("合并本机安排", systemImage: "square.and.arrow.down") { confirm = true }
                        .disabled(unlock.isEmpty)
                }
            } header: {
                Text("合并到当前课表")
            } footer: {
                Text("合并所有待办、手动考试和开学日期相同的学期内新增的课程、备注与颜色，保留本机已有编辑。恢复的待办默认关闭提醒。若要离线恢复整份备份，请先退出，再从欢迎页选择「导入文件」。")
            }
            if busy { ProgressView("正在处理备份…") }
            if !message.isEmpty { Text(message).foregroundStyle(.green) }
            if !issue.isEmpty { NoteBox(message: issue, symbol: "exclamationmark.circle", color: .orange) }
        }
        .formStyle(.grouped).disabled(busy).navigationTitle("备份与恢复").compactTitle()
        .fileExporter(
            isPresented: $exporting, document: file, contentType: .json,
            defaultFilename: "南财课表-加密备份-\(Campus.ymd(.now)).json"
        ) { result in
            file = nil
            switch result {
            case .success: message = "已保存加密备份"
            case .failure(let error): issue = error.localizedDescription
            }
        }
        .fileImporter(isPresented: $selecting, allowedContentTypes: [.json]) { result in
            do {
                let url = try result.get()
                selectedFile = nil
                filename = ""
                unlock = ""
                selectedFile = try LocalFile.read(url)
                filename = url.lastPathComponent
                issue = ""
                message = ""
            } catch { issue = error.localizedDescription }
        }
        .confirmationDialog("将备份中的自建安排合并到当前账号？", isPresented: $confirm, titleVisibility: .visible) {
            Button("确认合并") { Task { await merge() } }
            Button("取消", role: .cancel) {}
        } message: {
            if model.notebook?.hasSystemSync == true || model.prefs.widget && model.prefs.widgetTasks {
                Text("新合并的课程、考试与待办也会按当前设置同步到系统和桌面小组件。")
            } else {
                Text("保留本机已有记录，新增安排按当前学期匹配。")
            }
        }
    }

    private func export() async {
        guard let book = model.notebook, !busy else { return }
        busy = true
        issue = ""
        message = ""
        let key = secret
        defer { busy = false }
        do {
            let data = try await Task.detached(priority: .userInitiated) {
                try PersonalArchive.create(book, password: key)
            }.value
            guard model.notebook?.id == book.id else { return }
            file = ExportFile(data: data)
            repeated = ""
            secret = ""
            exporting = true
        } catch { issue = error.localizedDescription }
    }

    private func merge() async {
        guard let selectedFile, let id = model.notebook?.id, !busy else { return }
        busy = true
        issue = ""
        message = ""
        let key = unlock
        defer { busy = false }
        do {
            let source = try await Task.detached(priority: .userInitiated) {
                try PersonalArchive.open(selectedFile, password: key)
            }.value
            guard model.notebook?.id == id else { return }
            var count = 0
            if model.change({ count = $0.mergePersonalItems(from: source) }) {
                unlock = ""
                message = count == 0 ? "没有可新增的本机安排。" : "已合并 \(count) 项记录"
            }
        } catch { issue = error.localizedDescription }
    }
}
