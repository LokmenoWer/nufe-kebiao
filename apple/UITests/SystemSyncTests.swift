#if os(iOS) && targetEnvironment(simulator) && NUFE_PLANNER_TESTS
@preconcurrency import EventKit
import XCTest

/// 仅在新建的空白模拟器运行。测试进程独立读取系统数据库，避免仅检查应用自己的同步状态。
@MainActor
final class SystemSyncTests: XCTestCase {
    let app = XCUIApplication()

    private func tap(_ element: XCUIElement, file: StaticString = #filePath, line: UInt = #line) throws {
        guard element.waitForExistence(timeout: 6) else {
            XCTFail("未找到 \(element)", file: file, line: line)
            throw CocoaError(.fileReadUnknown)
        }
        if !element.isHittable { app.swipeUp() }
        element.tap()
    }

    private func allow(_ service: String) throws {
        let springboard = XCUIApplication(bundleIdentifier: "com.apple.springboard")
        let allow = springboard.buttons["kTCCService\(service)-allow-button"].firstMatch
        let appeared = allow.waitForExistence(timeout: 10)
        XCTAssertTrue(appeared, "未看到 \(service) 前台授权弹窗")
        if appeared { allow.tap() }
    }

    private func reminders(_ store: EKEventStore, list: EKCalendar) async throws -> [EKReminder] {
        let identifiers: [String]? = await withCheckedContinuation { result in
            _ = store.fetchReminders(matching: store.predicateForReminders(in: [list])) { rows in
                result.resume(returning: rows?.map(\.calendarItemIdentifier))
            }
        }
        return try XCTUnwrap(identifiers).map { try XCTUnwrap(store.calendarItem(withIdentifier: $0) as? EKReminder) }
    }

    private func flip(_ id: String) throws {
        let control = app.switches[id]
        XCTAssertTrue(control.waitForExistence(timeout: 8))
        if !control.isHittable { app.swipeUp() }
        control.coordinate(withNormalizedOffset: CGVector(dx: 0.94, dy: 0.5)).tap()
    }

