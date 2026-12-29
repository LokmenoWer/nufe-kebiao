import SwiftUI

struct ExamsView: View {
    @Environment(AppModel.self) private var model
    let book: Notebook
    @State var day: Date? = nil
    @State private var all = false
    @State private var query = ""
    @State private var preparing: Exam?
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
        .searchable(text: $query, prompt: "搜索科目、考场、日期或座位")
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Button("添加考试", systemImage: "plus") { creating = true }
            }
        }
        .task { await load(false) }
        .sheet(isPresented: $creating) { NavigationStack { ExamEditor(value: nil, initialDay: day) }.modalSize() }
        .sheet(item: $editing) { exam in NavigationStack { ExamEditor(value: exam) }.modalSize() }
        .sheet(item: $preparing) { exam in
            NavigationStack {
                TaskEditor(
                    value: nil, linkedCourse: exam.course(in: model.notebook ?? book),
                    suggestedTitle: "复习" + exam.name,
                    suggestedNote: [exam.timeText, exam.detail].joinedNonempty("\n"),
                    suggestedDue: exam.preparationTime(at: .now))
            }.modalSize()
        }
        .sheet(isPresented: $notifications) {
            NavigationStack { ReminderSettings().toolbar { CloseSheet() } }.modalSize()
        }
    }

    private func examList(at now: Date) -> some View {
        let current = model.notebook ?? book
        let archive = ExamArchive(book: current, all: all, query: query, day: day, now: now)
        return List {
            Section {
                Picker("范围", selection: $all) {
                    Text("未结束").tag(false)
                    Text("全部考试").tag(true)
                }.pickerStyle(.segmented)
                if let day {
                    HStack {
                        Label(Campus.ymd(day) + " " + Campus.weekdayText(day), systemImage: "calendar")
                        Spacer()
                        Button("不限日期") { self.day = nil }.buttonStyle(.borderless)
                            .accessibilityIdentifier("exams.clearDay")
                    }
                }
                if loading { ProgressView("查询考试…") }
                if !issue.isEmpty { NoteBox(message: issue, color: .orange) }
                if let item = model.cached(.exams) {
                    Label("教务记录更新于 " + Campus.stamp(item.sourceDate), systemImage: "clock.arrow.circlepath")
                        .font(.caption).foregroundStyle(.secondary)
                    if item.stale { NoteBox(message: "教务暂未更新，请核对最新考试安排。", color: .orange) }
                }
                if current.kind == .feed { NoteBox(message: "订阅仅包含下一场考试，可手动补充其他场次。") }
            }
            if archive.groups.isEmpty && archive.undated.isEmpty && !loading && issue.isEmpty {
                ContentUnavailableView(
                    query.trimmed.isEmpty && day == nil ? (all ? "暂无考试记录" : "近期没有考试") : "没有匹配的考试",
                    systemImage: "pencil.and.list.clipboard"
                )
                .listRowBackground(Color.clear)
            }
            ForEach(archive.groups) { group in
                Section("\(group.name) · \(group.exams.count) 场") {
                    ForEach(group.exams) { exam in
                        examRow(exam, book: current, now: now)
                    }
                }
            }
            if !archive.undated.isEmpty {
                Section {
                    ForEach(Array(archive.undated.enumerated()), id: \.offset) { _, row in
                        LabeledContent(
                            row.pick("course", "name").or("未命名考试"),
                            value: [row["type"].text, row["time"].text, row["room"].text, row["status"].text]
                                .joinedNonempty())
                    }
                } header: {
                    Text("时间待确认")
                } footer: {
                    Text("缺少准确起止时间，暂不安排提醒。")
                }
            }
            Section {
                Button("设置考前提醒", systemImage: "bell") { notifications = true }
                if current.supports(.exams) {
                    Button("刷新考试", systemImage: "arrow.clockwise") { Task { await load(true) } }.disabled(loading)
                }
            }
        }.refreshable { await load(true) }
    }

    private func examRow(_ exam: Exam, book: Notebook, now: Date) -> some View {
        let remaining = Campus.distance(now, exam.start)
        let phase = exam.phase(at: now)
        let conflicts = phase == .finished ? [] : exam.conflicts(in: book)
        return VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .firstTextBaseline) {
                Text(exam.name).font(.headline).textSelection(.enabled)
                Spacer()
                Text(phase == .finished ? "已结束" : phase == .active ? "考试中" : remaining <= 0 ? "今天" : "还有 \(remaining) 天")
                    .font(.callout.weight(.medium)).foregroundStyle(phase == .finished ? Color.secondary : .orange)
            }
            Label(exam.timeText, systemImage: "clock")
            if !exam.detail.isEmpty {
                Label(exam.detail, systemImage: "mappin.and.ellipse").textSelection(.enabled)
            }
            if !conflicts.isEmpty {
                Label("时间重叠 · " + conflicts.joined(separator: "、"), systemImage: "exclamationmark.triangle")
                    .font(.footnote).foregroundStyle(.orange)
            }
            HStack {
                Text([exam.kind, exam.custom ? "手动" : ""].joinedNonempty()).foregroundStyle(.secondary)
                Spacer()
                if exam.start.timeIntervalSince(now) > 60 {
                    Button("复习待办") { preparing = exam }
                }
                if exam.custom { Button("编辑") { editing = exam } }
            }.buttonStyle(.borderless)
        }.padding(.vertical, 6)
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
    var initialDay: Date?
    var suggestion: Exam?
    var confirmDuration = false
    @State private var durationChecked = false
    @State private var loaded = false
    @State private var newID = UUID().uuidString
    private var candidate: Exam {
        Exam(
            id: value?.id ?? newID, name: name.trimmed, start: examStart, end: examEnd,
            room: room.trimmed, seat: seat.trimmed, kind: value?.kind ?? suggestion?.kind ?? "考试", custom: true)
    }
    private var duplicate: Bool {
        model.notebook?.exams.contains {
            $0.id != candidate.id && $0.name == candidate.name && $0.start == examStart
        } == true
    }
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
            if confirmDuration {
                Section {
                    Toggle("已核对考试结束时间", isOn: $durationChecked)
                } footer: {
                    Text("学校只给了开考时间，暂按两小时预填。请按准考证修改后确认。")
                }
            }
            if duplicate {
                NoteBox(message: "同一时间已有同名考试，请核对后再保存。", color: .orange)
            } else if let book = model.notebook {
                let conflicts = candidate.conflicts(in: book)
                if !conflicts.isEmpty {
                    Section("时间重叠") {
                        NoteBox(message: conflicts.joined(separator: "\n"), color: .orange)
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
                    let exam = candidate
                    if model.change({ book in
                        book.exams.removeAll { $0.id == exam.id && $0.custom }
                        book.exams.append(exam)
                        book.exams.sort { $0.start < $1.start }
                    }) {
                        dismiss()
                    }
                }.disabled(name.trimmed.isEmpty || duplicate || (confirmDuration && !durationChecked))
            }
        }
        .onAppear {
            guard !loaded else { return }
            loaded = true
            let draft = value ?? suggestion
            name = draft?.name ?? ""
            room = draft?.room ?? ""
            seat = draft?.seat ?? ""
            let day = initialDay ?? model.selectedDay
            let minute = day == Campus.day(.now) ? max(540, (Campus.minute(Date.now) / 30 + 1) * 30) : 540
            start = draft?.start ?? Campus.at(minute, on: day)
            if let draft {
                duration = min(
                    minutes.upperBound, max(minutes.lowerBound, Int(draft.end.timeIntervalSince(draft.start) / 60)))
            }
        }
        .confirmationDialog("删除这场考试？", isPresented: $deleting, titleVisibility: .visible) {
            Button("删除", role: .destructive) {
                if model.change({ $0.exams.removeAll { $0.custom && $0.id == value?.id } }) { dismiss() }
            }
        }
    }
}
