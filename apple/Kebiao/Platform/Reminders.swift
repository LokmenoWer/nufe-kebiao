import Foundation
import UserNotifications

@MainActor
final class ReminderService: NSObject, UNUserNotificationCenterDelegate {
    private let center = UNUserNotificationCenter.current()
    private var generation = 0
    private var cleared = 0
    private var grantTime: ContinuousClock.Instant?
    private var permissionRequest: Task<Void, Error>?
    private var recentlyGranted: Bool {
        guard let grantTime else { return false }
        return grantTime.duration(to: .now) < .seconds(60)
    }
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
        if let permissionRequest { return try await permissionRequest.value }
        let request = Task {
            let granted = try await center.requestAuthorization(options: [.alert, .sound])
            guard granted else {
                grantTime = nil
                throw CampusError.invalid("通知权限未开启，请在系统设置中允许南财课表发送通知。")
            }
            // 仅在刚获准的一分钟内多核对两轮。排期始终还要检查实时系统权限。
            grantTime = .now
        }
        permissionRequest = request
        defer { permissionRequest = nil }
        try await request.value
    }

    func authorization() async -> UNAuthorizationStatus {
        var status = await center.notificationSettings().authorizationStatus
        if status == .notDetermined, recentlyGranted {
            for delay in [120, 330, 650] {
                do { try await Task.sleep(for: .milliseconds(delay)) } catch { return status }
                status = await center.notificationSettings().authorizationStatus
                if status != .notDetermined { break }
            }
        }
        if status == .denied { grantTime = nil }
        return status
    }

    func allowed() async -> Bool {
        let status = await authorization()
        return status == .authorized || status == .provisional
    }

    func schedule(_ reminders: [ReminderPlan], needsPermission: Bool, continuing followUp: ReminderQueue.FollowUp? = nil)
        async throws -> ReminderQueue.Receipt
    {
        generation += 1
        let revision = generation
        return try await ReminderQueue.reconcile(
            reminders, needsPermission: needsPermission, recentlyGranted: recentlyGranted, continuing: followUp,
            check: {
                try Task.checkCancellation()
                guard revision == self.generation else { throw CancellationError() }
            },
            allowed: { await self.allowed() },
            pending: { await self.pending() },
            remove: { self.center.removePendingNotificationRequests(withIdentifiers: $0) },
            add: { try await self.enqueue($0, revision: revision) })
    }

    private func enqueue(_ event: ReminderPlan, revision: Int) async throws {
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
        do {
            try await center.add(UNNotificationRequest(identifier: event.id, content: content, trigger: trigger))
            if cleared > revision {
                center.removePendingNotificationRequests(withIdentifiers: [event.id])
                throw CancellationError()
            }
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            try Task.checkCancellation()
            guard revision == generation else { throw CancellationError() }
            let failure = error as NSError
            // 只展示系统代码，避免错误正文带出课程或待办。
            if failure.domain == UNErrorDomain {
                if failure.code == UNError.Code.notificationsNotAllowed.rawValue, !(await allowed()) {
                    throw ReminderQueue.Failure.denied
                }
                if failure.code == UNError.Code.notificationInvalidNoDate.rawValue
                    || failure.code == UNError.Code.notificationInvalidNoContent.rawValue
                {
                    throw ReminderQueue.Failure.invalid(failure.code)
                }
            }
            throw ReminderQueue.Failure.temporary(failure.code)
        }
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

    func hideDelivered() { center.removeAllDeliveredNotifications() }

    func clear() {
        generation += 1
        cleared = generation
        grantTime = nil
        center.removeAllPendingNotificationRequests()
        center.removeAllDeliveredNotifications()
    }

    func announce(title: String, body: String, target: String, semester: Int? = nil, privateText: Bool) async throws {
        let revision = generation
        guard await allowed(), cleared <= revision, !Task.isCancelled else { return }
        let content = UNMutableNotificationContent()
        content.title = privateText ? "南财课表" : title
        content.body = privateText ? "有新的更新，请打开应用查看。" : body
        content.sound = .default
        content.userInfo = ["target": target]
        if let semester { content.userInfo["semester"] = semester }
        let identifier = "nufe.update.\(target)" + (semester.map { ".\($0)" } ?? "")
        try await center.add(UNNotificationRequest(identifier: identifier, content: content, trigger: nil))
        if cleared > revision { center.removeDeliveredNotifications(withIdentifiers: [identifier]) }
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
        let semester = values["semester"] as? Int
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
            let suffix = (task.map { "&task=\($0.uuidString)" } ?? "") + (semester.map { "&semester=\($0)" } ?? "")
            guard let url = URL(string: "nufetimetable://\(target)?date=\(date)\(suffix)") else { return }
            self.onOpen?(url)
        }
    }
}
