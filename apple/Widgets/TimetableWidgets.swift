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

    func link(week: Bool) -> URL? {
        let row = snapshot?.next(date)
        let target = week ? "week" : row?.exam == true ? "exams" : "day"
        return URL(string: "nufetimetable://\(target)?date=\(Campus.ymd(row?.start ?? date))")
    }

    static func sample() -> Self {
        let now = Date()
        let anchor = Campus.adding(-49, to: Campus.monday(now))
        let term = Term(semester: Semester(id: 1, name: "示例"), firstMonday: anchor, weeks: 18, courses: [], updated: now)
        var snapshot = WidgetSnapshot(agenda: Agenda(term), exams: [], expired: false)
        let names = ["高等数学", "大学英语", "统计学", "宏观经济学", "线性代数", "程序设计基础", "大学体育"]
        let rooms = ["德正楼 Z3-117", "德业楼 Z4-203", "德业楼 Z4-108", "德济楼 Z2-112"]
        for i in 0..<14 {
            let seconds = Double(i / 2 * 86400 + i % 2 * 9600 + 900)
            snapshot.entries.append(
                WidgetItem(
                    id: "\(i)", name: names[i % 7], room: rooms[i % 4],
                    start: now.addingTimeInterval(seconds), end: now.addingTimeInterval(seconds + 5100),
                    color: CourseColors.palette[i % 7], exam: false, units: i % 2 == 0 ? "第 1–2 节" : "第 3–4 节"))
        }
        return Entry(date: now, snapshot: snapshot)
    }
}

struct Provider: TimelineProvider {
    func placeholder(in context: Context) -> Entry { .sample() }

    func getSnapshot(in context: Context, completion: @escaping (Entry) -> Void) {
        if context.isPreview { completion(.sample()) } else { completion(Entry(date: .now, snapshot: WidgetFile.read())) }
    }

    func getTimeline(in context: Context, completion: @escaping (Timeline<Entry>) -> Void) {
        let now = Date(), data = WidgetFile.read()
        let times = data?.timeline(from: now) ?? [now]
        let entries = times.map { Entry(date: $0, snapshot: data) }
        completion(Timeline(entries: entries, policy: .after(now.addingTimeInterval(6 * 3600))))
    }
}

struct TodayWidget: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: "wiki.nufe.today", provider: Provider()) { entry in
            TodayView(entry: entry)
                .containerBackground(.background, for: .widget)
                .widgetURL(entry.link(week: false))
                .privacySensitive()
        }
        .configurationDisplayName("下一节课")
        .description("查看正在进行的课程、下一节课与考试倒计时。")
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
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: "wiki.nufe.week", provider: Provider()) { entry in
            WeekView(entry: entry)
                .containerBackground(.background, for: .widget)
                .widgetURL(entry.link(week: true))
                .privacySensitive()
        }
        .configurationDisplayName("一周课表")
        .description("按天查看整周课程，本周无剩余课程时显示下一个有课周。")
        .supportedFamilies([.systemMedium, .systemLarge, .systemExtraLarge])
    }
}

private struct EmptyWidget: View {
    let configured: Bool
    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Label("南财课表", systemImage: "calendar").foregroundStyle(Color.inkBlue).font(.headline)
            Text(configured ? "暂无后续安排" : "打开 App 导入课表")
                .font(.subheadline.weight(.medium))
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
    }
}

private struct TodayView: View {
    @Environment(\.widgetFamily) private var family
    let entry: Entry

