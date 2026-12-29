import Foundation

struct SchoolCredentials: Codable, Sendable {
    var cookies: [SessionCookie]
    var userAgent: String
}

/// 教务、移动门户和选课使用相同的浏览器标识。每次创建独立会话，不跨服务共享 Cookie。
struct SchoolHTTP: Sendable {
    let userAgent: String
    let protocolClass: URLProtocol.Type?

    func session(school: Bool = false, cookies: [SessionCookie] = []) -> Transport {
        Transport(school: school, cookies: cookies, protocolClass: protocolClass)
    }

    func request(_ url: URL, timeout: TimeInterval = 25) -> URLRequest {
        var request = URLRequest(url: url, timeoutInterval: timeout)
        if !userAgent.isEmpty { request.setValue(userAgent, forHTTPHeaderField: "User-Agent") }
        return request
    }

    static func url(_ base: URLComponents, query: [String: String]) throws -> URL {
        var parts = base
        if !query.isEmpty {
            parts.queryItems = query.keys.sorted().map { URLQueryItem(name: $0, value: query[$0]) }
            // URLComponents 将加号视为合法字符，学校的表单解析器却会将它当作空格。
            parts.percentEncodedQuery = parts.percentEncodedQuery?.replacingOccurrences(of: "+", with: "%2B")
        }
        guard let result = parts.url else { throw CampusError.unavailable }
        return result
    }
}

