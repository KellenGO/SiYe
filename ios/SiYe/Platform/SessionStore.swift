// 本机只保留 WebKit 维护的会话，以及基于关键 Cookie 摘要的轻量确认状态。
// 向原生接口发送请求时按主机和有效期临时取用，绝不落盘原始 Cookie。

import Foundation
import WebKit
import SiYeCore

/// 从 WKWebView 的 Cookie 存储读会话并维护持久化的确认指纹。
@MainActor
final class SessionStore {
    static let shared = SessionStore()
    private static let fingerprintsKey = "siye.session.confirmedFingerprints"

    private let defaults: UserDefaults
    private var statuses: [Platform: SessionStatus] = [:]
    private var confirmedFingerprints: [Platform: String] = [:]
    private var sessionGeneration = UUID()

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        if let saved = defaults.dictionary(forKey: Self.fingerprintsKey) as? [String: String] {
            for (raw, digest) in saved {
                if let platform = Platform(rawValue: raw), !digest.isEmpty {
                    confirmedFingerprints[platform] = digest
                }
            }
        }
    }

    // MARK: Cookie

    /// 取某个平台原生请求可发送的 Cookie 头。只取该平台自己的接口域，绝不跨平台泄漏。
    func cookieHeader(for platform: Platform) async -> String {
        let cookies = await allCookies()
        let now = Date()
        return Self.buildCookieHeader(from: cookies) {
            platform.acceptsSessionCookie(domain: $0.domain, path: $0.path, expires: $0.expiresDate, now: now)
        }
    }

    /// 取用于本地生成会话指纹的 Cookie 串（含小红书主站）。仅本机摘要使用，不随 HTTP 外发。
    private func evidenceCookieHeader(for platform: Platform, from cookies: [HTTPCookie]) -> String {
        let now = Date()
        return Self.buildCookieHeader(from: cookies) {
            platform.acceptsEvidenceCookie(domain: $0.domain, path: $0.path, expires: $0.expiresDate, now: now)
        }
    }

    private static func buildCookieHeader(from cookies: [HTTPCookie], matching: (HTTPCookie) -> Bool) -> String {
        let owned = cookies.filter(matching)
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
        case captured
        case signedIn

        var displayName: String {
            switch self {
            case .unknown: "未确认"
            case .signedOut: "未登录"
            case .captured: "会话已保存，待确认"
            case .signedIn: "已登录"
            }
        }
    }

    struct ScanResult: Sendable {
        let hasCredentials: Bool
        let fingerprint: String?
        let status: SessionStatus
    }

    /// 扫描当前 Cookie，结合上次确认指纹判定本地状态。
    func scan(platform: Platform) async -> ScanResult {
        let generation = sessionGeneration
        let cookies = await allCookies()
        guard generation == sessionGeneration, !Task.isCancelled else {
            return ScanResult(hasCredentials: false, fingerprint: nil, status: .unknown)
        }
        let result = inspect(platform, cookies: cookies)
        if result.hasCredentials { statuses[platform] = result.status }
        else { markSignedOut(for: platform) }
        return result
    }

    private func inspect(_ platform: Platform, cookies: [HTTPCookie]) -> ScanResult {
        let header = evidenceCookieHeader(for: platform, from: cookies)
        guard let fingerprint = SessionEvidence.fingerprint(for: platform, cookieHeader: header) else {
            return ScanResult(hasCredentials: false, fingerprint: nil, status: .signedOut)
        }
        let status: SessionStatus = confirmedFingerprints[platform] == fingerprint ? .signedIn : .captured
        return ScanResult(hasCredentials: true, fingerprint: fingerprint, status: status)
    }

    func scanAll() async -> [Platform: SessionStatus] {
        let generation = sessionGeneration
        let cookies = await allCookies()
        guard generation == sessionGeneration, !Task.isCancelled else { return statuses }
        statuses = localStatuses(from: cookies)
        return statuses
    }

    /// 启动时只检查一次本地快照。暂时没有读到 Cookie 时不抹掉此前的确认记录。
    func localStatuses(from cookies: [HTTPCookie]) -> [Platform: SessionStatus] {
        Dictionary(uniqueKeysWithValues: Platform.allCases.map { ($0, inspect($0, cookies: cookies).status) })
    }

    func markVerified(for platform: Platform, fingerprint: String?) {
        statuses[platform] = .signedIn
        if let fingerprint, !fingerprint.isEmpty {
            confirmedFingerprints[platform] = fingerprint
            persistFingerprints()
        }
    }

    func markSignedOut(for platform: Platform) {
        statuses[platform] = .signedOut
        if confirmedFingerprints.removeValue(forKey: platform) != nil {
            persistFingerprints()
        }
    }

    func setStatus(_ status: SessionStatus, for platform: Platform) {
        statuses[platform] = status
    }

    func allStatuses() -> [Platform: SessionStatus] {
        statuses
    }

    private func persistFingerprints() {
        let encoded = Dictionary(uniqueKeysWithValues: confirmedFingerprints.map { ($0.key.rawValue, $0.value) })
        if encoded.isEmpty {
            defaults.removeObject(forKey: Self.fingerprintsKey)
        } else {
            defaults.set(encoded, forKey: Self.fingerprintsKey)
        }
    }

    /// 清空本 App 的网页数据（退出登录 / 重置）。
    ///
    /// 只删 `WKWebsiteDataStore` 里的网站数据与确认指纹，不碰收藏库与设置。
    func clearWebData() async {
        sessionGeneration = UUID()
        statuses.removeAll()
        confirmedFingerprints.removeAll()
        defaults.removeObject(forKey: Self.fingerprintsKey)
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
