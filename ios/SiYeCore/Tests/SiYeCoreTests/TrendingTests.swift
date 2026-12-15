import XCTest
@testable import SiYeCore

final class TrendingTests: XCTestCase {
    func testHotWordsAreUniqueBeforeApplyingLimit() throws {
        let list = Array(repeating: ["word": "复读"], count: 24) + [["word": "春游"]]
        let direct = try JSONSerialization.data(withJSONObject: ["word_list": list])
        let nested = try JSONSerialization.data(withJSONObject: ["data": ["word_list": list]])
        for body in [direct, nested] {
            XCTAssertEqual(try TrendingService.parseDouyin(body).map(\.word), ["复读", "春游"])
        }
        let zhihu = #"{"data":[{"target":{"type":"question","title":"春天去哪里？"},"detail_text":"1.5 万热度"}]}"#
        XCTAssertEqual(try TrendingService.parseZhihu(Data(zhihu.utf8)).first?.heat, 15_000)
    }

    func testFailureDoesNotEraseLastGoodList() async {
        let transport = FakeTransport()
        transport.enqueue(pathContains: "square", status: 200, text: #"{"data":{"trending":{"list":[{"keyword":"远足"}]}}}"#)
        let service = TrendingService(transport: transport)
        let first = await service.load(platform: .bilibili)
        XCTAssertFalse(first.failed)
        XCTAssertEqual(first.words.first?.word, "远足")
        transport.failAll(with: TransportError.offline)
        let failed = await service.load(platform: .bilibili, refresh: true)
        XCTAssertTrue(failed.failed)
        XCTAssertEqual(failed.words, first.words)
        let cached = await service.load(platform: .bilibili)
        XCTAssertEqual(cached, first)
        XCTAssertEqual(transport.requests.count, 2)
    }

    func testEachSourcePublishesEvenWhenAnotherFailsAndNoCredentialsAreSent() async {
        let transport = FakeTransport()
        transport.enqueue(pathContains: "square", status: 200, text: #"{"data":{"trending":{"list":[{"keyword":"晴天"}]}}}"#)
        let service = TrendingService(transport: transport)
        let seen = Locked<[Platform]>([])
        let lists = await service.loadAll { result in seen.update { $0.append(result.platform) } }
        XCTAssertEqual(Set(seen.get()), Set(TrendingEndpoints.platforms))
        XCTAssertEqual(seen.get().count, TrendingEndpoints.platforms.count)
        XCTAssertEqual(lists[.douyin]?.failed, true)
        XCTAssertEqual(lists[.bilibili]?.words.first?.word, "晴天")
        XCTAssertTrue(transport.requests.allSatisfy { !$0.headers.keys.map { $0.lowercased() }.contains("cookie") })
    }
}
