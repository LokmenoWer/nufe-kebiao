import Foundation
import UserNotifications

@MainActor
final class ReminderService: NSObject, UNUserNotificationCenterDelegate {
    private let center = UNUserNotificationCenter.current()
    private var generation = 0
    private var cleared = 0
    var onOpen: ((URL) -> Void)?

    override init() {
        super.init()
        center.delegate = self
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
            guard status == .authorized || status == .provisional else { return 0 }
        }
        for event in reminders {
            try Task.checkCancellation()
            guard revision == generation else { throw CancellationError() }
            if let old = current[event.id], old.title == event.title, old.body == event.body { continue }
            let content = UNMutableNotificationContent()
            content.title = event.title
            content.body = event.body
            content.sound = .default
            content.userInfo = ["target": event.target, "date": Campus.ymd(event.day)]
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

    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification)
        async -> UNNotificationPresentationOptions
    { [.banner, .sound, .list] }

    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse)
        async
    {
        let values = response.notification.request.content.userInfo
        let target = values["target"] as? String ?? "day"
        let date = values["date"] as? String ?? ""
        guard let url = URL(string: "nufetimetable://\(target)?date=\(date)") else { return }
        await MainActor.run { self.onOpen?(url) }
    }
}
