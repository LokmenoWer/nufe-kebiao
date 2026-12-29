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
    @State private var preview: RestorePreview?
    @State private var issue = ""
    @State private var message = ""

    var body: some View {
        Form {
            Section {
                SecureField("备份密码，至少 8 个字符", text: $secret).accessibilityIdentifier("backup.first")
                SecureField("再次输入密码", text: $repeated).accessibilityIdentifier("backup.second")
                if !repeated.isEmpty && repeated != secret { Text("两次输入的密码不同。").foregroundStyle(.orange) }
                Button("导出加密备份", systemImage: "square.and.arrow.up") { Task { await export() } }
                    .disabled(!(8...256).contains(secret.count) || secret != repeated || secret.utf8.count > 1024)
                    .accessibilityIdentifier("backup.export")
            } header: {
                Text("导出到文件")
            } footer: {
                Text("备份包含本机已有学期的课表、颜色、备注、考试、待办、收藏教室、显示偏好和小组件排版。不会导出登录凭证、账号资料、成绩、系统清单关联、最近删除或学业缓存。请单独保管密码，遗失后无法找回。")
            }

            Section {
                Button(filename.or("选择加密备份"), systemImage: "doc") { selecting = true }.accessibilityIdentifier(
                    "backup.select")
                if selectedFile != nil {
                    SecureField("原备份密码", text: $unlock).accessibilityIdentifier("backup.password")
                    Button("解锁并预览合并内容", systemImage: "doc.text.magnifyingglass") { Task { await previewMerge() } }
                        .accessibilityIdentifier("backup.preview")
                        .disabled(unlock.isEmpty)
                }
            } header: {
                Text("合并到当前课表")
            } footer: {
                Text(
                    "可分别合并自建课程、备注、配色、待办、手动考试和收藏教室。默认保留本机外观和排版，也可在预览中选择替换。本机课表还能导入缺少的学期。恢复的待办默认关闭提醒。若需整份离线恢复，请先导出当前备份，再从欢迎页选择「导入文件」。"
                )
            }
            if busy { ProgressView("正在处理备份…") }
            if !message.isEmpty { Text(message).foregroundStyle(.green) }
            if !issue.isEmpty { NoteBox(message: issue, symbol: "exclamationmark.circle", color: .orange) }
        }
        .formStyle(.grouped).disabled(busy).navigationTitle("备份与恢复").compactTitle().privacySensitive()
        .onDisappear {
            secret = ""; repeated = ""; unlock = ""
        }
        .fileExporter(
            isPresented: $exporting, document: file, contentType: .json,
            defaultFilename: backupName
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
        .sheet(item: $preview) { value in
            NavigationStack {
                MergePreview(preview: value) { report in
                    selectedFile = nil
                    filename = ""
                    message = "已合并 \(report.count) 项，跳过 \(report.skipped) 项。"
                }
            }.modalSize()
        }
    }

    private var backupName: String {
        let now = Date.now
        let time = Campus.clock(now).replacingOccurrences(of: ":", with: "-")
        let second = String(format: "%02d", Campus.calendar.component(.second, from: now))
        return "南财课表-加密备份-\(Campus.ymd(now))-\(time)-\(second).json"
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

    private func previewMerge() async {
        guard let selectedFile, let id = model.notebook?.id, !busy else { return }
        busy = true
        issue = ""
        message = ""
        let key = unlock
        defer { busy = false }
        do {
            let source = try await Task.detached(priority: .userInitiated) {
                try PersonalArchive.preview(selectedFile, password: key)
            }.value
            guard model.notebook?.id == id else { return }
            unlock = ""
            preview = RestorePreview(archive: source.book, display: source.display, owner: id)
        } catch { issue = error.localizedDescription }
    }
}

struct RestorePreview: Identifiable {
    let id = UUID()
    let archive: Notebook
    let display: PersonalArchive.Display?
    let owner: UUID
}
