import Foundation

/// 仅保留本次运行的匿名汇总。不持有请求对象、参数、服务器消息、响应正文或网络地址。
struct ConnectionHistory: Sendable {
    enum Action: Sendable {
        case timetable
        case read(AcademicRequest)
        case markRead
        case avatar
        case selection, counts, account, profile

        fileprivate var name: String {
            switch self {
            case .timetable: "个人课表"
            case .read(let request): request.schoolTitle
            case .markRead: "通知已读回执"
            case .avatar: "学籍照片"
            case .selection: "选课计划操作"
            case .counts: "选课人数"
            case .account: "账号服务"
            case .profile: "账号状态"
            }
        }
    }

    enum Result: Equatable, Sendable {
        case success, cached, stale, session, offline, timeout, network, unavailable, rejected, missingCalendar
        case http(Int)
        case payload(Int)

        static func failure(_ error: any Error) -> Self? {
            if error is CancellationError { return nil }
            if error is SemesterCooldown { return .http(429) }
            if let error = error as? URLError {
                switch error.code {
                case .cancelled: return nil
                case .timedOut: return .timeout
                case .notConnectedToInternet: return .offline
                default: return .network
                }
            }
            guard let error = error as? CampusError else { return .unavailable }
            switch error {
            case .server(let status, _): return (400...599).contains(status) ? .http(status) : .rejected
            case .responseCode(let code): return (400...599).contains(code) ? .payload(code) : .rejected
            case .expired: return .session
            case .unavailable: return .unavailable
            case .missingCalendar: return .missingCalendar
            case .invalid: return .rejected
            case .interrupted: return nil
            }
        }

        var failed: Bool { self != .success && self != .cached }

        var label: String {
            switch self {
            case .http(let code): "HTTP \(code)"
            case .payload(let code): "接口错误码 \(code)"
            case .session: "会话已失效"
            case .offline: "设备离线"
            case .timeout: "请求超时"
            case .network: "网络错误"
            case .unavailable: "未能完成"
            case .rejected: "未通过校验"
            case .missingCalendar: "校历缺失"
            case .success: "成功"
            case .cached: "服务缓存"
            case .stale: "旧记录"
            }
        }

        var advice: String {
            switch self {
            case .http(429), .payload(429): "请求过于频繁，请稍后再试。"
            case .http(let code) where code >= 500, .payload(let code) where code >= 500: "服务返回错误。请稍后重试，若多次出现可复制故障摘要。"
            case .session, .http(401): "请返回「我的」更新登录会话或更换订阅地址。"
            case .offline, .timeout, .network: "请检查网络。学校入口可能需要校园网。"
            case .missingCalendar: "请先核对第一周周一。"
            case .stale: "上游暂未更新，请核对上次更新时间。"
            case .success, .cached: ""
            default: "请查看对应功能页的说明，核对数据和访问权限。"
            }
        }
    }

    struct Entry: Identifiable, Sendable {
        let id = UUID()
        let time: Date
        let feature: String
        let result: Result
        var line: String { [Campus.stamp(time), feature, result.label].joinedNonempty() }
    }

    private(set) var entries: [Entry] = []
    static let limit = 40

    mutating func add(_ action: Action, _ result: Result?, time: Date = .now) {
        guard let result else { return }
        entries.insert(Entry(time: time, feature: action.name, result: result), at: 0)
        if entries.count > Self.limit { entries.removeLast(entries.count - Self.limit) }
    }

    var problems: [Entry] { entries.filter(\.result.failed) }

    func summary(for source: SourceKind) -> String {
        guard !problems.isEmpty else { return "" }
        return (["南财课表 · " + source.rawValue + " · 北京时间"] + problems.map(\.line)).joined(separator: "\n")
    }
}
