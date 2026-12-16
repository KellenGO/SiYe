// 四野 iOS 核心库 —— 知乎搜索适配器。
//
// 与 B站同类：签名是纯函数（x-zse-96），可以原生 HTTP 请求，不依赖网页。
// 唯一前提是**必须登录**：x-zse-96 的输入包含 cookie 里的 `d_c0`，
// 而且知乎搜索接口匿名一律 403。所以这里在缺 cookie 时直接抛 loginRequired，
// 而不是发一个注定失败的请求。
//
// 知乎响应结构最容易踩的两个坑：
// 1. `data[].object` 里混着问题、话题、用户卡片，只有 answer/article/zvideo 能用；
// 2. `answer_count=0` 是「未提供总量」的占位，不是真实 0 —— 不能显示成 0。

import Foundation

public struct ZhihuSearchQuery: Sendable {
    public var keyword: String
    public var page: Int
    public var pageSize: Int

    public init(keyword: String, page: Int = 1, pageSize: Int = 20) {
        self.keyword = keyword
        self.page = page
        self.pageSize = pageSize
    }
}

public final class ZhihuAdapter: @unchecked Sendable {
    public static let baseURL = "https://www.zhihu.com"
    public static let articleBaseURL = "https://zhuanlan.zhihu.com"
    public static let searchPath = "/api/v4/search_v3"
    public static let mePath = "/api/v4/me"

    /// 知乎搜索只接受这三种内容对象。
    public static let supportedTypes: Set<String> = ["answer", "article", "zvideo"]

    let transport: any HTTPTransport
    let cookies: @Sendable () async -> String
    let clock: @Sendable () -> Date

    public init(
        transport: any HTTPTransport,
        cookies: @escaping @Sendable () async -> String,
        clock: @escaping @Sendable () -> Date = { Date() }
    ) {
        self.transport = transport
        self.cookies = cookies
        self.clock = clock
    }

    /// 读取任意知乎接口 JSON（详情、评论等）。走与搜索相同的签名、Cookie 与错误分类。
    public func fetchSignedJSON(path: String) async throws -> [String: Any] {
        try await requestJSON(path: path)
    }

    // MARK: 搜索

    public func search(
        _ query: ZhihuSearchQuery,
        onBody: (@Sendable (SearchItem, String?) -> Void)? = nil
    ) async throws -> SearchPage {
        let keyword = query.keyword.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !keyword.isEmpty else { throw PlatformError(.parse, "搜索词不能为空") }
        let pageSize = max(1, min(query.pageSize, 20))
        let offset = max(0, (max(1, query.page) - 1) * pageSize)

        let parameters: [(String, String)] = [
            ("gk_version", "gz-gaokao"),
            ("t", "general"),
            ("q", keyword),
            ("correction", "1"),
            ("offset", String(offset)),
            ("limit", String(pageSize)),
            ("filter_fields", ""),
            ("lc_idx", String(offset)),
            ("show_all_topics", "0"),
            ("search_source", "Filter"),
            ("time_interval", ""),
            ("sort", ""),
            ("vertical", ""),
        ]
        let queryString = parameters
            .map { "\(Self.formEncode($0.0))=\(Self.formEncode($0.1))" }
            .joined(separator: "&")
        let path = "\(Self.searchPath)?\(queryString)"
        let root = try await requestJSON(path: path)
        guard let data = JSONValue.array(root["data"]) else {
            throw PlatformError(.parse, "知乎搜索响应缺少 data")
        }
        let items = try Self.parseSearchItems(data)
        // rank 是未过滤前的原始索引，只复用同一条搜索结果明确给出的正文。
        if let onBody {
            for item in items where item.contentType == .answer || item.contentType == .article {
                guard let row = JSONValue.object(data[item.rank]) else { continue }
                let source = JSONValue.object(row["object"]) ?? row
                let available = !ReadingService.isExplicitlyDenied(source) && !ReadingService.isLimited(source)
                onBody(item, available ? source["content"] as? String : nil)
            }
        }
        let hasMore: Bool
        if let paging = JSONValue.object(root["paging"]) {
            hasMore = JSONValue.bool(paging["is_end"]).map { !$0 } ?? false
        } else {
            hasMore = items.count >= pageSize
        }
        return SearchPage(items: items, hasMore: hasMore, page: query.page)
    }

