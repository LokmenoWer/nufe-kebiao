import XCTest
#if os(iOS)
@MainActor
final class KebiaoUITests: XCTestCase {
    private var app: XCUIApplication!

    override func setUp() async throws {
        continueAfterFailure = false
        app = XCUIApplication()
    }

    private func launch(_ arguments: [String]) {
        app.launchArguments = ["-AppleLanguages", "(zh-Hans)", "-AppleLocale", "zh_CN"] + arguments
        app.launch()
    }

    private func open(_ item: XCUIElement, file: StaticString = #filePath, line: UInt = #line) {
        guard item.waitForExistence(timeout: 8) else {
            add(XCTAttachment(screenshot: app.screenshot()))
            XCTFail("找不到 \(item)", file: file, line: line)
            return
        }
        item.tap()
    }

    private func navigate(to name: String) {
        let tab = app.tabBars.buttons[name]
        if tab.exists { open(tab) } else { open(app.cells.containing(.staticText, identifier: name).firstMatch) }
    }

    private func evidence(_ name: String) {
        let value = XCTAttachment(screenshot: app.screenshot())
        value.name = name
        value.lifetime = .keepAlways
        add(value)
    }

    private func studyItem(_ title: String) {
        let item = app.cells.containing(.staticText, identifier: title).firstMatch
        if !item.waitForExistence(timeout: 2) || !item.isHittable { app.swipeUp() }
        open(item)
    }

    private func newSchedule() {
        launch(["-UITestContainer", "-ResetUITestContainer"])
        open(app.buttons["setup.manual"])
        open(app.buttons["setup.confirm"])
        XCTAssertTrue(app.buttons["setup.confirm"].waitForNonExistence(timeout: 6))
        XCTAssertTrue(app.buttons["schedule.date"].waitForExistence(timeout: 6))
    }

    func testWelcomeDemoNavigationAndCourse() {
        launch(["-WelcomePreview"])
        open(app.buttons["setup.demo"])
        open(app.buttons["schedule.next"])
        XCTAssertTrue(app.buttons["schedule.date"].label.contains("第 9 周"))
        open(app.buttons["schedule.prev"])
        open(app.buttons.matching(identifier: "agenda.course").firstMatch)
        XCTAssertTrue(app.staticTexts["上课地点"].waitForExistence(timeout: 4))
        open(app.buttons["完成"])
        open(app.buttons["周课表"])
        XCTAssertTrue(app.staticTexts["节次"].waitForExistence(timeout: 4))
        open(app.buttons["日课表"])
        open(app.buttons["schedule.search"])
        XCTAssertTrue(app.searchFields.firstMatch.waitForExistence(timeout: 5))
    }

    // 固定到示例课表第 7 周的周一，避免当前时间、考试及周末有无课程影响测试。
    private func openSampleMonday() {
        launch(["-OfflinePreview"])
        let monday = app.buttons.matching(NSPredicate(format: "label CONTAINS '周一' AND label CONTAINS '次课'"))
        open(monday.firstMatch)
        open(app.buttons["schedule.prev"])
        XCTAssertTrue(app.buttons["schedule.date"].label.contains("第 7 周"))
    }

    private func drag(_ element: XCUIElement, dx: CGFloat = 0, dy: CGFloat = 0, hold: TimeInterval = 0.08) {
        let start = element.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
        start.press(
            forDuration: hold, thenDragTo: start.withOffset(CGVector(dx: dx, dy: dy)),
            withVelocity: 650, thenHoldForDuration: 0.1)
    }

    private func assertNoDetail(file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertFalse(app.navigationBars["课程详情"].exists, file: file, line: line)
    }

    func testDayCardOnlyOpensInsideVisibleBounds() {
        openSampleMonday()
        let card = app.buttons["agenda.focus"]
        let title = app.staticTexts["周一课程"]
        let row = app.buttons.matching(identifier: "agenda.course").firstMatch
        XCTAssertTrue(title.waitForExistence(timeout: 5))
        XCTAssertLessThan(card.frame.maxY, title.frame.minY)
        title.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
        assertNoDetail()
        row.coordinate(withNormalizedOffset: .zero).withOffset(CGVector(dx: -8, dy: 28)).tap()
        assertNoDetail()
        row.coordinate(withNormalizedOffset: .zero).withOffset(CGVector(dx: 2, dy: 2)).tap()
        assertNoDetail()
        open(card)
        XCTAssertTrue(app.staticTexts["上课地点"].waitForExistence(timeout: 5))
    }

    func testDayCourseDragsChangeWeeksWithoutOpeningDetails() {
        openSampleMonday()
        let card = app.buttons["agenda.focus"]
        let row = app.buttons.matching(identifier: "agenda.course").firstMatch
        let date = app.buttons["schedule.date"]
        card.press(forDuration: 0.75)
        assertNoDetail()
        drag(row, dx: 25)
        assertNoDetail()
        XCTAssertTrue(date.label.contains("第 7 周"))
        drag(row, dx: -112)
        assertNoDetail()
        XCTAssertTrue(date.label.contains("第 8 周"))
        drag(card, dx: 112)
        assertNoDetail()
        XCTAssertTrue(date.label.contains("第 7 周"))
        open(row)
        XCTAssertTrue(app.staticTexts["上课地点"].waitForExistence(timeout: 5))
    }

    func testWeekGridIgnoresEmptySlotsAndAllowsScrolling() {
        launch(["-OfflinePreview", "-Week"])
        let cell = app.buttons.matching(NSPredicate(format: "label CONTAINS '周四' AND label CONTAINS '宏观经济学'"))
            .firstMatch
        XCTAssertTrue(cell.waitForExistence(timeout: 6))
        // 第一行卡片的圆角紧邻日期按钮，点空隙不能跳到日课表。
        cell.coordinate(withNormalizedOffset: .zero).withOffset(CGVector(dx: 1, dy: 1)).tap()
        assertNoDetail()
        XCTAssertTrue(app.staticTexts["节次"].exists)
        // 周四第一节右侧是周五的空课时。
        cell.coordinate(withNormalizedOffset: CGVector(dx: 1, dy: 0.5)).withOffset(CGVector(dx: 10, dy: 0)).tap()
        assertNoDetail()
        drag(cell, dx: 16)
        assertNoDetail()
        drag(cell, dx: -112)
        assertNoDetail()
        XCTAssertTrue(app.buttons["schedule.date"].label.contains("第 9 周"))
        let before = cell.frame.midY
        drag(cell, dy: -60, hold: 0.25)
        assertNoDetail()
        XCTAssertLessThan(cell.frame.midY, before - 10)
        open(cell)
        XCTAssertTrue(app.staticTexts["上课地点"].waitForExistence(timeout: 5))
    }

    func testShareWeekPreview() {
        launch(["-OfflinePreview"])
        open(app.buttons["schedule.add"])
        open(app.buttons["schedule.share"])
        XCTAssertTrue(app.buttons["share.save"].waitForExistence(timeout: 8))
        let privacy = app.switches["share.rooms"].firstMatch
        XCTAssertTrue(privacy.waitForExistence(timeout: 5))
        XCTAssertEqual(privacy.value as? String, "0")
        privacy.coordinate(withNormalizedOffset: CGVector(dx: 0.93, dy: 0.50)).tap()
        XCTAssertEqual(privacy.value as? String, "1")
        XCTAssertTrue(app.buttons["share.send"].exists)
        open(app.buttons["完成"])
    }

