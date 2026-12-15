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

/// 账号页用的「可见」官方页面（用户在里面登录 / 处理验证码）。
struct OfficialWebView: UIViewRepresentable {
    let url: URL
    @Binding var isLoading: Bool
    /// 页面每次导航结束都会回调，用于刷新登录状态。
    var onFinish: (() -> Void)? = nil

    func makeUIView(context: Context) -> WKWebView {
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = .default()
        configuration.defaultWebpagePreferences.preferredContentMode = .desktop
        let view = WKWebView(frame: .zero, configuration: configuration)
        view.navigationDelegate = context.coordinator
        view.allowsBackForwardNavigationGestures = true
        view.load(URLRequest(url: url))
        return view
    }

    func updateUIView(_ uiView: WKWebView, context: Context) {
        // 只有切换到别的平台时才重新加载，否则每次状态刷新都会把页面重置。
        let current = uiView.url?.host()
        let target = url.host()
        if current != target {
            uiView.load(URLRequest(url: url))
        }
    }

    func makeCoordinator() -> Coordinator {
        Coordinator(isLoading: $isLoading, onFinish: onFinish)
    }

    final class Coordinator: NSObject, WKNavigationDelegate {
        private let isLoading: Binding<Bool>
        private let onFinish: (() -> Void)?

        init(isLoading: Binding<Bool>, onFinish: (() -> Void)?) {
            self.isLoading = isLoading
            self.onFinish = onFinish
        }

        func webView(_ webView: WKWebView, didStartProvisionalNavigation navigation: WKNavigation!) {
            isLoading.wrappedValue = true
        }

        func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
            isLoading.wrappedValue = false
            onFinish?()
        }

        func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: any Error) {
            isLoading.wrappedValue = false
        }

        func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: any Error) {
            isLoading.wrappedValue = false
        }
    }
}

