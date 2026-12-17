// 用户发起的网页搜索、阅读与登录检查。WebKit 对象只在主线程使用。
import Foundation
import SwiftUI
import UIKit
import WebKit
import SiYeCore

/// 把后台取数 WKWebView 挂进活跃窗口的不可见层，避免脱离窗口后 WebKit 冻结渲染。
@MainActor
private enum HiddenWebHost {
    static func attach(_ webView: WKWebView) -> UIView? {
        let windows = UIApplication.shared.connectedScenes
            .compactMap { $0 as? UIWindowScene }
            .flatMap(\.windows)
        guard let window = windows.first(where: \.isKeyWindow) ?? windows.first else {
            return nil
        }
        let container = UIView(frame: CGRect(x: 0, y: 0, width: 1200, height: 900))
        container.alpha = 0.01
        container.isUserInteractionEnabled = false
        container.isAccessibilityElement = false
        container.accessibilityElementsHidden = true
        webView.frame = container.bounds
        container.addSubview(webView)
        window.insertSubview(container, at: 0)
        return container
    }
}

/// 每次操作独占一个临时页面。取消、超时、进程退出均只恢复一次等待者。
@MainActor
private final class HiddenWebPage: NSObject, WKNavigationDelegate {
    let platform: Platform
    var searchKeyword: String?
    var alreadyRetried = false
    private(set) var retryURL: URL?
    private var hasCommitted = false
    private var blockedSearchJump = false
    private var webView: WKWebView?
    private var hostView: UIView?
    private var timeout: Task<Void, Never>?
    private var navigation: CheckedContinuation<Void, any Error>?
    private var evaluation: CheckedContinuation<String, any Error>?

    init(platform: Platform) {
        self.platform = platform
    }

    var currentURL: URL? { webView?.url }

