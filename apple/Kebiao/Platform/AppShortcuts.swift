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

struct TomorrowIntent: AppIntent {
    static let title: LocalizedStringResource = "查看明天的课"
    static let description = IntentDescription("按北京时间列出明天的课程。")
    static var authenticationPolicy: IntentAuthenticationPolicy { .requiresAuthentication }

    func perform() async throws -> some IntentResult & ReturnsValue<String> & ProvidesDialog {
        let text = resultText(.tomorrow)
        return .result(value: text, dialog: IntentDialog("\(text)"))
    }
}

struct QueryDayIntent: AppIntent {
    static let title: LocalizedStringResource = "按日期查课表"
    static let description = IntentDescription("查询指定日期的课程、时间和教室。按北京时间计算。")
    static var authenticationPolicy: IntentAuthenticationPolicy { .requiresAuthentication }
    @Parameter(title: "日期") var date: Date
    func perform() async throws -> some IntentResult & ReturnsValue<String> & ProvidesDialog {
        let text = resultText(.day(date))
        return .result(value: text, dialog: IntentDialog("\(text)"))
    }
}

struct ThisWeekIntent: AppIntent {
    static let title: LocalizedStringResource = "本周课程概览"
    static let description = IntentDescription("按天统计本周的上课次数。")
    static var authenticationPolicy: IntentAuthenticationPolicy { .requiresAuthentication }

    func perform() async throws -> some IntentResult & ReturnsValue<String> & ProvidesDialog {
        let text = resultText(.thisWeek)
        return .result(value: text, dialog: IntentDialog("\(text)"))
    }
}

struct ChangesIntent: AppIntent {
    static let title: LocalizedStringResource = "查看课表变动"
    static let description = IntentDescription("查看常用学期未读变动，最多列出三条，不会自动标为已读。")
    static var authenticationPolicy: IntentAuthenticationPolicy { .requiresAuthentication }

    func perform() async throws -> some IntentResult & ReturnsValue<String> & ProvidesDialog {
        let text = resultText(.changes)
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

    @Dependency private var model: AppModel
    @MainActor
    func perform() async throws -> some IntentResult & ReturnsValue<String> & ProvidesDialog {
        model.restore()
        if model.restoreError != nil { throw CampusError.invalid("请解锁后打开南财课表检查本机数据。") }
        await model.planner.refreshTasks(model)
        let warning = model.planner.problems[.reminders] != nil ? "提醒事项同步未完成，以上为本机记录。" : ""
        let text = QuickLookups.pendingTasks.describe(model.notebook) + warning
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
    @Parameter(title: "备注") var note: String?
    @Parameter(title: "到期提醒", default: false) var remind: Bool

    @MainActor
    func perform() async throws -> some IntentResult & ProvidesDialog {
        model.restore()
        guard let book = model.notebook else { throw CampusError.invalid("请先在南财课表中导入课表。") }
        let task = try Assignment.shortcut(title: titleText, note: note, due: due, remind: remind)
        let linked = book.taskList?.list.enabled == true
        if remind, !linked, !(await model.reminders.allowed()) {
            throw CampusError.invalid("请先在南财课表中开启通知权限，或关闭这个快捷指令的到期提醒。")
        }
        guard model.notebook?.id == book.id, model.change({ $0.assignments.append(task) }) else {
            throw CampusError.invalid("未能保存本机待办。")
        }
        await model.finishBackgroundUpdate()
        guard let latest = model.notebook, latest.id == book.id else { return .result(dialog: "已保存到原先的本机课表，请检查当前账号。") }
        let synced = latest.taskList?.links[task.id]?.pendingDelete == false
        var message = synced ? "已添加到南财课表和系统提醒事项。" : "已添加到南财课表。"
        if linked && !synced { message += "系统提醒事项尚未同步，请在应用中检查。" }
        if remind && !latest.confirmedTaskAlarms(at: .now).contains(where: { $0.id == task.id }) {
            let actual = await model.reminders.pending()
            if !actual.contains(where: { $0.taskID == task.id }) { message += "到期提醒尚未排入系统队列，请检查通知权限和排期。" }
        }
        return .result(dialog: IntentDialog("\(message)"))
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
            intent: TomorrowIntent(), phrases: ["用\(.applicationName)看明天的课"],
            shortTitle: "明天的课", systemImageName: "sunrise")
        AppShortcut(
            intent: QueryDayIntent(), phrases: ["用\(.applicationName)按日期查课"],
            shortTitle: "按日期查课", systemImageName: "calendar.badge.clock")
        AppShortcut(
            intent: ThisWeekIntent(), phrases: ["用\(.applicationName)查本周课程"],
            shortTitle: "本周课程", systemImageName: "calendar.day.timeline.left")
        AppShortcut(
            intent: ChangesIntent(), phrases: ["用\(.applicationName)查课表变动"],
            shortTitle: "课表变动", systemImageName: "arrow.triangle.2.circlepath")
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
