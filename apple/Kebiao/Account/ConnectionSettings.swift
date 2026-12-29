import SwiftUI

private struct SendAgain: View {
    let allowedAt: Date
    let send: () -> Void
    var body: some View {
        TimelineView(.periodic(from: .now, by: 1)) { context in
            let seconds = max(0, Int(ceil(allowedAt.timeIntervalSince(context.date))))
            Button(seconds > 0 ? "\(seconds) 秒后可重发" : "重新发送验证码", action: send).disabled(seconds > 0)
        }
    }
}

private struct RequestFeedback: View {
    let busy: Bool
    let error: String
    let message: String
    var body: some View {
        if busy { ProgressView("正在处理…") }
        if !error.isEmpty { NoteBox(message: error, symbol: "exclamationmark.circle", color: .orange) }
        if !message.isEmpty { Label(message, systemImage: "checkmark.circle").foregroundStyle(.green) }
    }
}

struct MailPreferences: View {
    @Environment(AppModel.self) private var model
    @State private var snapshot: JSON
    @State private var address = ""
    @State private var code = ""
    @State private var status: Bool
    @State private var changes: Bool
    @State private var busy = false
    @State private var confirming = false
    @State private var issue = ""
    @State private var message = ""
    @State private var allowedAt = Date.distantPast
    @State private var expires: Date?
    private var pending: String { snapshot["pending_email"].text }
    private var available: Bool { snapshot["available"].yes }
    private var bound: Bool { !snapshot["email"].text.isEmpty }

    init(snapshot: JSON) {
        _snapshot = State(initialValue: snapshot)
        _status = State(initialValue: snapshot["notify_status"].yes)
        _changes = State(initialValue: snapshot["notify_changes"].yes)
    }