    var body: some View {
        let next = entry.snapshot?.next(entry.date)
        switch family {
        #if os(iOS)
        case .accessoryInline:
            if let next {
                Text([Campus.clock(next.start), next.name, next.room].joinedNonempty(" "))
            } else {
                Text("南财课表 · 暂无安排")
            }
        case .accessoryRectangular:
            if let next {
                VStack(alignment: .leading) {
                    Text(next.name).font(.headline)
                    Text(
                        [Campus.relative(next.start, now: entry.date), Campus.clock(next.start), next.room].joinedNonempty(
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
                    Text(Campus.clock(active ? next.end : next.start)).font(.caption2.bold())
                }
            } else {
                Image(systemName: "calendar")
            }
        #endif
        default:
            if let next {
                VStack(alignment: .leading, spacing: 12) {
                    HStack(spacing: 14) {
                        focus(next)
                        if family == .systemMedium { Divider(); remaining(next, count: 3) }
                    }
                    if family == .systemLarge { Divider(); remaining(next, count: 4) }
                }
            } else {
                EmptyWidget(configured: entry.snapshot != nil)
            }
        }
    }

    private func focus(_ row: WidgetItem) -> some View {
        let active = row.active(at: entry.date)
        let same = Campus.day(row.start) == Campus.day(entry.date)
        let tint = Color(rgb: row.color)
        return VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text(active ? (row.exam ? "考试中" : "上课中") : (same ? "下一项" : Campus.relative(row.start, now: entry.date)))
                    .foregroundStyle(tint)
                Spacer(minLength: 2)
                if entry.snapshot?.expired == true {
                    Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
                } else {
                    Text(row.exam ? "考试" : Campus.weekdayText(row.start)).foregroundStyle(.secondary)
                }
            }.font(.caption.bold())
            Spacer(minLength: 0)
            Text(row.name).font(.system(.title3, design: .rounded, weight: .bold)).lineLimit(2).minimumScaleFactor(0.76)
            Text(row.room.or("地点待定")).font(.caption.weight(.medium)).foregroundStyle(.secondary).lineLimit(1)
            Text(Campus.interval(row.start, row.end)).font(.caption.monospacedDigit()).foregroundStyle(.secondary)
            Spacer(minLength: 0)
            if active || same {
                HStack(spacing: 4) {
                    Text(active ? "剩余" : "还有")
                    Text(timerInterval: entry.date...(active ? row.end : row.start), countsDown: true).monospacedDigit()
                }.font(.subheadline.bold()).foregroundStyle(tint).lineLimit(1).minimumScaleFactor(0.75)
            } else {
                Text(row.units).font(.caption.bold()).foregroundStyle(tint)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
    }

    private func remaining(_ item: WidgetItem, count: Int) -> some View {
        let rows = Array((entry.snapshot?.entries ?? []).filter { $0.end > entry.date && $0.id != item.id }.prefix(count))
        return VStack(alignment: .leading, spacing: 7) {
            ForEach(rows) { row in
                HStack(spacing: 6) {
                    Capsule().fill(Color(rgb: row.color)).frame(width: 3)
                    VStack(alignment: .leading, spacing: 1) {
                        Text(row.name).font(.caption.bold()).lineLimit(1)
                        Text(
                            [Campus.relative(row.start, now: entry.date), Campus.clock(row.start), row.room].joinedNonempty(
                                " ")
                        )
                        .font(.caption2).foregroundStyle(.secondary).lineLimit(1)
                    }
                    Spacer(minLength: 0)
                }
                .frame(maxHeight: 36)
            }
            if rows.isEmpty { Text("之后暂无安排").font(.caption).foregroundStyle(.secondary) }
        }.frame(maxWidth: .infinity, alignment: .leading)
    }
}

private struct WeekView: View {
    @Environment(\.widgetFamily) var family
    let entry: Entry

    var body: some View {
        if let data = entry.snapshot, let first = data.week(entry.date).first {
            let rows = data.week(entry.date)
            let week = Campus.week(first.start, since: data.firstMonday)
            let limit = family == .systemMedium ? 2 : 5
            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    Text(week > 0 ? "第 \(week) 周" : "一周课表").font(.headline)
                    Spacer()
                    Text(data.expired ? "需重新登录" : "\(rows.count) 项安排").font(.caption).foregroundStyle(.secondary)
                }
                HStack(alignment: .top, spacing: 3) {
                    ForEach(Campus.days(of: first.start), id: \.self) { day in
                        let list = rows.filter { $0.currentDate == day }
                        VStack(spacing: 3) {
                            Text(Campus.weekdayText(day)).font(.caption2.bold())
                                .foregroundStyle(day == Campus.day(entry.date) ? Color.inkBlue : Color.secondary)
                            ForEach(list.prefix(limit)) { row in
                                VStack(alignment: .leading, spacing: 1) {
                                    Text(Campus.clock(row.start)).font(.system(size: 9, weight: .medium, design: .rounded))
                                    Text(row.name).font(.system(size: 11, weight: .semibold)).lineLimit(limit > 2 ? 2 : 1)
                                }
                                .minimumScaleFactor(0.8).padding(3).frame(maxWidth: .infinity, alignment: .leading)
                                .background(Color(rgb: row.color).opacity(0.15), in: RoundedRectangle(cornerRadius: 5))
                                .opacity(row.end <= entry.date ? 0.5 : 1)
                            }
                            if list.count > limit {
                                Text("+\(list.count - limit)").font(.caption2).foregroundStyle(.secondary)
                            }
                            Spacer(minLength: 0)
                        }.frame(maxWidth: .infinity)
                    }
                }
            }
        } else {
            EmptyWidget(configured: entry.snapshot != nil)
        }
    }
}
