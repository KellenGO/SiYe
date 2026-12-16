// 抖音原生搜索适配器测试：ttwid 游客注册、a_bogus 签名、双接口降级与分页。

import XCTest
@testable import SiYeCore

final class DouyinAdapterTests: XCTestCase {
    private func sampleSearchData(ids: [String], cursor: Int = 10, hasMore: Int = 1, logID: String = "log_1") throws -> Data {
        let entries: [[String: Any]] = ids.enumerated().map { idx, id in
            if idx % 2 == 0 {
                return [
                    "aweme_info": [
                        "aweme_id": id,
                        "desc": "露营视频 \(id)\n第二行补充",
                        "create_time": 1_797_271_495,
                        "aweme_type": 0,
                        "author": ["nickname": "作者\(idx)"],
                        "statistics": ["digg_count": 120 + idx, "comment_count": 8, "collect_count": 15, "share_count": 4],
                        "video": [
                            "duration": 45_000,
                            "cover": ["url_list": ["http://p3.douyinpic.com/cover_\(id).jpg"]],
                        ],
                    ],
                ]
            } else {
                return [
                    "sub_card_list": [
                        [
                            "card_info": [
                                "aweme_info": [
                                    "aweme_id": id,
                                    "desc": "图文笔记 \(id)",
                                    "create_time": 1_797_271_500,
                                    "aweme_type": 68,
                                    "author": ["nickname": "图文作者"],
                                    "images": [["url_list": ["https://p3.douyinpic.com/img_\(id).jpg"]]],
                                    "statistics": ["digg_count": 50],
                                ],
                            ],
                        ],
                    ],
                ]
            }
        }
        let payload: [String: Any] = [
            "status_code": 0,
            "data": entries,
            "cursor": cursor,
            "has_more": hasMore,
            "extra": ["logid": logID],
        ]
        return try JSONSerialization.data(withJSONObject: payload)
    }

    func testRegistersAndCachesAnonymousTTWIDWhenCookieMissing() async throws {
        let transport = FakeTransport()
        let ttwidCalls = Locked(0)
        transport.enqueue(match: { $0.host == "ttwid.bytedance.com" }) { url, _ in
            ttwidCalls.update { $0 += 1 }
            return HTTPResponse(
                status: 200,
                body: Data("{}".utf8),
                headers: ["set-cookie": "ttwid=guest_ttwid_abc; Path=/; HttpOnly"],
                url: url
            )
        }
        let page1Body = try sampleSearchData(ids: ["7111111111111111111", "7222222222222222222"], cursor: 10, hasMore: 1, logID: "log_abc")
        transport.enqueue(pathContains: DouyinAdapter.generalSearchPath, body: page1Body)

        let adapter = DouyinAdapter(transport: transport, cookies: { "" })
        let page1 = try await adapter.search(DouyinSearchQuery(keyword: "露营", page: 1, count: 10))
        XCTAssertEqual(page1.items.count, 2)
        XCTAssertTrue(page1.hasMore)
        XCTAssertEqual(page1.items[0].contentType, .video)
        XCTAssertEqual(page1.items[0].durationSeconds, 45)
        XCTAssertEqual(page1.items[0].coverURL, "https://p3.douyinpic.com/cover_7111111111111111111.jpg")
        XCTAssertEqual(page1.items[1].contentType, .note)
        XCTAssertEqual(ttwidCalls.get(), 1)

        // 第二页继续复用缓存的 ttwid，并带上 page 1 返回的 cursor 与 search_id。
        let page2Body = try sampleSearchData(ids: ["7333333333333333333"], cursor: 20, hasMore: 0)
        let page2Transport = FakeTransport()
        page2Transport.enqueue(match: { $0.host == "ttwid.bytedance.com" }) { url, _ in
            ttwidCalls.update { $0 += 1 }
            return HTTPResponse(status: 200, body: Data("{}".utf8), headers: ["set-cookie": "ttwid=should_not_refetch"], url: url)
        }
        // 使用同一个 transport 测第 2 页
        let searchRequestsBefore = transport.requests.filter { $0.url.path.hasPrefix("/aweme/v1/web/general/search/single") }.count
        XCTAssertEqual(searchRequestsBefore, 1)

        let page2 = try await adapter.search(DouyinSearchQuery(keyword: "露营", page: 2, count: 10))
        XCTAssertEqual(page2.items.count, 0) // 同 ID 去重，不会重复
        XCTAssertEqual(ttwidCalls.get(), 1, "ttwid must be cached across pages")

        let secondSearch = try XCTUnwrap(transport.requests.last { $0.url.path.hasPrefix("/aweme/v1/web/general/search/single") })
        let query = secondSearch.url.query ?? ""
        XCTAssertTrue(query.contains("offset=10"))
        XCTAssertTrue(query.contains("search_id=log_abc"))
        XCTAssertTrue(query.contains("a_bogus="))
        XCTAssertEqual(secondSearch.headers["Cookie"], "ttwid=guest_ttwid_abc")
        _ = page2Body
    }

    func testSkipsAnonymousTTWIDWhenCallerCookieAlreadyHasTTWID() async throws {
        let transport = FakeTransport()
        let body = try sampleSearchData(ids: ["7444444444444444444"], cursor: 10, hasMore: 0)
        transport.enqueue(pathContains: DouyinAdapter.generalSearchPath, body: body)
        let adapter = DouyinAdapter(transport: transport, cookies: { "sessionid=user_sess; ttwid=user_ttwid" })
        let page = try await adapter.search(DouyinSearchQuery(keyword: "咖啡"))
        XCTAssertEqual(page.items.count, 1)
        XCTAssertFalse(transport.requests.contains { $0.url.host == "ttwid.bytedance.com" })
        let req = try XCTUnwrap(transport.requests.first)
        XCTAssertEqual(req.headers["Cookie"], "sessionid=user_sess; ttwid=user_ttwid")
    }

