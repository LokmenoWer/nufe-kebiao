import SwiftUI
import WidgetKit

private struct TaskEntry: TimelineEntry {
    var date: Date
    var items: WidgetTasks?

    static var sample: Self {
        let now = Date()
        return Self(
            date: now,
            items: WidgetTasks([
                Assignment(title: "整理统计学实验报告", due: now.addingTimeInterval(3600), priorityValue: .high),
                Assignment(title: "复习线性代数", due: Campus.adding(1, to: now), dateMode: .allDay),
                Assignment(title: "借阅参考书", due: now, dateMode: .undated),
            ]))
    }
}

private struct TaskProvider: TimelineProvider {
    func placeholder(in context: Context) -> TaskEntry { .sample }
    func getSnapshot(in context: Context, completion: @escaping (TaskEntry) -> Void) {
        completion(context.isPreview ? .sample : TaskEntry(date: .now, items: WidgetFile.read()?.tasks))
    }
    func getTimeline(in context: Context, completion: @escaping (Timeline<TaskEntry>) -> Void) {
        let now = Date()
        let items = WidgetFile.read()?.tasks
        let moments = items?.timeline(from: now) ?? [now]
        completion(
            Timeline(
                entries: moments.map { TaskEntry(date: $0, items: items) },
                policy: .after(now.addingTimeInterval(6 * 3600))))
    }
}

struct TaskWidget: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: "wiki.nufe.tasks", provider: TaskProvider()) { entry in
            TaskWidgetView(entry: entry)
                .containerBackground(.background, for: .widget)
                .privacySensitive()
        }
        .configurationDisplayName("待办事项")
        .description("看截止时间和优先级，点圆圈完成。请先在“我的”中开启小组件显示待办。")
        #if os(iOS)
        .supportedFamilies([.systemSmall, .systemMedium, .systemLarge, .accessoryRectangular])
        #else
        .supportedFamilies([.systemSmall, .systemMedium, .systemLarge])
        #endif
    }
}

private struct TaskWidgetView: View {
    @Environment(\.widgetFamily) private var family
    let entry: TaskEntry

    var body: some View {
        let list = entry.items == nil ? WidgetPanel.tasks.settingsLink : URL(string: "nufetimetable://tasks")
        #if os(iOS)
        if family == .accessoryRectangular {
            WidgetTaskAccessory(items: entry.items, now: entry.date).widgetURL(list)
        } else {
            board
        }
        #else
        board
        #endif
    }

    private var board: some View {
        let fallback =
            entry.items == nil
            ? WidgetPanel.tasks.settingsLink
            : URL(string: entry.items?.count == 0 ? "nufetimetable://tasks?new=1" : "nufetimetable://tasks")
        return WidgetTaskBoard(
            items: entry.items, now: entry.date,
            size: family == .systemSmall ? .small : family == .systemMedium ? .medium : .large, interactive: true
        )
        .widgetURL(family == .systemSmall ? entry.items?.rows.first?.link ?? fallback : fallback)
    }
}
