import SwiftUI

struct NoticesView: View {
    @State private var query = ""
    @State private var unread = false

    var body: some View {
        AcademicList(request: .notices) { data in
            let notices = data["notices"].list
            let items = notices.filter { (!unread || !$0["read"].yes) && $0.contains(query, keys: ["title", "content"]) }
            Toggle("只看未读（\(notices.filter { !$0["read"].yes }.count)）", isOn: $unread)
            Section {
                RecordRows(items, empty: unread ? "没有匹配的未读通知" : "暂无相关通知") { row in
                    NavigationLink {
                        NoticeReader(row: row)
                    } label: {
                        HStack(alignment: .firstTextBaseline, spacing: 8) {
                            Circle().fill(row["read"].yes ? Color.clear : Color.brand).frame(width: 8, height: 8)
                            VStack(alignment: .leading, spacing: 6) {
                                Text(row["title"].text.or("系统通知")).font(.headline)
                                Text(row["content"].text).font(.subheadline).lineLimit(2)
                                Text(row["send_time"].text).font(.caption).foregroundStyle(.secondary)
                            }
                        }.padding(.vertical, 6)
                    }
                }
            }
        }
        .navigationTitle("教务通知").compactTitle().searchable(text: $query, prompt: "标题或正文")
    }
}

private struct NoticeReader: View {
    @Environment(AppModel.self) var model
    let row: JSON
    @State private var sent = false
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
                if row["force_confirm"].yes {
                    NoteBox(message: "这条通知需要确认，请到教务系统完成。", symbol: "exclamationmark.circle", color: .orange)
                } else if row["read"].yes || sent {
                    Label("已读", systemImage: "checkmark.circle").foregroundStyle(.secondary)
                } else if model.web != nil, row["kind"].text == "notice", let id = row["id"].int {
                    Button("在教务系统标为已读", systemImage: "checkmark.circle") {
                        Task { await mark(id) }
                    }.disabled(sending)
                }
                if !error.isEmpty { Text(error).foregroundStyle(.orange) }
            }.frame(maxWidth: 700, alignment: .leading).padding(22)
        }.navigationTitle("通知详情").compactTitle()
    }

    private func mark(_ id: Int) async {
        guard let web = model.web else { return }
        sending = true
        defer { sending = false }
        do {
            let result = try await web.call("/api/notices/\(id)/read", body: [:])
            guard web === model.web else { return }
            guard result["ok"].yes else { throw CampusError.invalid("未能确认已读状态，请刷新列表。") }
            sent = true
            error = ""
            model.change(
                { book in
                    guard var cache = book.cache["notices"] else { return }
                    var data = cache.value.fields
                    let rows = cache.value["notices"].list.map { item -> JSON in
                        guard item["kind"].text == "notice", item["id"].int == id else { return item }
                        var values = item.fields
                        values["read"] = true
                        return .object(values)
                    }
                    data["unread"] = .int(rows.filter { !$0["read"].yes }.count)
                    data["notices"] = .array(rows)
                    cache.value = .object(data)
                    book.cache["notices"] = cache
                }, schedule: false)
        } catch { self.error = error.localizedDescription }
    }
}

struct TextbooksView: View {
    let semester: Semester
    @State private var query = ""
    var body: some View {
        AcademicList(request: .textbooks(semester.id)) { data in
            Section(semester.name) {
                RecordRows(
                    data["textbooks"].list.filter { $0.contains(query, keys: ["name", "author", "isbn", "publisher"]) },
                    empty: "没有相关教材"
                ) { row in
                    DisclosureGroup {
                        FieldList(pairs: [
                            ("作者", row["author"].text), ("出版社", row["publisher"].text),
                            ("版本", row["edition"].text), ("出版日期", row["published"].text),
                            ("ISBN", row["isbn"].text), ("类型", row["type"].text), ("订购方式", row["order_type"].text),
                            ("应领", row["count"].text), ("已领", row["received_count"].text),
                        ])
                    } label: {
                        VStack(alignment: .leading, spacing: 5) {
                            Text(row["name"].text.or("未命名教材")).font(.headline)
                            Text([row["publisher"].text, row["author"].text].joinedNonempty())
                                .font(.footnote).foregroundStyle(.secondary)
                        }.padding(.vertical, 5)
                    }
                }
            }
        }.navigationTitle("我的教材").compactTitle().searchable(text: $query, prompt: "教材、作者或 ISBN")
    }
}

struct OtherExamsView: View {
    @State private var visible = false
    var body: some View {
        AcademicList(request: .otherExams) { data in
            Section("考试安排") { entries(data["arrangements"].list) }
            Section("报名记录") { entries(data["signups"].list) }
            Section("历史成绩") {
                Toggle("显示成绩", isOn: $visible)
                if visible { entries(data["scores"].list) }
            }
        }.navigationTitle("等级考试").compactTitle().privacySensitive()
    }

    private func entries(_ rows: [JSON]) -> some View {
        RecordRows(rows) { row in
            DisclosureGroup([row["semester"].text, row["subject"].text].joinedNonempty()) {
                FieldList(pairs: [
                    ("时间", row["exam_time"].text), ("考点", row["place"].text), ("准考证号", row["admission_no"].text),
                    ("报名时间", row.pick("signup_time", "time")), ("金额", row.pick("amount", "fee")),
                    ("状态", row["status"].text), ("成绩", row["score"].text),
                    ("结果", row["passed"].text), ("证书号", row["certificate_no"].text), ("详情", row["detail"].text),
                ])
            }
        }
    }
}

struct StudentInfoView: View {
    var body: some View {
        AcademicList(request: .studentInfo) { data in
            let fields = data["fields"].fields
            Section {
                if fields.isEmpty { Text("本次没有取得学籍字段。").foregroundStyle(.secondary) }
                FieldList(pairs: fields.keys.sorted().map { ($0, fields[$0]?.text ?? "") })
            } footer: {
                Text("学籍详情仅供本次查看，不保存到学业缓存。")
            }
        }.navigationTitle("学籍信息").compactTitle().privacySensitive()
    }
}
