import SwiftUI
#if os(iOS)
import BackgroundTasks
#endif

@main
struct KebiaoApp: App {
    @State private var model = AppModel()
    #if os(macOS)
    @AppStorage("showMenuBar") private var showMenuBar = true
    #endif

    var body: some Scene {
        #if os(iOS)
        WindowGroup { AppWindow(model: model) }
            .backgroundTask(.appRefresh(BackgroundRefresh.identifier)) { [model] in
                await BackgroundRefresh.perform(model)
            }
        #else
        Window("南财课表", id: "main") {
            AppWindow(model: model).frame(minWidth: 780, minHeight: 580)
        }
        .defaultSize(width: 1160, height: 800)
        .commands { ScheduleCommands(model: model) }
        MenuBarExtra("南财课表", systemImage: "calendar", isInserted: $showMenuBar) {
            MenuSchedule().environment(model)
        }
        #endif
    }
}

private struct AppWindow: View {
    let model: AppModel
    @Environment(\.scenePhase) private var phase

    var body: some View {
        RootView()
            .environment(model)
            .environment(\.timeZone, Campus.zone)
            .environment(\.calendar, Campus.calendar)
            .environment(\.locale, Locale(identifier: "zh_CN"))
            .preferredColorScheme(model.prefs.scheme)
            .onOpenURL { model.open($0) }
            .task {
                model.restore()
                await model.refreshIfNeeded()
            }
            .onChange(of: phase) { _, next in
                if next == .active {
                    Task {
                        await LiveLessons.clear(unlessIn: model.notebook?.primary.agenda)
                        await model.refreshIfNeeded()
                    }
                }
                #if os(iOS)
                if next == .background { BackgroundRefresh.schedule(model) }
                #endif
            }
    }

}

#if os(macOS)
private struct ScheduleCommands: Commands {
    let model: AppModel
    var body: some Commands {
        CommandMenu("课表") {
            Button("回到今天") { model.open(URL(string: "nufetimetable://day")!) }
                .keyboardShortcut("t", modifiers: .command)
            Button("本周课表") {
                model.open(URL(string: "nufetimetable://day")!); model.mode = .week
            }
            .keyboardShortcut("2", modifiers: .command)
            Divider()
            Button("查找课程") { model.modal = .search }.keyboardShortcut("f", modifiers: .command)
            Button("新建课程") { model.modal = .course(nil) }.keyboardShortcut("n", modifiers: .command)
                .disabled(model.notebook == nil || model.notebook?.current.term.range != nil)
            Button("刷新课表") { Task { await model.refresh() } }.keyboardShortcut("r", modifiers: .command)
                .disabled(!model.canSync || model.loading)
        }
    }
}
#endif

#if os(iOS)
enum BackgroundRefresh {
    static let identifier = (Bundle.main.bundleIdentifier ?? "wiki.nufe.kebiao.apple") + ".refresh"

    @MainActor static func schedule(_ model: AppModel) {
        BGTaskScheduler.shared.cancel(taskRequestWithIdentifier: identifier)
        guard model.canSync, model.prefs.background, !model.requiresLogin else { return }
        let request = BGAppRefreshTaskRequest(identifier: identifier)
        request.earliestBeginDate = Date(timeIntervalSinceNow: 30 * 60)
        try? BGTaskScheduler.shared.submit(request)
    }

    @MainActor static func perform(_ model: AppModel) async {
        model.restore()
        schedule(model)
        await model.refreshIfNeeded(background: true)
    }
}
#else
private struct MenuSchedule: View {
    @Environment(AppModel.self) private var model
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        if let book = model.notebook {
            let now = Date()
            let agenda = book.primary.agenda
            Text("\(Campus.short(now)) \(Campus.weekdayText(now))  ·  \(agenda.term.label(for: now))")
            Divider()
            let upcoming = agenda.meetings.filter { ($0.end ?? .distantPast) > now }.prefix(5)
            if upcoming.isEmpty { Text("暂无后续安排") }
            ForEach(upcoming) { item in
                Button([Campus.relative(item.day), item.course.clock, item.course.name, item.course.room].joinedNonempty())
                {
                    showMain()
                    model.open(URL(string: "nufetimetable://day?date=\(Campus.ymd(item.day))")!)
                }
            }
            Divider()
        }
        Button("打开南财课表") { showMain() }
        Button("退出") { NSApp.terminate(nil) }.keyboardShortcut("q")
    }

    private func showMain() {
        openWindow(id: "main")
        NSApp.activate(ignoringOtherApps: true)
    }
}
#endif
