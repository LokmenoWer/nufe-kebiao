import SwiftUI

struct DateNavigator: View {
    @Environment(AppModel.self) var model
    @Environment(\.dismiss) private var dismiss
    let agenda: Agenda
    @State private var date = Date()
    var body: some View {
        let bounds = agenda.term.range ?? (agenda.term.firstMonday...agenda.term.lastDay)
        ScrollView {
            VStack(alignment: .leading, spacing: 22) {
                DatePicker("日期", selection: $date, in: bounds, displayedComponents: .date)
                    .datePickerStyle(.graphical).labelsHidden()
                    .frame(maxWidth: .infinity)
                Text("跳转到教学周").font(.headline)
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 72), spacing: 10)], spacing: 10) {
                    ForEach(1...agenda.term.weeks, id: \.self) { week in
                        let first = agenda.term.monday(week)
                        let chosen = week == agenda.term.week(date)
                        if bounds.contains(first) {
                            Button {
                                date = Campus.adding(Campus.weekday(date) - 1, to: first)
                            } label: {
                                VStack(spacing: 5) {
                                    Text("第 \(week) 周").font(.callout.weight(.semibold))
                                    Text(Campus.numeric(first)).font(.caption)
                                }
                                .frame(maxWidth: .infinity, minHeight: 54)
                                .background(
                                    chosen ? Color.inkBlue : .secondary.opacity(0.10),
                                    in: RoundedRectangle(cornerRadius: 12)
                                )
                                .foregroundStyle(chosen ? .white : Color.primary)
                            }.buttonStyle(.plain)
                        }
                    }
                }
            }.padding()
        }
        .onAppear { date = model.selectedDay }
        .navigationTitle(agenda.term.name).compactTitle()
        .toolbar {
            ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() } }
            ToolbarItem(placement: .confirmationAction) {
                Button("前往") {
                    model.selectedDay = agenda.term.closestDay(to: date); dismiss()
                }
            }
        }
    }
}

struct CourseSearch: View {
    @Environment(AppModel.self) var model
    let agenda: Agenda
    @State private var text = ""
    @State private var upcomingOnly = false
    var body: some View {
        let results = agenda.meetings.filter { item in
            if upcomingOnly && item.phase(at: .now) == .finished { return false }
            let c = item.course
            let notes = model.notebook?.current.notes[c.identity] ?? ""
            return text.trimmed.isEmpty
                || [c.name, c.teachers, c.location, c.code, notes, c.remark].joinedNonempty()
                    .localizedCaseInsensitiveContains(text.trimmed)
        }
        let waiting = agenda.term.waiting.filter { row in
            !upcomingOnly
                && (text.trimmed.isEmpty
                    || [row.name, row.code, row.teachers].joinedNonempty().localizedCaseInsensitiveContains(text.trimmed))
        }
        let byDay = Dictionary(grouping: results, by: \.day)
        List {
            Toggle("只看未结束的课程", isOn: $upcomingOnly)
            if results.isEmpty && waiting.isEmpty { ContentUnavailableView.search(text: text) }
            WaitingList(rows: waiting)
            ForEach(byDay.keys.sorted(), id: \.self) { day in
                Section([Campus.short(day), Campus.weekdayText(day), agenda.term.label(for: day)].joinedNonempty()) {
                    ForEach(byDay[day] ?? []) { item in
                        NavigationLink {
                            CourseDetail(meeting: item, agenda: agenda, nested: true)
                        } label: {
                            HStack {
                                RoundedRectangle(cornerRadius: 3).fill(Color(rgb: item.color)).frame(width: 4)
                                VStack(alignment: .leading, spacing: 4) {
                                    Text(item.course.name).font(.headline)
                                    Text([item.course.clock.or(item.course.units), item.course.summary].joinedNonempty())
                                        .font(.callout).foregroundStyle(.secondary)
                                }
                            }
                        }
                    }
                }
            }
        }
        .searchable(text: $text, prompt: "课程、教师、教室或备注")
        .modifier(SheetTitle(title: "查找课程"))
    }
}

