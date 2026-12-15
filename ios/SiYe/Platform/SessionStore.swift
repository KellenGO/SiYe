// 本机只保留 WebKit 维护的会话。向原生接口发送请求时按主机和有效期临时取用。

import Foundation
import WebKit
import SiYeCore

/// 从 WKWebView 的 Cookie 存储读会话。
@MainActor
final class SessionStore {
    static let shared = SessionStore()

    private var statuses: [Platform: SessionStatus] = [:]

    private init() {}

    // MARK: Cookie

    /// 取某个平台的 Cookie 头。只取该平台自己的域，绝不跨平台泄漏。
    func cookieHeader(for platform: Platform) async -> String {
        let cookies = await allCookies()
        // `HTTPCookie.domain` 在 Swift 里是非可选 String，不要写 `if let`。
        let now = Date()
        let owned = cookies.filter {
            platform.acceptsSessionCookie(domain: $0.domain, path: $0.path, expires: $0.expiresDate, now: now)
        }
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

    private func allCookies() async -> [HTTPCookie] {
        await WKWebsiteDataStore.default().httpCookieStore.allCookies()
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

    func setStatus(_ status: SessionStatus, for platform: Platform) {
        statuses[platform] = status
    }

    func allStatuses() -> [Platform: SessionStatus] {
        statuses
    }

    /// 清空本 App 的网页数据（退出登录 / 重置）。
    ///
    /// 只删 `WKWebsiteDataStore` 里的网站数据，不碰收藏库与设置。
    func clearWebData() async {
        statuses.removeAll()
        let store = WKWebsiteDataStore.default()
        await store.removeData(ofTypes: WKWebsiteDataStore.allWebsiteDataTypes(), modifiedSince: .distantPast)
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