    func testLeavingDemoRequiresConfirmation() {
        launch(["-WelcomePreview"])
        open(app.buttons["setup.demo"])
        let exit = app.buttons["schedule.exitDemo"].firstMatch
        XCTAssertTrue(exit.waitForExistence(timeout: 7))
        if !exit.isHittable { app.swipeUp() }
        open(exit)
        open(app.buttons["先导出备份"].firstMatch)
        XCTAssertTrue(app.secureTextFields["backup.first"].firstMatch.waitForExistence(timeout: 6))
        open(app.buttons["完成"].firstMatch)
        XCTAssertTrue(app.buttons["schedule.date"].waitForExistence(timeout: 5))
        open(exit)
        open(app.buttons["取消"].firstMatch)
        open(exit)
        open(app.buttons["退出并清除"].firstMatch)
        XCTAssertTrue(app.buttons["setup.demo"].waitForExistence(timeout: 5))
    }

    func testCreateCoursePersistsAfterRelaunch() {
        newSchedule()
        open(app.buttons["加课"])
        let name = app.textFields["course.name"]
        open(name)
        name.typeText("SwiftUI\n")
        let room = app.textFields["course.room"]
        room.typeText("Z3-201\n")
        XCTAssertTrue(app.keyboards.firstMatch.waitForNonExistence(timeout: 5))
        open(app.buttons["course.save"])
        let course = app.buttons.matching(identifier: "agenda.course").firstMatch
        if !course.waitForExistence(timeout: 6) {
            add(XCTAttachment(screenshot: app.screenshot()))
            XCTFail("保存后没有呈现课程")
        }
        XCTAssertTrue(course.label.contains("SwiftUI"))
        app.terminate()
        launch(["-UITestContainer"])
        XCTAssertTrue(course.waitForExistence(timeout: 8))
        XCTAssertTrue(course.label.contains("Z3-201"))
        open(course)
        XCTAssertTrue(app.staticTexts["上课地点"].waitForExistence(timeout: 5))
        let delete = app.buttons["删除这门课"]
        if !delete.exists || !delete.isHittable { app.swipeUp() }
        open(delete)
        open(app.buttons["删除课程"])
        XCTAssertTrue(app.staticTexts["当天没有排课"].waitForExistence(timeout: 5))
    }

    func testSavedCourseColorAndNote() {
        newSchedule()
        open(app.buttons["加课"])
        let name = app.textFields["course.name"]
        open(name)
        name.typeText("Calculus\n")
        let room = app.textFields["course.room"]
        room.typeText("Z3-210\n")
        XCTAssertTrue(app.keyboards.firstMatch.waitForNonExistence(timeout: 5))
        open(app.buttons["course.save"])
        let course = app.buttons.matching(identifier: "agenda.course").firstMatch
        open(course)
        let color = app.buttons["course.tint"]
        XCTAssertTrue(color.waitForExistence(timeout: 6))
        let original = color.value as? String
        let chosen = original == "石墨灰" ? "葡萄紫" : "石墨灰"
        open(color)
        open(app.buttons[chosen])
        #if NUFE_DEMO_TESTS
        evidence("course-swatches")
        #endif
        open(app.buttons["tint.apply"])
        XCTAssertTrue(app.buttons["tint.apply"].waitForNonExistence(timeout: 5))
        XCTAssertEqual(color.value as? String, chosen)
        let note = app.descendants(matching: .any).matching(identifier: "course.note").firstMatch
        open(note)
        note.typeText("Bring notes")
        open(app.buttons["完成"].firstMatch)
        XCTAssertTrue(color.waitForNonExistence(timeout: 6))
        app.terminate()
        launch(["-UITestContainer"])
        open(course)
        XCTAssertTrue(color.waitForExistence(timeout: 6))
        XCTAssertEqual(color.value as? String, chosen)
        XCTAssertEqual(note.value as? String, "Bring notes")
        #if NUFE_DEMO_TESTS
        evidence("course-personal")
        #endif
        open(color)
        open(app.buttons["靛蓝"].firstMatch)
        open(app.buttons["取消"].firstMatch)
        XCTAssertTrue(app.buttons["tint.apply"].waitForNonExistence(timeout: 5))
        XCTAssertEqual(color.value as? String, chosen)
        open(app.buttons["恢复默认配色"].firstMatch)
        XCTAssertEqual(color.value as? String, original)
    }

    func testCreateAndSelectLocalTerm() {
        newSchedule()
        navigate(to: "我的")
        open(app.cells.containing(.staticText, identifier: "本机学期").firstMatch)
        open(app.buttons["term.add"])
        let name = app.textFields["term.name"]
        open(name)
        name.typeText("2027-2028")
        open(app.buttons["term.save"])
        XCTAssertTrue(app.staticTexts["2027-2028"].firstMatch.waitForExistence(timeout: 6))
        app.terminate()
        launch(["-UITestContainer"])
        XCTAssertTrue(app.buttons["schedule.date"].waitForExistence(timeout: 6))
        navigate(to: "我的")
        open(app.cells.containing(.staticText, identifier: "本机学期").firstMatch)
        XCTAssertTrue(app.staticTexts["2027-2028"].firstMatch.waitForExistence(timeout: 6))
    }

    func testGradesArePrivateByDefault() {
        launch(["-OfflinePreview", "-Study"])
        open(app.cells.containing(.staticText, identifier: "成绩中心").firstMatch)
        XCTAssertTrue(app.staticTexts["高等数学"].waitForExistence(timeout: 6))
        XCTAssertFalse(app.staticTexts["93"].exists)
        open(app.buttons["显示成绩"])
        XCTAssertTrue(app.staticTexts["93"].waitForExistence(timeout: 4))
    }

    func testDegreeProgress() {
        launch(["-OfflinePreview", "-Study"])
        open(app.cells.containing(.staticText, identifier: "毕业进度").firstMatch)
        XCTAssertTrue(app.staticTexts["尚差 6 学分"].waitForExistence(timeout: 4))
    }

    func testWidgetPreviewPagesWithoutChangingMainSchedule() throws {
        launch(["-OfflinePreview", "-Account"])
        let preview = app.buttons["widgets.preview"]
        if !preview.isHittable { app.swipeUp() }
        open(preview)
        func page(_ name: String) {
            open(app.buttons.matching(NSPredicate(format: "label == %@", name)).firstMatch)
        }
        page("回到本周")
        XCTAssertTrue(app.staticTexts.matching(identifier: "第 8 周").firstMatch.waitForExistence(timeout: 4))
        // 两张预览都必须保留示例周的 20 次课。第 3–5 节和 3–4 节同起点，但高度不同。
        let lessons = app.descendants(matching: .any).matching(
            NSPredicate(format: "label BEGINSWITH '周' AND label CONTAINS ' · 第 ' AND label CONTAINS ' 节 · '"))
        XCTAssertEqual(lessons.count, 40)
        func blocks(_ name: String) -> XCUIElementQuery {
            lessons.matching(NSPredicate(format: "label BEGINSWITH %@", name))
        }
        for index in 0...1 {
            let english = blocks("周一 · 第 3–5 节").element(boundBy: index).frame
            let algebra = blocks("周二 · 第 3–4 节").element(boundBy: index).frame
            let evening = blocks("周六 · 第 11–12 节").element(boundBy: index).frame
            XCTAssertEqual(english.minY, algebra.minY, accuracy: 1)
            XCTAssertGreaterThan(english.height, algebra.height * 1.4)
            XCTAssertGreaterThan(evening.minY, english.maxY)
            XCTAssertGreaterThan(evening.minX, algebra.maxX)
        }
        let exams = app.descendants(matching: .any).matching(
            NSPredicate(format: "label CONTAINS ' · 考试 · 线性代数 · ' AND label CONTAINS '09:00–11:00'"))
        let firstWeek = exams.count
        evidence("widget-exam-week")
        page("按时长铺满")
        XCTAssertTrue(app.buttons["按时长铺满"].isSelected)
        XCTAssertEqual(lessons.count, 40)
        XCTAssertTrue(blocks("周六 · 第 11–12 节").firstMatch.exists)
        page("按节次")
        page("下一周")
        XCTAssertTrue(app.staticTexts.matching(identifier: "第 9 周").firstMatch.waitForExistence(timeout: 4))
        // 示例考试在三天后，随当前日期落到本周或下一周。两种尺寸各出现一次。
        XCTAssertEqual(firstWeek + exams.count, 2)
        open(app.buttons["下一节课"])
        page("明天")
        XCTAssertTrue(app.buttons["明天"].isSelected)
        page("今天")
        XCTAssertTrue(app.staticTexts["中号、大号和小号"].waitForExistence(timeout: 4))
        navigate(to: "课表")
        XCTAssertTrue(app.buttons["schedule.date"].label.contains("第 8 周"))
    }

