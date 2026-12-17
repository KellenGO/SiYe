// 四野 iOS 核心库 —— 网页取数结果的解析与登录状态探测。
//
// 小红书与抖音的搜索走「官方页面内取数」：WKWebView 加载官方页面，注入脚本
// 读取页面已经渲染的内容，脚本只返回一段 JSON 字符串。这里负责把这串 JSON
// 解析成 ``SearchItem`` / ``ReadingDetail``，并保证：
// - 所有 URL 都过平台白名单（脚本已经过滤一次，这里再兜一次，因为脚本跑在
//   页面上下文里，页面被注入或改版时它可能已经不可靠）；
// - 挑战与登录状态映射成 ``FailureKind``，不把「需要验证」显示成「解析失败」；
// - 空结果与失败要分开：页面明确说「没有找到相关」才算空，其它一律失败。

import Foundation

// MARK: - 脚本输出信封

/// 网页脚本统一返回的 JSON 结构。
///
/// `Any` 不能标 Sendable，但它只在解析阶段跨一次线程，之后立即变成值类型，
/// 所以这里用 `@unchecked Sendable` 并写明约束：构造后不得修改 `raw`。
public struct WebScriptEnvelope: @unchecked Sendable {
    public var items: [[String: Any]]
    public var words: [String]
    public var hasMore: Bool
    public var challenge: Bool
    public var loginVisible: Bool
    public var empty: Bool
    public var url: String?
    public var raw: [String: Any]

    public init(json: [String: Any]) {
        raw = json
        items = JSONValue.array(json["items"])?.compactMap { JSONValue.object($0) } ?? []
        words = JSONValue.array(json["words"])?.compactMap { JSONValue.string($0) } ?? []
        hasMore = JSONValue.bool(json["hasMore"]) ?? true
        challenge = JSONValue.bool(json["challenge"]) ?? false
        loginVisible = JSONValue.bool(json["loginVisible"]) ?? false
        empty = JSONValue.bool(json["empty"]) ?? false
        url = JSONValue.string(json["url"])
    }

    /// 从 `evaluateJavaScript` 的返回值解析。WKWebView 会把字符串再包一层引号，
    /// 所以先尝试原样 JSON、再尝试「解一层字符串」。
    public static func decode(scriptResult: String) -> WebScriptEnvelope? {
        let trimmed = scriptResult.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty || trimmed == "null" { return nil }
        if let json = JSONValue.jsonObject(fromMaybeEncoded: trimmed) {
            return WebScriptEnvelope(json: json)
        }
        // WKWebView 返回 `\"{...}\"` 形式：去掉外层转义再试。
        if let unescaped = Self.unescapeJavaScriptString(trimmed),
           let json = JSONValue.jsonObject(fromMaybeEncoded: unescaped) {
            return WebScriptEnvelope(json: json)
        }
        return nil
    }

    static func unescapeJavaScriptString(_ value: String) -> String? {
        var text = value
        if text.hasPrefix("\"") && text.hasSuffix("\"") && text.count >= 2 {
            text = String(text.dropFirst().dropLast())
        }
        guard text.contains("\\") else { return text }
        var out = ""
        var iterator = text.makeIterator()
        var pending: Character?
        while let character = pending ?? iterator.next() {
            pending = nil
            guard character == "\\" else {
                out.append(character)
                continue
            }
            guard let escape = iterator.next() else { break }
            switch escape {
            case "n": out.append("\n")
            case "r": out.append("\r")
            case "t": out.append("\t")
            case "\"": out.append("\"")
            case "'": out.append("'")
            case "\\": out.append("\\")
            case "/": out.append("/")
            case "u":
                var hex = ""
                for _ in 0..<4 {
                    guard let digit = iterator.next() else { break }
                    hex.append(digit)
                }
                if let code = UInt32(hex, radix: 16), let scalar = UnicodeScalar(code) {
                    out.append(Character(scalar))
                }
            default:
                out.append(escape)
            }
        }
        return out
    }
}

// MARK: - 登录状态探测脚本

