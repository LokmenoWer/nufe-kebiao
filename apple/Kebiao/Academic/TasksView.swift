import SwiftUI

struct TasksView: View {
    @Environment(AppModel.self) private var model
    let book: Notebook
    @State private var editing: Assignment?
    @State private var deleting: Assignment?
    @State private var creating = false
    @State private var filter = Filter.pending
    @State private var query = ""
    @State private var scope = TaskScope()

    private enum Filter: String, CaseIterable {
        case pending = "待完成", today = "今天", overdue = "逾期", done = "已完成"
        func includes(_ task: Assignment, now: Date) -> Bool {
            switch self {
            case .pending: !task.done
            case .today: !task.done && task.day == Campus.day(now)
            case .overdue: task.isOverdue(at: now)
            case .done: task.done
            }
        }
    }

    var body: some View {
        TimelineView(.everyMinute) { context in
            list(model.notebook ?? book, now: context.date)
        }
        .navigationTitle("待办事项").compactTitle()
        .searchable(text: $query, prompt: "搜索待办、备注或课程")
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                TaskScopeMenu(book: model.notebook ?? book, filter: $scope)
            }
        }
        .sheet(isPresented: $creating) {
            NavigationStack {
                TaskEditor(value: nil, suggestedDay: Campus.day(.now)) { task in
                    filter = task.done ? .done : .pending
                    query = ""
                    scope = TaskScope()
                }
            }.modalSize()
        }
        .sheet(item: $editing) { task in NavigationStack { TaskEditor(value: task) }.modalSize() }
        .confirmationDialog(
            "删除这条待办？",
            isPresented: Binding(
                get: { deleting != nil }, set: { if !$0 { deleting = nil } }
            ), titleVisibility: .visible, presenting: deleting
        ) { item in
            Button("删除", role: .destructive) {
                guard model.notebook?.assignments.contains(item) == true else {
                    model.alert = "这条待办刚刚在另一端修改或移除。请核对后再删除。"
                    return
                }
                model.change { $0.removeTask(item.id) }
            }
        } message: { item in
            Text(deletionHint(model.notebook, item: item))
        }
    }

    private func list(_ book: Notebook, now: Date) -> some View {
        let needle = query.trimmed
        let tasks = book.assignments.filter { task in
            filter.includes(task, now: now) && scope.includes(task, matching: needle)
        }.sorted(by: Assignment.ordered)
        let days = Dictionary(grouping: tasks, by: { $0.day ?? .distantFuture })
        let trash = (book.removedTasks ?? []).filter { $0.date > Campus.adding(-30, to: now) }
        return List {
            Section {
                SystemIntegrationLink(tasksOnly: true)
                Button("新建待办", systemImage: "plus.circle.fill") { creating = true }
            }
            Section {
                Picker("显示", selection: $filter) {
                    ForEach(Filter.allCases, id: \.self) { kind in Text(kind.rawValue).tag(kind) }
                }.pickerStyle(.segmented)
                    .listRowInsets(EdgeInsets()).listRowBackground(Color.clear)
                if scope.active {
                    Button("清除筛选 · 当前显示 \(tasks.count) 项", systemImage: "xmark.circle") { scope = TaskScope() }
                }
                if tasks.isEmpty {
                    ContentUnavailableView(
                        (!needle.isEmpty || scope.active) ? "没有匹配的待办" : emptyTitle,
                        systemImage: needle.isEmpty && !scope.active ? "checklist" : "magnifyingglass"
                    )
                    .listRowBackground(Color.clear)
                }
            } header: {
                let pending = book.assignments.filter { !$0.done }
                let overdue = pending.filter { $0.isOverdue(at: now) }.count
                HStack {
                    if !needle.isEmpty || scope.active {
                        Text("\(tasks.count) 项符合条件")
                    } else {
                        Text(filter == .done ? "\(tasks.count) 项已完成" : "\(pending.count) 项待完成")
                    }
                    Spacer()
                    if overdue > 0 && filter != .done { Text("共 \(overdue) 项已逾期").foregroundStyle(.orange) }
                }
            }
            ForEach(days.keys.sorted(), id: \.self) { day in
                Section(
                    day == .distantFuture
                        ? "无日期" : [Campus.relative(day, now: now), Campus.weekdayText(day)].joinedNonempty()
                ) {
                    ForEach(days[day] ?? []) { task in
                        TaskRow(task: task, detail: true, now: now) { editing = task }
                            .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                                Button("删除", systemImage: "trash", role: .destructive) { deleting = task }
                                if !task.done {
                                    Button("移到明天", systemImage: "calendar.badge.clock") { moveToTomorrow(task) }.tint(
                                        .orange)
                                }
                            }
                            .contextMenu {
                                Button("编辑", systemImage: "pencil") { editing = task }
                                if !task.done {
                                    Button("移到明天", systemImage: "calendar.badge.clock") { moveToTomorrow(task) }
                                }
                                Button("删除", systemImage: "trash", role: .destructive) { deleting = task }
                            }
                    }
                }
            }
            if !trash.isEmpty {
                NavigationLink {
                    DeletedTasks()
                } label: {
                    LabeledContent {
                        Text("\(trash.count)")
                    } label: {
                        Label("最近删除与冲突副本", systemImage: "trash")
                    }
                }
            }
        }
        .refreshable { await model.planner.refresh(model) }
    }

    private var emptyTitle: String {
        switch filter {
        case .pending: "没有待完成的事项"
        case .today: "今天的待办已清空"
        case .overdue: "没有逾期待办"
        case .done: "暂无已完成的待办"
        }
    }

    private func moveToTomorrow(_ item: Assignment) {
        let next = Campus.adding(1, to: Campus.day(.now))
        model.change { book in
            guard let i = book.assignments.firstIndex(of: item), !item.done else { return }
            let current = book.assignments[i]
            book.assignments[i].due = Campus.at(Campus.minute(current.due), on: next)
            if current.timing == .undated { book.assignments[i].dateMode = .allDay }
        }
    }
}

