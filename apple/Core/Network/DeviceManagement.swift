import Foundation

struct PairedDevice: Sendable, Identifiable, Equatable {
    let id: String
    let name: String
    let created: Date?
    let seen: Date?

    static func list(_ value: JSON) throws -> [PairedDevice] {
        let invalid = CampusError.invalid("服务未返回完整的设备清单，请稍后重新读取。")
        guard value["devices"].isArray else { throw invalid }
        var unique = Set<String>()
        return try value["devices"].list.map { row in
            let id = row["id"].text
            guard id.wholeMatch(of: #/[a-zA-Z0-9_-]{1,160}/#) != nil, unique.insert(id).inserted else { throw invalid }
            return PairedDevice(
                id: id, name: String(row["name"].text.prefix(100)).or("已配对的移动设备"), created: row["created_at"].date,
                seen: row["last_seen_at"].date)
        }
    }

    var revokeEndpoint: String { "/api/mobile/devices/\(id)/revoke" }
}

struct PairingCode: Sendable {
    let url: URL
    let expires: Date

    /// 配对只接受本站为同一个小组件令牌生成的移动订阅。配对码不落盘，也不交给系统打开。
    init(result: JSON, address: ServiceAddress, widget: URL, requested: Date) throws {
        let invalid = CampusError.invalid("配对码与当前服务或订阅不匹配，请刷新账号信息后重试。")
        guard let life = result["expires_in"].int, (1...3600).contains(life),
            let url = URLComponents(string: result["pair_url"].text), url.scheme == "nufekebiao", url.host == "setup",
            url.user == nil, url.password == nil, url.port == nil, url.path.isEmpty, url.fragment == nil,
            let fields = url.queryItems, fields.count == 2,
            let source = fields.first(where: { $0.name == "url" })?.value,
            let token = fields.first(where: { $0.name == "pair" })?.value,
            token.wholeMatch(of: #/[A-Za-z0-9_-]{12,180}/#) != nil,
            address.subscription(widget.absoluteString, kind: .widget) == widget,
            let encoded = url.url
        else { throw invalid }
        let expected = address.url.appending(path: "mobile").appending(path: widget.lastPathComponent)
        guard source == expected.absoluteString else { throw invalid }
        self.url = encoded
        self.expires = requested.addingTimeInterval(Double(life))
    }
}

extension ServiceClient {
    func pairedDevices() async throws -> [PairedDevice] {
        try PairedDevice.list(await call("/api/mobile/devices"))
    }
    func revoke(_ device: PairedDevice) async throws -> [PairedDevice] {
        let receipt = try await call(device.revokeEndpoint, body: [:])
        guard receipt["ok"].yes else { throw CampusError.invalid("无法确认撤销结果，请重新读取设备清单。") }
        let current = try await pairedDevices()
        guard !current.contains(where: { $0.id == device.id }) else {
            throw CampusError.invalid("该设备仍在清单中，请重新读取后核对。")
        }
        return current
    }
}
