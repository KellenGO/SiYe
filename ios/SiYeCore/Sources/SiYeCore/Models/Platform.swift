// 四野 iOS 核心库 —— 平台与失败原因的安全枚举。
//
// 这两个枚举是「能对外说」的最小信息集：界面只按它选文案，日志只按它记一行。
// 平台返回的原始错误码、URL、Cookie 与响应体都不许流到界面或日志里。

import Foundation

/// 聚合搜索支持的四个平台。声明顺序就是首页、账号页与结果页的展示顺序，
/// 与桌面端 ``webui/src/lib/platformMeta.ts`` 的 `PLATFORM_SLUGS` 保持一致。
///
/// 历史教训（桌面端）：平台数组曾在 8 个文件里各写一遍，加一个平台要改 8 处。
/// 这里同样只留一份：``allCases`` 是唯一来源，其它地方不许再写平台字面量数组。
public enum Platform: String, CaseIterable, Codable, Sendable, Identifiable {
    case xhs
    case douyin
    case bilibili
    case zhihu

    public var id: String { rawValue }

    /// 界面显示的中文名。平台名是专有名词，不参与「中英切换」。
    public var displayName: String {
        switch self {
        case .xhs: "小红书"
        case .douyin: "抖音"
        case .bilibili: "B站"
        case .zhihu: "知乎"
        }
    }

    /// 账号页与登录页用的官方站点。
    public var homeURL: URL? {
        switch self {
        case .xhs: URL(string: "https://www.xiaohongshu.com")
        case .douyin: URL(string: "https://www.douyin.com")
        case .bilibili: URL(string: "https://www.bilibili.com")
        case .zhihu: URL(string: "https://www.zhihu.com")
        }
    }

    /// 登录页（默认按手机版入口直达登录页，切换桌面版时切回桌面登录入口）。
    public func loginURL(desktop: Bool) -> URL? {
        switch self {
        case .bilibili:
            return URL(string: desktop
                ? "https://passport.bilibili.com/login"
                : "https://passport.bilibili.com/h5-app/passport/login")
        case .zhihu:
            return URL(string: "https://www.zhihu.com/signin")
        case .xhs:
            return URL(string: "https://www.xiaohongshu.com/explore")
        case .douyin:
            return URL(string: "https://www.douyin.com/user/self")
        }
    }

    /// 默认登录入口。
    public var loginURL: URL? {
        loginURL(desktop: BrowserIdentity.prefersDesktopForLogin(self))
    }

    /// 判断某个 cookie 域是否属于这个平台。用于给 `WKHTTPCookieStore` 取会话，
    /// 绝不把别的平台的 cookie 发到当前平台。
    public func ownsCookieDomain(_ domain: String) -> Bool {
        let host = domain.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: "."))
        switch self {
        case .bilibili:
            return host == "bilibili.com" || host.hasSuffix(".bilibili.com")
        case .zhihu:
            return host == "zhihu.com" || host.hasSuffix(".zhihu.com")
        case .xhs:
            return host == "xiaohongshu.com" || host.hasSuffix(".xiaohongshu.com")
                || host == "xhscdn.com" || host.hasSuffix(".xhscdn.com")
        case .douyin:
            return host == "douyin.com" || host.hasSuffix(".douyin.com")
        }
    }

    /// 原生请求只发往对应平台的官方接口主机。网页会话由 WebKit 自行管理。
    /// 只同步可用于所有路径的有效 Cookie，不能把登录子域的专用 Cookie 带到接口。
    public func acceptsSessionCookie(domain: String, path: String, expires: Date?, now: Date = Date()) -> Bool {
        guard (path == "/" || path.isEmpty), expires.map({ $0 > now }) ?? true else { return false }
        let host: String
        switch self {
        case .bilibili: host = "api.bilibili.com"
        case .zhihu: host = "www.zhihu.com"
        case .douyin: host = "www.douyin.com"
        case .xhs: return false
        }
        let domain = domain.lowercased()
        if domain == host || domain == "." + host { return true }
        return domain.hasPrefix(".") && ownsCookieDomain(domain) && host.hasSuffix(domain)
    }

    /// 本地会话指纹检查范围（含小红书主站，但不把小红书 Cookie 送往原生 HTTP 请求）。
    public func acceptsEvidenceCookie(domain: String, path: String, expires: Date?, now: Date = Date()) -> Bool {
        guard (path == "/" || path.isEmpty), expires.map({ $0 > now }) ?? true else { return false }
        let host = domain.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: "."))
        switch self {
        case .bilibili:
            return host == "bilibili.com" || host.hasSuffix(".bilibili.com")
        case .zhihu:
            return host == "zhihu.com" || host.hasSuffix(".zhihu.com")
        case .xhs:
            return host == "xiaohongshu.com" || host.hasSuffix(".xiaohongshu.com")
        case .douyin:
            return host == "douyin.com" || host.hasSuffix(".douyin.com")
        }
    }

    /// 搜索一次要多少条。桌面端默认 20、上限 40；这里同样夹紧。
    public static let defaultLimitPerPlatform = 20
    public static let maxLimitPerPlatform = 40
    public static let minLimitPerPlatform = 1
}

