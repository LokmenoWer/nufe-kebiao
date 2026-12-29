import SwiftUI

struct TaskEditor: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    var value: Assignment?
    var linkedCourse: TaskCourse?
    var suggestedDay: Date?
    var suggestedTitle = ""
    var suggestedNote = ""
    var suggestedDue: Date?
    var suggestedTiming: TaskDateMode?
    var onSaved: ((Assignment) -> Void)?
    @FocusState private var editingTitle: Bool
    @State private var loaded = false
    @State private var base: Assignment?
    @State private var title = ""
    @State private var note = ""
    @State private var due = Date.now
    @State private var timing: TaskDateMode = .timed
    @State private var priority: TaskPriority = .none
    @State private var course: TaskCourse?
    @State private var reminder = false
    @State private var done = false
    @State private var deleting = false
    @State private var problem = ""
    @State private var saving = false
    @State private var conflict = false

    private var courses: [TaskCourse] {
        guard let book = model.notebook else { return [] }
        var seen = Set<String>()
        var values = book.books.values.flatMap { entry in
            (entry.term.courses + entry.additions).map { TaskCourse($0, term: entry.term.id) }
        }.filter { seen.insert($0.id).inserted }
        if let course {
            values.removeAll { $0.id == course.id }
            values.append(course)
        }
        return values.sorted {
            if ($0.term == book.selectedID) != ($1.term == book.selectedID) { return $0.term == book.selectedID }
            return ($0.name, $0.id) < ($1.name, $1.id)
        }
    }
    private func courseLabel(_ item: TaskCourse) -> String {
        guard let book = model.notebook, item.term != book.selectedID else { return item.name }
        return [item.name, book.books[item.term]?.term.name ?? "原学期"].joinedNonempty()
    }
    private var special: Bool {
        guard let base else { return false }
        return model.notebook?.taskList?.state(of: base) == .special
    }
    private var systemAlarm: Bool {
        !special && model.notebook?.taskList?.list.enabled == true && model.planner.problems[.reminders] == nil
            && SystemArea.reminders.authorized && model.allowsSystemWrites
    }

    private var invalidAlarm: Bool {
        guard timing == .timed, reminder, !done, due <= .now else { return false }
        // 允许修改已逾期待办的备注和标题，不重新投递过去的闹钟。
        return base?.alarm != due
    }

    var body: some View {
        Form {
            Section {
                TextField("事项名称", text: $title)
                    .focused($editingTitle).submitLabel(.done)
                    .onSubmit { editingTitle = false }
                    .accessibilityIdentifier("task.title")
                TextField("备注", text: $note, axis: .vertical).lineLimit(2...6)
                    .accessibilityIdentifier("task.note")
                Toggle("已完成", isOn: $done).accessibilityIdentifier("task.done")
            }
            Section {
                Picker("日期类型", selection: $timing) {
                    ForEach(TaskDateMode.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                }.pickerStyle(.segmented)
                if timing != .undated {
                    DatePicker(
                        "截止时间", selection: $due, displayedComponents: timing == .allDay ? [.date] : [.date, .hourAndMinute])
                    HStack(spacing: 12) {
                        ForEach(0...2, id: \.self) { offset in
                            let day = Campus.adding(offset, to: .now)
                            Button(Campus.relative(day)) { due = Campus.at(Campus.minute(due), on: day) }
                                .buttonStyle(.bordered).controlSize(.small)
                        }
                    }
                }
                if timing == .timed {
                    Toggle("到时提醒", isOn: $reminder).disabled(done).accessibilityIdentifier("task.alarm")
                    if invalidAlarm { NoteBox(message: "请选择未来的提醒时间。", color: .orange) }
                }
            } header: {
                Text("截止与提醒")
            } footer: {
                if timing == .timed && reminder {
                    if !model.allowsSystemWrites {
                        Text("隔离预览只保存提醒选项，不会安排系统通知。")
                    } else if done {
                        Text("已完成的待办不再安排提醒。")
                    } else if let base, let book = model.notebook, base.alarm == due,
                        book.confirmedTaskAlarms(at: .now).contains(where: { $0.id == base.id })
                    {
                        Text("最近一次同步时已核对系统闹钟，南财课表不再重复发送。")
                    } else {
                        Text(systemAlarm ? "由系统“提醒事项”发送到时提醒。通知预览请在系统设置中管理。" : "由南财课表发送到时通知。")
                    }
                } else if timing == .undated {
                    Text("无日期待办保留在待办列表中，不占用日课表。")
                }
            }
            Section {
                Picker("优先级", selection: $priority) {
                    ForEach(TaskPriority.allCases, id: \.self) { Text($0.label).tag($0) }
                }
                if !courses.isEmpty {
                    Picker("关联课程", selection: $course) {
                        Text("不关联").tag(nil as TaskCourse?)
                        ForEach(courses) { item in Text(courseLabel(item)).tag(Optional(item)) }
                    }.accessibilityIdentifier("task.course")
                    if let course, let next = model.notebook?.nextMeeting(for: course, at: .now) {
                        let date = [Campus.short(next.day), next.course.clock.or(next.course.units)].joinedNonempty(" ")
                        Button("截止到下次上课 · " + date, systemImage: "calendar.badge.clock") {
                            if let start = next.start {
                                due = start
                                timing = .timed
                            } else {
                                due = next.day
                                timing = .allDay
                            }
                        }.disabled((next.start ?? next.day) <= .now)
                    }
                }
            } footer: {
                if special {
                    Text("系统中是重复或特殊事项，编辑只保存在本机。请在系统“提醒事项”中管理原事项。").foregroundStyle(.orange)
                } else if model.notebook?.taskList?.list.enabled == false {
                    Text("同步已暂停。本机改动将在恢复同步后合并，系统里原有的闹钟仍可能响起。")
                } else if systemAlarm, let name = model.notebook?.taskList?.list.title {
                    Text("保存后同步到「\(name)」。关联课程只保存在课表中。")
                } else if let message = model.planner.problems[.reminders]?.message {
                    Text("当前保存在本机。\(message)").foregroundStyle(.orange)
                }
            }
            if !problem.isEmpty { NoteBox(message: problem, color: .orange) }
            if value != nil { Button("删除待办", role: .destructive) { deleting = true } }
        }
        .formStyle(.grouped).disabled(saving)
        .navigationTitle(value == nil ? "添加待办" : "编辑待办").compactTitle()
        .toolbar {
            ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() }.disabled(saving) }
            ToolbarItem(placement: .confirmationAction) {
                Button("保存") { Task { await save() } }
                    .disabled(title.trimmed.isEmpty || invalidAlarm || saving)
            }
        }
        .onAppear {
            guard !loaded else { return }
            loaded = true
            load(value)
        }
        .confirmationDialog("删除这条待办？", isPresented: $deleting, titleVisibility: .visible) {
            Button("删除", role: .destructive) {
                guard let base, latest == base else { conflict = true; return }
                if model.change({ $0.removeTask(base.id) }) { dismiss() }
            }
        } message: {
            Text(deletionHint(model.notebook, item: base))
        }
        .confirmationDialog("编辑期间这条待办已经变动", isPresented: $conflict, titleVisibility: .visible) {
            if let latest { Button("载入最新内容") { load(latest) } }
            Button("将我的编辑另存为新待办") { Task { await save(asNew: true) } }
            Button("取消", role: .cancel) {}
        }
    }

    private var latest: Assignment? { model.notebook?.assignments.first { $0.id == base?.id } }

    private func load(_ item: Assignment?) {
        base = item
        title = item?.title ?? suggestedTitle
        note = item?.note ?? suggestedNote
        done = item?.done ?? false
        priority = item?.priority ?? .none
        course = item?.course ?? linkedCourse
        timing = item?.timing ?? suggestedTiming ?? .timed
        reminder = item?.remind ?? false
        due =
            item?.due ?? suggestedDue
            ?? max(Campus.at(1260, on: suggestedDay ?? model.selectedDay), Campus.at(Campus.minute(.now) + 60, on: .now))
    }

    private func save(asNew: Bool = false) async {
        guard !saving, !title.trimmed.isEmpty, !invalidAlarm, let owner = model.notebook?.id else { return }
        saving = true
        defer { saving = false }
        let shouldRing = reminder && timing == .timed
        if model.allowsSystemWrites && shouldRing && !done && !systemAlarm && (asNew || base?.alarm != due) {
            do { try await model.reminders.request() } catch { problem = error.localizedDescription; return }
        }
        guard model.notebook?.id == owner else { return }
        guard asNew || latest == base else { conflict = true; return }
        let task = Assignment(
            id: asNew ? UUID() : base?.id ?? UUID(), title: title.trimmed,
            due: timing == .timed ? Campus.at(Campus.minute(due), on: due) : Campus.day(due),
            note: note.trimmed, done: done, remind: shouldRing, dateMode: timing == .timed ? nil : timing,
            priorityValue: priority == .none ? nil : priority, course: course)
        if model.change({ book in
            if let index = book.assignments.firstIndex(where: { $0.id == task.id }) {
                book.assignments[index] = task
            } else {
                book.assignments.append(task)
            }
        }) {
            onSaved?(task); dismiss()
        }
    }
}