public enum SessionProbeScripts {
    /// 小红书：兼容 Vue 3 ref (`_rawValue` / `_value` / `value`) 与 userInfo。
    public static let xhs = #"""
    (() => {
      const unwrap = v => v && typeof v === 'object' ? (v._rawValue ?? v._value ?? v.value ?? v) : v;
      const user = unwrap(window.__INITIAL_STATE__?.user);
      const state = unwrap(user?.loggedIn);
      let auth = null;
      if (typeof state === 'boolean') auth = state;
      if (auth === null) {
        const info = unwrap(user?.userInfo);
        const uid = unwrap(info?.userId ?? info?.user_id);
        if (typeof uid === 'string' && uid.length > 0 && unwrap(info?.guest) !== true) auth = true;
      }
      const visible = e => !!e && e.getBoundingClientRect().width > 0 && e.getBoundingClientRect().height > 0;
      if (auth === null && [...document.querySelectorAll('input[placeholder*=手机号],input[type=password]')].some(visible)) auth = false;
      return JSON.stringify({ auth });
    })()
    """#

    /// 抖音：兼容桌面与移动端登录态（/user/MS4w... 跳转或头像 / 登录入口）。
    public static let douyin = #"""
    (() => {
      const visible = e => !!e && e.getBoundingClientRect().width > 0 && e.getBoundingClientRect().height > 0;
      let auth = null;
      if (/^\/user\/MS4w[A-Za-z0-9_-]+/.test(location.pathname)) auth = true;
      if (auth === null && [
        ...document.querySelectorAll('header a[href*="/user/self"] img, a[href*="/user/self"] img, [data-e2e="user-info"] img, [data-e2e="user-avatar"]')
      ].some(visible)) auth = true;
      if (auth === null && [...document.querySelectorAll('input[placeholder*=手机号],input[type=password]')].some(visible)) auth = false;
      if (auth === null) {
        const header = document.querySelector('header');
        if (header && [...header.querySelectorAll('button,a,span')].some(e => visible(e) && e.textContent?.trim() === '登录')) auth = false;
      }
      return JSON.stringify({ auth });
    })()
    """#

    /// 仅小红书与抖音仍需在网页上下文探测登录态；B站与知乎改由原生接口核验。
    public static func script(for platform: Platform) -> String? {
        switch platform {
        case .xhs: xhs
        case .douyin: douyin
        case .bilibili, .zhihu: nil
        }
    }
}

// MARK: - 小红书

public enum XHSWebParser {
    /// 解析搜索结果脚本的输出。
    public static func parseResults(_ envelope: WebScriptEnvelope, page: Int) throws -> SearchPage {
        if envelope.challenge {
            throw PlatformError(.challenge, "小红书要求完成安全验证，请在账号页处理后重试")
        }
        if envelope.loginVisible && envelope.items.isEmpty {
            throw PlatformError(.loginRequired, "请先在账号页登录小红书")
        }
        var items: [SearchItem] = []
        var seen = Set<String>()
        for (rank, row) in envelope.items.enumerated() {
            guard let id = JSONValue.string(row["id"])?.lowercased(),
                  id.count == 24, id.allSatisfy(\.isHexDigit) else { continue }
            guard let rawURL = JSONValue.string(row["url"]),
                  let url = URLSafety.contentURL(rawURL, platform: .xhs),
                  ["explore", "search_result"].contains(url.deletingLastPathComponent().lastPathComponent),
                  url.lastPathComponent.lowercased() == id else { continue }
            let title = TextClean.title(JSONValue.string(row["title"]))
            guard !title.isEmpty else { continue }
            guard seen.insert(id).inserted else { continue }
            let cover = Platform.xhs.imageURL(JSONValue.string(row["thumbnail"]))
            var metrics: [String: Int] = [:]
            if let like = MetricFormatter.parseCount(JSONValue.string(row["metric"])) {
                metrics[MetricKey.likeCount.rawValue] = like.value
            }
            // xsec_token 是访问令牌，只留在 URL 里，不进日志与快照字段。
            items.append(SearchItem(
                platform: .xhs,
                contentID: id,
                contentType: JSONValue.string(row["kind"]) == "video" ? .video : .note,
                title: title,
                snippet: "",
                author: JSONValue.string(row["author"]).map(TextClean.plain),
                url: url.absoluteString,
                coverURL: cover?.absoluteString,
                metrics: metrics,
                rank: rank
            ))
        }
        if items.isEmpty && !envelope.empty && !envelope.hasMore {
            throw PlatformError(.parse, "小红书搜索结果无法解析")
        }
        return SearchPage(items: items, hasMore: !items.isEmpty && envelope.hasMore, page: page)
    }

    /// 解析笔记详情脚本的输出，转成可渲染正文。
    public static func parseNoteDetail(_ envelope: WebScriptEnvelope, item: SearchItem) throws -> ReadingDetail {
        if envelope.challenge {
            throw PlatformError(.challenge, "小红书要求完成安全验证，请在账号页处理后重试")
        }
        if envelope.loginVisible {
            throw PlatformError(.loginRequired, "请先在账号页登录小红书")
        }
        let limited = JSONValue.bool(envelope.raw["limited"]) ?? true
        guard JSONValue.bool(envelope.raw["complete"]) ?? false else {
            throw PlatformError(.unsupported, "小红书这篇笔记的正文未在页面中出现，请前往官方页面查看")
        }
        guard item.platform == .xhs,
              JSONValue.string(envelope.raw["id"])?.lowercased() == item.contentID.lowercased() else {
            throw PlatformError(.parse, "笔记与所选内容不一致")
        }
        guard !limited else { throw PlatformError(.unsupported, "笔记内容受限，请在官方页面查看") }
        let title = TextClean.title(JSONValue.string(envelope.raw["title"])) 
        let description = TextClean.plainPreservingLines(JSONValue.string(envelope.raw["description"]))
        let kind = (JSONValue.string(envelope.raw["kind"]) ?? "normal").lowercased()
        var blocks: [ReadingBlock] = []
        // 正文按换行切段落；小红书的 desc 里就是用换行分段。
        for paragraph in description.split(separator: "\n", omittingEmptySubsequences: true) {
            let text = paragraph.trimmingCharacters(in: .whitespaces)
            if !text.isEmpty { blocks.append(.paragraph(text)) }
        }
        var imageURLs: [String] = []
        for row in JSONValue.array(envelope.raw["images"])?.compactMap({ JSONValue.object($0) }) ?? [] {
            if let url = Platform.xhs.imageURL(JSONValue.string(row["url"])),
               imageURLs.count < 30, !imageURLs.contains(url.absoluteString) {
                imageURLs.append(url.absoluteString)
            }
        }
        for urlString in imageURLs.prefix(30) {
            blocks.append(.image(url: urlString, caption: nil))
        }
        // 已核对笔记编号和访问状态。纯视频可以没有介绍和封面。
        if kind == "video" {
            blocks.append(.notice("视频可在小红书官方页面观看"))
        }
        guard !blocks.isEmpty else {
            throw PlatformError(.unsupported, "小红书未返回可读取的正文，请前往官方页面查看")
        }

        var metrics: [String: Int] = [:]
        if let stats = JSONValue.object(envelope.raw["stats"]) {
            for (key, metric) in [("likes", MetricKey.likeCount), ("favorites", MetricKey.collectCount),
                                  ("comments", MetricKey.commentCount), ("shares", MetricKey.shareCount)] {
                if let value = JSONValue.int(stats[key]), value >= 0 {
                    metrics[metric.rawValue] = value
                }
            }
        }

        var enriched = item
        if kind == "video" { enriched.contentType = .video }
        if enriched.coverURL == nil { enriched.coverURL = imageURLs.first }
        if !title.isEmpty { enriched.title = title }
        // 正文摘要取描述的前 200 字，仅用于收藏列表预览；`blocks` 才是正文。
        if !description.isEmpty { enriched.snippet = String(description.prefix(200)) }
        if let published = JSONValue.date(envelope.raw["publishedAt"]) {
            enriched.publishedAt = published
        }
        if let author = JSONValue.string(envelope.raw["author"]).map(TextClean.plain), !author.isEmpty {
            enriched.author = author
        }
        if !metrics.isEmpty { enriched.metrics.merge(metrics) { _, latest in latest } }

        let avatar = URLSafety.httpsURL(JSONValue.string(envelope.raw["avatar"]), allowedHosts: ["xhscdn.com"])?.absoluteString
        return ReadingDetail(
            item: enriched,
            blocks: blocks,
            imageURLs: imageURLs,
            authorAvatarURL: avatar,
            limited: limited,
            notice: nil,
            source: .detail
        )
    }
}

// MARK: - 抖音

public enum DouyinWebParser {
    public static let mediaHosts = ["douyinvod.com", "douyin.com", "douyinpic.com", "douyinstatic.com", "byteimg.com"]

    /// 解析搜索结果脚本的输出。
    public static func parseResults(_ envelope: WebScriptEnvelope, page: Int) throws -> SearchPage {
        if envelope.challenge {
            throw PlatformError(.challenge, "抖音要求完成安全验证，请在账号页处理后重试")
        }
        if envelope.loginVisible && envelope.items.isEmpty {
            throw PlatformError(.loginRequired, "请先在账号页登录抖音")
        }
        var items: [SearchItem] = []
        var seen = Set<String>()
        for (rank, row) in envelope.items.enumerated() {
            guard let id = JSONValue.string(row["id"]), (8...24).contains(id.count), id.allSatisfy({ $0.isASCII && $0.isNumber }) else { continue }
            let title = TextClean.title(JSONValue.string(row["title"]))
            guard !title.isEmpty else { continue }
            guard seen.insert(id).inserted else { continue }
            var metrics: [String: Int] = [:]
            if let like = MetricFormatter.parseCount(JSONValue.string(row["metric"])) {
                metrics[MetricKey.likeCount.rawValue] = like.value
            }
            let cover = Platform.douyin.imageURL(JSONValue.string(row["thumbnail"]))
            let isGallery = JSONValue.string(row["kind"]) == "note"
            let route = isGallery ? "note" : "video"
            items.append(SearchItem(
                platform: .douyin,
                contentID: id,
                contentType: isGallery ? .note : .video,
                title: title,
                snippet: "",
                author: JSONValue.string(row["author"]).map(TextClean.plain),
                url: "https://www.douyin.com/\(route)/\(id)",
                coverURL: cover?.absoluteString,
                metrics: metrics,
                rank: rank
            ))
        }
        if items.isEmpty && !envelope.empty && !envelope.hasMore {
            throw PlatformError(.parse, "抖音搜索结果无法解析")
        }
        return SearchPage(items: items, hasMore: !items.isEmpty && envelope.hasMore, page: page)
    }

    /// 解析视频详情脚本的输出。**只给文字与封面**，不提供播放地址：
    /// 抖音的播放地址是签名 URL 且随时失效，移动端直接播会频繁失败，
    /// 与桌面端「去原文观看」的结论一致。
    public static func parseVideoDetail(_ envelope: WebScriptEnvelope, item: SearchItem) throws -> ReadingDetail {
        if envelope.challenge {
            throw PlatformError(.challenge, "抖音要求完成安全验证，请在账号页处理后重试")
        }
        if envelope.loginVisible {
            throw PlatformError(.loginRequired, "请先在账号页登录抖音")
        }
        guard JSONValue.bool(envelope.raw["complete"]) ?? false,
              let data = JSONValue.object(envelope.raw["data"]) else {
            throw PlatformError(.unsupported, "抖音页面未返回视频详情，请前往官方页面查看")
        }
        guard item.platform == .douyin, JSONValue.string(envelope.raw["id"]) == item.contentID,
              JSONValue.string(data["aweme_id"]) == item.contentID else {
            throw PlatformError(.parse, "视频与所选内容不一致")
        }
        let description = TextClean.plainPreservingLines(JSONValue.string(data["desc"]))
        var blocks: [ReadingBlock] = []
        for paragraph in description.split(separator: "\n", omittingEmptySubsequences: true) {
            let text = paragraph.trimmingCharacters(in: .whitespaces)
            if !text.isEmpty { blocks.append(.paragraph(text)) }
        }
        var imageURLs: [String] = []
        func appendImage(_ value: Any?) {
            guard imageURLs.count < 31, let row = JSONValue.object(value),
                  let addresses = JSONValue.array(row["url_list"]) else { return }
            for address in addresses {
                guard let url = Platform.douyin.imageURL(JSONValue.string(address)) else { continue }
                if !imageURLs.contains(url.absoluteString) { imageURLs.append(url.absoluteString) }
                return
            }
        }
        appendImage(JSONValue.object(data["video"])?["cover"])
        for image in JSONValue.array(data["images"]) ?? [] { appendImage(image) }
        for url in imageURLs { blocks.append(.image(url: url, caption: nil)) }
        guard !blocks.isEmpty else {
            throw PlatformError(.unsupported, "抖音没有返回可读内容，请前往官方页面查看")
        }
        if item.contentType == .video { blocks.append(.notice("视频可在抖音官方页面观看")) }

        var metrics: [String: Int] = [:]
        if let statistics = JSONValue.object(data["statistics"]) {
            let mapping: [(String, MetricKey)] = [
                ("digg_count", .likeCount), ("comment_count", .commentCount),
                ("collect_count", .collectCount), ("share_count", .shareCount),
                ("play_count", .viewCount),
            ]
            for (source, target) in mapping {
                if let value = JSONValue.int(statistics[source]), value >= 0 {
                    metrics[target.rawValue] = value
                }
            }
        }

        var enriched = item
        if enriched.coverURL == nil { enriched.coverURL = imageURLs.first }
        // 抖音没有独立标题：desc 的第一行当标题，整段作为预览。
        if !description.isEmpty {
            let firstLine = description.split(separator: "\n", omittingEmptySubsequences: true)
                .first.map { String($0).trimmingCharacters(in: .whitespaces) } ?? ""
            if !firstLine.isEmpty { enriched.title = String(firstLine.prefix(80)) }
            enriched.snippet = String(description.prefix(200))
        }
        if let author = JSONValue.string(data["author"]).map(TextClean.plain), !author.isEmpty {
            enriched.author = author
        }
        if let published = JSONValue.date(data["create_time"]) {
            enriched.publishedAt = published
        }
        if !metrics.isEmpty { enriched.metrics.merge(metrics) { _, latest in latest } }

        return ReadingDetail(
            item: enriched,
            blocks: blocks,
            imageURLs: imageURLs,
            limited: false,
            notice: nil,
            source: .detail
        )
    }
}

/// 官方页面地址（搜索 / 登录跳转）。纯函数，便于测试与复用。
public enum OfficialPageURLs {
    /// 仅重建一次官方 GET 导航。原 HTTP 请求及其请求头、正文都不发送。
    public static func xhsHTTPSRetry(_ url: URL?, method: String?, alreadyRetried: Bool) -> URL? {
        guard !alreadyRetried, method == "GET", let url,
              var parts = URLComponents(url: url, resolvingAgainstBaseURL: false),
              parts.scheme?.lowercased() == "http", parts.port == nil || parts.port == 80,
              parts.user == nil, parts.password == nil else { return nil }
        parts.scheme = "https"
        parts.port = nil
        return URLSafety.contentURL(parts.url?.absoluteString, platform: .xhs)
    }

    /// 只输出固定类别，不记录主机、路径或查询参数。
    public static func xhsPageKind(_ url: URL) -> String {
        guard URLSafety.contentURL(url.absoluteString, platform: .xhs) != nil else { return "rejected" }
        if isLoginRedirect(url, platform: .xhs) { return "login" }
        let route = url.pathComponents.dropFirst().first?.lowercased()
        if route == "search_result" { return "search" }
        if ["verify", "captcha", "challenge"].contains(route ?? "")
            || url.host?.lowercased() == "verify.xiaohongshu.com" { return "challenge" }
        return "other"
    }

    /// 小红书搜索遇到非官方主框架跳转时只取消跳转。只返回固定分类，不泄露目标地址。
    public static func blockedSearchTarget(_ url: URL?, platform: Platform) -> String? {
        guard platform == .xhs else { return nil }
        guard let url else { return "missing" }
        guard URLSafety.contentURL(url.absoluteString, platform: platform) == nil else { return nil }
        switch url.scheme?.lowercased() {
        case "https": return "rejected-https"
        case "http": return "http"
        case "about": return "about"
        case "xhsdiscover", "xiaohongshu": return "app"
        default: return "other"
        }
    }

    /// 官方搜索页。小红书与抖音的网页搜索入口；B站/知乎走原生请求，返回 nil。
    public static func searchURL(platform: Platform, keyword: String) -> URL? {
        let trimmed = keyword.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty,
              let encoded = trimmed.addingPercentEncoding(withAllowedCharacters: .alphanumerics) else {
            return nil
        }
        switch platform {
        case .xhs:
            // `source=web_explore_feed` 是网页端默认来源标记。
            return URL(string: "https://www.xiaohongshu.com/search_result?keyword=\(encoded)&source=web_explore_feed")
        case .douyin:
            return URL(string: "https://www.douyin.com/search/\(encoded)?type=video")
        case .bilibili, .zhihu:
            return nil
        }
    }

    /// 判断官方页面是否被重定向到了登录/验证页（此时结果一定是空的）。
    public static func isLoginRedirect(_ url: URL, platform: Platform) -> Bool {
        guard URLSafety.contentURL(url.absoluteString, platform: platform) != nil else { return false }
        let names: Set<String> = ["login", "passport", "signin"]
        let host = url.host?.lowercased().components(separatedBy: ".").first ?? ""
        let route = url.pathComponents.dropFirst().first?.lowercased() ?? ""
        return names.contains(host) || names.contains(route)
    }

    /// 网站可能把搜索页重定向到首页。首页推荐内容不可当作搜索结果。
    public static func matchesSearch(_ url: URL, platform: Platform, keyword: String) -> Bool {
        guard URLSafety.contentURL(url.absoluteString, platform: platform) != nil,
              let components = URLComponents(url: url, resolvingAgainstBaseURL: false) else { return false }
        let keyword = keyword.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !keyword.isEmpty else { return false }
        switch platform {
        case .xhs:
            guard url.path == "/search_result" else { return false }
            let terms = components.queryItems?.filter { $0.name == "keyword" } ?? []
            return terms.count == 1 && terms.first?.value == keyword
        case .douyin:
            let parts = components.percentEncodedPath.split(separator: "/")
            return parts.count == 2 && parts[0] == "search" && parts[1].removingPercentEncoding == keyword
        case .bilibili, .zhihu:
            return false
        }
    }
}

/// 网页先渲染外壳，再填入数据。nil 表示仍需等待，只有明确的空态才算没有结果。
public enum OfficialPageResponse {
    public static func search(
        _ envelope: WebScriptEnvelope, at url: URL, platform: Platform, keyword: String, page: Int
    ) throws -> SearchPage? {
        try validate(envelope, at: url, platform: platform, requiresLogin: envelope.items.isEmpty)
        guard OfficialPageURLs.matchesSearch(url, platform: platform, keyword: keyword) else { return nil }
        if let origin = envelope.url {
            guard let location = URL(string: origin),
                  OfficialPageURLs.matchesSearch(location, platform: platform, keyword: keyword) else { return nil }
        }
        if envelope.items.isEmpty {
            return envelope.empty ? SearchPage(items: [], hasMore: false, page: page) : nil
        }
        let parsed: SearchPage
        switch platform {
        case .xhs: parsed = try XHSWebParser.parseResults(envelope, page: page)
        case .douyin: parsed = try DouyinWebParser.parseResults(envelope, page: page)
        case .bilibili, .zhihu: throw PlatformError(.unsupported)
        }
        return parsed.items.isEmpty ? nil : parsed
    }

    public static func detail(
        _ envelope: WebScriptEnvelope, at url: URL, item: SearchItem
    ) throws -> ReadingDetail? {
        try validate(envelope, at: url, platform: item.platform, requiresLogin: true)
        guard JSONValue.bool(envelope.raw["complete"]) == true,
              url.lastPathComponent.lowercased() == item.contentID.lowercased() else { return nil }
        switch item.platform {
        case .xhs: return try XHSWebParser.parseNoteDetail(envelope, item: item)
        case .douyin: return try DouyinWebParser.parseVideoDetail(envelope, item: item)
        case .bilibili, .zhihu: throw PlatformError(.unsupported)
        }
    }

    public static func comments(
        _ envelope: WebScriptEnvelope, at url: URL, item: SearchItem
    ) throws -> CommentPage? {
        try validate(envelope, at: url, platform: item.platform, requiresLogin: envelope.items.isEmpty)
        guard item.platform == .xhs || item.platform == .douyin,
              let reported = envelope.url.flatMap({ URL(string: $0) }),
              URLSafety.contentURL(reported.absoluteString, platform: item.platform) != nil,
              let identity = JSONValue.string(envelope.raw["id"]),
              identity.lowercased() == item.contentID.lowercased() else { return nil }
        let prefixes = item.platform == .xhs ? ["/explore", "/search_result", "/discovery/item"] : ["/video", "/note"]
        for address in [url, reported] {
            guard prefixes.contains(where: { address.path == $0 + "/" + identity || address.path == $0 + "/" + identity + "/" }),
                  address.lastPathComponent.lowercased() == identity.lowercased() else { return nil }
        }
        guard !envelope.items.isEmpty || envelope.empty else { return nil }
        return try CommentPage(rows: envelope.items, visibleOnly: true)
    }

    private static func validate(
        _ envelope: WebScriptEnvelope, at url: URL, platform: Platform, requiresLogin: Bool
    ) throws {
        guard URLSafety.contentURL(url.absoluteString, platform: platform) != nil else {
            throw PlatformError(.unsupported, "已离开官方页面")
        }
        if envelope.challenge { throw PlatformError(.challenge) }
        if (requiresLogin && envelope.loginVisible) || OfficialPageURLs.isLoginRedirect(url, platform: platform) {
            throw PlatformError(.loginRequired, "请在账号页登录\(platform.displayName)")
        }
    }
}
