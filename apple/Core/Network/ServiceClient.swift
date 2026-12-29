import Foundation

/// 仅用于本站明确给出 Retry-After 的学期刷新，不重试选课或账号操作。
struct SemesterCooldown: LocalizedError, Sendable {
    let seconds: Int
    var errorDescription: String? { "课表刷新过于频繁，请 \(seconds) 秒后重试。" }
}

struct ServiceCredentials: Codable, Sendable {
    var address: ServiceAddress
    var cookies: [SessionCookie]
    var csrf: String
}

/// 只请求已选服务的 /api/，明确设置 Origin，所有已登录写操作照常携带 CSRF。
actor ServiceClient {
    let address: ServiceAddress
    private let transport: Transport
    private var csrf: String
    var selectionWriteInFlight = false

    init(_ address: ServiceAddress, protocolClass: URLProtocol.Type? = nil) {
        self.address = address
        self.transport = Transport(protocolClass: protocolClass)
        csrf = ""
    }
    init(credentials: ServiceCredentials) {
        address = credentials.address
        csrf = credentials.csrf
        transport = Transport(cookies: credentials.cookies)
    }
    var credentials: ServiceCredentials {
        let cookies = transport.cookies.filter { ["kb_session", "kb_dev"].contains($0.name) }
        return ServiceCredentials(address: address, cookies: cookies, csrf: csrf)
    }

    func call(_ path: String, query: [String: String] = [:], body: JSON? = nil, put: Bool = false) async throws -> JSON {
        let url = try address.endpoint(path, query: query)
        var request = URLRequest(url: url, timeoutInterval: body == nil ? 35 : 100)
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.setValue(address.origin, forHTTPHeaderField: "Origin")
        if let body {
            request.httpMethod = put ? "PUT" : "POST"
            request.httpBody = try JSONEncoder().encode(body)
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            if !csrf.isEmpty { request.setValue(csrf, forHTTPHeaderField: "X-CSRF-Token") }
        }
        let (data, response) = try await transport.send(request)
        guard (200..<300).contains(response.statusCode) else {
            if path == "/api/refresh", response.statusCode == 429,
                let seconds = response.value(forHTTPHeaderField: "Retry-After").flatMap(Int.init),
                (1...60).contains(seconds)
            {
                throw SemesterCooldown(seconds: seconds)
            }
            let json = try? JSON.parse(data)
            let message = json?.pick("detail", "message") ?? ""
            let fallback: String
            switch response.statusCode {
            case 401: fallback = "登录已失效，请重新登录。"
            case 403: fallback = "请求被拒绝，请重新登录。"
            case 429: fallback = "操作太频繁，请稍后重试。"
            case 300..<400: fallback = "服务地址发生跳转，请直接填写最终 HTTPS 地址。"
            default: fallback = "服务请求失败（\(response.statusCode)）。"
            }
            throw CampusError.server(response.statusCode, String(message.prefix(300)).or(fallback))
        }
        let value = try JSON.parse(data)
        if path == "/api/me" || (Self.loginFinalizers.contains(path) && value["ok"].yes) {
            guard !value["csrf"].text.isEmpty else { throw CampusError.invalid("登录结果缺少会话校验信息。") }
            csrf = value["csrf"].text
        }
        return value
    }

    // 取消、重发、换图的成功回执不代表创建了一次新会话。
    private static let loginFinalizers: Set<String> = [
        "/api/login", "/api/login/captcha", "/api/login/slider", "/api/login/sms/verify",
        "/api/login/qr/start", "/api/login/qr/poll", "/api/login/qr/refresh",
    ]

    func studentAvatar() async throws -> Data {
        let url = try address.endpoint("/api/student/avatar", query: [:])
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 25)
        request.setValue("image/*", forHTTPHeaderField: "Accept")
        let (data, response) = try await transport.send(request, limit: 2 * 1024 * 1024)
        guard (200..<300).contains(response.statusCode), response.mimeType?.hasPrefix("image/") == true else {
            throw CampusError.server(response.statusCode, "暂时无法获取学籍照片，请刷新后重试。")
        }
        return data
    }

    func loadTerm(id: Int? = nil, refresh: Bool = false, monday: Date? = nil, previous: Term? = nil) async throws
        -> ImportedTerm
    {
        let value: JSON
        if refresh {
            let body: JSON = id.map { ["semester_id": .int($0)] } ?? [:]
            let response = try await call("/api/refresh", body: body)
            let status = response["status"].text
            if ["captcha", "needs_rebind", "deleted", "expired"].contains(status) { throw CampusError.expired }
            guard response["ok"].yes, !["error", "device", "cooldown"].contains(status) else {
                throw CampusError.invalid(String(response["message"].text.prefix(300)).or("本次未能更新课表，已保留本机记录。"))
            }
            value = response["timetable"]
        } else {
            do {
                value = try await call("/api/timetable", query: id.map { ["semester_id": "\($0)"] } ?? [:])
            } catch CampusError.server(404, _) where id != nil {
                return try await loadTerm(id: id, refresh: true, monday: monday, previous: previous)
            }
        }
        let result = try TimetableImport.service(value, monday: monday, previous: previous)
        if let id, result.term.id != id { throw CampusError.invalid("返回学期与所选学期不一致。") }
        return result
    }

    static func feed(_ url: URL, refresh: Bool = false) async throws -> FeedImport {
        let valid = try ServiceAddress.feed(url.absoluteString)
        let target = refresh ? valid.appending(queryItems: [URLQueryItem(name: "refresh", value: "1")]) : valid
        var request = URLRequest(url: target, timeoutInterval: 30)
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        let (data, result) = try await Transport().send(request, limit: 2_097_152)
        if [401, 403, 404, 410].contains(result.statusCode) {
            throw CampusError.server(401, "链接已失效，请重新复制小组件链接。")
        }
        guard result.statusCode == 200 else { throw CampusError.unavailable }
        return try FeedImport(JSON.parse(data))
    }
}
