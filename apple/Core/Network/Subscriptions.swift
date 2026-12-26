import Foundation

enum Subscription: String, CaseIterable, Sendable {
    case ics, widget
    var name: String { self == .ics ? "日历订阅" : "小组件订阅" }
    var key: String { rawValue + "_url" }
    var suffix: String { self == .ics ? ".ics" : ".json" }
}

extension ServiceAddress {
    /// 只有当前服务路径下合法的订阅地址可以交给外部应用。
    func subscription(_ text: String, kind: Subscription) -> URL? {
        guard let parts = URLComponents(string: text), let result = parts.url,
            parts.user == nil, parts.password == nil, parts.query == nil, parts.fragment == nil,
            parts.scheme == url.scheme, parts.host?.lowercased() == url.host?.lowercased(), parts.port == url.port,
            parts.percentEncodedPath == parts.path, result.lastPathComponent.hasSuffix(kind.suffix)
        else { return nil }
        let token = String(result.lastPathComponent.dropLast(kind.suffix.count))
        let base = url.path == "/" ? "" : url.path
        guard token.wholeMatch(of: /[a-zA-Z0-9_-]{12,160}/) != nil,
            parts.path == base + "/" + kind.rawValue + "/" + token + kind.suffix
        else { return nil }
        return result
    }
}
