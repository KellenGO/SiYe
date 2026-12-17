// 网页取数（小红书 / 抖音）解析测试：信封解码与平台解析。
//
// 这两个平台的搜索与正文靠官方页面脚本，脚本输出经由 WKWebView 的
// `evaluateJavaScript` 回来 —— 它会把字符串再包一层 JSON 引号。解码错了
// 整条链路就是「解析失败」。另外，解析器必须：
// - 拒绝非本平台域名 / 非 24 位 ID 的条目；
// - 把 challenge / loginVisible 映射成对应失败原因；
// - 不把「空」当成「解析失败」，也不把「解析失败」当成「空」。

import XCTest
@testable import SiYeCore

final class WebAdapterTests: XCTestCase {
    func testXHSSearchBlocksUnknownTargetsWithoutExposingAddresses() throws {
        for (raw, kind) in [
            ("xhsdiscover://search", "app"), ("xiaohongshu://open", "app"), ("about:blank", "about"),
            ("unknown://open?token=private", "other"), ("http://www.xiaohongshu.com/", "http"),
            ("https://xiaohongshu.com.example.org/?keyword=private", "rejected-https"),
            ("https://www.xiaohongshu.com:8080/", "rejected-https")
        ] {
            let url = try XCTUnwrap(URL(string: raw))
            XCTAssertEqual(OfficialPageURLs.blockedSearchTarget(url, platform: .xhs), kind)
            XCTAssertNil(OfficialPageURLs.blockedSearchTarget(url, platform: .douyin))
            XCTAssertNil(URLSafety.contentURL(raw, platform: .xhs))
        }
        XCTAssertEqual(OfficialPageURLs.blockedSearchTarget(nil, platform: .xhs), "missing")
        let search = try XCTUnwrap(OfficialPageURLs.searchURL(platform: .xhs, keyword: "上饶"))
        XCTAssertNil(OfficialPageURLs.blockedSearchTarget(search, platform: .xhs))
        XCTAssertTrue(OfficialPageURLs.matchesSearch(search, platform: .xhs, keyword: "上饶"))
        XCTAssertFalse(OfficialPageURLs.matchesSearch(search, platform: .xhs, keyword: "其他"))
    }

    func testXHSUpgradesOfficialHTTPOnceAndPreservesKeyword() throws {
        let url = try XCTUnwrap(URL(string: "http://www.xiaohongshu.com:80/search_result?keyword=%E4%B8%8A%E9%A5%B6&source=web"))
        let secure = try XCTUnwrap(OfficialPageURLs.xhsHTTPSRetry(url, method: "GET", alreadyRetried: false))
        XCTAssertEqual(secure.absoluteString, "https://www.xiaohongshu.com/search_result?keyword=%E4%B8%8A%E9%A5%B6&source=web")
        XCTAssertTrue(OfficialPageURLs.matchesSearch(secure, platform: .xhs, keyword: "上饶"))
        XCTAssertEqual(OfficialPageURLs.xhsPageKind(secure), "search")
        XCTAssertNil(OfficialPageURLs.xhsHTTPSRetry(url, method: "GET", alreadyRetried: true))
        XCTAssertNil(OfficialPageURLs.xhsHTTPSRetry(url, method: "POST", alreadyRetried: false))
        XCTAssertNil(OfficialPageURLs.xhsHTTPSRetry(secure, method: "GET", alreadyRetried: false))
    }

    func testXHSRejectsUnsafeRetryAndRedactsRedirectDetails() throws {
        for raw in ["http://xiaohongshu.com.example.org/", "http://www.xiaohongshu.com:8080/",
                    "http://user:pass@www.xiaohongshu.com/", "http://example.org/", "file:///test"] {
            XCTAssertNil(OfficialPageURLs.xhsHTTPSRetry(try XCTUnwrap(URL(string: raw)), method: "GET", alreadyRetried: false))
        }
        for (path, kind) in [("login", "login"), ("captcha", "challenge"), ("explore", "other")] {
            let target = try XCTUnwrap(URL(string: "http://www.xiaohongshu.com/\(path)?token=secret"))
            let secure = try XCTUnwrap(OfficialPageURLs.xhsHTTPSRetry(target, method: "GET", alreadyRetried: false))
            XCTAssertEqual(OfficialPageURLs.xhsPageKind(secure), kind)
        }
    }

