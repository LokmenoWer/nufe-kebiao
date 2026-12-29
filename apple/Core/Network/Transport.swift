import Foundation

struct ServiceAddress: Codable, Sendable, Hashable {
    static let primary = ServiceAddress(url: URL(string: "https://kebiao.nufe.wiki")!)
    let url: URL
    private init(url: URL) { self.url = url }

    init(_ value: String) throws {
        let invalid = CampusError.invalid("请填写 HTTPS 服务地址，不含账号、参数或片段。")
        guard var parts = URLComponents(string: value.trimmed), let host = parts.host, !host.isEmpty,
            parts.user == nil, parts.password == nil, parts.query == nil, parts.fragment == nil,
            !parts.path.contains(".."), !parts.path.contains("\\")
        else { throw invalid }
        var allowed = parts.scheme?.lowercased() == "https"
        #if DEBUG
        allowed = allowed || (parts.scheme == "http" && ["localhost", "127.0.0.1", "[::1]"].contains(host))
        #endif
        guard allowed else { throw invalid }
        while parts.path.hasSuffix("/") { parts.path.removeLast() }
        guard let url = parts.url else { throw invalid }
        self.url = url
    }
    var origin: String {
        var parts = URLComponents(url: url, resolvingAgainstBaseURL: false)!
        parts.path = ""
        return parts.string!
    }
    func endpoint(_ path: String, query: [String: String] = [:]) throws -> URL {
        guard path.hasPrefix("/api/"), !path.contains(".."), !path.contains("?") else {
            throw CampusError.invalid("请求路径不正确。")
        }
        var parts = URLComponents(url: url, resolvingAgainstBaseURL: false)!
        parts.path += path
        if !query.isEmpty {
            parts.queryItems = query.keys.sorted().map { URLQueryItem(name: $0, value: query[$0]) }
            parts.percentEncodedQuery = parts.percentEncodedQuery?.replacingOccurrences(of: "+", with: "%2B")
        }
        guard let result = parts.url else { throw CampusError.invalid("服务地址格式错误。") }
        return result
    }

    static func feed(_ text: String) throws -> URL {
        let invalid = CampusError.invalid("请粘贴设置中的小组件链接，格式为 https://站点/widget/…​.json。")
        guard let parts = URLComponents(string: text.trimmed), let url = parts.url,
            parts.query == nil, parts.fragment == nil, parts.user == nil, parts.password == nil,
            parts.percentEncodedPath.range(
                of: #"/(?:widget|mobile)/[a-zA-Z0-9_-]{12,160}\.json$"#,
                options: .regularExpression) != nil
        else { throw invalid }
        _ = try ServiceAddress(url.deletingLastPathComponent().deletingLastPathComponent().absoluteString)
        return url
    }
}

