import SwiftUI

struct CloudAccount: View {
    @Environment(AppModel.self) var model
    let address: ServiceAddress
    @State private var profile: JSON?
    @State private var command: CloudAction?
    @State private var error = ""
    @State private var notice = ""
    @State private var working = false

    private enum CloudAction: Identifiable, Hashable {
        case create(Subscription), rotate(Subscription), disable(Subscription), preferMobile(Bool), forget, logout
        var id: Self { self }
        var title: String {
            switch self {
            case .create(let type): "生成" + type.name + "链接"
            case .rotate(let type): "重置" + type.name + "链接"
            case .disable(let type): "停用" + type.name
            case .preferMobile(let on): on ? "优先使用手机网络" : "改由服务同步"
            case .forget: "让服务忘记密码"
            case .logout: "退出所有设备"
            }
        }
        var warning: String {
            switch self {
            case .create: "知道链接的人可以查看课表。请勿转发或公开此链接。"
            case .disable(let type), .rotate(let type):
                type == .widget ? "原有小组件和安卓订阅链接会失效，已配对的设备和未用的配对码也会被撤销。" : "所有使用原链接的日历都将停止同步。"
            case .preferMobile(let on):
                on ? "允许支持该功能的已配对客户端使用手机网络向学校查询，并将课表交给本站同步。此选项不改变本机的连接方式。" : "已配对客户端将不再优先代为获取课表，交由站点同步。"
            case .forget: "服务将删除保存的学校密码。会话过期后需要再次登录。"
            case .logout: "撤销此站点上的全部登录会话，并清除当前设备的课表、备注、提醒和待办。"
            }
        }
        var path: String {
            switch self {
            case .create(let type), .rotate(let type): "/api/" + type.rawValue + "/rotate"
            case .disable(let type): "/api/" + type.rawValue + "/disable"
            case .preferMobile: "/api/widget/fetch-pref"
            case .forget: "/api/credentials/forget"
            case .logout: "/api/logout-all"
            }
        }
        var destructive: Bool {
            switch self {
            case .create, .preferMobile: return false;
            default: return true
            }
        }

        func confirmed(_ response: JSON, previous: JSON) -> Bool {
            switch self {
            case .create(let type), .rotate(let type):
                return !response[type.key].text.isEmpty && response[type.key].text != previous[type.key].text
            case .preferMobile(let wanted): return response["widget_fetch"] == .bool(wanted)
            case .disable, .forget, .logout: return response["ok"].yes
            }
        }
    }

    var body: some View {
        Form {
            if working { ProgressView("正在联系课表服务…") }
            if !error.isEmpty {
                Section {
                    NoteBox(message: error, symbol: "exclamationmark.circle", color: .orange)
                    Button("重新读取") { Task { await load() } }
                }
            }
            if !notice.isEmpty { Label(notice, systemImage: "checkmark.circle").foregroundStyle(.green) }
            if let profile {
                Section {
                    FieldList(pairs: [
                        ("服务地址", address.url.absoluteString),
                        ("上次尝试", profile["last_refresh_at"].date.map(Campus.stamp) ?? ""),
                        ("上次成功", profile["last_success_at"].date.map(Campus.stamp) ?? "暂无"),
                        (
                            "下次预计",
                            profile["refresh_pending"].yes
                                ? "已排队" : profile["next_refresh_at"].date.map(Campus.stamp) ?? "待定"
                        ),
                        ("同步策略", profile["refresh_reason"].text), ("最近错误", profile["last_error"].text),
                    ])
                    if let delay = profile["refresh_target_minutes"].int, delay > 0 {
                        LabeledContent("目标刷新间隔", value: "\(delay) 分钟")
                    }
                    if let failures = profile["fail_count"].int, failures > 0 {
                        LabeledContent("连续失败", value: "\(failures) 次").foregroundStyle(.orange)
                    }
                    if let minutes = profile["keepalive"]["every_minutes"].int {
                        let state = profile["keepalive"]
                        LabeledContent("学校会话续期", value: state["paused"].yes ? "长时间未使用，已暂停" : "每 \(minutes) 分钟")
                        if let time = state["last_at"].date { LabeledContent("上次续期检查", value: Campus.stamp(time)) }
                        if state["sso_ok"] == .bool(false) { NoteBox(message: "学校认证会话已失效，请在「我的」更新登录。", color: .orange) }
                    }
                    if profile["sso_short"].yes { Text("学校会话有效期较短，过期后请重新登录。").foregroundStyle(.orange) }
                } header: {
                    Text("服务端同步")
                }
                Section("连接与通知") {
                    NavigationLink {
                        MailPreferences(snapshot: profile["mail"])
                    } label: {
                        Label("邮件通知", systemImage: "envelope")
                    }.accessibilityIdentifier("cloud.mail")
                    NavigationLink {
                        CampusVPN(snapshot: profile["webvpn"], address: address)
                    } label: {
                        Label("校园 WebVPN", systemImage: "network.badge.shield.half.filled")
                    }.accessibilityIdentifier("cloud.vpn")
                    NavigationLink {
                        PairedDevices(widget: address.subscription(profile["widget_url"].text, kind: .widget))
                    } label: {
                        Label("已配对的移动设备", systemImage: "smartphone")
                    }.accessibilityIdentifier("cloud.devices")
                }
                subscriptions(profile)
                Section {
                    if profile["cred_mode"].text == "password" { actionButton(.forget) }
                    actionButton(.logout)
                    NavigationLink {
                        DeleteCloudAccount(address: address)
                    } label: {
                        Label("删除服务账号", systemImage: "trash").foregroundStyle(.red)
                    }
                } header: {
                    Text("账号管理")
                } footer: {
                    Text("如需仅退出本机，请返回「我的」页面操作。")
                }
            }
        }
        .formStyle(.grouped).disabled(working)
        .navigationTitle("账号服务").compactTitle().privacySensitive()
        .task { await load() }.refreshable { await load() }
        .confirmationDialog(
            command?.title ?? "",
            isPresented: Binding(
                get: { command != nil },
                set: { if !$0 { command = nil } }), titleVisibility: .visible, presenting: command
        ) { item in
            Button(item.title, role: item.destructive ? .destructive : nil) { Task { await submit(item) } }
            Button("取消", role: .cancel) {}
        } message: {
            Text($0.warning)
        }
    }

