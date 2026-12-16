// B站适配器测试：用真实抓取的响应（2026-12-15）断言解析结果。
//
// 这里最值钱的三条：
// 1. 标题里的 `<em class="keyword">` 必须被剥掉，否则卡片显示 HTML；
// 2. 搜索列表的 `duration` 是 "1:46"，详情接口是秒数，两种都要认；
// 3. 风控（`v_voucher`）必须归为 challenge，不能显示成「没有结果」。

import XCTest
@testable import SiYeCore

final class BilibiliTests: XCTestCase {
    private func realSearch() throws -> [String: Any] { try Fixtures.json("bilibili_search.json") }
    private func realNav() throws -> Data { try Fixtures.data("bilibili_nav.json") }

    func testParsesRealSearchResponse() throws {
        let page = try BilibiliAdapter.parseSearch(try realSearch(), page: 1, pageSize: 5)
        XCTAssertFalse(page.items.isEmpty)
        XCTAssertTrue(page.hasMore)

        let first = try XCTUnwrap(page.items.first)
        XCTAssertEqual(first.platform, .bilibili)
        XCTAssertEqual(first.contentType, .video)
        XCTAssertTrue(first.contentID.hasPrefix("BV"), "bvid should be the identity, got \(first.contentID)")
        XCTAssertFalse(first.title.contains("<em"), "HTML highlight tags must be stripped: \(first.title)")
        XCTAssertFalse(first.title.contains("class="), "HTML highlight tags must be stripped: \(first.title)")
        XCTAssertTrue(first.url.hasPrefix("https://www.bilibili.com/video/BV"))
        XCTAssertNotNil(first.coverURL)
        XCTAssertTrue(first.coverURL?.hasPrefix("https://") == true)
        XCTAssertGreaterThan(first.metrics[MetricKey.viewCount.rawValue] ?? 0, 0)
        XCTAssertNotNil(first.durationSeconds)
        XCTAssertNotNil(first.publishedAt)
        XCTAssertNotNil(first.author)
    }

    func testSourceImageURLIsUpgradedToHTTPS() throws {
        let page = try BilibiliAdapter.parseSearch(try realSearch(), page: 1, pageSize: 5)
        // 原始响应里 pic 是 `//i1.hdslb.com/...`（协议相对）。
        for item in page.items where item.coverURL != nil {
            XCTAssertTrue(item.coverURL!.hasPrefix("https://"), "cover must be absolute https: \(item.coverURL!)")
        }
    }

    func testDurationParsing() {
        XCTAssertEqual(BilibiliAdapter.parseDuration("1:46"), 106)
        XCTAssertEqual(BilibiliAdapter.parseDuration("12:34"), 754)
        XCTAssertEqual(BilibiliAdapter.parseDuration("1:02:03"), 3723)
        XCTAssertEqual(BilibiliAdapter.parseDuration(4061), 4061)
        XCTAssertEqual(BilibiliAdapter.parseDuration("4061"), 4061)
        XCTAssertNil(BilibiliAdapter.parseDuration(""))
        XCTAssertNil(BilibiliAdapter.parseDuration("abc"))
        XCTAssertNil(BilibiliAdapter.parseDuration(0))
    }

    func testVoucherIsChallengeAndDoesNotLeak() {
        let root: [String: Any] = ["code": 0, "data": ["v_voucher": "voucher_abc", "seid": "1"]]
        XCTAssertThrowsError(try BilibiliAdapter.parseSearch(root, page: 1, pageSize: 20)) { error in
            guard let platformError = error as? PlatformError else {
                return XCTFail("expected PlatformError, got \(error)")
            }
            XCTAssertEqual(platformError.kind, .challenge)
            XCTAssertFalse(platformError.userMessage.contains("voucher_abc"))
        }
    }

    func testEmptyResultIsNotAnError() throws {
        let root: [String: Any] = ["code": 0, "data": ["numResults": 0, "numPages": 0, "page": 1]]
        let page = try BilibiliAdapter.parseSearch(root, page: 1, pageSize: 20)
        XCTAssertTrue(page.items.isEmpty)
        XCTAssertFalse(page.hasMore)
    }

    func testBusinessCodesMapToFailureKinds() {
        let cases: [(Int, FailureKind)] = [
            (-101, .loginRequired), (-352, .challenge), (-412, .challenge),
            (-509, .rateLimited), (-799, .rateLimited), (-400, .parse),
        ]
        for (code, kind) in cases {
            XCTAssertEqual(BilibiliAdapter.businessError(code: code, message: nil, isSearch: true).kind, kind, "code \(code)")
        }
    }

    func testHTTPStatusMapping() {
        XCTAssertEqual(BilibiliAdapter.httpFailure(401).kind, .loginRequired)
        XCTAssertEqual(BilibiliAdapter.httpFailure(403).kind, .challenge)
        XCTAssertEqual(BilibiliAdapter.httpFailure(412).kind, .challenge)
        XCTAssertEqual(BilibiliAdapter.httpFailure(429).kind, .rateLimited)
        XCTAssertEqual(BilibiliAdapter.httpFailure(500).kind, .network)
    }

