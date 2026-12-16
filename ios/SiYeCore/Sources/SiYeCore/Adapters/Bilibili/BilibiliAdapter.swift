// 四野 iOS 核心库 —— B站搜索适配器。
//
// 这是四平台里唯一能在 iPhone 上**完全离线签名、原生请求**的搜索：
// WBI 的 img_key / sub_key 匿名从 nav 端点就能拿到（返回 -101 也带 wbi_img），
// 搜索接口匿名可用。所以 B站走「原生 HTTP 优先」，不依赖 WKWebView，
// 也没有网页加载 10 秒的等待。
//
// 行为边界与桌面端、OpenScope 一致：
// - 首页先请求一次，让平台的 `buvid3` 等 Cookie 落地，降低风控概率；
// - WBI key 缓存 60 秒，签名失败重取一次；
// - 风控（`v_voucher`、-352、-412、HTTP 412）归为 challenge / rateLimited；
// - 网络错误绝不翻译成登录失败。

import Foundation

public struct BilibiliSearchQuery: Sendable {
    public var keyword: String
    public var page: Int
    public var pageSize: Int

    public init(keyword: String, page: Int = 1, pageSize: Int = 20) {
        self.keyword = keyword
        self.page = page
        self.pageSize = pageSize
    }
}

public protocol BilibiliSessionProviding: Sendable {
    /// 返回 `.bilibili.com` 域的 Cookie 头。匿名可返回空串。
    func cookieHeader(for platform: Platform) async -> String
}

public final class BilibiliAdapter: @unchecked Sendable {
    public static let apiBase = "https://api.bilibili.com"
    public static let webBase = "https://www.bilibili.com"
    public static let searchPath = "/x/web-interface/wbi/search/type"
    public static let navPath = "/x/web-interface/nav"
    /// 刻意用桌面 Chrome UA，不是 iPhone UA：实测（2026-12-15）iPhone UA 请求
    /// `/x/web-interface/wbi/search/type` 会直接返回 `v_voucher` 风控凭证、0 条结果，
    /// 桌面 UA 同参数正常返回。App 发的是普通 HTTP 请求，不是网页导航，UA 与
    /// 浏览器内核不一致不会被察觉，所以没有理由替平台「更像真 Safari」。
    public static let userAgent =
        "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/131.0.0.0 Safari/537.36"

    private let transport: any HTTPTransport
    private let session: (any BilibiliSessionProviding)?
    private let clock: @Sendable () -> Date
    private struct State {
        var cachedKeys: (imgKey: String, subKey: String)?
        var keysFetchedAt: Date?
        var cookieBootstrapped = false

        func cachedKeys(forceRefresh: Bool, now: Date) -> (imgKey: String, subKey: String)? {
            guard !forceRefresh, let cachedKeys, let keysFetchedAt else { return nil }
            return now.timeIntervalSince(keysFetchedAt) < 60 ? cachedKeys : nil
        }
    }
    private let state = Locked(State())

    public init(
        transport: any HTTPTransport,
        session: (any BilibiliSessionProviding)? = nil,
        clock: @escaping @Sendable () -> Date = { Date() }
    ) {
        self.transport = transport
        self.session = session
        self.clock = clock
    }

    // MARK: 搜索