func deletionHint(_ book: Notebook?, item: Assignment?) -> String {
    if let item, book?.taskList?.state(of: item) == .special {
        return "删除本机副本，保留系统中的重复或特殊事项。本机副本可在 30 天内恢复。"
    }
    let linked = book?.taskList != nil
    return (linked ? "下次同步也会从系统专用清单中删除。" : "") + "可在 30 天内从“最近删除与冲突副本”恢复。"
}

private struct DeletedTasks: View {
    @Environment(AppModel.self) private var model
    @State private var erasing = false
    var body: some View {
        let items = (model.notebook?.removedTasks ?? []).filter { $0.date > Campus.adding(-30, to: .now) }
        List {
            if items.isEmpty {
                ContentUnavailableView("没有可恢复的待办", systemImage: "trash")
            } else {
                Section {
                    ForEach(items) { item in
                        HStack {
                            VStack(alignment: .leading, spacing: 5) {
                                Text(item.task.title).font(.headline)
                                if !item.task.note.isEmpty {
                                    Text(item.task.note).font(.callout).foregroundStyle(.secondary)
                                }
                                let reason = item.conflict ? "冲突副本" : "已删除"
                                Text("\(reason) · \(Campus.stamp(item.date))").font(.footnote).foregroundStyle(.secondary)
                            }
                            Spacer()
                            Button("恢复") { model.change { $0.restoreTask(item.id) } }.buttonStyle(.bordered)
                        }
                    }
                } footer: {
                    Text("记录在本机保留 30 天。两端同时改同一内容时在此保存系统版。首次合并已有清单时在此保存本机版。恢复副本会生成独立的待办。")
                }
                Button("清空记录", role: .destructive) { erasing = true }
            }
        }
        .navigationTitle("最近删除与冲突副本").compactTitle()
        .confirmationDialog("永久清空这里的所有记录？", isPresented: $erasing, titleVisibility: .visible) {
            Button("清空记录", role: .destructive) { model.change { $0.removedTasks = nil } }
        }
    }
}

private struct TaskScopeMenu: View {
    let book: Notebook
    @Binding var filter: TaskScope

    private var courses: [TaskCourse] {
        var seen = Set<String>()
        return book.assignments.compactMap(\.course).filter { seen.insert($0.id).inserted }
            .sorted { ($0.name, $0.term) < ($1.name, $1.term) }
    }

    var body: some View {
        Menu {
            Picker("日期类型", selection: $filter.timing) {
                Text("全部日期").tag(nil as TaskDateMode?)
                ForEach(TaskDateMode.allCases, id: \.self) { item in Text(item.rawValue).tag(Optional(item)) }
            }
            Picker("优先级", selection: $filter.priority) {
                Text("全部优先级").tag(nil as TaskPriority?)
                ForEach(TaskPriority.allCases.reversed(), id: \.self) { item in
                    Text(item.label + "优先级").tag(Optional(item))
                }
            }
            if !courses.isEmpty || filter.courseID != nil {
                Picker("关联课程", selection: $filter.courseID) {
                    Text("全部课程").tag(nil as String?)
                    Text("未关联课程").tag(Optional(""))
                    ForEach(courses) { item in
                        let term = item.term == book.selectedID ? "" : book.books[item.term]?.term.name ?? "原学期"
                        Text([item.name, term].joinedNonempty()).tag(Optional(item.id))
                    }
                }
            }
            if filter.active {
                Button("清除筛选", systemImage: "xmark.circle") { filter = TaskScope() }
            }
        } label: {
            Label(
                "筛选待办",
                systemImage: filter.active
                    ? "line.3.horizontal.decrease.circle.fill" : "line.3.horizontal.decrease.circle")
        }
        .accessibilityIdentifier("task.filter")
    }
}