    // MARK: 信封解码

    func testDecodeRawJSONEnvelope() {
        let raw = #"{"items":[{"id":"abc","title":"t"}],"hasMore":true,"challenge":false,"loginVisible":false,"empty":false}"#
        let envelope = WebScriptEnvelope.decode(scriptResult: raw)
        XCTAssertNotNil(envelope)
        XCTAssertEqual(envelope?.items.count, 1)
        XCTAssertEqual(envelope?.hasMore, true)
        XCTAssertFalse(envelope?.challenge ?? true)
    }

    func testDecodeWKWebViewQuotedJSONEnvelope() {
        // WKWebView.evaluateJavaScript 返回的是「JSON 编码后的字符串结果」：
        // 即 `"{\"items\":...}"`（带转义引号的外层字符串）。
        let inner = #"{"items":[{"id":"abc","title":"t"}],"hasMore":false}"#
        let escaped = inner.replacingOccurrences(of: "\"", with: "\\\"")
        let wrapped = "\"\(escaped)\""
        let envelope = WebScriptEnvelope.decode(scriptResult: wrapped)
        XCTAssertNotNil(envelope, "quoted JS string result must be decoded")
        XCTAssertEqual(envelope?.items.count, 1)
        XCTAssertEqual(envelope?.hasMore, false)
    }

    func testDecodeNullAndGarbageReturnsNil() {
        XCTAssertNil(WebScriptEnvelope.decode(scriptResult: "null"))
        XCTAssertNil(WebScriptEnvelope.decode(scriptResult: ""))
        XCTAssertNil(WebScriptEnvelope.decode(scriptResult: "not json at all"))
    }

    func testDecodeUnicodeEscapes() {
        let inner = #"{"items":[],"words":["\u56db\u91ce"],"challenge":false}"#
        let escaped = inner.replacingOccurrences(of: "\"", with: "\\\"")
        let wrapped = "\"\(escaped)\""
        let envelope = WebScriptEnvelope.decode(scriptResult: wrapped)
        XCTAssertEqual(envelope?.words, ["四野"])
    }

    // MARK: 小红书结果

    private func xhsEnvelope(_ rows: [[String: Any]], hasMore: Bool = true, challenge: Bool = false, loginVisible: Bool = false, empty: Bool = false) -> WebScriptEnvelope {
        WebScriptEnvelope(json: [
            "items": rows,
            "hasMore": hasMore,
            "challenge": challenge,
            "loginVisible": loginVisible,
            "empty": empty,
        ])
    }

    private let xhsID = "64a1b2c3d4e5f67890123456"

    func testXHSParsesValidResults() throws {
        let envelope = xhsEnvelope([
            [
                "id": xhsID,
                "title": "周末露营 <em>装备</em> 清单",
                "author": "小红薯",
                "metric": "1.2万",
                "thumbnail": "https://sns-img.xhscdn.com/abc.jpg",
                "url": "https://www.xiaohongshu.com/explore/\(xhsID)?xsec_token=tok",
            ],
        ])
        let page = try XHSWebParser.parseResults(envelope, page: 1)
        XCTAssertEqual(page.items.count, 1)
        let item = try XCTUnwrap(page.items.first)
        XCTAssertEqual(item.platform, .xhs)
        XCTAssertEqual(item.contentID, xhsID)
        XCTAssertEqual(item.title, "周末露营 装备 清单")
        XCTAssertEqual(item.author, "小红薯")
        XCTAssertEqual(item.metrics[MetricKey.likeCount.rawValue], 12_000)
        XCTAssertTrue(item.url.contains(xsecToken: "xsec_token=tok"))
    }

    func testXHSRejectsBadIDAndForeignHost() throws {
        let envelope = xhsEnvelope([
            ["id": "rec1", "title": "推荐词", "url": "https://www.xiaohongshu.com/explore/\(xhsID)"],
            ["id": xhsID, "title": "外站", "url": "https://evil.example/explore/\(xhsID)"],
            ["id": xhsID, "title": "", "url": "https://www.xiaohongshu.com/explore/\(xhsID)"],
        ])
        let page = try XHSWebParser.parseResults(envelope, page: 1)
        XCTAssertTrue(page.items.isEmpty)
    }

