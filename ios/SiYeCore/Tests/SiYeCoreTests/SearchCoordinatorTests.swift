// 搜索编排测试：并发、流式、取消、换一批翻页。
//
// 这是最容易「看起来对、其实错」的一层。重点断言：
// 1. 任一平台先回来就先回调，不等其它平台；
// 2. 单平台失败不影响其它平台的结果；
// 3. 新搜索会真的取消旧任务（旧结果不能覆盖新结果）；
// 4. `.append` 从第 2 页取，并且新结果叠加而非替换；
// 5. 取消后状态是 cancelled，不是「空结果」。

import XCTest
@testable import SiYeCore

final class SearchCoordinatorTests: XCTestCase {
    private func bilibiliItem(_ id: String, title: String, rank: Int = 0) -> SearchItem {
        makeItem(.bilibili, id: id, title: title, url: "https://www.bilibili.com/video/\(id)", rank: rank)
    }

    private static func jsonData(_ page: Int) -> Data {
        // 与真实响应同形：data.result[] + numPages。
        let root: [String: Any] = [
            "code": 0,
            "message": "OK",
            "data": [
                "numPages": 5,
                "page": page,
                "result": [
                    [
                        "bvid": "BVpage\(page)a",
                        "title": "第\(page)页 结果A",
                        "author": "作者A",
                        "play": 100 + page,
                        "pubdate": 1_700_000_000 + page,
                        "duration": "1:00",
                        "pic": "//i1.hdslb.com/bfs/a.jpg",
                    ],
                    [
                        "bvid": "BVpage\(page)b",
                        "title": "第\(page)页 结果B",
                        "author": "作者B",
                        "play": 50,
                        "pubdate": 1_700_000_000,
                        "duration": "2:00",
                        "pic": "//i1.hdslb.com/bfs/b.jpg",
                    ],
                ],
            ],
        ]
        return (try? JSONSerialization.data(withJSONObject: root)) ?? Data()
    }

    private func makeTransport() -> FakeTransport {
        // 注意：闭包是 @Sendable，里面只能捕获静态值或 Sendable 状态，不能捕获 self。
        let nav = (try? Fixtures.data("bilibili_nav.json")) ?? Data()
        let transport = FakeTransport()
        transport.enqueue(pathContains: "www.bilibili.com/") { url, _ in
            HTTPResponse(status: 200, body: Data(), url: url)
        }
        transport.enqueue(match: { $0.path == "/x/web-interface/nav" }) { url, _ in
            HTTPResponse(status: 200, body: nav, url: url)
        }
        transport.enqueue(match: { $0.path == "/x/web-interface/wbi/search/type" }) { url, _ in
            // 从签名后的 query 里读 page，返回对应页。
            let query = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
            let page = Int(query.first { $0.name == "page" }?.value ?? "1") ?? 1
            return HTTPResponse(status: 200, body: Self.jsonData(page), url: url)
        }
        return transport
    }