    func testManualExamAppearsInBothWeekSizesAfterRelaunch() {
        newSchedule()
        navigate(to: "学业")
        studyItem("考试安排")
        open(app.buttons["添加考试"])
        let name = app.textFields["考试科目"]
        open(name)
        name.typeText("IELTS")
        let room = app.textFields["考场"]
        open(room)
        room.typeText("Z3-201")
        let seat = app.textFields["座位号"]
        open(seat)
        seat.typeText("SECRET")
        open(app.buttons["保存"])
        XCTAssertTrue(app.staticTexts["IELTS"].firstMatch.waitForExistence(timeout: 6))
        app.terminate()
        launch(["-UITestContainer"])
        navigate(to: "我的")
        let preview = app.buttons["widgets.preview"]
        if !preview.isHittable { app.swipeUp() }
        open(preview)
        let exams = app.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS ' · 考试 · IELTS'"))
        XCTAssertTrue(exams.firstMatch.waitForExistence(timeout: 6))
        XCTAssertEqual(exams.count, 2)
        for item in exams.allElementsBoundByIndex {
            XCTAssertTrue(item.label.contains("Z3-201"), item.label)
            XCTAssertFalse(item.label.contains("SECRET"))
            XCTAssertGreaterThan(item.frame.height, 26)
        }
        evidence("widget-exam-manual")
    }

    func testExamPreviewAndFinishedLessonPreferences() {
        launch(["-OfflinePreview", "-Account"])
        let preview = app.buttons["widgets.preview"]
        if !preview.isHittable { app.swipeUp() }
        open(preview)
        let menu = app.buttons["widgets.finished"]
        XCTAssertTrue(menu.waitForExistence(timeout: 4))
        XCTAssertEqual(menu.value as? String, "变灰")
        open(menu)
        open(app.buttons["隐藏"])
        XCTAssertEqual(menu.value as? String, "隐藏")
        open(app.buttons["下一节课"])
        XCTAssertEqual(menu.value as? String, "隐藏")
        open(menu)
        open(app.buttons["保留原色"])
        XCTAssertEqual(menu.value as? String, "保留原色")
        open(app.buttons["考试倒计时"])
        XCTAssertTrue(app.staticTexts["还有 3 天"].firstMatch.waitForExistence(timeout: 4))
        XCTAssertTrue(app.staticTexts["后续考试"].firstMatch.exists)
        XCTAssertFalse(app.staticTexts.matching(NSPredicate(format: "label CONTAINS '号座'")).firstMatch.exists)
        XCTAssertFalse(menu.exists)
    }

    #if NUFE_WIDGET_TESTS
    // 只在专用测试 bundle 和共享容器中走一次真实的保存流程。
    func testWidgetWrite() throws {
        try XCTSkipUnless(Bundle(for: Self.self).bundleIdentifier == "wiki.nufe.kebiao.qa.uitests")
        launch([])
        open(app.buttons["setup.demo"])
        XCTAssertTrue(app.buttons["schedule.date"].waitForExistence(timeout: 6))
        app.terminate()
        launch([])
        XCTAssertTrue(app.buttons["schedule.date"].waitForExistence(timeout: 6))
    }

    func testWidgetErase() throws {
        try XCTSkipUnless(Bundle(for: Self.self).bundleIdentifier == "wiki.nufe.kebiao.qa.uitests")
        launch([])
        open(app.tabBars.buttons["我的"])
        app.swipeUp()
        open(app.buttons["account.exit"])
        open(app.buttons["退出并清除"])
        XCTAssertTrue(app.buttons["setup.demo"].waitForExistence(timeout: 6))
    }
    #endif

    #if NUFE_DEMO_TESTS
    private func beginDemoLogin(_ method: String, account: String = "2099105003") {
        launch(["-WelcomePreview", "-LocalDemoService"])
        open(app.buttons["setup.service"])
        let service = app.textFields["service.address"]
        XCTAssertTrue(service.waitForExistence(timeout: 6))
        XCTAssertEqual(service.value as? String, "http://127.0.0.1:8765")
        let user = app.textFields["service.username"]
        open(user)
        user.typeText(account + "\n")
        let password = app.secureTextFields["service.password"]
        password.typeText(method + "\n")
        XCTAssertTrue(app.keyboards.firstMatch.waitForNonExistence(timeout: 5))
        confirmServer()
    }

    private func enterDemoService(account: String = "2099105003") throws {
        beginDemoLogin("demo", account: account)
        XCTAssertTrue(app.buttons["schedule.date"].waitForExistence(timeout: 12))
        navigate(to: "学业")
    }

    private func confirmServer() {
        let terms = app.switches["service.terms"]
        XCTAssertTrue(terms.waitForExistence(timeout: 5))
        terms.coordinate(withNormalizedOffset: CGVector(dx: 1, dy: 0.5))
            .withOffset(CGVector(dx: -40, dy: 0)).tap()
        XCTAssertEqual(terms.value as? String, "1")
        XCTAssertTrue(app.buttons["service.login"].isEnabled)
        open(app.buttons["service.login"])
    }

    private func textContaining(_ fragment: String) -> XCUIElement {
        app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", fragment)).firstMatch
    }

    func testWidgetStyleAppliesToPreviewWithoutChangingTimetable() throws {
        launch(["-OfflinePreview", "-Account"])
        let preview = app.buttons["widgets.preview"]
        if !preview.isHittable { app.swipeUp() }
        open(preview)
        let apply = app.buttons["widgets.apply"]
        open(app.buttons["按时长铺满"])
        let toggle = app.switches["widgets.weekends"]
        XCTAssertTrue(toggle.waitForExistence(timeout: 5))
        toggle.coordinate(withNormalizedOffset: CGVector(dx: 0.91, dy: 0.5)).tap()
        let week = app.buttons["widgets.week.start"]
        open(week)
        open(app.buttons["下周"])
        XCTAssertTrue(app.staticTexts.matching(identifier: "第 9 周").firstMatch.waitForExistence(timeout: 4))
        evidence("widget-week-next")
        open(app.buttons["下一节课"])
        open(app.buttons["今天"])
        open(app.buttons["widgets.finished"])
        open(app.buttons["变灰"])
        open(apply)
        XCTAssertTrue(textContaining("隔离预览").waitForExistence(timeout: 6))
        open(app.navigationBars.buttons.firstMatch)
        open(preview)
        XCTAssertTrue(app.buttons["按时长铺满"].isSelected)
        XCTAssertEqual(toggle.value as? String, "1")
        XCTAssertTrue(app.staticTexts.matching(identifier: "第 9 周").firstMatch.waitForExistence(timeout: 4))
        open(app.buttons["下一节课"])
        XCTAssertTrue(app.buttons["今天"].isSelected)
        evidence("widget-day-fixed")
        app.swipeUp()
        XCTAssertTrue(app.staticTexts["锁屏预览"].waitForExistence(timeout: 5))
        evidence("widget-lock-preview")
        navigate(to: "课表")
        XCTAssertTrue(app.buttons["schedule.date"].label.contains("第 8 周"))
    }

