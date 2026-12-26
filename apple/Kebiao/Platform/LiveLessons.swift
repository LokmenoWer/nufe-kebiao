import Foundation
#if os(iOS)
import ActivityKit
#endif

enum LiveLessons {
    #if os(iOS)
    static func start(_ meeting: Meeting) async throws {
        guard ActivityAuthorizationInfo().areActivitiesEnabled else {
            throw CampusError.invalid("请在系统设置中开启实时活动。")
        }
        guard let start = meeting.start, let end = meeting.end, (start < end), end > Date(),
            start.timeIntervalSinceNow <= 3600
        else {
            throw CampusError.invalid("可在上课前一小时内或上课中开启实时活动。")
        }
        await clear()
        let item = WidgetItem(
            id: meeting.id, name: meeting.course.name, room: meeting.course.room,
            start: start, end: end, color: meeting.color, exam: false, units: meeting.course.units)
        let content = ActivityContent(state: LessonAttributes.ContentState(item: item), staleDate: item.end)
        _ = try Activity<LessonAttributes>.request(attributes: LessonAttributes(), content: content, pushType: nil)
    }

    static func isShowing(_ meeting: Meeting) -> Bool {
        Activity<LessonAttributes>.activities.contains { activity in
            let item = activity.content.state.item
            return item.end > .now && item.name == meeting.course.name && item.room == meeting.course.room
                && item.start == meeting.start && item.end == meeting.end
        }
    }
    #endif

    static func clear(unlessIn agenda: Agenda? = nil) async {
        #if os(iOS)
        for activity in Activity<LessonAttributes>.activities {
            let item = activity.content.state.item
            if let agenda, item.end > .now,
                agenda.on(item.start).contains(where: {
                    $0.course.name == item.name && $0.start == item.start && $0.end == item.end
                        && $0.course.room == item.room
                })
            {
                continue
            }
            await activity.end(nil, dismissalPolicy: .immediate)
        }
        #endif
    }
}
