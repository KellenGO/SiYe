// 四野 iOS 核心库 —— 抖音原生搜索适配器。
//
// 借鉴 `margbug01/MyDouyin`（internal/dy/client.go）做法：
// 1. 未登录时自动向 `ttwid.bytedance.com` 注册游客设备 Cookie（`ttwid`），有已登录 Cookie 时直接透传；
// 2. 使用纯 Swift `ABogusSigner` 签名请求，直接请求抖音 Web 搜索接口；
// 3. 优先走综合搜索（`/aweme/v1/web/general/search/single/`），遇 `verify_check` 冷却并无缝切到视频搜索
//    （`/aweme/v1/web/search/item/`）；外层协调器在首屏失败时还保留网页取数兜底。

import Foundation

public struct DouyinSearchQuery: Sendable {
    public var keyword: String
    public var page: Int
    public var count: Int

    public init(keyword: String, page: Int = 1, count: Int = 15) {
        self.keyword = keyword
        self.page = page
        self.count = count
    }
}

public final class DouyinAdapter: @unchecked Sendable {
    public static let webBase = "https://www.douyin.com"
    public static let ttwidRegisterURL = URL(string: "https://ttwid.bytedance.com/ttwid/union/register/")!
    public static let generalSearchPath = "/aweme/v1/web/general/search/single/"
    public static let videoSearchPath = "/aweme/v1/web/search/item/"
    public static let userAgent = BrowserIdentity.desktopChromeUserAgent
    public static let baseQuery =
        "device_platform=webapp&aid=6383&channel=channel_pc_web&pc_client_type=1&version_code=190500&version_name=19.5.0&cookie_enabled=true&screen_width=1920&screen_height=1080&browser_language=zh-CN&browser_platform=Win32&browser_name=Chrome&browser_version=130.0.0.0&browser_online=true&engine_name=Blink&engine_version=130.0.0.0&os_name=Windows&os_version=10&cpu_core_num=8&device_memory=8&platform=PC"
    public static let statusSearchNeedsLogin = 2483
    public static let generalCooldownSeconds: TimeInterval = 600
    public static let ttwidTTLSeconds: TimeInterval = 12 * 3600

    private struct PageState {
        var cursor: Int
        var searchID: String
        var useVideoEndpoint: Bool
        var seenIDs: Set<String>
    }

    private struct State {
        var cachedTTWID: (value: String, expiresAt: Date)?
        var generalBlockedUntil: Date?
        var paging: [String: PageState] = [:]
    }

    private let transport: any HTTPTransport
    private let cookies: @Sendable () async -> String
    private let clock: @Sendable () -> Date
    private let signer: ABogusSigner
    private let state = Locked(State())

    public init(
        transport: any HTTPTransport,
        cookies: @escaping @Sendable () async -> String,
        clock: @escaping @Sendable () -> Date = { Date() },
        signer: ABogusSigner = ABogusSigner(userAgent: DouyinAdapter.userAgent)
    ) {
        self.transport = transport
        self.cookies = cookies
        self.clock = clock
        self.signer = signer
    }

    /// 退出账号或重置搜索时清理游客设备凭据、冷却时间与分页游标。
    public func resetState() {
        state.swap(State())
    }

    public func search(_ query: DouyinSearchQuery) async throws -> SearchPage {
        let keyword = query.keyword.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !keyword.isEmpty else {
            throw PlatformError(.parse, "搜索词不能为空")
        }
        guard query.page >= 1 else {
            throw PlatformError(.parse, "页码必须从 1 开始")
        }
        let count = max(1, min(query.count, 20))

        let sessionCookies = await cookies()
        let effectiveCookies = try await resolveCookies(from: sessionCookies)

        let now = clock()
        let priorPage: PageState? = query.page > 1 ? state.get().paging[keyword] : nil
        let offset = priorPage?.cursor ?? 0
        let searchID = priorPage?.searchID ?? ""
        let preferVideo = priorPage?.useVideoEndpoint ?? {
            if let blockedUntil = state.get().generalBlockedUntil {
                return now < blockedUntil
            }
            return false
        }()

        var seenIDs = priorPage?.seenIDs ?? Set<String>()

        if preferVideo {
            let result = try await performSearch(
                path: Self.videoSearchPath,
                keyword: keyword,
                page: query.page,
                offset: offset,
                count: count,
                searchID: searchID,
                cookies: effectiveCookies,
                useVideoEndpoint: true,
                seenIDs: &seenIDs
            )
            return result
        }

        do {
            let generalResult = try await performSearch(
                path: Self.generalSearchPath,
                keyword: keyword,
                page: query.page,
                offset: offset,
                count: count,
                searchID: searchID,
                cookies: effectiveCookies,
                useVideoEndpoint: false,
                seenIDs: &seenIDs
            )
            if query.page == 1 && generalResult.items.isEmpty {
                return try await performSearch(
                    path: Self.videoSearchPath,
                    keyword: keyword,
                    page: 1,
                    offset: 0,
                    count: count,
                    searchID: "",
                    cookies: effectiveCookies,
                    useVideoEndpoint: true,
                    seenIDs: &seenIDs
                )
            }
            return generalResult
        } catch let error as PlatformError where error.kind == .challenge {
            state.update { $0.generalBlockedUntil = clock().addingTimeInterval(Self.generalCooldownSeconds) }
            return try await performSearch(
                path: Self.videoSearchPath,
                keyword: keyword,
                page: query.page,
                offset: query.page == 1 ? 0 : offset,
                count: count,
                searchID: query.page == 1 ? "" : searchID,
                cookies: effectiveCookies,
                useVideoEndpoint: true,
                seenIDs: &seenIDs
            )
        }
    }

