import SwiftUI

struct LessonSearch: View {
    let semester: Semester
    @State private var text = ""
    @State private var available = false
    @State private var avoid = false
    @Environment(AppModel.self) var model

    var body: some View {
        Form {
            Section {
                TextField("课程名称", text: $text).autocorrectionDisabled().accessibilityIdentifier("lessons.keyword")
                Toggle("只看有余量的课", isOn: $available)
                Toggle("只看与课表不冲突的课", isOn: $avoid)
            } header: {
                Text(semester.name)
            } footer: {
                Text(
                    model.web != nil
                        ? "冲突判断使用服务端课表，不含本机手动加课。请核对学校的实际选课规则。"
                        : "根据教务排课文字、本机课表节次和周次判断冲突。时间未定的课程可能无法识别。")
            }
            NavigationLink {
                AcademicList(request: .lessons(semester.id, text.trimmed, available, avoid)) { data in
                    let rows = data["lessons"].list
                    if data["truncated"].yes {
                        NoteBox(message: "已达到单次查询上限，请缩小搜索范围。", symbol: "info.circle")
                    }
                    Section("共 \(rows.count) 个教学班") {
                        RecordRows(rows, empty: "没有符合条件的课程") { row in LessonRecord(row: row) }
                    }
                }.navigationTitle(text.trimmed.or("开课列表")).compactTitle()
            } label: {
                Label("查询开课", systemImage: "magnifyingglass").foregroundStyle(Color.brand)
            }.disabled(text.trimmed.count > 80)
            if text.trimmed.count > 80 { Text("关键词请控制在 80 个字符以内。").foregroundStyle(.orange) }
        }.formStyle(.grouped).navigationTitle("全校开课").compactTitle()
    }
}

struct LessonRecord: View {
    let row: JSON
    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            HStack {
                Text(row.pick("course_name", "name").or("未命名课程")).font(.headline)
                Spacer()
                if let count = row["remaining"].int {
                    Text(count > 0 ? "余 \(count) 人" : "已满")
                        .font(.caption.weight(.semibold)).foregroundStyle(count > 0 ? Color.green : .secondary)
                }
            }
            Text(
                [
                    row["code"].text, row["teachers"].strings.joinedNonempty("、"),
                    row["credits"].text.isEmpty ? "" : row["credits"].text + " 学分",
                ].joinedNonempty()
            )
            .font(.subheadline).foregroundStyle(.secondary)
            Text(row["schedule"].text.or("上课时间待定")).font(.subheadline)
            let notes = [
                row["department"].text, row["exam_mode"].text, row["course_property"].text,
                row["limit_count"].int.map { "已选 \(row["selected_count"].text.or("—"))/\($0)" } ?? "",
            ].joinedNonempty()
            if !notes.isEmpty { Text(notes).font(.footnote).foregroundStyle(.secondary) }
            if row["has_conflict"].yes {
                Label(
                    ["存在冲突", row["conflicts"].strings.joinedNonempty("、")].joinedNonempty(),
                    systemImage: "exclamationmark.triangle"
                ).font(.footnote).foregroundStyle(.orange)
            }
        }.textSelection(.enabled).padding(.vertical, 6)
    }
}

struct ClassesView: View {
    @Environment(AppModel.self) private var model
    let semester: Semester
    @State private var grade = ""
    @State private var query = ""

    var body: some View {
        let year = Campus.calendar.component(.year, from: .now)
        let favorites = model.notebook?.favorites ?? [:]
        AcademicList(request: .classes(grade)) { data in
            let rows = data["adminclasses"].list.filter { $0.contains(query, keys: ["name", "code", "grade"]) }
            let saved = favorites.keys.sorted { (favorites[$0] ?? "") < (favorites[$1] ?? "") }.filter { id in
                query.trimmed.isEmpty || favorites[id]?.localizedCaseInsensitiveContains(query.trimmed) == true
            }
            Section(semester.name) {
                Picker("入学年级", selection: $grade) {
                    Text("全部年级").tag("")
                    ForEach((0...6), id: \.self) { delta in
                        let value = String(year - delta)
                        Text(value + " 级").tag(value)
                    }
                }
            }
            if !saved.isEmpty {
                Section("已收藏") {
                    ForEach(saved, id: \.self) { id in
                        link(id, favorites[id] ?? "", subtitle: "", saved: true)
                    }
                }
            }
            Section("行政班 · \(rows.count)") {
                RecordRows(rows, empty: "暂无相关班级") { row in
                    if let id = row["id"].int {
                        let subtitle = [
                            row["grade"].text, row["code"].text,
                            row["student_count"].int.map { "\($0) 人" } ?? "",
                        ].joinedNonempty()
                        link(id, row["name"].text, subtitle: subtitle, saved: favorites[id] != nil)
                    }
                }
            }
        }.navigationTitle("班级课表").compactTitle().searchable(text: $query, prompt: "班级、年级或代码")
    }

    private func link(_ id: Int, _ name: String, subtitle: String, saved: Bool) -> some View {
        HStack {
            Button {
                model.change({ $0.favorites[id] = saved ? nil : name }, schedule: false)
            } label: {
                Image(systemName: saved ? "star.fill" : "star").foregroundStyle(saved ? Color.orange : .secondary)
                    .frame(width: 30, height: 38).contentShape(Rectangle())
            }.buttonStyle(.plain).accessibilityLabel(saved ? "取消收藏\(name)" : "收藏\(name)")
            NavigationLink {
                ReferenceTable(request: .classTable(semester.id, id), name: name)
            } label: {
                VStack(alignment: .leading, spacing: 5) {
                    Text(name).font(.body.weight(.medium))
                    if !subtitle.isEmpty { Text(subtitle).font(.footnote).foregroundStyle(.secondary) }
                }.padding(.vertical, 5)
            }
        }
    }
}
