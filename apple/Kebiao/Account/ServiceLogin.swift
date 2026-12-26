import ImageIO
import SwiftUI

private func loginImage(_ value: String) -> CGImage? {
    guard value.hasPrefix("data:image/"), let comma = value.firstIndex(of: ","),
        let data = Data(base64Encoded: String(value[value.index(after: comma)...])),
        let source = CGImageSourceCreateWithData(data as CFData, nil)
    else { return nil }
    return CGImageSourceCreateImageAtIndex(source, 0, nil)
}

struct ServiceLogin: View {
    @Environment(AppModel.self) var model
    @Environment(\.dismiss) var dismiss
    @FocusState private var passwordFocused: Bool
    @State private var address = ServiceAddress.primary.url.absoluteString
    @State private var useQR = false
    @State private var username = ""
    @State private var password = ""
    @State private var consent = false
    @State private var challenge: JSON = .null
    @State private var answer = ""
    @State private var trust = false
    @State private var client: ServiceClient?
    @State private var qr = ""
    @State private var resend = Date.distantPast
    @State private var notice = ""
    @State private var issue = ""
    @State private var busy = false
    @State private var task: Task<Void, Never>?
    @State private var finished = false
    @State private var needsMonday = false
    @State private var monday = Campus.monday(.now)

    private var step: String { challenge["need"].text }
    private var flow: JSON { challenge["flow_id"] }

    var body: some View {
        Form {
            if challenge["ok"].yes {
                Section("已登录") {
                    if needsMonday {
                        DatePicker(
                            "第 1 周周一", selection: Binding(get: { monday }, set: { monday = Campus.monday($0) }),
                            displayedComponents: .date)
                    }
                    PrimaryAction(title: "读取课表", symbol: "arrow.down.circle", busy: busy) { perform { try await finish() } }
                }
            } else if step.isEmpty {
                loginFields
            } else {
                verification
            }
            if !notice.isEmpty { Section { NoteBox(message: notice) } }
            if !issue.isEmpty {
                Section { NoteBox(message: issue, symbol: "exclamationmark.triangle", color: .orange) }
            }
            if !step.isEmpty || challenge["ok"].yes {
                Button("返回登录") { reset() }
            }
        }
        .formStyle(.grouped)
        .onAppear {
            #if DEBUG
            if ProcessInfo.processInfo.arguments.contains("-LocalDemoService") {
                address = "http://127.0.0.1:8765"
            }
            #endif
            if case .web(let credentials) = model.notebook?.connection {
                address = credentials.address.url.absoluteString
                username = model.notebook?.student.code ?? ""
            }
        }
        .onDisappear { if !finished { reset() } }
    }

    @ViewBuilder private var loginFields: some View {
        Section {
            Picker("登录方式", selection: $useQR) {
                Text("账号登录").tag(false)
                Text("扫码登录").tag(true)
            }.pickerStyle(.segmented)
            if !useQR {
                TextField("学号", text: $username).plainInput().textContentType(.username)
                    .submitLabel(.next)
                    .onSubmit { passwordFocused = true }
                    .accessibilityIdentifier("service.username")
                SecureField("统一身份认证密码", text: $password).textContentType(.password)
                    .focused($passwordFocused).submitLabel(consent ? .go : .done)
                    .accessibilityIdentifier("service.password")
                    .onSubmit {
                        passwordFocused = false
                        if canStart { start() }
                    }
            }
        }
        Section {
            TextField("服务地址", text: $address).plainInput(url: true)
                .accessibilityIdentifier("service.address")
                .onChange(of: address) { _, _ in consent = false }
            NavigationLink("使用说明与隐私") { PrivacyInfo() }
            Toggle("我信任该站点并同意使用说明", isOn: $consent).accessibilityIdentifier("service.terms")
        } header: {
            Text("登录到")
        } footer: {
            Text(useQR ? "需用另一台设备扫码。所选服务会保留学校会话用于同步。" : "密码会交给上方站点用于登录，本应用不保存密码。该服务将保存学校会话和教务数据，并保持本站登录。")
        }
        Section {
            PrimaryAction(title: useQR ? "显示二维码" : "登录并同步", symbol: useQR ? "qrcode" : "arrow.right", busy: busy) {
                start()
            }
            .disabled(!canStart).accessibilityIdentifier("service.login")
        }.listRowBackground(Color.clear)
    }

