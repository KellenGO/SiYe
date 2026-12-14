// 四野 iOS —— 账号会话：WKWebView 的 Cookie 与原生请求共用一份。
//
// 这是整个移动端方案的关键一环：
// - 小红书/抖音的搜索与阅读靠 WKWebView 加载官方页面取数，登录态就是它的 Cookie；
// - B站/知乎的搜索与阅读走原生 HTTP，需要**同一份** Cookie 才能带登录态。
//
// iOS 的 `WKWebsiteDataStore.default()` 默认持久化 Cookie 到 App 沙盒，
// 卸载才会清。这里只负责「读出来」与「探明登录状态」，不自己维护一份平行副本
// —— 两份副本必然不同步。

import Foundation
import WebKit
import SiYeCore

/// 从 WKWebView 的 Cookie 存储读会话。
final class SessionStore: @unchecked Sendable {
    static let shared = SessionStore()

    private let queue = DispatchQueue(label: "com.siye.session")
    /// 登录状态缓存：避免每次搜索都探测一次页面。
    private var statuses: [Platform: SessionStatus] = [:]

    private init() {}

    // MARK: Cookie

    /// 取某个平台的 Cookie 头。只取该平台自己的域，绝不跨平台泄漏。
    func cookieHeader(for platform: Platform) async -> String {
        let cookies = await allCookies()
        // `HTTPCookie.domain` 在 Swift 里是非可选 String，不要写 `if let`。
        let owned = cookies.filter { platform.ownsCookieDomain($0.domain) }
        // 同名 Cookie 以更具体的域为准（WKWebView 的排序不保证）。
        var byName: [String: HTTPCookie] = [:]
        for cookie in owned {
            if let existing = byName[cookie.name] {
                if cookie.domain.count >= existing.domain.count {
                    byName[cookie.name] = cookie
                }
            } else {
                byName[cookie.name] = cookie
            }
        }
        return byName.values
            .sorted { $0.name < $1.name }
            .map { "\($0.name)=\($0.value)" }
            .joined(separator: "; ")
    }

    /// 读取系统 Cookie 存储。`WKWebsiteDataStore` 标注了 `@MainActor`，
    /// 所以这条路必须在主 actor 上走。
    @MainActor
    private func allCookies() async -> [HTTPCookie] {
        await withCheckedContinuation { continuation in
            WKWebsiteDataStore.default().httpCookieStore.getAllCookies { cookies in
                continuation.resume(returning: cookies)
            }
        }
    }

    // MARK: 登录状态

    enum SessionStatus: String, Sendable {
        case unknown
        case signedOut
        case signedIn

        var displayName: String {
            switch self {
            case .unknown: "未确认"
            case .signedOut: "未登录"
            case .signedIn: "已登录"
            }
        }
    }

    func status(for platform: Platform) -> SessionStatus {
        queue.sync { statuses[platform] ?? .unknown }
    }

    func setStatus(_ status: SessionStatus, for platform: Platform) {
        queue.sync { statuses[platform] = status }
    }

    func allStatuses() -> [Platform: SessionStatus] {
        queue.sync { statuses }
    }

    /// 清空本 App 的网页数据（退出登录 / 重置）。
    ///
    /// 只删 `WKWebsiteDataStore` 里的网站数据，不碰收藏库与设置。
    @MainActor
    func clearWebData() async {
        let store = WKWebsiteDataStore.default()
        let types = WKWebsiteDataStore.allWebsiteDataTypes()
        let records = await withCheckedContinuation { continuation in
            store.fetchDataRecords(ofTypes: types) { records in
                continuation.resume(returning: records)
            }
        }
        guard !records.isEmpty else { return }
        await withCheckedContinuation { continuation in
            store.removeData(ofTypes: types, for: records) {
                continuation.resume()
            }
        }
        queue.sync { statuses.removeAll() }
    }
}

/// 给 `SiYeCore.BilibiliSessionProviding` 用的适配器。
struct CoreSessionProvider: BilibiliSessionProviding {
    func cookieHeader(for platform: Platform) async -> String {
        await SessionStore.shared.cookieHeader(for: platform)
    }
}

/// 给 `SearchCoordinator` / `ReadingService` 用的 Cookie 读取闭包。
enum SessionCookies {
    static func reader() -> @Sendable (Platform) async -> String {
        { platform in
            await SessionStore.shared.cookieHeader(for: platform)
        }
    }
}