    func testPendingCourseReviewAndManualSchedule() throws {
        launch(["-OfflinePreview"])
        open(app.buttons["schedule.search"])
        let add = app.buttons["pending.add"].firstMatch
        XCTAssertTrue(add.waitForExistence(timeout: 5))
        evidence("pending-schedule")
        open(app.buttons["pending.task"].firstMatch)
        let title = app.textFields["task.title"]
        XCTAssertTrue(title.waitForExistence(timeout: 5))
        XCTAssertEqual(title.value as? String, "核对创新实践的上课安排")
        XCTAssertFalse(app.switches["task.alarm"].exists)
        open(app.buttons["保存"])
        XCTAssertTrue(title.waitForNonExistence(timeout: 5))
        open(add)
        let save = app.buttons["course.save"]
        XCTAssertTrue(save.waitForExistence(timeout: 5))
        XCTAssertFalse(save.isEnabled)
        let verify = app.switches["course.verify"].firstMatch
        for _ in 0..<3 where !verify.isHittable { app.swipeUp() }
        XCTAssertTrue(verify.waitForExistence(timeout: 5))
        verify.coordinate(withNormalizedOffset: CGVector(dx: 0.93, dy: 0.5)).tap()
        XCTAssertTrue(save.isEnabled)
        evidence("pending-verified")
        open(save)
        XCTAssertTrue(app.buttons["schedule.date"].waitForExistence(timeout: 6))
        open(app.buttons["schedule.search"])
        let course = textContaining("创新实践")
        let row = app.buttons.matching(NSPredicate(format: "label CONTAINS '创新实践' AND label CONTAINS '20:10'")).firstMatch
        XCTAssertTrue(course.waitForExistence(timeout: 6))
        if !row.isHittable {
            let query = app.searchFields.firstMatch
            open(query)
            query.typeText("DEMO08.01\n")
        }
        open(row)
        XCTAssertTrue(textContaining("上课地点").waitForExistence(timeout: 5))
        evidence("pending-saved")
    }

    func testAdoptMatchedCourseKeepsNotesAndAssignments() throws {
        launch(["-OfflinePreview", "-PublishedFixture"])
        let local = app.buttons["pending.detail"].firstMatch
        XCTAssertTrue(app.navigationBars["学期总览"].waitForExistence(timeout: 6))
        for _ in 0..<4 where !local.isHittable { app.swipeUp() }
        open(local)
        let adopt = app.buttons["pending.adopt"]
        if !adopt.isHittable { app.swipeUp() }
        XCTAssertTrue(adopt.waitForExistence(timeout: 5))
        evidence("pending-compare")
        open(adopt)
        open(app.buttons["合并并移除补排"])
        XCTAssertTrue(app.buttons["schedule.date"].waitForExistence(timeout: 6))
        open(app.buttons["schedule.search"])
        let query = app.searchFields.firstMatch
        open(query)
        query.typeText("DEMO08.01\n")
        let row = app.buttons.matching(NSPredicate(format: "label CONTAINS '创新实践' AND label CONTAINS '20:10'")).firstMatch
        open(row)
        XCTAssertFalse(app.buttons["pending.adopt"].exists)
        XCTAssertTrue(textContaining("上课地点、实践中心 301").waitForExistence(timeout: 6))
        XCTAssertEqual(app.textFields["course.note"].value as? String, "带实验记录")
        let linked = textContaining("整理实践记录")
        if !linked.isHittable { app.swipeUp() }
        XCTAssertTrue(linked.waitForExistence(timeout: 6))
        evidence("pending-merged")
    }

    private func leaveAndReturn() {
        XCUIDevice.shared.press(.home)
        XCTAssertTrue(app.wait(for: .runningBackground, timeout: 8) || app.state == .runningBackgroundSuspended)
        app.activate()
        XCTAssertTrue(app.wait(for: .runningForeground, timeout: 8))
    }

    func testRosterSearchReloadAndPrivacy() throws {
        beginDemoLogin("demo", account: "2099105029")
        open(app.buttons["schedule.search"])
        let query = app.searchFields.firstMatch
        open(query)
        query.typeText("DEMO01.01\n")
        let course = app.buttons.matching(NSPredicate(format: "label CONTAINS '高等数学'")).firstMatch
        open(course)
        open(app.cells.containing(.staticText, identifier: "查看同班同学").firstMatch)
        let codes = app.switches["classmates.codes"].firstMatch
        XCTAssertTrue(codes.waitForExistence(timeout: 8))
        XCTAssertTrue(textContaining("周雨桐").exists)
        XCTAssertFalse(textContaining("00991002").exists)
        evidence("roster")
        codes.coordinate(withNormalizedOffset: CGVector(dx: 0.93, dy: 0.5)).tap()
        XCTAssertTrue(textContaining("00991002").waitForExistence(timeout: 5))
        open(app.buttons["classmates.reload"])
        XCTAssertTrue(codes.waitForExistence(timeout: 8))
        XCTAssertEqual(codes.value as? String, "0")
        XCTAssertFalse(textContaining("00991002").exists)
        open(query)
        query.typeText("00991002\n")
        XCTAssertTrue(textContaining("周雨桐").exists)
        XCTAssertFalse(textContaining("林可").exists)
        codes.coordinate(withNormalizedOffset: CGVector(dx: 0.93, dy: 0.5)).tap()
        XCTAssertTrue(textContaining("00991002").waitForExistence(timeout: 4))
        leaveAndReturn()
        XCTAssertTrue(textContaining("林可").waitForExistence(timeout: 6))
        XCTAssertFalse(textContaining("00991002").exists)
        XCTAssertEqual(codes.value as? String, "0")
        evidence("roster-return")
    }

    func testDemoNotificationPersistsReadStatus() throws {
        try enterDemoService(account: "2099105032")
        studyItem("教务通知")
        let row = app.buttons.matching(NSPredicate(format: "identifier == 'notice.row' AND label CONTAINS '期末考试安排已发布'"))
            .firstMatch
        open(row)
        if app.buttons["在教务系统标为已读"].waitForExistence(timeout: 2) {
            open(app.buttons["在教务系统标为已读"])
        }
        XCTAssertTrue(app.staticTexts["已读"].firstMatch.waitForExistence(timeout: 7))
        evidence("notice-receipt")
        open(app.buttons["完成"].firstMatch)
        open(app.buttons["刷新"].firstMatch)
        XCTAssertTrue(row.waitForExistence(timeout: 8))
        XCTAssertEqual(row.value as? String, "已读")
        open(row)
        XCTAssertTrue(app.staticTexts["已读"].firstMatch.waitForExistence(timeout: 7))
        XCTAssertFalse(app.buttons["在教务系统标为已读"].exists)
        open(app.buttons["完成"].firstMatch)
        navigate(to: "我的")
        open(app.buttons["connections.open"].firstMatch)
        let entries = app.descendants(matching: .any).matching(identifier: "connections.row")
        XCTAssertTrue(entries.firstMatch.waitForExistence(timeout: 5))
        let notice = app.descendants(matching: .any).matching(
            NSPredicate(format: "label CONTAINS '教务通知' AND identifier == 'connections.row'")
        ).firstMatch
        XCTAssertTrue(notice.waitForExistence(timeout: 5))
        XCTAssertFalse(notice.label.contains("2099105032"))
        evidence("connection-log")
        open(app.buttons["connections.clear"])
        open(app.buttons["清空记录"])
        XCTAssertTrue(textContaining("还没有连接记录").waitForExistence(timeout: 6))
    }

