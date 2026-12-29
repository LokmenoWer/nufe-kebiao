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
    var duringWait: ((Int) -> Void)?
    var beforePermissionCheck: (() -> Void)?

    func run(_ plans: [ReminderPlan], recentlyGranted: Bool = false, continuing previous: ReminderQueue.FollowUp? = nil)
        async throws -> ReminderQueue.Receipt
    {
        try await ReminderQueue.reconcile(
            plans, needsPermission: !plans.isEmpty, recentlyGranted: recentlyGranted, continuing: previous,
            check: { if self.canceled { throw CancellationError() } },
            allowed: {
                self.beforePermissionCheck?()
                return self.granted
            }, pending: { Array(self.records.values) },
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
            wait: { delay in
                self.waits.append(delay)
                self.duringWait?(delay)
            })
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

@MainActor @Test func freshGrantRetriesTemporaryRejectionAfterRecheckingTheQueue() async throws {
    let device = LocalQueueDouble()
    let a = planned("a"), b = planned("b"), c = planned("c")
    device.reject = { [unowned device] item in
        if item.id == b.id && device.waits.count < 4 {
            throw ReminderQueue.Failure.temporary(2003)
        }
    }
    let result = try await device.run([a, b, c], recentlyGranted: true)
    #expect(result.count == 3 && result.failure == nil)
    #expect(device.sends.filter { $0 == a.id }.count == 1)
    #expect(device.sends.filter { $0 == b.id }.count == 5)
    #expect(device.sends.filter { $0 == c.id }.count == 1)
    #expect(device.waits.count == 4 && device.waits.reduce(0, +) < 6000)
}

@MainActor @Test func queueAcknowledgedDuringBackoffIsNotSubmittedAgain() async throws {
    let device = LocalQueueDouble()
    let original = planned("late")
    device.reject = { _ in throw ReminderQueue.Failure.temporary(2003) }
    device.duringWait = { [unowned device] _ in
        if device.waits.count == 3 { device.records[original.id] = original }
    }
    let result = try await device.run([original], recentlyGranted: true)
    #expect(result.message == nil && result.count == 1)
    #expect(device.sends.count == 3 && device.waits.count == 3)
}

@MainActor @Test func authorizationRevokedAfterGrantStopsAllFurtherWrites() async throws {
    let device = LocalQueueDouble()
    let a = planned("a"), b = planned("b")
    device.reject = { item in
        if item.id == b.id { throw ReminderQueue.Failure.temporary(2003) }
    }
    device.duringWait = { [unowned device] _ in device.granted = false }
    let result = try await device.run([a, b], recentlyGranted: true)
    #expect(result.failure == .denied && result.count == 0)
    #expect(device.sends == [a.id, b.id] && device.removals == [a.id])
    #expect(device.waits.count == 1)
}

@MainActor @Test func recentGrantCannotTurnAnInvalidAlarmIntoAPermanentRetry() async throws {
    let device = LocalQueueDouble()
    let a = planned("invalid"), b = planned("waiting")
    device.reject = { item in
        if item.id == a.id { throw ReminderQueue.Failure.invalid(1400) }
        throw ReminderQueue.Failure.temporary(2003)
    }
    let receipt = try await device.run([a, b], recentlyGranted: true)
    #expect(receipt.count == 0 && receipt.missing == 2)
    #expect(receipt.message?.contains("2003") == true)
    #expect(device.sends.filter { $0 == a.id }.count == 1)
    #expect(device.sends.filter { $0 == b.id }.count == 5)
    #expect(device.waits.count == 4)
}

@MainActor @Test func discardingAPlanInTheLongerWaitDoesNotLeakAnOldAlert() async throws {
    let device = LocalQueueDouble()
    let a = planned("old")
    device.reject = { _ in throw ReminderQueue.Failure.temporary(2003) }
    device.duringWait = { [unowned device] _ in
        if device.waits.count == 3 { device.canceled = true }
    }
    await #expect(throws: CancellationError.self) {
        try await device.run([a], recentlyGranted: true)
    }
    #expect(device.sends.count == 3 && device.records.isEmpty)
}

@MainActor @Test func latePermissionRevocationStillCleansUpAfterLastWrite() async throws {
    let device = LocalQueueDouble()
    let a = planned("a")
    device.reject = { [unowned device] _ in
        if device.sends.count < 3 { throw ReminderQueue.Failure.temporary(2003) }
    }
    device.beforePermissionCheck = { [unowned device] in
        if device.sends.count == 3 { device.granted = false }
    }
    let result = try await device.run([a])
    #expect(result.count == 0 && result.obsolete == 0 && result.failure == .denied)
    #expect(device.records.isEmpty && device.removals == [a.id])
}

@MainActor @Test func recoveryOnlyReportsTheReasonForOutstandingAlarms() async throws {
    let device = LocalQueueDouble()
    let invalid = planned("invalid"), recovered = planned("recovered")
    device.reject = { [unowned device] item in
        if item.id == invalid.id { throw ReminderQueue.Failure.invalid(1401) }
        if device.waits.isEmpty { throw ReminderQueue.Failure.temporary(2003) }
    }
    let receipt = try await device.run([invalid, recovered], recentlyGranted: true)
    #expect(receipt.count == 1 && receipt.missing == 1)
    #expect(receipt.failure == .invalid(1401))
    #expect(receipt.message?.contains("2003") == false)
}