    private func subscriptions(_ data: JSON) -> some View {
        ForEach(Subscription.allCases, id: \.rawValue) { type in
            Section {
                let path = data[type.key].text
                if path.isEmpty {
                    actionButton(.create(type))
                } else {
                    if let url = address.subscription(path, kind: type) {
                        if type == .ics, url.scheme == "https", let calendar = webcal(url) {
                            Link(destination: calendar) { Label("在系统日历中订阅", systemImage: "calendar.badge.plus") }
                        }
                        ShareLink(item: url.absoluteString) { Label("分享或复制链接", systemImage: "square.and.arrow.up") }
                    } else {
                        Text("服务返回的地址与登录站点不匹配，无法打开。请检查服务端公开网址。").foregroundStyle(.orange)
                    }
                    if type == .widget, data["widget_fetch"] != .null {
                        let enabled = data["widget_fetch"].yes
                        LabeledContent("支持协助同步的手机", value: enabled ? "优先手机网络" : "由站点同步")
                        actionButton(.preferMobile(!enabled))
                    }
                    actionButton(.rotate(type))
                    actionButton(.disable(type))
                }
            } header: {
                Text(type.name)
            } footer: {
                Text(
                    (type == .ics ? "订阅由系统日历定期更新。" : "供 Scriptable 或其他设备订阅。本应用的小组件无需链接。")
                        + "链接等同于查看课表的凭证，请勿公开。")
            }
        }
    }

    private func webcal(_ original: URL) -> URL? {
        var parts = URLComponents(url: original, resolvingAgainstBaseURL: false)
        parts?.scheme = "webcal"
        return parts?.url
    }

    private func actionButton(_ item: CloudAction) -> some View {
        Button(item.title, role: item.destructive ? .destructive : nil) { command = item }
    }

    private func load() async {
        guard !working else { return }
        working = true
        defer { working = false }
        error = ""
        notice = ""
        do { profile = try await model.accountProfile() } catch is CancellationError { return } catch {
            self.error = error.localizedDescription
        }
    }

    private func submit(_ item: CloudAction) async {
        guard !working, let web = model.web else { return }
        working = true
        error = ""
        notice = ""
        defer { working = false }
        do {
            let old = profile
            let latest = try await model.accountProfile()
            guard web === model.web else { return }
            profile = latest
            switch item {
            case .create(let type) where !latest[type.key].text.isEmpty:
                notice = "已取得现有订阅链接"; return
            case .rotate(let type), .disable(let type):
                guard old?[type.key] == latest[type.key] else {
                    throw CampusError.invalid("其他设备已更改此链接。请核对新状态后重新操作。")
                }
            default: break
            }
            let body: JSON
            if case .preferMobile(let on) = item { body = ["enabled": .bool(on)] } else { body = [:] }
            let response = try await model.accountCall(web, path: item.path, body: body)
            guard web === model.web else { return }
            guard item.confirmed(response, previous: latest) else { throw CampusError.invalid("没有收到完整回执，请重新读取后核对。") }
            if item == .logout { model.erase(); return }
            profile = nil
            let updated = try await model.accountProfile()
            profile = updated
            let valid: Bool
            switch item {
            case .create(let type), .rotate(let type): valid = updated[type.key] == response[type.key]
            case .disable(let type): valid = updated[type.key].text.isEmpty
            case .preferMobile(let on): valid = updated["widget_fetch"] == .bool(on)
            case .forget: valid = updated["cred_mode"].text != "password"
            case .logout: valid = false
            }
            guard valid else { throw CampusError.invalid("账号设置与操作回执不一致，请刷新核对。") }
            notice = "服务设置已更新"
        } catch { self.error = error.localizedDescription }
    }
}

