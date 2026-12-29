#if !SWIFT_PACKAGE
import AppIntents
import Foundation

/// 更新只在主应用内完成。扩展不接触钥匙串、本机课表或 EventKit。
struct TaskWidgetActions: Sendable {
    let complete: @MainActor @Sendable (UUID) async -> Bool

    func finish(_ id: String) async throws {
        guard let key = UUID(uuidString: id), await complete(key) else {
            throw CocoaError(.fileWriteUnknown)
        }
    }
}

#if compiler(>=6.4)
@available(iOS 27, macOS 27, *)
struct CompleteWidgetTask: AppIntent {
    static let title: LocalizedStringResource = "完成桌面待办"
    static var isDiscoverable: Bool { false }
    static var allowedExecutionTargets: IntentExecutionTargets { [.main] }
    static var authenticationPolicy: IntentAuthenticationPolicy { .requiresLocalDeviceAuthentication }
    @Dependency private var actions: TaskWidgetActions
    @Parameter(title: "待办") var item: String

    init() {}
    init(_ id: UUID) { item = id.uuidString }

    func perform() async throws -> some IntentResult {
        try await actions.finish(item)
        return .result()
    }
}
#endif

struct CompleteTaskInApp: AppIntent {
    static let title: LocalizedStringResource = "在课表中完成待办"
    static var isDiscoverable: Bool { false }
    static var openAppWhenRun: Bool { true }
    static var authenticationPolicy: IntentAuthenticationPolicy { .requiresLocalDeviceAuthentication }
    @Dependency private var actions: TaskWidgetActions
    @Parameter(title: "待办") var item: String

    init() {}
    init(_ id: UUID) { item = id.uuidString }

    func perform() async throws -> some IntentResult {
        try await actions.finish(item)
        return .result()
    }
}
#endif