    /// 登录态探测。用于账号页与搜索前置检查。
    public func verifySession() async throws -> Bool {
        let path = "\(Self.mePath)?include=email%2Cis_active%2Cis_bind_phone"
        let root = try await requestJSON(path: path)
        if Self.isExplicitlyUnauthenticated(root) {
            throw PlatformError(.loginRequired, "知乎会话未登录或已失效")
        }
        guard root["uid"] != nil || root["name"] != nil else {
            throw PlatformError(.parse, "知乎当前用户响应缺少 uid/name")
        }
        let uid = JSONValue.string(root["uid"])?.trimmingCharacters(in: .whitespaces) ?? ""
        let name = JSONValue.string(root["name"])?.trimmingCharacters(in: .whitespaces) ?? ""
        if uid.isEmpty || name.isEmpty {
            throw PlatformError(.loginRequired, "知乎会话未登录或已失效")
        }
        return true
    }

    static func isExplicitlyUnauthenticated(_ root: [String: Any]) -> Bool {
        for field in ["is_login", "is_authenticated", "logged_in"] {
            guard let raw = root[field], !(raw is NSNull) else { continue }
            if let flag = JSONValue.bool(raw), flag == false { return true }
            if let text = raw as? String, ["false", "0", "anonymous", "未登录"].contains(text.lowercased()) {
                return true
            }
        }
        if let error = JSONValue.object(root["error"]) {
            let code = JSONValue.int(error["code"]) ?? 0
            if code == 401 || code == 100 { return true }
        }
        return false
    }

    // MARK: 公开解析

    /// 只使用搜索响应内公开的图片，不为每张卡片单独请求详情。
    private static func searchCover(_ row: [String: Any]) -> String? {
        for key in ["thumbnail", "thumbnail_url", "title_image", "image_url", "cover_url", "cover"] {
            let raw = JSONValue.object(row[key]).flatMap { JSONValue.firstString($0, "url", "src") }
                ?? JSONValue.string(row[key])
            if let url = Platform.zhihu.imageURL(raw) { return url.absoluteString }
        }
        guard !ReadingService.isExplicitlyDenied(row), !ReadingService.isLimited(row),
              let html = row["content"] as? String else { return nil }
        let beginning = String(html.prefix(8192))
        guard beginning.range(of: "<img", options: .caseInsensitive) != nil else { return nil }
        let parsed = ReadingHTMLParser.parse(beginning)
        return parsed.limited ? nil : parsed.images.first
    }

