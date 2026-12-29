import SwiftUI

struct CourseDetail: View {
    @Environment(AppModel.self) var model
    @Environment(\.dismiss) private var dismiss
    let meeting: Meeting
    let agenda: Agenda
    var nested = false
    @State private var note = ""
    @State private var beganEditing = false
    @State private var original = ""
    @State private var editing = false
    @State private var choosingColor = false
    @State private var addingTask = false
    @State private var editingTask: Assignment?
    private var linkedCourse: TaskCourse { TaskCourse(c, term: agenda.term.id) }
    @State private var problem = ""
    @State private var confirm = false
    @State private var removingOne = false
    @State private var owner: UUID?
    @State private var confirmingSchedule = false
    @Environment(\.scenePhase) private var phase
    @State private var changingActivity = false
    @State private var active = false
    private var c: Course { meeting.course }

    var body: some View {
        let entry = model.notebook?.books[agenda.term.id]
        let suggested = c.tint ?? agenda.colors[c.name] ?? meeting.color
        let color = entry?.colors[c.identity] ?? suggested
        Form {
            Section {
                VStack(alignment: .leading, spacing: 9) {
                    HStack {
                        Capsule().fill(Color(rgb: color)).frame(width: 5, height: 24)
                        Text(c.name).font(.title2.bold()).textSelection(.enabled)
                    }
                    Text([Campus.short(meeting.day), Campus.weekdayText(meeting.day), c.clock, c.units].joinedNonempty())
                        .font(.subheadline).foregroundStyle(.secondary)
                }.padding(.vertical, 5)
                if !c.location.isEmpty { detail("上课地点", c.location) }
                if !c.teachers.isEmpty { detail("授课教师", c.teachers) }
                if !c.code.isEmpty { detail("教学班号", c.code) }
                if let count = c.studentCount { detail("选课人数", "\(count) 人") }
                if !c.credits.isEmpty { detail("学分", c.credits) }
                detail("教学周", Course.weekText(c.weeks))
                if !c.remark.isEmpty { detail("排课备注", c.remark) }
                if !meeting.hasTime {
                    NoteBox(message: "学校未提供完整时间。此课次按节次显示，不安排定时提醒。", symbol: "clock.badge.questionmark")
                }
                if let id = c.lessonID, model.web != nil || model.school != nil {
                    NavigationLink("查看同班同学") { ClassmatesView(semester: agenda.term.id, lesson: id) }
                }
                let conflicts =
                    c.coveredWeeks(in: agenda.term).contains(agenda.term.week(meeting.day))
                    ? [] : agenda.conflicts(with: meeting)
                if let a = meeting.start, let b = meeting.end {
                    let exams = (model.notebook?.exams ?? []).filter { $0.start < b && a < $0.end }
                    if !exams.isEmpty {
                        NoteBox(message: "与考试重叠 · " + exams.map(\.name).joinedNonempty("、"), color: .orange)
                    }
                }
                if !conflicts.isEmpty {
                    NoteBox(
                        message: "时间冲突 · " + conflicts.map(\.course.name).joinedNonempty("、"),
                        symbol: "exclamationmark.triangle", color: .orange)
                }
            }
            if let source = c.waitingSource {
                publishedSection(source)
            }
            Section("个人记录") {
                TextField("添加课程备注", text: $note, axis: .vertical).lineLimit(2...5)
                    .accessibilityIdentifier("course.note")
                if note.trimmed != (entry?.notes[c.identity] ?? "") {
                    Button("保存备注") { saveNote() }
                }
                Button {
                    choosingColor = true
                } label: {
                    HStack {
                        Label("课程配色", systemImage: "paintpalette")
                        Spacer()
                        Circle().fill(Color(rgb: color)).frame(width: 22, height: 22)
                            .overlay(Circle().strokeBorder(Color.primary.opacity(0.16)))
                        Text(CourseColors.name(color)).foregroundStyle(.secondary)
                        Image(systemName: "chevron.right").font(.caption.weight(.medium)).foregroundStyle(.tertiary)
                    }.contentShape(Rectangle()).frame(minHeight: 38)
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("course.tint")
                .accessibilityLabel("课程配色")
                .accessibilityValue(CourseColors.name(color))
            }
            if entry?.colors[c.identity] != nil {
                Button("恢复默认配色", systemImage: "arrow.counterclockwise") {
                    model.change { $0.books[agenda.term.id]?.colors[c.identity] = nil }
                }
            }
            Section("课程待办") {
                let tasks = (model.notebook?.assignments ?? []).filter { $0.course?.id == linkedCourse.id }
                    .sorted(by: Assignment.ordered)
                ForEach(tasks) { task in
                    TaskRow(task: task, showDay: true) { editingTask = task }
                }
                Button("添加关联待办", systemImage: "checklist") { addingTask = true }
            }
            Section {
                #if os(iOS)
                if model.notebook?.primaryID == agenda.term.id && model.allowsLiveActivity {
                    TimelineView(.everyMinute) { tick in
                        if meeting.canShowLive(at: tick.date) {
                            Button(active ? "结束实时活动" : "在锁屏显示下课倒计时", systemImage: "timer") {
                                guard !changingActivity else { return }
                                changingActivity = true
                                Task {
                                    defer { changingActivity = false }
                                    do {
                                        if LiveLessons.isShowing(meeting) {
                                            await LiveLessons.clear()
                                        } else {
                                            try await LiveLessons.start(meeting)
                                        }
                                        active = LiveLessons.isShowing(meeting)
                                        problem = ""
                                    } catch { problem = error.localizedDescription }
                                }
                            }.disabled(changingActivity)
                        }
                    }
                    .onChange(of: phase) { _, next in if next == .active { active = LiveLessons.isShowing(meeting) } }
                }
                #endif
                ShareLink(
                    item: [c.name, Campus.ymd(meeting.day), c.clock.or(c.units), c.location, c.teachers].joinedNonempty(
                        "\n")
                ) {
                    Label("分享本次安排", systemImage: "square.and.arrow.up")
                }
                if c.custom {
                    Button("编辑这门课", systemImage: "pencil") { editing = true }
                    if c.weeks.count > 1 {
                        Button("仅删除本次课", role: .destructive) { removingOne = true }
                    }
                    Button("删除这门课", role: .destructive) { confirm = true }
                }
                if !problem.isEmpty { NoteBox(message: problem, color: .orange) }
            }
        }
        .formStyle(.grouped)
        .navigationTitle("课程详情").compactTitle()
        .toolbar {
            if !nested {
                ToolbarItem(placement: .confirmationAction) {
                    Button("完成") {
                        if saveNote() { dismiss() }
                    }
                }
            }
        }
        .onAppear {
            if !beganEditing {
                owner = model.notebook?.id
                original = model.notebook?.books[agenda.term.id]?.notes[c.identity] ?? ""
                note = original
                beganEditing = true
            }
            #if os(iOS)
            active = LiveLessons.isShowing(meeting)
            #endif
        }
        .onDisappear { saveNote() }
        .confirmationDialog("仅删除 \(Campus.ymd(meeting.day)) 这一次课？", isPresented: $removingOne, titleVisibility: .visible) {
            Button("删除本次课", role: .destructive) {
                if model.change({ $0.removeOccurrence(meeting, term: agenda.term.id) }) { model.modal = nil; dismiss() }
            }
        } message: {
            Text("其他周次、个人备注和关联待办继续保留。")
        }
        .confirmationDialog("删除本学期这门自建课程的所有课次？", isPresented: $confirm, titleVisibility: .visible) {
            Button("删除课程", role: .destructive) {
                if model.change({ book in
                    book.removeCustomCourse(c)
                }) {
                    model.modal = nil; dismiss()
                }
            }
        } message: {
            Text("关联待办将保留，并解除与这门课程的关联。")
        }
        .sheet(isPresented: $choosingColor) {
            NavigationStack {
                CourseTint(meeting: meeting, color: color, suggested: suggested) { tint in
                    guard let current = model.notebook?.books[agenda.term.id],
                        (current.term.courses + current.additions).contains(where: { $0.identity == c.identity })
                    else { return false }
                    return model.change { $0.books[agenda.term.id]?.colors[c.identity] = tint }
                }
            }.modalSize(width: 470, height: 580)
                #if os(iOS)
            .presentationDetents([.height(580), .large])
                #endif
        }
        .sheet(isPresented: $editing) {
            NavigationStack {
                CourseEditor(value: c, agenda: agenda) {
                    model.modal = nil; dismiss()
                }
            }.modalSize()
        }
        .sheet(isPresented: $addingTask) {
            NavigationStack { TaskEditor(value: nil, linkedCourse: linkedCourse, suggestedDay: meeting.day) }.modalSize()
        }
        .sheet(item: $editingTask) { task in
            NavigationStack { TaskEditor(value: task) }.modalSize()
        }
    }

    private func publishedSection(_ source: UnscheduledCourse) -> some View {
        let rows = source.published(in: agenda.term)
        let covered = c.coveredWeeks(in: agenda.term)
        return Section {
            LabeledContent(source.name, value: source.code.or(source.reason))
            if rows.isEmpty {
                Text("这是按待定课程补排的本机安排，暂未匹配到同一教学班的正式课次。")
                    .font(.footnote).foregroundStyle(.secondary)
            } else {
                ForEach(rows) { item in
                    VStack(alignment: .leading, spacing: 4) {
                        Text([item.name, item.code].joinedNonempty()).font(.headline)
                        Text(
                            [
                                "周" + Campus.weekdays[item.weekday - 1], item.clock.or(item.units),
                                "第 \(Course.weekText(item.weeks)) 周", item.location,
                            ].joinedNonempty()
                        )
                        .font(.subheadline).foregroundStyle(.secondary)
                    }
                }
                if !covered.isEmpty {
                    Text("第 \(Course.weekText(Array(covered))) 周与本机补排完全重合，已只显示正式课次。")
                        .foregroundStyle(.secondary).font(.footnote)
                }
                Button("改用教务排课", systemImage: "checkmark.circle") {
                    confirmingSchedule = true
                }.accessibilityIdentifier("pending.adopt")
                    .alert("将这条补排合入教务课程？", isPresented: $confirmingSchedule) {
                        Button("取消", role: .cancel) {}
                        Button("合并并移除补排", role: .destructive) {
                            guard saveNote(), let book = model.notebook, book.id == owner,
                                book.selectedID == agenda.term.id, book.current.additions.contains(c),
                                source.published(in: book.current.term) == rows
                            else {
                                if problem.isEmpty { problem = "排课已变化，请返回学期总览重新核对。" }
                                return
                            }
                            if model.change({ $0.adoptPublished(c, term: agenda.term.id, expected: rows) }) {
                                model.modal = nil
                                dismiss()
                            }
                        }
                    } message: {
                        Text("将合并课程备注并转移关联待办。已有教务配色优先。本条补排的全部 \(c.weeks.count) 次安排（含未重合周次）都会移除。教务数据不变。")
                    }
            }
        } header: {
            Text(rows.isEmpty ? "本机补排" : "教务已排课，请核对")
        }
    }

    private func detail(_ title: String, _ value: String) -> some View {
        LabeledContent(title) { Text(value).textSelection(.enabled) }
    }

    @discardableResult private func saveNote() -> Bool {
        let id = agenda.term.id
        guard beganEditing, model.notebook?.id == owner, note.trimmed != original, let entry = model.notebook?.books[id],
            !c.custom || entry.additions.contains(where: { $0.id == c.id })
        else { return true }
        if (entry.notes[c.identity] ?? "") != original {
            problem = "课程备注已在其他窗口修改，本次输入未覆盖原记录。"
            return false
        }
        if model.change({ $0.books[id]?.notes[c.identity] = note.trimmed.isEmpty ? nil : note.trimmed }, schedule: false) {
            original = note.trimmed
            return true
        }
        return false
    }
}

struct ClassmatesView: View {
    @Environment(AppModel.self) var model
    var semester: Int
    var lesson: Int
    @State private var filter = ""
    @State private var students: [JSON]?
    @State private var error = ""
    @State private var reload = 0
    @Environment(\.scenePhase) private var phase
    @State private var showCodes = false