    func testXHSRejectsLookalikeHost() throws {
        // 前缀匹配会放过 `xiaohongshu.com.evil.net`。
        let envelope = xhsEnvelope([
            ["id": xhsID, "title": "标题", "url": "https://www.xiaohongshu.com.evil.net/explore/\(xhsID)"],
        ])
        let page = try XHSWebParser.parseResults(envelope, page: 1)
        XCTAssertTrue(page.items.isEmpty)
    }

    func testXHSChallengeAndLoginMapping() {
        XCTAssertThrowsError(try XHSWebParser.parseResults(xhsEnvelope([], challenge: true), page: 1)) { error in
            XCTAssertEqual((error as? PlatformError)?.kind, .challenge)
        }
        XCTAssertThrowsError(try XHSWebParser.parseResults(xhsEnvelope([], hasMore: false, loginVisible: true, empty: true), page: 1)) { error in
            XCTAssertEqual((error as? PlatformError)?.kind, .loginRequired)
        }
    }

    func testXHSEmptyPageIsNotError() throws {
        let page = try XHSWebParser.parseResults(xhsEnvelope([], hasMore: false, empty: true), page: 1)
        XCTAssertTrue(page.items.isEmpty)
        XCTAssertFalse(page.hasMore)
    }

    // MARK: 小红书正文

    func testXHSParsesNoteDetail() throws {
        let envelope = WebScriptEnvelope(json: [
            "id": xhsID,
            "title": "露营装备清单",
            "description": "第一段\n第二段",
            "author": "小红薯",
            "publishedAt": 1_797_271_495,
            "stats": ["likes": 100, "favorites": 20, "comments": 5],
            "images": [
                ["url": "https://sns-img.xhscdn.com/1.jpg", "width": 800, "height": 600],
                ["url": "https://evil.example/2.jpg"],
                ["url": "https://sns-img.xhscdn.com/3.jpg"],
            ],
            "kind": "normal",
            "complete": true,
            "limited": false,
            "challenge": false,
            "loginVisible": false,
        ])
        let item = makeItem(.xhs, id: xhsID, title: "旧标题", url: "https://www.xiaohongshu.com/explore/\(xhsID)", type: .note)
        let detail = try XHSWebParser.parseNoteDetail(envelope, item: item)
        XCTAssertEqual(detail.item.title, "露营装备清单")
        XCTAssertEqual(detail.imageURLs, ["https://sns-img.xhscdn.com/1.jpg", "https://sns-img.xhscdn.com/3.jpg"])
        XCTAssertTrue(detail.blocks.contains { if case .paragraph(let t) = $0 { t == "第一段" } else { false } })
        XCTAssertTrue(detail.blocks.contains { if case .paragraph(let t) = $0 { t == "第二段" } else { false } })
        XCTAssertEqual(detail.item.metrics[MetricKey.likeCount.rawValue], 100)
        XCTAssertFalse(detail.limited)
    }

    func testXHSVideoNoteAddsNotice() throws {
        let envelope = WebScriptEnvelope(json: [
            "id": xhsID, "title": "视频笔记", "description": "介绍", "images": [],
            "kind": "video", "complete": true, "limited": false,
        ])
        let item = makeItem(.xhs, id: xhsID, title: "t", type: .note)
        let detail = try XHSWebParser.parseNoteDetail(envelope, item: item)
        XCTAssertTrue(detail.blocks.contains { if case .notice(let t) = $0 { t.contains("视频") } else { false } })
        XCTAssertFalse(detail.imageURLs.contains { $0.contains("evil") })
    }

