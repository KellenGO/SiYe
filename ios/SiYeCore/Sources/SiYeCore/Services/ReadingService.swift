// 四野 iOS 核心库 —— 站内阅读服务。
//
// 知乎回答/文章：搜索响应本身已经带 `content`（完整正文 HTML），所以要先把
// 它留给阅读用，点开时**零额外请求**；没有时才按需请求详情接口。
// 小红书与抖音的详情由 WKWebView 侧提供（`WebReadingBridge` 协议），
// 这里只负责调度与缓存。
//
// 缓存纪律（桌面端踩过的坑）：
// - 正文缓存必须有界：搜索自带正文最多 120 条，详情缓存最多 6 条；
// - 搜索摘要**绝不**冒充正文；
// - 权限拒绝、空正文、超限内容不缓存，避免「一次失败永久失败」。

import Foundation

/// 网页阅读桥：由 App 层的 WKWebView 实现。
public protocol WebReadingBridge: Sendable {
    /// 读取一条小红书/抖音内容的正文。失败时抛 ``PlatformError``。
    func readDetail(for item: SearchItem) async throws -> ReadingDetail
    func readComments(for item: SearchItem) async throws -> CommentPage
    /// 读取平台搜索页结果。
    func search(platform: Platform, keyword: String, page: Int) async throws -> SearchPage
    /// 在官方页面探测登录态。
    func probeSession(platform: Platform) async -> SessionProbeResult
}

public extension WebReadingBridge {
    func readComments(for item: SearchItem) async throws -> CommentPage {
        throw PlatformError(.unsupported, "请在原文查看评论")
    }
}

public enum SessionProbeResult: Sendable, Equatable {
    case authenticated(name: String?)
    case anonymous
    case unknown
}

public final class ReadingService: @unchecked Sendable {
    public static let maxSearchBodies = 120
    public static let maxDetailCache = 6
    public static let maxBodyCharacters = 256_000

    private struct SearchBody {
        let html: String
        let capturedAt: Date
    }

    private struct CacheEntry {
        let detail: ReadingDetail
        let storedAt: Date
    }

    private let transport: any HTTPTransport
    private let cookies: @Sendable (_ platform: Platform) async -> String
    private let webBridge: (any WebReadingBridge)?
    private let clock: @Sendable () -> Date
    private let state = Locked(State())

    private struct State {
        var session = UUID()
        var zhihuSearchBodies: [String: SearchBody] = [:]
        var detailCache: [String: CacheEntry] = [:]
    }

    public init(
        transport: any HTTPTransport,
        cookies: @escaping @Sendable (_ platform: Platform) async -> String,
        webBridge: (any WebReadingBridge)? = nil,
        clock: @escaping @Sendable () -> Date = { Date() }
    ) {
        self.transport = transport
        self.cookies = cookies
        self.webBridge = webBridge
        self.clock = clock
    }

    // MARK: 知乎搜索自带正文

    /// 搜索返回时把知乎回答/文章的正文留下。仅当正文非空且不超限才保留。
    /// 不写日志、不进搜索结果对象 —— 它是阅读用的私有副本。
    public func rememberZhihuSearchBody(item: SearchItem, html: String?) {
        remember(item, html: html, session: state.get().session)
    }

    /// 搜索开始时绑定当前会话。旧页面即使在退出后才回包，也不能重新填充缓存。
    func searchBodyReceiver() -> @Sendable (SearchItem, String?) -> Void {
        let session = state.get().session
        return { [weak self] item, html in
            guard !Task.isCancelled else { return }
            self?.remember(item, html: html, session: session)
        }
    }

    private func remember(_ item: SearchItem, html: String?, session: UUID) {
        guard item.platform == .zhihu else { return }
        guard item.contentType == .answer || item.contentType == .article else { return }
        state.update { state in
            guard state.session == session else { return }
            state.detailCache.removeValue(forKey: item.id)
            guard let html, html.utf8.count <= Self.maxBodyCharacters * 4,
                  !html.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                  html.count <= Self.maxBodyCharacters else {
                state.zhihuSearchBodies.removeValue(forKey: item.id)
                return
            }
            state.zhihuSearchBodies[item.dedupKey] = SearchBody(html: html, capturedAt: clock())
            if state.zhihuSearchBodies.count > Self.maxSearchBodies {
                // 淘汰最早的一条：按捕获时间。
                if let oldest = state.zhihuSearchBodies.min(by: { $0.value.capturedAt < $1.value.capturedAt })?.key {
                    state.zhihuSearchBodies.removeValue(forKey: oldest)
                }
            }
        }
    }

    // MARK: 读取