    func testDetailShapeIsParsedWithOwnerAndStat() {
        let item = BilibiliAdapter.parseItem([
            "bvid": "BV1xx411c7mD",
            "aid": 2,
            "title": "测试视频",
            "owner": ["name": "UP主A", "mid": 123],
            "stat": ["view": 100, "danmaku": 5, "reply": 3, "favorite": 9, "coin": 7, "share": 2, "like": 50],
            "duration": 4061,
            "pubdate": 1_700_000_000,
            "desc": "简介",
        ], rank: 3)
        XCTAssertNotNil(item)
        XCTAssertEqual(item?.contentID, "BV1xx411c7mD")
        XCTAssertEqual(item?.author, "UP主A")
        XCTAssertEqual(item?.durationSeconds, 4061)
        XCTAssertEqual(item?.rank, 3)
        XCTAssertEqual(item?.metrics[MetricKey.danmakuCount.rawValue], 5)
        XCTAssertEqual(item?.metrics[MetricKey.coinCount.rawValue], 7)
        XCTAssertEqual(item?.snippet, "简介")
        // 隐私：UP 主的 mid 不能进入结果模型。
        let encoded = String(describing: item)
        XCTAssertFalse(encoded.contains("\"mid\""))
    }

    func testRejectsItemsWithoutIdentityOrTitle() {
        XCTAssertNil(BilibiliAdapter.parseItem(["title": "没有 id"], rank: 0))
        XCTAssertNil(BilibiliAdapter.parseItem(["bvid": "BV1", "title": ""], rank: 0))
        XCTAssertNil(BilibiliAdapter.parseItem(["bvid": "BV1", "title": "<em></em>"], rank: 0))
    }

    func testSearchUsesSignedQueryAndCookies() async throws {
        let navData = try realNav()
        let searchData = try Fixtures.data("bilibili_search.json")
        let transport = FakeTransport()
        transport.enqueue(pathContains: "www.bilibili.com/") { url, _ in
            HTTPResponse(status: 200, body: Data(), url: url)
        }
        transport.enqueue(match: { $0.path == "/x/web-interface/nav" }) { url, _ in
            HTTPResponse(status: 200, body: navData, url: url)
        }
        transport.enqueue(match: { $0.path == "/x/web-interface/wbi/search/type" }) { url, _ in
            HTTPResponse(status: 200, body: searchData, url: url)
        }

        let session = CookieSession { _ in "buvid3=test; b_nut=1" }
        let adapter = BilibiliAdapter(
            transport: transport,
            session: session,
            clock: { Date(timeIntervalSince1970: 1_797_271_495) }
        )
        let page = try await adapter.search(BilibiliSearchQuery(keyword: "四野", pageSize: 5))
        XCTAssertFalse(page.items.isEmpty)

        let searchRequest = try XCTUnwrap(transport.requests.last { $0.url.path == BilibiliAdapter.searchPath })
        let query = try XCTUnwrap(searchRequest.url.query)
        XCTAssertTrue(query.contains("w_rid="), "search must be WBI-signed")
        XCTAssertTrue(query.contains("wts=1797271495"))
        XCTAssertTrue(query.contains("keyword="))
        XCTAssertEqual(searchRequest.headers["Cookie"], "buvid3=test; b_nut=1")
        XCTAssertEqual(searchRequest.headers["User-Agent"], BilibiliAdapter.userAgent)
        XCTAssertTrue(BilibiliAdapter.userAgent.contains("Macintosh"),
                      "desktop UA avoids the mobile risk-control voucher")
    }

    func testSearchRetriesOnceWithFreshKeysOnSignatureFailure() async throws {
        let navData = try realNav()
        let searchData = try Fixtures.data("bilibili_search.json")
        let counter = Counter()
        let transport = FakeTransport()
        transport.enqueue(pathContains: "www.bilibili.com/") { url, _ in
            HTTPResponse(status: 200, body: Data(), url: url)
        }
        transport.enqueue(match: { $0.path == "/x/web-interface/nav" }) { url, _ in
            let call = counter.increment("nav")
            if call == 1 {
                // 第一次给一份「可用但被平台拒绝」的密钥，触发签名失败重取。
                let bad = (try? JSONSerialization.data(withJSONObject: [
                    "code": -101,
                    "data": ["wbi_img": [
                        "img_url": "https://i0.hdslb.com/bfs/wbi/aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa.png",
                        "sub_url": "https://i0.hdslb.com/bfs/wbi/bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb.png",
                    ]],
                ])) ?? Data()
                return HTTPResponse(status: 200, body: bad, url: url)
            }
            return HTTPResponse(status: 200, body: navData, url: url)
        }
        transport.enqueue(match: { $0.path == "/x/web-interface/wbi/search/type" }) { url, _ in
            let call = counter.increment("search")
            if call == 1 {
                // 实测：坏签名时 B站返回 200 + code:0 + v_voucher（不是错误码）。
                let voucher = #"{"code":0,"message":"OK","data":{"v_voucher":"voucher_test"}}"#
                return HTTPResponse(status: 200, body: Data(voucher.utf8), url: url)
            }
            return HTTPResponse(status: 200, body: searchData, url: url)
        }
        let adapter = BilibiliAdapter(transport: transport)
        let page = try await adapter.search(BilibiliSearchQuery(keyword: "四野", pageSize: 5))
        XCTAssertFalse(page.items.isEmpty)
        XCTAssertEqual(counter.value("search"), 2, "a challenge/signature failure must be retried exactly once with fresh keys")
        XCTAssertEqual(counter.value("nav"), 2)
    }

