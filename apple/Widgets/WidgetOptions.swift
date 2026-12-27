import AppIntents
import WidgetKit

extension WidgetScale: AppEnum {
    static let typeDisplayRepresentation: TypeDisplayRepresentation = "周课表布局"
    static let caseDisplayRepresentations: [WidgetScale: DisplayRepresentation] = [
        .periods: "按节次", .duration: "按时长铺满",
    ]
}

extension WidgetDayMode: AppEnum {
    static let typeDisplayRepresentation: TypeDisplayRepresentation = "查看日期"
    static let caseDisplayRepresentations: [WidgetDayMode: DisplayRepresentation] = [
        .upcoming: "今天", .tomorrow: "明天",
    ]
}

struct WidgetDisplay: Sendable {
    var scale: WidgetScale = .periods
    var day: WidgetDayMode = .upcoming
    var list = false
}

protocol TimetableIntent: WidgetConfigurationIntent {
    var display: WidgetDisplay { get }
}

struct WeekOptions: TimetableIntent {
    static let title: LocalizedStringResource = "一周课表"
    static let description = IntentDescription("按节次对齐，或按真实上课时长铺满。全天无课的星期保留为空列。")
    @Parameter(title: "排版", default: .periods) var scale: WidgetScale
    var display: WidgetDisplay { WidgetDisplay(scale: scale) }
}

struct DayOptions: TimetableIntent {
    static let title: LocalizedStringResource = "下一节课"
    static let description = IntentDescription("选择今天或明天。当天没有后续课程时，预告下一个有安排的日期。")
    @Parameter(title: "查看日期", default: .upcoming) var mode: WidgetDayMode
    @Parameter(title: "小号显示两节课", default: false) var list: Bool
    static var parameterSummary: some ParameterSummary {
        Switch(.widgetFamily) {
            Case(.systemSmall) {
                Summary {
                    \.$mode
                    \.$list
                }
            }
            DefaultCase { Summary { \.$mode } }
        }
    }
    var display: WidgetDisplay { WidgetDisplay(day: mode, list: list) }
}
