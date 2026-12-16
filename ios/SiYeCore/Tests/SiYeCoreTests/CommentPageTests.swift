import Foundation
import XCTest
@testable import SiYeCore

final class CommentPageTests: XCTestCase {
    private func makeReader(_ transport: FakeTransport) -> ReadingService {
        ReadingService(transport: transport, cookies: { $0 == .bilibili ? "buvid3=mock" : "d_c0=demo; z_c0=demo" })
    }

    func testBilibiliMatchesVideoKeepsRepliesAndReusesIdentityOnNextPage() async throws {
        let transport = FakeTransport()
        let item = makeItem(.bilibili, id: "BV1111111111", title: "溪流")
        let reader = makeReader(transport)
        transport.enqueue(pathContains: "view?bvid=BV1111111111", status: 200, text:
            #"{"code":0,"data":{"bvid":"BV1111111111","aid":123}}"#)
        transport.enqueue(pathContains: "oid=123&mode=3&next=0", status: 200, text: """
            {"code":0,"data":{"cursor":{"is_end":false,"next":2},"replies":[
              {"rpid":1,"oid":123,"member":{"uname":"读者"},"content":{"message":"溪水很清澈"},"like":16,
               "replies":[{"rpid":4,"member":{"uname":"作者"},"content":{"message":"这是五月拍的"}}]},
              {"rpid":1,"content":{"message":"重复"}},{"rpid":2,"oid":124,"content":{"message":"别的视频"}}]}}
            """)
        transport.enqueue(pathContains: "oid=123&mode=3&next=2", status: 200, text:
            #"{"code":0,"data":{"cursor":{"is_end":true},"replies":null}}"#)
        XCTAssertTrue(transport.requests.isEmpty)
        let first = try await reader.comments(for: item)
        XCTAssertEqual(first.comments.map(\.text), ["溪水很清澈"])
        XCTAssertEqual(first.comments.first?.likes, 16)
        XCTAssertEqual(first.comments.first?.replies.map(\.author), ["作者"])
        let cursor = try XCTUnwrap(first.next)
        let last = try await reader.comments(for: item, cursor: cursor)
        XCTAssertTrue(last.comments.isEmpty)
        XCTAssertNil(last.next)
        XCTAssertEqual(transport.requests.count, 3)
        XCTAssertTrue(transport.requests.allSatisfy { $0.url.host == "api.bilibili.com" && $0.headers["Cookie"] == "buvid3=mock" })
    }

    func testBilibiliRejectsUnrelatedVideoBeforeFetchingThreads() async throws {
        let transport = FakeTransport()
        transport.enqueue(pathContains: "/view", status: 200, text: #"{"code":0,"data":{"bvid":"BV2222222222","aid":124}}"#)
        do {
            _ = try await makeReader(transport).comments(for: makeItem(id: "BV1111111111", title: "溪流"))
            XCTFail("返回的编号和视频不同")
        } catch let error as PlatformError {
            XCTAssertEqual(error.kind, .parse)
        }
        XCTAssertEqual(transport.requests.count, 1)
    }

    func testZhihuCommentsLimitRepliesAndCursorToOriginalItemAndAccount() async throws {
        let transport = FakeTransport()
        let item = makeItem(.zhihu, id: "article:234", title: "春天", type: .article)
        let reader = makeReader(transport)
        transport.enqueue(pathContains: "/articles/234/root_comment?order=score&offset=&limit=20", status: 200, text: """
            {"data":[{"id":"5","author":{"name":"飞鸟"},"content":"<p>早春 &amp; 柳树</p>","vote_count":20,
              "child_comments":[{"id":"6","content":"一"},{"id":"7","content":"二"},{"id":"8","content":"三"},{"id":"9","content":"四"}]}],
              "paging":{"is_end":false,"next":"https://other.invalid/untrusted?offset=a%26b"}}
            """)
        transport.enqueue(pathContains: "offset=a%26b", status: 200, text:
            #"{"data":[{"id":"12","content":"第二页"}],"paging":{"is_end":true}}"#)
        let page = try await reader.comments(for: item)
        XCTAssertEqual(page.comments.first?.text, "早春 & 柳树")
        XCTAssertEqual(page.comments.first?.replies.map(\.text), ["一","二","三"])
        let cursor = try XCTUnwrap(page.next)
        let other = makeItem(.zhihu, id: "answer:234", title: "另一条", type: .answer)
        do {
            _ = try await reader.comments(for: other, cursor: cursor)
            XCTFail("下一页不能混用")
        } catch let error as PlatformError { XCTAssertEqual(error.kind, .cancelled) }
        let second = try await reader.comments(for: item, cursor: cursor)
        XCTAssertEqual(second.comments.first?.text, "第二页")
        XCTAssertNil(second.next)
        reader.clearCache()
        do {
            _ = try await reader.comments(for: item, cursor: cursor)
            XCTFail("登录状态清除后不能复用旧游标")
        } catch let error as PlatformError { XCTAssertEqual(error.kind, .cancelled) }
        XCTAssertEqual(transport.requests.count, 2)
        XCTAssertTrue(transport.requests.allSatisfy { $0.url.host == "www.zhihu.com" && $0.url.path.contains("/articles/234/") })
    }

    func testWebCommentsVerifyBothVisiblePageAndReportedPath() throws {
        let id = "1234567890123456789"
        let url = try XCTUnwrap(URL(string: "https://www.douyin.com/video/" + id))
        let item = makeItem(.douyin, id: id, title: "山谷", url: url.absoluteString)
        var data: [String: Any] = ["url": url.absoluteString, "id": id]
        func page(_ at: URL) throws -> CommentPage? {
            try OfficialPageResponse.comments(WebScriptEnvelope(json: data), at: at, item: item)
        }
        XCTAssertNil(try page(url))
        data["empty"] = true
        XCTAssertEqual(try page(url)?.comments.count, 0)
        data["items"] = [["id": "42", "author":"河流", "text":"看到了山泉"]]
        XCTAssertEqual(try page(url)?.comments.first?.text, "看到了山泉")
        XCTAssertNil(try page(url.appendingPathComponent("100")))
        data["url"] = "https://www.douyin.com/user/" + id
        XCTAssertNil(try page(url))
        data["challenge"] = true
        XCTAssertThrowsError(try page(url)) { XCTAssertEqual(($0 as? PlatformError)?.kind, .challenge) }
    }

    func testLoginAndBadPayloadAreNeverReportedAsEmptyThreads() async throws {
        let transport = FakeTransport()
        let item = makeItem(.zhihu, id: "answer:123", title: "风", type: .answer)
        let reader = ReadingService(transport: transport, cookies: { _ in "" })
        do {
            _ = try await reader.comments(for: item)
            XCTFail("无会话")
        } catch let error as PlatformError { XCTAssertEqual(error.kind, .loginRequired) }
        XCTAssertTrue(transport.requests.isEmpty)
        XCTAssertThrowsError(try CommentPage(rows: [["id":"1","content":""]]))
        XCTAssertThrowsError(try CommentPage(rows: [["id":"1","content":"错配","oid":56]], videoID: "12"))
        let rows: [[String:Any]] = (0..<180).map { ["id":$0,"text":"留言 \($0)"] }
        XCTAssertEqual(try CommentPage(rows: rows).comments.count, 30)
    }
}
