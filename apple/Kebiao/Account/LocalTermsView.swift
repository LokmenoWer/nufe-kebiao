import SwiftUI

struct LocalTermsView: View {
    @Environment(AppModel.self) private var model
    @State private var editing: Semester?
    @State private var adding = false
    @State private var importing = false
    @State private var deleting: Semester?

    var body: some View {
        List {
            if let book = model.notebook, book.localTerms {
                Section {
                    ForEach(book.availableSemesters) { sem in
                        if let entry = book.books[sem.id] {
                            termCard(entry, book: book)
                        }
                    }
                } footer: {
                    Text("常用学期供提醒、系统日历、小组件和快捷指令使用。切换查看的学期不会更改常用学期。")
                }
                Button("新建学期", systemImage: "calendar.badge.plus") { adding = true }
                    .accessibilityIdentifier("term.add")
                Button("从文件导入学期", systemImage: "doc.badge.plus") { importing = true }.accessibilityIdentifier("term.import")
            }
        }
        .navigationTitle("本机学期").compactTitle()
        .sheet(item: $editing) { term in
            NavigationStack { LocalTermEditor(entry: model.notebook?.books[term.id]) }.modalSize(height: 520)
        }
        .sheet(isPresented: $importing) {
            NavigationStack {
                LocalSetup(route: .file, addingTerm: true)
                    .navigationTitle("导入学期").compactTitle()
                    .toolbar { CloseSheet(title: "取消") }
            }.modalSize()
        }
        .sheet(isPresented: $adding) { NavigationStack { LocalTermEditor(entry: nil) }.modalSize(height: 520) }
        .confirmationDialog(
            "删除「\(deleting?.name ?? "")」及其中的课程、颜色和备注？",
            isPresented: Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } }),
            titleVisibility: .visible, presenting: deleting
        ) { sem in
            Button("删除学期", role: .destructive) {
                let previous = model.notebook?.selectedID
                if model.change({ $0.removeTerm(sem.id) }), sem.id == previous, let book = model.notebook {
                    model.selectedDay = book.current.term.closestDay(to: .now)
                }
            }
            Button("取消", role: .cancel) {}
        } message: { _ in
            Text("待办与考试仍会保留。建议先在「我的」中导出加密备份。")
        }
    }

    private func termCard(_ entry: TermBook, book: Notebook) -> some View {
        let term = entry.term
        let selected = term.id == book.selectedID
        let primary = term.id == book.primaryID
        return VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text(term.name).font(.headline)
                if primary { Label("常用", systemImage: "star.fill").font(.caption).foregroundStyle(.orange) }
                Spacer()
                Menu {
                    if term.range == nil { Button("编辑校历", systemImage: "pencil") { editing = term.semester } }
                    if !primary {
                        Button("设为常用学期", systemImage: "star") { model.change { $0.primaryID = term.id } }
                        Button("删除学期", systemImage: "trash", role: .destructive) { deleting = term.semester }
                    }
                } label: {
                    Image(systemName: "ellipsis.circle").font(.title3).frame(minWidth: 30, minHeight: 32)
                }
                .menuStyle(.borderlessButton).accessibilityLabel("管理" + term.name)
            }
            Text(Campus.ymd(entry.termBounds.lowerBound) + " 至 " + Campus.ymd(entry.termBounds.upperBound))
                .font(.subheadline).foregroundStyle(.secondary)
            HStack {
                Text("\(term.weeks) 周 · \(entry.agenda.names.count) 门课").font(.footnote).foregroundStyle(.secondary)
                Spacer()
                if selected {
                    Label("正在查看", systemImage: "checkmark").font(.caption).foregroundStyle(Color.brand)
                } else {
                    Button("查看此学期") { model.selectCached(term.id) }.buttonStyle(.borderless)
                }
            }
        }.padding(.vertical, 6)
    }
}

private struct LocalTermEditor: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    let entry: TermBook?
    @State private var name = ""
    @State private var monday = Campus.monday(.now)
    @State private var weeks = 18
    @State private var primary = true
    @State private var issue = ""
    @State private var confirm = false

    var body: some View {
        Form {
            Section {
                TextField("学期名称", text: $name).autocorrectionDisabled().accessibilityIdentifier("term.name")
                DatePicker(
                    "第 1 周周一", selection: Binding(get: { monday }, set: { monday = Campus.monday($0) }),
                    displayedComponents: .date)
                Stepper("共 \(weeks) 周", value: $weeks, in: 1...60)
                LabeledContent("学期结束", value: Campus.ymd(Campus.adding(weeks * 7 - 1, to: monday)))
                if entry?.term.id != model.notebook?.primaryID { Toggle("设为常用学期", isOn: $primary) }
            } footer: {
                Text("选择开学所在周的任意一天即可。修改开学周后，课程按教学周整体移动，考试和待办日期保持不变。")
            }
            if !issue.isEmpty { NoteBox(message: issue, color: .orange) }
        }.formStyle(.grouped)
            .navigationTitle(entry == nil ? "新建学期" : "编辑校历").compactTitle()
            .onAppear {
                if let entry {
                    name = entry.term.name
                    monday = entry.term.firstMonday
                    weeks = entry.term.weeks
                    primary = model.notebook?.primaryID == entry.term.id
                }
            }
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("保存") {
                        if let entry, monday != entry.term.firstMonday, !entry.agenda.meetings.isEmpty {
                            confirm = true
                        } else {
                            commit()
                        }
                    }.disabled(!(1...80).contains(name.trimmed.count)).accessibilityIdentifier("term.save")
                }
            }
            .confirmationDialog("移动本学期的所有课程日期和对应提醒？", isPresented: $confirm, titleVisibility: .visible) {
                Button("确认修改") { commit() }
            }
    }

    private func commit() {
        guard var book = model.notebook else { return }
        do {
            try book.saveTerm(id: entry?.term.id, name: name, monday: monday, length: weeks, primary: primary)
            if model.change({ $0 = book }) {
                model.selectedDay = book.current.term.closestDay(to: .now)
                dismiss()
            }
        } catch { issue = error.localizedDescription }
    }
}
