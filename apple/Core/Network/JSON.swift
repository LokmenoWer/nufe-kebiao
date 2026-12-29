import Foundation

/// API 同时使用数字与数字字符串。只在字段边界转换，不让未校验的数据直接替换课表。
enum JSON: Codable, Sendable, Equatable, ExpressibleByStringLiteral, ExpressibleByDictionaryLiteral,
    ExpressibleByArrayLiteral, ExpressibleByBooleanLiteral, ExpressibleByIntegerLiteral
{
    case null, bool(Bool), number(Double), string(String), object([String: JSON]), array([JSON])

    init(stringLiteral value: String) { self = .string(value) }
    init(booleanLiteral value: Bool) { self = .bool(value) }
    init(integerLiteral value: Int) { self = .number(Double(value)) }
    init(dictionaryLiteral elements: (String, JSON)...) {
        self = .object(Dictionary(uniqueKeysWithValues: elements))
    }
    init(arrayLiteral elements: JSON...) { self = .array(elements) }
    static func int(_ value: Int) -> JSON { .number(Double(value)) }

    init(from decoder: Decoder) throws {
        let one = try decoder.singleValueContainer()
        if one.decodeNil() {
            self = .null
        } else if let value = try? one.decode(Bool.self) {
            self = .bool(value)
        } else if let value = try? one.decode(Double.self) {
            self = .number(value)
        } else if let value = try? one.decode(String.self) {
            self = .string(value)
        } else if let value = try? one.decode([JSON].self) {
            self = .array(value)
        } else {
            self = .object(try one.decode([String: JSON].self))
        }
    }
    func encode(to encoder: Encoder) throws {
        var one = encoder.singleValueContainer()
        switch self {
        case .null: try one.encodeNil()
        case .bool(let value): try one.encode(value)
        case .number(let value): try one.encode(value)
        case .string(let value): try one.encode(value)
        case .array(let value): try one.encode(value)
        case .object(let value): try one.encode(value)
        }
    }

    static func parse(_ data: Data) throws -> JSON {
        guard !data.isEmpty, data.count <= 8 * 1024 * 1024,
            let json = try? JSONDecoder().decode(JSON.self, from: data)
        else {
            throw CampusError.invalid("数据过大或 JSON 格式不正确。")
        }
        return json
    }
    var text: String {
        switch self {
        case .string(let value): return value.trimmed
        case .number(let value): return Int(exactly: value).map(String.init) ?? String(value)
        default: return ""
        }
    }
    var int: Int? {
        switch self {
        case .number(let value): Int(exactly: value)
        case .string(let value): Int(value.trimmed)
        default: nil
        }
    }
    var double: Double? {
        switch self {
        case .number(let value): value
        case .string(let value): Double(value.trimmed).flatMap { $0.isFinite ? $0 : nil }
        default: nil
        }
    }
    var date: Date? {
        guard let value = double, (0...7_258_118_400).contains(value) else { return nil }
        return Date(timeIntervalSince1970: value)
    }
    var yes: Bool { self == .bool(true) || int == 1 || text.lowercased() == "true" }
    var fields: [String: JSON] { if case .object(let value) = self { return value }; return [:] }
    var list: [JSON] { if case .array(let value) = self { return value }; return [] }
    var strings: [String] { list.map(\.text).filter { !$0.isEmpty } }
    var isArray: Bool { if case .array = self { return true }; return false }
    subscript(_ key: String) -> JSON { fields[key] ?? .null }
    subscript(_ index: Int) -> JSON { list.indices.contains(index) ? list[index] : .null }

    func pick(_ keys: String...) -> String {
        for key in keys where !self[key].text.isEmpty { return self[key].text }
        return ""
    }
}

enum CampusError: LocalizedError, Equatable, Sendable {
    case invalid(String)
    case server(Int, String)
    case responseCode(Int)
    case expired
    case unavailable
    case interrupted
    case missingCalendar(String)

    static func schoolHTTP(_ status: Int, feature: String) -> CampusError {
        .server(status, "\(feature)暂时不可用（HTTP \(status)）。请稍后重试。")
    }

    var errorDescription: String? {
        switch self {
        case .invalid(let text), .server(_, let text): text
        case .responseCode(let code): "教务接口返回错误码 \(code)，请稍后再试。"
        case .expired: "登录已过期，请重新登录。之前的课表仍可离线查看。"
        case .unavailable: "暂时无法连接，请检查网络后重试。"
        case .interrupted: "请求已取消。"
        case .missingCalendar(let name): "学期 \(name) 缺少校历，请指定第 1 周的周一。"
        }
    }
    var requiresLogin: Bool {
        if case .server(401, _) = self { return true }
        return self == .expired
    }
}