    func testNoticeUnreadAndTaskFromDetail() throws {
        launch(["-OfflinePreview", "-Study"])
        studyItem("教务通知")
        let unread = app.switches["notice.unread"].firstMatch
        XCTAssertTrue(unread.waitForExistence(timeout: 6))
        unread.coordinate(withNormalizedOffset: CGVector(dx: 0.94, dy: 0.5)).tap()
        let row = app.buttons["notice.row"].firstMatch
        open(row)
        open(app.buttons["在本机标为已读"].firstMatch)
        XCTAssertTrue(app.buttons["在本机标为未读"].firstMatch.waitForExistence(timeout: 6))
        evidence("notice-detail")
        open(app.buttons["notice.task"].firstMatch)
        let title = app.textFields["task.title"]
        XCTAssertTrue(title.waitForExistence(timeout: 6))
        XCTAssertEqual(title.value as? String, "关于本学期考试安排的通知")
        open(app.buttons["保存"])
        XCTAssertTrue(title.waitForNonExistence(timeout: 6))
        open(app.buttons["完成"].firstMatch)
        XCTAssertTrue(textContaining("没有匹配的未读通知").waitForExistence(timeout: 6))
        unread.coordinate(withNormalizedOffset: CGVector(dx: 0.94, dy: 0.5)).tap()
        XCTAssertTrue(row.waitForExistence(timeout: 6))
        XCTAssertEqual(row.value as? String, "已读")
        open(app.navigationBars.buttons.firstMatch)
        studyItem("待办事项")
        XCTAssertTrue(textContaining("关于本学期考试安排的通知").waitForExistence(timeout: 6))
    }

    func testCombinedTaskScope() throws {
        launch(["-OfflinePreview", "-Study"])
        studyItem("待办事项")
        let menu = app.buttons["task.filter"]
        open(menu)
        if !app.buttons["无日期"].firstMatch.waitForExistence(timeout: 1) {
            open(app.buttons["日期类型"])
        }
        open(app.buttons["无日期"])
        XCTAssertTrue(app.staticTexts["没有匹配的待办"].waitForExistence(timeout: 6))
        let clear = app.buttons.matching(NSPredicate(format: "label CONTAINS '清除筛选'")).firstMatch
        open(clear)
        XCTAssertTrue(app.staticTexts["复习线性代数第三章"].waitForExistence(timeout: 6))
        open(menu)
        evidence("task-scope")
        if !app.buttons["高优先级"].firstMatch.waitForExistence(timeout: 1) {
            open(app.buttons["优先级"])
        }
        open(app.buttons["高优先级"])
        XCTAssertTrue(app.staticTexts["没有匹配的待办"].waitForExistence(timeout: 6))
    }

    func testCalendarExportPreviewAndFields() throws {
        launch(["-OfflinePreview", "-Account"])
        let entry = app.buttons["ics.export"]
        if !entry.waitForExistence(timeout: 2) || !entry.isHittable { app.swipeUp() }
        open(entry)
        let pick = app.switches["ics.classes"]
        XCTAssertTrue(pick.waitForExistence(timeout: 5))
        pick.coordinate(withNormalizedOffset: CGVector(dx: 0.94, dy: 0.5)).tap()
        let preview = app.buttons["ics.preview"]
        if !preview.waitForExistence(timeout: 3) || !preview.isHittable { app.swipeUp() }
        evidence("calendar-export")
        open(preview)
        XCTAssertTrue(textContaining("线性代数").waitForExistence(timeout: 6))
        XCTAssertFalse(textContaining("座位").exists)
        XCTAssertFalse(textContaining("高等数学").exists)
        evidence("ics-events")
    }

    func testFilesBackupRoundTrip() throws {
        try XCTSkipUnless(Bundle(for: Self.self).bundleIdentifier == "wiki.nufe.kebiao.qa.uitests")
        try XCTSkipUnless(
            ProcessInfo.processInfo.environment["SIMULATOR_DEVICE_NAME"]?.hasPrefix("NufeIntegrations-") == true)
        launch(["-OfflinePreview", "-Account"])
        let entry = app.buttons["backup.center"]
        if !entry.waitForExistence(timeout: 3) || !entry.isHittable { app.swipeUp() }
        open(entry)
        func secret(_ id: String) {
            let field = app.secureTextFields["backup." + id]
            open(field)
            field.typeText("Preview2026\n")
        }
        secret("first")
        secret("second")
        open(app.buttons["backup.export"])
        let save = app.buttons.matching(NSPredicate(format: "label IN %@", ["存储", "保存", "Save"])).firstMatch
        open(save)
        XCTAssertTrue(textContaining("已保存加密备份").waitForExistence(timeout: 10))
        open(app.buttons["backup.select"])
        let item = app.descendants(matching: .any).matching(NSPredicate(format: "label BEGINSWITH %@", "南财课表-加密备份-"))
            .firstMatch
        open(item)
        secret("password")
        open(app.buttons["backup.preview"])
        XCTAssertTrue(app.buttons["backup.apply"].waitForExistence(timeout: 6))
        XCTAssertTrue(textContaining("手动考试").exists)
        let display = app.switches["backup.display"].firstMatch
        XCTAssertTrue(display.waitForExistence(timeout: 5))
        XCTAssertEqual(display.value as? String, "0")
        if !display.isHittable { app.swipeUp() }
        display.coordinate(withNormalizedOffset: CGVector(dx: 0.94, dy: 0.5)).tap()
        XCTAssertTrue(
            textContaining("默认日课表").waitForExistence(timeout: 5)
                || app.descendants(matching: .any).matching(NSPredicate(format: "value CONTAINS '默认日课表'")).firstMatch.exists
        )
        evidence("backup-preview")
        open(app.buttons["取消"])
        app.terminate()
        launch(["-WelcomePreview"])
        open(app.buttons["导入文件"])
        open(app.buttons["setup.filePicker"])
        open(item)
        let unlock = app.secureTextFields["setup.unlock"]
        open(unlock)
        unlock.typeText("Preview2026\n")
        open(app.buttons["setup.confirm"])
        XCTAssertTrue(app.buttons["schedule.date"].waitForExistence(timeout: 10))
        navigate(to: "我的")
        XCTAssertTrue(textContaining("文件导入").waitForExistence(timeout: 6))
        open(app.cells.containing(.staticText, identifier: "本机学期").firstMatch)
        open(app.buttons["term.import"])
        XCTAssertTrue(app.buttons["setup.filePicker"].waitForExistence(timeout: 5))
        open(app.buttons["setup.filePicker"])
        open(item)
        XCTAssertTrue(textContaining("中选择此加密备份").waitForExistence(timeout: 6))
    }

