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
    /// B站：直接问 nav 接口（页面内 fetch 自带 cookie）。
    public static let bilibili = #"""
    (() => {
      if (!window.__siyeAuthAt || Date.now() - window.__siyeAuthAt > 5000) {
        window.__siyeAuthAt = Date.now();
        fetch('https://api.bilibili.com/x/web-interface/nav', { credentials: 'include' })
          .then(async r => {
            if (!r.ok) return;
            try {
              const j = await r.json();
              if (typeof j?.data?.isLogin === 'boolean') window.__siyeAuth = j.data.isLogin;
              if (typeof j?.data?.uname === 'string') window.__siyeName = j.data.uname;
            } catch (_) {}
          }).catch(() => {});
      }
      return JSON.stringify({ auth: window.__siyeAuth ?? null, name: window.__siyeName ?? null });
    })()
    """#

    /// 知乎：问 `/api/v4/me`。页面内的请求不需要 x-zse-96（同源会话）。
    public static let zhihu = #"""
    (() => {
      if (!window.__siyeAuthAt || Date.now() - window.__siyeAuthAt > 5000) {
        window.__siyeAuthAt = Date.now();
        fetch('https://www.zhihu.com/api/v4/me', { credentials: 'include' })
          .then(async r => {
            if (r.status === 401) { window.__siyeAuth = false; return; }
            if (!r.ok) return;
            try {
              const j = await r.json();
              if (j && j.id && j.name) { window.__siyeAuth = true; window.__siyeName = j.name; }
              else if (j && (j.error || j.message)) { window.__siyeAuth = false; }
            } catch (_) {}
          }).catch(() => {});
      }
      return JSON.stringify({ auth: window.__siyeAuth ?? null, name: window.__siyeName ?? null });
    })()
    """#

    /// 小红书：读 `__INITIAL_STATE__.user.loggedIn`。
    public static let xhs = #"""
    (() => {
      const unwrap = v => v && typeof v === 'object' && Object.prototype.hasOwnProperty.call(v, 'value') ? v.value : v;
      const state = unwrap(window.__INITIAL_STATE__?.user?.loggedIn);
      let auth = null;
      if (typeof state === 'boolean') auth = state;
      const visible = e => !!e && e.getBoundingClientRect().width > 0 && e.getBoundingClientRect().height > 0;
      if (auth === null && [...document.querySelectorAll('input[placeholder*=手机号],input[type=password]')].some(visible)) auth = false;
      return JSON.stringify({ auth });
    })()
    """#

    /// 抖音：桌面版登录后头像会链到 `/user/self`。
    public static let douyin = #"""
    (() => {
      const visible = e => !!e && e.getBoundingClientRect().width > 0 && e.getBoundingClientRect().height > 0;
      let auth = null;
      if ([...document.querySelectorAll('header a[href*="/user/self"] img')].some(visible)) auth = true;
      if (auth === null && [...document.querySelectorAll('input[placeholder*=手机号],input[type=password]')].some(visible)) auth = false;
      if (auth === null) {
        const header = document.querySelector('header');
        if (header && [...header.querySelectorAll('button,a,span')].some(e => visible(e) && e.textContent?.trim() === '登录')) auth = false;
      }
      return JSON.stringify({ auth });
    })()
    """#

    public static func script(for platform: Platform) -> String {
        switch platform {
        case .bilibili: bilibili
        case .zhihu: zhihu
        case .xhs: xhs
        case .douyin: douyin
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
                  let url = URLSafety.httpsURL(rawURL, allowedHosts: ["xiaohongshu.com"]) else { continue }
            let title = TextClean.title(JSONValue.string(row["title"]))
            guard !title.isEmpty else { continue }
            guard seen.insert(id).inserted else { continue }
            let cover = URLSafety.httpsURL(JSONValue.string(row["thumbnail"]), allowedHosts: ["xhscdn.com"])
            var metrics: [String: Int] = [:]
            if let like = MetricFormatter.parseCount(JSONValue.string(row["metric"])) {
                metrics[MetricKey.likeCount.rawValue] = like.value
            }
            // xsec_token 是访问令牌，只留在 URL 里，不进日志与快照字段。
            items.append(SearchItem(
                platform: .xhs,
                contentID: id,
                contentType: .note,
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
        return SearchPage(items: items, hasMore: envelope.hasMore, page: page)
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
        let title = TextClean.title(JSONValue.string(envelope.raw["title"])) 
        let description = TextClean.plainPreservingLines(JSONValue.string(envelope.raw["description"]))
        let kind = (JSONValue.string(envelope.raw["kind"]) ?? "normal").lowercased()
        var blocks: [ReadingBlock] = []
        if !title.isEmpty { blocks.append(.heading(level: 2, text: title)) }
        // 正文按换行切段落；小红书的 desc 里就是用换行分段。
        for paragraph in description.split(separator: "\n", omittingEmptySubsequences: true) {
            let text = paragraph.trimmingCharacters(in: .whitespaces)
            if !text.isEmpty { blocks.append(.paragraph(text)) }
        }
        var imageURLs: [String] = []
        for row in JSONValue.array(envelope.raw["images"])?.compactMap({ JSONValue.object($0) }) ?? [] {
            if let raw = JSONValue.string(row["url"]),
               let url = URLSafety.httpsURL(raw, allowedHosts: ["xhscdn.com"]) {
                imageURLs.append(url.absoluteString)
            }
        }
        for urlString in imageURLs.prefix(30) {
            blocks.append(.image(url: urlString, caption: nil))
        }
        if kind == "video" {
            blocks.append(.notice("这是视频笔记，站内只显示封面与介绍；播放请前往小红书官方页面"))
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
        if !title.isEmpty { enriched.title = title }
        // 正文摘要取描述的前 200 字，仅用于收藏列表预览；`blocks` 才是正文。
        if !description.isEmpty { enriched.snippet = String(description.prefix(200)) }
        if let published = JSONValue.date(envelope.raw["publishedAt"]) {
            enriched.publishedAt = published
        }
        if let author = JSONValue.string(envelope.raw["author"]).map(TextClean.plain), !author.isEmpty {
            enriched.author = author
        }
        if !metrics.isEmpty { enriched.metrics.merge(metrics) { current, _ in current } }

        let avatar = URLSafety.httpsURL(JSONValue.string(envelope.raw["avatar"]), allowedHosts: ["xhscdn.com"])?.absoluteString
        return ReadingDetail(
            item: enriched,
            blocks: blocks,
            imageURLs: imageURLs,
            authorAvatarURL: avatar,
            limited: limited,
            notice: JSONValue.string(envelope.raw["notice"]),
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
            guard let id = JSONValue.string(row["id"]), id.count >= 8, id.allSatisfy(\.isNumber) else { continue }
            let title = TextClean.title(JSONValue.string(row["title"]))
            guard !title.isEmpty else { continue }
            guard seen.insert(id).inserted else { continue }
            var metrics: [String: Int] = [:]
            if let like = MetricFormatter.parseCount(JSONValue.string(row["metric"])) {
                metrics[MetricKey.likeCount.rawValue] = like.value
            }
            let cover = URLSafety.httpsURL(JSONValue.string(row["thumbnail"]), allowedHosts: mediaHosts)
            items.append(SearchItem(
                platform: .douyin,
                contentID: id,
                contentType: .video,
                title: title,
                snippet: "",
                author: JSONValue.string(row["author"]).map(TextClean.plain),
                url: "https://www.douyin.com/video/\(id)",
                coverURL: cover?.absoluteString,
                metrics: metrics,
                rank: rank
            ))
        }
        if items.isEmpty && !envelope.empty && !envelope.hasMore {
            throw PlatformError(.parse, "抖音搜索结果无法解析")
        }
        return SearchPage(items: items, hasMore: envelope.hasMore, page: page)
    }

    /// 解析视频详情脚本的输出。**只给文字与封面**，不提供播放地址：
    /// 抖音的播放地址是签名 URL 且随时失效，移动端直接播会频繁失败，
    /// 与桌面端「去原文观看」的结论一致。
    public static func parseVideoDetail(_ envelope: WebScriptEnvelope, item: SearchItem) throws -> ReadingDetail {
        if envelope.challenge {
            throw PlatformError(.challenge, "抖音要求完成安全验证，请在账号页处理后重试")
        }
        guard JSONValue.bool(envelope.raw["complete"]) ?? false,
              let data = JSONValue.object(envelope.raw["data"]) else {
            let notice = JSONValue.string(envelope.raw["notice"]) ?? "抖音页面未返回这条视频的正文，请前往官方页面查看"
            throw PlatformError(.unsupported, notice)
        }
        let description = TextClean.plainPreservingLines(JSONValue.string(data["desc"]))
        var blocks: [ReadingBlock] = []
        for paragraph in description.split(separator: "\n", omittingEmptySubsequences: true) {
            let text = paragraph.trimmingCharacters(in: .whitespaces)
            if !text.isEmpty { blocks.append(.paragraph(text)) }
        }
        var imageURLs: [String] = []
        if let images = JSONValue.array(data["images"]) {
            for row in images.compactMap({ JSONValue.object($0) }) {
                guard let addresses = JSONValue.object(row["url_list"]),
                      let first = JSONValue.array(addresses["url_list"])?.compactMap({ JSONValue.string($0) }).first,
                      let url = URLSafety.httpsURL(first, allowedHosts: mediaHosts) else { continue }
                imageURLs.append(url.absoluteString)
            }
        }
        if let video = JSONValue.object(data["video"]),
           let cover = JSONValue.object(video["cover"]),
           let coverURL = JSONValue.array(cover["url_list"])?.compactMap({ JSONValue.string($0) }).first,
           let url = URLSafety.httpsURL(coverURL, allowedHosts: mediaHosts) {
            imageURLs.insert(url.absoluteString, at: 0)
        }
        for urlString in imageURLs.prefix(31) {
            blocks.append(.image(url: urlString, caption: nil))
        }
        blocks.append(.notice("抖音视频请在官方 App 或网页中播放；这里显示的是封面与文字介绍"))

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
        if !metrics.isEmpty { enriched.metrics.merge(metrics) { current, _ in current } }

        guard !blocks.isEmpty else {
            throw PlatformError(.unsupported, "抖音这篇内容没有可读取的正文，请前往官方页面查看")
        }
        return ReadingDetail(
            item: enriched,
            blocks: blocks,
            imageURLs: imageURLs,
            limited: false,
            notice: "文本来自抖音官方页面；视频播放请前往抖音",
            source: .detail
        )
    }
}

/// 官方页面地址（搜索 / 登录跳转）。纯函数，便于测试与复用。
public enum OfficialPageURLs {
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
        let path = url.path.lowercased()
        switch platform {
        case .xhs, .douyin:
            return path.contains("login") || path.contains("passport") || path.contains("signin")
        case .bilibili, .zhihu:
            return false
        }
    }
}
