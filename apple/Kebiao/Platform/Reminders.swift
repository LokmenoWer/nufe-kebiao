import Foundation
import UserNotifications

@MainActor
final class ReminderService: NSObject, UNUserNotificationCenterDelegate {
    private let center = UNUserNotificationCenter.current()
    private var generation = 0
    private var cleared = 0
    var onOpen: ((URL) -> Void)?
    var onComplete: (@MainActor (UUID, Date) async -> Void)?
    nonisolated private static let category = "nufe.task"
    nonisolated private static let complete = "nufe.task.complete"

    override init() {
        super.init()
        center.delegate = self
        let action = UNNotificationAction(identifier: Self.complete, title: "标为完成", options: [.authenticationRequired])
        center.setNotificationCategories([
            UNNotificationCategory(identifier: Self.category, actions: [action], intentIdentifiers: [])
        ])
    }

    func request() async throws {
        let granted = try await center.requestAuthorization(options: [.alert, .sound])
        if !granted { throw CampusError.invalid("通知权限未开启，请在系统设置中允许南财课表发送通知。") }
    }

    func schedule(_ reminders: [ReminderPlan]) async throws -> Int {
        generation += 1
        let revision = generation
        let pending = await center.pendingNotificationRequests()
        guard revision == generation else { throw CancellationError() }
        try Task.checkCancellation()
        let current = Dictionary(
            pending.filter { $0.identifier.hasPrefix(ReminderPlan.prefix) }
                .map { ($0.identifier, $0.content) }, uniquingKeysWith: { first, _ in first })
        let active = Set(reminders.map(\.id))
        center.removePendingNotificationRequests(withIdentifiers: current.keys.filter { !active.contains($0) })
        if !reminders.isEmpty {
            let status = await center.notificationSettings().authorizationStatus
            guard status == .authorized || status == .provisional else {
                if status == .denied { throw CampusError.invalid("通知权限已关闭。") }
                return 0
            }
        }
        for event in reminders {
            try Task.checkCancellation()
            guard revision == generation else { throw CancellationError() }
            if let old = current[event.id], old.title == event.title, old.body == event.body,
                (old.userInfo["task"] as? String) == event.taskID?.uuidString
            {
                continue
            }
            let content = UNMutableNotificationContent()
            content.title = event.title
            content.body = event.body
            content.sound = .default
            content.userInfo = ["target": event.target, "date": Campus.ymd(event.day)]
            if let id = event.taskID {
                content.categoryIdentifier = Self.category
                content.userInfo["task"] = id.uuidString
                content.userInfo["due"] = event.at.timeIntervalSince1970
            }
            var date = Campus.calendar.dateComponents([.year, .month, .day, .hour, .minute, .second], from: event.at)
            date.timeZone = Campus.zone
            let trigger = UNCalendarNotificationTrigger(dateMatching: date, repeats: false)
            try await center.add(UNNotificationRequest(identifier: event.id, content: content, trigger: trigger))
            if cleared > revision {
                center.removePendingNotificationRequests(withIdentifiers: [event.id])
                throw CancellationError()
            }
        }
        return reminders.count
    }

    /// 从系统读取真实的通知队列，避免把准备排期但未获权限的条目显示为已安排。
    func pending() async -> [ReminderPlan] {
        let requests = await center.pendingNotificationRequests()
        return requests.compactMap { request -> ReminderPlan? in
            guard request.identifier.hasPrefix(ReminderPlan.prefix),
                let trigger = request.trigger as? UNCalendarNotificationTrigger, let at = trigger.nextTriggerDate()
            else { return nil }
            let content = request.content, info = content.userInfo
            let day = (info["date"] as? String).flatMap(Campus.date) ?? at
            return ReminderPlan(
                id: request.identifier, at: at, day: day, title: content.title, body: content.body,
                target: info["target"] as? String ?? "day",
                taskID: (info["task"] as? String).flatMap(UUID.init(uuidString:)))
        }.sorted { ($0.at, $0.id) < ($1.at, $1.id) }
    }

    func clear() {
        generation += 1
        cleared = generation
        center.removeAllPendingNotificationRequests()
        center.removeAllDeliveredNotifications()
    }

    func announce(title: String, body: String, target: String) async {
        let revision = generation
        let settings = await center.notificationSettings()
        guard cleared <= revision, !Task.isCancelled, settings.authorizationStatus == .authorized else { return }
        let content = UNMutableNotificationContent()
        content.title = title
        content.body = body
        content.sound = .default
        content.userInfo = ["target": target]
        try? await center.add(UNNotificationRequest(identifier: "nufe.update.\(target)", content: content, trigger: nil))
    }

    // 显式在主线程完成通知回调。异步代理的桥接层可能在后台线程调用系统的界面恢复逻辑。
    nonisolated func userNotificationCenter(
        _ center: UNUserNotificationCenter, willPresent notification: UNNotification,
        withCompletionHandler completionHandler: @escaping @Sendable (UNNotificationPresentationOptions) -> Void
    ) {
        Task { @MainActor in completionHandler([.banner, .sound, .list]) }
    }

    nonisolated func userNotificationCenter(
        _ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse,
        withCompletionHandler completionHandler: @escaping @Sendable () -> Void
    ) {
        let values = response.notification.request.content.userInfo
        let target = values["target"] as? String ?? "day"
        let date = values["date"] as? String ?? ""
        let task = (values["task"] as? String).flatMap(UUID.init(uuidString:))
        let time = values["due"] as? Double
        let action = response.actionIdentifier
        Task { @MainActor in
            defer { completionHandler() }
            if action == Self.complete, let task, let time {
                await self.onComplete?(task, Date(timeIntervalSince1970: time))
                return
            }
            guard action == UNNotificationDefaultActionIdentifier else { return }
            let suffix = task.map { "&task=\($0.uuidString)" } ?? ""
            guard let url = URL(string: "nufetimetable://\(target)?date=\(date)\(suffix)") else { return }
            self.onOpen?(url)
        }
    }
}
