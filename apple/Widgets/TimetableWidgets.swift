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

    var link: URL? {
        guard let snapshot else { return nil }
        return WidgetDay(snapshot, from: date)?.focus(at: date)?.link
    }

    static func sample() -> Self {
        let now = Date()
        let snapshot = WidgetSnapshot(agenda: Agenda(SampleTerm.make(now: now)), exams: [], expired: false, now: now)
        return Entry(date: now, snapshot: snapshot)
    }
}

struct Provider: TimelineProvider {
    func placeholder(in context: Context) -> Entry { .sample() }

    func getSnapshot(in context: Context, completion: @escaping (Entry) -> Void) {
        if context.isPreview { completion(.sample()); return }
        let now = Date(), data = WidgetFile.read()
        completion(Entry(date: now, snapshot: data, selection: WidgetFile.readPage()?.selected(at: now, in: data)))
    }

    func getTimeline(in context: Context, completion: @escaping (Timeline<Entry>) -> Void) {
        let now = Date(), data = WidgetFile.read()
        // 课程开始、结束和跨日再刷新。控制一次归档的视图数量，避免翻周时构建整周的重复网格。
        let times = (data?.timeline(from: now) ?? [now]).prefix(14)
        let page = WidgetFile.readPage()
        let entries = times.map { Entry(date: $0, snapshot: data, selection: page?.selected(at: $0, in: data)) }
        let refresh = min(times.last ?? .distantFuture, now.addingTimeInterval(6 * 3600))
        completion(Timeline(entries: entries, policy: .after(data == nil ? now.addingTimeInterval(6 * 3600) : refresh)))
    }
}

struct TodayWidget: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: "wiki.nufe.today", provider: Provider()) { entry in
            TodayView(entry: entry)
                .containerBackground(.background, for: .widget)
                .widgetURL(entry.link)
                .privacySensitive()
        }
        .configurationDisplayName("下一节课")
        .description("小号看下一节课，中号按时间查看一天的课表，大号还能查看后续日期。")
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
        StaticConfiguration(kind: Self.kind, provider: Provider()) { entry in
            WeekView(entry: entry)
                .containerBackground(.background, for: .widget)
                .privacySensitive()
        }
        .contentMarginsDisabled()
        .configurationDisplayName("一周课表")
        .description("按节次对齐整周课程，点箭头切周。大号可查看更多教室和时间。")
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
        let next = entry.snapshot.flatMap { WidgetDay($0, from: entry.date)?.focus(at: entry.date) }
        #endif
        switch family {
        #if os(iOS)
        case .accessoryInline:
            if let next {
                Text([next.hasTime ? Campus.clock(next.start) : next.units, next.name, next.roomCode].joinedNonempty(" "))
            } else {
                Text("南财课表 · 暂无安排")
            }
        case .accessoryRectangular:
            if let next {
                VStack(alignment: .leading) {
                    Text(next.name).font(.headline)
                    Text(
                        [
                            Campus.relative(next.start, now: entry.date),
                            next.hasTime ? Campus.clock(next.start) : next.units, next.roomCode,
                        ].joinedNonempty(
                            " ")
                    )
                    .font(.caption)
                }
            } else {
                Text("南财课表 · 暂无安排")
            }
        case .accessoryCircular:
            if let next {
                let active = next.active(at: entry.date)
                VStack(spacing: 1) {
                    Image(systemName: next.exam ? "pencil" : "book.closed")
                    Text(next.hasTime ? Campus.clock(active ? next.end : next.start) : next.units).font(.caption2.bold())
                }
            } else {
                Image(systemName: "calendar")
            }
        #endif
        default:
            if let data = entry.snapshot {
                WidgetAgenda(
                    snapshot: data, now: entry.date,
                    size: family == .systemLarge ? .large : (family == .systemMedium ? .medium : .small))
            } else {
                EmptyWidget()
            }
        }
    }
}
