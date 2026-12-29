#if os(iOS) && targetEnvironment(simulator) && NUFE_INTEGRATION_TESTS
import XCTest

/// 由 test-simulator.sh 在同一台临时模拟器中先后安装两个 Release 包。测试宿主始终用独立的 QA 标识。
@MainActor
final class UpgradeChecks: XCTestCase {
    private let application = XCUIApplication(bundleIdentifier: "wiki.nufe.kebiao.apple")
    private let marker = "Upgrade sample 7531"

    override func setUp() async throws {
        continueAfterFailure = false
        try XCTSkipUnless(Bundle(for: Self.self).bundleIdentifier == "wiki.nufe.kebiao.qa.uitests")
        try XCTSkipUnless(
            ProcessInfo.processInfo.environment["SIMULATOR_DEVICE_NAME"]?.hasPrefix("NufeIntegrations-upgrade-") == true)
        application.launchArguments = ["-AppleLanguages", "(zh-Hans)", "-AppleLocale", "zh_CN"]
    }

    private func tap(_ control: XCUIElement, file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertTrue(control.waitForExistence(timeout: 8), file: file, line: line)
        control.tap()
    }

    private func note(_ label: String) {
        let image = XCTAttachment(screenshot: application.screenshot())
        image.name = label
        image.lifetime = .keepAlways
        add(image)
    }

    private func tasks() {
        tap(application.tabBars.buttons["学业"])
        tap(application.cells.containing(.staticText, identifier: "待办事项").firstMatch)
    }

    private func verify(_ prefix: String) {
        application.launch()
        XCTAssertTrue(application.buttons["schedule.date"].waitForExistence(timeout: 10))
        XCTAssertTrue(application.buttons["周课表"].isSelected)
        XCTAssertTrue(application.staticTexts["节次"].firstMatch.waitForExistence(timeout: 6))
        note(prefix + "-week")
        tasks()
        let item = application.staticTexts[marker].firstMatch
        XCTAssertTrue(item.waitForExistence(timeout: 8))
        note(prefix + "-task")
    }

    func testSeed() {
        application.launch()
        tap(application.buttons["setup.demo"])
        tasks()
        tap(application.buttons["新建待办"])
        let title = application.textFields["task.title"]
        tap(title)
        title.typeText(marker + "\n")
        XCTAssertTrue(application.keyboards.firstMatch.waitForNonExistence(timeout: 6))
        tap(application.buttons["保存"])
        XCTAssertTrue(title.waitForNonExistence(timeout: 6))
        XCTAssertTrue(application.staticTexts[marker].firstMatch.waitForExistence(timeout: 6))
        tap(application.tabBars.buttons["我的"])
        let toggle = application.switches["默认打开周课表"].firstMatch
        XCTAssertTrue(toggle.waitForExistence(timeout: 8))
        if !toggle.isHittable { application.swipeUp() }
        if toggle.value as? String != "1" {
            toggle.coordinate(withNormalizedOffset: CGVector(dx: 0.94, dy: 0.5)).tap()
        }
        application.terminate()
        verify("previous")
        application.terminate()
    }

    func testRead() {
        verify("upgraded")
        tap(application.staticTexts[marker].firstMatch)
        let field = application.textFields["task.title"]
        XCTAssertTrue(field.waitForExistence(timeout: 5))
        XCTAssertEqual(field.value as? String, marker)
        tap(application.buttons["取消"])
        tap(application.buttons.matching(NSPredicate(format: "label == '标为完成' AND value == %@", marker)).firstMatch)
        application.terminate()
        application.launch()
        tasks()
        tap(application.buttons["已完成"])
        XCTAssertTrue(application.staticTexts[marker].firstMatch.waitForExistence(timeout: 6))
        note("upgraded-saved-again")
        application.terminate()
    }
}
#endif
