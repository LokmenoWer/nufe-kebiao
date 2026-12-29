#if os(iOS) && targetEnvironment(simulator) && NUFE_PLANNER_TESTS
@preconcurrency import EventKit
import XCTest

/// 仅在新建的空白模拟器运行。测试进程独立读取系统数据库，避免仅检查应用自己的同步状态。
@MainActor
final class SystemSyncTests: XCTestCase {
    let app = XCUIApplication()

    private func tap(_ element: XCUIElement, file: StaticString = #filePath, line: UInt = #line) throws {
        if !element.waitForExistence(timeout: 2) && !app.alerts.firstMatch.exists { app.swipeUp() }
        guard element.waitForExistence(timeout: 6) else {
            XCTFail("未找到 \(element)", file: file, line: line)
            throw CocoaError(.fileReadUnknown)
        }
        if !element.isHittable {
            if element.frame.midY < app.frame.minY + 110 { app.swipeDown() } else { app.swipeUp() }
        }
        if !element.isEnabled {
            let ready = XCTNSPredicateExpectation(predicate: NSPredicate(format: "enabled == true"), object: element)
            _ = XCTWaiter.wait(for: [ready], timeout: 6)
        }
        element.tap()
    }

    private func evidence(_ name: String) {
        let frame = XCTAttachment(screenshot: app.screenshot())
        frame.name = name
        frame.lifetime = .keepAlways
        add(frame)
    }

