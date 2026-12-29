import SwiftUI

struct TasksView: View {
    let book: Notebook
    @State private var editing: Assignment?
    @State private var creating = false
    @State private var showDone = false

    var body: some View {
        let list = book.assignments.filter { $0.done == showDone }.sorted { $0.due < $1.due }
        let days = Dictionary(grouping: list, by: { Campus.day($0.due) })
        List {
            Picker("显示", selection: $showDone) {
                Text("待完成").tag(false)
                Text("已完成").tag(true)
            }.pickerStyle(.segmented)
            if list.isEmpty {
                ContentUnavailableView(showDone ? "暂无已完成的待办" : "暂时没有待办", systemImage: "checklist")
                    .listRowBackground(Color.clear)
            }
            ForEach(days.keys.sorted(), id: \.self) { day in
                Section([Campus.short(day), Campus.weekdayText(day)].joinedNonempty()) {
                    ForEach(days[day] ?? []) { task in
                        VStack(alignment: .leading, spacing: 5) {
                            TaskRow(task: task) { editing = task }
                            if !task.note.isEmpty {
                                Text(task.note).font(.footnote).padding(.leading, 30).foregroundStyle(.secondary)
                            }
                        }
                    }
                }
            }
            Button("新建待办", systemImage: "plus") { creating = true }
        }
        .navigationTitle("待办事项").compactTitle()
        .sheet(isPresented: $creating) { NavigationStack { TaskEditor(value: nil) }.modalSize() }
        .sheet(item: $editing) { task in NavigationStack { TaskEditor(value: task) }.modalSize() }
    }
}

struct TaskEditor: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    var value: Assignment?
    var suggestion = ""
    @FocusState private var editingTitle: Bool
    @State private var title = ""
    @State private var note = ""
    @State private var due = Date.now
    @State private var reminder = false
    @State private var done = false
    @State private var deleting = false
    @State private var problem = ""
    @State private var saving = false

    var body: some View {
        Form {
            Section {
                TextField("事项名称", text: $title)
                    .focused($editingTitle).submitLabel(.done)
                    .onSubmit { editingTitle = false }
                    .accessibilityIdentifier("task.title")
                TextField("备注", text: $note, axis: .vertical).lineLimit(3...6)
                DatePicker("截止时间", selection: $due)
                Toggle("已完成", isOn: $done)
                Toggle("到时提醒", isOn: $reminder).disabled(done)
                if reminder && !done && due <= .now { NoteBox(message: "请选择未来的提醒时间。", color: .orange) }
            }
            if !problem.isEmpty { NoteBox(message: problem, color: .orange) }
            if value != nil { Button("删除待办", role: .destructive) { deleting = true } }
        }
        .formStyle(.grouped)
        .navigationTitle(value == nil ? "添加待办" : "编辑待办").compactTitle()
        .toolbar {
            ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() } }
            ToolbarItem(placement: .confirmationAction) {
                Button("保存") { Task { await save() } }
                    .disabled(title.trimmed.isEmpty || (reminder && !done && due <= .now) || saving)
            }
        }
        .onAppear {
            title = value?.title ?? suggestion
            note = value?.note ?? ""
            done = value?.done ?? false
            reminder = value?.remind ?? false
            due = value?.due ?? max(Campus.at(1260, on: model.selectedDay), Campus.at(Campus.minute(.now) + 60, on: .now))
        }
        .confirmationDialog("删除这条待办？", isPresented: $deleting, titleVisibility: .visible) {
            Button("删除", role: .destructive) {
                if model.change({ $0.assignments.removeAll { $0.id == value?.id } }) { dismiss() }
            }
        }
    }

    private func save() async {
        saving = true
        defer { saving = false }
        if reminder && !done {
            do { try await model.reminders.request() } catch { problem = error.localizedDescription; return }
        }
        let task = Assignment(
            id: value?.id ?? UUID(), title: title.trimmed, due: due, note: note.trimmed, done: done, remind: reminder)
        if model.change({ book in
            book.assignments.removeAll { $0.id == task.id }
            book.assignments.append(task)
        }) {
            dismiss()
        }
    }
}

struct ExamsView: View {
    @Environment(AppModel.self) private var model
    let book: Notebook
    @State private var all = false
    @State private var editing: Exam?
    @State private var creating = false
    @State private var loading = false
    @State private var issue = ""
    @State private var notifications = false

    var body: some View {
        TimelineView(.everyMinute) { context in
            examList(at: context.date)
        }
        .navigationTitle("考试安排").compactTitle()
        .task { await load(false) }
        .sheet(isPresented: $creating) { NavigationStack { ExamEditor(value: nil) }.modalSize() }
        .sheet(item: $editing) { exam in NavigationStack { ExamEditor(value: exam) }.modalSize() }
        .sheet(isPresented: $notifications) {
            NavigationStack { ReminderSettings().toolbar { CloseSheet() } }.modalSize()
        }
    }