/// 平台失败原因。与桌面端的 `PlatformStatus` 对齐，但只保留界面真正会区分的几类。
///
/// 关键纪律：**传输错误不许被翻译成「未登录」**。桌面端踩过这个坑（网络失败
/// 被兜成 login_required，用户去重新登录却依旧失败），所以网络、签名、解析、
/// 风控必须各自独立。
public enum FailureKind: String, Codable, Sendable, CaseIterable {
    /// 需要登录或会话已失效。
    case loginRequired = "login_required"
    /// 平台要求人机验证（验证码 / 滑块 / 风控）。
    case challenge
    /// 频率限制或临时封禁。
    case rateLimited = "rate_limited"
    /// 网络不可达、超时、DNS、TLS。
    case network
    /// 请求签名失败（wbi / x-zse-96 / a_bogus）。
    case signature
    /// 响应结构不符合预期。
    case parse
    /// 这条内容本身不支持站内读取（视频笔记、付费内容等）。
    case unsupported
    /// 主动取消。
    case cancelled

    /// 给用户看的一句话。不提内部实现、不带 URL 与错误码。
    public var userMessage: String {
        switch self {
        case .loginRequired: "需要登录后才能搜索"
        case .challenge: "平台要求完成安全验证"
        case .rateLimited: "平台暂时限制了访问频率"
        case .network: "网络连接失败，请稍后重试"
        case .signature: "请求校验失败，稍后重试"
        case .parse: "平台返回的数据无法解析"
        case .unsupported: "这条内容暂不支持在站内读取"
        case .cancelled: "已取消"
        }
    }

    /// 这个失败是否值得在下一轮自动取消该平台的勾选。
    ///
    /// 只对「重试也不会好、且会拖慢整轮搜索」的原因这么做；网络与取消不在此列
    /// —— 用户可能只是一时断网。
    public var shouldUncheckPlatform: Bool {
        switch self {
        case .loginRequired, .challenge, .rateLimited, .signature: true
        case .network, .parse, .unsupported, .cancelled: false
        }
    }
}

/// 平台请求失败。所有平台代码只抛这个，附带失败原因与一句安全文案。
public struct PlatformError: Error, Sendable, Equatable {
    public let kind: FailureKind
    /// 安全文案：可以直接显示给用户，也可以写进诊断。绝不含 cookie / URL / 响应体。
    public let message: String

    public init(_ kind: FailureKind, _ message: String? = nil) {
        self.kind = kind
        self.message = message ?? kind.userMessage
    }

    public var userMessage: String { message.isEmpty ? kind.userMessage : message }
}

/// 平台*搜索*的终态。界面按它给每个平台画状态徽标。
public enum PlatformStatus: String, Codable, Sendable {
    case pending
    case running
    case succeeded
    case empty
    case failed

    public var isTerminal: Bool {
        switch self {
        case .pending, .running: false
        case .succeeded, .empty, .failed: true
        }
    }
}
