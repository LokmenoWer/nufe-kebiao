import Foundation
import Testing
@testable import KebiaoCore

#if DEBUG
/// 显式连接仓库本机演示服务。默认测试绝不使用网络，也不会读取开发者账户。
@Suite(.enabled(if: ProcessInfo.processInfo.environment["NUFE_DEMO_TESTS"] == "1"), .serialized)
struct DemoServerTests {
    let endpoint = try! ServiceAddress("http://127.0.0.1:8765")

    @Test func loginRenewReadAndLogout() async throws {
        let client = ServiceClient(endpoint)
        let login = try await client.call(
            "/api/login",
            body: [
                "student_id": "2099010001", "password": "demo", "agree_terms": true, "keep_login": true,
            ])
        #expect(login["ok"].yes)
        let credentials = await client.credentials
        #expect(credentials.cookies.contains { $0.name == "kb_session" })
        let restored = ServiceClient(credentials: credentials)
        let profile = try await restored.call("/api/me")
        #expect(profile["student_id"].text == "2099010001")
        let result = try await restored.loadTerm()
        #expect(result.term.courses.count == 21)
        #expect(result.term.firstMonday == monday)
        let updated = try await restored.loadTerm(refresh: true, previous: result.term)
        #expect(updated.term.firstMonday == monday)
        #expect(updated.term.courses.count == result.term.courses.count)
        let exams = try await restored.call("/api/exams")["exams"].list.compactMap(Exam.parse)
        #expect(exams.count == 5)
        let rooms = try await restored.call(
            "/api/rooms/free",
            body: [
                "date": .string(Campus.ymd(Date())), "units": [1, 2], "campus_id": 2, "min_seats": 70,
            ])
        #expect(rooms["rooms"].list.count == 2)
        let courses = try await restored.call("/api/academic/courses", query: ["semester_id": "161"])
        #expect(courses["courses"].list.contains { $0["unpublished"].yes })
        _ = try await restored.call("/api/logout", body: [:])
        await #expect(throws: CampusError.self) { try await client.call("/api/me") }
    }

    @Test func subscriptionsRoundTripAndRevocation() async throws {
        // 演示服务按 PUBLIC_BASE_URL 返回 localhost 链接。先核对来源再发起读取。
        let host = try ServiceAddress("http://localhost:8765")
        let client = ServiceClient(host)
        _ = try await client.call(
            "/api/login",
            body: [
                "student_id": "2099010018", "password": "demo", "agree_terms": true, "keep_login": true,
            ])
        let links = try await client.call("/api/widget/rotate", body: [:])
        let url = try #require(host.subscription(links["widget_url"].text, kind: .widget))
        let requestTime = Date.now
        let paired = try await client.call("/api/mobile/pair", body: [:])
        let code = try PairingCode(result: paired, address: host, widget: url, requested: requestTime)
        #expect(code.expires > requestTime)
        #expect(try await client.pairedDevices().isEmpty)
        let setting = try await client.call("/api/widget/fetch-pref", body: ["enabled": false])
        #expect(setting["widget_fetch"] == .bool(false))
        let feed = try await ServiceClient.feed(url)
        let days = try #require(feed.term.range)
        #expect(Campus.distance(days.lowerBound, days.upperBound) == 13)
        #expect(Campus.weekday(days.lowerBound) == 1)
        #expect(feed.status == "ok")
        #expect(Agenda(feed.term).meetings.allSatisfy { days.contains($0.day) })
        let calendar = try await client.call("/api/ics/rotate", body: [:])
        let ics = try #require(host.subscription(calendar["ics_url"].text, kind: .ics))
        let (data, response) = try await Transport().send(URLRequest(url: ics))
        #expect(response.statusCode == 200)
        #expect(String(decoding: data, as: UTF8.self).contains("BEGIN:VCALENDAR"))
        _ = try await client.call("/api/widget/disable", body: [:])
        await #expect(throws: CampusError.self) { try await ServiceClient.feed(url) }
        _ = try await client.call("/api/ics/disable", body: [:])
        let (_, revoked) = try await Transport().send(URLRequest(url: ics))
        #expect([401, 403, 404, 410].contains(revoked.statusCode))
        _ = try await client.call("/api/logout", body: [:])
    }

