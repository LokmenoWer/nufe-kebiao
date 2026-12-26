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
    }
}