    // MARK: 内部请求

    private func performSearch(
        path: String,
        keyword: String,
        page: Int,
        offset: Int,
        count: Int,
        searchID: String,
        cookies: String,
        useVideoEndpoint: Bool,
        seenIDs: inout Set<String>
    ) async throws -> SearchPage {
        let query = buildSignedQuery(
            path: path,
            keyword: keyword,
            offset: offset,
            count: count,
            searchID: searchID,
            cookies: cookies
        )
        guard let url = URL(string: "\(Self.webBase)\(path)?\(query)") else {
            throw PlatformError(.parse, "抖音搜索地址无效")
        }
        let headers: [String: String] = [
            "User-Agent": Self.userAgent,
            "Referer": "\(Self.webBase)/",
            "Accept": "application/json, text/plain, */*",
            "Accept-Language": "zh-CN,zh;q=0.9",
            "Cookie": cookies,
        ]
        let response: HTTPResponse
        do {
            response = try await transport.get(url, headers: headers, timeoutSeconds: 20)
        } catch {
            throw TransportFailure.platformError(error)
        }
        let parsed = try Self.parseResponse(
            response,
            page: page,
            offset: offset,
            previousSeen: &seenIDs
        )
        state.update {
            $0.paging[keyword] = PageState(
                cursor: parsed.nextCursor,
                searchID: parsed.searchID.isEmpty ? searchID : parsed.searchID,
                useVideoEndpoint: useVideoEndpoint,
                seenIDs: seenIDs
            )
        }
        return parsed.page
    }

