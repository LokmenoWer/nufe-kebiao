#if canImport(WebKit)
import Foundation
import Testing
import WebKit
@testable import KebiaoCore

/// 使用系统内容阻止器真实编译一次，避免 WKWebView 登录因不支持的正则而被拦截。
@MainActor @Test func webKitCanInstallSchoolRules() async throws {
    let id = "NufeRules-" + UUID().uuidString
    let store = try #require(WKContentRuleListStore.default())
    let list = try await store.compileContentRuleList(forIdentifier: id, encodedContentRuleList: School.assetRules)
    #expect(list != nil)
    try await store.removeContentRuleList(forIdentifier: id)
}
#endif
