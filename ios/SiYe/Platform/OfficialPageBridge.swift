// 用户发起的网页搜索、阅读与登录检查。WebKit 对象只在主线程使用。
import Foundation
import SwiftUI
import WebKit
import SiYeCore

/// 每次操作独占一个临时页面。取消、超时、进程退出均只恢复一次等待者。
@MainActor
private final class HiddenWebPage: NSObject, WKNavigationDelegate {
    let platform: Platform
    private var webView: WKWebView?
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
        view.navigationDelegate = self
        view.isHidden = true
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
            self?.close(.network)
        }
    }

    func close(_ reason: FailureKind = .cancelled) {
        timeout?.cancel()
        timeout = nil
        webView?.navigationDelegate = nil
        webView?.stopLoading()
        webView = nil
        let error = PlatformError(reason)
        navigation?.resume(throwing: error)
        navigation = nil
        evaluation?.resume(throwing: error)
        evaluation = nil
    }

    func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction) async -> WKNavigationActionPolicy {
        guard let frame = action.targetFrame else { return .cancel }
        if !frame.isMainFrame { return .allow }
        guard let url = action.request.url, URLSafety.contentURL(url.absoluteString, platform: platform) != nil else {
            close(.unsupported)
            return .cancel
        }
        return .allow
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        guard webView === self.webView, let pending = self.navigation else { return }
        timeout?.cancel()
        self.navigation = nil
        pending.resume()
    }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: any Error) {
        if webView === self.webView { close(.network) }
    }

    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: any Error) {
        if webView === self.webView { close(.network) }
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
        let webPage = makePage(for: platform)
        defer { release(webPage) }
        try await webPage.load(url)
        for attempt in 0..<7 {
            try await Task.sleep(for: .milliseconds(attempt == 0 ? 350 : 750))
            let raw = try await webPage.evaluate(script)
            if let envelope = WebScriptEnvelope.decode(scriptResult: raw), let finalURL = webPage.currentURL {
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
              let url = URLSafety.contentURL(item.url, platform: item.platform) else { throw PlatformError(.unsupported) }
        let page = makePage(for: item.platform)
        defer { release(page) }
        try await page.load(url)
        for attempt in 0..<5 {
            try await Task.sleep(for: .milliseconds(attempt == 0 ? 250 : 650))
            let raw = try await page.evaluate(WebCommentScript.visible)
            guard let envelope = WebScriptEnvelope.decode(scriptResult: raw), let current = page.currentURL else { continue }
            if let result = try OfficialPageResponse.comments(envelope, at: current, item: item) { return result }
        }
        throw PlatformError(.unsupported, "网页暂未显示评论，可在原文展开查看")
    }

    func probeSession(platform: Platform) async -> SessionProbeResult {
        guard let url = platform.homeURL else { return .unknown }
        let webPage = makePage(for: platform)
        defer { release(webPage) }
        do {
            try await webPage.load(url)
            // B站与知乎在页面内异步查询登录状态，第一次调用通常还没有结果。
            for attempt in 0..<8 {
                if attempt > 0 { try await Task.sleep(for: .milliseconds(450)) }
                let raw = try await webPage.evaluate(SessionProbeScripts.script(for: platform))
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
    @Binding var state: BrowserState

    struct BrowserState {
        var loading = true
        var host: String?
        var failure: String?
    }

    func makeUIView(context: Context) -> WKWebView {
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = .default()
        configuration.allowsInlineMediaPlayback = true
        configuration.mediaTypesRequiringUserActionForPlayback = .all
        configuration.defaultWebpagePreferences.preferredContentMode = forLogin ? .desktop : .recommended
        let isPlayer = url.host == "player.bilibili.com"
        #if DEBUG
        let isSample = isPlayer && ProcessInfo.processInfo.arguments.contains("-siye.uiTestReset")
        if isSample {
            configuration.websiteDataStore = .nonPersistent()
            SamplePlaybackProbe.install(in: configuration)
        }
        #endif
        let view = WKWebView(frame: .zero, configuration: configuration)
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
            if let html = try? UITestFixtures.playerHTML(coast: url.query?.contains("BV2222222222") == true) {
                view.loadHTMLString(html, baseURL: nil)
            }
            return view
        }
        #endif
        view.load(URLRequest(url: url, timeoutInterval: 30))
        return view
    }

    // 网站登录可能在多个官方子域之间跳转。SwiftUI 更新时不能把它重载回起点。
    func updateUIView(_ uiView: WKWebView, context: Context) {}

    static func dismantleUIView(_ uiView: WKWebView, coordinator: Coordinator) {
        uiView.navigationDelegate = nil
        uiView.pauseAllMediaPlayback(completionHandler: nil)
        uiView.stopLoading()
    }

    func makeCoordinator() -> Coordinator { Coordinator(platform: platform, state: $state) }

    @MainActor
    final class Coordinator: NSObject, WKNavigationDelegate {
        private let platform: Platform
        private let state: Binding<BrowserState>

        init(platform: Platform, state: Binding<BrowserState>) {
            self.platform = platform
            self.state = state
        }

        func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction) async -> WKNavigationActionPolicy {
            if action.targetFrame?.isMainFrame == false { return .allow }
            #if DEBUG
            if ProcessInfo.processInfo.arguments.contains("-siye.uiTestReset"),
               webView.accessibilityIdentifier == "inlinePlayer", action.request.url?.absoluteString == "about:blank" {
                return .allow
            }
            #endif
            guard let url = action.request.url,
                  URLSafety.contentURL(url.absoluteString, platform: platform) != nil else {
                if webView.url == nil { failed("该链接不属于平台官方网页") }
                return .cancel
            }
            if action.targetFrame == nil {
                if action.navigationType == .linkActivated { webView.load(action.request) }
                return .cancel
            }
            return .allow
        }

        func webView(_ webView: WKWebView, didStartProvisionalNavigation navigation: WKNavigation!) {
            state.wrappedValue.loading = true
        }

        func webView(_ webView: WKWebView, didCommit navigation: WKNavigation!) {
            state.wrappedValue.host = webView.url?.host
        }

        func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
            state.wrappedValue = BrowserState(loading: false, host: webView.url?.host)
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
            let failure = error as NSError
            if failure.domain == NSURLErrorDomain && failure.code == NSURLErrorCancelled { return }
            failed("请检查网络连接后重试")
        }

        private func failed(_ message: String) {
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
    var forLogin = false
    @State private var state = OfficialWebView.BrowserState()
    @State private var attempt = UUID()

    private var destination: URL? { URLSafety.contentURL(url?.absoluteString, platform: platform) }

    var body: some View {
        NavigationStack {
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
                        OfficialWebView(platform: platform, url: destination, forLogin: forLogin, state: $state)
                            .id(attempt)
                    }
                } else {
                    ContentUnavailableView("原文链接不可用", systemImage: "link.badge.plus")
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
                            Button("重新载入", systemImage: "arrow.clockwise", action: reload).labelStyle(.iconOnly)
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
    }

    private func reload() {
        state = OfficialWebView.BrowserState()
        attempt = UUID()
    }
}
