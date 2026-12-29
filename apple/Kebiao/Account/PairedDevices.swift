import CoreImage
import CoreImage.CIFilterBuiltins
import SwiftUI

struct PairedDevices: View {
    @Environment(AppModel.self) private var model
    @Environment(\.scenePhase) private var phase
    let widget: URL?
    @State private var devices: [PairedDevice]?
    @State private var removing: PairedDevice?
    @State private var confirmPair = false
    @State private var expiry: Date?
    @State private var image: CGImage?
    @State private var busy = false
    @State private var warning = ""
    @State private var message = ""
    @State private var visible = false

    var body: some View {
        Form {
            Section {
                if let image, let expiry, phase == .active {
                    VStack(spacing: 9) {
                        Image(decorative: image, scale: 1).resizable().interpolation(.none)
                            .aspectRatio(1, contentMode: .fit).frame(maxWidth: 224).padding(12).background(.white)
                        Text("用你自己的安卓课表 App 扫码").font(.headline)
                        Text(timerInterval: expiry.addingTimeInterval(-3600)...expiry, countsDown: true, showsHours: false)
                            .font(.body.monospacedDigit()).multilineTextAlignment(.center)
                        Button("隐藏二维码") { discard() }
                    }.frame(maxWidth: .infinity)
                        .task(id: expiry) { await checkPairing(until: expiry) }
                } else if widget != nil {
                    Button("生成临时配对码", systemImage: "qrcode") { confirmPair = true }
                        .accessibilityIdentifier("paired.generate")
                        .disabled(devices == nil)
                } else {
                    Text("如需绑定安卓设备，请先在账号服务中生成小组件订阅链接。").foregroundStyle(.secondary)
                }
            } footer: {
                Text("仅列出通过此服务配对的移动设备。普通网页登录、当前 Apple 客户端和只读订阅不会出现在列表中。")
            }
            if busy { ProgressView("正在核对设备…") }
            if !warning.isEmpty { NoteBox(message: warning, color: .orange) }
            if !message.isEmpty { Label(message, systemImage: "info.circle").foregroundStyle(.secondary) }
            Section {
                if let devices {
                    if devices.isEmpty { Text("没有已配对的设备").foregroundStyle(.secondary) }
                    ForEach(devices) { device in
                        VStack(alignment: .leading, spacing: 7) {
                            Label(device.name, systemImage: "smartphone").font(.headline)
                            if let date = device.created { Text("配对于 " + Campus.ymd(date)).font(.footnote) }
                            if let date = device.seen { Text("上次使用 " + Campus.stamp(date)).font(.footnote) }
                            Button("撤销这台设备", role: .destructive) { removing = device }.buttonStyle(.borderless)
                        }.padding(.vertical, 4)
                    }
                }
                Button("重新读取设备", systemImage: "arrow.clockwise") { Task { await refresh() } }
            } header: {
                Text("已配对的设备")
            } footer: {
                Text("单台撤销会停止这台设备的配对权限。若设备遗失，还请在账号服务中重置小组件订阅链接，使已复制的只读链接同时失效。")
            }
        }.formStyle(.grouped).privacySensitive().disabled(busy)
            .navigationTitle("移动设备").compactTitle()
            .task {
                visible = true; await refresh()
            }
            .refreshable { await refresh() }
            .onDisappear {
                visible = false; discard()
            }
            .onChange(of: phase) { _, next in if next != .active { discard() } }
            .confirmationDialog("为自己的安卓设备配对？", isPresented: $confirmPair, titleVisibility: .visible) {
                Button("生成配对码") { Task { await generate() } }
            } message: {
                Text("生成新码会让旧配对码失效。扫码后可获取个人教务数据。二维码还含有长期可读的订阅链接，请勿截图或转发。隐藏图片不会立即撤销配对码。")
            }
            .confirmationDialog(
                "撤销“\(removing?.name ?? "")”的授权？",
                isPresented: Binding(get: { removing != nil }, set: { if !$0 { removing = nil } }),
                titleVisibility: .visible, presenting: removing
            ) { device in
                Button("确认撤销", role: .destructive) { Task { await refresh(revoke: device) } }
            } message: { _ in
                Text("设备将失去已配对权限，其他设备和已有的只读订阅不受影响。")
            }
    }

    private func discard() { expiry = nil; image = nil }

    private func refresh(revoke device: PairedDevice? = nil) async {
        guard !busy, let web = model.web else { return }
        busy = true
        defer { busy = false }
        warning = ""
        if device != nil { discard() }
        do {
            let updated: [PairedDevice]
            if let device { updated = try await web.revoke(device) } else { updated = try await web.pairedDevices() }
            try Task.checkCancellation()
            guard web === model.web else { return }
            if let devices, expiry != nil,
                updated.contains(where: { candidate in !devices.contains(where: { $0.id == candidate.id }) })
            {
                message = "检测到新配对，请核对下方设备名称。"
                discard()
            } else if device != nil {
                message = "设备已撤销。"
            }
            self.devices = updated
        } catch is CancellationError { return } catch {
            if web === model.web { warning = error.localizedDescription }
        }
    }

    private func checkPairing(until date: Date) async {
        while expiry == date && date > .now {
            do { try await Task.sleep(for: .seconds(min(8, max(0.1, date.timeIntervalSinceNow)))) } catch { return }
            guard expiry == date && !Task.isCancelled else { return }
            if date > .now { await refresh() }
        }
        if expiry == date { discard(); message = "配对码已过期，请重新生成。" }
    }

    private func generate() async {
        guard !busy, let web = model.web, let widget else { return }
        busy = true
        defer { busy = false }
        warning = ""
        message = ""
        let start = Date.now
        do {
            let data = try await web.call("/api/mobile/pair", body: [:])
            guard web === model.web, phase == .active, visible else { return }
            let code = try PairingCode(result: data, address: web.address, widget: widget, requested: start)
            let qr = CIFilter.qrCodeGenerator()
            qr.message = Data(code.url.absoluteString.utf8)
            qr.correctionLevel = "M"
            guard code.expires > .now, let result = qr.outputImage,
                let cg = CIContext().createCGImage(result, from: result.extent)
            else { throw CampusError.invalid("无法生成有效的配对码，请重试。") }
            image = cg
            expiry = code.expires
        } catch { warning = error.localizedDescription }
    }
}