    var canStart: Bool { consent && !busy && (useQR || (!password.isEmpty && (4...20).contains(username.trimmed.count))) }

    @ViewBuilder private var verification: some View {
        Section("完成学校验证") {
            switch step {
            case "qr":
                VStack(spacing: 12) {
                    if let image = loginImage(qr) {
                        Image(decorative: image, scale: 1).resizable().interpolation(.none)
                            .frame(width: 190, height: 190).padding(10).background(.white)
                    }
                    Text(qrText).font(.headline)
                    Button("刷新二维码") { advance("qr/refresh") }.disabled(busy)
                }
                .frame(maxWidth: .infinity)
            case "captcha":
                HStack {
                    if let image = loginImage(challenge["captcha_image"].text) {
                        Image(decorative: image, scale: 1).resizable().frame(width: 134, height: 48)
                    }
                    Button("换一张") { replace("captcha-image") }
                }
                TextField("图形验证码", text: $answer).plainInput()
                PrimaryAction(title: "继续", symbol: "arrow.right", busy: busy) {
                    advance("captcha", fields: ["captcha": .string(answer.trimmed)])
                }
                .disabled(answer.trimmed.isEmpty)
            case "mfa":
                let otp = challenge["method"].text == "otp"
                if !otp {
                    Text("发送至 " + challenge["phone"].text.or("预留手机"))
                    TimelineView(.periodic(from: .now, by: 1)) { clock in
                        let remaining = max(0, Int(ceil(resend.timeIntervalSince(clock.date))))
                        Button(remaining > 0 ? "\(remaining) 秒后重发" : "发送验证码") { sendCode() }.disabled(busy || remaining > 0)
                    }
                }
                TextField(otp ? "动态口令" : "短信验证码", text: $answer).textContentType(.oneTimeCode).plainInput(numeric: true)
                if challenge["can_trust"].yes { Toggle("信任此设备", isOn: $trust) }
                PrimaryAction(title: "验证", symbol: "checkmark", busy: busy) {
                    advance("sms/verify", fields: ["code": .string(answer.trimmed), "trust_device": .bool(trust)])
                }.disabled(!(4...10).contains(answer.trimmed.count))
            case "slider":
                PuzzleVerification(challenge: challenge["slider"]) { fields in advance("slider", fields: fields) }
                    .id(challenge["slider"]["background"].text)
                Button("更换拼图") { replace("slider/refresh") }
            default: Text("暂不支持该验证方式，请返回登录。")
            }
        }
        .disabled(step != "qr" && busy)
    }

    private var qrText: String {
        switch challenge["qr_status"].text {
        case "scanned": "已扫码，请在手机上确认"
        case "expired": "二维码已过期"
        case "confirmed": "已确认，正在同步"
        default: "请用今日校园扫码"
        }
    }

    private func start() {
        guard canStart else { return }
        perform {
            let client = ServiceClient(try ServiceAddress(address))
            self.client = client
            let path = useQR ? "/api/login/qr/start" : "/api/login"
            let body: JSON =
                useQR
                ? ["agree_terms": true, "keep_login": true]
                : [
                    "student_id": .string(username.trimmed), "password": .string(password),
                    "agree_terms": true, "keep_login": true, "remember_password": false,
                ]
            password = ""
            try await receive(await client.call(path, body: body))
        }
    }

    private func advance(_ action: String, fields: [String: JSON] = [:]) {
        guard let client else { return }
        var payload = fields
        payload["flow_id"] = flow
        answer = ""
        perform { try await receive(await client.call("/api/login/" + action, body: .object(payload))) }
    }

    private func receive(_ response: JSON) async throws {
        var value = response
        while !Task.isCancelled {
            challenge = value
            issue = value["error"].text
            if value["ok"].yes { try await finish(); return }
            guard step == "qr", let client else { return }
            if !value["qr_image"].text.isEmpty { qr = value["qr_image"].text }
            guard value["qr_status"].text != "expired" else { return }
            busy = false
            try await Task.sleep(for: .seconds(2))
            value = try await client.call("/api/login/qr/poll", body: ["flow_id": flow])
        }
    }

