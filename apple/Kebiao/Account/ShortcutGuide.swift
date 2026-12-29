import SwiftUI
import AppIntents

struct ShortcutGuide: View {
    @Environment(AppModel.self) private var model
    @State private var date = Campus.day(.now)

    var body: some View {
        Form {
            Section {
                #if os(iOS)
                ShortcutsLink()
                #else
                if let shortcuts = URL(string: "shortcuts://") { Link("打开快捷指令", destination: shortcuts) }
                #endif
                Text("试着对 Siri 说“用南财课表看下一节课”或“用南财课表查下一场考试”。也可以在「快捷指令」中搜索南财课表，将动作加入自己的快捷指令。")
            } footer: {
                Text("解锁后可用。课程和考试来自本机记录，也可离线查询。日期按北京时间计算。")
            }
            Section("课程与考试") {
                Text("下一节课、今天的课、明天的课、按日期查课、本周课程、课表变动和下一场考试。")
                DatePicker("试查日期", selection: $date, displayedComponents: .date)
                Text(QuickLookups.day(date).describe(model.notebook)).foregroundStyle(.secondary).textSelection(.enabled)
                    .privacySensitive()
            }
            Section("待办事项") {
                Text("“查看待办事项”会列出未完成数量、逾期数量和前三项。已启用系统提醒事项时，会先核对连接的清单。")
                Text("“添加课表待办”可以设置备注、截止时间和到期提醒。没有截止时间也可保存。")
                if model.notebook?.taskList?.list.enabled != true {
                    NavigationLink("通知权限与系统联动") { ReminderSettings() }
                }
            }
            #if os(macOS)
            Section("键盘快捷键") {
                LabeledContent("回到今天 / 本周", value: "⌘T / ⌘2")
                LabeledContent("前一天 / 后一天", value: "⌥⌘← / ⌥⌘→")
                LabeledContent("上一周 / 下一周", value: "⌥⌘↑ / ⌥⌘↓")
                LabeledContent("新建课程 / 待办", value: "⌘N / ⇧⌘N")
                LabeledContent("搜索课程 / 刷新", value: "⌘F / ⌘R")
                LabeledContent("待办 / 考试", value: "⌘3 / ⌘4")
                LabeledContent("课表变动 / 学期总览", value: "⌘5 / ⌘6")
                LabeledContent("分享周课表", value: "⇧⌘S")
            }
            #endif
        }.formStyle(.grouped).navigationTitle("快捷指令与 Siri").compactTitle()
    }
}