    /// 按需拉取单页，游标和会话都不能跨内容或跨账号复用。
    public func comments(for item: SearchItem, cursor: CommentCursor? = nil) async throws -> CommentPage {
        try Task.checkCancellation()
        let session = state.get().session
        guard cursor == nil || (cursor?.itemID == item.id && cursor?.session == session) else {
            throw PlatformError(.cancelled)
        }
        var page: CommentPage
        switch item.platform {
        case .bilibili:
            let adapter = BilibiliAdapter(transport: transport, session: CookieSession(cookies: cookies))
            page = try await adapter.comments(for: item, cursor: cursor)
        case .zhihu:
            let reader = cookies
            let adapter = ZhihuAdapter(transport: transport, cookies: { await reader(.zhihu) }, clock: clock)
            page = try await adapter.comments(for: item, cursor: cursor)
        case .xhs, .douyin:
            guard let webBridge, cursor == nil else { throw PlatformError(.unsupported) }
            page = try await webBridge.readComments(for: item)
        }
        try Task.checkCancellation()
        guard state.get().session == session else { throw PlatformError(.cancelled) }
        page.next?.session = session
        return page
    }

    /// 读取一条内容的正文。
    public func detail(for item: SearchItem) async throws -> ReadingDetail {
        try Task.checkCancellation()
        let initial = state.get()
        if let cached = initial.detailCache[item.id], clock().timeIntervalSince(cached.storedAt) < 120 {
            return cached.detail
        }
        let detail: ReadingDetail
        switch item.platform {
        case .zhihu:
            detail = try await zhihuDetail(for: item)
        case .xhs, .douyin:
            guard let webBridge else {
                throw PlatformError(.unsupported, "站内阅读不可用，请前往官方页面查看")
            }
            detail = try await webBridge.readDetail(for: item)
        case .bilibili:
            throw PlatformError(.unsupported, "B站视频请在官方页面观看")
        }
        try Task.checkCancellation()
        guard detail.item.id == item.id else { throw PlatformError(.parse, "返回的内容与原文不匹配") }
        try state.update { current in
            guard current.session == initial.session else { throw PlatformError(.cancelled) }
            if !detail.limited, !detail.blocks.isEmpty {
                current.detailCache[item.id] = CacheEntry(detail: detail, storedAt: clock())
                if current.detailCache.count > Self.maxDetailCache,
                   let oldest = current.detailCache.min(by: { $0.value.storedAt < $1.value.storedAt })?.key {
                    current.detailCache.removeValue(forKey: oldest)
                }
            }
        }
        return detail
    }

    /// 退出登录或切换账号时同时废弃旧请求和既有缓存。
    public func clearCache() {
        state.swap(State())
    }

    // MARK: 知乎

    private func zhihuDetail(for item: SearchItem) async throws -> ReadingDetail {
        // 搜索时已带正文：直接复用，零额外请求。
        if let body = state.get().zhihuSearchBodies[item.dedupKey], clock().timeIntervalSince(body.capturedAt) < 600 {
            let parsed = ReadingHTMLParser.parse(body.html)
            if !parsed.blocks.isEmpty {
                let detail = ReadingDetail(
                    item: item,
                    blocks: parsed.blocks,
                    imageURLs: parsed.images,
                    limited: parsed.limited,
                    notice: parsed.notices.first,
                    source: .search
                )
                return detail
            }
        }

        let cookie = await cookies(.zhihu)
        guard !cookie.isEmpty else {
            throw PlatformError(.loginRequired, "请先在账号页登录知乎")
        }
        let adapter = ZhihuAdapter(transport: transport, cookies: { cookie }, clock: clock)

        let type: String
        let id: String
        if let separator = item.contentID.firstIndex(of: ":") {
            type = String(item.contentID[..<separator])
            id = String(item.contentID[item.contentID.index(after: separator)...])
        } else {
            type = item.contentType == .article ? "article" : "answer"
            id = item.contentID
        }
        guard id.allSatisfy(\.isNumber), !id.isEmpty else {
            throw PlatformError(.unsupported, "知乎内容编号无效")
        }
        guard type == "answer" || type == "article" else {
            throw PlatformError(.unsupported, "这条知乎内容暂不支持在站内读取，请前往官方页面查看")
        }

        let path: String
        if type == "answer" {
            // 与 OpenScope / 桌面端一致：include 需要 URL 编码。
            let include = "content,excerpt,created_time,updated_time,voteup_count,comment_count,favorite_count,thanks_count,author.name,author.headline,author.avatar_url,question.title"
            let encoded = include.addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? include
            path = "/api/v4/answers/\(id)?include=\(encoded)"
        } else {
            path = "/api/v4/articles/\(id)"
        }

        let root = try await adapter.fetchSignedJSON(path: path)
        return try Self.parseZhihuDetail(root, requestedID: id, item: item)
    }