    func load(_ url: URL) async throws {
        try Task.checkCancellation()
        guard URLSafety.contentURL(url.absoluteString, platform: platform) != nil else {
            throw PlatformError(.unsupported)
        }
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = .default()
        configuration.defaultWebpagePreferences.preferredContentMode = .desktop
        configuration.mediaTypesRequiringUserActionForPlayback = .all
        let view = WKWebView(frame: CGRect(x: 0, y: 0, width: 1200, height: 900), configuration: configuration)
        view.customUserAgent = BrowserIdentity.desktopSafariUserAgent
        view.navigationDelegate = self
        hostView = HiddenWebHost.attach(view)
        if hostView == nil {
            view.isHidden = true
        }
        webView = view

        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                navigation = continuation
                armTimeout(seconds: 20)
                if view.load(URLRequest(url: url)) == nil { close(.network) }
            }
        } onCancel: {
            Task { @MainActor [weak self] in self?.close() }
        }
        try Task.checkCancellation()
    }

    func evaluate(_ script: String) async throws -> String {
        try Task.checkCancellation()
        guard let view = webView else { throw PlatformError(.cancelled) }
        guard let url = view.url, URLSafety.contentURL(url.absoluteString, platform: platform) != nil else {
            throw PlatformError(.unsupported)
        }
        let output: String = try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                evaluation = continuation
                armTimeout(seconds: 5)
                view.evaluateJavaScript(script) { [weak self] result, error in
                    guard let self, let pending = self.evaluation else { return }
                    self.evaluation = nil
                    self.timeout?.cancel()
                    if error != nil {
                        pending.resume(throwing: PlatformError(.parse, "暂时无法读取官方页面"))
                    } else {
                        pending.resume(returning: result as? String ?? "null")
                    }
                }
            }
        } onCancel: {
            Task { @MainActor [weak self] in self?.close() }
        }
        try Task.checkCancellation()
        return output
    }

    private func armTimeout(seconds: Int) {
        timeout?.cancel()
        timeout = Task { @MainActor [weak self] in
            do { try await Task.sleep(for: .seconds(seconds)) } catch { return }
            #if DEBUG || SIYE_FEEDBACK
            if let self, self.searchKeyword != nil {
                let stage = self.navigation == nil ? "script" : "load"
                FeedbackLog.record("\(self.platform.rawValue) timeout stage=\(stage)")
            }
            #endif
            self?.close(.network)
        }
    }

    func close(_ reason: FailureKind = .cancelled) {
        timeout?.cancel()
        timeout = nil
        webView?.navigationDelegate = nil
        webView?.stopLoading()
        webView?.removeFromSuperview()
        webView = nil
        hostView?.removeFromSuperview()
        hostView = nil
        let error = PlatformError(reason)
        navigation?.resume(throwing: error)
        navigation = nil
        evaluation?.resume(throwing: error)
        evaluation = nil
    }

    func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction) async -> WKNavigationActionPolicy {
        guard webView === self.webView, let frame = action.targetFrame else { return .cancel }
        if !frame.isMainFrame { return .allow }
        if searchKeyword != nil, let kind = OfficialPageURLs.blockedSearchTarget(action.request.url, platform: platform) {
            if kind == "http", !hasCommitted {
                retryURL = OfficialPageURLs.xhsHTTPSRetry(
                    action.request.url, method: action.request.httpMethod, alreadyRetried: alreadyRetried
                )
                #if DEBUG || SIYE_FEEDBACK
                let route = retryURL.map { OfficialPageURLs.xhsPageKind($0) } ?? (alreadyRetried ? "limit" : "rejected")
                FeedbackLog.record("xhs blocked target=http phase=provisional httpsRetry=\(route)")
                #endif
                // 先结束旧页面的等待，避免它的取消回调关闭新页面。
                close(.unsupported)
                return .cancel
            }
            blockedSearchJump = true
            #if DEBUG || SIYE_FEEDBACK
            let phase = !hasCommitted ? "provisional" : (navigation == nil ? "loaded" : "committed")
            FeedbackLog.record("xhs blocked target=\(kind) phase=\(phase) match=\(hasMatchingSearchPage)")
            #endif
            // 原页面可能因新导航被打断，不再收到 didFinish。已提交的同词页可直接进入轮询。
            if hasMatchingSearchPage { finishLoading() }
            return .cancel
        }
        guard let url = action.request.url, URLSafety.contentURL(url.absoluteString, platform: platform) != nil else {
            #if DEBUG || SIYE_FEEDBACK
            FeedbackLog.record("\(platform.rawValue) blocked non-official navigation")
            #endif
            close(.unsupported)
            return .cancel
        }
        return .allow
    }

    private var hasMatchingSearchPage: Bool {
        guard hasCommitted, let searchKeyword, let currentURL else { return false }
        return OfficialPageURLs.matchesSearch(currentURL, platform: platform, keyword: searchKeyword)
    }

    func webView(_ webView: WKWebView, didCommit navigation: WKNavigation!) {
        guard webView === self.webView else { return }
        hasCommitted = true
    }

    private func finishLoading() {
        guard let pending = navigation else { return }
        timeout?.cancel()
        navigation = nil
        pending.resume()
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        if webView === self.webView { finishLoading() }
    }

    private func navigationFailed(_ view: WKWebView, error: NSError, provisional: Bool) {
        guard view === webView else { return }
        let cancelled = (error.domain == NSURLErrorDomain && error.code == NSURLErrorCancelled)
            || (error.domain == "WebKitErrorDomain" && error.code == 102)
        let keepPage = blockedSearchJump && cancelled && hasMatchingSearchPage
        #if DEBUG || SIYE_FEEDBACK
        if searchKeyword != nil {
            FeedbackLog.record("\(platform.rawValue) navigation failure provisional=\(provisional) cancelled=\(cancelled) retained=\(keepPage)")
        }
        #endif
        if keepPage {
            finishLoading()
        } else {
            close(blockedSearchJump && cancelled ? .unsupported : .network)
        }
    }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: any Error) {
        navigationFailed(webView, error: error as NSError, provisional: false)
    }

    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: any Error) {
        navigationFailed(webView, error: error as NSError, provisional: true)
    }

    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        if webView === self.webView { close(.network) }
    }
}