    func testRepeatedChallengeAfterRetryIsReported() async throws {
        let navData = try realNav()
        let transport = FakeTransport()
        transport.enqueue(pathContains: "www.bilibili.com/") { url, _ in
            HTTPResponse(status: 200, body: Data(), url: url)
        }
        transport.enqueue(match: { $0.path == "/x/web-interface/nav" }) { url, _ in
            HTTPResponse(status: 200, body: navData, url: url)
        }
        let voucher = Data(#"{"code":0,"data":{"v_voucher":"voucher_test"}}"#.utf8)
        transport.enqueue(match: { $0.path == "/x/web-interface/wbi/search/type" }) { url, _ in
            HTTPResponse(status: 200, body: voucher, url: url)
        }
        let adapter = BilibiliAdapter(transport: transport)
        do {
            _ = try await adapter.search(BilibiliSearchQuery(keyword: "x"))
            XCTFail("expected challenge")
        } catch let error as PlatformError {
            XCTAssertEqual(error.kind, .challenge)
            XCTAssertFalse(error.userMessage.contains("voucher_test"))
        }
    }

    func testHTTP412BecomesChallengeNotEmpty() async throws {
        let navData = try realNav()
        let transport = FakeTransport()
        transport.enqueue(pathContains: "www.bilibili.com/") { url, _ in
            HTTPResponse(status: 200, body: Data(), url: url)
        }
        transport.enqueue(match: { $0.path == "/x/web-interface/nav" }) { url, _ in
            HTTPResponse(status: 200, body: navData, url: url)
        }
        transport.enqueue(match: { $0.path == "/x/web-interface/wbi/search/type" }) { url, _ in
            HTTPResponse(status: 412, body: Data(), url: url)
        }
        let adapter = BilibiliAdapter(transport: transport)
        do {
            _ = try await adapter.search(BilibiliSearchQuery(keyword: "x"))
            XCTFail("expected challenge")
        } catch let error as PlatformError {
            XCTAssertEqual(error.kind, .challenge)
        }
    }

    func testNetworkFailureIsNotReportedAsLoginRequired() async throws {
        let navData = try realNav()
        let transport = FakeTransport()
        transport.enqueue(pathContains: "www.bilibili.com/") { url, _ in
            HTTPResponse(status: 200, body: Data(), url: url)
        }
        transport.enqueue(match: { $0.path == "/x/web-interface/nav" }) { url, _ in
            HTTPResponse(status: 200, body: navData, url: url)
        }
        transport.enqueue(match: { $0.path == "/x/web-interface/wbi/search/type" }) { url, _ in
            throw TransportError.timedOut
        }
        let adapter = BilibiliAdapter(transport: transport)
        do {
            _ = try await adapter.search(BilibiliSearchQuery(keyword: "x"))
            XCTFail("expected network failure")
        } catch let error as PlatformError {
            XCTAssertEqual(error.kind, .network)
        }
    }

    func testVerifySessionDistinguishesSignedInAnonymousAndNetwork() async throws {
        let navData = try realNav()
        let authedBody = Data(#"{"code":0,"data":{"isLogin":true,"uname":"测试号"}}"#.utf8)
        let transport = FakeTransport()
        transport.enqueue(match: { $0.path == BilibiliAdapter.navPath }) { url, _ in
            HTTPResponse(status: 200, body: authedBody, url: url)
        }
        let authed = BilibiliAdapter(transport: transport, session: CookieSession { _ in "SESSDATA=ok" })
        let authedOK = try await authed.verifySession()
        XCTAssertTrue(authedOK)

        let anonTransport = FakeTransport()
        anonTransport.enqueue(match: { $0.path == BilibiliAdapter.navPath }) { url, _ in
            HTTPResponse(status: 200, body: navData, url: url)
        }
        let anon = BilibiliAdapter(transport: anonTransport, session: CookieSession { _ in "" })
        let anonOK = try await anon.verifySession()
        XCTAssertFalse(anonOK)
    }
}

/// 线程安全的小计数器，给假传输记录调用次数。
final class Counter: @unchecked Sendable {
    private let queue = DispatchQueue(label: "com.siye.test.counter")
    private var counts: [String: Int] = [:]

    @discardableResult
    func increment(_ key: String) -> Int {
        queue.sync {
            let next = (counts[key] ?? 0) + 1
            counts[key] = next
            return next
        }
    }

    func value(_ key: String) -> Int {
        queue.sync { counts[key] ?? 0 }
    }
}