struct SemesterView: View {
    @Environment(AppModel.self) var model
    @Environment(\.dismiss) private var dismiss
    let book: Notebook
    @State private var issue = ""
    @State private var page = 0
    @State private var requestTask: Task<Void, Never>?
    @State private var waitingUntil: Date?
    @State private var requestedTerm: Semester?
    @State private var busy = false
    private struct ToDo: Identifiable {
        let id = UUID()
        let name: String
        let count: String
    }
    @State private var revision = UUID()
    @State private var loaded: AcademicRequest?
    @State private var data: JSON?
    @State private var adding: ToDo?
    private var request: AcademicRequest {
        switch page {
        case 0: .courses(book.selectedID)
        case 1: .calendar(book.selectedID)
        default: .todos
        }
    }
    private var result: JSON { loaded == request ? data ?? .null : .null }
    private var mobileCourses: [JSON] { result["courses"].list }
    private var events: [JSON] { result["events"].list }
    private var todos: [JSON] { result["todos"].list }
    private var unarranged: [JSON] { mobileCourses.filter { $0["unpublished"].yes || $0["meetings"].list.isEmpty } }

    var body: some View {
        let term = book.current.term
        let agenda = book.current.agenda
        let groups = Dictionary(grouping: agenda.meetings, by: \.course.identity)
        let keys = groups.keys.sorted { (groups[$0]?.first?.course.name ?? "") < (groups[$1]?.first?.course.name ?? "") }
        List {
            Section {
                if book.availableSemesters.count > 1 {
                    Picker("选择学期", selection: Binding(get: { book.selectedID }, set: switchSemester)) {
                        ForEach(book.availableSemesters) { sem in
                            Text(sem.name + (book.books[sem.id] == nil ? "" : " · 本机")).tag(sem.id)
                        }
                    }.disabled(model.loading).accessibilityIdentifier("semester.selector")
                }
                if book.localTerms {
                    NavigationLink("管理本机学期") { LocalTermsView() }
                }
                if book.canPinSemester {
                    PrimarySemesterChoice(book: book)
                }
                LabeledContent("第 1 周周一", value: Campus.ymd(term.firstMonday))
                LabeledContent("课表范围", value: book.current.term.range != nil ? "订阅覆盖的两周" : "共 \(term.weeks) 周")
                if !book.current.history(at: .now).isEmpty {
                    NavigationLink {
                        ChangesView(book: book)
                    } label: {
                        LabeledContent(
                            "排课变动", value: book.current.changes.isEmpty ? "最近 7 天" : "\(book.current.changes.count) 条未读")
                    }
                }
                if let waitingUntil, let requestedTerm {
                    TimelineView(.periodic(from: .now, by: 1)) { clock in
                        let seconds = max(0, Int(ceil(waitingUntil.timeIntervalSince(clock.date))))
                        Text("站点暂时限制刷新。\(seconds) 秒后自动重试「\(requestedTerm.name)」一次。")
                            .font(.footnote).foregroundStyle(.secondary)
                    }
                    Button("取消等待") {
                        requestTask?.cancel()
                        self.requestedTerm = nil
                    }.accessibilityIdentifier("semester.cancelWait")
                } else if model.loading {
                    ProgressView()
                }
                if book.selectedID != book.primaryID {
                    NoteBox(message: "正在查看其他学期。提醒、日历和小组件仍使用 \(book.primary.term.name)。")
                }
                if let request = model.missingCalendar {
                    MissingCalendarControl(request: request)
                } else if let message = model.syncMessage, !model.loading {
                    NoteBox(message: message, color: .orange)
                    if let requestedTerm, book.books[requestedTerm.id] == nil && !model.requiresLogin {
                        Button("重试获取「\(requestedTerm.name)」") { switchSemester(requestedTerm.id) }
                    }
                }
            }
            Picker("学期总览", selection: $page) {
                Text("课程").tag(0)
                Text("校历").tag(1)
                if book.supports(.todos) { Text("教务待办").tag(2) }
            }.pickerStyle(.segmented)
            if busy { ProgressView() }
            if !issue.isEmpty {
                Section {
                    NoteBox(message: issue, color: .orange)
                    Button("重试本页", systemImage: "arrow.clockwise") { Task { await fetch(force: true) } }.disabled(busy)
                }
            }
            if result["stale"].yes {
                NoteBox(message: "本页为服务缓存，请刷新核对最新信息。", color: .orange)
            }
            if let item = model.cached(request), loaded == request {
                Text("本页教务信息更新于 " + Campus.stamp(item.sourceDate)).font(.footnote).foregroundStyle(.secondary)
            }
            switch page {
            case 0:
                if !mobileCourses.isEmpty {
                    NavigationLink {
                        MobileSemesterView(semester: term.semester, courses: mobileCourses)
                    } label: {
                        Label("移动教务课次与调课记录", systemImage: "calendar.badge.clock")
                    }
                }
                Section("\(groups.count) 门课程 · \(agenda.meetings.count) 次安排") {
                    if groups.isEmpty {
                        Text(book.kind == .manual ? "本学期尚未添加课程。" : "个人课表暂无已排课次。").foregroundStyle(.secondary)
                    }
                    ForEach(keys, id: \.self) { key in
                        if let list = groups[key], let first = list.first {
                            DisclosureGroup {
                                ForEach(list) { row in
                                    NavigationLink {
                                        CourseDetail(meeting: row, agenda: agenda, nested: true)
                                    } label: {
                                        VStack(alignment: .leading, spacing: 3) {
                                            Text(
                                                [
                                                    Campus.short(row.day), Campus.weekdayText(row.day),
                                                    row.course.clock.or(row.course.units),
                                                ].joinedNonempty())
                                            if !row.course.room.isEmpty {
                                                Text(row.course.room).font(.footnote).foregroundStyle(.secondary)
                                            }
                                        }
                                    }
                                }
                            } label: {
                                HStack {
                                    Circle().fill(Color(rgb: first.color)).frame(width: 9, height: 9)
                                    Text(first.course.name)
                                    Spacer()
                                    Text("\(list.count) 次").foregroundStyle(.secondary)
                                }
                            }
                        }
                    }
                }
                let reported = Set(unarranged.map { $0["name"].text })
                WaitingList(rows: term.waiting.filter { !reported.contains($0.name) })
                if !unarranged.isEmpty {
                    Section("暂未排课") {
                        ForEach(Array(unarranged.enumerated()), id: \.offset) { _, item in
                            if let id = item["lesson_id"].int {
                                NavigationLink(item["name"].text) { ClassmatesView(semester: term.id, lesson: id) }
                            } else {
                                Text(item["name"].text)
                            }
                        }
                    }
                }
            case 1:
                if let start = Campus.date(result["start"].text), let end = Campus.date(result["end"].text) {
                    Section("学校校历") {
                        LabeledContent("学期起止", value: Campus.ymd(start) + " – " + Campus.ymd(end))
                        if let weeks = result["weeks"].int { LabeledContent("校历周数", value: "\(weeks) 周") }
                        if result["sunday_first"].yes {
                            Text("学校校历从周日开始，课表按周一到周日排列。").font(.footnote).foregroundStyle(.secondary)
                        }
                        if events.isEmpty { Text("本次未返回节假日或校历事件。").foregroundStyle(.secondary) }
                    }
                }
                if !events.isEmpty {
                    Section("校历事件") {
                        ForEach(Array(events.enumerated()), id: \.offset) { _, item in
                            let start = Campus.date(item["start"].text)
                            let end = Campus.date(item["end"].text)
                            let range = book.current.termBounds
                            let anchor = max(start ?? .distantPast, range.lowerBound)
                            let canShow = start != nil && anchor <= range.upperBound && (end ?? anchor) >= anchor
                            Button {
                                if canShow { show(anchor) }
                            } label: {
                                HStack {
                                    VStack(alignment: .leading, spacing: 6) {
                                        Text(item["name"].text).font(.headline)
                                        Text(
                                            [item["start"].text, start == end ? "" : item["end"].text].joinedNonempty(" – ")
                                        )
                                        .font(.footnote).foregroundStyle(.secondary)
                                    }
                                    Spacer()
                                    if canShow { Image(systemName: "calendar").foregroundStyle(Color.brand) }
                                }.interactiveArea()
                            }.buttonStyle(.plain).disabled(!canShow)
                        }
                    }
                }
                Section("教学周") {
                    ForEach(1...term.weeks, id: \.self) { index in
                        let first = term.monday(index)
                        if book.current.termBounds.contains(first) {
                            Button {
                                model.tab = .schedule
                                model.selectedDay = first
                                model.mode = .week
                                dismiss()
                            } label: {
                                HStack {
                                    Text("第 \(index) 周")
                                    Spacer()
                                    Text("\(Campus.short(first)) – \(Campus.short(Campus.adding(6, to: first)))")
                                        .foregroundStyle(.secondary)
                                }.contentShape(Rectangle())
                            }.buttonStyle(.plain)
                        }
                    }
                }
            default:
                Section {
                    if !busy && todos.isEmpty && issue.isEmpty && result["todos"].isArray {
                        Text("暂无教务待办").foregroundStyle(.secondary)
                    }
                    ForEach(Array(todos.enumerated()), id: \.offset) { _, item in
                        let name = item["name"].text.or("教务事项")
                        let count = item["count"].text
                        HStack {
                            VStack(alignment: .leading, spacing: 4) {
                                Text(name).font(.headline)
                                if !count.isEmpty { Text("待处理 \(count) 项").font(.footnote).foregroundStyle(.secondary) }
                            }
                            Spacer()
                            Button("添加待办") { adding = ToDo(name: name, count: count) }.buttonStyle(.borderless)
                        }
                    }
                    Link("打开教务系统", destination: School.sso)
                } footer: {
                    Text("这里显示学校账号的待办。可添加到个人待办提醒自己，办结仍需到学校教务系统。")
                }
            }
        }
        .modifier(SheetTitle(title: "学期总览"))
        .task(id: "\(book.selectedID)-\(page)") { await fetch(force: false) }
        .onDisappear { requestTask?.cancel() }
        .refreshable { await fetch(force: true) }
        .toolbar {
            if book.supports(request) {
                ToolbarItem(placement: .automatic) {
                    Button("刷新本页", systemImage: "arrow.clockwise") { Task { await fetch(force: true) } }
                        .disabled(busy || model.loading)
                }
            }
        }
        .sheet(item: $adding) { action in
            NavigationStack {
                TaskEditor(
                    value: nil, suggestedTitle: action.name,
                    suggestedNote: "在学校教务系统办理" + (action.count.isEmpty ? "" : "，共 \(action.count) 项"))
            }.modalSize()
        }
    }