@MainActor
final class OfficialPageBridge: WebReadingBridge {
    private var pages: [ObjectIdentifier: HiddenWebPage] = [:]

    private func makePage(for platform: Platform) -> HiddenWebPage {
        let page = HiddenWebPage(platform: platform)
        pages[ObjectIdentifier(page)] = page
        return page
    }

    private func release(_ page: HiddenWebPage) {
        pages[ObjectIdentifier(page)] = nil
        page.close()
    }

    func cancelAll() {
        for page in pages.values { page.close() }
        pages.removeAll()
    }

    func search(platform: Platform, keyword: String, page: Int) async throws -> SearchPage {
        guard let url = OfficialPageURLs.searchURL(platform: platform, keyword: keyword) else {
            throw PlatformError(.unsupported)
        }
        let script = platform == .xhs ? XHSWebScripts.extractResults : DouyinWebScripts.extractResults
        var webPage = makePage(for: platform)
        #if DEBUG || SIYE_FEEDBACK
        FeedbackLog.record("\(platform.rawValue) loading search page")
        #endif
        webPage.searchKeyword = keyword
        defer { release(webPage) }
        do {
            try await webPage.load(url)
        } catch let error as PlatformError where error.kind == .unsupported {
            guard let retryURL = webPage.retryURL else { throw error }
            try Task.checkCancellation()
            guard pages[ObjectIdentifier(webPage)] != nil else { throw CancellationError() }
            release(webPage)
            webPage = makePage(for: platform)
            webPage.searchKeyword = keyword
            webPage.alreadyRetried = true
            try await webPage.load(retryURL)
        }
        #if DEBUG || SIYE_FEEDBACK
        if platform == .xhs, let current = webPage.currentURL {
            FeedbackLog.record("xhs loaded route=\(OfficialPageURLs.xhsPageKind(current)) retried=\(webPage.alreadyRetried)")
        }
        #endif
        for attempt in 0..<7 {
            try await Task.sleep(for: .milliseconds(attempt == 0 ? 350 : 750))
            let raw = try await webPage.evaluate(script)
            if let envelope = WebScriptEnvelope.decode(scriptResult: raw), let finalURL = webPage.currentURL {
                #if DEBUG || SIYE_FEEDBACK
                let matched = OfficialPageURLs.matchesSearch(finalURL, platform: platform, keyword: keyword)
                FeedbackLog.record("\(platform.rawValue) probe=\(attempt + 1) match=\(matched) cards=\(envelope.items.count) login=\(envelope.loginVisible) challenge=\(envelope.challenge) empty=\(envelope.empty)")
                #endif
                do {
                    if let result = try OfficialPageResponse.search(
                        envelope, at: finalURL, platform: platform, keyword: keyword, page: page
                    ) {
                        return result
                    }
                } catch let error as PlatformError where error.kind == .parse && attempt < 6 {
                    // 结果卡片可能还没完成渲染。
                }
            }
            if attempt == 1 {
                _ = try await webPage.evaluate("window.scrollTo(0, document.documentElement.scrollHeight); 'ok'")
            }
        }
        throw PlatformError(.parse, "\(platform.displayName)暂未返回可识别的搜索结果")
    }

    func readDetail(for item: SearchItem) async throws -> ReadingDetail {
        guard item.platform == .xhs || item.platform == .douyin,
              let url = URLSafety.contentURL(item.url, platform: item.platform) else {
            throw PlatformError(.unsupported)
        }
        let webPage = makePage(for: item.platform)
        defer { release(webPage) }
        try await webPage.load(url)
        let script = item.platform == .xhs ? XHSWebScripts.extractNoteDetail : DouyinWebScripts.extractVideoDetail
        for attempt in 0..<7 {
            try await Task.sleep(for: .milliseconds(attempt == 0 ? 350 : 750))
            let raw = try await webPage.evaluate(script)
            guard let envelope = WebScriptEnvelope.decode(scriptResult: raw), let finalURL = webPage.currentURL else { continue }
            if let detail = try OfficialPageResponse.detail(envelope, at: finalURL, item: item) { return detail }
        }
        throw PlatformError(.unsupported, "未能读取正文，可打开官方页面查看")
    }

