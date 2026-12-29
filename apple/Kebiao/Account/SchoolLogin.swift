import SwiftUI
import WebKit

struct SchoolLogin: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State private var browser = CampusBrowser()
    @State private var agreed = false
    @State private var task: Task<Void, Never>?
    @State private var importing = false
    @State private var problem = ""
    @State private var missingCalendar = false
    @State private var monday = Campus.monday(.now)

    var body: some View {
        VStack(spacing: 0) {
            if !agreed {
                ScrollView {
                    VStack(alignment: .leading, spacing: 18) {
                        IconTile(symbol: "building.columns.fill", color: .inkBlue, size: 56)
                        Text("在学校官网登录").font(.title.bold())
                        Text("请在统一身份认证页面完成登录和验证。进入教务系统后，应用会自动读取课表。")
                        NoteBox(
                            message: "仅在 authserver.nufe.edu.cn 和 jwxt.nufe.edu.cn 登录。查询移动教务时还会连接学校的 jwapp.nufe.edu.cn。",
                            symbol: "lock.shield")
                        NoteBox(message: "学校登录会话和课表加密保存在本机，用于刷新和学业查询。可随时在「我的」退出。", symbol: "internaldrive")
                        NavigationLink("使用说明与隐私") { PrivacyInfo() }
                        PrimaryAction(title: "同意并前往学校官网", symbol: "arrow.right") {
                            agreed = true
                            task = Task { await browser.start() }
                        }
                    }.padding(26).frame(maxWidth: 520, alignment: .leading)
                }
            } else {
                HStack {
                    Image(systemName: "lock.fill").foregroundStyle(.green)
                    Text(browser.host).font(.caption.monospaced()).lineLimit(1)
                    Spacer()
                    Button {
                        problem = ""
                        missingCalendar = false
                        browser.retry()
                    } label: {
                        Label("重新载入", systemImage: "arrow.clockwise")
                    }.labelStyle(.iconOnly).disabled(importing || !browser.configured)
                }.padding(.horizontal).padding(.vertical, 10)
                if importing || browser.loading { ProgressView().progressViewStyle(.linear) }
                BrowserContainer(web: browser.web).allowsHitTesting(!importing).privacySensitive()
                Divider()
                VStack(alignment: .leading, spacing: 8) {
                    if missingCalendar {
                        DatePicker(
                            "第 1 周周一", selection: Binding(get: { monday }, set: { monday = Campus.monday($0) }),
                            displayedComponents: .date)
                    }
                    HStack {
                        Text(problem.or(browser.message)).font(.callout)
                            .foregroundStyle(problem.isEmpty ? Color.secondary : .orange)
                        Spacer()
                        if importing {
                            Button("取消导入", role: .cancel) { task?.cancel() }
                        } else {
                            Button(missingCalendar ? "确认并导入" : "导入课表") { capture() }
                                .buttonStyle(.borderedProminent).disabled(browser.loading || !browser.configured)
                        }
                    }
                }.padding()
            }
        }
        .onChange(of: browser.ready) { _, ready in if ready { capture() } }
        .onDisappear { if agreed { task?.cancel(); browser.stop() } }
    }

    private func capture() {
        guard !importing else { return }
        guard let url = browser.web.url, School.isCoursePage(url) else { browser.goToCourse(); return }
        importing = true
        problem = ""
        task = Task {
            defer { importing = false }
            do {
                let (page, credentials) = try await browser.capture()
                try Task.checkCancellation()
                let client = SchoolClient(credentials)
                let imported = try await client.loadTerm(initialPage: page, monday: missingCalendar ? monday : nil)
                let session = await client.credentials
                try Task.checkCancellation()
                guard browser.web.url == url, browser.ready else { throw CampusError.invalid("登录页已改变，请确认后再次导入。") }
                try model.finishLogin(imported, connection: .school(session), schoolClient: client)
                dismiss()
            } catch is CancellationError { problem = "已取消本次导入。" } catch {
                guard !Task.isCancelled else { return }
                if case CampusError.missingCalendar = error { missingCalendar = true }
                problem = error.localizedDescription
            }
        }
    }
}

@MainActor @Observable
private final class CampusBrowser: NSObject, WKNavigationDelegate {
    let web: WKWebView
    var ready = false
    var loading = false
    var host = School.host
    var message = "请完成学校登录。"
    private var visited = false
    private(set) var configured = false

    override init() {
        let config = WKWebViewConfiguration()
        config.websiteDataStore = .nonPersistent()
        config.preferences.javaScriptCanOpenWindowsAutomatically = false
        configureLoginLayout(config)
        web = WKWebView(frame: .zero, configuration: config)
        super.init()
        web.navigationDelegate = self
    }