    public func search(_ query: BilibiliSearchQuery) async throws -> SearchPage {
        let keyword = query.keyword.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !keyword.isEmpty else {
            throw PlatformError(.parse, "搜索词不能为空")
        }
        guard query.page >= 1 else {
            throw PlatformError(.parse, "页码必须从 1 开始")
        }
        try await bootstrapCookiesIfNeeded()

        var retriedSignature = false
        while true {
            let keys = try await wbiKeys(forceRefresh: retriedSignature)
            let parameters: [String: String] = [
                "search_type": "video",
                "keyword": keyword,
                "page": String(query.page),
                "page_size": String(query.pageSize),
                // 空 order 是综合排序；必须保留在签名参数里。
                "order": "",
                "pubtime_begin_s": "0",
                "pubtime_end_s": "0",
            ]
            let timestamp = Int(clock().timeIntervalSince1970)
            let signed = BilibiliWBI.sign(parameters, imgKey: keys.imgKey, subKey: keys.subKey, timestamp: timestamp)
            let urlString = "\(Self.apiBase)\(Self.searchPath)?\(BilibiliWBI.queryString(signed))"
            guard let url = URL(string: urlString) else { throw PlatformError(.parse, "请求地址无效") }
            do {
                let root = try await requestJSON(url: url, referer: "\(Self.webBase)/")
                return try Self.parseSearch(root, page: query.page, pageSize: query.pageSize)
            } catch let error as PlatformError where !retriedSignature
                && (error.kind == .signature || error.kind == .challenge) {
                // 实测（2026-12-15）：B站对无效/过期的 WBI 签名并不返回业务码，
                // 而是 200 + `code:0` + `v_voucher` —— 看起来和真实风控一模一样。
                // 所以第一次遇到 challenge 时刷新 WBI 密钥重试一次（只多一次 nav +
                // 一次搜索）；仍失败就如实报告风控，不无限重试。
                state.update {
                    $0.cachedKeys = nil
                    $0.keysFetchedAt = nil
                }
                retriedSignature = true
            }
        }
    }

    /// 登录态核验。直接请求 `/x/web-interface/nav`，不把 `-101` 吞成匿名可用。
    public func verifySession() async throws -> Bool {
        guard let url = URL(string: "\(Self.apiBase)\(Self.navPath)") else {
            throw PlatformError(.parse, "请求地址无效")
        }
        do {
            let root = try await requestJSON(url: url, referer: "\(Self.webBase)/", allowAnonymousNav: false)
            guard let data = JSONValue.object(root["data"]) else {
                throw PlatformError(.parse, "B站账号状态响应缺少数据")
            }
            return JSONValue.bool(data["isLogin"]) == true
        } catch let error as PlatformError where error.kind == .loginRequired {
            return false
        }
    }

    // MARK: 公开解析（供测试直接调用）

    /// 解析 `/x/web-interface/wbi/search/type` 响应。
    public static func parseSearch(_ root: [String: Any], page: Int, pageSize: Int) throws -> SearchPage {
        let code = JSONValue.int(root["code"]) ?? Int.min
        if code != 0 {
            throw Self.businessError(code: code, message: JSONValue.string(root["message"]), isSearch: true)
        }
        guard let data = JSONValue.object(root["data"]) else {
            throw PlatformError(.parse)
        }
        if let voucher = JSONValue.string(data["v_voucher"]), !voucher.isEmpty {
            throw PlatformError(.challenge, "B站要求完成安全验证，请稍后再试")
        }
        // 风控时 data 可能只有 `seid` / `page` 而没有 result。
        guard let rawResults = JSONValue.array(data["result"]) else {
            // 空结果时 B站可能省略 result，按 page 与 numResults 判断是否真的空。
            let numResults = JSONValue.int(data["numResults"]) ?? 0
            if numResults == 0 {
                let totalPages = JSONValue.int(data["numPages"]) ?? 0
                return SearchPage(items: [], hasMore: totalPages > page, page: page)
            }
            throw PlatformError(.parse, "B站搜索响应缺少结果列表")
        }

        var items: [SearchItem] = []
        items.reserveCapacity(rawResults.count)
        for (index, raw) in rawResults.enumerated() {
            guard let view = JSONValue.object(raw) else { continue }
            if let item = parseItem(view, rank: index) {
                items.append(item)
            }
        }
        let totalPages = JSONValue.int(data["numPages"]) ?? 0
        let hasMore = totalPages > 0 ? page < totalPages : items.count >= pageSize
        return SearchPage(items: items, hasMore: hasMore, page: page)
    }