    func readComments(for item: SearchItem) async throws -> CommentPage {
        guard item.platform == .xhs || item.platform == .douyin,
              let url = item.originalPage else { throw PlatformError(.unsupported) }
        let page = makePage(for: item.platform)
        defer { release(page) }
        try await page.load(url)
        var sawList = false
        for attempt in 0..<5 {
            try await Task.sleep(for: .milliseconds(attempt == 0 ? 250 : 650))
            let raw = try await page.evaluate(WebCommentScript.visible)
            guard let envelope = WebScriptEnvelope.decode(scriptResult: raw), let current = page.currentURL else { continue }
            if let result = try OfficialPageResponse.comments(envelope, at: current, item: item) {
                // 先渲染主评、下一帧才挂载子回复时，给当前页面一次补齐机会。
                if sawList || attempt == 4 || result.comments.contains(where: { !$0.replies.isEmpty }) {
                    return result
                }
                sawList = true
            }
        }
        throw PlatformError(.unsupported, "网页暂未显示评论，可在原文展开查看")
    }

    func probeSession(platform: Platform) async -> SessionProbeResult {
        guard let script = SessionProbeScripts.script(for: platform) else { return .unknown }
        let targetURL: URL? = platform == .xhs
            ? URL(string: "https://www.xiaohongshu.com/explore")
            : platform.homeURL
        guard let url = targetURL else { return .unknown }
        let webPage = makePage(for: platform)
        defer { release(webPage) }
        do {
            try await webPage.load(url)
            for attempt in 0..<6 {
                if attempt > 0 { try await Task.sleep(for: .milliseconds(450)) }
                let raw = try await webPage.evaluate(script)
                guard let json = WebScriptEnvelope.decode(scriptResult: raw)?.raw,
                      let auth = JSONValue.bool(json["auth"]) else { continue }
                return auth ? .authenticated(name: nil) : .anonymous
            }
        } catch {
            return .unknown
        }
        return .unknown
    }
}

/// 只在用户点开时展示的官方网页。登录和正文共享 WebKit 的本机网站数据。
struct OfficialWebView: UIViewRepresentable {
    let platform: Platform
    let url: URL
    let forLogin: Bool
    var desktopMode: Bool = false
    var xhsVideoID: String? = nil
    @Binding var state: BrowserState
    var onWebView: (@MainActor (WKWebView?) -> Void)? = nil
    var onCookiesChanged: (@MainActor () -> Void)? = nil

    struct BrowserState {
        var loading = true
        var host: String?
        var failure: String?
        var videoMissing = false
    }

    func makeUIView(context: Context) -> WKWebView {
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = .default()
        configuration.allowsInlineMediaPlayback = true
        configuration.mediaTypesRequiringUserActionForPlayback = .all
        let desktop = desktopMode && (forLogin || platform == .xhs)
        configuration.defaultWebpagePreferences.preferredContentMode = desktop ? .desktop
            : (forLogin || xhsVideoID != nil ? .mobile : .recommended)
        let isPlayer = url.host == "player.bilibili.com"
        #if DEBUG
        let isSample = (isPlayer || xhsVideoID != nil) && ProcessInfo.processInfo.arguments.contains("-siye.uiTestReset")
        if isSample {
            configuration.websiteDataStore = .nonPersistent()
            SamplePlaybackProbe.install(in: configuration)
        }
        #endif
        let view = WKWebView(frame: .zero, configuration: configuration)
        if forLogin || desktop || xhsVideoID != nil {
            view.customUserAgent = BrowserIdentity.webUserAgent(desktop: desktop)
        }
        if forLogin {
            view.uiDelegate = context.coordinator
            configuration.websiteDataStore.httpCookieStore.add(context.coordinator)
        }
        view.navigationDelegate = context.coordinator
        view.allowsBackForwardNavigationGestures = !isPlayer
        if isPlayer {
            view.scrollView.contentInsetAdjustmentBehavior = .never
            view.scrollView.isScrollEnabled = false
            view.isOpaque = false
            view.backgroundColor = .clear
            view.accessibilityIdentifier = "inlinePlayer"
        }
        #if DEBUG
        if isSample {
            view.accessibilityIdentifier = "inlinePlayer"
            if xhsVideoID != nil {
                if let html = try? UITestFixtures.xhsVideoHTML(url: url, desktop: desktop) {
                    view.loadHTMLString(html, baseURL: url)
                }
            } else if let html = try? UITestFixtures.playerHTML(coast: url.query?.contains("BV2222222222") == true) {
                view.loadHTMLString(html, baseURL: nil)
            }
            return view
        }
        #endif
        onWebView?(view)
        view.load(URLRequest(url: url, timeoutInterval: 30))
        return view
    }

