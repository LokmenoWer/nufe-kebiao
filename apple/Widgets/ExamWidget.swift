import SwiftUI
import WidgetKit

private struct ExamProvider: TimelineProvider {
    func placeholder(in context: Context) -> Entry { .sample(exams: true) }

    func getSnapshot(in context: Context, completion: @escaping (Entry) -> Void) {
        completion(context.isPreview ? .sample(exams: true) : Entry(date: .now, snapshot: WidgetFile.read()))
    }

    func getTimeline(in context: Context, completion: @escaping (Timeline<Entry>) -> Void) {
        completion(Entry.timeline(examsOnly: true))
    }
}

struct ExamWidget: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: "wiki.nufe.exams", provider: ExamProvider()) { entry in
            ExamView(entry: entry)
                .widgetURL(URL(string: "nufetimetable://exams"))
                .containerBackground(.background, for: .widget)
                .privacySensitive()
        }
        .configurationDisplayName("考试倒计时")
        .description("考前看时间和考场，开考后倒数至交卷。大号还能看后续考试和时间重叠。")
        #if os(iOS)
        .supportedFamilies([.systemSmall, .systemMedium, .systemLarge, .accessoryRectangular])
        #else
        .supportedFamilies([.systemSmall, .systemMedium, .systemLarge])
        #endif
    }
}

private struct ExamView: View {
    @Environment(\.widgetFamily) private var family
    let entry: Entry

    var body: some View {
        if let snapshot = entry.snapshot {
            let plan = WidgetExamPlan(snapshot, now: entry.date)
            #if os(iOS)
            if family == .accessoryRectangular {
                lockScreen(plan)
            } else {
                home(plan)
            }
            #else
            home(plan)
            #endif
        } else {
            EmptyWidget()
        }
    }

    private func home(_ plan: WidgetExamPlan) -> some View {
        WidgetExamBoard(plan: plan, size: family == .systemLarge ? .large : family == .systemMedium ? .medium : .small)
    }

    #if os(iOS)
    // 锁屏不显示座位号，即便用户已允许主屏幕显示。
    private func lockScreen(_ plan: WidgetExamPlan) -> some View {
        VStack(alignment: .leading, spacing: 1) {
            if let exam = plan.focus {
                Text(exam.name).font(.headline)
                Text([Campus.numeric(exam.start), exam.examTime, exam.roomCode].joinedNonempty(" ")).font(.caption)
                HStack(spacing: 4) {
                    Text(plan.notice ?? plan.label)
                    if plan.notice == nil, let interval = plan.interval {
                        Text(timerInterval: interval, countsDown: true).monospacedDigit()
                    }
                }.font(.caption.bold())
            } else {
                Text("考试安排").font(.headline)
                Text(plan.notice ?? plan.label).font(.caption)
            }
        }
        .lineLimit(1).minimumScaleFactor(0.76)
        .frame(maxWidth: .infinity, alignment: .leading)
    }
    #endif
}