    private func show(_ day: Date) {
        model.tab = .schedule
        model.selectedDay = day
        model.mode = .day
        dismiss()
    }

    private func fetch(force: Bool) async {
        let token = UUID(), term = book.selectedID
        let key = request
        revision = token
        busy = false
        issue = ""
        if loaded != key { data = model.cached(key)?.value; loaded = key }
        guard book.supports(key) else { return }
        busy = true
        defer { if token == revision { busy = false } }
        do {
            let value = try await model.academic(key, force: force)
            guard revision == token, !Task.isCancelled, term == model.notebook?.selectedID else { return }
            data = value
        } catch {
            guard revision == token, !Task.isCancelled else { return }
            issue = error.localizedDescription + (data == nil ? "" : " 正在显示上次记录。")
        }
    }

    private func switchSemester(_ id: Int) {
        guard !model.loading else { return }
        requestTask?.cancel()
        requestedTerm = nil
        model.missingCalendar = nil
        model.syncMessage = nil
        if book.books[id] != nil {
            model.selectCached(id)
        } else {
            requestedTerm = book.availableSemesters.first { $0.id == id }
            requestTask = Task {
                await model.refresh(manual: false, semester: id, onWait: { waitingUntil = $0 })
            }
        }
    }
}

struct ChangesView: View {
    @Environment(AppModel.self) var model
    var book: Notebook
    @State private var unread = false

