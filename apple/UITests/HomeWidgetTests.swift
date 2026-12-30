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

    private func tap(
        _ item: XCUIElement, timeout: TimeInterval = 10, file: StaticString = #filePath, line: UInt = #line
    ) throws {
        guard item.waitForExistence(timeout: timeout) else {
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
        // 全新的模拟器上，系统首次登记扩展可能比打开图库晚几十秒。只给这一步留出时间。
        try tap(board.cells["南财课表"].firstMatch, timeout: 60)
        XCTAssertTrue(board.staticTexts["下一节课"].firstMatch.waitForExistence(timeout: 5))
        for _ in 0..<offset { board.swipeLeft() }
        XCTAssertTrue(board.staticTexts[title].firstMatch.waitForExistence(timeout: 5))
        let add = board.buttons.matching(NSPredicate(format: "label ENDSWITH '添加小组件'")).firstMatch
        try tap(add)
        try tap(target("完成"))
    }

    // 从考试日期筛选页添加同一时间的手动考试，再从刚出现的红块返回并删除这条测试记录。
    private func checkManualExam() throws {
        try tap(app.buttons["添加考试"])
        let title = app.textFields["考试科目"]
        try tap(title)
        title.typeText("IELTS")
        let room = app.textFields["考场"]
        try tap(room)
        room.typeText("Z1-206")
        try tap(app.buttons["保存"])
        XCTAssertTrue(app.staticTexts["近期考试 · 2 场"].firstMatch.waitForExistence(timeout: 6))
        try tap(app.buttons["完成"].firstMatch)
        device.press(.home)
        let paper = board.otherElements.matching(
            NSPredicate(format: "label CONTAINS ' · 考试 · IELTS' AND label CONTAINS 'Z1-206'")
        ).firstMatch
        XCTAssertTrue(paper.waitForExistence(timeout: 20))
        XCTAssertTrue(algebraExam.exists)
        XCTAssertTrue(paper.frame.intersection(algebraExam.frame).isEmpty)
        note("home-week-manual")
        try tap(paper.buttons.firstMatch)
        XCTAssertTrue(app.buttons["exams.clearDay"].waitForExistence(timeout: 8))
        XCTAssertTrue(app.staticTexts["近期考试 · 2 场"].firstMatch.exists)
        try tap(app.buttons["编辑"].firstMatch)
        let remove = app.buttons["删除考试"]
        if !remove.isHittable { app.swipeUp() }
        try tap(remove)
        try tap(app.buttons["删除"].firstMatch)
        XCTAssertTrue(app.staticTexts["近期考试 · 1 场"].firstMatch.waitForExistence(timeout: 6))
        try tap(app.buttons["完成"].firstMatch)
        device.press(.home)
        XCTAssertTrue(paper.waitForNonExistence(timeout: 20))
        XCTAssertTrue(algebraExam.exists)
    }

    private var algebraExam: XCUIElement {
        board.otherElements.matching(
            NSPredicate(format: "label CONTAINS ' · 考试 · 线性代数 · ' AND label CONTAINS '09:00'")
        ).firstMatch
    }

    // 示例考试总在三天后上午，与当天的第一门课部分重叠。WidgetKit 把完整朗读标签放在按钮的外层。
    private func openExamAndNeighbor() throws {
        let exam = algebraExam
        XCTAssertTrue(exam.waitForExistence(timeout: 8))
        let day = String(exam.label.prefix(2))
        let course = board.otherElements.matching(NSPredicate(format: "label BEGINSWITH %@", day + " · 第 ")).firstMatch
        XCTAssertTrue(course.waitForExistence(timeout: 6))
        XCTAssertLessThan(exam.frame.minY, course.frame.maxY)
        XCTAssertLessThan(course.frame.minY, exam.frame.maxY)
        XCTAssertLessThanOrEqual(exam.frame.intersection(course.frame).width, 1)
        try tap(exam.buttons.firstMatch)
        XCTAssertTrue(app.buttons["exams.clearDay"].waitForExistence(timeout: 8))
        let time = app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", day + " 09:00–11:00")).firstMatch
        XCTAssertTrue(time.waitForExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts["线性代数"].firstMatch.exists)
        XCTAssertTrue(app.staticTexts["近期考试 · 1 场"].firstMatch.exists)
        note("home-week-exam")
        try checkManualExam()
        app.terminate()
        try tap(course.buttons.firstMatch)
        let date = app.buttons["schedule.date"]
        XCTAssertTrue(date.waitForExistence(timeout: 8))
        XCTAssertTrue(date.label.contains(day), date.label)
        XCTAssertFalse(app.buttons["exams.clearDay"].exists)
        note("home-week-neighbor")
        device.press(.home)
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
        let inCurrent = algebraExam.exists
        if inCurrent { try openExamAndNeighbor() }
        try tap(board.buttons["下一周"].firstMatch)
        XCTAssertTrue(next.waitForExistence(timeout: 15))
        XCTAssertNotEqual(app.state, .runningForeground)
        note("home-following")
        if !inCurrent { try openExamAndNeighbor() }
        try tap(reset)
        XCTAssertTrue(current.waitForExistence(timeout: 15))
        let stats = board.otherElements.matching(NSPredicate(format: "label BEGINSWITH '周二 · 第 6–7 节 · 统计学'"))
        try tap(stats.firstMatch.buttons.firstMatch)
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
        XCTAssertTrue(app.staticTexts["近期考试 · 1 场"].firstMatch.waitForExistence(timeout: 5))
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
        try install("一周课表", offset: 3)
        XCTAssertTrue(board.buttons["回到本周"].firstMatch.waitForExistence(timeout: 15))
        note("home-week-medium")
    }
}
#endif
