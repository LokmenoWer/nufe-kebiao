#if os(iOS) && targetEnvironment(simulator) && NUFE_INTEGRATION_TESTS
import XCTest

/// 独立 iPad 模拟器上的系统方向切换。
@MainActor
final class TabletChecks: XCTestCase {
    private let app = XCUIApplication()

    private func note(_ label: String) {
        let shot = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        shot.name = label
        shot.lifetime = .keepAlways
        add(shot)
    }

    private func open(_ control: XCUIElement, file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertTrue(control.waitForExistence(timeout: 8), file: file, line: line)
        control.tap()
    }

    func testRotateSelectAndPreview() throws {
        continueAfterFailure = false
        try XCTSkipUnless(Bundle(for: Self.self).bundleIdentifier == "wiki.nufe.kebiao.qa.uitests")
        try XCTSkipUnless(
            ProcessInfo.processInfo.environment["SIMULATOR_DEVICE_NAME"]?.hasPrefix("NufeIntegrations-pad-") == true)
        let device = XCUIDevice.shared
        defer { device.orientation = .portrait }
        device.orientation = .portrait
        app.launchArguments = ["-AppleLanguages", "(zh-Hans)", "-AppleLocale", "zh_CN", "-OfflinePreview"]
        app.launch()
        let date = app.buttons["schedule.date"].firstMatch
        let day = app.buttons.matching(identifier: "agenda.course").firstMatch
        let cells = app.staticTexts["节次"].firstMatch
        XCTAssertTrue(date.waitForExistence(timeout: 8))
        XCTAssertTrue(day.waitForExistence(timeout: 5))
        open(app.buttons["周课表"].firstMatch)
        XCTAssertTrue(cells.waitForExistence(timeout: 6))
        note("tablet-portrait")
        device.orientation = .landscapeLeft
        XCTAssertTrue(day.waitForExistence(timeout: 7))
        XCTAssertTrue(cells.exists)
        note("tablet-combined")
        open(app.buttons["schedule.next"].firstMatch)
        XCTAssertTrue(date.label.contains("第 9 周"))
        open(app.buttons["schedule.prev"].firstMatch)
        XCTAssertTrue(date.label.contains("第 8 周"))
        open(day)
        let tint = app.buttons["course.tint"].firstMatch
        open(tint)
        open(app.buttons["葡萄紫"].firstMatch)
        note("tablet-tint")
        open(app.buttons["tint.apply"].firstMatch)
        XCTAssertTrue(app.buttons["tint.apply"].firstMatch.waitForNonExistence(timeout: 6))
        XCTAssertEqual(tint.value as? String, "葡萄紫")
        open(app.buttons["完成"].firstMatch)
        open(app.staticTexts["我的"].firstMatch)
        let preview = app.descendants(matching: .any).matching(identifier: "widgets.preview").firstMatch
        XCTAssertTrue(app.switches["默认打开周课表"].firstMatch.waitForExistence(timeout: 7))
        if !preview.exists || !preview.isHittable { app.swipeUp() }
        open(preview)
        XCTAssertTrue(app.buttons["回到本周"].firstMatch.waitForExistence(timeout: 8))
        note("tablet-widget")
    }
}
#endif