    /// 解析单条 B站搜索结果。也兼容详情接口返回的 `View` 形状。
    public static func parseItem(_ view: [String: Any], rank: Int) -> SearchItem? {
        let bvid = JSONValue.string(view["bvid"]) ?? ""
        let aid = JSONValue.string(view["aid"]) ?? JSONValue.string(view["id"]) ?? ""
        let contentID = bvid.isEmpty ? aid : bvid
        guard !contentID.isEmpty else { return nil }

        var title = TextClean.title(JSONValue.string(view["title"]))
        if title.isEmpty {
            title = TextClean.title(JSONValue.string(view["description"]))
        }
        guard !title.isEmpty else { return nil }

        // 搜索结果里作者字段有两种形状：扁平 `author` 字符串，或详情 `owner.name`。
        var author: String?
        if let owner = JSONValue.object(view["owner"]) {
            author = JSONValue.firstString(owner, "name", "uname")
        }
        if author == nil {
            author = JSONValue.string(view["author"]) ?? JSONValue.string(view["uname"])
        }

        let arcurl = JSONValue.string(view["arcurl"])
        var url = "https://www.bilibili.com/video/\(contentID)"
        if let valid = URLSafety.httpsURL(arcurl, allowedHosts: ["bilibili.com", "b23.tv"]) {
            // 搜索结果给的是 http://www.bilibili.com/video/av…；统一升级到 https，
            // 并优先用 bvid 形式的短链。
            if bvid.isEmpty, let path = valid.path.isEmpty ? nil : valid.path {
                url = "https://www.bilibili.com\(path)"
            }
        }

        let cover = ["pic", "cover", "thumbnail"].lazy.compactMap {
            Platform.bilibili.imageURL(JSONValue.string(view[$0]))?.absoluteString
        }.first

        var metrics: [String: Int] = [:]
        if let stat = JSONValue.object(view["stat"]) {
            let mapping: [(String, MetricKey)] = [
                ("view", .viewCount), ("danmaku", .danmakuCount), ("reply", .commentCount),
                ("favorite", .collectCount), ("coin", .coinCount), ("share", .shareCount), ("like", .likeCount),
            ]
            for (source, target) in mapping {
                if let value = JSONValue.int(stat[source]), value > 0 {
                    metrics[target.rawValue] = value
                }
            }
        }
        let flatMapping: [(String, MetricKey)] = [
            ("play", .viewCount), ("video_review", .danmakuCount), ("danmaku", .danmakuCount),
            ("review", .commentCount), ("favorites", .collectCount), ("like", .likeCount),
        ]
        for (source, target) in flatMapping where metrics[target.rawValue] == nil {
            if let value = JSONValue.int(view[source]), value > 0 {
                metrics[target.rawValue] = value
            }
        }

        let published = JSONValue.date(view["pubdate"]) ?? JSONValue.date(view["senddate"])
        let duration = parseDuration(view["duration"])

        return SearchItem(
            platform: .bilibili,
            contentID: contentID,
            contentType: .video,
            title: title,
            snippet: TextClean.snippet(JSONValue.string(view["description"]) ?? JSONValue.string(view["desc"])),
            author: author.map(TextClean.plain),
            url: url,
            coverURL: cover,
            publishedAt: published,
            durationSeconds: duration,
            metrics: metrics,
            rank: rank
        )
    }

    /// 搜索列表的时长是 `m:ss` / `h:mm:ss`；详情接口给的是秒数。
    static func parseDuration(_ value: Any?) -> Int? {
        if let number = JSONValue.int(value) {
            return number > 0 ? number : nil
        }
        guard let text = JSONValue.string(value)?.trimmingCharacters(in: .whitespaces), !text.isEmpty else { return nil }
        if text.allSatisfy(\.isNumber), let seconds = Int(text) {
            return seconds > 0 ? seconds : nil
        }
        let parts = text.split(separator: ":")
        guard parts.count == 2 || parts.count == 3 else { return nil }
        var seconds = 0
        for part in parts {
            guard part.allSatisfy(\.isNumber), let value = Int(part) else { return nil }
            seconds = seconds * 60 + value
        }
        return seconds > 0 ? seconds : nil
    }

