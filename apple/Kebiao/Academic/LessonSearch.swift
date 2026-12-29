import SwiftUI

struct LessonSearch: View {
    let semester: Semester
    @State private var text = ""
    @State private var match = LessonSearchKey.name
    @State private var available = false
    @State private var avoid = false
    @Environment(AppModel.self) var model

    var body: some View {
        Form {
            Section {
                if model.school != nil {
                    Picker("检索方式", selection: $match) {
                        Text("课程名称").tag(LessonSearchKey.name)
                        Text("课程代码").tag(LessonSearchKey.courseCode)
                        Text("教学班号").tag(LessonSearchKey.code)
                        Text("任课教师").tag(LessonSearchKey.teacher(0))
                    }
                }
                TextField(model.web != nil ? "课程名、代码、教学班号或教师" : "输入检索内容", text: $text)
                    .autocorrectionDisabled().accessibilityIdentifier("lessons.keyword")
                Toggle("只看有余量的课", isOn: $available)
                Toggle("只看与课表不冲突的课", isOn: $avoid)
            } header: {
                Text(semester.name)
            } footer: {
                Text("按已知周次、节次和本机课程、考试核对。只看无冲突时会跳过时间不完整的教学班，只看有余量时会跳过余量未知的班。")
            }
            NavigationLink {
                if case .teacher = match {
                    AcademicList(request: .teachers(text.trimmed)) { data in
                        Section("选择任课教师") {
                            RecordRows(data["teachers"].list, empty: "未找到教师，请尝试完整姓名") { row in
                                if let id = row["id"].int {
                                    NavigationLink([row["name"].text, row["department"].text].joinedNonempty()) {
                                        results(.teacher(id))
                                    }
                                }
                            }
                        }
                    }.navigationTitle("教师查询").compactTitle()
                } else {
                    results(match)
                }
            } label: {
                Label("查询开课", systemImage: "magnifyingglass").foregroundStyle(Color.brand)
            }.disabled(text.trimmed.count > 80 || (match != .name && text.trimmed.isEmpty))
            if text.trimmed.count > 80 { Text("关键词请控制在 80 个字符以内。").foregroundStyle(.orange) }
        }.formStyle(.grouped).navigationTitle("全校开课").compactTitle()
    }

    private func results(_ key: LessonSearchKey) -> some View {
        LessonResults(semester: semester, keyword: text.trimmed, key: key, available: available, avoid: avoid)
    }
}

private struct LessonResults: View {
    @Environment(AppModel.self) private var model
    let semester: Semester
    let keyword: String
    let key: LessonSearchKey
    @State var available: Bool
    @State var avoid: Bool
    @State private var day = 0
    @State private var filter = ""
    @State private var page = 1
    @State private var matches: [LessonMatch] = []
    @State private var loaded: JSON?
    @State private var parsing: Task<Void, Never>?

    var body: some View {
        AcademicList(
            request: .lessons(semester.id, keyword, false, false, page: page, match: key), onValue: analyse,
            controls: {
                if page > 1 {
                    Button("返回第 \(page-1) 页", systemImage: "chevron.backward") { page -= 1 }
                }
            }
        ) { data in
            Section {
                Toggle("只看有余量", isOn: $available)
                Toggle("排除冲突和时间不明", isOn: $avoid)
                Picker("上课日", selection: $day) {
                    Text("不限").tag(0)
                    ForEach(1...7, id: \.self) { index in Text("周" + Campus.weekdays[index - 1]).tag(index) }
                }
                if model.school != nil {
                    Text("第 \(page) 页" + (data["total"].int.map { " · 共 \($0) 个教学班" } ?? "")).font(.caption)
                        .foregroundStyle(.secondary)
                } else if data["lessons"].list.count >= 100 || data["truncated"].yes {
                    NoteBox(message: "服务按关键词返回有限条记录，建议缩小检索范围以免遗漏。")
                }
            }
            if loaded == data {
                let rows = matches.filter { $0.matches(filter, day: day, available: available, avoid: avoid) }
                Section {
                    if rows.isEmpty {
                        Text(matches.isEmpty ? "未查到教学班" : "当前筛选没有匹配的教学班").foregroundStyle(.secondary)
                        if !matches.isEmpty {
                            Button("清除本页筛选") {
                                filter = ""; day = 0; avoid = false; available = false
                            }
                        }
                    }
                    ForEach(Array(rows.enumerated()), id: \.offset) { _, match in
                        NavigationLink {
                            LessonDetail(lesson: match, semester: semester)
                        } label: {
                            LessonRecord(row: match.record)
                        }
                    }
                } header: {
                    Text("本页符合条件 \(rows.count) / \(matches.count) 个教学班")
                } footer: {
                    Text("冲突依据当前课表和排课文字判断。实际余量、冲突和修读资格以教务结果为准。")
                }
            } else {
                ProgressView("核对排课时间…")
            }
            if model.school != nil && (data["has_more"].yes || page > 1) {
                HStack {
                    Button("上一页") { page -= 1 }.disabled(page <= 1)
                    Spacer()
                    Button("下一页") { page += 1 }.disabled(!data["has_more"].yes || page >= 1000)
                }.buttonStyle(.borderless)
            }
        }.navigationTitle(keyword.or("开课列表")).compactTitle()
            .searchable(text: $filter, prompt: "本页筛选教师、学院、课程或地点")
            .onChange(of: model.notebook?.current.additions) { _, _ in if let loaded { analyse(loaded) } }
            .onChange(of: model.notebook?.exams) { _, _ in if let loaded { analyse(loaded) } }
            .onDisappear { parsing?.cancel() }
    }