    var body: some View {
        Form {
            if !available {
                NoteBox(message: "当前站点未配置邮件服务，可在「通知与提醒」中使用本机提醒。", symbol: "envelope")
            }
            if bound {
                Section("已验证邮箱") {
                    Text(snapshot["email"].text).textSelection(.enabled)
                    if available {
                        Toggle("登录失效和同步异常", isOn: $status)
                        Toggle("课表变动", isOn: $changes)
                        Button("保存设置") {
                            submit("prefs", ["notify_status": .bool(status), "notify_changes": .bool(changes)])
                        }
                        Button("发送测试邮件") { submit("test") }
                    }
                }
            }
            if available {
                Section {
                    TextField("邮箱地址", text: $address).plainInput().textContentType(.emailAddress)
                    Button("发送邮箱验证码") { submit("start", ["email": .string(address.trimmed)]) }
                        .disabled(
                            !address.contains("@") || !(3...254).contains(address.trimmed.count)
                                || (!pending.isEmpty && address.trimmed.caseInsensitiveCompare(pending) == .orderedSame))
                } header: {
                    Text(bound ? "更换邮箱" : "绑定邮箱")
                } footer: {
                    Text("课表服务将使用该邮箱发送验证邮件和你选择的提醒。")
                }
                if !pending.isEmpty {
                    Section("验证 " + pending) {
                        if let expires {
                            TimelineView(.periodic(from: .now, by: 1)) { context in
                                if expires <= context.date {
                                    Text("验证码已过期，请重新发送。").foregroundStyle(.orange)
                                } else {
                                    Text("请在 " + Campus.clock(expires) + " 前完成验证。").foregroundStyle(.secondary)
                                }
                            }
                        }
                        TextField("邮件中的验证码", text: $code).plainInput().textContentType(.oneTimeCode)
                        Button("验证邮箱") { submit("verify", ["code": .string(code.trimmed)]) }
                            .disabled(!(4...10).contains(code.trimmed.count))
                        SendAgain(allowedAt: allowedAt) { submit("start", ["email": .string(pending)]) }
                    }
                }
            }
            RequestFeedback(busy: busy, error: issue, message: message)
            if bound || !pending.isEmpty {
                Button("解除邮箱绑定", role: .destructive) { confirming = true }
            }
        }
        .formStyle(.grouped).disabled(busy).privacySensitive()
        .navigationTitle("邮件通知").compactTitle().onDisappear { code = "" }
        .refreshable { await reload() }
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Button("重新读取", systemImage: "arrow.clockwise") { Task { await reload() } }.disabled(busy)
            }
        }
        .confirmationDialog("移除已绑定邮箱并取消待验证地址？", isPresented: $confirming, titleVisibility: .visible) {
            Button("确认解除", role: .destructive) { submit("remove") }
        }
    }

    private func reload() async {
        guard !busy else { return }
        busy = true
        defer { busy = false }
        issue = ""; message = ""
        do {
            let data = try await model.accountProfile()["mail"]
            guard data["available"] != .null else { throw CampusError.invalid("暂时无法读取邮件设置。") }
            if pending != data["pending_email"].text { code = ""; expires = nil; allowedAt = .distantPast }
            snapshot = data
            status = data["notify_status"].yes
            changes = data["notify_changes"].yes
        } catch is CancellationError { return } catch { issue = error.localizedDescription }
    }

    private func submit(_ route: String, _ body: JSON = [:]) {
        guard !busy, let web = model.web else { return }
        busy = true
        issue = ""
        message = ""
        Task {
            defer { busy = false }
            do {
                let result = try await model.accountCall(web, path: "/api/email/" + route, body: body)
                try AccountResult.mail(route, result, request: body)
                guard web === model.web else { return }
                switch route {
                case "start":
                    allowedAt = Date(timeIntervalSinceNow: min(3600, max(0, result["retry_after"].double ?? 60)))
                    expires = result["expires_in"].double.map { Date(timeIntervalSinceNow: min(86400, max(0, $0))) }
                    var data = snapshot.fields
                    data["pending_email"] = result["pending_email"]
                    snapshot = .object(data)
                    code = ""
                    address = ""
                    message = "已发送验证邮件"
                case "test": message = "已发送测试邮件"
                default:
                    if route != "prefs" { expires = nil; allowedAt = .distantPast }
                    snapshot = result
                    status = result["notify_status"].yes
                    changes = result["notify_changes"].yes
                    address = ""
                    code = ""
                    message = "邮件设置已更新"
                }
            } catch { issue = error.localizedDescription }
        }
    }
}

struct CampusVPN: View {
    @Environment(AppModel.self) private var model
    @State private var snapshot: JSON
    let address: ServiceAddress
    @State private var username: String
    @State private var password = ""
    @State private var trusted = false
    @State private var challenge: JSON = .null
    @State private var code = ""
    @State private var allowedAt = Date.distantPast
    @State private var busy = false
    @State private var issue = ""
    @State private var message = ""
    @State private var disconnect = false

    init(snapshot: JSON, address: ServiceAddress) {
        _snapshot = State(initialValue: snapshot)
        _username = State(initialValue: snapshot["student_id"].text)
        self.address = address
    }

