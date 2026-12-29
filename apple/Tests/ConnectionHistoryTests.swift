import Foundation
import Testing
@testable import KebiaoCore

@Test func connectionHistoryKeepsOnlyFeatureStatusAndCompletionTime() throws {
    var log = ConnectionHistory()
    let privateValue = "demo-secret-id-18286"
    let server = CampusError.server(500, "https://example.invalid/session/" + privateValue)
    log.add(.read(.lessons(161, privateValue, true, false)), .failure(server), time: monday)
    log.add(.read(.grades(510)), .failure(CampusError.invalid(privateValue)), time: monday)
    log.add(.read(.classmates(161, 112222)), .failure(CampusError.expired), time: monday)
    log.add(.timetable, .failure(URLError(.notConnectedToInternet)), time: monday)
    log.add(.read(.classes(privateValue)), .cached, time: monday)
    log.add(.read(.teachers(privateValue)), .success, time: monday)
    log.add(.read(.notices), .failure(URLError(.cancelled)), time: monday)
    log.add(.timetable, .failure(CancellationError()), time: monday)
    let summary = log.summary(for: .school)
    #expect(log.entries.count == 6 && log.problems.count == 4)
    #expect(summary.contains("学校直连") && summary.contains("全校开课 · HTTP 500"))
    #expect(summary.contains("成绩查询 · 未通过校验") && summary.contains("个人课表 · 设备离线"))
    #expect(summary.contains("同班同学 · 会话已失效"))
    for text in [privateValue, "https://", "112222", "班级课表", "教务通知"] { #expect(!summary.contains(text)) }
    #expect(!String(reflecting: log).contains(privateValue))
    for _ in 0...ConnectionHistory.limit {
        log.add(.read(.notices), .success)
    }
    #expect(log.entries.count == ConnectionHistory.limit && log.problems.isEmpty)
    #expect(log.summary(for: .web).isEmpty)
}

@Test func separateHTTPFromEmbeddedErrorsAndDoNotRecordCancellation() throws {
    typealias Outcome = ConnectionHistory.Result
    #expect(Outcome.failure(CampusError.server(500, "secret")) == .http(500))
    #expect(Outcome.failure(CampusError.server(201, "secret")) == .rejected)
    #expect(Outcome.failure(CampusError.interrupted) == nil)
    #expect(Outcome.failure(SemesterCooldown(seconds: 10)) == .http(429))
    #expect(Outcome.failure(URLError(.timedOut)) == .timeout)
    let body = Data(#"{"status":500,"message":"private"}"#.utf8)
    #expect(throws: CampusError.responseCode(500)) { try SchoolPayload.json(body) }
    #expect(throws: CampusError.responseCode(500)) {
        try SchoolPayload.checked(Data("<html>500 Internal Server Error</html>".utf8), ajax: true)
    }
    #expect(Outcome.failure(CampusError.responseCode(500))?.label == "接口错误码 500")
    #expect(Outcome.failure(CampusError.server(500, "secret"))?.label == "HTTP 500")
}