    func testXHSConfirmedVideoWithoutTextOrImagesOpensTheSameNote() throws {
        let url = try XCTUnwrap(URL(string: "https://www.xiaohongshu.com/search_result/\(xhsID)?xsec_token=fixture"))
        let item = SearchItem(platform: .xhs, contentID: xhsID, contentType: .note, title: "海边", url: url.absoluteString)
        let envelope = WebScriptEnvelope(json: ["id": xhsID, "kind": "video", "complete": true, "limited": false])
        let detail = try XCTUnwrap(OfficialPageResponse.detail(envelope, at: url, item: item))
        XCTAssertEqual(detail.item.contentType, .video)
        XCTAssertEqual(detail.item.title, "海边")
        XCTAssertEqual(XHSVideoPages(detail.item)?.desktop.absoluteString, "https://www.xiaohongshu.com/explore/\(xhsID)?xsec_token=fixture")
        XCTAssertEqual(detail.blocks, [.notice("视频可在小红书官方页面观看")])
        for (kind, limited) in [("normal", false), ("video", true)] {
            let other = WebScriptEnvelope(json: ["id": xhsID, "kind": kind, "complete": true, "limited": limited])
            XCTAssertThrowsError(try OfficialPageResponse.detail(other, at: url, item: item))
        }
    }

    func testXHSIncompleteDetailIsUnsupported() {
        let envelope = WebScriptEnvelope(json: ["id": xhsID, "complete": false, "limited": true])
        let item = makeItem(.xhs, id: xhsID, title: "t", type: .note)
        XCTAssertThrowsError(try XHSWebParser.parseNoteDetail(envelope, item: item)) { error in
            XCTAssertEqual((error as? PlatformError)?.kind, .unsupported)
        }
    }

    // MARK: 抖音

    func testDouyinParsesValidResults() throws {
        let envelope = WebScriptEnvelope(json: [
            "items": [
                ["id": "7692362378063272891", "title": "抖音视频标题", "author": "作者", "metric": "3.4万",
                 "thumbnail": "https://p3.douyinpic.com/a.jpg", "url": "https://www.douyin.com/video/7692362378063272891"],
                ["id": "short", "title": "ID 太短", "url": "https://www.douyin.com/video/1"],
                ["id": "7692362378063272892", "title": ""],
            ],
            "hasMore": true, "challenge": false, "loginVisible": false, "empty": false,
        ])
        let page = try DouyinWebParser.parseResults(envelope, page: 1)
        XCTAssertEqual(page.items.count, 1)
        let item = try XCTUnwrap(page.items.first)
        XCTAssertEqual(item.platform, .douyin)
        XCTAssertEqual(item.contentID, "7692362378063272891")
        XCTAssertEqual(item.url, "https://www.douyin.com/video/7692362378063272891")
        XCTAssertEqual(item.metrics[MetricKey.likeCount.rawValue], 34_000)
        XCTAssertEqual(item.coverURL, "https://p3.douyinpic.com/a.jpg")
    }

    func testDouyinChallengeAndLoginMapping() {
        let challenge = WebScriptEnvelope(json: ["items": [], "challenge": true])
        XCTAssertThrowsError(try DouyinWebParser.parseResults(challenge, page: 1)) { error in
            XCTAssertEqual((error as? PlatformError)?.kind, .challenge)
        }
        let login = WebScriptEnvelope(json: ["items": [], "loginVisible": true, "hasMore": false, "empty": true])
        XCTAssertThrowsError(try DouyinWebParser.parseResults(login, page: 1)) { error in
            XCTAssertEqual((error as? PlatformError)?.kind, .loginRequired)
        }
    }

    func testDouyinVideoDetail() throws {
        let envelope = WebScriptEnvelope(json: [
            "id": "7692362378063272891",
            "complete": true,
            "challenge": false,
            "loginVisible": false,
            "data": [
                "aweme_id": "7692362378063272891",
                "desc": "第一行\n第二行",
                "author": "作者",
                "create_time": 1_797_271_495,
                "statistics": ["digg_count": 1200, "comment_count": 30, "collect_count": 50],
                "images": [],
                "video": ["cover": ["url_list": ["https://p3.douyinpic.com/cover.jpg"]]],
            ],
        ])
        let item = makeItem(.douyin, id: "7692362378063272891", title: "旧标题", url: "https://www.douyin.com/video/7692362378063272891")
        let detail = try DouyinWebParser.parseVideoDetail(envelope, item: item)
        XCTAssertEqual(detail.item.author, "作者")
        XCTAssertEqual(detail.item.metrics[MetricKey.likeCount.rawValue], 1200)
        XCTAssertEqual(detail.imageURLs.first, "https://p3.douyinpic.com/cover.jpg")
        XCTAssertTrue(detail.blocks.contains { if case .paragraph(let t) = $0 { t == "第一行" } else { false } })
        XCTAssertTrue(detail.blocks.contains { if case .notice(let t) = $0 { t.contains("官方") } else { false } })
    }

