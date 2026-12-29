#if os(iOS) && targetEnvironment(simulator) && NUFE_INTEGRATION_TESTS
import XCTest

/// 只在本次创建的空白模拟器中操作系统桌面，不访问主机的桌面、提醒事项或其他账户。
@MainActor
final class HomeWidgetTests: XCTestCase {
    let board = XCUIApplication(bundleIdentifier: "com.apple.springboard")
    let app = XCUIApplication()
    let device = XCUIDevice.shared

    override func setUp() async throws {
        continueAfterFailure = false
        try XCTSkipUnless(Bundle(for: Self.self).bundleIdentifier == "wiki.nufe.kebiao.qa.uitests")
        try XCTSkipUnless(
            ProcessInfo.processInfo.environment["SIMULATOR_DEVICE_NAME"]?.hasPrefix("NufeIntegrations-gallery-") == true)
    }

    private func note(_ label: String) {
        let image = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        image.name = label
        image.lifetime = .keepAlways
        add(image)
    }

    private func target(_ names: String...) -> XCUIElement {
        board.descendants(matching: .any).matching(
            NSPredicate(format: "label IN %@ OR identifier IN %@", names, names)
        ).firstMatch
    }

    private func tap(_ item: XCUIElement, file: StaticString = #filePath, line: UInt = #line) throws {
        guard item.waitForExistence(timeout: 10) else {
            note("unavailable")
            XCTFail("无法找到 \(item)", file: file, line: line)
            throw CocoaError(.fileReadUnknown)
        }
        item.tap()
    }

    // 采用简体中文的新建模拟器。在桌面图标菜单中仅选择「编辑主屏幕」。
    private func install(_ title: String, offset: Int) throws {
        device.press(.home)
        let candidates = board.icons.matching(
            NSPredicate(format: "label IN %@", ["南财课表", "文件", "Safari浏览器", "Safari", "相机", "地图", "信息"]))
        XCTAssertTrue(candidates.firstMatch.waitForExistence(timeout: 4))
        let icon = try XCTUnwrap(candidates.allElementsBoundByIndex.first(where: { $0.isHittable }))
        icon.press(forDuration: 1.1)
        try tap(target("编辑主屏幕"))
        try tap(target("编辑"))
        try tap(target("添加小组件"))
        try tap(board.cells["南财课表"].firstMatch)
        XCTAssertTrue(board.staticTexts["下一节课"].firstMatch.waitForExistence(timeout: 5))
        for _ in 0..<offset { board.swipeLeft() }
        XCTAssertTrue(board.staticTexts[title].firstMatch.waitForExistence(timeout: 5))
        let add = board.buttons.matching(NSPredicate(format: "label ENDSWITH '添加小组件'")).firstMatch
        try tap(add)
        try tap(target("完成"))
    }

    private func week() throws {
        try install("一周课表", offset: 4)
        let current = board.staticTexts["第 8 周"].firstMatch
        let next = board.staticTexts["第 9 周"].firstMatch
        let reset = board.buttons["回到本周"].firstMatch
        XCTAssertTrue(reset.waitForExistence(timeout: 16))
        if !current.exists { try tap(reset) }
        XCTAssertTrue(current.waitForExistence(timeout: 15))
        note("home-week")
        try tap(board.buttons["下一周"].firstMatch)
        XCTAssertTrue(next.waitForExistence(timeout: 15))
        XCTAssertNotEqual(app.state, .runningForeground)
        note("home-following")
        try tap(reset)
        XCTAssertTrue(current.waitForExistence(timeout: 15))
        try tap(board.buttons.matching(NSPredicate(format: "label CONTAINS '统计学'")).firstMatch)
        let date = app.buttons["schedule.date"]
        XCTAssertTrue(date.waitForExistence(timeout: 8))
        XCTAssertTrue(date.label.contains("周二"), date.label)
        note("home-course-day")
    }

    private func checklist() throws {
        try install("待办事项", offset: 9)
        let locked = target("待办尚未共享")
        XCTAssertTrue(locked.waitForExistence(timeout: 15))
        let report = "提交统计学实验报告"
        let mark = board.buttons["完成" + report].firstMatch
        let second = board.buttons["完成复习线性代数第三章"].firstMatch
        XCTAssertFalse(mark.exists)
        note("home-locked")
        try tap(locked)
        let share = app.switches["小组件显示待办"].firstMatch
        XCTAssertTrue(share.waitForExistence(timeout: 8))
        XCTAssertNotEqual(share.value as? String, "1")
        share.coordinate(withNormalizedOffset: CGVector(dx: 0.94, dy: 0.5)).tap()
        note("home-sharing")
        device.press(.home)
        XCTAssertTrue(mark.waitForExistence(timeout: 20))
        XCTAssertTrue(second.exists)
        note("home-shared")
        try tap(mark)
        XCTAssertTrue(mark.waitForNonExistence(timeout: 20))
        XCTAssertTrue(second.exists)
        note("home-finished")
        app.terminate()
        app.launch()
        try tap(app.tabBars.buttons["学业"])
        try tap(app.cells.containing(.staticText, identifier: "待办事项").firstMatch)
        try tap(app.buttons["已完成"])
        XCTAssertTrue(app.staticTexts[report].firstMatch.waitForExistence(timeout: 6))
        note("home-finished-after-relaunch")
    }

    private func exam() throws {
        try install("考试倒计时", offset: 5)
        let name = board.staticTexts["线性代数"].firstMatch
        XCTAssertTrue(name.waitForExistence(timeout: 16))
        note("home-exam")
        try tap(name)
        let date = app.buttons["exams.clearDay"]
        XCTAssertTrue(date.waitForExistence(timeout: 8))
        XCTAssertTrue(app.staticTexts["线性代数"].firstMatch.exists)
        XCTAssertFalse(app.staticTexts["统计学"].firstMatch.exists)
        note("home-exam-date")
        try tap(date)
        XCTAssertTrue(app.staticTexts["统计学"].firstMatch.waitForExistence(timeout: 5))
        try tap(app.buttons["完成"].firstMatch)
    }

    func testWidgetsOnHomeScreen() throws {
        app.launchArguments = ["-AppleLanguages", "(zh-Hans)", "-AppleLocale", "zh_CN"]
        app.launch()
        try tap(app.buttons["setup.demo"])
        XCTAssertTrue(app.buttons["schedule.date"].waitForExistence(timeout: 8))
        try week()
        try checklist()
        try exam()
        try install("下一节课", offset: 1)
        let day = board.staticTexts.matching(NSPredicate(format: "label IN %@", ["今天", "明天", "后天"])).firstMatch
        XCTAssertTrue(day.waitForExistence(timeout: 15))
        note("home-day")
        try tap(day)
        XCTAssertTrue(app.buttons["schedule.date"].waitForExistence(timeout: 8))
        note("home-day-opened")
    }
}
#endif
