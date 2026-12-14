// 四野 iOS —— 官方页面桥。
//
// 小红书与抖音的搜索和正文都靠 WKWebView 加载**官方页面**、注入脚本读取
// 页面已经渲染好的内容。这样做的好处（与 Android 版 OpenScope 一致）：
// - 不需要重算平台签名（x-s / a_bogus 随时改版）；
// - 风控与验证码可以停下来让用户在官方页面自己处理；
// - 登录态就存在系统的 Cookie 存储里，不额外保存密码或 token。
//
// 代价与纪律：
// - 一次只持有一个隐藏的 WebView，用完立即销毁（否则内存与进程会被拖垮）；
// - 注入脚本只返回 JSON，不读表单、不读 localStorage、不读 cookie；
// - 页面必须停在目标路由，否则结果可能来自推荐流。

import Foundation
import SwiftUI
import WebKit
import SiYeCore

/// 隐藏页面执行器：用无窗口的 WKWebView 打开官方页面并执行脚本。
///
/// 必须是 `@MainActor`：WKWebView 只能在主线程创建与操作。所有耗时等待
/// 用 `withCheckedContinuation` + 轮询，不阻塞主线程。
@MainActor
final class HiddenWebPage: NSObject {
    private var webView: WKWebView?
    private var loaded = false
    private var failure: PlatformError?
    private var navigationFinished: CheckedContinuation<Void, Error>?

    /// 打开 URL 并等待 DOM ready（`didFinish`）。
    func load(_ url: URL) async throws {
        close()
        failure = nil
        loaded = false

        let configuration = WKWebViewConfiguration()
        // 使用默认持久化数据存储：与用户登录用同一个 Cookie 池。
        configuration.websiteDataStore = .default()
        configuration.defaultWebpagePreferences.allowsContentJavaScript = true
        // 不自动播放媒体：搜索页没有音频需求，自动播放会打断用户。
        configuration.mediaTypesRequiringUserActionForPlayback = .all

        let view = WKWebView(frame: CGRect(x: 0, y: 0, width: 1200, height: 900), configuration: configuration)
        view.navigationDelegate = self
        view.customUserAgent = Self.desktopUserAgent
        view.isHidden = true
        webView = view

        try await withCheckedThrowingContinuation { continuation in
            navigationFinished = continuation
            view.load(URLRequest(url: url))
            // 平台页面偶尔永远不触发 didFinish（广告资源卡住），所以加硬超时。
            Task { @MainActor [weak self] in
                try? await Task.sleep(nanoseconds: 20_000_000_000)
                guard let self, let pending = self.navigationFinished else { return }
                self.navigationFinished = nil
                pending.resume(throwing: PlatformError(.network, "官方页面加载超时，请检查网络后重试"))
            }
        }
    }

    /// 执行一段自包含 JS 表达式，返回原始字符串（WKWebView 会给字符串加引号）。
    func evaluate(_ script: String) async throws -> String {
        guard let webView else {
            throw PlatformError(.cancelled, "页面已关闭")
        }
        return try await withCheckedThrowingContinuation { continuation in
            webView.evaluateJavaScript(script) { result, error in
                if let error {
                    continuation.resume(throwing: PlatformError(.parse, "页面脚本执行失败：\(error.localizedDescription)"))
                } else if let text = result as? String {
                    continuation.resume(returning: text)
                } else if result == nil || result is NSNull {
                    continuation.resume(returning: "null")
                } else {
                    continuation.resume(returning: String(describing: result))
                }
            }
        }
    }

    /// 当前 URL（判断是否被重定向到登录/验证页）。
    var currentURL: URL? { webView?.url }

    /// 滚动到页面底部以触发懒加载。
    func scrollToBottom() async {
        _ = try? await evaluate("window.scrollTo(0, document.documentElement.scrollHeight); 'ok'")
    }

    func close() {
        if let pending = navigationFinished {
            navigationFinished = nil
            pending.resume(throwing: PlatformError(.cancelled))
        }
        webView?.stopLoading()
        webView?.navigationDelegate = nil
        webView?.removeFromSuperview()
        webView = nil
        loaded = false
    }

    /// 桌面 UA：小红书/抖音的网页版在桌面 UA 下结构最稳定，移动 UA 会拿到
    /// 简化布局且更容易触发「请下载 App」。
    static let desktopUserAgent =
        "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/131.0.0.0 Safari/537.36"

