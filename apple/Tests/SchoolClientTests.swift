import Foundation
import Testing
import os
@testable import KebiaoCore

/// 只装进测试自己的临时 URLSession。接收全部地址，未预期的请求也不会发到学校。
private final class SchoolStub: URLProtocol, @unchecked Sendable {
    struct Reply: Sendable {
        let status: Int
        let text: String
        let headers: [String: String]
        init(_ text: String = "", status: Int = 200, headers: [String: String] = [:]) {
            self.text = text
            self.status = status
            self.headers = headers
        }
        static func redirect(_ to: String) -> Self { Reply(status: 302, headers: ["Location": to]) }
    }

    private struct State: Sendable {
        var requests: [URLRequest] = []
        var reply: @Sendable (URLRequest, Int) -> Reply = { _, _ in Reply(status: 500) }
    }

    private static let state = OSAllocatedUnfairLock(initialState: State())
    static var requests: [URLRequest] { state.withLock { $0.requests } }
    static func respond(_ handler: @escaping @Sendable (URLRequest, Int) -> Reply) {
        state.withLock { $0 = State(reply: handler) }
    }
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}
    override func startLoading() {
        let (reply, count) = Self.state.withLock {
            $0.requests.append(request)
            return ($0.reply, $0.requests.count)
        }
        let value = reply(request, count)
        guard let url = request.url,
            let response = HTTPURLResponse(
                url: url, statusCode: value.status, httpVersion: "HTTP/1.1", headerFields: value.headers)
        else {
            client?.urlProtocol(self, didFailWithError: URLError(.badServerResponse))
            return
        }
        // 普通教务由 URLSession 跟随跳转。移动门户消费原始 302，测试协议需要完整交付响应。
        if url.host == School.host, let location = value.headers["Location"],
            let target = URL(string: location, relativeTo: url)?.absoluteURL
        {
            var redirected = request
            redirected.url = target
            client?.urlProtocol(self, wasRedirectedTo: redirected, redirectResponse: response)
            return
        }
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(value.text.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }
}

private extension URLRequest {
    var query: [String: String] {
        var values: [String: String] = [:]
        for item in url.flatMap({ URLComponents(url: $0, resolvingAgainstBaseURL: false) })?.queryItems ?? [] {
            values[item.name] = item.value
        }
        return values
    }
}

@Suite(.serialized) struct SchoolClientTests {
    private static let timetable = "<script>var personId = 123456; var currentSemester = {'id':901};</script>"
    private let term = Term(
        semester: Semester(id: 900, name: "历史学期"), firstMonday: monday, weeks: 18, courses: [], updated: monday)
    private func makeClient(cookies: [SessionCookie] = []) -> SchoolClient {
        SchoolClient(SchoolCredentials(cookies: cookies, userAgent: "SchoolTest/1"), protocolClass: SchoolStub.self)
    }