    private func allow(_ service: String) throws {
        let springboard = XCUIApplication(bundleIdentifier: "com.apple.springboard")
        let allow = springboard.buttons["kTCCService\(service)-allow-button"].firstMatch
        let appeared = allow.waitForExistence(timeout: 10)
        XCTAssertTrue(appeared, "未看到 \(service) 前台授权弹窗")
        guard appeared else { return }
        // 部分系统会分阶段展示完整授权页，确认弹窗确实消失后再操作应用。
        for _ in 0..<3 {
            if !allow.exists { return }
            allow.tap()
            if allow.waitForNonExistence(timeout: 2) { return }
        }
        XCTFail("系统授权页仍未关闭")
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
        let fresh = app.buttons["setup.demo"].waitForExistence(timeout: 2)
        if fresh { try tap(app.buttons["setup.demo"]) }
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
        if fresh {
            XCTAssertTrue(
                app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", "暂无已安排的提醒")).firstMatch.waitForExistence(
                    timeout: 6))
        } else {
            let systemAlarm = app.buttons.matching(NSPredicate(format: "label CONTAINS 'v2'")).firstMatch
            XCTAssertTrue(systemAlarm.waitForExistence(timeout: 6))
            XCTAssertFalse(generic.exists)
            evidence("system-alarm-no-duplicates")
        }
    }

    private func checkChangedTasks(_ store: EKEventStore, listName: String, original rows: [EKReminder]) async throws {
        let item = try XCTUnwrap(rows.first { $0.title == "复习线性代数第三章" })
        let identifier = item.calendarItemIdentifier
        let source = item.url
        let revised = "系统改动待办"
        try tap(app.buttons["planner.reminders"])
        XCTAssertTrue(app.buttons["恢复同步"].waitForExistence(timeout: 5))
        item.title = revised
        item.notes = "从系统修改的备注"
        item.priority = 1
        try store.save(item, commit: true)
        try tap(app.buttons["planner.reminders"])
        try tap(app.buttons["planner.reminders.details"])
        let button = app.buttons.matching(NSPredicate(format: "identifier == 'planner.task' AND label == %@", revised))
            .firstMatch
        XCTAssertTrue(button.waitForExistence(timeout: 7))
        XCTAssertEqual(button.value as? String, "已同步")
        evidence("reminder-status")
        try tap(button)
        try flip("task.alarm")
        let title = app.textFields["task.title"]
        try tap(title)
        title.typeText(" v2\n")
        XCTAssertTrue(app.keyboards.firstMatch.waitForNonExistence(timeout: 5))
        try tap(app.buttons["保存"])
        XCTAssertTrue(title.waitForNonExistence(timeout: 6))
        try tap(app.buttons["立即核对"])
        store.reset()
        let updated = try XCTUnwrap(store.calendarItem(withIdentifier: identifier) as? EKReminder)
        XCTAssertTrue(updated.title.contains("v2"))
        XCTAssertEqual(updated.notes, "从系统修改的备注")
        XCTAssertEqual(updated.priority, 1)
        XCTAssertEqual(updated.url, source)
        XCTAssertEqual(updated.alarms?.count, 1)
        XCTAssertEqual(updated.dueDateComponents?.hour, 19)
        let result = app.buttons.matching(NSPredicate(format: "identifier == 'planner.task' AND label CONTAINS 'v2'"))
            .firstMatch
        XCTAssertTrue(result.exists)
        try store.remove(updated, commit: true)
        XCTAssertTrue(result.waitForNonExistence(timeout: 10))
        try tap(app.navigationBars.buttons.firstMatch)
        try tap(app.navigationBars.buttons.firstMatch)
        try tap(app.cells.containing(.staticText, identifier: "最近删除与冲突副本").firstMatch)
        try tap(app.buttons["恢复"])
        XCTAssertTrue(app.staticTexts["没有可恢复的待办"].waitForExistence(timeout: 5))
        try tap(app.navigationBars.buttons.firstMatch)
        try tap(app.buttons["planner.settings"])
        try tap(app.buttons["planner.refresh"])
        store.reset()
        let list = try XCTUnwrap(store.calendars(for: .reminder).first { $0.title == listName })
        let restored = try await reminders(store, list: list)
        XCTAssertEqual(restored.count, 3)
        let recovered = try XCTUnwrap(restored.first { $0.title?.contains("v2") == true })
        XCTAssertEqual(recovered.url, source)
        XCTAssertEqual(recovered.alarms?.count, 1)
        try tap(app.buttons["planner.reminders.details"])
        try tap(app.buttons["planner.disconnect"])
        try tap(app.buttons["仅保留系统闹钟"])
        try tap(app.buttons["planner.recover"])
        try tap(app.buttons.matching(NSPredicate(format: "label CONTAINS %@", listName)).firstMatch)
        try tap(app.buttons["连接并合并"])
        XCTAssertTrue(app.staticTexts["3 项"].waitForExistence(timeout: 8))
        store.reset()
        let active = try XCTUnwrap(store.calendars(for: .reminder).first { $0.title == listName })
        let final = try await reminders(store, list: active)
        XCTAssertEqual(final.count, 3)
        XCTAssertEqual(final.first { $0.title?.contains("v2") == true }?.alarms?.count, 1)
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
        let listID = list.calendarIdentifier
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
        try await checkChangedTasks(store, listName: checklist, original: updated)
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
        let originalIDs = Set(events.compactMap(\.calendarItemIdentifier))
        try tap(app.buttons["planner.calendar.details"])
        XCTAssertTrue(
            app.staticTexts.matching(NSPredicate(format: "label CONTAINS '已写入'")).firstMatch.waitForExistence(timeout: 6))
        evidence("calendar-status")
        try tap(app.buttons["planner.disconnect"])
        try tap(app.buttons["断开并保留记录"])
        try tap(app.buttons["planner.calendar.recover"])
        try tap(app.buttons.matching(NSPredicate(format: "label CONTAINS '可接回'")).firstMatch)
        evidence("calendar-reconnect")
        try tap(app.buttons["确认接回"])
        XCTAssertTrue(app.staticTexts[agenda].waitForExistence(timeout: 8))
        try tap(app.buttons["planner.refresh"])
        store.reset()
        let recovered = try XCTUnwrap(store.calendars(for: .event).first { $0.title == agenda })
        let synced = store.events(matching: store.predicateForEvents(withStart: start, end: end, calendars: [recovered]))
        XCTAssertEqual(synced.count, events.count + 1)
        XCTAssertTrue(originalIDs.isSubset(of: Set(synced.compactMap(\.calendarItemIdentifier))))
        XCTAssertEqual(store.calendars(for: .event).filter { $0.title.hasPrefix(agenda) }.count, 1)
        try tap(app.buttons["移除已同步的未来日程"])
        try tap(app.buttons["移除并停止"])
        XCTAssertTrue(app.buttons["恢复同步"].waitForExistence(timeout: 8))
        store.reset()
        let current = try XCTUnwrap(store.calendars(for: .event).first { $0.title == agenda })
        let remaining = store.events(matching: store.predicateForEvents(withStart: Date(), end: end, calendars: [current]))
        XCTAssertEqual(remaining.map { $0.title ?? "" }, ["清理日历时必须保留"])
        try checkRevokedAccess()
        store.reset()
        guard let dedicated = store.calendar(withIdentifier: listID),
            dedicated.title == checklist, dedicated.allowsContentModifications
        else { return XCTFail("测试清单丢失") }
        try store.removeCalendar(dedicated, commit: true)
        let replace = app.buttons["重新建立专用清单"]
        XCTAssertTrue(replace.waitForExistence(timeout: 10))
        evidence("list-lost")
        try tap(replace)
        try tap(app.buttons["新建并重新连接"])
        XCTAssertTrue(app.staticTexts["3 项"].waitForExistence(timeout: 9))
        store.reset()
        let newList = try XCTUnwrap(store.calendars(for: .reminder).first { $0.title == checklist })
        let preserved = try await reminders(store, list: newList)
        XCTAssertEqual(preserved.count, 3)
        XCTAssertEqual(preserved.first(where: { $0.title?.contains("v2") == true })?.alarms?.count, 1)
    }

    private func checkRevokedAccess() throws {
        app.terminate()
        app.resetAuthorizationStatus(for: .reminders)
        app.launch()
        try tap(app.tabBars.buttons["我的"])
        try tap(app.buttons["planner.settings"])
        let notice = app.staticTexts.matching(NSPredicate(format: "label CONTAINS '完全访问'")).firstMatch
        XCTAssertTrue(notice.waitForExistence(timeout: 8))
        evidence("permission-removed")
        try tap(app.buttons["planner.reminders.details"])
        XCTAssertTrue(
            app.buttons.matching(NSPredicate(format: "label CONTAINS 'v2'")).firstMatch.waitForExistence(timeout: 5))
        try tap(app.navigationBars.buttons.firstMatch)
        try tap(app.buttons["planner.reminders"])
        try tap(app.buttons["planner.reminders"])
        try allow("Reminders")
        XCTAssertTrue(app.staticTexts["3 项"].waitForExistence(timeout: 8))
        XCTAssertTrue(notice.waitForNonExistence(timeout: 6))
    }
}
#endif