    var body: some View {
        Group {
            if let students {
                let needle = filter.trimmed
                let rows = students.filter { row in
                    needle.isEmpty
                        || [row["name"].text, row["student_code"].text, row["adminclass"].text].joinedNonempty()
                            .localizedCaseInsensitiveContains(needle)
                }
                List {
                    Toggle("显示学号", isOn: $showCodes)
                        .accessibilityIdentifier("classmates.codes")
                    Section("共 \(rows.count) 人 · 名单仅在本页查看") {
                        if rows.isEmpty {
                            Text(filter.trimmed.isEmpty ? "学校未提供名单。" : "没有匹配的同学。").foregroundStyle(.secondary)
                        }
                        ForEach(Array(rows.enumerated()), id: \.offset) { _, student in
                            HStack {
                                VStack(alignment: .leading, spacing: 3) {
                                    Text(student["name"].text).font(.headline)
                                    Text(student["adminclass"].text).foregroundStyle(.secondary)
                                }
                                Spacer()
                                Text(
                                    showCodes && !student["student_code"].text.isEmpty
                                        ? student["student_code"].text : "序号 \(student["position"].text)"
                                )
                                .font(.callout.monospacedDigit()).foregroundStyle(.secondary)
                            }
                        }
                    }
                }.searchable(text: $filter, prompt: "姓名、学号或班级")
            } else if !error.isEmpty {
                ContentUnavailableView {
                    Label("未能读取名单", systemImage: "person.2")
                } description: {
                    Text(error)
                } actions: {
                    Button("重试") { reload += 1 }
                }
            } else {
                ProgressView("读取教学班…")
            }
        }
        .navigationTitle("同班同学").compactTitle()
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Button("刷新名单", systemImage: "arrow.clockwise") {
                    showCodes = false
                    filter = ""
                    students = nil
                    reload += 1
                }.accessibilityIdentifier("classmates.reload")
            }
        }
        .opacity(phase == .active ? 1 : 0)
        .accessibilityHidden(phase != .active)
        .onChange(of: phase) { _, phase in if phase != .active { showCodes = false; filter = "" } }
        .task(id: reload) {
            do {
                error = ""
                let result = try await model.academic(.classmates(semester, lesson), force: reload > 0)
                if !Task.isCancelled { students = result["classmates"].list }
            } catch {
                if !Task.isCancelled { self.error = error.localizedDescription }
            }
        }
        .onDisappear {
            students = nil; filter = ""; showCodes = false
        }
        .privacySensitive()
    }
}
