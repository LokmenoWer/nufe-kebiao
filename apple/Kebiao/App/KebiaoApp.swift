import SwiftUI
import EventKit
import AppIntents
#if os(iOS)
import BackgroundTasks
#endif

@main
struct KebiaoApp: App {
    @State private var model: AppModel

    init() {
        let model = AppModel()
        _model = State(initialValue: model)
        AppDependencyManager.shared.add(dependency: model)
        let actions = TaskWidgetActions { id in await model.completeTask(id, fromWidget: true) }
        AppDependencyManager.shared.add(dependency: actions)
    }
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
            MenuSchedule().environment(model).preferredColorScheme(model.prefs.scheme)
        }.menuBarExtraStyle(.window)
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
            .onReceive(NotificationCenter.default.publisher(for: .EKEventStoreChanged).receive(on: DispatchQueue.main)) {
                _ in
                model.planner.systemChanged(model)
            }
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
                if next == .background || next == .active { BackgroundRefresh.schedule(model) }
                #endif
            }
    }

}

#if os(macOS)
private struct ScheduleCommands: Commands {
    let model: AppModel
    var body: some Commands {
        CommandMenu("课表") {
            Group {
                Button("回到今天") { model.open(URL(string: "nufetimetable://day")!) }
                    .keyboardShortcut("t", modifiers: .command)
                Button("本周课表") {
                    model.open(URL(string: "nufetimetable://day")!); model.mode = .week
                }
                .keyboardShortcut("2", modifiers: .command)
                Divider()
                Button("上一天") { move(-1) }.keyboardShortcut(.leftArrow, modifiers: [.command, .option]).disabled(
                    !canMove(-1))
                Button("下一天") { move(1) }.keyboardShortcut(.rightArrow, modifiers: [.command, .option]).disabled(
                    !canMove(1))
                Button("上一周") { move(-7) }.keyboardShortcut(.upArrow, modifiers: [.command, .option]).disabled(!canMove(-7))
                Button("下一周") { move(7) }.keyboardShortcut(.downArrow, modifiers: [.command, .option]).disabled(!canMove(7))
                Divider()
                Button("查找课程") { model.modal = .search }.keyboardShortcut("f", modifiers: .command)
                Button("新建课程") { model.modal = .course(nil) }.keyboardShortcut("n", modifiers: .command)
                    .disabled(model.notebook == nil || model.notebook?.current.term.range != nil)
                Button("新建待办") { model.modal = .assignment(nil) }
                    .keyboardShortcut("n", modifiers: [.command, .shift]).disabled(model.notebook == nil)
                Button("待办事项") { model.modal = .tasks }
                    .keyboardShortcut("3", modifiers: .command).disabled(model.notebook == nil)
                Button("考试安排") { model.modal = .exams }.keyboardShortcut("4", modifiers: .command)
                Button("查看课表变动") { model.modal = .changes }.keyboardShortcut("5", modifiers: .command)
                Button("学期总览") { model.modal = .semester }.keyboardShortcut("6", modifiers: .command)
                Button("分享周课表") { model.modal = .shareWeek }.keyboardShortcut("s", modifiers: [.command, .shift])
                Button("刷新课表") { Task { await model.refresh() } }.keyboardShortcut("r", modifiers: .command)
                    .disabled(!model.canRefreshSchedule || model.loading)
            }.disabled(model.notebook == nil || model.modal != nil)
        }
    }
    private func canMove(_ days: Int) -> Bool {
        guard let bounds = model.notebook?.current.termBounds else { return false }
        return bounds.contains(Campus.adding(days, to: model.selectedDay))
    }
    private func move(_ days: Int) {
        guard canMove(days) else { return }
        model.tab = .schedule
        model.selectedDay = Campus.adding(days, to: model.selectedDay)
    }
}
#endif

#if os(iOS)
enum BackgroundRefresh {
    static let identifier = (Bundle.main.bundleIdentifier ?? "wiki.nufe.kebiao.apple") + ".refresh"

    @MainActor static func schedule(_ model: AppModel) {
        model.backgroundIssue = nil
        guard model.allowsSystemWrites else { return }
        BGTaskScheduler.shared.cancel(taskRequestWithIdentifier: identifier)
        guard model.prefs.background, (model.canSync && !model.requiresLogin) || model.notebook?.hasSystemSync == true
        else { return }
        let request = BGAppRefreshTaskRequest(identifier: identifier)
        request.earliestBeginDate = Date(timeIntervalSinceNow: 30 * 60)
        guard UIApplication.shared.backgroundRefreshStatus == .available else {
            model.backgroundIssue = "系统后台刷新不可用。打开应用仍会检查更新，请检查低电量模式和「设置 → 通用 → 后台 App 刷新」。"
            return
        }
        do { try BGTaskScheduler.shared.submit(request) } catch {
            model.backgroundIssue = "系统暂未接受后台刷新请求。打开应用可手动刷新，稍后将重试。"
        }
    }

    @MainActor static func perform(_ model: AppModel) async {
        model.restore()
        schedule(model)
        await model.refreshIfNeeded(background: true)
        await model.finishBackgroundUpdate()
    }
}
#endif
