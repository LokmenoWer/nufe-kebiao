import Foundation

/// 自动更新和前台页面经常同时查询同一项。请求完成后不保留结果或参数。
/// 一位读者离开不取消其他页面的查询。最后一位离开才中断网络操作。
@MainActor
final class AcademicReads {
    private struct Key: Hashable, Sendable {
        let request: AcademicRequest
        let refresh: Bool
    }
    private struct Flight {
        let id: UUID
        let work: Task<Void, Never>
        var waiters: [UUID: CheckedContinuation<JSON, Error>]
    }
    private var active: [Key: Flight] = [:]
    var readerCount: Int { active.values.reduce(0) { $0 + $1.waiters.count } }

    func load(
        _ request: AcademicRequest, refresh: Bool,
        start: @escaping @MainActor @Sendable () async throws -> JSON
    ) async throws -> JSON {
        let fresh = Key(request: request, refresh: true)
        let key = refresh || active[fresh] != nil ? fresh : Key(request: request, refresh: false)
        let reader = UUID()
        let response: JSON = try await withTaskCancellationHandler {
            try Task.checkCancellation()
            return try await withCheckedThrowingContinuation { continuation in
                if active[key] != nil {
                    active[key]?.waiters[reader] = continuation
                    return
                }
                let id = UUID()
                let work = Task {
                    let result: Result<JSON, Error>
                    do {
                        try Task.checkCancellation()
                        result = .success(try await start())
                    } catch {
                        result = .failure(error)
                    }
                    guard active[key]?.id == id, let finished = active.removeValue(forKey: key) else { return }
                    for waiter in finished.waiters.values { waiter.resume(with: result) }
                }
                active[key] = Flight(id: id, work: work, waiters: [reader: continuation])
            }
        } onCancel: {
            Task { @MainActor in
                guard let waiter = self.active[key]?.waiters.removeValue(forKey: reader) else { return }
                if self.active[key]?.waiters.isEmpty == true {
                    self.active.removeValue(forKey: key)?.work.cancel()
                }
                waiter.resume(throwing: CancellationError())
            }
        }
        try Task.checkCancellation()
        return response
    }

    /// 切换登录会话，或写入通知已读回执后，旧查询不得覆盖新结果。
    func cancel(_ request: AcademicRequest? = nil) {
        for key in Array(active.keys) where request == nil || key.request == request {
            guard let flight = active.removeValue(forKey: key) else { continue }
            flight.work.cancel()
            for waiter in flight.waiters.values { waiter.resume(throwing: CancellationError()) }
        }
    }
}
