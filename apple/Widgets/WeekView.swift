import AppIntents
import SwiftUI
import WidgetKit

struct SelectWidgetWeek: AppIntent {
    static let title: LocalizedStringResource = "切换小组件教学周"
    static var isDiscoverable: Bool { false }
    @Parameter(title: "周一") var date: String

    init() {}
    init(_ day: Date) { date = Campus.ymd(day) }

    func perform() async throws -> some IntentResult {
        if let monday = Campus.date(date), let snapshot = WidgetFile.read() {
            try WidgetFile.select(WeekPage(monday: monday, chosenOn: .now, firstMonday: snapshot.firstMonday))
            WidgetCenter.shared.reloadTimelines(ofKind: WeekWidget.kind)
        }
        return .result()
    }
}

struct WeekView: View {
    @Environment(\.widgetFamily) private var family
    let entry: Entry

    var body: some View {
        if let snapshot = entry.snapshot {
            let week = WidgetWeek(
                snapshot, now: entry.date, selection: entry.selection, scale: entry.display.scale,
                finished: entry.display.finished)
            let compact = family == .systemMedium
            WidgetTimetable(week: week, now: entry.date, compact: compact) { date, label in
                Button(intent: SelectWidgetWeek(date)) { label }
            }
            .widgetURL(URL(string: "nufetimetable://week?date=\(Campus.ymd(week.monday))"))
        } else {
            EmptyWidget().padding(16)
        }
    }
}