    // MARK: WBI 密钥与 Cookie

    private func bootstrapCookiesIfNeeded() async throws {
        if state.get().cookieBootstrapped { return }
        guard let home = URL(string: "\(Self.webBase)/") else { return }
        do {
            let response = try await transport.get(home, headers: Self.browserHeaders(referer: nil))
            guard (200...399).contains(response.status) else {
                throw Self.httpFailure(response.status)
            }
            state.update { $0.cookieBootstrapped = true }
        } catch let error as PlatformError {
            throw error
        } catch {
            throw TransportFailure.platformError(error)
        }
    }

    private func wbiKeys(forceRefresh: Bool) async throws -> (imgKey: String, subKey: String) {
        let cached = state.get().cachedKeys(forceRefresh: forceRefresh, now: clock())
        if let cached { return cached }

        guard let url = URL(string: "\(Self.apiBase)\(Self.navPath)") else {
            throw PlatformError(.parse, "请求地址无效")
        }
        let root = try await requestJSON(url: url, referer: "\(Self.webBase)/", allowAnonymousNav: true)
        guard let data = JSONValue.object(root["data"]),
              let wbi = JSONValue.object(data["wbi_img"]) else {
            throw PlatformError(.signature, "B站 WBI 密钥响应缺少数据")
        }
        let imageURL = JSONValue.string(wbi["img_url"]) ?? ""
        let subURL = JSONValue.string(wbi["sub_url"]) ?? ""
        let imgKey = BilibiliWBI.key(fromURL: imageURL)
        let subKey = BilibiliWBI.key(fromURL: subURL)
        guard !imgKey.isEmpty, !subKey.isEmpty, BilibiliWBI.mixinKey(imgKey: imgKey, subKey: subKey).count == 32 else {
            throw PlatformError(.signature, "B站 WBI 密钥无效")
        }
        let keys = (imgKey: imgKey, subKey: subKey)
        state.update {
            $0.cachedKeys = keys
            $0.keysFetchedAt = clock()
        }
        return keys
    }

    // MARK: 请求

    func comments(for item: SearchItem, cursor: CommentCursor?) async throws -> CommentPage {
        guard let id = BilibiliVideoID(item.contentID), let value = id.queryItem.value else {
            throw PlatformError(.unsupported, "请在原文查看评论")
        }
        let referer = "\(Self.webBase)/video/\(item.contentID)"
        let oid: String
        if let prior = cursor?.videoID {
            oid = prior
        } else if id.queryItem.name == "aid" {
            oid = value
        } else {
            guard let url = URL(string: Self.apiBase + "/x/web-interface/view?bvid=" + value) else {
                throw PlatformError(.parse)
            }
            let info = try await requestJSON(url: url, referer: referer)
            guard let view = JSONValue.object(info["data"]), JSONValue.string(view["bvid"]) == value,
                  let aid = JSONValue.int(view["aid"]), aid > 0 else {
                throw PlatformError(.parse, "无法确认这条视频的评论")
            }
            oid = String(aid)
        }
        try Task.checkCancellation()
        let offset = cursor?.offset ?? "0"
        let path = "/x/v2/reply/main?type=1&oid=\(oid)&mode=3&next=\(offset)&ps=20"
        guard let url = URL(string: Self.apiBase + path) else { throw PlatformError(.parse) }
        let root = try await requestJSON(url: url, referer: referer)
        guard let data = JSONValue.object(root["data"]) else {
            throw PlatformError(.parse, "B站未返回评论列表")
        }
        let paging = JSONValue.object(data["cursor"])
        let isEnd = JSONValue.bool(paging?["is_end"])
        let rows = JSONValue.array(data["replies"])
        guard rows != nil || (isEnd == true && data["replies"] is NSNull) else {
            throw PlatformError(.unsupported, "请在原文查看评论")
        }
        var next: CommentCursor?
        if isEnd == false, let page = JSONValue.int(paging?["next"]), page > 0, String(page) != offset {
            next = CommentCursor(itemID: item.id, offset: String(page), videoID: oid)
        }
        return try CommentPage(rows: rows ?? [], next: next, videoID: oid)
    }