    @Test func selectionOnPrivateFixture() async throws {
        let client = ServiceClient(endpoint)
        let account = String(Int.random(in: 2099200000...2099299999))
        _ = try await client.call(
            "/api/login",
            body: [
                "student_id": .string(account), "password": "demo", "agree_terms": true,
            ])
        let turns = try await client.academic(.turns)
        let turn = turns["turns"][0]
        try #require(turn["name"].text.contains("演示") && turn["id"].int == 1321 && turn["student_id"].int == 122385)
        let data = try await client.academic(.catalog(122385, 1321, ""))
        var draft = SelectionDraft()
        let addedFirst = draft.toggle(data["lessons"][0])
        let addedSecond = draft.toggle(data["lessons"][1])
        #expect(addedFirst && addedSecond)
        draft.move(0, by: 1)
        let receipt = try await client.saveSelection(turn: turn, draft: draft, replacing: nil)
        #expect(receipt["status"].text == "scheduled")
        #expect(receipt["lessons"][0]["name"].text == "网球2")
        let id = try #require(receipt["id"].int)
        let frozen = draft
        await #expect(throws: CampusError.self) {
            try await client.saveSelection(turn: turn, draft: frozen, replacing: nil)
        }
        let counts = try await client.lessonCounts(draft.ids)
        #expect(counts.counts.count == 2)
        var restored = SelectionDraft(previous: receipt)
        #expect(restored.ids == draft.ids)
        restored.move(0, by: 1)
        let changed = try await client.saveSelection(turn: turn, draft: restored, replacing: receipt)
        #expect(changed["id"].int == id && changed["lessons"][0]["name"].text == "瑜伽2")
        await #expect(throws: CampusError.self) { try await client.changePlan(receipt, action: .cancel) }
        await #expect(throws: CampusError.self) { try await client.changePlan(changed, action: .run) }
        let cancelled = try await client.changePlan(changed, action: .cancel)
        #expect(cancelled["status"].text == "cancelled")
        let plans = try await client.academic(.plans)
        #expect(plans["plans"][0]["status"].text == "cancelled")
        _ = try await client.call("/api/logout", body: [:])
    }

    @Test func academicFeatures() async throws {
        let client = ServiceClient(endpoint)
        _ = try await client.call(
            "/api/login",
            body: [
                "student_id": "2099010060", "password": "demo", "agree_terms": true,
            ])
        let term = try await client.loadTerm().term
        let expected: [(AcademicRequest, String)] = [
            (.grades(161), "grades"), (.trend, "trend"), (.process(16101, 1), "rows"), (.notices, "notices"),
            (.todos, "todos"), (.calendar(161), "events"), (.courses(161), "courses"),
            (.textbooks(161), "textbooks"), (.program, "modules"), (.otherExams, "scores"),
            (.roomOptions, "campuses"), (.rooms("Z3", 161, 1), "rooms"), (.lessons(161, "数学", false, false), "lessons"),
            (.classes(""), "adminclasses"), (.classmates(161, 16101), "classmates"),
        ]
        for (request, key) in expected {
            let data = try await client.academic(request)
            try request.validate(data)
            #expect(!data[key].list.isEmpty, "缺少 \(key)")
        }
        for request in [AcademicRequest.classTable(161, 1), .roomTable(161, 101)] {
            let data = try await client.academic(request)
            try request.validate(data)
            let reference = try ReferenceSchedule(data, base: term)
            #expect(!reference.agenda.meetings.isEmpty)
        }
        let clock = AcademicRequest.FreeQuery(date: Campus.ymd(.now), units: [], campus: 2, seats: 0, start: 500, end: 600)
        let repeated = AcademicRequest.FreeQuery(
            date: Campus.ymd(.now), units: [1], campus: 2, seats: 0, weeks: [1, 3], weekdays: [2, 4])
        for params in [clock, repeated] {
            let rooms = try await client.academic(.free(params))
            #expect(rooms["rooms"].isArray)
        }
        let info = try await client.academic(.studentInfo)
        #expect(!info["fields"].fields.isEmpty)
        try AcademicRequest.studentInfo.validate(info)
        for request in [AcademicRequest.exams, .refreshLog, .plans, .turns, .catalog(122385, 1321, "")] {
            try request.validate(await client.academic(request))
        }
        let confirmation = try await client.call("/api/notices/1/read", body: [:])
        #expect(confirmation["ok"].yes)
        let notices = try await client.academic(.notices, refresh: true)
        #expect(notices["notices"].list.contains { $0["id"].int == 1 && $0["read"].yes })
        _ = try await client.call("/api/logout", body: [:])
    }

    @Test(arguments: ["captcha", "otp", "sms"])
    func userVerification(stage: String) async throws {
        let client = ServiceClient(endpoint)
        let user = stage == "otp" ? "2099010002" : stage == "sms" ? "2099010003" : "2099010004"
        let challenge = try await client.call(
            "/api/login",
            body: [
                "student_id": .string(user), "password": .string(stage), "agree_terms": true,
            ])
        #expect(challenge["need"].text == (stage == "captcha" ? "captcha" : "mfa"))
        let path = stage == "captcha" ? "/api/login/captcha" : "/api/login/sms/verify"
        let flow = challenge["flow_id"]
        if stage == "sms" { _ = try await client.call("/api/login/sms/send", body: ["flow_id": flow]) }
        let answer: JSON = stage == "captcha" ? ["flow_id": flow, "captcha": "abcd"] : ["flow_id": flow, "code": "123456"]
        let result = try await client.call(path, body: answer)
        #expect(result["ok"].yes)
        _ = try await client.call("/api/logout", body: [:])
    }
}
#endif