    private func examList(at now: Date) -> some View {
        let rows = all ? book.exams.sorted { $0.start < $1.start } : book.exams.pending(at: now)
        let unstamped =
            model.cached(.exams)?.value["exams"].list.filter { Exam.parse($0) == nil && (all || !$0["finished"].yes) } ?? []
        return List {
            Section {
                Picker("范围", selection: $all) {
                    Text("未结束").tag(false)
                    Text("全部考试").tag(true)
                }.pickerStyle(.segmented)
                if loading { ProgressView("查询考试…") }
                if !issue.isEmpty { NoteBox(message: issue, color: .orange) }
                if book.kind == .feed { NoteBox(message: "订阅仅包含下一场考试，可手动补充其他场次。") }
            }
            if rows.isEmpty && unstamped.isEmpty && !loading {
                ContentUnavailableView(all ? "暂无考试记录" : "近期没有考试", systemImage: "pencil.and.list.clipboard")
                    .listRowBackground(Color.clear)
            }
            ForEach(rows) { exam in
                Section {
                    VStack(alignment: .leading, spacing: 10) {
                        HStack(alignment: .firstTextBaseline) {
                            Text(exam.name).font(.headline)
                            Spacer()
                            let remaining = Campus.distance(now, exam.start)
                            let phase = exam.phase(at: now)
                            Text(
                                phase == .finished
                                    ? "已结束" : phase == .active ? "考试中" : remaining <= 0 ? "今天" : "还有 \(remaining) 天"
                            )
                            .font(.callout.weight(.medium)).foregroundStyle(phase == .finished ? Color.secondary : .orange)
                        }
                        Label(
                            [Campus.ymd(exam.start), Campus.weekdayText(exam.start), Campus.interval(exam.start, exam.end)]
                                .joinedNonempty(" "),
                            systemImage: "clock")
                        if !exam.detail.isEmpty {
                            Label(exam.detail, systemImage: "mappin.and.ellipse").textSelection(.enabled)
                        }
                        HStack {
                            Text(exam.kind).foregroundStyle(.secondary)
                            Spacer()
                            if exam.custom { Button("编辑") { editing = exam }.buttonStyle(.borderless) }
                        }
                    }.padding(.vertical, 6)
                }
            }
            if !unstamped.isEmpty {
                Section("时间待确认") {
                    ForEach(Array(unstamped.enumerated()), id: \.offset) { _, row in
                        LabeledContent(row["course"].text, value: [row["time"].text, row["room"].text].joinedNonempty())
                    }
                }
            }
            Section {
                Button("添加考试", systemImage: "plus") { creating = true }
                Button("设置考前提醒", systemImage: "bell") { notifications = true }
                if book.supports(.exams) {
                    Button("刷新考试", systemImage: "arrow.clockwise") { Task { await load(true) } }.disabled(loading)
                }
            }
        }.refreshable { await load(true) }
    }

    private func load(_ force: Bool) async {
        guard book.supports(.exams), !loading else { return }
        loading = true
        issue = ""
        defer { loading = false }
        do { _ = try await model.academic(.exams, force: force) } catch {
            if !Task.isCancelled { issue = error.localizedDescription }
        }
    }
}

struct ExamEditor: View {
    @Environment(AppModel.self) var model
    @Environment(\.dismiss) var dismiss
    var value: Exam?
    @State private var name = ""
    @State private var room = ""
    @State private var seat = ""
    @State private var start = Date.now
    @State private var duration = 120
    @State private var deleting = false
    private var examStart: Date { Campus.at(Campus.minute(start), on: start) }
    private let minutes = 5...480
    private var examEnd: Date { examStart.addingTimeInterval(Double(duration * 60)) }
    private var endSelection: Binding<Date> {
        Binding(get: { examEnd }) { date in
            let length = Int(date.timeIntervalSince(examStart) / 60)
            duration = min(minutes.upperBound, max(minutes.lowerBound, length))
        }
    }

    var body: some View {
        let earliest = examStart.addingTimeInterval(Double(minutes.lowerBound * 60))
        let latest = examStart.addingTimeInterval(Double(minutes.upperBound * 60))
        Form {
            Section {
                TextField("考试科目", text: $name)
                TextField("考场", text: $room)
                TextField("座位号", text: $seat)
                DatePicker("开考时间", selection: $start)
                Stepper("时长 \(duration) 分钟", value: $duration, in: minutes, step: 5)
                DatePicker(
                    "结束时间", selection: endSelection, in: earliest...latest,
                    displayedComponents: Campus.day(latest) == Campus.day(examStart)
                        ? .hourAndMinute : [.date, .hourAndMinute])
            } header: {
                Text("考试")
            } footer: {
                TimelineView(.everyMinute) { tick in
                    if examEnd <= tick.date {
                        Text("这场考试已结束，保存后只在「全部考试」中显示。")
                    } else {
                        Text("结束后自动移出课表和小组件，记录保留在「全部考试」。")
                    }
                }
            }
            if value != nil { Button("删除考试", role: .destructive) { deleting = true } }
        }
        .formStyle(.grouped)
        .navigationTitle(value == nil ? "添加考试" : "编辑考试").compactTitle()
        .toolbar {
            ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() } }
            ToolbarItem(placement: .confirmationAction) {
                Button("保存") {
                    let exam = Exam(
                        id: value?.id ?? UUID().uuidString, name: name.trimmed, start: examStart,
                        end: examEnd,
                        room: room.trimmed, seat: seat.trimmed, custom: true)
                    if model.change({ book in
                        book.exams.removeAll { $0.id == exam.id && $0.custom }
                        book.exams.append(exam)
                        book.exams.sort { $0.start < $1.start }
                    }) {
                        dismiss()
                    }
                }.disabled(name.trimmed.isEmpty)
            }
        }
        .onAppear {
            name = value?.name ?? ""
            room = value?.room ?? ""
            seat = value?.seat ?? ""
            start = value?.start ?? Campus.at(540, on: max(model.selectedDay, Campus.adding(1, to: .now)))
            if let value { duration = Int(value.end.timeIntervalSince(value.start) / 60) }
        }
        .confirmationDialog("删除这场考试？", isPresented: $deleting, titleVisibility: .visible) {
            Button("删除", role: .destructive) {
                if model.change({ $0.exams.removeAll { $0.custom && $0.id == value?.id } }) { dismiss() }
            }
        }
    }
}