    // 网站登录可能在多个官方子域之间跳转。SwiftUI 更新时不能把它重载回起点。
    func updateUIView(_ uiView: WKWebView, context: Context) {}

    static func dismantleUIView(_ uiView: WKWebView, coordinator: Coordinator) {
        coordinator.cancelVideoCheck()
        if coordinator.forLogin {
            uiView.configuration.websiteDataStore.httpCookieStore.remove(coordinator)
            coordinator.onWebView?(nil)
        }
        uiView.uiDelegate = nil
        uiView.navigationDelegate = nil
        uiView.pauseAllMediaPlayback(completionHandler: nil)
        uiView.stopLoading()
    }

    func makeCoordinator() -> Coordinator {
        Coordinator(
            platform: platform,
            forLogin: forLogin,
            xhsVideoID: xhsVideoID,
            state: $state,
            onWebView: onWebView,
            onCookiesChanged: onCookiesChanged
        )
    }

    @MainActor
    final class Coordinator: NSObject, WKNavigationDelegate, WKUIDelegate, WKHTTPCookieStoreObserver {
        private let platform: Platform
        let forLogin: Bool
        private let state: Binding<BrowserState>
        private var xhsVideoID: String?
        private var videoCheck: Task<Void, Never>?
        let onWebView: (@MainActor (WKWebView?) -> Void)?
        private let onCookiesChanged: (@MainActor () -> Void)?

        init(
            platform: Platform,
            forLogin: Bool,
            xhsVideoID: String? = nil,
            state: Binding<BrowserState>,
            onWebView: (@MainActor (WKWebView?) -> Void)?,
            onCookiesChanged: (@MainActor () -> Void)?
        ) {
            self.platform = platform
            self.forLogin = forLogin
            self.xhsVideoID = xhsVideoID
            self.state = state
            self.onWebView = onWebView
            self.onCookiesChanged = onCookiesChanged
        }

        private func isAllowed(_ url: URL) -> Bool {
            if forLogin {
                return BrowserIdentity.loginAllowedURL(url.absoluteString, platform: platform) != nil
            }
            return URLSafety.contentURL(url.absoluteString, platform: platform) != nil
        }

        nonisolated func cookiesDidChange(in cookieStore: WKHTTPCookieStore) {
            Task { @MainActor [weak self] in
                self?.onCookiesChanged?()
            }
        }

        func webView(
            _ webView: WKWebView,
            createWebViewWith configuration: WKWebViewConfiguration,
            for navigationAction: WKNavigationAction,
            windowFeatures: WKWindowFeatures
        ) -> WKWebView? {
            if forLogin, let url = navigationAction.request.url, isAllowed(url) {
                webView.load(navigationAction.request)
            }
            return nil
        }

        func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction) async -> WKNavigationActionPolicy {
            if action.targetFrame?.isMainFrame == false { return .allow }
            #if DEBUG
            if ProcessInfo.processInfo.arguments.contains("-siye.uiTestReset"),
               webView.accessibilityIdentifier == "inlinePlayer", action.request.url?.absoluteString == "about:blank" {
                return .allow
            }
            #endif
            guard let url = action.request.url, isAllowed(url) else {
                if webView.url == nil { failed("该链接不属于平台官方网页") }
                return .cancel
            }
            // 自动恢复仅针对进入作品时的加载，不干预用户在网页内继续浏览。
            if xhsVideoID != nil, action.navigationType == .linkActivated || action.navigationType == .backForward {
                cancelVideoCheck()
                xhsVideoID = nil
            }
            if action.targetFrame == nil {
                if forLogin || action.navigationType == .linkActivated {
                    webView.load(action.request)
                }
                return .cancel
            }
            return .allow
        }