/// 与网页服务连接完全隔离。学校会话只用于教学系统和统一认证。
actor SchoolClient {
    private let transport: Transport
    let http: SchoolHTTP
    let portal: MobilePortal
    var selectionSession: (key: String, expires: Date)?
    private var page: SchoolPage?
    private var renewal: Task<Void, Error>?
    private var sessionGeneration = 0

    init(_ credentials: SchoolCredentials, protocolClass: URLProtocol.Type? = nil) {
        let http = SchoolHTTP(userAgent: credentials.userAgent, protocolClass: protocolClass)
        self.http = http
        portal = MobilePortal(http: http)
        transport = http.session(school: true, cookies: credentials.cookies.filter(\.school))
    }

    var credentials: SchoolCredentials {
        SchoolCredentials(cookies: transport.cookies.filter(\.school), userAgent: http.userAgent)
    }

    private func request(_ url: URL, ajax: Bool = false, body: JSON? = nil) async throws -> (Data, URL) {
        guard School.allows(url) else { throw CampusError.invalid("只允许连接学校教务与统一身份认证。") }
        try Task.checkCancellation()
        var request = http.request(url)
        if ajax {
            let jsonOnly = body != nil || School.isCoursePage(url) || url.path.hasPrefix("/student/ws/semester/get/")
            request.setValue(
                jsonOnly ? "application/json" : "application/json, text/plain, */*", forHTTPHeaderField: "Accept")
            request.setValue("XMLHttpRequest", forHTTPHeaderField: "X-Requested-With")
        } else {
            request.setValue("text/html", forHTTPHeaderField: "Accept")
        }
        if let body {
            request.httpMethod = "POST"
            request.setValue("application/json; charset=utf-8", forHTTPHeaderField: "Content-Type")
            request.httpBody = try JSONEncoder().encode(body)
        }
        let (data, response) = try await transport.send(request)
        guard let final = response.url, School.allows(final) else { throw CampusError.unavailable }
        if [401, 403].contains(response.statusCode) || ((200...399).contains(response.statusCode) && School.isLogin(final))
        {
            throw CampusError.expired
        }
        guard (200...299).contains(response.statusCode) else {
            throw CampusError.schoolHTTP(response.statusCode, feature: School.isCoursePage(url) ? "个人课表" : "学校教务")
        }
        if ajax, ![UInt8(91), UInt8(123)].contains(data.first(where: { $0 > 32 }) ?? 0) { throw CampusError.expired }
        return (data, final)
    }

    /// 只对用户选中的普通通知回写，不在会话续期后重放写入。随后从原通知列表核对结果。
    func markNoticeRead(_ id: Int) async throws {
        guard id > 0 else { throw CampusError.invalid("无效的通知编号。") }
        if let renewal { try await renewal.value }
        let url = try endpoint("/student/my-notification/update-notice-state")
        var req = http.request(url)
        req.httpMethod = "POST"
        req.setValue("application/x-www-form-urlencoded; charset=UTF-8", forHTTPHeaderField: "Content-Type")
        req.setValue("XMLHttpRequest", forHTTPHeaderField: "X-Requested-With")
        req.setValue("application/json, text/plain, */*", forHTTPHeaderField: "Accept")
        req.httpBody = Data("noticeIds=\(id)".utf8)
        let (_, response) = try await transport.send(req)
        guard let final = response.url, School.allows(final), !School.isLogin(final),
            ![401, 403].contains(response.statusCode)
        else { throw CampusError.expired }
        guard (200..<300).contains(response.statusCode) else {
            throw CampusError.schoolHTTP(response.statusCode, feature: "通知已读状态")
        }
        let result = try await json("/student/my-notification/get-notices")
        guard result["notices"].list.contains(where: { $0["id"].int == id && $0["read"].yes }) else {
            throw CampusError.invalid("教务系统未确认已读状态，请刷新列表核对。")
        }
    }

    private func renewSession() async throws {
        if let renewal { return try await renewal.value }
        guard transport.cookies.contains(where: { $0.isSchoolLogin }) else { throw CampusError.expired }
        let task = Task {
            _ = try await self.request(School.sso)
            page = nil
            sessionGeneration += 1
        }
        renewal = task
        defer { renewal = nil }
        try await task.value
    }

    /// 同一批失效响应只续期一次。重做完整的只读查询，避免在新会话重放旧的学生关联 ID。
    private func withSession<Value: Sendable>(_ read: () async throws -> Value) async throws -> Value {
        if let renewal { try await renewal.value }
        let generation = sessionGeneration
        do { return try await read() } catch CampusError.expired {
            try Task.checkCancellation()
            if generation == sessionGeneration { try await renewSession() }
            try Task.checkCancellation()
            return try await read()
        }
    }

    func studentAvatar() async throws -> Data {
        try await withSession {
            let page = try await readHTML("/student/for-std/student-info")
            guard let path = AcademicParser.avatarPath(in: page) else { throw CampusError.invalid("学校暂未提供学籍照片。") }
            let url = try endpoint(path)
            var request = http.request(url)
            request.setValue("image/*", forHTTPHeaderField: "Accept")
            request.cachePolicy = .reloadIgnoringLocalCacheData
            let (data, response) = try await transport.send(request, limit: 2 * 1024 * 1024)
            guard let final = response.url, School.allows(final) else { throw CampusError.unavailable }
            if School.isLogin(final) || [401, 403].contains(response.statusCode) { throw CampusError.expired }
            guard final.host == School.host, (200..<300).contains(response.statusCode) else {
                throw CampusError.invalid("暂时无法获取学籍照片，请刷新后重试。")
            }
            return data
        }
    }

    func html(_ path: String) async throws -> String {
        try await withSession { try await readHTML(path) }
    }

    private func readHTML(_ path: String) async throws -> String {
        let (data, _) = try await request(try endpoint(path))
        guard let value = String(data: data, encoding: .utf8) else { throw CampusError.invalid("教务页面编码异常。") }
        return value
    }

    func json(_ path: String, query: [String: String] = [:], body: JSON? = nil) async throws -> JSON {
        try await withSession { try await readJSON(path, query: query, body: body) }
    }

    func json(for feature: Feature, target: (Int) -> (String, [String: String])) async throws -> JSON {
        try await withSession {
            let (path, query) = target(try await studentID(for: feature))
            return try await readJSON(path, query: query, body: nil)
        }
    }

    private func readJSON(_ path: String, query: [String: String], body: JSON?) async throws -> JSON {
        let (data, _) = try await request(try endpoint(path, query), ajax: true, body: body)
        return try JSON.parse(data)
    }

    private func endpoint(_ path: String, _ query: [String: String] = [:]) throws -> URL {
        guard path.hasPrefix("/student/"), !path.contains("..") else { throw CampusError.unavailable }
        var parts = URLComponents()
        parts.scheme = "https"
        parts.host = School.host
        parts.path = path
        return try SchoolHTTP.url(parts, query: query)
    }

    enum Feature: String {
        case grades = "/student/for-std/grade/sheet"
        case lessons = "/student/for-std/lesson-search"
        case textbooks = "/student/for-std/student-info"

        /// 只从本功能在教务站点的最终路径取学生关联 ID，不读查询参数、HTML 中的其他人或跨功能的 ID。
        func studentID(at url: URL) throws -> Int? {
            let invalid = CampusError.invalid("学校未返回该功能的学生身份，请刷新课表后重试。")
            guard School.allows(url), url.host == School.host else { throw invalid }
            let path = url.path(percentEncoded: true)
            if path == rawValue || path == rawValue + "/" { return nil }
            guard path.hasPrefix(rawValue + "/"),
                let match = String(path.dropFirst(rawValue.count)).wholeMatch(
                    of: #/\/(?:info|index|semester-index|search-index)\/([1-9][0-9]*)\/?/#),
                let id = Int(match.1)
            else { throw invalid }
            return id
        }
    }

    private func studentID(for feature: Feature) async throws -> Int {
        let (_, landing) = try await request(try endpoint(feature.rawValue))
        if let id = try feature.studentID(at: landing) { return id }
        // 部分旧版教务直接显示入口页。仅在没有跳转时兼容课表页的 personId。
        if let page { return page.personID }
        let value = try SchoolPage(await readHTML(School.timetable.path))
        page = value
        return value.personID
    }

    func loadTerm(
        id: Int? = nil, previous: Term? = nil, initialPage: String? = nil,
        monday: Date? = nil
    ) async throws -> ImportedTerm {
        let current: SchoolPage
        if let initialPage {
            current = try SchoolPage(initialPage)
        } else {
            current = try SchoolPage(await html(School.timetable.path))
        }
        page = current
        let semester: Semester
        if let id {
            guard let selected = current.semesters.first(where: { $0.id == id }) else {
                throw CampusError.invalid("学校本次未提供该学期。")
            }
            semester = selected
        } else {
            semester = current.current
        }
        let sid = semester.id
        let printData = try await json(
            "/student/for-std/course-table/semester/\(sid)/print-data",
            query: ["semesterId": "\(sid)", "hasExperiment": "true"])
        let detail = try? await json("/student/ws/semester/get/\(sid)")
        var remarks: [Int: String] = [:]
        let ids = Set(
            printData["studentTableVms"][0]["activities"].list.compactMap {
                $0["lessonId"].int ?? $0["lesson_id"].int
            }.filter { $0 > 0 })
        if !ids.isEmpty, ids.count <= 300,
            let details = try? await json(
                "/student/ws/schedule-table/datum", body: ["lessonIds": .array(ids.sorted().map(JSON.int))]),
            details["result"]["lessonList"].isArray
        {
            for row in details["result"]["lessonList"].list {
                if let id = row["id"].int ?? row["lessonId"].int { remarks[id] = row.pick("scheduleRemark", "remark") }
            }
        } else if let previous, previous.id == sid {
            for course in previous.courses {
                if let id = course.lessonID { remarks[id] = course.remark }
            }
        }
        try Task.checkCancellation()
        return try TimetableImport.school(
            page: current, semester: semester, printData: printData,
            detail: detail ?? .null, monday: monday ?? (previous?.id == sid ? previous?.firstMonday : nil),
            remarks: remarks)
    }
}
