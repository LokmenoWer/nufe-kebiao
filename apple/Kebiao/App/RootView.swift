import SwiftUI

struct RootView: View {
    @Environment(AppModel.self) var model
    #if os(iOS)
    @Environment(\.horizontalSizeClass) private var size
    #endif
    private var wide: Bool {
        #if os(macOS)
        true
        #else
        size == .regular
        #endif
    }

    var body: some View {
        @Bindable var model = model
        Group {
            if let error = model.restoreError {
                RestoreIssue(text: error)
            } else if !model.restored {
                ProgressView("读取课表…").frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if let book = model.notebook, let agenda = model.agenda {
                if wide {
                    NavigationSplitView {
                        AppSidebar(book: book)
                    } detail: {
                        NavigationStack { page(model.tab, book: book, agenda: agenda) }
                            .id(model.tab)
                    }
                    .navigationSplitViewStyle(.balanced)
                } else {
                    TabView(selection: $model.tab) {
                        ForEach(SectionTab.allCases) { item in
                            NavigationStack { page(item, book: book, agenda: agenda) }
                                .tabItem { Label(item.rawValue, systemImage: item.symbol) }.tag(item)
                        }
                    }
                }
            } else {
                WelcomeView()
            }
        }
        .id(model.notebook?.id)
        .sheet(item: $model.modal) { item in
            if let book = model.notebook, let agenda = model.agenda {
                ModalScreen(item: item, book: book, agenda: agenda)
                    .preferredColorScheme(model.prefs.scheme)
            }
        }
        .alert("南财课表", isPresented: Binding(get: { model.alert != nil }, set: { if !$0 { model.alert = nil } })) {
            Button("好") { model.alert = nil }
        } message: {
            Text(model.alert ?? "")
        }
    }

    @ViewBuilder private func page(_ tab: SectionTab, book: Notebook, agenda: Agenda) -> some View {
        switch tab {
        case .schedule: ScheduleView(agenda: agenda, book: book)
        case .study: StudyView(book: book)
        case .account: MineView(book: book)
        }
    }
}

private struct AppSidebar: View {
    @Environment(AppModel.self) var model
    let book: Notebook

    var body: some View {
        @Bindable var model = model
        List(selection: Binding<SectionTab?>(get: { model.tab }, set: { if let value = $0 { model.tab = value } })) {
            Section {
                ForEach(SectionTab.allCases) { item in
                    Label(item.rawValue, systemImage: item.symbol).tag(item)
                }
            }
            Section("常用功能") {
                sideButton("学期总览", "books.vertical", .semester)
                sideButton("考试安排", "pencil.and.list.clipboard", .exams)
                sideButton("待办事项", "checklist", .tasks)
                    .badge(book.assignments.filter { !$0.done }.count)
                sideButton("通知与提醒", "bell", .reminders)
            }
        }
        .listStyle(.sidebar)
        .navigationTitle("南财课表")
        .navigationSplitViewColumnWidth(min: 178, ideal: 206, max: 260)
        .safeAreaInset(edge: .bottom) {
            Button {
                model.tab = .account
            } label: {
                HStack(spacing: 10) {
                    Image(systemName: "person.crop.circle.fill").font(.title).foregroundStyle(.secondary)
                    VStack(alignment: .leading, spacing: 4) {
                        Text(book.student.name.or(book.kind.rawValue)).font(.headline).lineLimit(1)
                        Text(model.requiresLogin ? "需要登录" : book.current.term.name).font(.caption).foregroundStyle(
                            .secondary)
                    }
                    Spacer(minLength: 0)
                }.padding()
            }.buttonStyle(.plain)
        }
    }

    private func sideButton(_ title: String, _ symbol: String, _ modal: Modal) -> some View {
        Button {
            model.modal = modal
        } label: {
            Label(title, systemImage: symbol).interactiveArea()
        }.buttonStyle(.plain)
    }
}

private struct RestoreIssue: View {
    @Environment(AppModel.self) var model
    @State private var confirm = false
    let text: String
    var body: some View {
        ContentUnavailableView {
            Label("未能读取本机课表", systemImage: "lock.trianglebadge.exclamationmark")
        } description: {
            Text(text)
        } actions: {
            Button("重试") { model.restore() }
            Button("清除本机数据", role: .destructive) { confirm = true }
        }.confirmationDialog("清除所有本机课表和账户信息？", isPresented: $confirm, titleVisibility: .visible) {
            Button("全部清除", role: .destructive) { model.erase() }
        }
    }
}

struct ModalScreen: View {
    @Environment(AppModel.self) var model
    let item: Modal
    let book: Notebook
    let agenda: Agenda

    var body: some View {
        NavigationStack {
            switch item {
            case .meeting(let meeting): CourseDetail(meeting: meeting, agenda: agenda)
            case .course(let value): CourseEditor(value: value, agenda: agenda)
            case .assignment(let value): TaskEditor(value: value)
            case .exam(let value): ExamEditor(value: value)
            case .dates: DateNavigator(agenda: agenda)
            case .search: CourseSearch(agenda: agenda)
            case .shareWeek: WeekSharing(agenda: agenda, date: model.selectedDay)
            case .semester: SemesterView(book: book)
            case .changes: ChangesView(book: book)
            case .backup: BackupCenter().toolbar { CloseSheet() }
            case .connect: WelcomeView(reconnect: true).toolbar { CloseSheet(title: "取消") }
            case .grades: GradesView(book: book).toolbar { CloseSheet() }
            case .notices: NoticesView().toolbar { CloseSheet() }
            case .program: ProgramView().toolbar { CloseSheet() }
            case .selection: SelectionView().toolbar { CloseSheet() }
            case .exams: ExamsView(book: book).toolbar { CloseSheet() }
            case .examsOn(let day): ExamsView(book: book, day: day).toolbar { CloseSheet() }
            case .tasks: TasksView(book: book).toolbar { CloseSheet() }
            case .reminders: ReminderSettings().toolbar { CloseSheet() }
            case .widgets(let panel):
                WidgetPreview(book: book, expired: model.requiresLogin, panel: panel).toolbar { CloseSheet() }
            }
        }
        .modalSize(width: 570, height: 660)
    }
}
