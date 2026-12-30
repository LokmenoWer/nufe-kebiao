import SwiftUI

/// 登录前也能查说明。只有从已打开的个人课表进入时才提供操作入口。
struct HelpCenter: View {
    @Environment(AppModel.self) private var model
    @State private var query = ""
    let allowActions: Bool

    private enum SectionLink: String {
        case widgets = "小组件预览", alerts = "通知与提醒", planner = "提醒事项与日历"
        case log = "本机连接记录", backup = "备份与恢复", shortcuts = "快捷指令与 Siri"
    }
    private struct Topic: Identifiable {
        let id: String
        let title: String
        let answer: String
        let link: SectionLink?

        init(_ id: String, _ title: String, _ answer: String, _ link: SectionLink? = nil) {
            self.id = id
            self.title = title
            self.answer = answer
            self.link = link
        }
    }

    private static let topics: [Topic] = [
        Topic(
            "records", "为什么没有成绩、教室或选课入口？",
            "学业入口随数据来源变化。直连学校或连接课表服务可查询教务记录，服务模式还可管理志愿计划。本机课表和文件导入不含在线查询。订阅链接只提供部分日期的安排。更换来源前请先备份。", .backup),
        Topic(
            "semester", "怎样切换学期，补上还没排时间的课？",
            "从「学业 → 学期总览」选学期。在线课表可固定为常用学期，提醒和小组件跟随常用学期。时间待定的课可以先建核对待办，知道日期后再点「本机补排」。学校排好后回到总览核对。"),
        Topic(
            "course", "怎样改课程、查看调课和停课？",
            "轻点日课表或周课表中的课程看详情，编辑配色和私人备注。自建课可修改或移除单次安排。网络课表中的排课以学校为准，到课表变动查看最近 7 天的调整。向上滚动看后面的课，左右滑动切周。"),
        Topic(
            "exams", "手动考试到点后去哪了？",
            "在「一周课表」小组件上，已定时间的考试显示为红色格子，和课程重叠时并排显示。点考试看当天考场。已交卷的考试会从桌面移出，可到「学业 → 考试安排 → 全部考试」查找或修改手动记录。桌面刷新由系统安排。"),
        Topic(
            "widgets", "桌面小组件和应用显示不同",
            "先确认常用学期和共享开关。预览可设置本周、下周、完整七天、日期和已结束课程的显示，点「应用到桌面」后生效。若某一块没有变化，长按编辑，检查「单独设置此组件」。只想刷新时点「刷新组件」。", .widgets),
        Topic(
            "tasks", "怎样让待办出现在苹果提醒事项？",
            "连接后，两边都可以编辑专用清单里的普通待办，其他清单和重复事项请留在系统中处理。已有清单时先选择连接已有清单。新建前核对系统账户，避免重复。示例课表也会写入系统，请先换成自己的课表。", .planner),
        Topic(
            "calendar", "系统日历里缺课或出现重复日程",
            "确认常用学期和需要同步的课程、考试，打开日历同步明细核对。只有时间已定且尚未结束的安排才会写入。订阅、导入文件和应用写入可以同时存在，建议只保留一种。请在退出前按需移除已同步的未来日程。", .planner),
        Topic(
            "alarm", "收不到通知，或同一事项响两次",
            "检查系统通知权限及已安排本机提醒。应用优先排最近 60 条，打开应用或刷新可补排。待办的系统闹钟由苹果提醒事项发出。日历、Scriptable 和其他设备的通知需分别检查。", .alerts),
        Topic(
            "network", "教务报错 500、429 或提示重新登录",
            "先核对网络和操作时间。500 可稍后在原页面重试，429 请等限流结束。会话过期时从「我的」重新登录原账号，订阅模式则更新链接。反馈问题可以复制故障摘要，请勿提供学号、密码或订阅地址。", .log),
        Topic("selection", "离线余量能用来选课吗？", "离线预览只供参考。请联网刷新再核对志愿和开放时间。开选和截止待办只用于提醒。保存或执行后如没有回执，先查看服务器计划和学校结果，再决定后续操作。", .log),
        Topic("shortcuts", "怎样用 Siri 查课、加待办？", "在快捷指令里搜索南财课表，可按日期查课、看下一场考试，或给新待办加上备注和提醒。日程按北京时间计算。", .shortcuts),
        Topic(
            "transfer", "换手机或重装前如何保留记录？", "先导出加密备份，单独保管密码。在新设备登录后选择要合并的内容，或从欢迎页导入为离线课表。备份不含登录凭据、成绩和系统关联。恢复后核对待办提醒并接回原清单。",
            .backup),
    ]

    private var matches: [Topic] {
        let key = query.trimmed
        if key.isEmpty { return Self.topics }
        return Self.topics.filter {
            [$0.title, $0.answer, $0.link?.rawValue ?? ""].contains { $0.localizedCaseInsensitiveContains(key) }
        }
    }

    var body: some View {
        List {
            if allowActions, let book = model.notebook, query.trimmed.isEmpty {
                Section {
                    LabeledContent("当前来源", value: book.kind.rawValue)
                    if !model.hasGroup {
                        Text("当前版本可预览小组件，未启用桌面共享。").foregroundStyle(.secondary)
                    }
                }
            }
            ForEach(matches) { topic in
                Section {
                    Text(topic.answer).textSelection(.enabled)
                    if let link = topic.link, allowActions, model.notebook != nil, link != .log || model.canSync {
                        NavigationLink {
                            destination(link)
                        } label: {
                            Text("打开" + link.rawValue)
                        }.accessibilityIdentifier("help." + topic.id)
                    }
                } header: {
                    Text(topic.title).font(.headline).foregroundStyle(.primary)
                }
            }
        }
        .navigationTitle("使用指南与常见问题").compactTitle()
        .searchable(text: $query, prompt: "搜索问题或功能")
        .overlay {
            if matches.isEmpty { ContentUnavailableView.search(text: query) }
        }
    }

    @ViewBuilder
    private func destination(_ link: SectionLink) -> some View {
        if let book = model.notebook {
            switch link {
            case .alerts: ReminderSettings()
            case .planner: SystemSettings()
            case .log: ConnectionLog()
            case .widgets: WidgetPreview(book: book, expired: model.requiresLogin)
            case .backup: BackupCenter()
            case .shortcuts: ShortcutGuide()
            }
        }
    }
}
