import ImageIO
import SwiftUI
#if os(iOS)
import UIKit
#else
import AppKit
#endif

struct NoticesView: View {
    @Environment(AppModel.self) private var model
    private func read(_ row: JSON) -> Bool { model.notebook?.isRead(row) ?? row["read"].yes }
    @State private var query = ""
    @State private var unread = false
    @State private var scope = NoticeScope.all
    @State private var reading: Selection?

    private struct Selection: Identifiable {
        let id = UUID()
        let row: JSON
    }

    var body: some View {
        AcademicList(request: .notices) { data in
            let notices = data["notices"].list
            let scopeItems = notices.filter {
                scope.includes($0) && $0.contains(query, keys: ["title", "content", "send_time"])
            }
            let items = scopeItems.filter { !unread || !read($0) }
            Section {
                Picker("通知范围", selection: $scope) {
                    ForEach(NoticeScope.allCases) { option in
                        Text(option.rawValue + "（\(notices.filter(option.includes).count)）").tag(option)
                    }
                }.accessibilityIdentifier("notice.scope")
                Toggle("只看未读（\(scopeItems.filter { !read($0) }.count)）", isOn: $unread)
                    .accessibilityIdentifier("notice.unread")
            }
            Section {
                RecordRows(items, empty: unread ? "没有匹配的未读通知" : "暂无相关通知") { row in
                    Button {
                        reading = Selection(row: row)
                    } label: {
                        HStack(alignment: .firstTextBaseline, spacing: 8) {
                            Circle().fill(read(row) ? Color.clear : Color.brand).frame(width: 8, height: 8)
                            VStack(alignment: .leading, spacing: 6) {
                                Text(row["title"].text.or("系统通知")).font(.headline)
                                Text(row["content"].text).font(.subheadline).lineLimit(2)
                                Text(
                                    [
                                        row["force_confirm"].yes ? "需确认" : "",
                                        row["archived"].yes ? "已归档" : "",
                                        row["kind"].text == "notification" ? "系统提醒" : "",
                                        row["send_time"].text,
                                    ].joinedNonempty(" · ")
                                )
                                .font(.caption).foregroundStyle(row["force_confirm"].yes ? Color.orange : Color.secondary)
                            }
                            Spacer(minLength: 0)
                            Image(systemName: "chevron.right").font(.caption).foregroundStyle(.tertiary)
                        }.padding(.vertical, 6).contentShape(Rectangle())
                    }.buttonStyle(.plain)
                        .accessibilityIdentifier("notice.row")
                        .accessibilityValue(read(row) ? "已读" : "未读")
                }
            }
        }.navigationTitle("教务通知").compactTitle().searchable(text: $query, prompt: "标题、正文或日期")
            .sheet(item: $reading) { selection in
                NavigationStack { NoticeReader(row: selection.row).toolbar { CloseSheet() } }.modalSize()
            }
    }
}

private struct NoticeReader: View {
    @Environment(AppModel.self) var model
    let row: JSON
    @State private var sent = false
    @State private var makeTask = false
    @State private var sending = false
    @State private var error = ""

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                Text(row["title"].text.or("教务通知")).font(.title2.bold())
                Text(row["send_time"].text).font(.subheadline).foregroundStyle(.secondary)
                Divider()
                Text(row["content"].text.or("此通知没有文字正文，请在教务系统查看。"))
                    .lineSpacing(6).textSelection(.enabled)
                if let url = SchoolNotice.original(row), !model.demo {
                    Link("在学校教务系统查看原文", destination: url)
                        .accessibilityIdentifier("notice.original")
                } else if (row["force_confirm"].yes || row["content"].text.isEmpty) && !model.demo {
                    Link("前往学校教务系统", destination: School.sso)
                }
                if row["force_confirm"].yes {
                    NoteBox(message: "这条通知需要确认，请到教务系统完成。", symbol: "exclamationmark.circle", color: .orange)
                } else if row["read"].yes || sent {
                    Label("已读", systemImage: "checkmark.circle").foregroundStyle(.secondary)
                } else if (model.web != nil || model.school != nil), row["kind"].text == "notice", (row["id"].int ?? 0) > 0
                {
                    Button("在教务系统标为已读", systemImage: "checkmark.circle") {
                        Task { await mark() }
                    }.disabled(sending)
                } else if Notebook.noticeKey(row) != nil {
                    let seen = model.notebook?.isRead(row) == true
                    Button(seen ? "在本机标为未读" : "在本机标为已读", systemImage: seen ? "envelope" : "envelope.open") {
                        model.change({ $0.markNotice(row, onServer: false) }, schedule: false)
                    }
                }
                Button("添加到待办", systemImage: "checklist") { makeTask = true }.accessibilityIdentifier("notice.task")
                if !error.isEmpty { Text(error).foregroundStyle(.orange) }
            }.frame(maxWidth: 700, alignment: .leading).padding(22)
        }.navigationTitle("通知详情").compactTitle()
            .sheet(isPresented: $makeTask) {
                NavigationStack {
                    TaskEditor(
                        value: nil, suggestedTitle: row["title"].text.or("查看教务通知"), suggestedNote: row["content"].text)
                }
                .modalSize()
            }
    }

    private func mark() async {
        sending = true
        defer { sending = false }
        do {
            try await model.markNoticeRead(row)
            sent = true
            error = ""
        } catch { if !Task.isCancelled { self.error = error.localizedDescription } }
    }
}