    /// 解析 `data[]`：跳过问题/话题/用户卡片，只保留回答、文章、视频。
    public static func parseSearchItems(_ data: [Any]) throws -> [SearchItem] {
        var items: [SearchItem] = []
        var seen = Set<String>()
        var supportedCount = 0
        for (index, entry) in data.enumerated() {
            guard let wrapper = JSONValue.object(entry) else { continue }
            let objectValue = JSONValue.object(wrapper["object"]) ?? wrapper
            var type = (JSONValue.string(objectValue["type"])
                ?? JSONValue.string(wrapper["type"]) ?? "").lowercased()
            if type == "search_result" {
                type = (JSONValue.string(objectValue["object_type"]) ?? "").lowercased()
            }
            guard supportedTypes.contains(type) else { continue }
            supportedCount += 1

            guard let id = JSONValue.firstString(objectValue, "id", "answer_id", "article_id", "question_id") else {
                continue
            }
            let question = JSONValue.object(objectValue["question"])
            var title = TextClean.title(JSONValue.firstString(objectValue, "title", "name"))
            if title.isEmpty, let question {
                title = TextClean.title(JSONValue.firstString(question, "title", "name"))
            }
            guard !title.isEmpty else { continue }

            let url = contentURL(type: type, id: id, item: objectValue, question: question)
            guard !url.isEmpty else { continue }

            let author = Self.authorName(objectValue)
            var snippet = TextClean.snippet(
                JSONValue.firstString(objectValue, "excerpt", "description")
            )
            if snippet.isEmpty, let question {
                snippet = TextClean.snippet(JSONValue.firstString(question, "excerpt", "description"))
            }

            let cover = searchCover(objectValue)

            var metrics: [String: Int] = [:]
            if let likes = JSONValue.int(objectValue["voteup_count"]), likes >= 0 {
                metrics[MetricKey.likeCount.rawValue] = likes
            }
            if let comments = JSONValue.int(objectValue["comment_count"]), comments >= 0 {
                metrics[MetricKey.commentCount.rawValue] = comments
            }
            if let favorites = JSONValue.int(objectValue["favorites_count"]), favorites >= 0 {
                metrics[MetricKey.collectCount.rawValue] = favorites
            }
            // 回答的 visits_count 在不同回答间会重复，不能当阅读量；只有非回答才采信。
            if type != "answer", let visits = JSONValue.int(objectValue["visits_count"]), visits > 0 {
                metrics[MetricKey.viewCount.rawValue] = visits
            }

            let published = JSONValue.date(objectValue["created_time"])
                ?? JSONValue.date(objectValue["created"])
                ?? JSONValue.date(objectValue["created_at"])

            let questionTitle: String? = {
                guard type == "answer", let question else { return nil }
                let text = TextClean.title(JSONValue.firstString(question, "title", "name"))
                return text.isEmpty ? nil : text
            }()
            let questionID: String? = {
                guard type == "answer", let question else { return nil }
                return JSONValue.string(question["id"])
            }()

            let key = "\(type):\(id)"
            guard seen.insert(key).inserted else { continue }

            items.append(SearchItem(
                platform: .zhihu,
                contentID: key,
                contentType: contentType(for: type),
                title: title,
                snippet: snippet,
                author: author,
                url: url,
                coverURL: cover,
                publishedAt: published,
                durationSeconds: zvideoDuration(objectValue),
                metrics: metrics,
                rank: index,
                parentQuestionTitle: questionTitle,
                parentQuestionID: questionID
            ))
        }
        // 有可支持类型却一条都没解析出来 → 结构变了，如实报解析失败，
        // 而不是显示「没搜到」让用户以为知乎没有相关内容。
        if supportedCount > 0 && items.isEmpty {
            throw PlatformError(.parse, "知乎搜索结果无法解析")
        }
        return items
    }

    static func contentType(for type: String) -> ContentType {
        switch type {
        case "answer": .answer
        case "article": .article
        case "zvideo": .video
        default: .article
        }
    }

    /// 知乎内容的公开地址。answer 必须带问题编号，否则跳过去是 404。
    public static func contentURL(type: String, id: String, item: [String: Any], question: [String: Any]?) -> String {
        switch type {
        case "answer":
            if let questionID = JSONValue.string(question?["id"] ?? [:]), !questionID.isEmpty {
                return "\(baseURL)/question/\(questionID)/answer/\(id)"
            }
            return "\(baseURL)/answer/\(id)"
        case "article":
            return "\(articleBaseURL)/p/\(id)"
        case "zvideo":
            if let explicit = JSONValue.string(item["video_url"]),
               let url = URLSafety.httpsURL(explicit, allowedHosts: ["zhihu.com"]),
               url.path == "/zvideo/\(id)" {
                return url.absoluteString
            }
            return "\(baseURL)/zvideo/\(id)"
        default:
            return ""
        }
    }

    static func authorName(_ item: [String: Any]) -> String? {
        if let author = JSONValue.object(item["author"]) ?? JSONValue.object(item["creator"]) {
            if let member = JSONValue.object(author["member"]),
               let name = JSONValue.firstString(member, "name", "nickname") {
                return TextClean.plain(name)
            }
            if let name = JSONValue.firstString(author, "name", "nickname") {
                return TextClean.plain(name)
            }
        }
        if let name = JSONValue.firstString(item, "author_name", "creator_name") {
            return TextClean.plain(name)
        }
        return nil
    }

    static func zvideoDuration(_ item: [String: Any]) -> Int? {
        guard let video = JSONValue.object(item["video"]) else { return nil }
        guard let duration = JSONValue.int(video["duration"]), duration > 0 else { return nil }
        return duration
    }

    // MARK: 请求