    static func isFailure(_ error: Error) -> PlatformError {
        error as? PlatformError ?? PlatformError(.network)
    }
}

extension HiddenWebPage: WKNavigationDelegate {
    nonisolated func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        Task { @MainActor in
            self.loaded = true
            if let pending = self.navigationFinished {
                self.navigationFinished = nil
                pending.resume()
            }
        }
    }

    nonisolated func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: any Error) {
        Task { @MainActor in
            self.failure = PlatformError(.network, "官方页面加载失败，请检查网络后重试")
            if let pending = self.navigationFinished {
                self.navigationFinished = nil
                pending.resume(throwing: PlatformError(.network, "官方页面加载失败，请检查网络后重试"))
            }
        }
    }

    nonisolated func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: any Error) {
        Task { @MainActor in
            if let pending = self.navigationFinished {
                self.navigationFinished = nil
                pending.resume(throwing: PlatformError(.network, "官方页面无法访问，请检查网络后重试"))
            }
        }
    }

    nonisolated func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        Task { @MainActor in
            if let pending = self.navigationFinished {
                self.navigationFinished = nil
                pending.resume(throwing: PlatformError(.network, "页面进程已结束，请重试"))
            }
        }
    }
}

/// 用隐藏官方页面实现的 `WebReadingBridge`。
///
/// 每次操作新建一个页面、结束即销毁：这样不会在后台常驻两个平台的网页进程，
/// 也避免上一次搜索的页面状态污染下一次（例如仍停在旧关键词的搜索结果上）。
@MainActor
final class OfficialPageBridge: WebReadingBridge {
    nonisolated init() {}

    // MARK: 搜索

    nonisolated func search(platform: Platform, keyword: String, page: Int) async throws -> SearchPage {
        // WKWebView 只能在主 actor 上操作，但调用方（搜索协调器）在后台任务里。
        // 直接 await 一个 @MainActor 方法即可跨过去，不要用 `MainActor.run`
        // —— 它只收同步闭包。
        try await self.performSearch(platform: platform, keyword: keyword, page: page)
    }

    @MainActor
    private func performSearch(platform: Platform, keyword: String, page: Int) async throws -> SearchPage {
        let trimmed = keyword.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { throw PlatformError(.parse, "搜索词不能为空") }
        guard let url = Self.searchURL(platform: platform, keyword: trimmed) else {
            throw PlatformError(.parse, "无法构造搜索地址")
        }
        let webPage = HiddenWebPage()
        defer { webPage.close() }

        try await webPage.load(url)
        // 搜索结果有懒加载：滚到底再读，否则首屏可能只有 2–3 张卡片。
        try await Task.sleep(nanoseconds: 700_000_000)
        await webPage.scrollToBottom()
        try await Task.sleep(nanoseconds: 900_000_000)

        let script = Self.searchScript(platform)
        var lastError: PlatformError?
        // 页面渲染是渐进式的：最多轮询 6 次（约 6 秒），拿到非空结果就返回。
        for attempt in 0..<6 {
            let raw = try await webPage.evaluate(script)
            guard let envelope = WebScriptEnvelope.decode(scriptResult: raw) else {
                lastError = PlatformError(.parse, "\(platform.displayName)页面结构无法识别")
                try await Task.sleep(nanoseconds: 800_000_000)
                continue
            }
            if envelope.challenge {
                throw PlatformError(.challenge, "\(platform.displayName)要求完成安全验证，请在账号页打开官方页面处理")
            }
            if let finalURL = webPage.currentURL, Self.isLoginRedirect(finalURL, platform: platform) {
                throw PlatformError(.loginRequired, "请先在账号页登录\(platform.displayName)")
            }
            let parsed = try Self.parse(envelope, platform: platform, page: page)
            if !parsed.items.isEmpty { return parsed }
            if attempt == 5 {
                if envelope.empty {
                    return SearchPage(items: [], hasMore: false, page: page)
                }
                if envelope.loginVisible {
                    throw PlatformError(.loginRequired, "请先在账号页登录\(platform.displayName)")
                }
                return parsed
            }
            await webPage.scrollToBottom()
            try await Task.sleep(nanoseconds: 800_000_000)
        }
        throw lastError ?? PlatformError(.parse, "\(platform.displayName)暂未返回结果")
    }

