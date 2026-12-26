import Foundation

struct SchoolCredentials: Codable, Sendable {
    var cookies: [SessionCookie]
    var userAgent: String
}

/// 与网页服务连接完全隔离。学校会话只用于教学系统和统一认证。
actor SchoolClient {
    private let transport: Transport
    let portal = MobilePortal()
    var selectionSession: (key: String, expires: Date)?
    private let userAgent: String
    private var page: SchoolPage?
    private var renewal: Task<Void, Error>?

    init(_ credentials: SchoolCredentials) {
        userAgent = credentials.userAgent
        transport = Transport(school: true, cookies: credentials.cookies.filter(\.school))
    }

    var credentials: SchoolCredentials {
        SchoolCredentials(cookies: transport.cookies.filter(\.school), userAgent: userAgent)
    }

    private func request(_ url: URL, ajax: Bool = false, body: JSON? = nil) async throws -> (Data, URL) {
        guard School.allows(url) else { throw CampusError.invalid("只允许连接学校教务与统一身份认证。") }
        var request = URLRequest(url: url, timeoutInterval: 25)
        if !userAgent.isEmpty { request.setValue(userAgent, forHTTPHeaderField: "User-Agent") }
        if ajax {
            request.setValue("application/json", forHTTPHeaderField: "Accept")
            request.setValue("XMLHttpRequest", forHTTPHeaderField: "X-Requested-With")
            request.setValue(School.timetable.absoluteString, forHTTPHeaderField: "Referer")
        }
        if let body {
            request.httpMethod = "POST"
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            request.httpBody = try JSONEncoder().encode(body)
        }
        let (data, response) = try await transport.send(request)
        guard let final = response.url, School.allows(final) else { throw CampusError.unavailable }
        if School.isLogin(final) || [401, 403].contains(response.statusCode) { throw CampusError.expired }
        guard (200...299).contains(response.statusCode) else {
            throw CampusError.server(response.statusCode, "学校暂时无法完成请求（\(response.statusCode)）。")
        }
        if ajax, ![UInt8(91), UInt8(123)].contains(data.first(where: { $0 > 32 }) ?? 0) { throw CampusError.expired }
        return (data, final)
    }

    /// 失效后至多重新走一次官方 SSO。多个并发的学业请求共用这次续期。
    private func load(_ url: URL, ajax: Bool = false, body: JSON? = nil) async throws -> (Data, URL) {
        do { return try await request(url, ajax: ajax, body: body) } catch CampusError.expired {
            guard transport.cookies.contains(where: { $0.name == "CASTGC" }) else { throw CampusError.expired }
            if let renewal {
                try await renewal.value
            } else {
                let task = Task { _ = try await self.request(School.sso) }
                renewal = task
                defer { renewal = nil }
                try await task.value
            }
            try Task.checkCancellation()
            return try await request(url, ajax: ajax, body: body)
        }
    }

    func html(_ path: String) async throws -> String {
        let (data, _) = try await load(try endpoint(path))
        guard let value = String(data: data, encoding: .utf8) else { throw CampusError.invalid("教务页面编码异常。") }
        return value
    }

    func json(_ path: String, query: [String: String] = [:], body: JSON? = nil) async throws -> JSON {
        let (data, _) = try await load(try endpoint(path, query), ajax: true, body: body)
        return try JSON.parse(data)
    }

    private func endpoint(_ path: String, _ query: [String: String] = [:]) throws -> URL {
        guard path.hasPrefix("/student/"), !path.contains("..") else { throw CampusError.unavailable }
        var parts = URLComponents()
        parts.scheme = "https"
        parts.host = School.host
        parts.path = path
        if !query.isEmpty { parts.queryItems = query.map { URLQueryItem(name: $0.key, value: $0.value) } }
        guard let result = parts.url else { throw CampusError.unavailable }
        return result
    }

    func person() async throws -> Int {
        if let page { return page.personID }
        let value = try SchoolPage(await html(School.timetable.path))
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