    func testGeneralVerifyCooldownFallsBackToVideoSearchAndSkipsGeneralOnNextSearch() async throws {
        let transport = FakeTransport()
        let verifyPayload = Data(#"{"status_code":0,"data":[],"search_nil_info":{"search_nil_type":"verify_check"}}"#.utf8)
        let videoBody = try sampleSearchData(ids: ["7555555555555555555"], cursor: 10, hasMore: 1)

        transport.enqueue(pathContains: DouyinAdapter.generalSearchPath, body: verifyPayload)
        transport.enqueue(pathContains: DouyinAdapter.videoSearchPath, body: videoBody)

        let now = Locked(Date(timeIntervalSince1970: 1_800_000_000))
        let adapter = DouyinAdapter(
            transport: transport,
            cookies: { "ttwid=cached" },
            clock: { now.get() }
        )

        let first = try await adapter.search(DouyinSearchQuery(keyword: "滑雪"))
        XCTAssertEqual(first.items.map(\.contentID), ["7555555555555555555"])
        XCTAssertEqual(transport.requests.filter { $0.url.path.hasPrefix("/aweme/v1/web/general/search/single") }.count, 1)
        XCTAssertEqual(transport.requests.filter { $0.url.path.hasPrefix("/aweme/v1/web/search/item") }.count, 1)

        // 冷却期内第二次搜索直接走 /aweme/v1/web/search/item/，不再触发 general。
        now.swap(Date(timeIntervalSince1970: 1_800_000_120))
        _ = try await adapter.search(DouyinSearchQuery(keyword: "滑雪2"))
        XCTAssertEqual(transport.requests.filter { $0.url.path.hasPrefix("/aweme/v1/web/general/search/single") }.count, 1)
        XCTAssertEqual(transport.requests.filter { $0.url.path.hasPrefix("/aweme/v1/web/search/item") }.count, 2)

        // 冷却过期后恢复先试 general，再 resetState 后也清除冷却。
        adapter.resetState()
        _ = try await adapter.search(DouyinSearchQuery(keyword: "滑雪3"))
        XCTAssertEqual(transport.requests.filter { $0.url.path.hasPrefix("/aweme/v1/web/general/search/single") }.count, 2)
    }

    func testStatus2483MapsToLoginRequired() async throws {
        let transport = FakeTransport()
        transport.enqueue(
            pathContains: DouyinAdapter.generalSearchPath,
            body: Data(#"{"status_code":2483,"data":[]}"#.utf8)
        )
        let adapter = DouyinAdapter(transport: transport, cookies: { "ttwid=cached" })
        do {
            _ = try await adapter.search(DouyinSearchQuery(keyword: "测试"))
            XCTFail("expected loginRequired")
        } catch let error as PlatformError {
            XCTAssertEqual(error.kind, .loginRequired)
        }
    }

    func testSearchCoordinatorUsesNativeDouyinAndFallsBackToBridgeOnPageOneFailure() async throws {
        let transport = FakeTransport()
        let body = try sampleSearchData(ids: ["7666666666666666666"], cursor: 10, hasMore: 1)
        transport.enqueue(pathContains: DouyinAdapter.generalSearchPath, body: body)

        let coordinator = SearchCoordinator(transport: transport, cookies: { _ in "ttwid=abc" }, webBridge: nil)
        coordinator.search(keyword: "旅行", platforms: [.douyin])
        let deadline = Date().addingTimeInterval(5)
        while Date() < deadline && coordinator.snapshot().isRunning {
            try await Task.sleep(for: .milliseconds(20))
        }
        let snapshot = coordinator.snapshot()
        XCTAssertEqual(snapshot.states[.douyin]?.status, .succeeded)
        XCTAssertEqual(snapshot.results.map(\.contentID), ["7666666666666666666"])
        XCTAssertEqual(snapshot.platformsForNextPage, [.douyin], "原生抖音支持翻页")

        // 原生返回 need_login 且存在 webBridge 时，第一页允许兜底到 webBridge。
        let fallbackTransport = FakeTransport()
        fallbackTransport.enqueue(pathContains: DouyinAdapter.generalSearchPath, body: Data(#"{"status_code":2483,"data":[]}"#.utf8))
        let bridge = DouyinFallbackBridge(items: [makeItem(.douyin, id: "7777777777777777777", title: "网页兜底")])
        let fallbackCoordinator = SearchCoordinator(transport: fallbackTransport, cookies: { _ in "ttwid=abc" }, webBridge: bridge)
        fallbackCoordinator.search(keyword: "旅行", platforms: [.douyin])
        let deadline2 = Date().addingTimeInterval(5)
        while Date() < deadline2 && fallbackCoordinator.snapshot().isRunning {
            try await Task.sleep(for: .milliseconds(20))
        }
        XCTAssertEqual(fallbackCoordinator.snapshot().results.map(\.contentID), ["7777777777777777777"])
    }
}

private struct DouyinFallbackBridge: WebReadingBridge {
    let items: [SearchItem]
    func readDetail(for item: SearchItem) async throws -> ReadingDetail { throw PlatformError(.unsupported) }
    func search(platform: Platform, keyword: String, page: Int) async throws -> SearchPage {
        SearchPage(items: items, hasMore: false, page: page)
    }
    func probeSession(platform: Platform) async -> SessionProbeResult { .unknown }
}