    private static func parse(_ envelope: WebScriptEnvelope, platform: Platform, page: Int) throws -> SearchPage {
        switch platform {
        case .xhs:
            return try XHSWebParser.parseResults(envelope, page: page)
        case .douyin:
            return try DouyinWebParser.parseResults(envelope, page: page)
        case .bilibili, .zhihu:
            throw PlatformError(.unsupported, "\(platform.displayName)搜索不经过网页")
        }
    }

    static func searchURL(platform: Platform, keyword: String) -> URL? {
        let encoded = keyword.addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? keyword
        switch platform {
        case .xhs:
            // 官方搜索页；`source=web_explore_feed` 是网页端默认来源标记。
            return URL(string: "https://www.xiaohongshu.com/search_result?keyword=\(encoded)&source=web_explore_feed")
        case .douyin:
            return URL(string: "https://www.douyin.com/search/\(encoded)?type=video")
        case .bilibili, .zhihu:
            return nil
        }
    }

    static func searchScript(_ platform: Platform) -> String {
        switch platform {
        case .xhs: XHSWebScripts.extractResults
        case .douyin: DouyinWebScripts.extractResults
        case .bilibili, .zhihu: XHSWebScripts.extractResults
        }
    }

    static func isLoginRedirect(_ url: URL, platform: Platform) -> Bool {
        let path = url.path.lowercased()
        switch platform {
        case .xhs: return path.contains("login") || path.contains("passport")
        case .douyin: return path.contains("login") || path.contains("passport")
        case .bilibili, .zhihu: return false
        }
    }

    // MARK: 阅读

    nonisolated func readDetail(for item: SearchItem) async throws -> ReadingDetail {
        try await self.performRead(item)
    }

    @MainActor
    private func performRead(_ item: SearchItem) async throws -> ReadingDetail {
        guard item.platform == .xhs || item.platform == .douyin else {
            throw PlatformError(.unsupported, "\(item.platform.displayName)内容不走网页阅读")
        }
        guard let url = URLSafety.contentURL(item.url, platform: item.platform) else {
            throw PlatformError(.unsupported, "这条内容的原文地址无效，请前往官方页面查看")
        }
        let webPage = HiddenWebPage()
        defer { webPage.close() }

        try await webPage.load(url)
        try await Task.sleep(nanoseconds: 1_200_000_000)

        let script = item.platform == .xhs ? XHSWebScripts.extractNoteDetail : DouyinWebScripts.extractVideoDetail
        var lastError: PlatformError?
        for _ in 0..<6 {
            let raw = try await webPage.evaluate(script)
            guard let envelope = WebScriptEnvelope.decode(scriptResult: raw) else {
                lastError = PlatformError(.parse, "官方页面结构无法识别")
                try await Task.sleep(nanoseconds: 900_000_000)
                continue
            }
            switch item.platform {
            case .xhs:
                return try XHSWebParser.parseNoteDetail(envelope, item: item)
            case .douyin:
                return try DouyinWebParser.parseVideoDetail(envelope, item: item)
            case .bilibili, .zhihu:
                throw PlatformError(.unsupported, "这条内容不走网页阅读")
            }
        }
        throw lastError ?? PlatformError(.unsupported, "官方页面暂未返回正文，请稍后重试或前往官方页面查看")
    }

    // MARK: 登录态探测

    nonisolated func probeSession(platform: Platform) async -> SessionProbeResult {
        await self.performProbe(platform)
    }

    @MainActor
    private func performProbe(_ platform: Platform) async -> SessionProbeResult {
        guard let url = platform.homeURL else { return .unknown }
        let webPage = HiddenWebPage()
        defer { webPage.close() }
        do {
            try await webPage.load(url)
            try await Task.sleep(nanoseconds: 1_000_000_000)
            let raw = try await webPage.evaluate(SessionProbeScripts.script(for: platform))
            let json = JSONValue.jsonObject(fromMaybeEncoded: raw)
                ?? WebScriptEnvelope.decode(scriptResult: raw)?.raw
            guard let auth = JSONValue.bool(json?["auth"]) else { return .unknown }
            let name = JSONValue.string(json?["name"])
            return auth ? .authenticated(name: name) : .anonymous
        } catch {
            return .unknown
        }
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
        configuration.defaultWebpagePreferences.allowsContentJavaScript = true
        let view = WKWebView(frame: .zero, configuration: configuration)
        view.navigationDelegate = context.coordinator
        view.customUserAgent = HiddenWebPage.desktopUserAgent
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

