import Foundation

/// 学校网关可能以 HTTP 200 返回统一认证页、维护页或错误对象。
/// 只在有登录凭据失效的明确信号时续期，避免清掉可用会话或反复请求。
enum SchoolPayload {
    static func checked(_ data: Data, ajax: Bool) throws -> Data {
        let bytes = data.starts(with: [0xef, 0xbb, 0xbf]) ? data.dropFirst(3) : data[...]
        guard let start = bytes.first(where: { $0 > 32 }) else {
            throw CampusError.invalid("学校返回空响应，已保留本机记录，请稍后再试。")
        }
        if start == 91 || start == 123 { return Data(bytes) }
        let page = String(decoding: bytes.prefix(48 * 1024), as: UTF8.self).lowercased()
        let hasForm =
            page.contains("<form") && (page.contains("authserver/login") || page.contains("loginform"))
            && (page.contains("password") || page.contains("统一身份认证"))
        let shortMessage =
            page.utf8.count < 8192
            && ["请登录", "请先登录", "登录已过期", "未登录", "会话已失效", "session expired"].contains { page.contains($0) }
        if hasForm || shortMessage { throw CampusError.expired }
        if page.contains("500 internal server error") { throw CampusError.responseCode(500) }
        if page.contains("whitelabel error page")
            || page.contains("<title>系统维护") || page.contains("<title>系统错误")
        {
            throw CampusError.invalid("教务系统返回了错误页。当前课表和登录记录已保留，请稍后再试。")
        }
        guard !ajax else { throw CampusError.invalid("教务接口返回了非预期页面，已保留本机记录。请检查校园网后重试。") }
        return Data(bytes)
    }

    static func json(_ data: Data) throws -> JSON {
        let value = try JSON.parse(data)
        guard !value.fields.isEmpty else { return value }
        let failure = value["success"] == .bool(false) || !value["error"].text.isEmpty || !value["exception"].text.isEmpty
        if let status = value["status"].int ?? (failure ? value["code"].int : nil) {
            if [401, 403].contains(status) { throw CampusError.expired }
            if (400..<600).contains(status) { throw CampusError.responseCode(status) }
        }
        if failure { throw CampusError.invalid("教务系统未能完成请求，请稍后再试。") }
        return value
    }
}