    var body: some View {
        let current = model.notebook?.current ?? book.current
        let pending = Set(current.changes.map(\.id))
        let items = current.history(at: .now).filter { !unread || pending.contains($0.id) }
        List {
            Section {
                Toggle("只看未读（\(pending.count)）", isOn: $unread)
                if !pending.isEmpty { Button("全部标为已读") { model.change { $0.current.markRead() } } }
            } footer: {
                Text("保留最近 7 天的变动。已被后续调整替代的记录自动归入历史。")
            }
            if items.isEmpty {
                ContentUnavailableView(unread ? "变动都看过了" : "最近没有变动", systemImage: "calendar.badge.checkmark")
            }
            ForEach(items) { entry in
                let item = entry.change
                let isUnread = pending.contains(entry.id)
                Section {
                    HStack {
                        if isUnread { Circle().fill(Color.brand).frame(width: 8, height: 8).accessibilityLabel("未读") }
                        Text([item.kind, item.name].joinedNonempty()).font(.headline)
                        Spacer()
                        if isUnread {
                            Button("已读") { model.change { $0.current.markRead(entry.id) } }.buttonStyle(.borderless)
                        }
                    }
                    if !item.before.isEmpty {
                        line(item, day: item.original?.day ?? item.day, label: "原安排", text: item.before)
                    }
                    if !item.after.isEmpty {
                        line(item, day: item.destination?.day ?? item.day, label: "新安排", text: item.after)
                    }
                } footer: {
                    Text("记录于 " + Campus.stamp(entry.recorded))
                }
            }
        }.modifier(SheetTitle(title: "排课变动"))
    }

