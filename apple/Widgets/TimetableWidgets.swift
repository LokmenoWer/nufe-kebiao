import SwiftUI
import WidgetKit

@main
struct KebiaoBundle: WidgetBundle {
    var body: some Widget {
        TodayWidget()
        WeekWidget()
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

    var focus: WidgetItem? { snapshot.flatMap { WidgetDay($0, from: date, mode: display.day)?.focus(at: date) } }

    var link: URL? { focus?.link }

    static func sample() -> Self {
        let now = Date()
        let snapshot = WidgetSnapshot(agenda: Agenda(SampleTerm.make(now: now)), exams: [], expired: false, now: now)
        return Entry(date: now, snapshot: snapshot)
    }
}

struct Provider<Intent: TimetableIntent>: AppIntentTimelineProvider {
    func placeholder(in context: Context) -> Entry { .sample() }

    func snapshot(for configuration: Intent, in context: Context) async -> Entry {
        if context.isPreview {
            var entry = Entry.sample()
            entry.display = configuration.display
            return entry
        }
        let now = Date(), data = WidgetFile.read()
        return Entry(
            date: now, snapshot: data, selection: WidgetFile.readPage()?.selected(at: now, in: data),
            display: configuration.display)
    }

    func timeline(for configuration: Intent, in context: Context) async -> Timeline<Entry> {
        let now = Date(), data = WidgetFile.read()
        // 课程开始、结束和跨日再刷新。控制一次归档的视图数量，避免翻周时构建整周的重复网格。
        let times = (data?.timeline(from: now) ?? [now]).prefix(14)
        let page = WidgetFile.readPage()
        let entries = times.map {
            Entry(
                date: $0, snapshot: data, selection: page?.selected(at: $0, in: data),
                display: configuration.display)
        }
        let refresh = min(times.last ?? .distantFuture, now.addingTimeInterval(6 * 3600))
        return Timeline(entries: entries, policy: .after(data == nil ? now.addingTimeInterval(6 * 3600) : refresh))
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
        .description("查看今天或明天。小号可选单节或两节课，中号看一天，大号还能预告后续安排。")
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
        .description("按节次或按时长铺满。点箭头翻周，点课程查看当天安排。")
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
        case .accessoryInline:
            if let next {
                let info = WidgetGlance(next, now: entry.date)
                Text(
                    [next.active(at: entry.date) ? info.label : info.date, info.time, info.title, next.roomCode]
                        .joinedNonempty(" "))
            } else {
                Text(empty)
            }
        case .accessoryRectangular:
            if let next {
                let info = WidgetGlance(next, now: entry.date)
                VStack(alignment: .leading, spacing: 1) {
                    Text(info.title).font(.headline)
                    Text(
                        [info.date, next.hasTime ? Campus.interval(next.start, next.end) : next.units, next.roomCode]
                            .joinedNonempty(" ")
                    )
                    .font(.caption)
                    if let alert = entry.snapshot?.notice(at: entry.date) {
                        Text(alert).font(.caption)
                    } else if let timer = info.countdown {
                        HStack(spacing: 4) {
                            Text("距\(info.label)")
                            Text(timerInterval: timer, countsDown: true).monospacedDigit()
                        }.font(.caption.bold())
                    } else if let more = next.former ?? next.teacher {
                        Text(more).font(.caption)
                    }
                }
                .lineLimit(1).minimumScaleFactor(0.8)
            } else {
                Text(empty)
            }
        case .accessoryCircular:
            if let next {
                let info = WidgetGlance(next, now: entry.date)
                VStack(spacing: 1) {
                    Text(info.label).font(.caption2)
                    Text(info.time).font(.caption.bold().monospacedDigit())
                }
                .lineLimit(1).minimumScaleFactor(0.72)
                .accessibilityElement(children: .ignore).accessibilityLabel(next.spoken)
            } else {
                Image(systemName: "calendar")
            }
        #endif
        default:
            if let data = entry.snapshot {
                WidgetAgenda(
                    snapshot: data, now: entry.date,
                    size: family == .systemLarge ? .large : (family == .systemMedium ? .medium : .small),
                    mode: entry.display.day, list: entry.display.list)
            } else {
                EmptyWidget()
            }
        }
    }
}
