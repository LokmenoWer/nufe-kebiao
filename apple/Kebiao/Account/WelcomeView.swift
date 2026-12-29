import SwiftUI

enum SetupRoute: String, Identifiable {
    case school = "学校登录", web = "连接南财课表", local = "创建本机课表", file = "导入课表", feed = "订阅课表"
    var id: String { rawValue }
}

struct WelcomeView: View {
    @Environment(AppModel.self) var model
    @Environment(\.colorScheme) private var scheme
    @Environment(\.dynamicTypeSize) private var typeSize
    @State private var route: SetupRoute?
    @State private var showInfo = false
    var reconnect = false

    var body: some View {
        GeometryReader { geo in
            let landscape = geo.size.width >= 760
            if landscape {
                HStack(spacing: 0) {
                    CampusArt(focus: 0.47)
                        .frame(width: geo.size.width * 0.505)
                        .ignoresSafeArea()
                    ScrollView {
                        controls
                            .frame(maxWidth: 380)
                            .padding(.horizontal, 36)
                            .padding(.vertical, 36)
                            .frame(maxWidth: .infinity, minHeight: geo.size.height)
                    }
                }
            } else {
                ScrollView {
                    VStack(spacing: 0) {
                        let height = min(
                            max(geo.size.height * (reconnect || typeSize.isAccessibilitySize ? 0.27 : 0.46), 200), 440)
                        CampusArt(focus: 0.4)
                            .frame(height: height)
                            .mask(
                                LinearGradient(
                                    stops: [
                                        .init(color: .black, location: 0.79),
                                        .init(color: .clear, location: 1),
                                    ],
                                    startPoint: .top, endPoint: .bottom))
                        controls
                            .padding(.horizontal, 28)
                            .frame(maxWidth: 480)
                            .padding(.bottom, 30)
                    }
                    .frame(maxWidth: .infinity)
                }
                .ignoresSafeArea(edges: .top)
            }
        }
        .background(Color.panel.ignoresSafeArea())
        .sheet(item: $route) { choice in
            NavigationStack {
                Group {
                    switch choice {
                    case .school: SchoolLogin()
                    case .web: ServiceLogin()
                    case .local, .file, .feed: LocalSetup(route: choice)
                    }
                }
                .navigationTitle(choice.rawValue).compactTitle()
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) {
                        Button("取消") { route = nil }.keyboardShortcut(.cancelAction)
                    }
                }
            }
            .modalSize(width: choice == .school ? 760 : 500, height: 635)
        }
        .sheet(isPresented: $showInfo) {
            NavigationStack { PrivacyInfo().toolbar { CloseSheet() } }.modalSize()
        }
    }

    private var controls: some View {
        VStack(spacing: 0) {
            Text(reconnect ? "连接课表" : "南财课表")
                .font(.system(size: 36, weight: .bold, design: .rounded)).tracking(1.5)
                .padding(.bottom, 10)
            Text(
                model.kind == .feed
                    ? "更换链接后保留本机备注、待办和手动考试。" : reconnect && !model.demo ? "使用原账号登录，可保留课程备注和待办。" : "看课表、查成绩，提前安排每一天。"
            )
            .font(.body).foregroundStyle(.secondary).multilineTextAlignment(.center)
            .padding(.bottom, 30)
            if model.kind != .feed {
                VStack(spacing: 13) {
                    Button {
                        route = .school
                    } label: {
                        Label("从学校教务系统导入", systemImage: "building.columns.fill")
                            .font(.headline).multilineTextAlignment(.center)
                            .padding(.vertical, typeSize.isAccessibilitySize ? 14 : 5).padding(.horizontal, 14)
                            .frame(maxWidth: .infinity, minHeight: 52)
                            .foregroundStyle(.white)
                            .background(Color.inkBlue.gradient, in: RoundedRectangle(cornerRadius: 26, style: .continuous))
                            .contentShape(RoundedRectangle(cornerRadius: 26, style: .continuous))
                    }
                    .buttonStyle(.plain).accessibilityIdentifier("setup.school")
                    Button {
                        route = .web
                    } label: {
                        Label("连接南财课表服务", systemImage: "arrow.triangle.2.circlepath.icloud.fill")
                            .font(.headline).multilineTextAlignment(.center)
                            .padding(.vertical, typeSize.isAccessibilitySize ? 14 : 5).padding(.horizontal, 14)
                            .frame(maxWidth: .infinity, minHeight: 52)
                            .foregroundStyle(scheme == .dark ? Color.cyan : Color.inkBlue)
                            .background(
                                Color.inkBlue.opacity(0.10), in: RoundedRectangle(cornerRadius: 26, style: .continuous)
                            )
                            .contentShape(RoundedRectangle(cornerRadius: 26, style: .continuous))
                    }
                    .buttonStyle(.plain).accessibilityIdentifier("setup.service")
                }
            }
            if !reconnect || model.demo {
                let layout =
                    typeSize.isAccessibilitySize
                    ? AnyLayout(VStackLayout(spacing: 17)) : AnyLayout(HStackLayout(spacing: 14))
                layout {
                    Button("手动创建") { route = .local }.accessibilityIdentifier("setup.manual")
                    if !typeSize.isAccessibilitySize { Divider().frame(height: 14) }
                    Button("导入文件") { route = .file }
                    if !typeSize.isAccessibilitySize { Divider().frame(height: 14) }
                    Button("订阅链接") { route = .feed }
                }
                .font(.callout.weight(.medium)).buttonStyle(.plain)
                .padding(.vertical, 24)
                if !reconnect {
                    Button {
                        model.useDemo()
                    } label: {
                        Label("体验示例课表", systemImage: "play.circle").font(.callout.weight(.medium))
                            .padding(.vertical, 6)
                    }.buttonStyle(.plain).foregroundStyle(Color.brand).accessibilityIdentifier("setup.demo")
                }
            } else if model.kind == .feed {
                Button("更换订阅链接") { route = .feed }.padding(.top, 20)
            }
            Button {
                showInfo = true
            } label: {
                Text("非官方应用  ·  使用说明与隐私").font(.footnote).foregroundStyle(.secondary)
            }
            .buttonStyle(.plain).padding(.top, 26)
        }
    }
}

