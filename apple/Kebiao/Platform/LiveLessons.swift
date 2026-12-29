import Foundation
#if os(iOS)
import ActivityKit
#endif

@MainActor
enum LiveLessons {
    #if os(iOS)
    private static var expiry: Task<Void, Never>?
    private static var revision = UUID()

    static func start(_ meeting: Meeting) async throws {
        guard ActivityAuthorizationInfo().areActivitiesEnabled else {
            throw CampusError.invalid("请在系统设置中开启实时活动。")
        }
        guard meeting.canShowLive(at: .now), let item = meeting.liveItem else {
            throw CampusError.invalid("可在上课前一小时内或上课中开启实时活动。")
        }
        if isShowing(meeting) { return }
        let token = UUID()
        revision = token
        for active in Activity<LessonAttributes>.activities {
            await active.end(nil, dismissalPolicy: .immediate)
        }
        guard revision == token, !Task.isCancelled else { throw CancellationError() }
        let activity = try Activity<LessonAttributes>.request(
            attributes: LessonAttributes(), content: content(item), pushType: nil)
        watch(id: activity.id, until: item.end)
    }

    private static func content(_ item: WidgetItem) -> ActivityContent<LessonAttributes.ContentState> {
        ActivityContent(state: LessonAttributes.ContentState(item: item), staleDate: item.end)
    }

    static func isShowing(_ meeting: Meeting) -> Bool {
        Activity<LessonAttributes>.activities.contains { activity in
            let item = activity.content.state.item
            return item.end > .now && item.name == meeting.course.name && item.start == meeting.start
                && item.end == meeting.end
                && item.room == meeting.course.room
        }
    }

    /// 应用可执行时准点结束，被系统挂起时由 staleDate 先切换到已下课，唤醒后再移除。
    private static func watch(id: String, until end: Date) {
        expiry?.cancel()
        expiry = Task.detached(priority: .utility) {
            do {
                while end > .now {
                    try await Task.sleep(for: .seconds(min(3600, max(0.1, end.timeIntervalSinceNow))))
                }
                try Task.checkCancellation()
                if let activity = Activity<LessonAttributes>.activities.first(where: { $0.id == id }),
                    activity.content.state.item.end <= .now
                {
                    await activity.end(nil, dismissalPolicy: .immediate)
                }
            } catch {}
        }
    }
    #endif

    static func clear(unlessIn agenda: Agenda? = nil) async {
        #if os(iOS)
        let token = UUID()
        revision = token
        expiry?.cancel()
        expiry = nil
        var retained = false
        for activity in Activity<LessonAttributes>.activities {
            guard token == revision else { return }
            let item = activity.content.state.item
            if !retained, let agenda, let current = item.currentLesson(in: agenda, at: .now), let fresh = current.liveItem {
                if fresh != item { await activity.update(content(fresh)) }
                guard token == revision else { return }
                watch(id: activity.id, until: fresh.end)
                retained = true
            } else {
                await activity.end(nil, dismissalPolicy: .immediate)
            }
        }
        #endif
    }
}
