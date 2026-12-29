import Foundation
import Testing
@testable import KebiaoCore

private func planned(_ id: String, hidden: Bool = false, managed: Bool = true) -> ReminderPlan {
    let day = Campus.adding(1, to: Campus.day(.now))
    return ReminderPlan(
        id: (managed ? ReminderPlan.prefix : "") + id, at: Campus.at(520, on: day), day: day,
        title: hidden ? "南财课表" : "测试课 \(id)", body: hidden ? "打开查看" : "教室 \(id)", target: "day")
}

@MainActor
private final class LocalQueueDouble {
    var granted = true
    var records: [String: ReminderPlan] = [:]
    var sends: [String] = []
    var removals: [String] = []
    var waits: [Int] = []
    var canceled = false
    var reject: ((ReminderPlan) throws -> Void)?
    var after: ((ReminderPlan) throws -> Void)?
    var ignoreRemoval = false

    func run(_ plans: [ReminderPlan]) async throws -> ReminderQueue.Receipt {
        try await ReminderQueue.reconcile(
            plans, needsPermission: !plans.isEmpty,
            check: { if self.canceled { throw CancellationError() } },
            allowed: { self.granted }, pending: { Array(self.records.values) },
            remove: { ids in
                self.removals.append(contentsOf: ids)
                if !self.ignoreRemoval { for id in ids { self.records[id] = nil } }
            },
            add: { item in
                self.sends.append(item.id)
                try self.reject?(item)
                self.records[item.id] = item
                try self.after?(item)
            },
            wait: { self.waits.append($0) })
    }
}

@MainActor @Test func partialQueueFailureOnlyResubmitsMissingNotifications() async throws {
    let device = LocalQueueDouble()
    let a = planned("a"), b = planned("b"), c = planned("c")
    device.reject = { [unowned device] item in
        if item.id == b.id && device.sends.count == 2 { throw ReminderQueue.Failure.temporary(4097) }
    }
    let result = try await device.run([a, b, c])
    #expect(result.count == 3 && result.message == nil)
    #expect(device.sends == [a.id, b.id, b.id, c.id])
    _ = try await device.run([a, b, c])
    #expect(device.sends.count == 4)
    #expect(!device.waits.isEmpty)
}

@MainActor @Test func notificationAcknowledgementCanArriveAfterSystemHasStoredTheRequest() async throws {
    let device = LocalQueueDouble()
    let a = planned("a"), b = planned("b")
    device.after = { item in
        if item.id == a.id { throw ReminderQueue.Failure.temporary(-1) }
    }
    let result = try await device.run([a, b])
    #expect(result.message == nil && result.count == 2)
    #expect(device.sends == [a.id, b.id])
}

@MainActor @Test func privacyRemovesOldBodiesEvenWhenEveryReplacementFails() async throws {
    let device = LocalQueueDouble()
    let old = planned("private"), hidden = planned("private", hidden: true), other = planned("another", managed: false)
    device.records = [old.id: old, other.id: other]
    device.reject = { _ in throw ReminderQueue.Failure.temporary(4099) }
    let result = try await device.run([hidden])
    #expect(device.removals == [old.id] && device.records.count == 1 && device.records[other.id] == other)
    #expect(result.count == 0 && result.missing == 1)
    #expect(result.message?.contains("4099") == true && result.message?.contains("private") == false)
    #expect(device.sends.count == 3)
}

@MainActor @Test func invalidNotificationDoesNotBlockOtherAlertsOrRetryItself() async throws {
    let device = LocalQueueDouble()
    let a = planned("a"), b = planned("b")
    device.reject = { item in if item.id == a.id { throw ReminderQueue.Failure.invalid(1400) } }
    let result = try await device.run([a, b])
    #expect(result.count == 1 && result.missing == 1)
    #expect(result.message?.contains("1400") == true)
    #expect(device.sends == [a.id, b.id])
}

@MainActor @Test func deniedAlertsRemoveManagedEventsAndReportFailedRemoval() async throws {
    let device = LocalQueueDouble()
    let old = planned("a")
    device.records[old.id] = old
    device.granted = false
    device.ignoreRemoval = true
    let failed = try await device.run([old])
    #expect(failed.obsolete == 1 && failed.message?.contains("旧提醒") == true)
    device.ignoreRemoval = false
    let denied = try await device.run([old])
    #expect(denied.failure == .denied && denied.message != nil)
    #expect(device.sends.isEmpty && device.records.isEmpty)
}

@MainActor @Test func canceledQueueRevisionCannotAddAnotherNotification() async throws {
    let device = LocalQueueDouble()
    let a = planned("a"), b = planned("b")
    device.after = { [unowned device] _ in device.canceled = true }
    await #expect(throws: CancellationError.self) { try await device.run([a, b]) }
    #expect(device.sends == [a.id])
}

@MainActor @Test func repeatedSingleFailureDoesNotStarveTheRemainingQueue() async throws {
    let device = LocalQueueDouble()
    let a = planned("a"), b = planned("b"), c = planned("c")
    device.reject = { item in if item.id == a.id { throw ReminderQueue.Failure.temporary(5) } }
    let receipt = try await device.run([a, b, c])
    #expect(receipt.count == 2 && receipt.missing == 1)
    #expect(device.sends == [a.id, a.id, a.id, b.id, c.id])
}