    func testDouyinIncompleteDetailIsUnsupported() {
        let envelope = WebScriptEnvelope(json: ["id": "1", "complete": false, "challenge": false, "notice": "页面未返回"])
        let item = makeItem(.douyin, id: "1", title: "t")
        XCTAssertThrowsError(try DouyinWebParser.parseVideoDetail(envelope, item: item)) { error in
            XCTAssertEqual((error as? PlatformError)?.kind, .unsupported)
        }
    }

    func testXHSRejectsMismatchedNoteAndLimitedContent() throws {
        let item = makeItem(.xhs, id: xhsID, title: "原笔记", type: .note)
        let row = ["id": xhsID, "url": "https://www.xiaohongshu.com/explore/aaaaaaaaaaaaaaaaaaaaaaaa", "title": "题目"]
        XCTAssertTrue(try XHSWebParser.parseResults(xhsEnvelope([row]), page: 1).items.isEmpty)
        for id in ["missing", xhsID] {
            let envelope = WebScriptEnvelope(json: [
                "complete": true, "id": id, "description": "正文", "limited": id == xhsID,
            ])
            XCTAssertThrowsError(try XHSWebParser.parseNoteDetail(envelope, item: item)) { error in
                XCTAssertEqual((error as? PlatformError)?.kind, id == self.xhsID ? .unsupported : .parse)
            }
        }
    }

    func testDouyinGalleryMatchesPageOutputAndRefreshesCounts() throws {
        let id = "7692362378063272891"
        var item = makeItem(.douyin, id: id, title: "原视频")
        item.metrics["like_count"] = 1
        let cover = "https://p3.douyinpic.com/cover.jpg"
        let image = "https://p3.douyinpic.com/post.jpg"
        let envelope = WebScriptEnvelope(json: [
            "id": id, "complete": true,
            "data": [
                "aweme_id": id,
                "statistics": ["digg_count": 99],
                "images": [["url_list": [cover]], ["url_list": ["https://bad.invalid/x", image]]],
                "video": ["cover": ["url_list": [cover]]],
            ],
        ])
        let detail = try DouyinWebParser.parseVideoDetail(envelope, item: item)
        XCTAssertEqual(detail.imageURLs, [cover, image])
        XCTAssertEqual(detail.item.metrics[MetricKey.likeCount.rawValue], 99)
    }

    func testDouyinRejectsMismatchesLoginAndEmptyMedia() {
        let id = "7692362378063272891"
        let item = makeItem(.douyin, id: id, title: "标题")
        let cases: [([String: Any], FailureKind)] = [
            (["id": "wrong", "data": ["aweme_id": id, "desc": "文字"]], .parse),
            (["id": id, "data": ["aweme_id": "wrong", "desc": "文字"]], .parse),
            (["id": id, "data": ["aweme_id": id], "loginVisible": true], .loginRequired),
            (["id": id, "data": ["aweme_id": id]], .unsupported),
        ]
        for (row, kind) in cases {
            var json = row
            json["complete"] = true
            XCTAssertThrowsError(try DouyinWebParser.parseVideoDetail(WebScriptEnvelope(json: json), item: item)) {
                XCTAssertEqual(($0 as? PlatformError)?.kind, kind)
            }
        }
    }

    func testSearchContextSurvivesEncodingAndRejectsHomepage() throws {
        for platform in [Platform.douyin, .xhs] {
            for term in ["login", "passport", "signin 教程", "C++ / 代码 # 开源?&", "a%20b", "春天🐥"] {
                let url = try XCTUnwrap(OfficialPageURLs.searchURL(platform: platform, keyword: term))
                XCTAssertTrue(OfficialPageURLs.matchesSearch(url, platform: platform, keyword: term))
                XCTAssertFalse(OfficialPageURLs.matchesSearch(url, platform: platform, keyword: "另一词"))
                XCTAssertFalse(OfficialPageURLs.isLoginRedirect(url, platform: platform))
            }
            let home = try XCTUnwrap(platform.homeURL)
            XCTAssertFalse(OfficialPageURLs.matchesSearch(home, platform: platform, keyword: "关键词"))
            XCTAssertTrue(OfficialPageURLs.isLoginRedirect(home.appendingPathComponent("login"), platform: platform))
        }
        let foreign = try XCTUnwrap(URL(string: "https://example.com/search/test"))
        XCTAssertFalse(OfficialPageURLs.matchesSearch(foreign, platform: .douyin, keyword: "test"))
    }