private struct DeleteCloudAccount: View {
    @Environment(AppModel.self) private var model
    let address: ServiceAddress
    @State private var confirm = false
    @State private var input = ""
    @State private var working = false
    @State private var error = ""

    var body: some View {
        Form {
            Section {
                Text("即将删除 " + address.url.absoluteString + " 上的个人服务账号。")
                Text("删除后将无法恢复本服务保存的登录记录、课表、订阅和选课计划。本机记录也将清除。学校学籍和教务系统里的选课结果不受影响。")
                Text("如有待确认的选课，请先到教务系统核对结果。")
                TextField("输入本人完整学号确认", text: $input).plainInput().privacySensitive()
                Button("删除服务账号", role: .destructive) { confirm = true }
                    .disabled(working || input.isEmpty || input != model.notebook?.student.code)
            }
            if !error.isEmpty { Text(error).foregroundStyle(.orange) }
        }.formStyle(.grouped).navigationTitle("删除服务账号").compactTitle()
            .confirmationDialog("永久删除这个服务账号以及本机记录？", isPresented: $confirm, titleVisibility: .visible) {
                Button("永久删除", role: .destructive) { Task { await remove() } }
                Button("取消", role: .cancel) {}
            }
    }

    private func remove() async {
        guard let web = model.web, input == model.notebook?.student.code, !input.isEmpty, !working else { return }
        working = true
        defer { working = false }
        do {
            let result = try await model.accountCall(web, path: "/api/account/delete", body: [:])
            guard web === model.web && result["ok"].yes else { throw CampusError.invalid("未能确认删除结果。") }
            model.erase()
        } catch { self.error = error.localizedDescription }
    }
}

struct RefreshHistory: View {
    @State private var onlyFailed = false
    @State private var query = ""
    private let names = [
        "login": "登录", "scheduled": "自动刷新", "manual": "手动刷新",
        "widget": "小组件", "keepalive": "会话续期", "semester": "切换学期",
        "device": "App 推送", "assist": "App 协助", "mobile": "移动订阅", "ics": "日历订阅",
    ]

    private func title(_ row: JSON) -> String {
        names[row["trigger"].text] ?? row["trigger"].text.or("课表同步")
    }

    var body: some View {
        AcademicList(request: .refreshLog) { data in
            let rows = data.list
            let failed = rows.filter { !$0["ok"].yes }
            let shown = (onlyFailed ? failed : rows).filter { row in
                query.trimmed.isEmpty
                    || [title(row), row["message"].text, row["at"].date.map(Campus.ymd) ?? ""].joinedNonempty()
                        .localizedCaseInsensitiveContains(query.trimmed)
            }
            Section {
                LabeledContent("最近记录", value: "\(rows.count) 条 · \(failed.count) 次失败")
                Toggle("仅看失败", isOn: $onlyFailed).accessibilityIdentifier("history.onlyFailed")
            } footer: {
                Text("课表服务最多返回最近 20 条记录。时间按北京时间显示。")
            }
            RecordRows(shown, empty: rows.isEmpty ? "服务暂无刷新记录" : "没有符合条件的记录") { row in
                VStack(alignment: .leading, spacing: 7) {
                    let ok = row["ok"].yes
                    HStack {
                        Label(title(row), systemImage: ok ? "checkmark.circle" : "exclamationmark.circle")
                            .foregroundStyle(ok ? Color.green : Color.orange)
                            .accessibilityLabel(title(row) + (ok ? "成功" : "失败"))
                        Spacer()
                        Text(row["at"].date.map(Campus.stamp) ?? "").font(.footnote).foregroundStyle(.secondary)
                    }
                    Text(row["message"].text.or(ok ? "成功" : "失败")).font(.subheadline).textSelection(.enabled)
                }.padding(.vertical, 5)
            }
        }.navigationTitle("刷新记录").compactTitle().searchable(text: $query, prompt: "搜索方式、日期或提示").privacySensitive()
    }
}