    private func line(_ item: ScheduleChange, day: Date, label: String, text: String) -> some View {
        Button {
            guard let term = model.notebook?.current.term, term.closestDay(to: day) == Campus.day(day) else { return }
            guard model.change({ $0.current.markRead(item.id) }) else { return }
            model.selectedDay = day
            model.mode = .day
            model.tab = .schedule
            model.modal = nil
        } label: {
            HStack {
                VStack(alignment: .leading, spacing: 4) {
                    Text(label).font(.caption).foregroundStyle(.secondary)
                    Text(text).font(.body).multilineTextAlignment(.leading)
                }
                Spacer()
                Image(systemName: "calendar").foregroundStyle(Color.brand)
            }.interactiveArea()
        }.buttonStyle(.plain).disabled(!book.current.termBounds.contains(Campus.day(day)))
    }
}

private struct MobileSemesterView: View {
    @Environment(AppModel.self) private var model
    let semester: Semester
    let courses: [JSON]
    @State private var query = ""
    @State private var changesOnly = false

    var body: some View {
        List {
            Toggle("只看调课", isOn: $changesOnly)
            let matching = courses.filter { row in
                let hit =
                    row.contains(query, keys: ["name", "code", "course_type"])
                    || row["meetings"].list.contains {
                        $0.contains(query, keys: ["date", "original_date", "teacher", "room"])
                    }
                    || row["teachers"].strings.contains { $0.localizedCaseInsensitiveContains(query.trimmed) }
                return hit && (!changesOnly || row["meetings"].list.contains { !$0["original_date"].text.isEmpty })
            }
            if matching.isEmpty { Text("没有符合条件的课次。").foregroundStyle(.secondary) }
            ForEach(Array(matching.enumerated()), id: \.offset) { _, row in
                let records = row["meetings"].list.filter { !changesOnly || !$0["original_date"].text.isEmpty }
                Section {
                    DisclosureGroup {
                        FieldList(pairs: [
                            ("教学班号", row["code"].text), ("课程类别", row["course_type"].text),
                            ("教师", row["teachers"].strings.joinedNonempty("、")),
                            ("学分", row["credits"].text), ("人数", row["student_count"].text),
                        ])
                        if let lesson = row["lesson_id"].int {
                            NavigationLink("查看同班同学") { ClassmatesView(semester: semester.id, lesson: lesson) }
                        }
                        RecordRows(records, empty: "尚未安排课次") { item in
                            VStack(alignment: .leading, spacing: 5) {
                                Text(
                                    [item["date"].text, [item["start"].text, item["end"].text].joinedNonempty("–")]
                                        .joinedNonempty()
                                ).font(.subheadline.weight(.medium))
                                Text([item["room"].text, item["teacher"].text].joinedNonempty())
                                    .font(.footnote).foregroundStyle(.secondary)
                                if let date = Campus.date(item["date"].text),
                                    model.notebook?.current.termBounds.contains(date) == true
                                {
                                    Button("查看当天课表", systemImage: "calendar") {
                                        model.selectedDay = date
                                        model.mode = .day
                                        model.tab = .schedule
                                        model.modal = nil
                                    }.buttonStyle(.borderless)
                                }
                                if !item["original_date"].text.isEmpty {
                                    Label("原定 " + item["original_date"].text, systemImage: "arrow.left.arrow.right")
                                        .font(.footnote).foregroundStyle(.orange)
                                }
                            }.padding(.vertical, 3)
                        }
                    } label: {
                        HStack {
                            Text(row["name"].text).font(.body.weight(.medium))
                            Spacer()
                            Text(row["unpublished"].yes ? "暂未发布" : "\(records.count) 次").foregroundStyle(.secondary)
                        }
                    }
                }
            }
        }.navigationTitle("移动教务课次").compactTitle().searchable(text: $query, prompt: "课程、代码、教师、地点或日期")
    }
}

