#if os(iOS) && targetEnvironment(simulator) && NUFE_PLANNER_TESTS
@preconcurrency import EventKit
import XCTest

/// 仅在新建的空白模拟器运行。测试进程独立读取系统数据库，避免仅检查应用自己的同步状态。
@MainActor
class PlannerTestCase: XCTestCase {
    var app = XCUIApplication()

    fileprivate func tap(_ element: XCUIElement, file: StaticString = #filePath, line: UInt = #line) throws {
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

    fileprivate func evidence(_ name: String) {
        let frame = XCTAttachment(screenshot: app.screenshot())
        frame.name = name
        frame.lifetime = .keepAlways
        add(frame)
    }

    fileprivate func allow(_ service: String) throws {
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

    fileprivate func reminders(_ store: EKEventStore, list: EKCalendar) async throws -> [EKReminder] {
        let identifiers: [String]? = await withCheckedContinuation { result in
            _ = store.fetchReminders(matching: store.predicateForReminders(in: [list])) { rows in
                result.resume(returning: rows?.map(\.calendarItemIdentifier))
            }
        }
        return try XCTUnwrap(identifiers).map { try XCTUnwrap(store.calendarItem(withIdentifier: $0) as? EKReminder) }
    }

    fileprivate func flip(_ id: String) throws {
        let control = app.switches[id]
        XCTAssertTrue(control.waitForExistence(timeout: 8))
        if !control.isHittable { app.swipeUp() }
        control.coordinate(withNormalizedOffset: CGVector(dx: 0.94, dy: 0.5)).tap()
    }

    fileprivate func requireFixture() throws {
        continueAfterFailure = false
        try XCTSkipUnless(Bundle(for: Self.self).bundleIdentifier == "wiki.nufe.kebiao.qa.uitests")
        try XCTSkipUnless(
            ProcessInfo.processInfo.environment["SIMULATOR_DEVICE_NAME"]?.hasPrefix("NufeIntegrations-") == true)
    }
}

@MainActor
final class CalendarFirstTests: PlannerTestCase {
    func testCalendarFirstAndRefusedReminderAccess() async throws {
        try requireFixture()
        let store = EKEventStore()
        let checklist = "南财课表 · 待办"
        let agenda = "南财课表 · 课程与考试"
        XCTAssertFalse(store.calendars(for: .reminder).contains { $0.title == checklist })
        XCTAssertFalse(store.calendars(for: .event).contains { $0.title == agenda })
        app.launchArguments = ["-AppleLanguages", "(zh-Hans)", "-AppleLocale", "zh_CN"]
        app.launch()
        try tap(app.buttons["setup.demo"])
        try tap(app.tabBars.buttons["我的"])
        try tap(app.buttons["planner.settings"])
        try tap(app.buttons["planner.calendar"])
        try tap(app.buttons["继续"])
        try allow("Calendar")
        XCTAssertTrue(app.staticTexts[agenda].waitForExistence(timeout: 8))
        try tap(app.buttons["planner.refresh"])
        store.reset()
        let matching = store.calendars(for: .event).filter { $0.title == agenda }
        XCTAssertEqual(matching.count, 1)
        let calendarID = try XCTUnwrap(matching.first?.calendarIdentifier)
        let start = Date().addingTimeInterval(-86400)
        let end = start.addingTimeInterval(180 * 86400)
        let initial = store.events(matching: store.predicateForEvents(withStart: start, end: end, calendars: matching))
        let ids = Set(initial.compactMap(\.calendarItemIdentifier))
        XCTAssertGreaterThan(ids.count, 50)
        XCTAssertFalse(store.calendars(for: .reminder).contains { $0.title == checklist })

        try tap(app.buttons["planner.reminders"])
        try tap(app.buttons["继续"])
        let system = XCUIApplication(bundleIdentifier: "com.apple.springboard")
        let deny = system.buttons.matching(
            NSPredicate(
                format: "identifier == %@ OR label IN %@",
                "kTCCServiceReminders-deny-button", ["不允许", "Don’t Allow", "Don't Allow"])
        ).firstMatch
        XCTAssertTrue(deny.waitForExistence(timeout: 10))
        deny.tap()
        let issue = app.staticTexts.matching(NSPredicate(format: "label CONTAINS '完全访问' AND label CONTAINS '提醒事项'"))
            .firstMatch
        XCTAssertTrue(issue.waitForExistence(timeout: 7))
        XCTAssertTrue(app.staticTexts[agenda].exists)
        XCTAssertTrue(app.descendants(matching: .any)["planner.reminders.settings"].exists)
        evidence("permission-refused")
        store.reset()
        XCTAssertFalse(store.calendars(for: .reminder).contains { $0.title == checklist })

        app.terminate()
        app.resetAuthorizationStatus(for: .reminders)
        app.launch()
        try tap(app.tabBars.buttons["我的"])
        try tap(app.buttons["planner.settings"])
        try tap(app.buttons["planner.reminders"])
        try tap(app.buttons["继续"])
        try allow("Reminders")
        XCTAssertTrue(app.staticTexts["2 项"].waitForExistence(timeout: 8))
        try tap(app.buttons["planner.refresh"])
        XCTAssertFalse(issue.exists)
        store.reset()
        let list = try XCTUnwrap(store.calendars(for: .reminder).first { $0.title == checklist })
        let tasks = try await reminders(store, list: list)
        XCTAssertEqual(tasks.count, 2)
        let original = try XCTUnwrap(store.calendar(withIdentifier: calendarID))
        let events = store.events(matching: store.predicateForEvents(withStart: start, end: end, calendars: [original]))
        XCTAssertEqual(events.count, initial.count)
        XCTAssertEqual(Set(events.compactMap(\.calendarItemIdentifier)), ids)
        evidence("calendar-first")
        // 两项服务可能分别回报同意，但类方法的状态尚未刷新。交换授权顺序后，
        // 必须仍然是同一清单、同一日历和相同事件，不能靠重建去解决状态问题。
        let originalListID = list.calendarIdentifier
        let originalTaskIDs = Set(tasks.map(\.calendarItemIdentifier))
        for order in [["reminders", "calendar"], ["calendar", "reminders"]] {
            app.terminate()
            app.resetAuthorizationStatus(for: .reminders)
            app.resetAuthorizationStatus(for: .calendar)
            app.launch()
            try tap(app.tabBars.buttons["我的"])
            try tap(app.buttons["planner.settings"])
            for mode in order {
                let request = app.buttons["planner." + mode + ".request"]
                try tap(request)
                try allow(mode == "calendar" ? "Calendar" : "Reminders")
                XCTAssertTrue(request.waitForNonExistence(timeout: 7))
            }
            try tap(app.buttons["planner.refresh"])
            XCTAssertFalse(issue.exists)
            XCTAssertFalse(app.staticTexts.matching(NSPredicate(format: "label CONTAINS '暂未找到可写'")).firstMatch.exists)
            store.reset()
            let writable = try XCTUnwrap(store.calendar(withIdentifier: calendarID))
            let all = store.events(matching: store.predicateForEvents(withStart: start, end: end, calendars: [writable]))
            XCTAssertEqual(ids, Set(all.compactMap(\.calendarItemIdentifier)))
            let verify = try XCTUnwrap(store.calendar(withIdentifier: originalListID))
            let updated = try await reminders(store, list: verify)
            XCTAssertEqual(Set(updated.map(\.calendarItemIdentifier)), originalTaskIDs)
            XCTAssertEqual(store.calendars(for: .reminder).filter { $0.title.hasPrefix(checklist) }.count, 1)
            XCTAssertEqual(store.calendars(for: .event).filter { $0.title.hasPrefix(agenda) }.count, 1)
        }
    }
}

@MainActor
final class NotificationDeliveryTests: PlannerTestCase {
    private func captureScreen(_ name: String) {
        let shot = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        shot.name = name
        shot.lifetime = .keepAlways
        add(shot)
    }

    /// 用系统横幅执行真实操作，避免直接调用应用内部的回调而绕过通知授权、冷启动和路由。
    private func banner(_ name: String, timeout: TimeInterval) async throws -> XCUIElement {
        let system = XCUIApplication(bundleIdentifier: "com.apple.springboard")
        let item = system.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS %@", name)).firstMatch
        guard item.waitForExistence(timeout: timeout) else {
            captureScreen("notification-missing")
            XCTFail("系统未展示「\(name)」的通知横幅")
            throw CocoaError(.fileReadUnknown)
        }
        try await Task.sleep(for: .milliseconds(460))
        return item
    }

    func testCompleteAndOpenFromBanners() async throws {
        try requireFixture()
        app.launchArguments = ["-AppleLanguages", "(zh-Hans)", "-AppleLocale", "zh_CN", "-NotificationDeliveryFixture"]
        app.launch()
        try tap(app.buttons["setup.demo"])
        try tap(app.tabBars.buttons["我的"])
        try tap(app.buttons["alerts.settings"])
        try tap(app.buttons["申请通知权限"])
        let system = XCUIApplication(bundleIdentifier: "com.apple.springboard")
        let approve = system.alerts.buttons.matching(NSPredicate(format: "label IN %@", ["允许", "Allow"])).firstMatch
        guard approve.waitForExistence(timeout: 18) else {
            captureScreen("notification-permission")
            return XCTFail("未收到系统通知授权弹窗")
        }
        approve.tap()
        try tap(app.buttons["alerts.queue"])
        let two = app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", "2 / 60")).firstMatch
        guard two.waitForExistence(timeout: 24) else {
            captureScreen("notification-queue")
            return XCTFail("系统队列未确认两条待办提醒")
        }
        captureScreen("notification-scheduled")
        app.terminate()

        let first = try await banner("复核实验数据", timeout: 60)
        captureScreen("notification-banner")
        first.press(forDuration: 1.2)
        let done = system.buttons["标为完成"].firstMatch
        XCTAssertTrue(done.waitForExistence(timeout: 5))
        captureScreen("notification-expand")
        done.tap()
        XCTAssertTrue(done.waitForNonExistence(timeout: 5))

        let second = try await banner("请带教材", timeout: 55)
        captureScreen("notification-second")
        second.tap()
        let title = app.textFields["task.title"]
        XCTAssertTrue(title.waitForExistence(timeout: 12))
        XCTAssertEqual(title.value as? String, "请带教材")
        captureScreen("notification-edit")

        app.terminate()
        app.launch()
        try tap(app.tabBars.buttons["学业"])
        try tap(app.cells.containing(.staticText, identifier: "待办事项").firstMatch)
        try tap(app.buttons["已完成"])
        XCTAssertTrue(app.staticTexts["复核实验数据"].firstMatch.waitForExistence(timeout: 7))
        XCTAssertFalse(app.staticTexts["请带教材"].firstMatch.exists)
        captureScreen("notification-done")
    }
}

@MainActor
final class SystemSyncTests: PlannerTestCase {
    func testLocalNotificationQueueAndPrivacy() async throws {
        try requireFixture()
        app.launchArguments = ["-AppleLanguages", "(zh-Hans)", "-AppleLocale", "zh_CN"]
        app.launch()
        let fresh = app.buttons["setup.demo"].waitForExistence(timeout: 2)
        if fresh { try tap(app.buttons["setup.demo"]) }
        try tap(app.tabBars.buttons["我的"])
        try tap(app.buttons["alerts.settings"])
        try flip("alerts.lessons")
        let system = XCUIApplication(bundleIdentifier: "com.apple.springboard")
        let approve = system.alerts.buttons.matching(NSPredicate(format: "label IN %@", ["允许", "Allow"])).firstMatch
        guard approve.waitForExistence(timeout: 18) else { return XCTFail("没有收到通知授权请求") }
        approve.tap()
        let queue = app.buttons["alerts.queue"]
        XCTAssertTrue(queue.waitForExistence(timeout: 6))
        try flip("alerts.private")
        try tap(queue)
        XCTAssertTrue(
            app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", "60 / 60")).firstMatch.waitForExistence(
                timeout: 40))
        let generic = app.buttons.matching(NSPredicate(format: "label CONTAINS %@", "有一项安排即将开始")).firstMatch
        XCTAssertTrue(generic.waitForExistence(timeout: 6))
        let details = app.buttons.matching(NSPredicate(format: "label CONTAINS %@", "分钟后上课")).firstMatch
        XCTAssertFalse(details.exists)
        evidence("local-queue")
        try tap(app.navigationBars.buttons.firstMatch)
        try flip("alerts.private")
        try tap(queue)
        XCTAssertTrue(details.waitForExistence(timeout: 8))
        XCTAssertFalse(generic.exists)
        XCTAssertTrue(app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", "60 / 60")).firstMatch.exists)
        evidence("local-queue-visible")
        try tap(app.navigationBars.buttons.firstMatch)
        try flip("alerts.private")
        try tap(queue)
        XCTAssertTrue(generic.waitForExistence(timeout: 8))
        XCTAssertFalse(details.exists)
        try tap(app.navigationBars.buttons.firstMatch)
        try flip("alerts.lessons")
        try tap(queue)
        XCTAssertTrue(
            app.staticTexts.matching(
                NSPredicate(format: "label CONTAINS %@ AND NOT label CONTAINS %@", "0 / 60", "60 / 60")
            ).firstMatch.waitForExistence(timeout: 7))
        // 可单独运行，也可衔接完整的系统联动用例。按独立进程读到的系统闹钟核对，
        // 避免把有课表但尚未连接系统的情况误当成已连接。
        let store = EKEventStore()
        var linkedAlarm = false
        if let list = store.calendars(for: .reminder).first(where: { $0.title == "南财课表 · 待办" }) {
            let tasks = try await reminders(store, list: list)
            linkedAlarm = tasks.contains { $0.title?.contains("v2") == true && $0.alarms?.count == 1 && !$0.isCompleted }
        }
        if !linkedAlarm {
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
        // 在键盘展开时直接保存，随后从独立 EventKit 进程核对写入结果。
        XCTAssertTrue(app.keyboards.firstMatch.waitForExistence(timeout: 6))
        title.typeText(" v2")
        XCTAssertTrue((title.value as? String)?.contains("v2") == true)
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
        try requireFixture()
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
        try checkCalendarRecovery()
        store.reset()
        let same = try XCTUnwrap(store.calendar(withIdentifier: recovered.calendarIdentifier))
        let unchanged = store.events(matching: store.predicateForEvents(withStart: start, end: end, calendars: [same]))
        XCTAssertEqual(unchanged.count, synced.count)
        XCTAssertEqual(
            Set(unchanged.compactMap(\.calendarItemIdentifier)), Set(synced.compactMap(\.calendarItemIdentifier)))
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

    private func checkCalendarRecovery() throws {
        app.terminate()
        app.resetAuthorizationStatus(for: .calendar)
        app.launch()
        try tap(app.tabBars.buttons["我的"])
        try tap(app.buttons["planner.settings"])
        let notice = app.staticTexts.matching(NSPredicate(format: "label CONTAINS '完全访问' AND label CONTAINS '日历'"))
            .firstMatch
        let request = app.buttons["planner.calendar.request"]
        if !request.waitForExistence(timeout: 3) { app.swipeUp() }
        XCTAssertTrue(notice.waitForExistence(timeout: 6))
        evidence("calendar-permission-removed")
        try tap(request)
        try allow("Calendar")
        XCTAssertTrue(notice.waitForNonExistence(timeout: 8))
        XCTAssertFalse(request.exists)
        try tap(app.buttons["planner.refresh"])
        XCTAssertTrue(app.staticTexts["南财课表 · 课程与考试"].waitForExistence(timeout: 5))
        XCTAssertFalse(notice.exists)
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
        try tap(app.buttons["planner.reminders.request"])
        try allow("Reminders")
        XCTAssertTrue(app.staticTexts["3 项"].waitForExistence(timeout: 8))
        XCTAssertTrue(notice.waitForNonExistence(timeout: 6))
    }
}

/// 两次独立调用分别操作覆盖前后的 Release 应用，测试宿主只在本次创建的模拟器里读写系统数据。
@MainActor
final class LinkedUpgradeChecks: PlannerTestCase {
    private let listName = "南财课表 · 待办"
    private let agenda = "南财课表 · 课程与考试"
    private let created = "升级期间新增的系统待办"
    private let unrelated = "手工添加的活动"
    private let changedNote = "升级期间从系统添加的备注"

    override func setUp() async throws {
        try await super.setUp()
        try requireFixture()
        try XCTSkipUnless(
            ProcessInfo.processInfo.environment["SIMULATOR_DEVICE_NAME"]?.hasPrefix("NufeIntegrations-upgrade-linked-")
                == true)
        XCTAssertEqual(EKEventStore.authorizationStatus(for: .reminder), .fullAccess)
        XCTAssertEqual(EKEventStore.authorizationStatus(for: .event), .fullAccess)
        app = XCUIApplication(bundleIdentifier: "wiki.nufe.kebiao.apple")
        app.launchArguments = ["-AppleLanguages", "(zh-Hans)", "-AppleLocale", "zh_CN"]
    }

    private func destination(_ type: EKEntityType, _ name: String, in store: EKEventStore) throws -> EKCalendar {
        let matches = store.calendars(for: type).filter { $0.title.hasPrefix(name) }
        XCTAssertEqual(matches.count, 1)
        let result = try XCTUnwrap(matches.first)
        XCTAssertEqual(result.title, name)
        return result
    }

    private func identifiers(completed: Bool) async throws -> Set<String> {
        let store = EKEventStore()
        let list = try destination(.reminder, listName, in: store)
        let calendar = try destination(.event, agenda, in: store)
        let tasks = try await reminders(store, list: list)
        XCTAssertEqual(tasks.count, 3)
        let added = try XCTUnwrap(tasks.first { $0.title == created })
        XCTAssertEqual(added.isCompleted, completed)
        XCTAssertNil(added.dueDateComponents)
        let revised = try XCTUnwrap(tasks.first { $0.title == "复习线性代数第三章" })
        XCTAssertEqual(revised.notes, changedNote)
        XCTAssertEqual(revised.priority, 1)
        XCTAssertEqual(revised.alarms?.count, 1)
        XCTAssertEqual(revised.dueDateComponents?.hour, 19)
        let now = Date()
        let query = store.predicateForEvents(
            withStart: now.addingTimeInterval(-86400), end: now.addingTimeInterval(180 * 86400), calendars: [calendar])
        let events = store.events(matching: query)
        XCTAssertGreaterThan(events.count, 50)
        XCTAssertEqual(events.filter { $0.title == unrelated && $0.url == nil }.count, 1)
        XCTAssertEqual(Set(events.compactMap(\.url)).count, events.count - 1)
        XCTAssertEqual(events.filter { $0.url?.host == "exams" }.count, 2)
        let keys = Set(
            [list.calendarIdentifier, calendar.calendarIdentifier] + tasks.compactMap(\.calendarItemIdentifier)
                + events.compactMap(\.calendarItemIdentifier))
        XCTAssertEqual(keys.count, 2 + tasks.count + events.count)
        return keys
    }

    func testSeed() async throws {
        app.launch()
        try tap(app.buttons["setup.demo"])
        try tap(app.tabBars.buttons["我的"])
        try tap(app.buttons["planner.settings"])
        try tap(app.buttons["planner.reminders"])
        try tap(app.buttons["继续"])
        try allow("Reminders")
        XCTAssertTrue(app.staticTexts["2 项"].waitForExistence(timeout: 8))
        try tap(app.buttons["planner.calendar"])
        try tap(app.buttons["继续"])
        try allow("Calendar")
        XCTAssertTrue(app.staticTexts[agenda].waitForExistence(timeout: 8))
        try tap(app.buttons["planner.refresh"])
        evidence("linked-before")
        app.terminate()

        // 旧版退出后，通过系统改动已有任务和闹钟，再新增一项无日期任务及一条未归属应用的日程。
        let store = EKEventStore()
        let list = try destination(.reminder, listName, in: store)
        let existing = try await reminders(store, list: list)
        XCTAssertEqual(existing.count, 2)
        let task = try XCTUnwrap(existing.first { $0.title == "复习线性代数第三章" })
        task.notes = changedNote
        task.priority = 1
        let due = try XCTUnwrap(task.dueDateComponents)
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try XCTUnwrap(TimeZone(identifier: "Asia/Shanghai"))
        let date = try XCTUnwrap(calendar.date(from: due))
        task.alarms = [EKAlarm(absoluteDate: date)]
        try store.save(task, commit: true)
        let extra = EKReminder(eventStore: store)
        extra.calendar = list
        extra.title = created
        try store.save(extra, commit: true)
        let event = EKEvent(eventStore: store)
        event.calendar = try destination(.event, agenda, in: store)
        event.title = unrelated
        event.startDate = Date().addingTimeInterval(864000)
        event.endDate = event.startDate.addingTimeInterval(1800)
        try store.save(event, span: .thisEvent, commit: true)
        _ = try await identifiers(completed: false)
    }

    func testRead() async throws {
        let original = try await identifiers(completed: false)
        app.launch()
        try tap(app.tabBars.buttons["我的"])
        try tap(app.buttons["planner.settings"])
        XCTAssertTrue(app.staticTexts["3 项"].waitForExistence(timeout: 10))
        XCTAssertTrue(app.staticTexts[agenda].waitForExistence(timeout: 8))
        try tap(app.buttons["planner.refresh"])
        evidence("linked-after")
        let current = try await identifiers(completed: false)
        XCTAssertTrue(original == current, "覆盖安装后启动应用改变了系统记录的标识")
        try tap(app.tabBars.buttons["学业"])
        try tap(app.cells.containing(.staticText, identifier: "待办事项").firstMatch)
        XCTAssertTrue(app.staticTexts[changedNote].waitForExistence(timeout: 6))
        let toggle = app.buttons.matching(NSPredicate(format: "value == %@ AND label == '标为完成'", created)).firstMatch
        XCTAssertTrue(toggle.waitForExistence(timeout: 6))
        evidence("linked-imported")
        try tap(toggle)
        XCTAssertTrue(toggle.waitForNonExistence(timeout: 5))
        try tap(app.buttons["planner.settings"])
        try tap(app.buttons["planner.refresh"])
        let saved = try await identifiers(completed: true)
        XCTAssertTrue(original == saved, "写回完成状态时替换了系统记录")
        app.terminate()
        app.launch()
        try tap(app.tabBars.buttons["学业"])
        try tap(app.cells.containing(.staticText, identifier: "待办事项").firstMatch)
        try tap(app.buttons["已完成"])
        // 无日期且没有备注的行会合并标题。核对这条待办的实际完成按钮和列表计数。
        let completed = app.buttons.matching(NSPredicate(format: "value == %@ AND label == '标为未完成'", created)).firstMatch
        XCTAssertTrue(completed.waitForExistence(timeout: 6))
        XCTAssertTrue(app.staticTexts["1 项已完成"].exists)
        evidence("linked-completed")
        app.terminate()
        let relaunched = try await identifiers(completed: true)
        XCTAssertTrue(original == relaunched, "重新启动后未能沿用旧清单和日程")
    }
}
#endif