@MainActor @Test func displayedQueueUsesOnlyConfirmedRowsWhenOldBodiesCannotBeRemoved() async throws {
    let device = LocalQueueDouble()
    let old = planned("old"), replacement = planned("old", hidden: true)
    let valid = planned("approved", hidden: true), unrelated = planned("other", managed: false)
    device.records = [old.id: old, valid.id: valid, unrelated.id: unrelated]
    device.ignoreRemoval = true
    device.reject = { _ in throw ReminderQueue.Failure.temporary(2003) }
    let result = try await device.run([replacement, valid])
    #expect(result.obsolete == 1 && result.missing == 1)
    #expect(result.scheduled == [valid])
    #expect(result.message?.contains("旧提醒") == true)
    #expect(result.scheduled.allSatisfy { $0.title == "南财课表" })
}

@MainActor @Test func displayedQueueIsChronologicalAndReflectsSystemTriggerPrecision() async throws {
    let device = LocalQueueDouble()
    let a = planned("a"), z = planned("z")
    let later = ReminderPlan(
        id: a.id, at: a.at.addingTimeInterval(10.45), day: a.day, title: a.title, body: a.body, target: a.target)
    let actual = ReminderPlan(
        id: a.id, at: a.at.addingTimeInterval(10), day: a.day, title: a.title, body: a.body, target: a.target)
    device.records = [a.id: actual]
    let result = try await device.run([later, z])
    #expect(result.scheduled == [z, actual])
    #expect(device.sends == [z.id])
    #expect(result.count == 2 && result.message == nil)
}

@MainActor @Test func delayedQueueRetryIsBoundedAndOffersManualRecovery() async throws {
    let device = LocalQueueDouble()
    let a = planned("a")
    device.reject = { _ in throw ReminderQueue.Failure.temporary(2003) }
    var result = try await device.run([a], recentlyGranted: true)
    for seconds in [5, 15, 40] {
        let next = try #require(result.followUp)
        #expect(next.seconds == seconds)
        #expect(result.message?.contains("自动核对") == true)
        result = try await device.run([a], continuing: next)
    }
    #expect(result.followUp == nil && result.count == 0 && result.missing == 1)
    #expect(result.message?.contains("自动") == false)
    #expect(result.message?.contains("重新排期") == true)
}

@MainActor @Test func delayedRecoverySkipsInvalidAndAlreadyAcceptedEntries() async throws {
    let device = LocalQueueDouble()
    let a = planned("a"), b = planned("b"), bad = planned("bad")
    device.reject = { item in
        if item.id == b.id { throw ReminderQueue.Failure.temporary(4097) }
        if item.id == bad.id { throw ReminderQueue.Failure.invalid(1400) }
    }
    let failed = try await device.run([a, b, bad])
    #expect(failed.failure == .temporary(4097))
    let next = try #require(failed.followUp)
    device.sends = []
    device.reject = nil
    let result = try await device.run([a, b, bad], continuing: next)
    #expect(device.sends == [b.id])
    #expect(result.count == 2 && result.missing == 1)
    #expect(result.failure == .invalid(1400) && result.followUp == nil)
    let corrected = try await device.run([a, b, bad])
    #expect(corrected.count == 3 && corrected.message == nil)
}

@MainActor @Test func delayedRecoveryRechecksAuthorizationBeforeAnyNewWrite() async throws {
    let device = LocalQueueDouble()
    let a = planned("a"), b = planned("b")
    device.reject = { if $0.id == b.id { throw ReminderQueue.Failure.temporary(4097) } }
    let first = try await device.run([a, b])
    let next = try #require(first.followUp)
    device.granted = false
    device.sends = []
    let denied = try await device.run([a, b], continuing: next)
    #expect(denied.failure == .denied && denied.followUp == nil)
    #expect(device.sends.isEmpty && device.records.isEmpty)
}

@MainActor @Test func expiredOrRemovedRemindersAreNotResurrectedByDelayedRetries() async throws {
    let device = LocalQueueDouble()
    let a = planned("a"), b = planned("b")
    device.reject = { _ in throw ReminderQueue.Failure.temporary(2003) }
    let failed = try await device.run([a, b])
    let next = try #require(failed.followUp)
    let expired = ReminderPlan(
        id: a.id, at: .distantPast, day: .distantPast,
        title: a.title, body: a.body, target: a.target)
    device.sends = []
    device.reject = nil
    let result = try await device.run([expired], continuing: next)
    #expect(device.sends.isEmpty && result.missing == 0)
    #expect(result.followUp == nil && result.message == nil)
}

@MainActor @Test func delayedCleanupEliminatesObsoletePrivateTextWithoutNewRequests() async throws {
    let device = LocalQueueDouble()
    let old = planned("old")
    device.records[old.id] = old
    device.ignoreRemoval = true
    let stale = try await device.run([])
    #expect(stale.obsolete == 1 && stale.message?.contains("自动重试清理") == true)
    let next = try #require(stale.followUp)
    device.ignoreRemoval = false
    let clean = try await device.run([], continuing: next)
    #expect(clean.obsolete == 0 && clean.followUp == nil && clean.message == nil)
    #expect(device.records.isEmpty && device.sends.isEmpty)
}

@MainActor @Test func canceledDelayedQueueCannotWriteIntoAnotherProfile() async throws {
    let device = LocalQueueDouble()
    let a = planned("a")
    device.reject = { _ in throw ReminderQueue.Failure.temporary(2003) }
    let first = try await device.run([a])
    let next = try #require(first.followUp)
    device.sends = []
    device.canceled = true
    await #expect(throws: CancellationError.self) { try await device.run([a], continuing: next) }
    #expect(device.sends.isEmpty && device.records.isEmpty)
}