    func testUsageGuideRoutesAndPrivacy() throws {
        launch(["-OfflinePreview", "-Account"])
        let info = app.buttons["account.info"]
        for _ in 0..<3 {
            if info.exists && info.isHittable { break }
            app.swipeUp()
        }
        open(info)
        open(app.buttons["help.center"])
        let field = app.searchFields.firstMatch
        if !field.waitForExistence(timeout: 3) { app.swipeDown() }
        open(field)
        field.typeText("500\n")
        XCTAssertTrue(textContaining("429").waitForExistence(timeout: 6))
        XCTAssertFalse(app.buttons["help.network"].exists)
        evidence("help-search")
        let clear = field.buttons.firstMatch
        open(clear)
        field.typeText("Scriptable\n")
        open(app.buttons["help.alarm"])
        XCTAssertTrue(app.switches["alerts.lessons"].waitForExistence(timeout: 5))
    }

    func testShortcutGuide() throws {
        launch(["-OfflinePreview", "-Account"])
        let guide = app.buttons["shortcuts.guide"]
        XCTAssertTrue(guide.waitForExistence(timeout: 5))
        if !guide.isHittable { app.swipeUp() }
        open(guide)
        XCTAssertTrue(
            textContaining("常用学期").waitForExistence(timeout: 2) || textContaining("试查日期").exists
                || app.datePickers.firstMatch.exists)
        let tasks = textContaining("前三项")
        if !tasks.exists { app.swipeUp() }
        XCTAssertTrue(tasks.waitForExistence(timeout: 5))
        evidence("shortcuts-guide")
    }

    func testServiceGradeDetailsAndTrend() throws {
        try enterDemoService()
        studyItem("成绩中心")
        open(app.buttons["显示成绩"])
        XCTAssertTrue(app.staticTexts["93"].waitForExistence(timeout: 6))
        evidence("grade-sheet")
        open(app.cells.containing(.staticText, identifier: "高等数学").firstMatch)
        open(app.cells.containing(.staticText, identifier: "过程性成绩").firstMatch)
        XCTAssertTrue(textContaining("96").waitForExistence(timeout: 5))
        evidence("process-grades")
        leaveAndReturn()
        let unlock = app.buttons["grade.resume"]
        XCTAssertTrue(unlock.waitForExistence(timeout: 6))
        evidence("process-protected")
        let hiddenScore = textContaining("96")
        if !hiddenScore.waitForNonExistence(timeout: 4) {
            XCTFail("后台返回后仍能读到 “" + hiddenScore.label + "”")
        }
        open(unlock)
        XCTAssertTrue(textContaining("96").waitForExistence(timeout: 6))
        open(app.navigationBars.buttons.firstMatch)
        open(app.navigationBars.buttons.firstMatch)
        open(app.cells.containing(.staticText, identifier: "学期趋势").firstMatch)
        XCTAssertTrue(textContaining("3.873").waitForExistence(timeout: 5))
        evidence("grade-trend")
        leaveAndReturn()
        XCTAssertTrue(unlock.waitForExistence(timeout: 6))
        XCTAssertTrue(textContaining("3.873").waitForNonExistence(timeout: 4))
        open(unlock)
        XCTAssertTrue(textContaining("3.873").waitForExistence(timeout: 6))
    }

    func testServiceTextbooksAndProfile() throws {
        try enterDemoService()
        studyItem("我的教材")
        XCTAssertTrue(app.staticTexts["已领齐"].waitForExistence(timeout: 6))
        open(app.staticTexts["大学英语综合教程"])
        XCTAssertTrue(textContaining("DEMO-ISBN-001").waitForExistence(timeout: 4))
        evidence("textbooks")
        open(app.navigationBars.buttons.firstMatch)
        studyItem("学籍信息")
        XCTAssertTrue(textContaining("示例学院").waitForExistence(timeout: 6))
        XCTAssertFalse(textContaining("示例同学").exists)
        let toggle = app.switches["显示姓名和学号"]
        XCTAssertTrue(toggle.waitForExistence(timeout: 4))
        toggle.coordinate(withNormalizedOffset: CGVector(dx: 0.95, dy: 0.5)).tap()
        XCTAssertTrue(textContaining("示例同学").waitForExistence(timeout: 4))
    }

    func testServiceQualificationExamConfirmation() throws {
        try enterDemoService()
        studyItem("等级考试")
        let text = app.staticTexts.matching(NSPredicate(format: "label CONTAINS '大学英语六级'")).firstMatch
        open(text)
        XCTAssertFalse(textContaining("DEMO-002").exists)
        open(app.buttons["加入考试安排"])
        XCTAssertTrue(app.textFields["考试科目"].waitForExistence(timeout: 5))
        XCTAssertFalse(app.buttons["保存"].isEnabled)
        evidence("exam-confirm")
        open(app.buttons["取消"])
    }

    func testServiceExamArchiveAndRevisionTask() throws {
        try enterDemoService()
        studyItem("考试安排")
        XCTAssertTrue(app.staticTexts["线性代数"].waitForExistence(timeout: 6))
        open(app.buttons["复习待办"].firstMatch)
        XCTAssertTrue(app.textFields["task.title"].waitForExistence(timeout: 6))
        XCTAssertTrue((app.textFields["task.title"].value as? String)?.hasPrefix("复习") == true)
        open(app.buttons["取消"])
        open(app.buttons["全部考试"])
        XCTAssertTrue(app.staticTexts["程序设计基础"].waitForExistence(timeout: 6))
        evidence("exam-archive")
    }

    func testLessonSearchAndLocalCourseDraft() throws {
        try enterDemoService()
        studyItem("全校开课")
        open(app.cells.containing(.staticText, identifier: "查询开课").firstMatch)
        let match = app.cells.containing(.staticText, identifier: "高等数学").firstMatch
        XCTAssertTrue(match.waitForExistence(timeout: 8))
        evidence("lesson-results")
        open(match)
        let make = app.buttons["按此时段新建本机课程"]
        if !make.waitForExistence(timeout: 2) || !make.isHittable { app.swipeUp() }
        evidence("lesson-detail")
        open(make)
        XCTAssertTrue(app.textFields["course.name"].waitForExistence(timeout: 5))
        XCTAssertEqual(app.textFields["course.name"].value as? String, "高等数学")
        open(app.buttons["取消"])
    }

    func testServiceDemoSMSAndCooldown() {
        beginDemoLogin("sms", account: "2099105100")
        let send = app.buttons["service.resend"]
        open(send)
        XCTAssertTrue(send.waitForExistence(timeout: 6))
        XCTAssertFalse(send.isEnabled)
        let field = app.textFields["service.code"]
        open(field)
        field.typeText("111111")
        open(app.buttons["service.verify"])
        XCTAssertTrue(app.buttons["schedule.date"].waitForExistence(timeout: 10))
    }

    func testServiceDemoOTPOnly() {
        beginDemoLogin("otp", account: "2099105101")
        let field = app.textFields["service.code"]
        open(field)
        XCTAssertFalse(app.buttons["service.resend"].exists)
        field.typeText("111111")
        open(app.buttons["service.verify"])
        XCTAssertTrue(app.buttons["schedule.date"].waitForExistence(timeout: 10))
    }

    func testServiceImageAndReturnToLogin() {
        beginDemoLogin("captcha", account: "2099105102")
        open(app.buttons["换一张"])
        XCTAssertTrue(app.textFields["service.captcha"].waitForExistence(timeout: 6))
        open(app.buttons["service.cancel"])
        let password = app.secureTextFields["service.password"]
        XCTAssertTrue(password.waitForExistence(timeout: 6))
        XCTAssertFalse(app.buttons["service.login"].isEnabled)
    }