    private func requestJSON(path: String) async throws -> [String: Any] {
        let cookie = await cookies()
        guard !cookie.isEmpty else {
            throw PlatformError(.loginRequired, "请先在账号页登录知乎")
        }
        guard Self.hasCookie(cookie, name: "d_c0") else {
            throw PlatformError(.loginRequired, "知乎登录状态不完整，请重新登录")
        }
        guard Self.hasCookie(cookie, name: "z_c0") else {
            throw PlatformError(.loginRequired, "知乎登录状态已失效，请重新登录")
        }
        guard let url = URL(string: Self.baseURL + path) else {
            throw PlatformError(.parse, "请求地址无效")
        }
        let signature = ZhihuSign.headers(path: path, cookie: cookie)
        var headers: [String: String] = [
            "accept": "*/*",
            "accept-language": "zh-CN,zh;q=0.9",
            "cookie": cookie,
            "priority": "u=1, i",
            "referer": "https://www.zhihu.com/search",
            "user-agent": BrowserIdentity.mobileSafariUserAgent,
            "x-api-version": "3.0.91",
            "x-app-za": "OS=Web",
            "x-requested-with": "fetch",
            "x-zse-93": "101_3_3.0",
        ]
        headers.merge(signature) { _, new in new }

        let response: HTTPResponse
        do {
            response = try await transport.get(url, headers: headers, timeoutSeconds: 20)
        } catch {
            throw TransportFailure.platformError(error)
        }
        try Self.checkHTTP(response)
        return try Self.parseBusinessResponse(response)
    }

    static func checkHTTP(_ response: HTTPResponse) throws {
        switch response.status {
        case 200...299: return
        case 401: throw PlatformError(.loginRequired, "知乎会话未登录或已失效")
        case 403, 412: throw PlatformError(.challenge, "知乎要求完成安全验证，请在账号页重新登录后重试")
        case 429: throw PlatformError(.rateLimited, "知乎请求过于频繁，请稍后重试")
        default: throw PlatformError(.network, "知乎接口暂不可用（HTTP \(response.status)）")
        }
    }

    static func parseBusinessResponse(_ response: HTTPResponse) throws -> [String: Any] {
        let text = response.text.trimmingCharacters(in: .whitespacesAndNewlines)
        if text.hasPrefix("<") {
            // 风控页面是 HTML；明确报「需要验证」而不是「解析失败」。
            if text.contains("验证") || text.contains("captcha") || text.contains("unhuman") {
                throw PlatformError(.challenge, "知乎要求完成安全验证，请在账号页重新登录后重试")
            }
            throw PlatformError(.parse, "知乎返回了无法识别的页面")
        }
        guard let root = try? JSONSerialization.jsonObject(with: response.body) as? [String: Any] else {
            throw PlatformError(.parse, "知乎响应不是有效 JSON")
        }
        if let errorObject = JSONValue.object(root["error"]) {
            let message = (JSONValue.string(errorObject["message"]) ?? "").lowercased()
            let code = JSONValue.int(errorObject["code"]) ?? JSONValue.int(root["code"]) ?? 0
            if code == 403 || message.contains("captcha") || message.contains("验证") || message.contains("风控") {
                throw PlatformError(.challenge, "知乎要求完成安全验证，请在账号页重新登录后重试")
            }
            if code == 429 { throw PlatformError(.rateLimited, "知乎请求过于频繁，请稍后重试") }
            if code == 401 || message.contains("login") || message.contains("登录")
                || message.contains("unauthorized") {
                throw PlatformError(.loginRequired, "知乎会话未登录或已失效")
            }
            throw PlatformError(.parse, "知乎接口返回业务错误")
        }
        return root
    }

    static func hasCookie(_ cookie: String, name: String) -> Bool {
        cookie.split(separator: ";").contains { part in
            let trimmed = part.trimmingCharacters(in: .whitespaces)
            guard trimmed.hasPrefix(name + "=") else { return false }
            let value = trimmed.dropFirst(name.count + 1)
            return !value.isEmpty && value != "\"\"" && value != "null"
        }
    }

    /// `application/x-www-form-urlencoded` 编码（与 Python `urlencode` 一致）。
    static func formEncode(_ value: String) -> String {
        var out = ""
        for byte in value.utf8 {
            switch byte {
            case 0x30...0x39, 0x41...0x5A, 0x61...0x7A, 0x2D, 0x2E, 0x5F, 0x7E:
                out.append(Character(UnicodeScalar(byte)))
            case 0x20:
                out.append("+")
            default:
                out.append(String(format: "%%%02X", byte))
            }
        }
        return out
    }
}
