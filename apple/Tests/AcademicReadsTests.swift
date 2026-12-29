import Foundation
import Testing
@testable import KebiaoCore

@MainActor
private final class ReadFixture {
    let pool = AcademicReads()
    var continuations: [String: CheckedContinuation<JSON, Error>] = [:]
    var opened: [String] = []
    var cancelled: [String] = []
    var closed: [String] = []

    func start(_ name: String, _ request: AcademicRequest = .exams, refresh: Bool = false) -> Task<JSON, Error> {
        Task {
            try await pool.load(request, refresh: refresh) {
                self.opened.append(name)
                defer {
                    self.closed.append(name)
                    if Task.isCancelled { self.cancelled.append(name) }
                }
                return try await withCheckedThrowingContinuation { self.continuations[name] = $0 }
            }
        }
    }

    func waitFor(readers: Int, requests: Int, completed: Int = 0) async throws {
        for _ in 0..<2000 {
            if pool.readerCount == readers && opened.count == requests && closed.count >= completed { return }
            await Task.yield()
        }
        throw CampusError.invalid("等待读取状态超时")
    }

    func resolve(_ name: String, _ value: JSON) {
        continuations.removeValue(forKey: name)?.resume(returning: value)
    }

    func finish() {
        pool.cancel()
        for item in continuations.values { item.resume(throwing: CancellationError()) }
        continuations.removeAll()
    }
}

@MainActor @Test func leavingOneOfTwoPagesDoesNotCancelTheirSharedAcademicRead() async throws {
    let fixture = ReadFixture()
    defer { fixture.finish() }
    let first = fixture.start("automatic")
    try await fixture.waitFor(readers: 1, requests: 1)
    let next = fixture.start("page")
    try await fixture.waitFor(readers: 2, requests: 1)
    first.cancel()
    await #expect(throws: CancellationError.self) { try await first.value }
    #expect(fixture.pool.readerCount == 1)
    fixture.resolve("automatic", ["exams": []])
    let result = try await next.value
    #expect(result == ["exams": []])
    #expect(fixture.opened == ["automatic"] && fixture.cancelled.isEmpty)
    #expect(fixture.pool.readerCount == 0)
}

@MainActor @Test func explicitRemoteRefreshCannotUseRegularOrOtherTermRequests() async throws {
    let fixture = ReadFixture()
    defer { fixture.finish() }
    let original = fixture.start("prior", .grades(1))
    try await fixture.waitFor(readers: 1, requests: 1)
    let fresh = fixture.start("refresh", .grades(1), refresh: true)
    try await fixture.waitFor(readers: 2, requests: 2)
    let other = fixture.start("term", .grades(2))
    let latest = fixture.start("another", .grades(1))
    try await fixture.waitFor(readers: 4, requests: 3)
    fixture.resolve("refresh", "new")
    #expect(try await fresh.value == "new")
    #expect(try await latest.value == "new")
    fixture.resolve("prior", "old")
    fixture.resolve("term", "other")
    #expect(try await original.value == "old")
    #expect(try await other.value == "other")
    #expect(fixture.pool.readerCount == 0)
    #expect(AcademicRequest.grades(1).supportsRemoteRefresh)
    #expect(!AcademicRequest.classmates(1, 2).supportsRemoteRefresh && !AcademicRequest.plans.supportsRemoteRefresh)
}

@MainActor @Test func oldSessionCannotFinishTheNextReadAndOnlyLastCancellationStopsWork() async throws {
    let fixture = ReadFixture()
    defer { fixture.finish() }
    let notice = fixture.start("notice", .notices)
    let original = fixture.start("before")
    try await fixture.waitFor(readers: 2, requests: 2)
    fixture.pool.cancel(.notices)
    await #expect(throws: CancellationError.self) { try await notice.value }
    #expect(fixture.pool.readerCount == 1)
    fixture.pool.cancel()
    await #expect(throws: CancellationError.self) { try await original.value }
    let current = fixture.start("after")
    try await fixture.waitFor(readers: 1, requests: 3)
    fixture.resolve("notice", "old")
    fixture.resolve("before", "old")
    try await fixture.waitFor(readers: 1, requests: 3, completed: 2)
    #expect(Set(fixture.cancelled) == ["notice", "before"])
    fixture.resolve("after", "new")
    #expect(try await current.value == "new")
    let last = fixture.start("last")
    try await fixture.waitFor(readers: 1, requests: 4)
    last.cancel()
    await #expect(throws: CancellationError.self) { try await last.value }
    fixture.resolve("last", .null)
    try await fixture.waitFor(readers: 0, requests: 4, completed: 4)
    #expect(fixture.cancelled.contains("last"))
}

@MainActor @Test func serverFailureIsSharedOnceAndNextManualReadCanProceed() async throws {
    let fixture = ReadFixture()
    defer { fixture.finish() }
    let error = CampusError.schoolHTTP(500, feature: "个人课表")
    let first = fixture.start("one")
    try await fixture.waitFor(readers: 1, requests: 1)
    let second = fixture.start("two")
    try await fixture.waitFor(readers: 2, requests: 1)
    fixture.continuations.removeValue(forKey: "one")?.resume(throwing: error)
    await #expect(throws: error) { try await first.value }
    await #expect(throws: error) { try await second.value }
    let retry = fixture.start("retry")
    try await fixture.waitFor(readers: 1, requests: 2)
    fixture.resolve("retry", "ok")
    #expect(try await retry.value == "ok")
    #expect(fixture.opened == ["one", "retry"])
}