    func testMobileDevicesMailAndCampusConnection() throws {
        try enterDemoService(account: "2099105513")
        navigate(to: "我的")
        open(app.buttons["cloud.settings"])
        let devices = app.buttons["cloud.devices"]
        if !devices.waitForExistence(timeout: 6) || !devices.isHittable { app.swipeUp() }
        open(devices)
        XCTAssertTrue(textContaining("没有已配对的设备").waitForExistence(timeout: 6))
        evidence("paired-devices")
        open(app.navigationBars.buttons.firstMatch)
        open(app.buttons["cloud.mail"])
        XCTAssertTrue(textContaining("当前站点未配置邮件服务").waitForExistence(timeout: 5) || app.buttons["发送邮箱验证码"].exists)
        open(app.navigationBars.buttons.firstMatch)
        open(app.buttons["cloud.vpn"])
        XCTAssertTrue(app.buttons["登录并连接"].waitForExistence(timeout: 6))
        XCTAssertFalse(app.buttons["登录并连接"].isEnabled)
        open(app.buttons["重新读取"])
        XCTAssertTrue(textContaining("未登录").waitForExistence(timeout: 5))
    }

    func testServiceRefreshHistoryFilter() throws {
        try enterDemoService()
        navigate(to: "我的")
        open(app.buttons["cloud.history"])
        let control = app.switches["history.onlyFailed"]
        XCTAssertTrue(control.waitForExistence(timeout: 6))
        evidence("refresh-history")
        control.coordinate(withNormalizedOffset: CGVector(dx: 0.94, dy: 0.5)).tap()
        XCTAssertTrue(textContaining("没有符合条件").waitForExistence(timeout: 6))
    }

