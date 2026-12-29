import Foundation

/// 站点返回 2xx 后仍需检查具体操作的回执，避免把空对象显示为成功。
enum AccountResult {
    static func mail(_ route: String, _ value: JSON, request: JSON) throws {
        let missing = CampusError.invalid("邮件设置没有得到服务确认，请重新读取后核对。")
        switch route {
        case "start":
            guard value["pending_email"].text.contains("@") else { throw missing }
        case "test":
            guard value["ok"].yes else { throw missing }
        case "verify", "prefs", "remove":
            guard value["available"] != .null, value["notify_status"] != .null, value["notify_changes"] != .null else {
                throw missing
            }
            if route == "verify", value["email"].text.isEmpty { throw missing }
            if route == "remove", !value["email"].text.isEmpty || !value["pending_email"].text.isEmpty { throw missing }
            if route == "prefs",
                value["notify_status"] != request["notify_status"] || value["notify_changes"] != request["notify_changes"]
            {
                throw missing
            }
        default: throw missing
        }
    }

    static func vpn(_ route: String, _ value: JSON, request: JSON) throws {
        let missing = CampusError.invalid("校园连接状态没有得到服务确认，请重新读取后核对。")
        if value["need"].text == "sms" {
            guard !value["flow_id"].text.isEmpty else { throw missing }
        } else if route == "sms/send" {
            guard value["retry_after"].double != nil || !value["message"].text.isEmpty else { throw missing }
        } else if route == "disconnect" {
            guard value["ok"].yes, value["webvpn"]["logged_in"] == .bool(false) else { throw missing }
        } else {
            guard value["logged_in"].yes, value["enabled"] != .null else { throw missing }
            if route == "preference", value["enabled"] != request["enabled"] { throw missing }
        }
    }
}
