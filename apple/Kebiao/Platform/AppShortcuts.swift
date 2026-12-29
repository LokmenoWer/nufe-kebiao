import AppIntents
import Foundation

private func resultText(_ query: QuickLookups) -> String {
    do { return query.describe(try LocalStore().restore()) } catch { return "无法读取本机课表，请解锁后打开南财课表检查。" }
}

struct NextLessonIntent: AppIntent {
    static let title: LocalizedStringResource = "查看下一节课"
    static let description = IntentDescription("从本机课表查询正在进行或即将开始的课程、时间和教室。")
    static var authenticationPolicy: IntentAuthenticationPolicy { .requiresAuthentication }

    func perform() async throws -> some IntentResult & ReturnsValue<String> & ProvidesDialog {
        let text = resultText(.nextLesson)
        return .result(value: text, dialog: IntentDialog("\(text)"))
    }
}

struct TodayIntent: AppIntent {
    static let title: LocalizedStringResource = "查看今天的课"
    static let description = IntentDescription("按北京时间列出今天的课程。")
    static var authenticationPolicy: IntentAuthenticationPolicy { .requiresAuthentication }

    func perform() async throws -> some IntentResult & ReturnsValue<String> & ProvidesDialog {
        let text = resultText(.today)
        return .result(value: text, dialog: IntentDialog("\(text)"))
    }
}

struct NextExamIntent: AppIntent {
    static let title: LocalizedStringResource = "查看下一场考试"
    static let description = IntentDescription("从已同步的考试安排查询下一场考试的时间与地点。")
    static var authenticationPolicy: IntentAuthenticationPolicy { .requiresAuthentication }

    func perform() async throws -> some IntentResult & ReturnsValue<String> & ProvidesDialog {
        let text = resultText(.nextExam)
        return .result(value: text, dialog: IntentDialog("\(text)"))
    }
}

struct PendingTasksIntent: AppIntent {
    static let title: LocalizedStringResource = "查看待办事项"
    static let description = IntentDescription("查看本机待完成和逾期的数量，以及排在最前的三项。")
    static var authenticationPolicy: IntentAuthenticationPolicy { .requiresAuthentication }

    func perform() async throws -> some IntentResult & ReturnsValue<String> & ProvidesDialog {
        let text = resultText(.pendingTasks)
        return .result(value: text, dialog: IntentDialog("\(text)"))
    }
}

struct AddTaskIntent: AppIntent {
    static let title: LocalizedStringResource = "添加课表待办"
    static let description = IntentDescription("把新待办加入南财课表。已连接系统提醒事项时也会同步到专用清单。")
    static var authenticationPolicy: IntentAuthenticationPolicy { .requiresLocalDeviceAuthentication }
    @Dependency private var model: AppModel
    @Parameter(title: "事项名称") var titleText: String
    @Parameter(title: "截止时间") var due: Date?

    @MainActor
    func perform() async throws -> some IntentResult & ProvidesDialog {
        let name = titleText.trimmed
        guard !name.isEmpty else { throw CampusError.invalid("请提供待办标题。") }
        model.restore()
        guard model.notebook != nil else { throw CampusError.invalid("请先在南财课表中导入课表。") }
        let task = Assignment(
            title: name, due: due.map { Campus.at(Campus.minute($0), on: $0) } ?? Campus.day(.now),
            dateMode: due == nil ? .undated : .timed)
        guard model.change({ $0.assignments.append(task) }) else { throw CampusError.invalid("未能保存本机待办。") }
        await model.planner.refresh(model)
        return .result(dialog: "已添加到南财课表。")
    }
}

struct KebiaoShortcuts: AppShortcutsProvider {
    static var appShortcuts: [AppShortcut] {
        AppShortcut(
            intent: NextLessonIntent(),
            phrases: ["用\(.applicationName)看下一节课", "\(.applicationName)下一节课在哪里"],
            shortTitle: "下一节课", systemImageName: "clock")
        AppShortcut(
            intent: TodayIntent(),
            phrases: ["用\(.applicationName)看看今天的课", "\(.applicationName)今天有什么课"],
            shortTitle: "今天的课", systemImageName: "calendar")
        AppShortcut(
            intent: NextExamIntent(),
            phrases: ["用\(.applicationName)查下一场考试"],
            shortTitle: "下一场考试", systemImageName: "pencil.and.list.clipboard")
        AppShortcut(
            intent: PendingTasksIntent(), phrases: ["用\(.applicationName)查待办"],
            shortTitle: "待办事项", systemImageName: "checklist")
        AppShortcut(
            intent: AddTaskIntent(), phrases: ["用\(.applicationName)添加待办"],
            shortTitle: "添加待办", systemImageName: "plus.circle")
    }
}