    func start() async {
        web.navigationDelegate = self
        loading = true
        do {
            let list = try await WKContentRuleListStore.default().compileContentRuleList(
                forIdentifier: "NUFESchoolOnly",
                encodedContentRuleList: School.assetRules)
            try Task.checkCancellation()
            guard let list else { throw CampusError.unavailable }
            web.configuration.userContentController.add(list)
            configured = true
            retry()
        } catch { loading = false; message = "登录页面保护规则未加载，请关闭后重试。" }
    }

    func retry() {
        guard configured else { return }
        visited = false
        ready = false
        web.load(URLRequest(url: School.sso))
    }

    func goToCourse() {
        guard configured else { return }
        visited = true
        web.load(URLRequest(url: School.timetable))
    }

    func stop() {
        web.stopLoading()
        web.navigationDelegate = nil
        web.configuration.websiteDataStore.removeData(
            ofTypes: WKWebsiteDataStore.allWebsiteDataTypes(),
            modifiedSince: .distantPast, completionHandler: {})
    }

    func webView(_ webView: WKWebView, decidePolicyFor navigationAction: WKNavigationAction) async
        -> WKNavigationActionPolicy
    {
        guard let url = navigationAction.request.url, School.allows(url) else {
            if navigationAction.targetFrame?.isMainFrame == true { loading = false; message = "已停止访问学校教务和认证之外的链接。" }
            return .cancel
        }
        if navigationAction.targetFrame == nil {
            if navigationAction.request.httpMethod == "GET" { webView.load(navigationAction.request) }
            return .cancel
        }
        return .allow
    }

    func webView(_ webView: WKWebView, didStartProvisionalNavigation navigation: WKNavigation!) {
        ready = false
        loading = true
    }

    func webView(_ webView: WKWebView, didCommit navigation: WKNavigation!) {
        if let url = web.url, School.allows(url) { host = url.host ?? School.host }
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        loading = false
        guard let url = web.url, School.allows(url) else { return }
        if School.isCoursePage(url) {
            message = "已进入个人课表，正在本机导入。"
            ready = true
        } else if !School.isLogin(url) && !visited && url.host == School.host {
            goToCourse()
        } else {
            message = "完成学校验证后可点按导入课表。"
        }
    }

    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        loading = false
        if (error as NSError).code != NSURLErrorCancelled { message = "学校页面加载失败，请检查校园网连接后重新载入。" }
    }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        self.webView(webView, didFailProvisionalNavigation: navigation, withError: error)
    }

    func capture() async throws -> (String?, SchoolCredentials) {
        guard let url = web.url, School.isCoursePage(url) else { throw CampusError.expired }
        let values = await web.configuration.websiteDataStore.httpCookieStore.allCookies()
        let cookies = values.map(SessionCookie.init).filter(\.school)
        guard !cookies.isEmpty, let current = web.url, School.isCoursePage(current) else { throw CampusError.expired }
        let ua = try? await web.evaluateJavaScript("navigator.userAgent") as? String
        let js = #"""
            (() => {
              if (location.origin !== 'https://jwxt.nufe.edu.cn' || !location.pathname.startsWith('/student/for-std/course-table')) return '';
              const documents = [document];
              for (const f of document.querySelectorAll('iframe')) {
                try { if (f.contentWindow.location.origin === location.origin) documents.push(f.contentDocument); } catch (_) {}
              }
              for (const doc of documents) {
                const s = doc?.documentElement?.outerHTML || '';
                if (s.length < 2097152 && /\bpersonId\s*=/.test(s) && /\bcurrentSemester\s*=/.test(s)) return s;
              }
              return '';
            })()
            """#
        let html = try? await web.evaluateJavaScript(js) as? String
        guard web.url == url, ready else { throw CampusError.invalid("页面已切换，请重新导入。") }
        return (html.flatMap { $0.isEmpty ? nil : $0 }, SchoolCredentials(cookies: cookies, userAgent: ua ?? ""))
    }
}

@MainActor private func configureLoginLayout(_ config: WKWebViewConfiguration) {
    // 学校移动登录模板有时会把短信验证区域裁为 0 高度。只修复展示样式，不读取表单。
    let fix = #"""
        if (location.origin === 'https://authserver.nufe.edu.cn') {
           const s = document.createElement('style');
           s.textContent = '.mobile-page-center-box,.mobile-page-content-box{height:auto!important;min-height:0!important;overflow:visible!important}';
           document.head.appendChild(s);
        }
        """#
    config.userContentController.addUserScript(
        WKUserScript(source: fix, injectionTime: .atDocumentEnd, forMainFrameOnly: true))
}

#if os(iOS)
private struct BrowserContainer: UIViewRepresentable {
    let web: WKWebView
    func makeUIView(context: Context) -> WKWebView { web }
    func updateUIView(_ uiView: WKWebView, context: Context) {}
}
#else
private struct BrowserContainer: NSViewRepresentable {
    let web: WKWebView
    func makeNSView(context: Context) -> WKWebView { web }
    func updateNSView(_ view: WKWebView, context: Context) {}
}
#endif