struct TextbooksView: View {
    @Environment(AppModel.self) private var model
    @State private var semester: Semester
    @State private var query = ""
    @State private var missing = false
    @State private var item: OrderDraft?
    @State private var copied = ""
    private struct OrderDraft: Identifiable {
        let id = UUID()
        let order: TextbookOrder
    }
    init(semester: Semester) { _semester = State(initialValue: semester) }

    var body: some View {
        AcademicList(
            request: .textbooks(semester.id),
            controls: {
                Section {
                    if let options = model.notebook?.semesters, options.count > 1 {
                        Picker("学期", selection: $semester) {
                            ForEach(options) { term in Text(term.name).tag(term) }
                        }
                    } else {
                        Text(semester.name)
                    }
                    Toggle("只看待领取", isOn: $missing)
                }
            }
        ) { data in
            let rows = data["textbooks"].list
            let counts = rows.compactMap { TextbookOrder(row: $0).remaining }
            let results = rows.filter {
                (!missing || (TextbookOrder(row: $0).remaining ?? 0) > 0)
                    && $0.contains(query, keys: ["name", "author", "isbn", "publisher", "edition", "type"])
            }
            Section {
                RecordRows(results, empty: rows.isEmpty ? "本学期暂无教材" : "没有符合条件的教材") { row in
                    details(TextbookOrder(row: row)).id([row["isbn"].text, row["name"].text, semester.name])
                }
            } header: {
                Text("共 \(rows.count) 种 · \(counts.filter { $0 > 0 }.count) 种待领")
            } footer: {
                if counts.count != rows.count {
                    Text("\(rows.count - counts.count) 种教材未提供完整的领用数量，未计入待领。")
                }
            }
        }.navigationTitle("我的教材").compactTitle().searchable(text: $query, prompt: "教材、作者、出版社或 ISBN")
            .sheet(item: $item) { draft in
                NavigationStack {
                    TaskEditor(
                        value: nil, suggestedTitle: "领取" + draft.order.row["name"].text, suggestedNote: draft.order.note)
                }.modalSize()
            }
    }

    private func details(_ order: TextbookOrder) -> some View {
        let row = order.row
        let isbn = row["isbn"].text
        return DisclosureGroup {
            FieldList(pairs: [
                ("作者", row["author"].text), ("出版社", row["publisher"].text),
                ("版本", row["edition"].text), ("出版日期", row["published"].text),
                ("ISBN", isbn), ("类型", row["type"].text), ("订购方式", row["order_type"].text),
                ("应领", row["count"].text), ("已领", row["received_count"].text),
            ])
            if !isbn.isEmpty {
                Button(copied == isbn ? "已复制 ISBN" : "复制 ISBN", systemImage: "doc.on.doc") {
                    #if os(iOS)
                    UIPasteboard.general.string = isbn
                    #else
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(isbn, forType: .string)
                    #endif
                    copied = isbn
                }.buttonStyle(.borderless)
            }
            if order.remaining != 0 {
                Button("添加领取待办", systemImage: "checklist") { item = OrderDraft(order: order) }.buttonStyle(.borderless)
            }
        } label: {
            VStack(alignment: .leading, spacing: 5) {
                Text(row["name"].text.or("未命名教材")).font(.headline)
                Text([row["publisher"].text, row["author"].text].joinedNonempty()).font(.footnote).foregroundStyle(
                    .secondary)
                Text(order.state).font(.callout.weight(.medium)).foregroundStyle(
                    (order.remaining ?? 0) > 0 ? Color.brand : .secondary)
            }.padding(.vertical, 5)
        }
    }
}