    var body: some View {
        Form {
            Section {
                LabeledContent("服务站点", value: address.url.host ?? "")
                LabeledContent("校园会话", value: snapshot["logged_in"].yes ? "已登录" : "未登录")
                if snapshot["logged_in"].yes { LabeledContent("用于学校同步", value: snapshot["enabled"].yes ? "已开启" : "已暂停") }
                if let date = snapshot["updated_at"].date { LabeledContent("更新时间", value: Campus.stamp(date)) }
            } footer: {
                Text("仅控制课表服务访问教务系统时使用的校园 WebVPN。此设置不会接管设备网络。")
            }
            if snapshot["mode"].text == "local" {
                NoteBox(message: "已使用其他设备提供的本地连接。请到原站点管理该连接。", symbol: "desktopcomputer")
            } else if snapshot["logged_in"].yes {
                Section {
                    let enabled = snapshot["enabled"].yes
                    Button(enabled ? "暂停使用 WebVPN" : "启用 WebVPN") {
                        submit("preference", ["enabled": .bool(!enabled)])
                    }
                    Button("断开并清除会话", role: .destructive) { disconnect = true }
                }
            } else if challenge["need"].text == "sms" {
                Section("短信验证 · " + challenge["phone"].text.or("预留手机")) {
                    TextField("短信验证码", text: $code).plainInput(numeric: true).textContentType(.oneTimeCode)
                    Button("验证并连接") {
                        submit("sms/verify", ["flow_id": challenge["flow_id"], "code": .string(code.trimmed)])
                        code = ""
                    }.disabled(!(4...10).contains(code.trimmed.count))
                    SendAgain(allowedAt: allowedAt) { submit("sms/send", ["flow_id": challenge["flow_id"]]) }
                    Button("返回登录") {
                        challenge = .null; issue = ""; message = ""; code = ""
                    }
                }
            } else {
                Section {
                    TextField("校园 WebVPN 账号", text: $username).plainInput().textContentType(.username).disabled(
                        !snapshot["student_id"].text.isEmpty)
                    SecureField("校园 WebVPN 密码", text: $password).textContentType(.password)
                    Toggle("同意交由该站点登录并保存校园会话", isOn: $trusted)
                    Button("登录并连接") {
                        submit("login", ["username": .string(username.trimmed), "password": .string(password)])
                        password = ""
                    }.disabled(
                        !trusted || !(4...20).contains(username.trimmed.count) || !(1...128).contains(password.count))
                } footer: {
                    Text("账号和密码将提交给上方课表服务用于本次登录，可能触发学校短信验证。")
                }
            }
            RequestFeedback(busy: busy, error: issue, message: message)
        }.formStyle(.grouped).disabled(busy).privacySensitive()
            .navigationTitle("校园 WebVPN").compactTitle()
            .refreshable { await checkConnection() }
            .toolbar {
                ToolbarItem(placement: .primaryAction) {
                    Button("重新读取", systemImage: "arrow.clockwise") { Task { await checkConnection() } }.disabled(busy)
                }
            }
            .confirmationDialog("从课表服务断开校园 WebVPN 并清除会话？", isPresented: $disconnect, titleVisibility: .visible) {
                Button("确认断开", role: .destructive) { submit("disconnect") }
            }
            .onDisappear {
                password = ""; code = ""; trusted = false
            }
    }

    private func checkConnection() async {
        guard let web = model.web, !busy else { return }
        busy = true
        defer { busy = false }
        issue = ""; message = ""
        do {
            let data = try await model.accountCall(web, path: "/api/webvpn")
            guard data["logged_in"] != .null else { throw CampusError.invalid("无法读取校园连接状态。") }
            snapshot = data
            if data["logged_in"].yes { challenge = .null; code = ""; password = ""; trusted = false }
        } catch is CancellationError { return } catch { issue = error.localizedDescription }
    }

    private func submit(_ route: String, _ body: JSON = [:]) {
        guard !busy, let web = model.web else { return }
        busy = true
        issue = ""
        message = ""
        Task {
            defer { busy = false }
            do {
                let result = try await model.accountCall(web, path: "/api/webvpn/" + route, body: body)
                try AccountResult.vpn(route, result, request: body)
                guard web === model.web else { return }
                if result["need"].text == "sms" || route == "sms/send" {
                    if route != "sms/send" { challenge = result }
                    allowedAt = Date(timeIntervalSinceNow: min(3600, max(0, result["retry_after"].double ?? 60)))
                    issue = result["error"].text
                    if issue.isEmpty { message = "短信验证码已发送" }
                } else {
                    snapshot = route == "disconnect" ? result["webvpn"] : result
                    trusted = false
                    challenge = .null
                    message = "连接设置已更新"
                }
            } catch { issue = error.localizedDescription }
        }
    }
}