    func testLocalNotificationQueueAndPrivacy() throws {
        continueAfterFailure = false
        try XCTSkipUnless(Bundle(for: Self.self).bundleIdentifier == "wiki.nufe.kebiao.qa.uitests")
        try XCTSkipUnless(
            ProcessInfo.processInfo.environment["SIMULATOR_DEVICE_NAME"]?.hasPrefix("NufeIntegrations-") == true)
        app.launchArguments = ["-AppleLanguages", "(zh-Hans)", "-AppleLocale", "zh_CN"]
        app.launch()
        if app.buttons["setup.demo"].waitForExistence(timeout: 2) { try tap(app.buttons["setup.demo"]) }
        try tap(app.tabBars.buttons["我的"])
        try tap(app.buttons["alerts.settings"])
        try flip("alerts.lessons")
        let system = XCUIApplication(bundleIdentifier: "com.apple.springboard")
        let approve = system.alerts.buttons.matching(NSPredicate(format: "label IN %@", ["允许", "Allow"])).firstMatch
        guard approve.waitForExistence(timeout: 7) else { return XCTFail("没有收到通知授权请求") }
        approve.tap()
        let queue = app.buttons["alerts.queue"]
        XCTAssertTrue(queue.waitForExistence(timeout: 6))
        try flip("alerts.private")
        try tap(queue)
        XCTAssertTrue(
            app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", "60 / 60")).firstMatch.waitForExistence(
                timeout: 7))
        let generic = app.buttons.matching(NSPredicate(format: "label CONTAINS %@", "有一项安排即将开始")).firstMatch
        XCTAssertTrue(generic.waitForExistence(timeout: 6))
        XCTAssertFalse(app.buttons.matching(NSPredicate(format: "label CONTAINS %@", "分钟后上课")).firstMatch.exists)
        let shot = XCTAttachment(screenshot: app.screenshot())
        shot.name = "local-queue"
        shot.lifetime = .keepAlways
        add(shot)
        try tap(app.navigationBars.buttons.firstMatch)
        try flip("alerts.lessons")
        try tap(queue)
        XCTAssertTrue(
            app.staticTexts.matching(
                NSPredicate(format: "label CONTAINS %@ AND NOT label CONTAINS %@", "0 / 60", "60 / 60")
            ).firstMatch.waitForExistence(timeout: 7))
        XCTAssertTrue(
            app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", "暂无已安排的提醒")).firstMatch.waitForExistence(
                timeout: 6))
    }

    func testDedicatedListsRoundTrip() async throws {
        continueAfterFailure = false
        try XCTSkipUnless(Bundle(for: Self.self).bundleIdentifier == "wiki.nufe.kebiao.qa.uitests")
        try XCTSkipUnless(
            ProcessInfo.processInfo.environment["SIMULATOR_DEVICE_NAME"]?.hasPrefix("NufeIntegrations-") == true)
        XCTAssertEqual(EKEventStore.authorizationStatus(for: .reminder), .fullAccess)
        XCTAssertEqual(EKEventStore.authorizationStatus(for: .event), .fullAccess)
        let checklist = "南财课表 · 待办"
        let agenda = "南财课表 · 课程与考试"
        let store = EKEventStore()
        XCTAssertFalse(store.calendars(for: .reminder).contains { $0.title == checklist })
        XCTAssertFalse(store.calendars(for: .event).contains { $0.title == agenda })
        app.launchArguments = ["-AppleLanguages", "(zh-Hans)", "-AppleLocale", "zh_CN"]
        app.launch()
        try tap(app.buttons["setup.demo"])
        try tap(app.tabBars.buttons["我的"])
        try tap(app.buttons["planner.settings"])
        try tap(app.buttons["planner.reminders"])
        try tap(app.buttons["继续"])
        try allow("Reminders")
        XCTAssertTrue(app.staticTexts["2 项"].waitForExistence(timeout: 8))
        store.reset()
        let list = try XCTUnwrap(store.calendars(for: .reminder).first { $0.title == checklist })
        let original = try await reminders(store, list: list)
        XCTAssertEqual(original.count, 2)
        let report = try XCTUnwrap(original.first { $0.title == "提交统计学实验报告" })
        XCTAssertEqual(report.notes, "附上数据表和分析图。")
        XCTAssertEqual(report.dueDateComponents?.hour, 21)
        report.isCompleted = true
        try store.save(report, commit: true)
        let added = EKReminder(eventStore: store)
        added.calendar = list
        added.title = "来自系统的无日期待办"
        added.priority = 1
        try store.save(added, commit: true)
        XCTAssertTrue(app.staticTexts["3 项"].waitForExistence(timeout: 10))
        try tap(app.tabBars.buttons["学业"])
        try tap(app.cells.containing(.staticText, identifier: "待办事项").firstMatch)
        XCTAssertTrue(app.staticTexts["无日期"].waitForExistence(timeout: 5))
        XCTAssertFalse(app.staticTexts["提交统计学实验报告"].exists)
        let toggle = app.buttons.matching(NSPredicate(format: "value == %@ AND label == '标为完成'", added.title!)).firstMatch
        try tap(toggle)
        XCTAssertTrue(toggle.waitForNonExistence(timeout: 5))
        try tap(app.buttons["planner.settings"])
        try tap(app.buttons["planner.refresh"])
        store.reset()
        let revised = try XCTUnwrap(store.calendars(for: .reminder).first { $0.title == checklist })
        let updated = try await reminders(store, list: revised)
        XCTAssertEqual(updated.count, 3)
        XCTAssertTrue(updated.first { $0.title == "来自系统的无日期待办" }?.isCompleted == true)
        try tap(app.buttons["planner.calendar"])
        try tap(app.buttons["继续"])
        try allow("Calendar")
        XCTAssertTrue(app.staticTexts[agenda].waitForExistence(timeout: 8))
        try tap(app.buttons["planner.refresh"])
        store.reset()
        let calendar = try XCTUnwrap(store.calendars(for: .event).first { $0.title == agenda })
        let start = Date().addingTimeInterval(-86400)
        let end = start.addingTimeInterval(180 * 86400)
        let query = store.predicateForEvents(withStart: start, end: end, calendars: [calendar])
        let events = store.events(matching: query)
        XCTAssertGreaterThan(events.count, 50)
        XCTAssertEqual(Set(events.compactMap(\.url)).count, events.count)
        XCTAssertEqual(events.filter { $0.url?.host == "exams" }.count, 2)
        XCTAssertTrue(events.allSatisfy { ($0.notes ?? "").isEmpty })
        let unrelated = EKEvent(eventStore: store)
        unrelated.calendar = calendar
        unrelated.title = "清理日历时必须保留"
        unrelated.startDate = end.addingTimeInterval(-86400)
        unrelated.endDate = end.addingTimeInterval(-82800)
        try store.save(unrelated, span: .thisEvent, commit: true)
        try tap(app.buttons["移除已同步的未来日程"])
        try tap(app.buttons["移除并停止"])
        XCTAssertTrue(app.buttons["恢复同步"].waitForExistence(timeout: 8))
        store.reset()
        let current = try XCTUnwrap(store.calendars(for: .event).first { $0.title == agenda })
        let remaining = store.events(matching: store.predicateForEvents(withStart: Date(), end: end, calendars: [current]))
        XCTAssertEqual(remaining.map { $0.title ?? "" }, ["清理日历时必须保留"])
    }
}
#endif