    private func finish() async throws {
        guard let client else { return }
        let me = try await client.call("/api/me")
        var imported = try await client.loadTerm(monday: needsMonday ? monday : nil)
        guard !me["student_id"].text.isEmpty,
            imported.student.code.isEmpty || imported.student.code == me["student_id"].text
        else {
            throw CampusError.invalid("课表与登录用户不一致。")
        }
        imported.student = Student(name: me["name"].text, code: me["student_id"].text)
        imported.semesters = TimetableImport.semesterList(me["semesters"])
        let credentials = await client.credentials
        try Task.checkCancellation()
        try model.finishLogin(imported, connection: .web(credentials), client: client, status: me["status"].text)
        finished = true
        dismiss()
    }

    private func sendCode() {
        guard let client else { return }
        perform {
            let value = try await client.call("/api/login/sms/send", body: ["flow_id": flow])
            notice = value["message"].text.or("验证码已发送")
            resend = Date().addingTimeInterval(max(30, value["retry_after"].double ?? 60))
        }
    }

    private func replace(_ action: String) {
        guard let client else { return }
        perform {
            let value = try await client.call("/api/login/" + action, body: ["flow_id": flow])
            challenge = .object(challenge.fields.merging(value.fields) { _, next in next })
            answer = ""
        }
    }

    private func perform(_ action: @escaping @MainActor () async throws -> Void) {
        task?.cancel()
        busy = true
        issue = ""
        notice = ""
        task = Task {
            defer { if !Task.isCancelled { busy = false } }
            do { try await action() } catch is CancellationError { return } catch {
                guard !Task.isCancelled else { return }
                if case CampusError.missingCalendar = error { needsMonday = true }
                issue = error.localizedDescription
            }
        }
    }

    private func reset() {
        task?.cancel()
        if let client, !flow.text.isEmpty {
            let id = flow
            Task { _ = try? await client.call("/api/login/cancel", body: ["flow_id": id]) }
        } else if let client, challenge["ok"].yes {
            Task { _ = try? await client.call("/api/logout", body: [:]) }
        }
        challenge = .null
        client = nil
        busy = false
        issue = ""
        answer = ""
        notice = ""
        trust = false
        qr = ""
        needsMonday = false
    }
}

private struct PuzzleVerification: View {
    let challenge: JSON
    var submit: ([String: JSON]) -> Void
    @State private var distance = 0.0
    @State private var points: [JSON] = []
    @State private var last = Date.distantPast

    var body: some View {
        if let background = loginImage(challenge["background"].text), let piece = loginImage(challenge["piece"].text) {
            let width = Double(challenge["width"].int ?? 280)
            let height = Double(challenge["height"].int ?? 155)
            let pieceWidth = max(1, width * Double(piece.width) / Double(background.width) - 2)
            VStack(spacing: 12) {
                ZStack(alignment: .leading) {
                    Image(decorative: background, scale: 1).resizable().frame(width: width, height: height)
                    Image(decorative: piece, scale: 1).resizable().frame(width: pieceWidth, height: height).offset(
                        x: distance)
                }.clipped()
                ZStack(alignment: .leading) {
                    Capsule().fill(.quaternary).frame(width: width, height: 40)
                    Image(systemName: "arrow.right").foregroundStyle(.white).frame(width: 40, height: 40)
                        .background(Color.inkBlue, in: Circle()).offset(x: distance)
                        .gesture(
                            DragGesture(minimumDistance: 0, coordinateSpace: .global)
                                .onChanged { event in
                                    let dx = event.translation.width
                                    guard dx >= 0, dx <= width - 40 else { return }
                                    distance = dx
                                    if points.isEmpty { last = event.time; points.append(["a": 0, "b": 0, "c": 0]) }
                                    if event.time.timeIntervalSince(last) >= 0.02 && points.count < 599 { record(event) }
                                }.onEnded { event in
                                    defer { points = []; distance = 0 }
                                    guard !points.isEmpty, event.translation.width > 0, event.translation.width <= width
                                    else { return }
                                    record(event)
                                    submit([
                                        "canvas_length": .number(width), "move_length": .number(event.translation.width),
                                        "tracks": .array(points),
                                    ])
                                })
                }
                Text("按住箭头向右拖动，补全拼图。").font(.footnote).foregroundStyle(.secondary)
            }.frame(maxWidth: .infinity)
        }
    }

    private func record(_ event: DragGesture.Value) {
        let dt = Int(event.time.timeIntervalSince(last) * 1000)
        points.append(["a": .number(event.translation.width), "b": .number(event.translation.height), "c": .int(dt)])
        last = event.time
    }
}
