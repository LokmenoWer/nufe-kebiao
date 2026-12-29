import Foundation

/// 与仓库移动教务接口保持一致。只向固定的学校地址发送对应请求，每一跳使用隔离会话。
actor MobilePortal {
    static let origin = "https://jwapp.nufe.edu.cn"
    static let home = origin + "/uniapp/index.html"
    static let login = origin + "/eams-door/jwt/cas/login"
    static let signIn = CampusError.invalid("移动教务授权已失效，请在「我的」中更新学校登录会话。")
    private var session: (token: String, until: Date)?
    private var acquiring: Task<String, Error>?
    private let http: SchoolHTTP

    init(http: SchoolHTTP) {
        self.http = http
    }

    enum Endpoint: Sendable {
        case courses(Int), classmates(Int), semesters, holidays(Int), todos
        case rooms(Int, String, Int), room(Int, Int)

        var parameters: (String, [String: String]) {
            switch self {
            case .courses(let id): ("/lesson/student/course-table/\(id)", [:])
            case .classmates(let id): ("/lesson/student/class-mates/\(id)", [:])
            case .semesters: ("/calendar/get-all-semesters", [:])
            case .holidays(let id): ("/calendar/get-calendar-event", ["semesterId": "\(id)"])
            case .todos: ("/todo/getTodos", [:])
            case .rooms(let sid, let query, let page):
                ("/lesson/room/searchRooms", ["semesterAssoc": "\(sid)", "name": query, "queryPage__": "\(page),30"])
            case .room(let sid, let id): ("/lesson/room/getLessons", ["semesterAssoc": "\(sid)", "roomAssoc": "\(id)"])
            }
        }
        var door: Bool {
            switch self {
            case .semesters, .holidays, .todos: true
            default: false
            }
        }
    }

    static func redirect(_ location: String, to expected: String) throws -> [String: String] {
        guard var components = URLComponents(string: location), components.fragment == nil,
            let items = components.queryItems, (1...4).contains(items.count)
        else { throw signIn }
        components.query = nil
        guard components.string == expected else { throw signIn }
        var values: [String: String] = [:]
        for item in items {
            guard let value = item.value, values[item.name] == nil, value.utf8.count <= 8192 else { throw signIn }
            values[item.name] = value
        }
        return values
    }

    private static func exchange(_ cookies: [SessionCookie], http: SchoolHTTP) async throws -> String {
        let auth = cookies.filter {
            [School.auth, "." + School.auth].contains($0.domain.lowercased()) && ($0.expires ?? .distantFuture) > .now
        }
        guard auth.contains(where: \.isSchoolLogin) else { throw signIn }
        func hop(_ base: String, params: [String: String], client: Transport, to expected: String) async throws -> [String:
            String]
        {
            guard let components = URLComponents(string: base) else { throw signIn }
            let url = try SchoolHTTP.url(components, query: params)
            let (_, response) = try await client.send(http.request(url, timeout: 15), limit: 1_048_576)
            if response.statusCode == 429 || response.statusCode >= 500 {
                throw CampusError.schoolHTTP(response.statusCode, feature: "移动教务认证")
            }
            guard [301, 302, 303, 307, 308].contains(response.statusCode),
                let location = response.value(forHTTPHeaderField: "Location")
            else { throw signIn }
            return try redirect(location, to: expected)
        }

        let callback = try await hop(
            "https://" + School.auth + "/authserver/login",
            params: ["service": login + "?redirect_uri=" + home],
            client: http.session(cookies: auth), to: login)
        guard callback.count == 2, callback["redirect_uri"] == home, callback["ticket"]?.isEmpty == false else {
            throw signIn
        }
        let landing = try await hop(login, params: callback, client: http.session(), to: home)
        guard Set(landing.keys).isSubset(of: ["state", "idToken"]),
            let token = landing["idToken"], !token.isEmpty, token.utf8.allSatisfy({ (33...126).contains($0) })
        else { throw signIn }
        return token
    }

    private func access(_ cookies: [SessionCookie]) async throws -> String {
        if let session, session.until > .now { return session.token }
        if let acquiring { return try await acquiring.value }
        let task = Task { try await Self.exchange(cookies, http: http) }
        acquiring = task
        defer { acquiring = nil }
        let token = try await task.value
        session = (token, Date(timeIntervalSinceNow: 30 * 60))
        return token
    }

    func get(_ endpoint: Endpoint, cookies: [SessionCookie]) async throws -> JSON {
        let (path, params) = endpoint.parameters
        guard
            let parts = URLComponents(
                string: Self.origin + (endpoint.door ? "/eams-door" : "/eams-micro-server") + "/api/v1" + path)
        else { throw CampusError.unavailable }
        let url = try SchoolHTTP.url(parts, query: params)
        for attempt in 0...1 {
            try Task.checkCancellation()
            let token = try await access(cookies)
            var request = http.request(url, timeout: 20)
            let todo: Bool = {
                if case .todos = endpoint { return true }; return false
            }()
            request.setValue("application/json", forHTTPHeaderField: "Accept")
            request.setValue(token, forHTTPHeaderField: "X-Id-Token")
            if todo {
                request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
                request.setValue(token, forHTTPHeaderField: "X-FORWARD-ID-TOKEN")
                request.setValue("JWTToken  " + token, forHTTPHeaderField: "Authorization")
                request.setValue("Web", forHTTPHeaderField: "X-Device-Info")
                request.setValue("", forHTTPHeaderField: "X-Terminal-Info")
            } else {
                request.setValue("application/json;charset=UTF-8", forHTTPHeaderField: "Content-Type")
                request.setValue(token, forHTTPHeaderField: "Authorization")
                request.setValue(token, forHTTPHeaderField: "userToken")
            }
            let (data, response) = try await http.session().send(request)
            if response.statusCode == 429 || response.statusCode >= 500 {
                throw CampusError.schoolHTTP(response.statusCode, feature: "移动教务")
            }
            let value: JSON
            if response.statusCode == 200 {
                do {
                    value = try JSON.parse(SchoolPayload.checked(data, ajax: true))
                } catch CampusError.expired {
                    if session?.token == token { session = nil }
                    if attempt == 0 { continue }
                    throw Self.signIn
                }
            } else {
                value = .null
            }
            let result = value.pick("result", "code").or("0")
            if response.statusCode == 401 || (300..<400).contains(response.statusCode) || result == "401" {
                if session?.token == token { session = nil }
                if attempt == 0 { continue }
                throw Self.signIn
            }
            if let code = Int(result), code == 429 || (500...599).contains(code) {
                throw CampusError.responseCode(code)
            }
            guard response.statusCode == 200, ["0", "200"].contains(result), value["success"] != .bool(false) else {
                throw CampusError.invalid("学校移动教务暂未提供此项数据，请确认该服务已开放。")
            }
            if todo {
                if value["todos"].isArray { return value["todos"] }
                if value["data"]["todos"].isArray { return value["data"]["todos"] }
            }
            guard value["data"] != .null else { throw CampusError.invalid("移动教务没有返回数据。") }
            return value["data"]
        }
        throw Self.signIn
    }
}