    private func analyse(_ data: JSON) {
        guard let book = model.notebook, let base = book.books[semester.id] else { return }
        parsing?.cancel()
        var term = base.term
        term.courses.append(contentsOf: base.additions)
        let times = CampusPeriod.list(options: model.cached(.roomOptions)?.value, courses: term.courses)
        let exams = book.exams
        parsing = Task {
            let job = Task.detached(priority: .userInitiated) { [term] in
                var lessons = [LessonMatch]()
                for row in data["lessons"].list {
                    if Task.isCancelled { break }
                    lessons.append(LessonMatch(row, term: term, periods: times, exams: exams))
                }
                return lessons
            }
            let values = await withTaskCancellationHandler {
                await job.value
            } onCancel: {
                job.cancel()
            }
            guard !Task.isCancelled else { return }
            matches = values
            loaded = data
        }
    }
}

private struct LessonDetail: View {
    @Environment(AppModel.self) private var model
    let lesson: LessonMatch
    let semester: Semester
    @State private var draft: Course?

    var body: some View {
        let row = lesson.record
        let periods = row["periods"]
        List {
            Section { LessonRecord(row: row) }
            Section("教学班信息") {
                FieldList(pairs: [
                    ("学期", semester.name), ("教学班号", row["code"].text), ("课程代码", row["course_code"].text),
                    ("课程类别", row["course_type"].text), ("课程性质", row["course_property"].text),
                    ("开课单位", row["department"].text),
                    ("教学班", row["name"].text), ("总学时", periods["total"].text), ("周学时", periods["periodsPerWeek"].text),
                    ("理论", periods["theory"].text), ("实验", periods["experiment"].text), ("实践", periods["practice"].text),
                ])
            }
            if !lesson.courses.isEmpty, let term = model.agenda?.term, term.id == semester.id {
                Section {
                    ForEach(lesson.courses) { slot in
                        VStack(alignment: .leading, spacing: 6) {
                            Text("第 \(Course.weekText(slot.weeks)) 周 · 周\(Campus.weekdays[slot.weekday-1]) · \(slot.units)")
                                .font(.headline)
                            Text([slot.clock, slot.location].joinedNonempty()).font(.subheadline).foregroundStyle(
                                .secondary)
                            if slot.startUnit >= 1 && slot.endUnit <= 13 && !slot.clock.isEmpty
                                && slot.weeks.allSatisfy({ $0 <= term.weeks })
                            {
                                Button("按此时段新建本机课程", systemImage: "calendar.badge.plus") { draft = slot }.buttonStyle(
                                    .borderless)
                            }
                        }.padding(.vertical, 4)
                    }
                } header: {
                    Text("按上课时段查看")
                } footer: {
                    Text("钟点按本学期作息推算，请核对后保存。每次只添加选中的时段，不向学校提交选课。")
                }
            }
        }.navigationTitle("开课详情").compactTitle()
            .sheet(item: $draft) { slot in
                if let agenda = model.agenda {
                    NavigationStack { CourseEditor(value: nil, agenda: agenda, suggestion: slot) }.modalSize()
                }
            }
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
            if row["uncertain"].yes {
                Label("时间待核实", systemImage: "clock.badge.questionmark").font(.footnote).foregroundStyle(.orange)
            }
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
        let saved = favorites.keys.sorted { (favorites[$0] ?? "") < (favorites[$1] ?? "") }.filter { id in
            query.trimmed.isEmpty || favorites[id]?.localizedCaseInsensitiveContains(query.trimmed) == true
        }
        AcademicList(
            request: .classes(grade),
            controls: {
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

            }
        ) { data in
            let rows = data["adminclasses"].list.filter { $0.contains(query, keys: ["name", "code", "grade"]) }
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
