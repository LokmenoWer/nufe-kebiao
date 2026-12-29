import SwiftUI
import WidgetKit

private extension Entry {
    var examLink: URL? {
        guard let snapshot else { return WidgetPanel.exams.settingsLink }
        return WidgetExamPlan(snapshot, now: date).focus?.link ?? URL(string: "nufetimetable://exams")
    }
}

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
                .widgetURL(entry.examLink)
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
                WidgetExamAccessory(plan: plan)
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

}
