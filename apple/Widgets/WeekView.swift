import AppIntents
import SwiftUI
import WidgetKit

struct SelectWidgetWeek: AppIntent {
    static let title: LocalizedStringResource = "切换小组件教学周"
    static var isDiscoverable: Bool { false }
    @Parameter(title: "周一") var date: String

    @Parameter(title: "默认教学周", default: .upcoming) var week: WidgetWeekStart
    @Parameter(title: "学期") var semester: Int?
    init() {}
    init(_ day: Date, week: WidgetWeekStart, semester: Int?) {
        date = Campus.ymd(day)
        self.week = week
        self.semester = semester
    }

    func perform() async throws -> some IntentResult {
        if let monday = Campus.date(date), Campus.monday(monday) == monday, let snapshot = WidgetFile.read(),
            semester == nil || semester == snapshot.semesterID
        {
            try WidgetFile.select(
                WeekPage(
                    monday: monday, chosenOn: .now, firstMonday: snapshot.firstMonday,
                    semesterID: snapshot.semesterID), for: week)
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
                finished: entry.display.finished, weekStart: entry.display.week, weekends: entry.display.weekends)
            let compact = family == .systemMedium
            WidgetTimetable(week: week, now: entry.date, compact: compact) { date, label in
                Button(intent: SelectWidgetWeek(date, week: entry.display.week, semester: snapshot.semesterID)) { label }
            }
            .widgetURL(URL(string: "nufetimetable://week?date=\(Campus.ymd(week.monday))"))
        } else {
            EmptyWidget().padding(16).widgetURL(WidgetPanel.week.settingsLink)
        }
    }
}