        func webView(_ webView: WKWebView, decidePolicyFor response: WKNavigationResponse) async -> WKNavigationResponsePolicy {
            if xhsVideoID != nil, response.isForMainFrame,
               let http = response.response as? HTTPURLResponse, [404, 410].contains(http.statusCode),
               let url = http.url, !["login", "challenge", "rejected"].contains(OfficialPageURLs.xhsPageKind(url)) {
                #if DEBUG || SIYE_FEEDBACK
                FeedbackLog.record("xhs video http=\(http.statusCode)")
                #endif
                state.wrappedValue.videoMissing = true
                return .cancel
            }
            return .allow
        }

        func webView(_ webView: WKWebView, didStartProvisionalNavigation navigation: WKNavigation!) {
            cancelVideoCheck()
            state.wrappedValue.loading = true
        }

        func webView(_ webView: WKWebView, didCommit navigation: WKNavigation!) {
            state.wrappedValue.host = webView.url?.host
        }

        func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
            state.wrappedValue = BrowserState(loading: false, host: webView.url?.host)
            if forLogin { onCookiesChanged?() }
            if let xhsVideoID { checkVideo(webView, id: xhsVideoID) }
        }

        func cancelVideoCheck() {
            videoCheck?.cancel()
            videoCheck = nil
        }

        private func checkVideo(_ view: WKWebView, id: String) {
            cancelVideoCheck()
            videoCheck = Task { @MainActor [weak self, weak view] in
                let delays = [0, 350, 700, 1200, 1800, 2000]
                for (attempt, delay) in delays.enumerated() {
                    do { try await Task.sleep(for: .milliseconds(delay)) } catch { return }
                    guard let self, let view, let url = view.url, self.isAllowed(url) else { return }
                    let route = OfficialPageURLs.xhsPageKind(url)
                    guard route != "login", route != "challenge" else { return }
                    let raw: String? = await withCheckedContinuation { continuation in
                        view.evaluateJavaScript(XHSWebScripts.videoStatus) { result, _ in
                            continuation.resume(returning: result as? String)
                        }
                    }
                    guard !Task.isCancelled, view.url == url, let raw,
                          let data = WebScriptEnvelope.decode(scriptResult: raw)?.raw,
                          let status = data["status"] as? String else { continue }
                    // 站内路由可能先回首页再挂载作品。最后一次仍错页才切换入口。
                    if status == "waiting" || (status == "redirected" && attempt < delays.count - 1) { continue }
                    let matches = (data["id"] as? String) == id && url.lastPathComponent.lowercased() == id
                    #if DEBUG || SIYE_FEEDBACK
                    let category = ["player", "missing", "redirected", "platform"].contains(status) ? status : "unknown"
                    FeedbackLog.record("xhs video status=\(category) match=\(matches)")
                    #endif
                    if status == "missing" || status == "redirected" || (status == "player" && !matches) {
                        self.state.wrappedValue.videoMissing = true
                    } else if status == "player", matches {
                        self.xhsVideoID = nil
                        self.fitVideo(data, in: view)
                    }
                    return
                }
                #if DEBUG || SIYE_FEEDBACK
                if !Task.isCancelled { FeedbackLog.record("xhs video player not detected") }
                #endif
            }
        }

        // 只调整初始视野，保留官方播放控件、播放器和用户后续的手动缩放。
        private func fitVideo(_ data: [String: Any], in view: WKWebView) {
            let scroll = view.scrollView
            guard !scroll.isDragging, !scroll.isZooming, !scroll.isDecelerating,
                  scroll.zoomScale <= scroll.minimumZoomScale + 0.01,
                  let x = data["x"] as? Double, let y = data["y"] as? Double,
                  let width = data["width"] as? Double, let height = data["height"] as? Double,
                  (0...10000).contains(x), (0...10000).contains(y),
                  (100...5000).contains(width), (100...5000).contains(height) else { return }
            scroll.zoom(to: CGRect(x: x, y: y, width: width, height: height), animated: false)
        }

        func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: any Error) {
            handle(error)
        }

        func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: any Error) {
            handle(error)
        }

        func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
            failed("网页已停止运行，请重新载入")
        }

        private func handle(_ error: any Error) {
            guard !state.wrappedValue.videoMissing else { return }
            let failure = error as NSError
            if failure.domain == NSURLErrorDomain && failure.code == NSURLErrorCancelled { return }
            failed("请检查网络连接后重试")
        }

        private func failed(_ message: String) {
            cancelVideoCheck()
            state.wrappedValue = BrowserState(loading: false, failure: message)
        }
    }
}