struct OtherExamsView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.scenePhase) private var phase
    @State private var visible = false
    @State private var numbers = false
    @State private var query = ""
    @State private var suggestion: ExamSuggestion?

    var body: some View {
        AcademicList(request: .otherExams) { data in
            Section {
                Toggle("显示准考证号和证书号", isOn: $numbers)
            }
            Section("考试安排") { entries(data["arrangements"].list, canAdd: true) }
            Section("报名记录") { entries(data["signups"].list) }
            Section("历史成绩 · \(data["scores"].list.count) 条") {
                Toggle("显示成绩", isOn: $visible)
                if visible { entries(data["scores"].list) }
            }
        }.navigationTitle("等级考试").compactTitle().privacySensitive()
            .searchable(text: $query, prompt: "考试名称、学期或考点")
            .onChange(of: phase) { _, value in if value != .active { numbers = false; visible = false } }
            .sheet(item: $suggestion) { item in
                NavigationStack {
                    ExamEditor(value: nil, suggestion: item.exam, confirmDuration: item.needsDuration)
                }.modalSize()
            }
    }

    private func entries(_ rows: [JSON], canAdd: Bool = false) -> some View {
        RecordRows(
            rows.filter { $0.contains(query, keys: ["semester", "subject", "place", "exam_time"]) },
            empty: query.trimmed.isEmpty ? "暂无记录" : "没有匹配的记录"
        ) { row in
            DisclosureGroup([row["semester"].text, row["subject"].text].joinedNonempty().or("考试记录")) {
                FieldList(pairs: [
                    ("时间", row["exam_time"].text), ("考点", row["place"].text), ("准考证号", masked(row["admission_no"])),
                    ("报名时间", row.pick("signup_time", "time")), ("费用", row["fee"].text), ("费用类型", row["fee_type"].text),
                    ("金额", row["amount"].text), ("状态", row["status"].text), ("成绩", visible ? row["score"].text : ""),
                    ("结果", visible ? row["passed"].text : ""), ("证书号", masked(row["certificate_no"])),
                    ("详情", numbers ? row["detail"].text : ""),
                ])
                if canAdd, let item = ExamSuggestion(row), item.exam.end > Date.now {
                    if model.notebook?.exams.contains(where: { $0.name == item.exam.name && $0.start == item.exam.start })
                        == true
                    {
                        Label("已在考试安排中", systemImage: "checkmark.circle").foregroundStyle(.secondary)
                    } else {
                        Button("加入考试安排", systemImage: "calendar.badge.plus") { suggestion = item }.buttonStyle(.borderless)
                    }
                }
            }.id([row["semester"].text, row["subject"].text])
        }
    }

    private func masked(_ value: JSON) -> String {
        value.text.isEmpty || numbers ? value.text : "••••"
    }
}

struct StudentInfoView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.scenePhase) private var phase
    @State private var show = false
    @State private var photo = false
    @State private var avatar: CGImage?
    @State private var message = ""

    private let basics = ["姓名", "学号", "年级", "学生类别", "学籍状态"]
    private let study = ["专业院系", "院系", "专业", "专业方向", "行政班", "学历层次", "培养层次", "学制", "校区"]

    var body: some View {
        AcademicList(request: .studentInfo) { data in
            let fields = data["fields"].fields
            Section {
                Toggle("显示姓名和学号", isOn: $show)
                if data["has_avatar"].yes {
                    Toggle("查看学籍照片", isOn: $photo)
                    if photo {
                        if let avatar {
                            Image(decorative: avatar, scale: 1).resizable().scaledToFit().frame(maxHeight: 190).frame(
                                maxWidth: .infinity)
                        } else if !message.isEmpty {
                            Text(message).foregroundStyle(.orange)
                            Button("重试") { Task { await load() } }
                        } else {
                            ProgressView("读取学籍照片…")
                        }
                    }
                }
            } footer: {
                Text("仅本次查看，不写入本机学业缓存。离开页面或切到后台后会再次隐藏。")
            }
            if fields.isEmpty { Text("本次没有取得学籍字段。").foregroundStyle(.secondary) }
            group("学籍", keys: basics, fields: fields)
            group("就读信息", keys: study, fields: fields)
        }.navigationTitle("学籍信息").compactTitle().privacySensitive()
            .task(id: photo) { if photo { await load() } else { avatar = nil; message = "" } }
            .onChange(of: phase) { _, value in if value != .active { hide() } }
            .onDisappear { hide() }
    }

    private func hide() { show = false; photo = false; avatar = nil }

    @ViewBuilder private func group(_ title: String, keys: [String], fields: [String: JSON]) -> some View {
        let pairs: [(String, String)] = keys.compactMap { key in
            guard let value = fields[key]?.text, !value.isEmpty else { return nil }
            return (key, !show && ["姓名", "学号"].contains(key) ? "••••" : value)
        }
        if !pairs.isEmpty { Section(title) { FieldList(pairs: pairs) } }
    }

    private func load() async {
        message = ""
        let id = model.notebook?.id
        do {
            let bytes: Data
            if let client = model.web {
                bytes = try await client.studentAvatar()
            } else if let client = model.school {
                bytes = try await client.studentAvatar()
            } else {
                throw CampusError.unavailable
            }
            guard !Task.isCancelled, photo, model.notebook?.id == id else { return }
            let options =
                [
                    kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceThumbnailMaxPixelSize: 600,
                    kCGImageSourceCreateThumbnailWithTransform: true,
                ] as CFDictionary
            guard let source = CGImageSourceCreateWithData(bytes as CFData, nil),
                let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options)
            else { throw CampusError.invalid("学籍照片格式异常。") }
            avatar = image
            model.connections.add(.avatar, .success)
        } catch {
            guard !Task.isCancelled, photo, model.notebook?.id == id else { return }
            model.connections.add(.avatar, .failure(error))
            message = error.localizedDescription
        }
    }
}