    private static func browserHeaders(referer: String?, cookie: String? = nil) -> [String: String] {
        var headers: [String: String] = [
            "User-Agent": userAgent,
            "Accept": "application/json, text/plain, */*",
            "Accept-Language": "zh-CN,zh;q=0.9",
            "Origin": "https://www.bilibili.com",
        ]
        if let referer { headers["Referer"] = referer }
        if let cookie, !cookie.isEmpty { headers["Cookie"] = cookie }
        return headers
    }

    private func requestJSON(url: URL, referer: String?, allowAnonymousNav: Bool = false) async throws -> [String: Any] {
        let cookie = await session?.cookieHeader(for: .bilibili) ?? ""
        let headers = Self.browserHeaders(referer: referer, cookie: cookie.isEmpty ? nil : cookie)
        let response: HTTPResponse
        do {
            response = try await transport.get(url, headers: headers, timeoutSeconds: 20)
        } catch {
            throw TransportFailure.platformError(error)
        }
        guard (200...299).contains(response.status) else {
            throw Self.httpFailure(response.status)
        }
        let root: [String: Any]
        do {
            root = try JSONValue.jsonObject(from: response.body)
        } catch {
            throw PlatformError(.parse, "B站返回的数据格式错误")
        }
        guard let code = JSONValue.int(root["code"]) else {
            throw PlatformError(.parse, "B站响应缺少业务码")
        }
        if code != 0 {
            let isNav = url.path == Self.navPath
            // 匿名访问 nav 常见 -101，但仍携带可用的 WBI 密钥。
            if allowAnonymousNav && isNav && code == -101,
               let data = JSONValue.object(root["data"]),
               JSONValue.object(data["wbi_img"]) != nil {
                return root
            }
            throw Self.businessError(code: code, message: JSONValue.string(root["message"]), isSearch: url.path == Self.searchPath)
        }
        return root
    }

    static func businessError(code: Int, message: String?, isSearch: Bool) -> PlatformError {
        switch code {
        case -101:
            return PlatformError(.loginRequired, "请先在账号页登录 B站")
        case -352, -412:
            return PlatformError(.challenge, "B站要求完成安全验证，请稍后再试")
        case -509, -799:
            return PlatformError(.rateLimited, "B站暂时限制了访问频率")
        default:
            return PlatformError(.parse, isSearch ? "B站搜索失败，请稍后重试" : "B站暂时无法加载内容")
        }
    }

    static func httpFailure(_ status: Int) -> PlatformError {
        switch status {
        case 401:
            return PlatformError(.loginRequired, "请先在账号页登录 B站")
        case 403, 412:
            return PlatformError(.challenge, "B站要求完成安全验证，请稍后再试")
        case 429:
            return PlatformError(.rateLimited, "B站暂时限制了访问频率")
        default:
            return PlatformError(.network, "B站接口暂不可用，请稍后重试")
        }
    }
}

/// 一次平台搜索的返回：本页结果 + 是否还有下一页。
public struct SearchPage: Sendable, Equatable {
    public let items: [SearchItem]
    public let hasMore: Bool
    public let page: Int
    /// 有些平台（小红书/抖音网页）搜索结果里还带回热搜词或推荐词。
    public let hintWords: [String]

    public init(items: [SearchItem], hasMore: Bool, page: Int, hintWords: [String] = []) {
        self.items = items
        self.hasMore = hasMore
        self.page = page
        self.hintWords = hintWords
    }
}