struct OfficialPageSheet: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.theme) private var theme
    @Environment(\.openURL) private var openURL
    let platform: Platform
    let url: URL?
    let forLogin: Bool
    let onVerifyNative: (@MainActor (Platform) async -> SessionProbeResult)?
    let onLoginVerified: (@MainActor () -> Void)?

    @State private var state = OfficialWebView.BrowserState()
    @State private var attempt = UUID()
    @State private var desktopMode: Bool
    @State private var loginStatusBanner: String?
    @State private var loginConfirmed = false
    @State private var cookiePulse = 0
    @State private var loginWebView: WKWebView?

    init(
        platform: Platform,
        url: URL?,
        forLogin: Bool = false,
        onVerifyNative: (@MainActor (Platform) async -> SessionProbeResult)? = nil,
        onLoginVerified: (@MainActor () -> Void)? = nil
    ) {
        self.platform = platform
        self.url = url
        self.forLogin = forLogin
        self.onVerifyNative = onVerifyNative
        self.onLoginVerified = onLoginVerified
        _desktopMode = State(initialValue: forLogin ? BrowserIdentity.prefersDesktopForLogin(platform) : platform == .xhs)
    }

    private var destination: URL? {
        if forLogin {
            let candidate = platform.loginURL(desktop: desktopMode) ?? url
            return BrowserIdentity.loginAllowedURL(candidate?.absoluteString, platform: platform)
        }
        return URLSafety.contentURL(url?.absoluteString, platform: platform)
    }

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                if forLogin, let banner = loginStatusBanner ?? (desktopMode ? "当前为桌面版网页；可点右上角切回手机版" : "请在官方页面登录，完成后会自动识别") as String? {
                    HStack(spacing: 8) {
                        Image(systemName: loginConfirmed ? "checkmark.circle.fill" : "person.crop.circle")
                            .foregroundStyle(loginConfirmed ? theme.ok : theme.brand)
                        Text(banner)
                            .font(.footnote)
                            .foregroundStyle(theme.textPrimary)
                        Spacer(minLength: 0)
                    }
                    .padding(.horizontal, 14)
                    .padding(.vertical, 8)
                    .background(loginConfirmed ? theme.ok.opacity(0.14) : theme.surfaceSecondary)
                }

                Group {
                    if let destination {
                        if let failure = state.failure {
                            ContentUnavailableView {
                                Label("网页加载失败", systemImage: "wifi.exclamationmark")
                            } description: {
                                Text(failure)
                            } actions: {
                                Button("重新载入", action: reload).buttonStyle(.borderedProminent)
                            }
                        } else {
                            OfficialWebView(
                                platform: platform,
                                url: destination,
                                forLogin: forLogin,
                                desktopMode: desktopMode,
                                state: $state,
                                onWebView: { loginWebView = $0 },
                                onCookiesChanged: { cookiePulse &+= 1 }
                            )
                            .id("\(attempt.uuidString)-\(desktopMode)")
                        }
                    } else {
                        ContentUnavailableView("原文链接不可用", systemImage: "link.badge.plus")
                    }
                }
            }
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(forLogin ? "完成" : "关闭") { dismiss() }
                        .accessibilityIdentifier("closeOfficialPage")
                }
                ToolbarItem(placement: .principal) {
                    VStack(spacing: 1) {
                        HStack(spacing: 5) {
                            if state.loading && destination != nil { ProgressView().controlSize(.mini) }
                            Text(platform.displayName).font(.headline)
                        }
                        if let host = state.host ?? destination?.host {
                            Text(host).font(.caption2).foregroundStyle(.secondary).lineLimit(1)
                        }
                    }
                }
                if let destination {
                    ToolbarItem(placement: .topBarTrailing) {
                        if forLogin {
                            HStack(spacing: 4) {
                                Button(desktopMode ? "手机版" : "桌面版") {
                                    desktopMode.toggle()
                                    reload()
                                }
                                .font(.footnote.weight(.medium))
                                .accessibilityIdentifier("toggleLoginLayout")
                                Button("重新载入", systemImage: "arrow.clockwise", action: reload).labelStyle(.iconOnly)
                            }
                        } else {
                            Menu {
                                Button("重新载入", systemImage: "arrow.clockwise", action: reload)
                                Button("在外部打开", systemImage: "arrow.up.right.square") { openURL(destination) }
                            } label: {
                                Image(systemName: "ellipsis.circle")
                            }
                            .accessibilityLabel("网页选项")
                        }
                    }
                }
            }
        }
        .tint(theme.brand)
        .task(id: forLogin ? "\(attempt.uuidString)-\(desktopMode)" : "readonly") {
            guard forLogin else { return }
            await monitorLogin()
        }
        .onChange(of: cookiePulse) { _, _ in
            guard forLogin, !loginConfirmed else { return }
            Task { await checkLiveLoginOnce() }
        }
    }

    private func reload() {
        state = OfficialWebView.BrowserState()
        attempt = UUID()
    }

    @MainActor
    private func monitorLogin() async {
        while !Task.isCancelled && !loginConfirmed {
            await checkLiveLoginOnce()
            if loginConfirmed { break }
            try? await Task.sleep(for: .milliseconds(1500))
        }
    }

    @MainActor
    private func checkLiveLoginOnce() async {
        guard !loginConfirmed else { return }
        let scan = await SessionStore.shared.scan(platform: platform)
        guard scan.hasCredentials else { return }

        if !loginConfirmed {
            loginStatusBanner = "已检测到登录，正在确认…"
        }

        let probe: SessionProbeResult
        switch platform {
        case .bilibili, .zhihu:
            if let onVerifyNative {
                probe = await onVerifyNative(platform)
            } else {
                probe = .unknown
            }
        case .xhs, .douyin:
            probe = await probeVisibleLoginWebView()
        }

        guard !Task.isCancelled, !loginConfirmed else { return }
        switch probe {
        case .authenticated:
            SessionStore.shared.markVerified(for: platform, fingerprint: scan.fingerprint)
            loginConfirmed = true
            loginStatusBanner = "已登录"
            try? await Task.sleep(for: .milliseconds(550))
            guard !Task.isCancelled else { return }
            onLoginVerified?()
            dismiss()
        case .anonymous:
            loginStatusBanner = "请在官方页面完成登录"
        case .unknown:
            loginStatusBanner = "会话已保存，可点完成返回搜索"
        }
    }

    @MainActor
    private func probeVisibleLoginWebView() async -> SessionProbeResult {
        guard let webView = loginWebView,
              let script = SessionProbeScripts.script(for: platform),
              let current = webView.url,
              BrowserIdentity.loginAllowedURL(current.absoluteString, platform: platform) != nil else {
            return .unknown
        }
        let raw: String? = await withCheckedContinuation { continuation in
            webView.evaluateJavaScript(script) { result, _ in
                continuation.resume(returning: result as? String)
            }
        }
        guard let raw,
              let json = WebScriptEnvelope.decode(scriptResult: raw)?.raw,
              let auth = JSONValue.bool(json["auth"]) else {
            return .unknown
        }
        return auth ? .authenticated(name: nil) : .anonymous
    }
}
