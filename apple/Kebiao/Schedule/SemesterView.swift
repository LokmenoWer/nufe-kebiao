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
            if upcomingOnly && (item.end ?? item.day) < .now { return false }
            let c = item.course
            let notes = model.notebook?.current.notes[c.identity] ?? ""
            return text.trimmed.isEmpty
                || [c.name, c.teachers, c.location, c.code, notes, c.remark].joinedNonempty()
                    .localizedCaseInsensitiveContains(text.trimmed)
        }
        let byDay = Dictionary(grouping: results, by: \.day)
        List {
            Toggle("只看未结束的课程", isOn: $upcomingOnly)
            if results.isEmpty { ContentUnavailableView.search(text: text) }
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
    @State private var busy = false
    @State private var mobileCourses: [JSON] = []
    private var unarranged: [JSON] { mobileCourses.filter { $0["unpublished"].yes || $0["meetings"].list.isEmpty } }
    @State private var events: [JSON] = []
    @State private var todos: [JSON] = []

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
                    }.disabled(model.loading)
                }
                if book.localTerms {
                    NavigationLink("管理本机学期") { LocalTermsView() }
                }
                LabeledContent("第 1 周周一", value: Campus.ymd(term.firstMonday))
                LabeledContent("课表范围", value: book.current.term.range != nil ? "订阅覆盖的两周" : "共 \(term.weeks) 周")
                if model.loading { ProgressView() }
                if book.selectedID != book.primaryID {
                    NoteBox(message: "正在查看其他学期。提醒和小组件仍使用 \(book.primary.term.name)。")
                }
                if let message = model.syncMessage { NoteBox(message: message, color: .orange) }
            }
            Picker("学期总览", selection: $page) {
                Text("课程").tag(0)
                Text("校历").tag(1)
                if book.supports(.todos) { Text("教务待办").tag(2) }
            }.pickerStyle(.segmented)
            if busy { ProgressView() }
            if !issue.isEmpty { NoteBox(message: issue, color: .orange) }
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
                if !events.isEmpty {
                    Section("校历事件") {
                        ForEach(Array(events.enumerated()), id: \.offset) { _, item in
                            LabeledContent(
                                item["name"].text, value: [item["start"].text, item["end"].text].joinedNonempty(" – "))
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
                Section("待办事项需前往学校官网办理") {
                    if !busy && todos.isEmpty { Text("暂无教务待办").foregroundStyle(.secondary) }
                    ForEach(Array(todos.enumerated()), id: \.offset) { _, item in
                        LabeledContent(item["name"].text, value: item["count"].text)
                    }
                    Link("打开教务系统", destination: School.sso)
                }
            }
        }
        .modifier(SheetTitle(title: "学期总览"))
        .task(id: "\(book.selectedID)-\(page)") {
            guard book.supports(.courses(term.id)) else { return }
            issue = ""
            busy = true
            defer { if !Task.isCancelled { busy = false } }
            do {
                switch page {
                case 0:
                    mobileCourses = model.cached(.courses(term.id))?.value["courses"].list ?? []
                    let data = try await model.academic(.courses(term.id))
                    mobileCourses = data["courses"].list
                case 1:
                    events = model.cached(.calendar(term.id))?.value["events"].list ?? []
                    events = try await model.academic(.calendar(term.id))["events"].list
                default:
                    todos = []
                    todos = try await model.academic(.todos)["todos"].list
                }
            } catch { if !Task.isCancelled { issue = error.localizedDescription } }
        }
    }

    private func switchSemester(_ id: Int) {
        if book.books[id] != nil {
            model.selectCached(id)
        } else {
            Task { await model.refresh(manual: false, semester: id) }
        }
    }
}

struct ChangesView: View {
    @Environment(AppModel.self) var model
    @Environment(\.dismiss) var dismiss
    var book: Notebook
    var body: some View {
        List {
            ForEach(book.current.changes) { item in
                Button {
                    model.selectedDay = book.current.term.closestDay(to: item.day)
                    model.mode = .day
                    dismiss()
                } label: {
                    VStack(alignment: .leading, spacing: 7) {
                        Text([item.kind, item.name].joinedNonempty()).font(.headline)
                        Text(item.detail).font(.callout).foregroundStyle(.secondary)
                    }.interactiveArea()
                }.buttonStyle(.plain)
            }
            Button("标为已读") {
                model.change({ $0.current.changes.removeAll() }, schedule: false)
                dismiss()
            }
        }.modifier(SheetTitle(title: "排课变动"))
    }
}

private struct MobileSemesterView: View {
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
        }.navigationTitle("移动教务课次").compactTitle().searchable(text: $query, prompt: "课程、代码或教师")
    }
}