    /// 把知乎详情响应转成 ``ReadingDetail``。
    public static func parseZhihuDetail(_ root: [String: Any], requestedID: String, item: SearchItem) throws -> ReadingDetail {
        let responseID = JSONValue.string(root["id"])
        guard responseID == requestedID else {
            throw PlatformError(.parse, "知乎详情响应内容编号不匹配")
        }
        if isExplicitlyDenied(root) {
            throw PlatformError(.unsupported, "知乎接口未提供此内容的读取权限，请前往官方页面查看")
        }
        let content = JSONValue.string(root["content"]) ?? ""
        guard content.utf8.count <= maxBodyCharacters * 4, content.count <= maxBodyCharacters else {
            throw PlatformError(.unsupported, "正文过长，请在官方页面阅读")
        }
        let limitedByAPI = isLimited(root)
        let parsed = ReadingHTMLParser.parse(content)
        let limited = limitedByAPI || parsed.limited
        if parsed.blocks.isEmpty && !limited {
            // 绝不拿搜索摘要冒充正文。
            throw PlatformError(.unsupported, "知乎未返回可读取的正文，请前往官方页面查看")
        }

        let author = JSONValue.object(root["author"]) ?? JSONValue.object(root["creator"])
        let apiTitle = JSONValue.string(root["title"])
            ?? JSONValue.object(root["question"]).flatMap { JSONValue.string($0["title"]) }
            ?? item.title
        let apiAuthor = author.flatMap { JSONValue.firstString($0, "name", "nickname") } ?? item.author
        let avatar = author.flatMap { JSONValue.firstString($0, "avatar_url", "face") }
            .flatMap { URLSafety.httpsURL($0, allowedHosts: ["zhimg.com", "zhihu.com"])?.absoluteString }
        let authorDescription = author.flatMap { JSONValue.firstString($0, "headline", "description") }
            .map(TextClean.plain)
        let published = JSONValue.date(root["created_time"])
            ?? JSONValue.date(root["created"])
            ?? JSONValue.date(root["published_time"])
            ?? item.publishedAt

        var enriched = item
        enriched.title = TextClean.title(apiTitle)
        if let apiAuthor { enriched.author = TextClean.plain(apiAuthor) }
        if let published { enriched.publishedAt = published }
        if let likes = JSONValue.int(root["voteup_count"]), likes >= 0 {
            enriched.metrics[MetricKey.likeCount.rawValue] = likes
        }
        if let comments = JSONValue.int(root["comment_count"]), comments >= 0 {
            enriched.metrics[MetricKey.commentCount.rawValue] = comments
        }
        if let favorites = JSONValue.int(root["favorite_count"]), favorites >= 0 {
            enriched.metrics[MetricKey.collectCount.rawValue] = favorites
        }

        var notices = parsed.notices
        if limitedByAPI { notices.insert("知乎标记该内容受限，可能无法显示完整正文", at: 0) }
        if parsed.blocks.isEmpty && limited {
            notices.append("知乎已标记该内容受限，接口未提供可显示的正文")
        }

        let blocks: [ReadingBlock] = parsed.blocks.isEmpty && limited
            ? [.notice("该知乎内容已标记为付费或截断，当前无法显示正文，请前往知乎原文查看")]
            : parsed.blocks

        return ReadingDetail(
            item: enriched,
            blocks: blocks,
            imageURLs: parsed.images,
            authorAvatarURL: avatar,
            authorDescription: authorDescription,
            limited: limited,
            notice: notices.isEmpty ? nil : notices.joined(separator: " "),
            source: .detail
        )
    }

    static func isExplicitlyDenied(_ root: [String: Any]) -> Bool {
        for flag in ["is_visible", "is_public", "can_read"] {
            if let value = JSONValue.bool(root[flag]), value == false { return true }
        }
        // 注意：`is_paid` / `is_premium` 不是「无权读取」，而是「只能看到部分」——
        // 桌面端把它们归为 limited，照常显示能拿到的正文并提示受限。
        for flag in ["is_deleted", "is_hidden"] {
            if let value = JSONValue.bool(root[flag]), value == true { return true }
        }
        return false
    }

    static func isLimited(_ root: [String: Any]) -> Bool {
        let flags = [
            "is_paid", "is_premium", "is_truncated", "truncated", "content_truncated",
            "is_limited", "has_more_content", "is_content_hidden",
        ]
        return flags.contains { flag in
            JSONValue.bool(root[flag]) == true
        }
    }
}
