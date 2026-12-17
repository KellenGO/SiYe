import Foundation
import XCTest
@testable import SiYeCore

final class ItemMediaTests: XCTestCase {
    func testVideoPlayerUsesOnlyTheContentIDAndStartsPaused() {
        let item = makeItem(.bilibili, id: "BV1111111111", title: "示例", url: "https://www.bilibili.com/video/BV1111111111?private=yes")
        XCTAssertEqual(item.inlinePlayerURL?.absoluteString,
                       "https://player.bilibili.com/player.html?bvid=BV1111111111&autoplay=0&poster=1")
        XCTAssertEqual(makeItem(id: "av123", title: "示例").inlinePlayerURL?.query, "aid=123&autoplay=0&poster=1")
        for value in ["", "0", "999999999999999999999", "abc123", "BVabc%20", "12&evil=1", "BV中文11111111"] {
            XCTAssertNil(makeItem(id: value, title: "示例").inlinePlayerURL)
        }
        XCTAssertNil(makeItem(.xhs, id: "123", title: "示例").inlinePlayerURL)
        XCTAssertNil(makeItem(id: "123", title: "示例", type: .note).inlinePlayerURL)
    }

    func testXHSVideoUsesMatchingNoteRoutesAndPreservesEncodedAccessOnly() throws {
        let id = "0123456789abcdef01234567"
        let query = "xsec_token=a%2Fb%2Bc%3D&xsec_source=pc_search"
        for prefix in ["search_result", "explore", "discovery/item"] {
            let item = makeItem(.xhs, id: id, title: "海边", url: "https://www.xiaohongshu.com/\(prefix)/\(id)/?\(query)&extra=test#other")
            let pages = try XCTUnwrap(XHSVideoPages(item))
            XCTAssertEqual(pages.desktop.absoluteString, "https://www.xiaohongshu.com/explore/\(id)?\(query)")
            XCTAssertEqual(pages.mobile.absoluteString, "https://www.xiaohongshu.com/discovery/item/\(id)?\(query)")
            XCTAssertNil(item.publicURL?.query)
        }
        let restored = makeItem(.xhs, id: id, title: "历史", url: "https://www.xiaohongshu.com/search_result/" + id)
        XCTAssertNil(try XCTUnwrap(XHSVideoPages(restored)).desktop.query)
    }

    func testXHSVideoDoesNotRewriteAnUnrelatedAddress() {
        let id = "0123456789abcdef01234567"
        for raw in [
            "https://www.xiaohongshu.com/search_result/111111111111111111111111",
            "https://www.xiaohongshu.com/user/profile/" + id,
            "https://www.xiaohongshu.com.attacker.invalid/explore/" + id,
            "https://user@www.xiaohongshu.com/explore/" + id,
            "http://www.xiaohongshu.com/explore/" + id,
            "https://unrelated.xiaohongshu.com/explore/" + id,
        ] {
            XCTAssertNil(XHSVideoPages(makeItem(.xhs, id: id, title: "视频", url: raw)))
        }
        let raw = "https://www.xiaohongshu.com/explore/" + id
        XCTAssertNil(XHSVideoPages(makeItem(.xhs, id: id, title: "图文", url: raw, type: .note)))
        XCTAssertNil(XHSVideoPages(makeItem(.douyin, id: id, title: "视频", url: raw)))
    }

    func testCDNProtocolFallbackNeverAllowsAThirdPartyOrPlaintextRequest() {
        let good = "https://i1.hdslb.com/cover.jpg?index=1"
        XCTAssertEqual(Platform.bilibili.imageURL("http://i1.hdslb.com/cover.jpg?index=1")?.absoluteString, good)
        XCTAssertEqual(Platform.bilibili.imageURL("//i1.hdslb.com/cover.jpg?index=1")?.absoluteString, good)
        XCTAssertEqual(BilibiliAdapter.parseItem(["bvid": "BV1111111111", "title": "内容", "pic": "data:,", "cover": good], rank: 0)?.coverURL, good)
        for raw in ["file:///test.jpg", "https://a.hdslb.com.other.invalid/a", "https://x@hdslb.com/a", "https://hdslb.com:80/a"] {
            XCTAssertNil(Platform.bilibili.imageURL(raw))
        }
        XCTAssertNil(Platform.xhs.imageURL(good))
    }

    func testZhihuUsesSearchImageOnlyWhenAvailable() throws {
        let first = "https://p.zhimg.com/first.jpg"
        let html = "<p>随手一拍</p><img data-src='\(first)' src='data:,'/>"
        let rows: [[String: Any]] = [
            ["type": "article", "title": "桥", "id": "123", "content": html],
            ["type": "article", "title": "受限", "id": "124", "content": html, "is_paid": true],
            ["type": "article", "title": "优先封面", "id": "125", "thumbnail": ["url": "//pic3.zhimg.com/a.jpg"], "content": html],
        ]
        let items = try ZhihuAdapter.parseSearchItems(rows)
        XCTAssertEqual(items.map(\.coverURL), [first, nil, "https://pic3.zhimg.com/a.jpg"])
    }

    func testRecognizesVideoNotesAndDouyinPhotos() throws {
        let id = "0123456789abcdef01234567"
        let video = WebScriptEnvelope(json: ["items": [
            ["id":id, "title":"视频", "kind":"video", "url":"https://www.xiaohongshu.com/explore/"+id,
             "thumbnail":"//ci.xhscdn.com/p.jpg"]
        ]])
        let xhs = try XCTUnwrap(XHSWebParser.parseResults(video, page: 1).items.first)
        XCTAssertEqual(xhs.contentType, .video)
        XCTAssertEqual(xhs.coverURL, "https://ci.xhscdn.com/p.jpg")

        let gallery = WebScriptEnvelope(json: ["items": [
            ["id":"1234567890123456789", "title":"图集", "kind":"note", "thumbnail":"//p3.douyinpic.com/g.jpg"]
        ]])
        let dy = try XCTUnwrap(DouyinWebParser.parseResults(gallery, page: 1).items.first)
        XCTAssertEqual(dy.contentType, .note)
        XCTAssertEqual(dy.url, "https://www.douyin.com/note/1234567890123456789")
        XCTAssertEqual(dy.coverURL, "https://p3.douyinpic.com/g.jpg")
    }
}