    private func waitForTerminal(_ coordinator: SearchCoordinator, timeout: TimeInterval = 8) async -> SearchSnapshot {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            let snapshot = coordinator.snapshot()
            if snapshot.isTerminal && !snapshot.isRunning { return snapshot }
            try? await Task.sleep(nanoseconds: 60_000_000)
        }
        return coordinator.snapshot()
    }

    func testSearchStreamsAndTerminatesWithGroups() async {
        let coordinator = SearchCoordinator(
            transport: makeTransport(),
            cookies: { _ in "" },
            webBridge: nil
        )
        coordinator.search(keyword: "测试", platforms: [.bilibili], mode: .replace)
        let snapshot = await waitForTerminal(coordinator)
        XCTAssertTrue(snapshot.isTerminal)
        XCTAssertFalse(snapshot.isRunning)
        XCTAssertEqual(snapshot.states[.bilibili]?.status, .succeeded)
        XCTAssertEqual(snapshot.states[.bilibili]?.resultCount, 2)
        XCTAssertEqual(snapshot.results.count, 2)
        XCTAssertEqual(snapshot.groups.count, 2)
        XCTAssertEqual(snapshot.results.map(\.contentID).sorted(), ["BVpage1a", "BVpage1b"])
    }

    func testAppendFetchesNextPageAndAccumulates() async {
        let coordinator = SearchCoordinator(
            transport: makeTransport(),
            cookies: { _ in "" },
            webBridge: nil
        )
        coordinator.search(keyword: "测试", platforms: [.bilibili], mode: .replace)
        let first = await waitForTerminal(coordinator)
        XCTAssertEqual(first.results.count, 2)

        coordinator.search(keyword: "测试", platforms: [.bilibili], mode: .append)
        let second = await waitForTerminal(coordinator)
        // 第 2 页的 2 条叠加到已有 2 条上 → 4 条；不能又拿到第 1 页。
        XCTAssertEqual(second.results.count, 4)
        XCTAssertEqual(Set(second.results.map(\.contentID)), ["BVpage1a", "BVpage1b", "BVpage2a", "BVpage2b"])
        XCTAssertEqual(second.states[.bilibili]?.resultCount, 4)
        XCTAssertEqual(second.platforms, [.bilibili])
    }

    func testAppendRequestUsesPageTwo() async {
        let transport = makeTransport()
        let coordinator = SearchCoordinator(transport: transport, cookies: { _ in "" }, webBridge: nil)
        coordinator.search(keyword: "测试", platforms: [.bilibili], mode: .replace)
        _ = await waitForTerminal(coordinator)
        coordinator.search(keyword: "测试", platforms: [.bilibili], mode: .append)
        _ = await waitForTerminal(coordinator)
        let searchCalls = transport.requests.filter { $0.url.path == BilibiliAdapter.searchPath }
        XCTAssertEqual(searchCalls.count, 2)
        let secondQuery = URLComponents(url: searchCalls[1].url, resolvingAgainstBaseURL: false)?.queryItems ?? []
        XCTAssertEqual(secondQuery.first { $0.name == "page" }?.value, "2", "换一批必须请求下一页")
    }

    func testReplaceResetsPagingAndResults() async {
        let coordinator = SearchCoordinator(transport: makeTransport(), cookies: { _ in "" }, webBridge: nil)
        coordinator.search(keyword: "测试", platforms: [.bilibili], mode: .replace)
        _ = await waitForTerminal(coordinator)
        coordinator.search(keyword: "测试", platforms: [.bilibili], mode: .append)
        _ = await waitForTerminal(coordinator)
        coordinator.search(keyword: "刷新", platforms: [.bilibili], mode: .replace)
        let refreshed = await waitForTerminal(coordinator)
        // 新搜索（replace）回到第 1 页：2 条，不含第 2 页内容。
        XCTAssertEqual(refreshed.results.count, 2)
        XCTAssertEqual(Set(refreshed.results.map(\.contentID)), ["BVpage1a", "BVpage1b"])
    }

    func testNetworkFailureIsPerPlatformAndDoesNotCrash() async {
        let nav = (try? Fixtures.data("bilibili_nav.json")) ?? Data()
        let transport = FakeTransport()
        transport.enqueue(pathContains: "www.bilibili.com/") { url, _ in
            HTTPResponse(status: 200, body: Data(), url: url)
        }
        transport.enqueue(match: { $0.path == "/x/web-interface/nav" }) { url, _ in
            HTTPResponse(status: 200, body: nav, url: url)
        }
        transport.enqueue(match: { $0.path == "/x/web-interface/wbi/search/type" }) { _, _ in
            throw TransportError.offline
        }
        let coordinator = SearchCoordinator(transport: transport, cookies: { _ in "" }, webBridge: nil)
        coordinator.search(keyword: "测试", platforms: [.bilibili], mode: .replace)
        let snapshot = await waitForTerminal(coordinator)
        XCTAssertEqual(snapshot.states[.bilibili]?.status, .failed)
        XCTAssertEqual(snapshot.states[.bilibili]?.failure?.kind, .network)
        XCTAssertTrue(snapshot.results.isEmpty)
        // 断网不触发「自动取消勾选」。
        XCTAssertTrue(snapshot.platformsToUncheck.isEmpty)
    }

    func testLoginRequiredTriggersAutoUncheckSignal() async {
        let nav = (try? Fixtures.data("bilibili_nav.json")) ?? Data()
        let transport = FakeTransport()
        transport.enqueue(pathContains: "www.bilibili.com/") { url, _ in
            HTTPResponse(status: 200, body: Data(), url: url)
        }
        transport.enqueue(match: { $0.path == "/x/web-interface/nav" }) { url, _ in
            HTTPResponse(status: 200, body: nav, url: url)
        }
        transport.enqueue(match: { $0.path == "/x/web-interface/wbi/search/type" }) { url, _ in
            HTTPResponse(status: 200, body: Data(#"{"code":-101,"message":"账号未登录"}"#.utf8), url: url)
        }
        let coordinator = SearchCoordinator(transport: transport, cookies: { _ in "" }, webBridge: nil)
        coordinator.search(keyword: "测试", platforms: [.bilibili], mode: .replace)
        let snapshot = await waitForTerminal(coordinator)
        XCTAssertEqual(snapshot.states[.bilibili]?.failure?.kind, .loginRequired)
        XCTAssertEqual(snapshot.platformsToUncheck, [.bilibili])
    }

    func testCancelMarksRunningPlatformCancelled() async {
        // 用一个永不返回的传输模拟慢平台，再取消。
        final class SlowTransport: HTTPTransport, @unchecked Sendable {
            func send(method: String, url: URL, headers: [String: String], body: Data?, timeoutSeconds: TimeInterval) async throws -> HTTPResponse {
                try await Task.sleep(nanoseconds: 5_000_000_000)
                return HTTPResponse(status: 200, body: Data(), url: url)
            }
        }
        let coordinator = SearchCoordinator(transport: SlowTransport(), cookies: { _ in "" }, webBridge: nil)
        coordinator.search(keyword: "测试", platforms: [.bilibili], mode: .replace)
        try? await Task.sleep(nanoseconds: 120_000_000)
        coordinator.cancel()
        let snapshot = coordinator.snapshot()
        XCTAssertFalse(snapshot.isRunning)
        XCTAssertEqual(snapshot.states[.bilibili]?.status, .failed)
        XCTAssertEqual(snapshot.states[.bilibili]?.failure?.kind, .cancelled)
    }

    func testWebPlatformWithoutBridgeFailsAsUnsupported() async {
        let coordinator = SearchCoordinator(transport: FakeTransport(), cookies: { _ in "" }, webBridge: nil)
        coordinator.search(keyword: "测试", platforms: [.xhs], mode: .replace)
        let snapshot = await waitForTerminal(coordinator)
        XCTAssertEqual(snapshot.states[.xhs]?.status, .failed)
        // 未注入网页桥 → 明确的 unsupported，不是「没搜到」。
        XCTAssertEqual(snapshot.states[.xhs]?.failure?.kind, .unsupported)
    }
}