enum School {
    // WebKit 规则不支持正则中的 | 运算符，各域名须分别编译。
    static let assetRules = #"""
        [
          {"trigger":{"url-filter":".*"},"action":{"type":"block"}},
          {"trigger":{"url-filter":"^https://authserver\\.nufe\\.edu\\.cn(:443)?/"},"action":{"type":"ignore-previous-rules"}},
          {"trigger":{"url-filter":"^https://jwxt\\.nufe\\.edu\\.cn(:443)?/"},"action":{"type":"ignore-previous-rules"}},
          {"trigger":{"url-filter":"^data:"},"action":{"type":"ignore-previous-rules"}},
          {"trigger":{"url-filter":"^blob:"},"action":{"type":"ignore-previous-rules"}}
        ]
        """#

    static let host = "jwxt.nufe.edu.cn"
    static let auth = "authserver.nufe.edu.cn"
    static let sso = URL(string: "https://jwxt.nufe.edu.cn/student/sso/login")!
    static let timetable = URL(string: "https://jwxt.nufe.edu.cn/student/for-std/course-table")!

    static func allows(_ url: URL) -> Bool {
        url.scheme?.lowercased() == "https" && (url.port ?? 443) == 443 && url.user == nil && url.password == nil
            && [host, auth].contains(url.host?.lowercased() ?? "")
    }
    static func isCoursePage(_ url: URL) -> Bool {
        allows(url) && url.host == host && (url.path == timetable.path || url.path.hasPrefix(timetable.path + "/"))
    }
    static func isLogin(_ url: URL) -> Bool {
        url.host == auth || url.path == "/student/login"
    }
}

/// 每次连接独占内存 Cookie 仓库，禁用磁盘 HTTP 缓存和系统凭据。快照只进入本机加密文件。
struct SessionCookie: Codable, Sendable, Hashable {
    var name: String
    var value: String
    var domain: String
    var path: String
    var expires: Date?
    var secure: Bool
    var httpOnly: Bool

    init(_ cookie: HTTPCookie) {
        name = cookie.name
        value = cookie.value
        domain = cookie.domain
        path = cookie.path
        expires = cookie.expiresDate
        secure = cookie.isSecure
        httpOnly = cookie.isHTTPOnly
    }
    var cookie: HTTPCookie? {
        var properties: [HTTPCookiePropertyKey: Any] = [
            .name: name, .value: value, .domain: domain, .path: path, .version: "0",
        ]
        if let expires { properties[.expires] = expires }
        if secure { properties[.secure] = "TRUE" }
        if httpOnly { properties[HTTPCookiePropertyKey(rawValue: "HttpOnly")] = "TRUE" }
        return HTTPCookie(properties: properties)
    }
    var school: Bool {
        if name == "CASTGC" { return isSchoolLogin }
        return [School.host, "." + School.host, School.auth, "." + School.auth, ".nufe.edu.cn"].contains(
            domain.lowercased())
    }
    var isSchoolLogin: Bool {
        name == "CASTGC" && !value.isEmpty && (expires ?? .distantFuture) > .now
            && [School.auth, "." + School.auth].contains(domain.lowercased())
    }
}

private final class RedirectPolicy: NSObject, URLSessionTaskDelegate {
    let school: Bool
    init(school: Bool) { self.school = school }
    func urlSession(
        _ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest
    ) async -> URLRequest? {
        guard school, request.httpMethod == "GET", let url = request.url, School.allows(url) else { return nil }
        return request
    }
}

final class Transport: Sendable {
    private let session: URLSession
    private let store: HTTPCookieStorage?
    private let delegate: RedirectPolicy

    init(school: Bool = false, cookies: [SessionCookie] = [], protocolClass: URLProtocol.Type? = nil) {
        let config = URLSessionConfiguration.ephemeral
        if let protocolClass { config.protocolClasses = [protocolClass] }
        config.urlCache = nil
        config.urlCredentialStorage = nil
        config.requestCachePolicy = .reloadIgnoringLocalCacheData
        config.timeoutIntervalForResource = 120
        config.httpShouldSetCookies = true
        config.httpCookieAcceptPolicy = .always
        config.httpMaximumConnectionsPerHost = school ? 2 : 4
        store = config.httpCookieStorage
        for item in cookies where !school || item.school {
            if let cookie = item.cookie { store?.setCookie(cookie) }
        }
        delegate = RedirectPolicy(school: school)
        session = URLSession(configuration: config, delegate: delegate, delegateQueue: nil)
    }
    deinit { session.invalidateAndCancel() }
    var cookies: [SessionCookie] { (store?.cookies ?? []).map(SessionCookie.init) }

    func send(_ request: URLRequest, limit: Int = 8 * 1024 * 1024) async throws -> (Data, HTTPURLResponse) {
        try Task.checkCancellation()
        do {
            let (stream, raw) = try await session.bytes(for: request)
            guard let response = raw as? HTTPURLResponse else { throw CampusError.unavailable }
            let tooLarge = CampusError.invalid("返回内容过大，已取消本次请求。")
            guard response.expectedContentLength <= limit else { stream.task.cancel(); throw tooLarge }
            var data = Data()
            if response.expectedContentLength > 0 { data.reserveCapacity(Int(response.expectedContentLength)) }
            for try await byte in stream {
                if data.count % 16384 == 0, Task.isCancelled { stream.task.cancel(); throw CancellationError() }
                if data.count >= limit { stream.task.cancel(); throw tooLarge }
                data.append(byte)
            }
            try Task.checkCancellation()
            return (data, response)
        } catch let error as CampusError { throw error } catch {
            if Task.isCancelled || (error as? URLError)?.code == .cancelled { throw CancellationError() }
            if (error as? URLError)?.code == .timedOut { throw CampusError.invalid("请求超时，请稍后重试。") }
            throw CampusError.unavailable
        }
    }
}
