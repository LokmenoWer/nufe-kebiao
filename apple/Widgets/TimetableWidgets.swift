import SwiftUI
import WidgetKit

@main
struct KebiaoBundle: WidgetBundle {
    var body: some Widget {
        TodayWidget()
        WeekWidget()
        ExamWidget()
        TaskWidget()
        #if os(iOS)
        LessonLiveActivity()
        #endif
    }
}

struct Entry: TimelineEntry {
    let date: Date
    var snapshot: WidgetSnapshot?
    var selection: Date?
    var display = WidgetDisplay()

    var focus: WidgetItem? {
        snapshot.flatMap { WidgetDay($0, from: date, mode: display.day, finished: display.finished)?.focus(at: date) }
    }

    var link: URL? {
        if let focus { return focus.link }
        guard snapshot != nil else { return WidgetPanel.day.settingsLink }
        return WidgetItem.dayLink(display.day == .tomorrow ? Campus.adding(1, to: date) : date)
    }

    static func sample(exams: Bool = false) -> Self {
        let now = Date()
        let snapshot = WidgetSnapshot(
            agenda: Agenda(SampleTerm.make(now: now)), exams: exams ? SampleTerm.exams(now: now) : [], expired: false,
            now: now)
        return Entry(date: now, snapshot: snapshot)
    }

    static func timeline(display configured: WidgetDisplay = .init(), independent: Bool = false, examsOnly: Bool = false)
        -> Timeline<Entry>
    {
        let now = Date(), data = WidgetFile.read()
        let display = configured.resolved(in: data, independent: independent)
        let times = data?.timeline(from: now, examsOnly: examsOnly) ?? [now]
        let page = examsOnly ? nil : WidgetFile.readPage(for: display.week)
        let entries = times.map {
            Entry(date: $0, snapshot: data, selection: page?.selected(at: $0, in: data), display: display)
        }
        let refresh = now.addingTimeInterval(6 * 3600)
        // 超出常规条数额外预排的考试不能推迟下次排课。
        let lastRegular = times.prefix(WidgetSnapshot.regularTimelineCount).last ?? refresh
        return Timeline(entries: entries, policy: .after(data == nil ? refresh : min(lastRegular, refresh)))
    }
}

struct Provider<Intent: TimetableIntent>: AppIntentTimelineProvider {
    private var example: Entry {
        guard Intent.self == WeekOptions.self else { return .sample() }
        var entry = Entry.sample(exams: true)
        // 临近周末时示例考试可能落在下周，图库直接展示有考试的那一页。
        entry.selection = entry.snapshot?.entries.first(where: \.exam)?.currentDate
        return entry
    }

    func placeholder(in context: Context) -> Entry { example }

    func snapshot(for configuration: Intent, in context: Context) async -> Entry {
        if context.isPreview {
            var entry = example
            entry.display = configuration.display
            return entry
        }
        let now = Date(), data = WidgetFile.read()
        let display = configuration.display.resolved(in: data, independent: configuration.independent)
        return Entry(
            date: now, snapshot: data, selection: WidgetFile.readPage(for: display.week)?.selected(at: now, in: data),
            display: display)
    }

    func timeline(for configuration: Intent, in context: Context) async -> Timeline<Entry> {
        Entry.timeline(display: configuration.display, independent: configuration.independent)
    }
}

struct TodayWidget: Widget {
    var body: some WidgetConfiguration {
        AppIntentConfiguration(kind: "wiki.nufe.today", intent: DayOptions.self, provider: Provider<DayOptions>()) {
            entry in
            TodayView(entry: entry)
                .containerBackground(.background, for: .widget)
                .widgetURL(entry.link)
                .privacySensitive()
        }
        .configurationDisplayName("下一节课")
        .description("自动预告、固定看今天或从明天起。可在 App 预览并应用，或单独编辑这个组件。")
        #if os(iOS)
        .supportedFamilies([
            .systemSmall, .systemMedium, .systemLarge, .accessoryRectangular, .accessoryInline, .accessoryCircular,
        ])
        #else
        .supportedFamilies([.systemSmall, .systemMedium, .systemLarge])
        #endif
    }
}

struct WeekWidget: Widget {
    nonisolated static let kind = "wiki.nufe.week"

    var body: some WidgetConfiguration {
        AppIntentConfiguration(kind: Self.kind, intent: WeekOptions.self, provider: Provider<WeekOptions>()) { entry in
            WeekView(entry: entry)
                .containerBackground(.background, for: .widget)
                .privacySensitive()
        }
        .contentMarginsDisabled()
        .configurationDisplayName("一周课表")
        .description("课程和考试按日期排在同一张表里。点红色考试块看考场，点箭头翻周。")
        .supportedFamilies([.systemMedium, .systemLarge, .systemExtraLarge])
    }
}

struct EmptyWidget: View {
    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Label("南财课表", systemImage: "calendar").foregroundStyle(Color.inkBlue).font(.headline)
            Text("打开 App 导入课表并允许共享")
                .font(.subheadline.weight(.medium))
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
    }
}

private struct TodayView: View {
    @Environment(\.widgetFamily) private var family
    let entry: Entry

    var body: some View {
        #if os(iOS)
        let next = entry.focus
        let empty =
            entry.snapshot.map {
                $0.notice(at: entry.date) ?? $0.emptyText(at: entry.date, mode: entry.display.day)
            } ?? "打开南财课表导入"
        #endif
        switch family {
        #if os(iOS)
        case .accessoryInline, .accessoryRectangular, .accessoryCircular:
            WidgetLessonAccessory(
                family: family, next: next, empty: empty, now: entry.date,
                notice: entry.snapshot?.notice(at: entry.date))
        #endif
        default:
            if let data = entry.snapshot {
                WidgetAgenda(
                    snapshot: data, now: entry.date,
                    size: family == .systemLarge ? .large : (family == .systemMedium ? .medium : .small),
                    mode: entry.display.day, list: entry.display.list, finished: entry.display.finished)
            } else {
                EmptyWidget()
            }
        }
    }
}
