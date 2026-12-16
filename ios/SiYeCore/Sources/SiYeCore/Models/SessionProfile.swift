// 四野 iOS 核心库 —— 浏览器身份与本地会话指纹。
//
// 1. 登录与平台请求统一使用完整、真实的 Safari / Chrome UA，
//    不再使用无版本号的残缺 WebKit UA 或虚构的 iOS 27.0 版本号；
// 2. 登录窗口默认采用手机版 Safari 身份，必要时由用户手动切到桌面版；
// 3. 本地只持久化关键会话 Cookie 的 SHA-256 指纹，绝不落盘或打印 Cookie 原值。

import Foundation

public enum BrowserIdentity {
    /// 登录与知乎原生请求使用的完整 iPhone Safari UA。
    public static let mobileSafariUserAgent =
        "Mozilla/5.0 (iPhone; CPU iPhone OS 18_3 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/18.3 Mobile/15E148 Safari/604.1"

    /// 桌面模式切换与后台网页桥接使用的完整 macOS Safari UA。
    public static let desktopSafariUserAgent =
        "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/18.3 Safari/605.1.15"

    /// 抖音原生签名请求（`a_bogus`）使用的桌面 Chrome UA（与 `DouyinAdapter.baseQuery` 严格对齐）。
    public static let desktopChromeUserAgent =
        "Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/130.0.0.0 Safari/537.36"

    /// 登录页默认全部使用手机版网页，不伪装成 macOS。
    public static func prefersDesktopForLogin(_ platform: Platform) -> Bool {
        false
    }

    public static func webUserAgent(desktop: Bool) -> String {
        desktop ? desktopSafariUserAgent : mobileSafariUserAgent
    }

    /// 登录流程允许跳转的官方与验证子域白名单（仍限制 HTTPS、默认端口、无 URL 凭据）。
    public static let loginAllowedHosts: [Platform: [String]] = [
        .bilibili: ["bilibili.com", "b23.tv", "biligame.com", "geetest.com"],
        .zhihu: ["zhihu.com", "zhimg.com"],
        .xhs: ["xiaohongshu.com"],
        .douyin: ["douyin.com", "bytedance.com", "snssdk.com", "iesdouyin.com", "amemv.com"],
    ]

    public static func loginAllowedURL(_ raw: String?, platform: Platform) -> URL? {
        URLSafety.httpsURL(raw, allowedHosts: loginAllowedHosts[platform] ?? [])
    }
}

/// 基于关键 Cookie 存在性的轻量本地会话指纹（移植自 OpenScope `SessionEvidence`）。
public enum SessionEvidence {
    public static func parseCookies(_ cookieHeader: String) -> [String: [String]] {
        var grouped: [String: [String]] = [:]
        for part in cookieHeader.split(separator: ";") {
            let trimmed = part.trimmingCharacters(in: .whitespacesAndNewlines)
            guard let eq = trimmed.firstIndex(of: "=") else { continue }
            let name = String(trimmed[..<eq]).trimmingCharacters(in: .whitespaces)
            let value = String(trimmed[trimmed.index(after: eq)...]).trimmingCharacters(in: .whitespaces)
            guard !name.isEmpty, !value.isEmpty, value != "\"\"", value != "null" else { continue }
            grouped[name, default: []].append(value)
        }
        return grouped
    }

    /// 检查给定 Cookie 串是否已经包含平台的核心登录凭据。
    public static func hasCredentials(for platform: Platform, cookieHeader: String) -> Bool {
        !matchedCredentialKeys(for: platform, parsed: parseCookies(cookieHeader)).isEmpty
    }

    /// 对核心登录凭据做归一化 SHA-256 摘要，用于在本地持久化「上次已确认登录过」。
    public static func fingerprint(for platform: Platform, cookieHeader: String) -> String? {
        let parsed = parseCookies(cookieHeader)
        let keys = matchedCredentialKeys(for: platform, parsed: parsed)
        guard !keys.isEmpty else { return nil }
        let canonical = keys.sorted().map { key in
            let values = Array(Set(parsed[key] ?? [])).sorted().joined(separator: ",")
            return "\(key)=\(values)"
        }.joined(separator: ";")
        return SHA256.hexDigest(canonical)
    }

    private static func matchedCredentialKeys(for platform: Platform, parsed: [String: [String]]) -> [String] {
        switch platform {
        case .bilibili:
            return parsed["SESSDATA"] != nil ? ["SESSDATA"] : []
        case .zhihu:
            return (parsed["d_c0"] != nil && parsed["z_c0"] != nil) ? ["d_c0", "z_c0"] : []
        case .xhs:
            return parsed["web_session"] != nil ? ["web_session"] : []
        case .douyin:
            let present = ["sessionid", "sessionid_ss", "sid_tt"].filter { parsed[$0] != nil }
            return present
        }
    }
}
