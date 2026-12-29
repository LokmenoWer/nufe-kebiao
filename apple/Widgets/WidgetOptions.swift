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
        .upcoming: "自动预告", .today: "仅今天", .tomorrow: "从明天起",
    ]
}

extension FinishedLessons: AppEnum {
    static let typeDisplayRepresentation: TypeDisplayRepresentation = "已上完的课"
    static let caseDisplayRepresentations: [FinishedLessons: DisplayRepresentation] = [
        .gray: "变灰", .hidden: "隐藏", .original: "保留原色",
    ]
}

extension WidgetWeekStart: AppEnum {
    static let typeDisplayRepresentation: TypeDisplayRepresentation = "默认教学周"
    static let caseDisplayRepresentations: [WidgetWeekStart: DisplayRepresentation] = [
        .upcoming: "跟随下一项安排", .current: "本周", .following: "下周",
    ]
}

protocol TimetableIntent: WidgetConfigurationIntent {
    var display: WidgetDisplay { get }
    var independent: Bool { get }
}

struct WeekOptions: TimetableIntent {
    static let title: LocalizedStringResource = "一周课表"
    static let description = IntentDescription("默认使用 App 中保存的排版。可单独设置为本周或下周，两块不同默认周的组件能分别翻页。")
    @Parameter(title: "单独设置此组件", default: false) var independent: Bool
    @Parameter(title: "默认教学周", default: .upcoming) var week: WidgetWeekStart
    @Parameter(title: "排版", default: .periods) var scale: WidgetScale
    @Parameter(title: "显示完整七天", default: false) var weekends: Bool
    @Parameter(title: "已上完的课", default: .gray) var finished: FinishedLessons

    static var parameterSummary: some ParameterSummary {
        When(\.$independent, .equalTo, true) {
            Summary {
                \.$independent
                \.$week
                \.$scale
                \.$weekends
                \.$finished
            }
        } otherwise: {
            Summary { \.$independent }
        }
    }

    var display: WidgetDisplay { WidgetDisplay(scale: scale, finished: finished, week: week, weekends: weekends) }
}

struct DayOptions: TimetableIntent {
    static let title: LocalizedStringResource = "下一节课"
    static let description = IntentDescription("默认使用 App 中保存的排版。自动预告下一项安排，也可以固定看今天，或从明天开始预告。")
    @Parameter(title: "单独设置此组件", default: false) var independent: Bool
    @Parameter(title: "查看日期", default: .upcoming) var mode: WidgetDayMode
    @Parameter(title: "小号显示两节课", default: false) var list: Bool
    @Parameter(title: "已上完的课", default: .gray) var finished: FinishedLessons

    static var parameterSummary: some ParameterSummary {
        When(\.$independent, .equalTo, true) {
            Switch(.widgetFamily) {
                Case(.systemSmall) {
                    Summary {
                        \.$independent
                        \.$mode
                        \.$list
                        \.$finished
                    }
                }
                Case(.systemMedium) {
                    Summary {
                        \.$independent
                        \.$mode
                        \.$finished
                    }
                }
                Case(.systemLarge) {
                    Summary {
                        \.$independent
                        \.$mode
                        \.$finished
                    }
                }
                DefaultCase {
                    Summary {
                        \.$independent
                        \.$mode
                    }
                }
            }
        } otherwise: {
            Summary { \.$independent }
        }
    }
    var display: WidgetDisplay { WidgetDisplay(day: mode, list: list, finished: finished) }
}