    func testServiceQRLogin() {
        launch(["-WelcomePreview", "-LocalDemoService"])
        open(app.buttons["setup.service"])
        open(app.buttons["扫码登录"])
        confirmServer()
        XCTAssertTrue(app.buttons["刷新二维码"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.buttons["schedule.date"].waitForExistence(timeout: 25))
    }

    func testSelectionFallbackIsReadOnlyAndCanBeCleared() throws {
        try XCTSkipUnless(Bundle(for: Self.self).bundleIdentifier == "wiki.nufe.kebiao.qa.uitests")
        launch(["-OfflinePreview", "-SelectionOfflineFixture"])
        let warning = textContaining("只读预览")
        XCTAssertTrue(warning.waitForExistence(timeout: 10))
        open(app.cells.containing(.staticText, identifier: "体育课只读示例").firstMatch)
        let lesson = textContaining("体育专项")
        XCTAssertTrue(lesson.waitForExistence(timeout: 10))
        XCTAssertTrue(warning.exists)
        XCTAssertFalse(app.buttons["selection.review"].exists)
        XCTAssertFalse(app.buttons["selection.course.99"].exists)
        XCTAssertFalse(app.buttons["更新课程人数"].exists)
        XCTAssertFalse(app.buttons["selection.deadline"].exists)
        evidence("selection-offline")
        open(app.navigationBars.buttons.firstMatch)
        open(app.buttons["完成"].firstMatch)
        navigate(to: "我的")
        open(app.buttons["connections.open"].firstMatch)
        XCTAssertTrue(app.buttons["selection.erase"].waitForExistence(timeout: 6))
        evidence("connection-issue")
        open(app.buttons["selection.erase"])
        XCTAssertTrue(app.buttons["selection.erase"].waitForNonExistence(timeout: 6))
    }

    func testSelectionDeadlineOpensEditableTask() throws {
        try enterDemoService(account: "2099105035")
        studyItem("选课批次与志愿")
        open(app.cells.containing(.staticText, identifier: "2026-2027-2 体育2选课（演示）").firstMatch)
        let deadline = app.buttons["selection.deadline"].firstMatch
        if !deadline.waitForExistence(timeout: 4) || !deadline.isHittable { app.swipeUp() }
        open(deadline)
        let title = app.textFields["task.title"]
        XCTAssertTrue(title.waitForExistence(timeout: 6))
        XCTAssertTrue((title.value as? String)?.hasPrefix("选课截止") == true)
        XCTAssertTrue(app.datePickers.firstMatch.exists)
        evidence("selection-task")
        open(app.buttons["保存"])
        XCTAssertTrue(title.waitForNonExistence(timeout: 6))
        XCTAssertTrue(deadline.exists)
    }

    func testServiceSelectionPreview() throws {
        try enterDemoService()
        app.swipeUp()
        open(app.cells.containing(.staticText, identifier: "选课批次与志愿").firstMatch)
        let turns = app.cells.containing(.staticText, identifier: "2026-2027-2 体育2选课（演示）")
        open(turns.firstMatch)
        let choice = app.buttons["selection.course.118785"]
        if !choice.exists || !choice.isHittable { app.swipeUp() }
        open(choice)
        app.swipeDown()
        open(app.buttons["selection.review"])
        XCTAssertTrue(app.buttons["确认提交计划"].waitForExistence(timeout: 4))
        open(app.buttons["返回检查"])
    }

    func testServiceSelectionReceiptAndCancel() throws {
        // 仅在专用测试包和本机虚构账户上写入，使用每次独立的演示批次计划。
        try XCTSkipUnless(Bundle(for: Self.self).bundleIdentifier == "wiki.nufe.kebiao.qa.uitests")
        try enterDemoService(account: String(Int.random(in: 2099300000...2099399999)))
        studyItem("选课批次与志愿")
        let fixture = app.cells.containing(.staticText, identifier: "2026-2027-2 体育2选课（演示）").firstMatch
        guard fixture.waitForExistence(timeout: 5) else { XCTFail("缺少本地演示批次，禁止继续"); return }
        open(fixture)
        let choice = app.buttons["selection.course.118785"]
        if !choice.waitForExistence(timeout: 4) || !choice.isHittable { app.swipeUp() }
        open(app.buttons["更新课程人数"])
        open(choice)
        app.swipeDown()
        open(app.buttons["selection.review"])
        open(app.buttons["确认提交计划"])
        XCTAssertTrue(textContaining("计划已保存").waitForExistence(timeout: 8))
        open(app.cells.containing(.staticText, identifier: "查看我的计划").firstMatch)
        open(app.cells.containing(.staticText, identifier: "2026-2027-2 体育2选课（演示）").firstMatch)
        let edit = app.buttons["编辑志愿和顺序"]
        if !edit.waitForExistence(timeout: 3) || !edit.isHittable { app.swipeUp() }
        evidence("plan-detail")
        open(edit)
        XCTAssertTrue(app.buttons["selection.review"].waitForExistence(timeout: 5))
        open(app.navigationBars.buttons.firstMatch)
        let cancel = app.buttons["取消计划"]
        if !cancel.waitForExistence(timeout: 3) || !cancel.isHittable { app.swipeUp() }
        open(cancel)
        open(app.buttons["确认取消计划"])
        app.swipeDown()
        XCTAssertTrue(textContaining("已取消").waitForExistence(timeout: 8))
    }

    func testOnlineSemesterPinAndFollow() throws {
        // 演示服务从新会话加载历史学期时使用仓库样例中的固定账号。保留生产逻辑的账号一致性校验。
        try enterDemoService(account: "2020000000")
        open(textContaining("学期总览"))
        open(app.buttons["semester.selector"])
        open(app.buttons.matching(NSPredicate(format: "label BEGINSWITH '2025-2026-2'")).firstMatch)
        if app.buttons["semester.cancelWait"].waitForExistence(timeout: 3) { evidence("semester-cooldown") }
        XCTAssertTrue(textContaining("正在查看其他学期").waitForExistence(timeout: 30))
        open(app.buttons["semester.pin"])
        open(app.buttons["确认固定"])
        XCTAssertTrue(app.buttons["semester.follow"].waitForExistence(timeout: 5))
        XCTAssertFalse(textContaining("正在查看其他学期").exists)
        evidence("semester-pinned")
        open(app.buttons["semester.follow"])
        open(app.buttons["刷新并切换"])
        XCTAssertTrue(app.buttons["semester.follow"].waitForNonExistence(timeout: 12))
        XCTAssertTrue(app.buttons["semester.pin"].exists)
        evidence("semester-current")
    }

    func testSemesterCalendarAndSchoolTasks() throws {
        try enterDemoService()
        open(textContaining("学期总览"))
        XCTAssertTrue(textContaining("移动教务课次与调课记录").waitForExistence(timeout: 6))
        open(app.buttons["校历"])
        XCTAssertTrue(textContaining("教学实践周").waitForExistence(timeout: 6))
        evidence("campus-calendar")
        open(app.buttons["教务待办"])
        XCTAssertTrue(textContaining("总结性评教").waitForExistence(timeout: 6))
        open(app.buttons["添加待办"])
        XCTAssertTrue(app.textFields["task.title"].waitForExistence(timeout: 6))
        XCTAssertEqual(app.textFields["task.title"].value as? String, "总结性评教")
        open(app.buttons["取消"])
        open(app.buttons["课程"])
        XCTAssertTrue(textContaining("移动教务课次与调课记录").waitForExistence(timeout: 5))
    }

    func testLiveLessonStartAndStop() throws {
        #if targetEnvironment(simulator)
        try XCTSkipUnless(Bundle(for: Self.self).bundleIdentifier == "wiki.nufe.kebiao.qa.uitests")
        launch(["-OfflinePreview", "-LiveFixture"])
        let start = app.buttons["在锁屏显示下课倒计时"]
        if !start.waitForExistence(timeout: 3) || !start.isHittable { app.swipeUp() }
        open(start)
        let stop = app.buttons["结束实时活动"]
        if !stop.waitForExistence(timeout: 5) {
            evidence("activity-start-issue")
            XCTFail("模拟器没有返回活动状态")
            return
        }
        evidence("live-lesson")
        open(stop)
        XCTAssertTrue(start.waitForExistence(timeout: 5))
        #endif
    }

    func testServiceClassTable() throws {
        try enterDemoService()
        app.swipeUp()
        open(app.cells.containing(.staticText, identifier: "班级课表").firstMatch)
        open(app.cells.containing(.staticText, identifier: "经济学一班").firstMatch)
        XCTAssertTrue(app.staticTexts["节次"].waitForExistence(timeout: 6))
    }

    func testServiceLoginAndRooms() throws {
        try enterDemoService()
        app.swipeUp()
        open(app.cells.containing(.staticText, identifier: "教室查询").firstMatch)
        open(app.buttons["room.unit.1"])
        open(app.cells.containing(.staticText, identifier: "查询空教室").firstMatch)
        XCTAssertTrue(app.staticTexts["Z3-106"].waitForExistence(timeout: 6))
    }

    #endif

    func testAddTask() {
        launch(["-OfflinePreview", "-Study"])
        open(app.cells.containing(.staticText, identifier: "待办事项").firstMatch)
        open(app.buttons["新建待办"])
        let title = app.textFields["task.title"]
        open(title)
        title.typeText("Finish SwiftUI\n")
        XCTAssertTrue(app.keyboards.firstMatch.waitForNonExistence(timeout: 5))
        open(app.buttons["保存"])
        XCTAssertTrue(title.waitForNonExistence(timeout: 6))
        XCTAssertTrue(app.staticTexts["Finish SwiftUI"].waitForExistence(timeout: 5))
    }

    func testTaskDatesCompleteDeleteAndRestore() {
        launch(["-OfflinePreview", "-Study"])
        open(app.cells.containing(.staticText, identifier: "待办事项").firstMatch)
        open(app.buttons["已完成"])
        open(app.buttons["新建待办"])
        let name = "No time required"
        let title = app.textFields["task.title"]
        open(title)
        title.typeText(name + "\n")
        XCTAssertTrue(app.keyboards.firstMatch.waitForNonExistence(timeout: 5))
        open(app.buttons["无日期"])
        XCTAssertFalse(app.switches["task.alarm"].exists)
        open(app.buttons["保存"])
        XCTAssertTrue(app.buttons["待完成"].waitForExistence(timeout: 6))
        let row = app.buttons.matching(NSPredicate(format: "label == %@", name)).firstMatch
        XCTAssertTrue(row.waitForExistence(timeout: 6))
        XCTAssertTrue(app.buttons["待完成"].isSelected)
        open(app.buttons.matching(NSPredicate(format: "value == %@ AND label == '标为完成'", name)).firstMatch)
        open(app.buttons["已完成"])
        open(row)
        open(app.buttons["删除待办"])
        open(app.buttons["删除"])
        open(app.cells.containing(.staticText, identifier: "最近删除与冲突副本").firstMatch)
        open(app.buttons["恢复"])
        XCTAssertTrue(app.staticTexts["没有可恢复的待办"].waitForExistence(timeout: 5))
        open(app.navigationBars.buttons.firstMatch)
        XCTAssertTrue(row.waitForExistence(timeout: 5))
    }

    func testTaskConnectionPreviewIsIsolated() {
        launch(["-OfflinePreview", "-Study"])
        open(app.cells.containing(.staticText, identifier: "待办事项").firstMatch)
        open(app.buttons["planner.settings"])
        let connect = app.buttons["planner.reminders"]
        XCTAssertTrue(connect.waitForExistence(timeout: 5))
        XCTAssertFalse(connect.isEnabled)
        XCTAssertFalse(app.buttons["planner.calendar"].isEnabled)
    }

    func testCourseAssignmentHasActualCourseLink() {
        openSampleMonday()
        open(app.buttons.matching(identifier: "agenda.course").firstMatch)
        let add = app.buttons["添加关联待办"]
        if !add.isHittable { app.swipeUp() }
        open(add)
        let picker = app.buttons["task.course"]
        XCTAssertTrue(picker.waitForExistence(timeout: 5))
        XCTAssertFalse(picker.label.contains("不关联"))
        let title = app.textFields["task.title"]
        open(title)
        title.typeText("Linked work\n")
        XCTAssertTrue(app.keyboards.firstMatch.waitForNonExistence(timeout: 5))
        open(app.buttons["保存"])
        XCTAssertTrue(app.staticTexts["Linked work"].waitForExistence(timeout: 6))
    }

    func testSchoolLoginPrivacyIntro() {
        launch(["-WelcomePreview"])
        open(app.buttons["setup.school"])
        XCTAssertTrue(app.staticTexts["在学校官网登录"].waitForExistence(timeout: 4))
        XCTAssertEqual(app.webViews.count, 0)
        open(app.buttons["取消"])
        XCTAssertTrue(app.buttons["setup.demo"].waitForExistence(timeout: 4))
    }

    func testAcademicNavigation() {
        launch(["-OfflinePreview", "-Study"])
        open(app.cells.containing(.staticText, identifier: "考试安排").firstMatch)
        XCTAssertTrue(app.staticTexts["线性代数"].waitForExistence(timeout: 4))
        open(app.buttons["添加考试"])
        XCTAssertTrue(app.textFields["考试科目"].waitForExistence(timeout: 4))
    }
}
#endif
