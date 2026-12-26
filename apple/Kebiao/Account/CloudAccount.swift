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
        case create(Subscription), rotate(Subscription), disable(Subscription), forget, logout
        var id: Self { self }
        var title: String {
            switch self {
            case .create(let type): "生成" + type.name + "链接"
            case .rotate(let type): "重置" + type.name + "链接"
            case .disable(let type): "停用" + type.name
            case .forget: "让服务忘记密码"
            case .logout: "退出所有设备"
            }
        }
        var warning: String {
            switch self {
            case .create: "知道链接的人可以查看课表。请勿转发或公开此链接。"
            case .disable, .rotate: "所有使用原链接的设备都将停止同步。"
            case .forget: "服务将删除保存的学校密码。会话过期后需要再次登录。"
            case .logout: "撤销此站点上的全部登录会话，并清除当前设备的课表、备注、提醒和待办。"
            }
        }
        var path: String {
            switch self {
            case .create(let type), .rotate(let type): "/api/" + type.rawValue + "/rotate"
            case .disable(let type): "/api/" + type.rawValue + "/disable"
            case .forget: "/api/credentials/forget"
            case .logout: "/api/logout-all"
            }
        }
        var destructive: Bool { if case .create = self { return false }; return true }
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
                        ("上次成功", profile["last_success_at"].date.map(Campus.stamp) ?? "暂无"),
                        (
                            "下次预计",
                            profile["refresh_pending"].yes
                                ? "已排队" : profile["next_refresh_at"].date.map(Campus.stamp) ?? "待定"
                        ),
                        ("同步策略", profile["refresh_reason"].text), ("最近错误", profile["last_error"].text),
                    ])
                    if profile["sso_short"].yes { Text("学校会话有效期较短，过期后请重新登录。").foregroundStyle(.orange) }
                } header: {
                    Text("服务端同步")
                }
                Section("连接与通知") {
                    NavigationLink {
                        MailPreferences(snapshot: profile["mail"])
                    } label: {
                        Label("邮件通知", systemImage: "envelope")
                    }
                    NavigationLink {
                        CampusVPN(snapshot: profile["webvpn"], address: address)
                    } label: {
                        Label("校园 WebVPN", systemImage: "network.badge.shield.half.filled")
                    }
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
            if case .create(let type) = item {
                let latest = try await model.accountProfile()
                if !latest[type.key].text.isEmpty {
                    profile = latest
                    notice = "已取得现有订阅链接"
                    return
                }
            }
            let response = try await web.call(item.path, body: [:])
            guard web === model.web else { return }
            if item == .logout && response["ok"].yes { model.erase(); return }
            profile = try await model.accountProfile()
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
                TextField("输入本人完整学号确认", text: $input).plainInput(numeric: true)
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
            let result = try await web.call("/api/account/delete", body: [:])
            guard web === model.web && result["ok"].yes else { throw CampusError.invalid("未能确认删除结果。") }
            model.erase()
        } catch { self.error = error.localizedDescription }
    }
}

struct RefreshHistory: View {
    private let names = [
        "login": "登录", "scheduled": "自动刷新", "manual": "手动刷新",
        "widget": "订阅", "keepalive": "会话续期", "semester": "切换学期",
    ]
    var body: some View {
        AcademicList(request: .refreshLog) { data in
            RecordRows(data.list, empty: "服务暂无刷新记录") { row in
                VStack(alignment: .leading, spacing: 7) {
                    let ok = row["ok"].yes
                    HStack {
                        Label(
                            names[row["trigger"].text] ?? row["trigger"].text,
                            systemImage: ok ? "checkmark.circle" : "exclamationmark.circle"
                        )
                        .foregroundStyle(ok ? Color.green : Color.orange)
                        Spacer()
                        Text(row["at"].date.map(Campus.stamp) ?? "").font(.footnote).foregroundStyle(.secondary)
                    }
                    Text(row["message"].text).font(.subheadline)
                }.padding(.vertical, 5)
            }
        }.navigationTitle("刷新记录").compactTitle()
    }
}