    func testRenderedSearchDistinguishesPendingEmptyAndError() throws {
        let url = try XCTUnwrap(OfficialPageURLs.searchURL(platform: .xhs, keyword: "春日"))
        func result(_ row: [String: Any]) throws -> SearchPage? {
            try OfficialPageResponse.search(WebScriptEnvelope(json: row), at: url, platform: .xhs, keyword: "春日", page: 1)
        }
        XCTAssertNil(try result([:]))
        XCTAssertNil(try result(["items": [["id": "loading"]]]))
        XCTAssertNil(try result(["url": "https://www.xiaohongshu.com/", "empty": true]))
        XCTAssertEqual(try result(["empty": true])?.hasMore, false)
        let item = ["id": xhsID, "title": "春游", "url": "https://www.xiaohongshu.com/explore/\(xhsID)"]
        XCTAssertEqual(try result(["items": [item]])?.items.first?.contentID, xhsID)
        XCTAssertThrowsError(try result(["challenge": true])) { XCTAssertEqual(($0 as? PlatformError)?.kind, .challenge) }
        XCTAssertThrowsError(try result(["loginVisible": true, "empty": true])) {
            XCTAssertEqual(($0 as? PlatformError)?.kind, .loginRequired)
        }
    }

    func testDetailWaitsForMatchingPageAndStopsOnLogin() throws {
        let item = makeItem(.xhs, id: xhsID, title: "原文", type: .note)
        let url = try XCTUnwrap(URL(string: "https://www.xiaohongshu.com/explore/\(xhsID)"))
        let finished = WebScriptEnvelope(json: ["id": xhsID, "complete": true, "limited": false, "description": "正文"])
        XCTAssertNil(try OfficialPageResponse.detail(WebScriptEnvelope(json: [:]), at: url, item: item))
        XCTAssertNil(try OfficialPageResponse.detail(finished, at: url.deletingLastPathComponent(), item: item))
        XCTAssertEqual(try OfficialPageResponse.detail(finished, at: url, item: item)?.item.id, item.id)
        let login = try XCTUnwrap(URL(string: "https://www.xiaohongshu.com/login"))
        XCTAssertThrowsError(try OfficialPageResponse.detail(finished, at: login, item: item)) {
            XCTAssertEqual(($0 as? PlatformError)?.kind, .loginRequired)
        }
    }

    // MARK: 搜索 URL

    func testSearchURLsEncodeKeyword() {
        let xhs = OfficialPageURLs.searchURL(platform: .xhs, keyword: "露营 装备")
        XCTAssertNotNil(xhs)
        XCTAssertTrue(xhs?.absoluteString.contains("xiaohongshu.com/search_result?keyword=") == true)
        XCTAssertFalse(xhs?.absoluteString.contains(" ") == true, "keyword must be percent-encoded")

        let douyin = OfficialPageURLs.searchURL(platform: .douyin, keyword: "露营")
        XCTAssertTrue(douyin?.absoluteString.hasPrefix("https://www.douyin.com/search/") == true)
        XCTAssertNil(OfficialPageURLs.searchURL(platform: .bilibili, keyword: "x"))
        XCTAssertNil(OfficialPageURLs.searchURL(platform: .zhihu, keyword: "x"))
    }

    func testSessionProbeScriptsOnlyTargetWebPlatforms() {
        XCTAssertNil(SessionProbeScripts.script(for: .bilibili))
        XCTAssertNil(SessionProbeScripts.script(for: .zhihu))
        XCTAssertNotNil(SessionProbeScripts.script(for: .xhs))
        XCTAssertNotNil(SessionProbeScripts.script(for: .douyin))
    }
}

private extension String {
    func contains(xsecToken: String) -> Bool { contains(xsecToken) }
}