struct PrivacyInfo: View {
    var allowActions = false

    var body: some View {
        List {
            Section("关于南财课表") {
                NavigationLink {
                    HelpCenter(allowActions: allowActions)
                } label: {
                    Label("使用指南与常见问题", systemImage: "questionmark.circle")
                }.accessibilityIdentifier("help.center")
                Text("本应用由第三方开发，与南京财经大学无隶属关系。排课、考试、成绩和选课结果以学校教务系统为准。使用前请确认符合学校信息系统使用规定。")
            }
            Section("学校直连") {
                Text("登录页由学校提供，账号、密码和验证信息在校方页面填写。校历、教室课表、同班同学等查询使用学校移动教务，短期授权只保存在内存中。应用只保存本机刷新所需的学校会话、课表和查询缓存，不保存学校密码。")
            }
            Section("南财课表服务") {
                Text("选择网站服务时，所选站点会代为访问学校并保留登录会话与教务数据。账号密码登录会将密码交给该站点用于当次认证。只连接你信任的站点。")
                Text("订阅地址相当于查看课表的凭据，请勿公开。清除此设备的数据不会使其他设备的链接失效。")
            }
            Section("本机数据和权限") {
                Text("课表与会话保存在本机加密文件中。通知、实时活动和桌面小组件可能在锁屏或共享屏幕上显示课程、时间及地点，可在设置中关闭。")
                Text("提醒事项和日历默认关闭。开启后，专用清单会双向同步待办（含备注），专用日历会接收常用学期课程和考试。内容可能随系统账户传到其他设备。暂停或退出时系统记录会保留。")
                Text("小组件显示待办需另外开启。只共享前八条未完成事项的标题、截止时间和优先级，不共享备注。")
                Text("选课预览可在本机连接记录中关闭和清除。批次最多预览 7 天，课程和余量最多 24 小时。故障摘要只含来源类型、时间、功能和结果。")
                Text("名单仅在查看时读取。导出的文件由你保管。退出后本机课表、待办、登录信息、通知和小组件快照会一同清除。")
            }
        }
        .navigationTitle("使用说明与隐私").compactTitle()
    }
}