private struct WaitingList: View {
    let rows: [UnscheduledCourse]
    var body: some View {
        if !rows.isEmpty {
            Section {
                ForEach(Array(rows.enumerated()), id: \.offset) { _, row in
                    VStack(alignment: .leading, spacing: 5) {
                        LabeledContent(row.name, value: row.reason)
                        let details = [row.code, row.teachers].joinedNonempty()
                        if !details.isEmpty { Text(details).font(.footnote).foregroundStyle(.secondary) }
                    }
                }
            } header: {
                Text("时间待定 · \(rows.count) 条")
            } footer: {
                Text("未确定的安排不会出现在网格、日历和定时提醒中。")
            }
        }
    }
}

struct MissingCalendarControl: View {
    @Environment(AppModel.self) private var model
    let request: MissingCalendar
    @State private var monday = Campus.monday(.now)
    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("请核对「\(request.name)」的开学日期").font(.headline)
            Text("学校未提供有效校历。选择第 1 周内任一天会对齐到周一，仅在本机使用。").font(.footnote).foregroundStyle(.secondary)
            DatePicker(
                "第 1 周周一", selection: Binding(get: { monday }, set: { monday = Campus.monday($0) }),
                displayedComponents: .date)
            if let detail = model.syncMessage { Text(detail).font(.footnote).foregroundStyle(.orange) }
            HStack {
                Button("暂不设置", role: .cancel) {
                    model.missingCalendar = nil; model.syncMessage = nil
                }
                Spacer()
                Button("设置并重试") { Task { await model.completeCalendar(request, monday: monday) } }.buttonStyle(
                    .borderedProminent)
            }
        }.disabled(model.loading).onChange(of: request) { _, _ in monday = Campus.monday(.now) }
    }
}

private struct PrimarySemesterChoice: View {
    @Environment(AppModel.self) private var model
    let book: Notebook
    @State private var pin = false
    @State private var follow = false

    var body: some View {
        Group {
            if !book.semesterPinned || book.selectedID != book.primaryID {
                Button("固定为常用学期", systemImage: "pin") { pin = true }
                    .accessibilityIdentifier("semester.pin")
                    .confirmationDialog("固定「\(book.current.term.name)」？", isPresented: $pin, titleVisibility: .visible) {
                        Button("确认固定") {
                            guard model.notebook?.selectedID == book.selectedID, !model.loading else { return }
                            if model.change({ $0.useSelectedSemester() }) {
                                model.missingCalendar = nil
                                model.syncMessage = nil
                            }
                        }
                    } message: {
                        Text("上课提醒、小组件、快捷指令和日历将使用这个学期。同步日历会替换原常用学期的未来课程。学校切换学期时，App 会保留你的选择。")
                    }
            }
            if book.semesterPinned {
                Button("恢复跟随教务当前学期", systemImage: "pin.slash") { follow = true }
                    .accessibilityIdentifier("semester.follow")
                    .confirmationDialog("恢复自动切换学期？", isPresented: $follow, titleVisibility: .visible) {
                        Button("刷新并切换") { Task { await model.refresh(primaryOnly: true, followingSchool: true) } }
                    } message: {
                        Text("成功获取教务当前学期后再切换。小组件、上课提醒和系统日历会一同更新，各学期的个人编辑仍保留在本机。")
                    }
            }
        }.disabled(model.loading)
    }
}
