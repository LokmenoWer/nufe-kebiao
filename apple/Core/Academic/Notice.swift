import Foundation

enum NoticeScope: String, CaseIterable, Identifiable {
    case all = "全部", confirmation = "需确认", alerts = "系统提醒", archived = "已归档"
    var id: Self { self }

    func includes(_ row: JSON) -> Bool {
        switch self {
        case .all: true
        case .confirmation: row["force_confirm"].yes
        case .alerts: row["kind"].text == "notification"
        case .archived: row["archived"].yes
        }
    }
}

enum SchoolNotice {
    /// 两套接口的 id 可能相同。即使提醒缺少 item 字段，也绝不把它当作可回写的教务通知。
    static func combine(_ bulletin: JSON, _ alerts: JSON) throws -> JSON {
        guard bulletin["notices"].isArray, alerts["alertNotifications"].isArray else {
            throw CampusError.invalid("未找到通知列表。")
        }
        func normalized(_ row: JSON, alert: Bool) throws -> JSON {
            guard !row.fields.isEmpty else { throw CampusError.invalid("学校返回的通知不完整，已保留原有记录。") }
            let title = alert ? row.pick("item", "title").or("消息提醒") : row["title"].text.or("教务通知")
            return [
                "id": row["id"], "title": .string(title), "kind": alert ? "notification" : "notice",
                "content": .string(row["content"].text.plainHTML),
                "send_time": .string(row.pick("sendDateTime", "createDateTime")), "read": .bool(row["read"].yes),
                "force_confirm": .bool(row["forceConfirm"].yes), "archived": .bool(row["archived"].yes),
                "info_url": row["infoUrl"],
            ]
        }
        let rows =
            try bulletin["notices"].list.map { try normalized($0, alert: false) }
            + alerts["alertNotifications"].list.map { try normalized($0, alert: true) }
        return ["notices": .array(rows), "unread": .int(rows.filter { !$0["read"].yes }.count)]
    }

    /// 在系统浏览器打开通知给出的教务站内链接，不转发本机 Cookie 或从登录会话拼接任何查询参数。
    static func original(_ row: JSON) -> URL? {
        let text = row["info_url"].text.trimmed
        guard !text.isEmpty, !text.hasPrefix("//"), !text.contains("\\"),
            text.rangeOfCharacter(from: .controlCharacters) == nil,
            text.hasPrefix("/") || text.lowercased().hasPrefix("https://"),
            let url = URL(string: text, relativeTo: School.sso)?.absoluteURL,
            School.allows(url), url.host?.lowercased() == School.host, url.path.hasPrefix("/student/"),
            !School.isLogin(url)
        else { return nil }
        return url
    }
}