    private func resolveCookies(from raw: String) async throws -> String {
        let parsed = SessionEvidence.parseCookies(raw)
        if parsed["ttwid"] != nil {
            return raw
        }
        let ttwid = try await ensureAnonymousTTWID()
        if raw.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return "ttwid=\(ttwid)"
        }
        return "\(raw); ttwid=\(ttwid)"
    }

    private func ensureAnonymousTTWID() async throws -> String {
        let now = clock()
        if let cached = state.get().cachedTTWID, now < cached.expiresAt {
            return cached.value
        }
        let payload = #"{"region":"cn","aid":1768,"needFid":false,"service":"www.ixigua.com","migrate_info":{"ticket":"","source":"node"},"cbUrlProtocol":"https","union":true}"#
        let headers = [
            "Content-Type": "application/json",
            "User-Agent": Self.userAgent,
        ]
        let response: HTTPResponse
        do {
            response = try await transport.post(Self.ttwidRegisterURL, headers: headers, body: Data(payload.utf8), timeoutSeconds: 12)
        } catch {
            throw TransportFailure.platformError(error)
        }
        guard (200...299).contains(response.status),
              let setCookie = response.headers["set-cookie"],
              let ttwid = Self.extractCookieValue(named: "ttwid", fromSetCookie: setCookie) else {
            throw PlatformError(.network, "抖音游客身份初始化失败")
        }
        let expiresAt = clock().addingTimeInterval(Self.ttwidTTLSeconds)
        state.update { $0.cachedTTWID = (ttwid, expiresAt) }
        return ttwid
    }

    private func buildSignedQuery(
        path: String,
        keyword: String,
        offset: Int,
        count: Int,
        searchID: String,
        cookies: String
    ) -> String {
        let parsed = SessionEvidence.parseCookies(cookies)
        let nowMillis = Int64(clock().timeIntervalSince1970 * 1000)
        let verifyFp = parsed["s_v_web_id"]?.first ?? Self.randomVerifyFp(nowMillis: nowMillis)
        let msToken = parsed["msToken"]?.first ?? Self.randomToken(length: 107)

        let encodedKeyword = Self.urlEncode(keyword)
        var extra: String
        if path == Self.generalSearchPath {
            let first = offset == 0 ? 1 : 0
            extra = "search_channel=aweme_general&enable_history=\(first)&keyword=\(encodedKeyword)&search_source=normal_search&query_correct_type=1&is_filter_search=0&from_group_id=&offset=\(offset)&count=\(count)&need_filter_settings=\(first)&list_type=single"
        } else {
            extra = "search_channel=aweme_video_web&keyword=\(encodedKeyword)&search_source=normal_search&query_correct_type=1&is_filter_search=0&offset=\(offset)&count=\(count)"
        }
        if !searchID.isEmpty {
            extra += "&search_id=\(Self.urlEncode(searchID))"
        }

        let unsignedQuery = "\(Self.baseQuery)&verifyFp=\(Self.urlEncode(verifyFp))&fp=\(Self.urlEncode(verifyFp))&\(extra)&msToken=\(Self.urlEncode(msToken))"
        let aBogus = signer.sign(query: unsignedQuery, body: "", nowMillis: nowMillis)
        return "\(unsignedQuery)&a_bogus=\(Self.urlEncode(aBogus))"
    }

    // MARK: 响应解析（公开供单元测试使用）

    struct ParsedResult {
        let page: SearchPage
        let nextCursor: Int
        let searchID: String
    }

    static func parseResponse(
        _ response: HTTPResponse,
        page: Int,
        offset: Int,
        previousSeen: inout Set<String>
    ) throws -> ParsedResult {
        switch response.status {
        case 200...299: break
        case 401:
            throw PlatformError(.loginRequired, "请先在账号页登录抖音")
        case 403, 412:
            throw PlatformError(.challenge, "抖音要求完成安全验证，请在账号页处理后重试")
        case 429:
            throw PlatformError(.rateLimited, "抖音暂时限制了访问频率")
        default:
            throw PlatformError(.network, "抖音接口暂不可用（HTTP \(response.status)）")
        }

        let root = try JSONValue.jsonObject(from: response.body)
        if let statusCode = JSONValue.int(root["status_code"]), statusCode != 0 {
            if statusCode == statusSearchNeedsLogin {
                throw PlatformError(.loginRequired, "请先在账号页登录抖音")
            }
            throw PlatformError(.parse, "抖音搜索暂不可用")
        }

        if let nilInfo = JSONValue.object(root["search_nil_info"]) {
            let nilType = (JSONValue.string(nilInfo["search_nil_type"]) ?? "").lowercased()
            let nilItem = (JSONValue.string(nilInfo["search_nil_item"]) ?? "").lowercased()
            if nilType == "verify_check" || nilItem == "verify_check" {
                throw PlatformError(.challenge, "抖音要求完成安全验证，请在账号页处理后重试")
            }
            if nilType == "need_login" {
                throw PlatformError(.loginRequired, "请先在账号页登录抖音")
            }
        }

        let rawList = JSONValue.array(root["data"]) ?? []
        var candidates: [[String: Any]] = []
        for entry in rawList {
            guard let dict = JSONValue.object(entry) else { continue }
            if let aweme = JSONValue.object(dict["aweme_info"]) {
                candidates.append(aweme)
            }
            if let list = JSONValue.array(dict["aweme_list"]) {
                for sub in list {
                    if let aweme = JSONValue.object(sub) { candidates.append(aweme) }
                }
            }
            if let mix = JSONValue.object(dict["aweme_mix_info"]),
               let mixItems = JSONValue.array(mix["mix_items"]) {
                for sub in mixItems {
                    if let aweme = JSONValue.object(sub) { candidates.append(aweme) }
                }
            }
            if let subCards = JSONValue.array(dict["sub_card_list"]) {
                for card in subCards {
                    guard let cardDict = JSONValue.object(card) else { continue }
                    if let cardInfo = JSONValue.object(cardDict["card_info"]),
                       let aweme = JSONValue.object(cardInfo["aweme_info"]) {
                        candidates.append(aweme)
                    } else if let aweme = JSONValue.object(cardDict["aweme_info"]) {
                        candidates.append(aweme)
                    }
                }
            }
        }

        var items: [SearchItem] = []
        for (index, aweme) in candidates.enumerated() {
            guard let item = parseAweme(aweme, rank: index) else { continue }
            if previousSeen.insert(item.id).inserted {
                items.append(item)
            }
        }

        let hasMoreRaw = JSONValue.int(root["has_more"]) ?? (JSONValue.bool(root["has_more"]) == true ? 1 : 0)
        let nextCursor = JSONValue.int(root["cursor"]) ?? (offset + candidates.count)
        let searchID = JSONValue.object(root["extra"]).flatMap { JSONValue.string($0["logid"]) } ?? ""
        let hasMore = hasMoreRaw != 0 && nextCursor > offset && !items.isEmpty
        return ParsedResult(
            page: SearchPage(items: items, hasMore: hasMore, page: page),
            nextCursor: nextCursor,
            searchID: searchID
        )
    }

    public static func parseAweme(_ aweme: [String: Any], rank: Int) -> SearchItem? {
        guard let id = JSONValue.string(aweme["aweme_id"])?.trimmingCharacters(in: .whitespacesAndNewlines),
              (8...30).contains(id.count),
              id.allSatisfy({ $0.isASCII && $0.isNumber }) else {
            return nil
        }
        let desc = TextClean.plainPreservingLines(JSONValue.string(aweme["desc"]))
        let firstLine = desc.split(separator: "\n", omittingEmptySubsequences: true)
            .first.map { String($0).trimmingCharacters(in: .whitespaces) } ?? ""
        let title = String(firstLine.prefix(80))
        guard !title.isEmpty else { return nil }

        let author = JSONValue.object(aweme["author"]).flatMap {
            JSONValue.firstString($0, "nickname", "unique_id")
        }.map(TextClean.plain)

        let images = JSONValue.array(aweme["images"]) ?? []
        let video = JSONValue.object(aweme["video"])
        let cover = firstImageURL(in: video?["cover"])
            ?? firstImageURL(in: video?["origin_cover"])
            ?? firstImageURL(in: images.first)

        let durationRaw = JSONValue.int(video?["duration"]) ?? 0
        let durationSeconds: Int?
        if durationRaw > 10_000 {
            durationSeconds = max(1, durationRaw / 1000)
        } else if durationRaw > 0 {
            durationSeconds = durationRaw
        } else {
            durationSeconds = nil
        }

        var metrics: [String: Int] = [:]
        if let stats = JSONValue.object(aweme["statistics"]) {
            let mapping: [(String, MetricKey)] = [
                ("digg_count", .likeCount),
                ("comment_count", .commentCount),
                ("collect_count", .collectCount),
                ("share_count", .shareCount),
                ("play_count", .viewCount),
            ]
            for (source, target) in mapping {
                if let value = JSONValue.int(stats[source]), value >= 0 {
                    metrics[target.rawValue] = value
                }
            }
        }

        let awemeType = JSONValue.int(aweme["aweme_type"])
        let isAlbum = !images.isEmpty || awemeType == 68
        let publishedAt = JSONValue.date(aweme["create_time"])

        return SearchItem(
            platform: .douyin,
            contentID: id,
            contentType: isAlbum ? .note : .video,
            title: title,
            snippet: String(desc.prefix(200)),
            author: author,
            url: "\(webBase)/video/\(id)",
            coverURL: cover,
            publishedAt: publishedAt,
            durationSeconds: durationSeconds,
            metrics: metrics,
            rank: rank
        )
    }

    private static func firstImageURL(in value: Any?) -> String? {
        guard let dict = JSONValue.object(value),
              let urls = JSONValue.array(dict["url_list"]) else { return nil }
        for entry in urls {
            if let url = Platform.douyin.imageURL(JSONValue.string(entry)) {
                return url.absoluteString
            }
        }
        return nil
    }

    // MARK: 辅助

    static func extractCookieValue(named name: String, fromSetCookie header: String) -> String? {
        let prefix = name + "="
        for segment in header.components(separatedBy: CharacterSet(charactersIn: ",;\r\n")) {
            let trimmed = segment.trimmingCharacters(in: .whitespaces)
            guard trimmed.hasPrefix(prefix) else { continue }
            let value = String(trimmed.dropFirst(prefix.count))
            if !value.isEmpty { return value }
        }
        return nil
    }

    private static func randomToken(length: Int) -> String {
        let chars = Array("ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-_")
        return String((0..<length).map { _ in chars[Int.random(in: 0..<chars.count)] })
    }

    private static func randomVerifyFp(nowMillis: Int64) -> String {
        let chars = Array("0123456789ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz")
        func block(_ n: Int) -> String {
            String((0..<n).map { _ in chars[Int.random(in: 0..<chars.count)] })
        }
        return "verify_\(String(nowMillis, radix: 36))_\(block(8))_\(block(4))_\(block(4))_\(block(4))_\(block(12))"
    }

    private static func urlEncode(_ value: String) -> String {
        var allowed = CharacterSet.alphanumerics
        allowed.insert(charactersIn: "-_.~")
        return value.addingPercentEncoding(withAllowedCharacters: allowed) ?? value
    }
}