    @Test func noticeReceiptRequiresConfirmationAndIsNeverReplayed() async throws {
        SchoolStub.respond { request, _ in
            if request.url?.path.hasSuffix("/update-notice-state") == true,
                request.httpMethod == "POST",
                request.value(forHTTPHeaderField: "Content-Type")?.hasPrefix("application/x-www-form-urlencoded") == true
            {
                return .init("{}")
            }
            if request.url?.path.hasSuffix("/get-notices") == true { return .init(#"{"notices":[{"id":35,"read":true}]}"#) }
            return .init(status: 500)
        }
        let client = makeClient()
        try await client.markNoticeRead(35)
        #expect(SchoolStub.requests.compactMap(\.httpMethod) == ["POST", "GET"])
        await #expect(throws: CampusError.self) { try await client.markNoticeRead(36) }
        await #expect(throws: CampusError.self) { try await client.markNoticeRead(0) }
        #expect(SchoolStub.requests.count == 4)
        SchoolStub.respond { _, _ in .init(status: 500) }
        await #expect(throws: CampusError.self) { try await client.markNoticeRead(35) }
        #expect(SchoolStub.requests.count == 1)
    }

    @Test func studentPhotoUsesOnlyKnownEndpoints() async throws {
        SchoolStub.respond { request, _ in
            if request.url?.path == "/student/for-std/student-info" {
                return .init(#"<img src="/student/bizType/2/students/manager/avatar/a.jpg">"#)
            }
            if request.url?.path == "/student/bizType/2/students/manager/avatar/a.jpg",
                request.value(forHTTPHeaderField: "Accept") == "image/*"
            {
                return .init("test")
            }
            return .init(status: 500)
        }
        let bytes = try await makeClient().studentAvatar()
        #expect(bytes == Data("test".utf8))
        #expect(SchoolStub.requests.count == 2)
    }

    @Test func featureStudentIDsAndSemesterAreIndependent() async throws {
        // 同一登录的 personId 和各业务入口的学生关联 ID 不同。混用时模拟教务的 HTTP 500。
        SchoolStub.respond { request, _ in
            let path = request.url?.path ?? ""
            switch path {
            case School.timetable.path: return .init(Self.timetable)
            case "/student/for-std/grade/sheet": return .redirect(path + "/semester-index/654321")
            case "/student/for-std/lesson-search": return .redirect(path + "/search-index/654322")
            case "/student/for-std/student-info": return .redirect(path + "/info/654323")
            case "/student/for-std/grade/sheet/semester-index/654321",
                "/student/for-std/lesson-search/search-index/654322",
                "/student/for-std/student-info/info/654323":
                return .init("<html>已授权</html>")
            case "/student/for-std/grade/sheet/info/654321" where request.query == ["semester": "900"]:
                return .init(#"{"semesterId2studentGrades":{"900":[{"courseName":"统计学"}]}}"#)
            case "/student/for-std/lesson-search/semester/900/search/654322"
            where request.query == ["queryPage__": "1,100", "courseNameZhLike": "C++"]:
                return .init(#"{"data":[{"id":7,"course":{"nameZh":"C++"}}]}"#)
            case "/student/for-std/my-textbook/search"
            where request.query == ["studentId": "654323", "semesterAssoc": "900"]:
                return .init(#"{"data":[{"studentTextbooks":[{"textbook":{"nameZh":"经济学"}}]}]}"#)
            default: return .init(status: 500)
            }
        }
        let client = makeClient()
        let grades = try await client.academic(.grades(900), term: term, student: "001")
        #expect(grades["grades"][0]["course_name"].text == "统计学")
        let lessons = try await client.academic(.lessons(900, "C++", false, false), term: term, student: "001")
        #expect(lessons["lessons"][0]["course_name"].text == "C++")
        let books = try await client.academic(.textbooks(900), term: term, student: "001")
        #expect(books["textbooks"][0]["name"].text == "经济学")
        let requests = SchoolStub.requests.filter { $0.url?.path != School.timetable.path }
        #expect(requests.count == 9)
        for (index, request) in requests.enumerated() {
            #expect(request.url?.host == School.host)
            #expect(request.value(forHTTPHeaderField: "User-Agent") == "SchoolTest/1")
            if index % 3 == 2 {
                #expect(request.value(forHTTPHeaderField: "X-Requested-With") == "XMLHttpRequest")
                #expect(request.value(forHTTPHeaderField: "Accept") == "application/json, text/plain, */*")
            } else {
                #expect(request.value(forHTTPHeaderField: "X-Requested-With") == nil)
            }
        }
        #expect(requests.contains { $0.url?.absoluteString.contains("C%2B%2B") == true })
    }
}

extension SchoolClientTests {
    private static var authCookie: SessionCookie {
        SessionCookie(
            HTTPCookie(properties: [
                .name: "CASTGC", .value: "fixture", .domain: School.auth, .path: "/authserver", .secure: "TRUE",
            ])!)
    }

    @Test func legacyEntryOnlyFallsBackOnTheExpectedPath() async throws {
        SchoolStub.respond { request, _ in
            switch request.url?.path {
            case School.timetable.path: return .init(Self.timetable)
            case "/student/for-std/grade/sheet": return .init("<html>旧版成绩入口</html>")
            case "/student/for-std/grade/sheet/info/123456": return .init(#"{"semesterId2studentGrades":{}}"#)
            default: return .init(status: 500)
            }
        }
        let result = try await makeClient().academic(.grades(900), term: term, student: "001")
        #expect(result["grades"].isArray)
        #expect(SchoolStub.requests.count == 3)
        let root = "https://" + School.host + "/student/for-std/grade/sheet"
        let entry = SchoolClient.Feature.grades
        for kind in ["info", "index", "semester-index", "search-index"] {
            #expect(try entry.studentID(at: URL(string: root + "/\(kind)/77/?other=22")!) == 77)
        }
        for invalid in [
            root + "/info/0", root + "/info/-3", root + "/info/7foo", root + "/info/5/6",
            root + "/index/9999999999999999999999999999", root + "/x?return=/info/77",
            "https://" + School.host + "/student/for-std/student-info/info/77",
            "https://example.org/student/for-std/grade/sheet/info/77",
        ] {
            #expect(throws: CampusError.self) { try entry.studentID(at: URL(string: invalid)!) }
        }
    }

    @Test func renewedSessionReopensFeatureBeforeLookingUpGrades() async throws {
        SchoolStub.respond { request, index in
            let path = "/student/for-std/grade/sheet"
            switch (index, request.url?.path) {
            case (1, path): return .redirect(path + "/info/111")
            case (2, path + "/info/111"): return .init("<html>成绩</html>")
            case (3, path + "/info/111"): return .init("<html>请登录</html>")
            case (4, "/student/sso/login"): return .init("<html>已登录</html>")
            case (5, path): return .redirect(path + "/info/222")
            case (6, path + "/info/222"): return .init("<html>成绩</html>")
            case (7, path + "/info/222"): return .init(#"{"semesterId2studentGrades":{}}"#)
            default: return .init(status: 500)
            }
        }
        let client = makeClient(cookies: [Self.authCookie])
        let result = try await client.academic(.grades(900), term: term, student: "001")
        #expect(result["grades"].isArray)
        #expect(SchoolStub.requests.count == 7)
        #expect(SchoolStub.requests.last?.query["semester"] == "900")
    }

    @Test func renewalIsBoundedAndRequiresAnAuthCookie() async throws {
        SchoolStub.respond { request, _ in
            request.url == School.sso ? .init("<html>OK</html>") : .init(status: 401)
        }
        await #expect(throws: CampusError.expired) {
            _ = try await makeClient().academic(.notices, term: term, student: "001")
        }
        #expect(SchoolStub.requests.count == 1)
        let client = makeClient(cookies: [Self.authCookie])
        await #expect(throws: CampusError.expired) {
            _ = try await client.academic(.notices, term: term, student: "001")
        }
        #expect(SchoolStub.requests.count == 4)
        #expect(SchoolStub.requests.filter { $0.url == School.sso }.count == 1)
    }

    @Test(arguments: [429, 500, 503])
    func serverFailureIncludesFeatureAndIsNotReplayed(status: Int) async throws {
        SchoolStub.respond { _, _ in .init("private body containing a student number", status: status) }
        let client = makeClient(cookies: [Self.authCookie])
        await #expect(throws: CampusError.schoolHTTP(status, feature: "考试安排")) {
            _ = try await client.academic(.exams, term: term, student: "001")
        }
        #expect(SchoolStub.requests.count == 1)
        #expect(!CampusError.schoolHTTP(status, feature: "考试安排").requiresLogin)
    }

    @Test func adminClassAllowsMissingMetadataButRejectsTheWrongClass() async throws {
        SchoolStub.respond { _, index in
            if index == 1 { return .init(#"{"adminclass":null,"lessons":[{"id":7,"course":{"nameZh":"统计学"}}]}"#) }
            if index == 2 { return .init(#"{"adminclass":{"id":45},"lessons":[]}"#) }
            return .init(#"{"adminclass":null}"#)
        }
        let client = makeClient()
        let request = AcademicRequest.classTable(900, 44)
        let result = try await client.academic(request, term: term, student: "001")
        #expect(result["lessons"][0]["course_name"].text == "统计学")
        #expect(SchoolStub.requests.first?.query == ["adminclassId": "44", "semesterId": "900", "bizTypeId": "2"])
        for _ in 0..<2 {
            await #expect(throws: CampusError.self) {
                _ = try await client.academic(request, term: term, student: "001")
            }
        }
    }
}

extension SchoolClientTests {
    @Test func mobilePortalKeepsDoorAndMicroHeadersSeparate() async throws {
        SchoolStub.respond { request, _ in
            switch request.url?.path {
            case "/authserver/login":
                return .redirect(MobilePortal.login + "?redirect_uri=" + MobilePortal.home + "&ticket=demo%2Bticket")
            case "/eams-door/jwt/cas/login":
                return .redirect(MobilePortal.home + "?idToken=fixturetoken")
            case "/eams-door/api/v1/todo/getTodos":
                return .init(#"{"todos":[{"item":"待确认","todoCount":2}]}"#)
            case "/eams-door/api/v1/calendar/get-all-semesters":
                return .init(#"{"data":[{"id":900,"startDate":"2026-09-07","endDate":"2026-12-20","weekIndices":[1,2]}]}"#)
            case "/eams-door/api/v1/calendar/get-calendar-event": return .init(#"{"data":[]}"#)
            case "/eams-micro-server/api/v1/lesson/student/course-table/900":
                return .init(#"{"data":[{"id":55,"nameZh":"统计学"}]}"#)
            default: return .init(status: 500)
            }
        }
        let client = makeClient(cookies: [Self.authCookie])
        let todos = try await client.academic(.todos, term: term, student: "001")
        #expect(todos["todos"][0]["count"].int == 2)
        let courses = try await client.academic(.courses(900), term: term, student: "001")
        #expect(courses["courses"][0]["name"].text == "统计学")
        let calendar = try await client.academic(.calendar(900), term: term, student: "001")
        #expect(calendar["weeks"].int == 2)
        let calls = try #require(SchoolStub.requests.count == 6 ? SchoolStub.requests : nil)
        #expect(calls[0].query["service"] == MobilePortal.login + "?redirect_uri=" + MobilePortal.home)
        // Foundation 的 HTTP 实现负责附加 Cookie。自定义 URLProtocol 在此之前接收 URLRequest。
        #expect(calls[0].url?.host == School.auth)
        #expect(await client.credentials.cookies.contains(where: \.isSchoolLogin))
        #expect(calls[1].query == ["redirect_uri": MobilePortal.home, "ticket": "demo+ticket"])
        #expect(calls[1].url?.absoluteString.contains("demo%2Bticket") == true)
        for (index, call) in calls.enumerated() {
            #expect(call.value(forHTTPHeaderField: "User-Agent") == "SchoolTest/1")
            if index != 0 {
                #expect(call.url?.host == "jwapp.nufe.edu.cn")
                #expect(call.value(forHTTPHeaderField: "Cookie") == nil)
            }
            if index < 2 {
                #expect(call.value(forHTTPHeaderField: "Authorization") == nil)
                continue
            }
            #expect(call.value(forHTTPHeaderField: "X-Id-Token") == "fixturetoken")
            if index == 2 {
                #expect(call.value(forHTTPHeaderField: "X-FORWARD-ID-TOKEN") == "fixturetoken")
                #expect(call.value(forHTTPHeaderField: "X-Device-Info") == "Web")
                #expect(call.value(forHTTPHeaderField: "X-Terminal-Info") == "")
                #expect(call.value(forHTTPHeaderField: "Authorization") == "JWTToken  fixturetoken")
                #expect(call.value(forHTTPHeaderField: "userToken") == nil)
            } else {
                #expect(call.value(forHTTPHeaderField: "Authorization") == "fixturetoken")
                #expect(call.value(forHTTPHeaderField: "userToken") == "fixturetoken")
                #expect(call.value(forHTTPHeaderField: "X-FORWARD-ID-TOKEN") == nil)
            }
        }
    }

    @Test func schoolTimetableAndRoomPostsKeepTheirOriginalPayloads() async throws {
        let prefix = "android/app/src/test/resources/timetable/"
        let page = try String(decoding: fixture(prefix + "course.html"), as: UTF8.self)
        let data = try String(decoding: fixture(prefix + "print-data.json"), as: UTF8.self)
        let detail = try String(decoding: fixture(prefix + "detail.json"), as: UTF8.self)
        SchoolStub.respond { request, _ in
            switch request.url?.path {
            case School.timetable.path: return .init(page)
            case "/student/for-std/course-table/semester/901/print-data": return .init(data)
            case "/student/ws/semester/get/901": return .init(detail)
            case "/student/ws/schedule-table/datum": return .init(#"{"result":{"lessonList":[]}}"#)
            case "/student/ws/room-borrow/free-list": return .init(#"{"roomList":[{"id":11,"nameZh":"A101"}]}"#)
            default: return .init(status: 500)
            }
        }
        let client = makeClient()
        let imported = try await client.loadTerm()
        #expect(imported.term.id == 901 && imported.term.courses.count == 2)
        let roomQuery = AcademicRequest.FreeQuery(date: "2026-09-07", units: [1, 2], campus: 2, seats: 0)
        let rooms = try await client.academic(.free(roomQuery), term: term, student: "001")
        #expect(rooms["rooms"][0]["name"].text == "A101")
        let calls = try #require(SchoolStub.requests.count == 5 ? SchoolStub.requests : nil)
        #expect(calls[0].value(forHTTPHeaderField: "Accept") == "text/html")
        #expect(calls[1].query == ["semesterId": "901", "hasExperiment": "true"])
        for call in calls.dropFirst() {
            #expect(call.value(forHTTPHeaderField: "Accept") == "application/json")
            #expect(call.value(forHTTPHeaderField: "X-Requested-With") == "XMLHttpRequest")
        }
        for call in calls.suffix(2) {
            #expect(call.httpMethod == "POST")
            #expect(call.value(forHTTPHeaderField: "Content-Type") == "application/json; charset=utf-8")
        }
        let body = try #require(calls.last?.requestBody)
        let payload = try JSON.parse(body)
        #expect(payload["campusId"].int == 2)
        #expect(payload["dateTimeSegmentCmd"]["units"].strings == ["1", "2"])
    }
}

private extension URLRequest {
    var requestBody: Data? {
        if let httpBody { return httpBody }
        guard let stream = httpBodyStream else { return nil }
        stream.open()
        defer { stream.close() }
        var bytes = [UInt8](repeating: 0, count: 4096)
        let size = stream.read(&bytes, maxLength: bytes.count)
        return size > 0 ? Data(bytes.prefix(size)) : nil
    }
}

extension SchoolClientTests {
    @Test func normalAcademicReadsKeepHTMLAndAJAXSeparate() async throws {
        SchoolStub.respond { request, _ in
            switch request.url?.path {
            case "/student/for-std/exam-arrange": return .init("<script>var studentExamList=[];</script>")
            case "/student/for-std/program-completion-preview": return .init("<script>var model={moduleList:[]};</script>")
            case "/student/my-notification/get-notices": return .init(#"{"notices":[{"title":"测试通知"}]}"#)
            case "/student/ws/notification/get-alert-notifications": return .init(#"{"alertNotifications":[]}"#)
            case "/student/for-std/grade/sheet/get-process-grade"
            where request.query == ["lessonId": "42", "gradeTypeId": "9"]:
                return .init(#"{"title":"平时,期末","grades":["92,81"]}"#)
            case "/student/ws/adminclass/search-adminclass" where request.query["grades[]"] == "2026":
                return .init(#"[{"id":11,"nameZh":"一班"}]"#)
            default: return .init(status: 500)
            }
        }
        let client = makeClient()
        let exams = try await client.academic(.exams, term: term, student: "001")
        let program = try await client.academic(.program, term: term, student: "001")
        let notices = try await client.academic(.notices, term: term, student: "001")
        let grade = try await client.academic(.process(42, 9), term: term, student: "001")
        let classes = try await client.academic(.classes("2026"), term: term, student: "001")
        #expect(exams["exams"].isArray && program != .null)
        #expect(notices["notices"][0]["title"].text == "测试通知")
        #expect(grade["rows"][0][1].text == "81")
        #expect(classes["adminclasses"][0]["id"].int == 11)
        let calls = SchoolStub.requests
        #expect(calls.count == 6)
        for call in calls.prefix(2) {
            #expect(call.value(forHTTPHeaderField: "Accept") == "text/html")
            #expect(call.value(forHTTPHeaderField: "X-Requested-With") == nil)
        }
        for call in calls.dropFirst(2) {
            #expect(call.value(forHTTPHeaderField: "Accept") == "application/json, text/plain, */*")
            #expect(call.value(forHTTPHeaderField: "X-Requested-With") == "XMLHttpRequest")
        }
    }

    @Test func rejectsAnUnrelatedLandingBeforeSendingAStudentQuery() async throws {
        SchoolStub.respond { _, index in
            if index == 1 { return .redirect("/student/for-std/student-info/info/44") }
            return .init("<html>学籍卡片</html>")
        }
        await #expect(throws: CampusError.self) {
            _ = try await makeClient().academic(.grades(900), term: term, student: "001")
        }
        #expect(SchoolStub.requests.count == 2)
        #expect(SchoolStub.requests.allSatisfy { $0.query.isEmpty })
    }

    @Test func mobileFailureDoesNotInvalidateSchoolLoginOrRetry() async throws {
        SchoolStub.respond { _, _ in .init("private detail", status: 500) }
        let client = makeClient(cookies: [Self.authCookie])
        await #expect(throws: CampusError.schoolHTTP(500, feature: "教务待办")) {
            _ = try await client.academic(.todos, term: term, student: "001")
        }
        #expect(SchoolStub.requests.count == 1)
        #expect(await client.credentials.cookies.contains(where: \.isSchoolLogin))
    }

    @Test func selectionFailureIsReadOnlyAndKeepsServerStatus() async throws {
        let fixture = String(repeating: "x", count: 100) + ".demo.demo"
        SchoolStub.respond { request, _ in
            if request.url?.path == "/student/for-std/course-select" {
                return .init("<iframe src='/course-selection/?token=\(fixture)'></iframe>")
            }
            return .init("private detail", status: 503)
        }
        await #expect(throws: CampusError.schoolHTTP(503, feature: "选课查询")) {
            _ = try await makeClient().academic(.turns, term: term, student: "001")
        }
        let calls = SchoolStub.requests
        #expect(calls.count == 2)
        #expect(calls.allSatisfy { $0.httpMethod == "GET" && $0.url?.host == School.host })
        #expect(calls.first?.value(forHTTPHeaderField: "Authorization") == nil)
        #expect(calls.last?.value(forHTTPHeaderField: "Authorization") == fixture)
    }
}

extension SchoolClientTests {
    @Test func concurrentExpiredReadsShareOneRenewal() async throws {
        SchoolStub.respond { request, index in
            if request.url == School.sso { return .init("<html>OK</html>") }
            return index <= 2 ? .init(status: 401) : .init(#"{"ok":true}"#)
        }
        let client = makeClient(cookies: [Self.authCookie])
        async let notices = client.json("/student/my-notification/get-notices")
        async let classes = client.json("/student/ws/adminclass/search-adminclass")
        let (first, second) = try await (notices, classes)
        #expect(first["ok"].yes && second["ok"].yes)
        #expect(SchoolStub.requests.filter { $0.url == School.sso }.count == 1)
    }

    @Test func authenticationOutageDoesNotTriggerRelogin() async throws {
        SchoolStub.respond { _, index in
            if index == 1 { return .redirect("https://" + School.auth + "/authserver/login") }
            return .init(status: 500)
        }
        let client = makeClient(cookies: [Self.authCookie])
        await #expect(throws: CampusError.schoolHTTP(500, feature: "成绩查询")) {
            _ = try await client.academic(.grades(900), term: term, student: "001")
        }
        #expect(SchoolStub.requests.count == 2)
        #expect(SchoolStub.requests.last?.url?.host == School.auth)
    }
}

extension SchoolClientTests {
    @Test(arguments: [
        "", "   \r\n", "<html>500 Internal Server Error</html>", "<html>网关暂不可用</html>",
        #"{"status":500,"error":"private"}"#, #"{"success":false,"code":503}"#,
    ])
    func fakeSuccessCannotExpireTheAccountOrReplaceACachedList(body: String) async throws {
        SchoolStub.respond { _, _ in .init(body) }
        let client = makeClient(cookies: [Self.authCookie])
        do {
            _ = try await client.json("/student/my-notification/get-notices")
            Issue.record("错误页不能当作教务数据")
        } catch let error as CampusError {
            #expect(!error.requiresLogin)
            #expect(!error.localizedDescription.contains("private"))
        }
        #expect(SchoolStub.requests.count == 1)
    }

    @Test func recognizesLoginPageAndUTF8MarkerWithoutLeakingPersonalData() async throws {
        SchoolStub.respond { _, count in
            switch count {
            case 1: return .init(#"<form id="loginForm" action="/authserver/login"><input type="password"></form>"#)
            case 2: return .init("<html>首页</html>")
            default: return .init("\u{FEFF} {\"notices\":[]}")
            }
        }
        let result = try await makeClient(cookies: [Self.authCookie]).json("/student/my-notification/get-notices")
        #expect(result["notices"].isArray)
        #expect(SchoolStub.requests.count == 3)
    }
}

extension SchoolClientTests {
    @Test func cancellationAndCodeRefreshDoNotRequireNewSessionCredentials() async throws {
        SchoolStub.respond { request, _ in
            request.url?.path == "/api/login" ? .init(#"{"ok":true,"csrf":"fixture"}"#) : .init(#"{"ok":true}"#)
        }
        let client = ServiceClient(try ServiceAddress("https://example.invalid"), protocolClass: SchoolStub.self)
        _ = try await client.call("/api/login", body: [:])
        _ = try await client.call("/api/login/cancel", body: ["flow_id": "fixture"])
        _ = try await client.call("/api/login/sms/send", body: ["flow_id": "fixture"])
        #expect(await client.credentials.csrf == "fixture")
        await #expect(throws: CampusError.self) { _ = try await client.call("/api/login/sms/verify", body: [:]) }
    }

    @Test func refreshMustConfirmSuccessAndLimitsOnlyApplyToTermRequest() async throws {
        let client = ServiceClient(try ServiceAddress("https://example.invalid"), protocolClass: SchoolStub.self)
        SchoolStub.respond { _, _ in .init(#"{"ok":false,"status":"cooldown","message":"学校限流","timetable":{}}"#) }
        await #expect(throws: CampusError.invalid("学校限流")) { try await client.loadTerm(refresh: true) }
        SchoolStub.respond { _, _ in .init(#"{"status":"device","ok":false,"message":"请在原设备刷新"}"#) }
        await #expect(throws: CampusError.invalid("请在原设备刷新")) { try await client.loadTerm(refresh: true) }
        SchoolStub.respond { _, _ in .init(status: 429, headers: ["Retry-After": "12"]) }
        do {
            _ = try await client.loadTerm(id: 77, refresh: true)
            Issue.record("刷新应遵守站点冷却时间")
        } catch let delay as SemesterCooldown {
            #expect(delay.seconds == 12)
        }
        await #expect(throws: CampusError.self) { try await client.call("/api/test", body: [:]) }
        #expect(SchoolStub.requests.count == 2)
    }

    @Test func serviceAndDirectSearchPreservePlusSigns() throws {
        let query = ["text": "C++课程 A&B"]
        let service = try ServiceAddress("https://example.invalid/edu")
        let u = try service.endpoint("/api/lessons", query: query)
        #expect(u.absoluteString.contains("C%2B%2B"))
        #expect(!u.absoluteString.contains("A&B"))
        #expect(URLRequest(url: u).query == query)
    }

    @Test func partialResultsCannotBecomeAnEmptyClassOrNoticeList() async throws {
        SchoolStub.respond { request, _ in
            if request.url?.path.hasSuffix("get-notices") == true { return .init(#"{"notices":[]}"#) }
            return .init("{}")
        }
        let client = makeClient()
        for request in [AcademicRequest.classes("2026"), .notices, .process(2, 3)] {
            await #expect(throws: CampusError.self) { _ = try await client.academic(request, term: term, student: "001") }
        }
    }
}

extension SchoolClientTests {
    @Test func revokeNeedsAReceiptAndAMatchingUpdatedList() async throws {
        let client = ServiceClient(try ServiceAddress("https://example.invalid"), protocolClass: SchoolStub.self)
        let device = try #require(PairedDevice.list(["devices": [["id": "dummy_009", "name": "自用"]]]).first)
        SchoolStub.respond { request, _ in
            if request.httpMethod == "POST" && request.url?.path == "/api/mobile/devices/dummy_009/revoke" {
                return .init(#"{"ok":true}"#)
            }
            return .init(#"{"devices":[{"id":"dummy_009"}]}"#)
        }
        await #expect(throws: CampusError.self) { try await client.revoke(device) }
        #expect(SchoolStub.requests.count == 2)
        SchoolStub.respond { _, index in .init(index == 1 ? #"{"ok":true}"# : #"{"devices":[{"id":"still_here"}]}"#) }
        let remaining = try await client.revoke(device)
        #expect(remaining.count == 1 && remaining.first?.id == "still_here")
        #expect(throws: CampusError.self) { try PairedDevice.list(["devices": [["id": "../bad"]]]) }
        #expect(throws: CampusError.self) {
            try PairedDevice.list(["devices": [["id": "duplicate"], ["id": "duplicate"]]])
        }
    }

    @Test func pairingCannotUseADifferentSubscriptionOrSite() throws {
        let host = try ServiceAddress("https://example.invalid/proxy")
        let token = "demo_sub_1234567890"
        let widget = try #require(host.subscription("https://example.invalid/proxy/widget/\(token).json", kind: .widget))
        func body(_ address: String, _ seconds: Int = 600) -> JSON {
            ["pair_url": .string("nufekebiao://setup?url=\(address)&pair=pair_dummy_1234567"), "expires_in": .int(seconds)]
        }
        let valid = "https://example.invalid/proxy/mobile/\(token).json"
        let code = try PairingCode(result: body(valid), address: host, widget: widget, requested: monday)
        #expect(code.expires == monday.addingTimeInterval(600))
        for item in [
            body(valid, 0), body(valid.replacingOccurrences(of: "example", with: "elsewhere")), body(valid + "z"),
            body(valid + "&duplicate=1"),
        ] {
            #expect(throws: CampusError.self) {
                try PairingCode(result: item, address: host, widget: widget, requested: monday)
            }
        }
    }

    @Test func webvpnAndMailRejectMismatchedReceipts() throws {
        let prefs: JSON = ["available": true, "notify_status": true, "notify_changes": false]
        try AccountResult.mail("prefs", prefs, request: prefs)
        try AccountResult.vpn("disconnect", ["ok": true, "webvpn": ["logged_in": false]], request: [:])
        #expect(throws: CampusError.self) {
            try AccountResult.mail("prefs", prefs, request: ["notify_status": false, "notify_changes": false])
        }
        #expect(throws: CampusError.self) { try AccountResult.mail("verify", prefs, request: [:]) }
        #expect(throws: CampusError.self) {
            try AccountResult.vpn("disconnect", ["ok": true, "webvpn": ["logged_in": true]], request: [:])
        }
        #expect(throws: CampusError.self) { try AccountResult.vpn("login", ["need": "sms"], request: [:]) }
    }
}

extension SchoolClientTests {
    @Test func uncertainSelectionWritesAlwaysRequireExplicitReviewAndNeverReplay() async throws {
        let client = ServiceClient(try ServiceAddress("https://example.invalid"), protocolClass: SchoolStub.self)
        let turn: JSON = ["id": 92, "student_id": 42, "start_at": 1800000000, "end_at": 2000000000]
        let lesson: JSON = ["id": 1, "name": "演示教学班"]
        var selected = SelectionDraft()
        selected.toggle(lesson)
        let draft = selected
        let fresh: JSON = ["turn": turn, "lessons": [lesson], "selected_lesson_ids": []]
        let full = String(decoding: try JSONEncoder().encode(fresh), as: UTF8.self)
        for response in [
            SchoolStub.Reply(status: 500),
            SchoolStub.Reply(#"{"id":1,"turn_id":92,"student_id":42,"mode":"single","lessons":[{"id":1}]}"#),
            SchoolStub.Reply(
                #"{"id":1,"turn_id":92,"student_id":42,"status":"scheduled","mode":"single","auto_drop":true,"monitor_first":false,"lessons":[{"id":1}]}"#
            ),
        ] {
            SchoolStub.respond { request, _ in
                if request.httpMethod == "PUT" { return response }
                if request.url?.path.hasSuffix("/lessons") == true { return .init(full) }
                return .init(#"{"plans":[],"server_time":1800000500}"#)
            }
            await #expect(throws: UnconfirmedPlan.self) {
                try await client.saveSelection(turn: turn, draft: draft, replacing: nil)
            }
            #expect(SchoolStub.requests.map(\.httpMethod) == ["GET", "GET", "PUT"])
        }
        SchoolStub.respond { _, _ in .init(status: 500) }
        await #expect(throws: CampusError.self) {
            try await client.saveSelection(turn: turn, draft: draft, replacing: nil)
        }
        #expect(SchoolStub.requests.map(\.httpMethod) == ["GET"])
    }
}
