// 知乎适配器与正文解析测试。
//
// 知乎的两条硬边界：
// 1. 搜索只接受 answer / article / zvideo；问题、话题、用户卡片必须跳过，
//    且 `answer_count=0` 不能当真；
// 2. 没有登录态时直接报 loginRequired，不发注定 403 的请求；网络失败不能
//    被翻译成「未登录」。

import XCTest
@testable import SiYeCore

final class ZhihuTests: XCTestCase {
    private func searchFixture() throws -> [String: Any] { try Fixtures.json("zhihu_search_items.json") }

    private func wrap(_ items: [[String: Any]]) -> [Any] {
        items.map { ["type": "search_result", "object": $0] }
    }

    // MARK: 搜索结果解析

    func testParsesAnswerArticleAndVideo() throws {
        let f = try searchFixture()
        func object(_ key: String) throws -> [String: Any] {
            let raw = try XCTUnwrap(f[key] as? [String: Any])
            return try XCTUnwrap(raw["object"] as? [String: Any])
        }
        let items = try ZhihuAdapter.parseSearchItems([
            ["object": try object("search_answer_1")] as [String: Any],
            ["object": try object("search_article_1")] as [String: Any],
            ["object": try object("search_zvideo_1")] as [String: Any],
        ])
        XCTAssertEqual(items.count, 3)

        let answer = items[0]
        XCTAssertEqual(answer.platform, .zhihu)
        XCTAssertEqual(answer.contentType, .answer)
        XCTAssertEqual(answer.contentID, "answer:9876543210")
        XCTAssertEqual(answer.title, "新手露营需要准备哪些装备？")
        XCTAssertEqual(answer.author, "户外装备控")
        XCTAssertEqual(answer.url, "https://www.zhihu.com/question/12345678/answer/9876543210")
        XCTAssertEqual(answer.coverURL, "https://pic1.zhimg.com/80/thumb_abc.jpg")
        XCTAssertEqual(answer.metrics[MetricKey.likeCount.rawValue], 3200)
        XCTAssertEqual(answer.metrics[MetricKey.commentCount.rawValue], 180)
        XCTAssertEqual(answer.metrics[MetricKey.collectCount.rawValue], 640)
        // 回答的 visits_count 口径不明（同问题回答会重复），不当阅读量。
        XCTAssertNil(answer.metrics[MetricKey.viewCount.rawValue])
        XCTAssertEqual(answer.parentQuestionID, "12345678")
        XCTAssertEqual(answer.parentQuestionTitle, "新手露营需要准备哪些装备？")
        XCTAssertNotNil(answer.publishedAt)
        XCTAssertTrue(answer.snippet.contains("露营5年"))

        let article = items[1]
        XCTAssertEqual(article.contentType, .article)
        XCTAssertEqual(article.url, "https://zhuanlan.zhihu.com/p/11223344")
        XCTAssertEqual(article.coverURL, "https://pic3.zhimg.com/80/article_cover.jpg")

        let video = items[2]
        XCTAssertEqual(video.contentType, .video)
        XCTAssertEqual(video.url, "https://www.zhihu.com/zvideo/55667788")
    }

    func testSkipsNonContentCards() throws {
        let f = try searchFixture()
        let question = try XCTUnwrap((f["search_question_card"] as? [String: Any])?["object"] as? [String: Any])
        XCTAssertTrue(try ZhihuAdapter.parseSearchItems([["object": question] as [String: Any]]).isEmpty)
    }

    func testSupportsMemberWrappedAuthorAndHTMLTitle() throws {
        let f = try searchFixture()
        let wrapped = try XCTUnwrap((f["search_answer_member_wrapper"] as? [String: Any])?["object"] as? [String: Any])
        let htmlTitle = try XCTUnwrap((f["search_answer_html_title"] as? [String: Any])?["object"] as? [String: Any])
        let items = try ZhihuAdapter.parseSearchItems([
            ["object": wrapped] as [String: Any],
            ["object": htmlTitle] as [String: Any],
        ])
        XCTAssertEqual(items.count, 2)
        XCTAssertEqual(items[0].author, "包装昵称")
        XCTAssertEqual(items[1].title, "2026年（8月）1000元以下人体工学椅选购推荐")
    }

    func testSupportedObjectsButNothingParsedIsParseFailure() {
        let malformed: [Any] = [["object": ["type": "answer", "id": "", "title": ""]]]
        XCTAssertThrowsError(try ZhihuAdapter.parseSearchItems(malformed)) { error in
            XCTAssertEqual((error as? PlatformError)?.kind, .parse)
        }
    }

    func testEmptyDataIsEmptyNotError() throws {
        XCTAssertTrue(try ZhihuAdapter.parseSearchItems([]).isEmpty)
    }

    // MARK: Session 与请求

    func testMissingCookiesFailFastWithoutRequest() async {
        let transport = FakeTransport()
        let adapter = ZhihuAdapter(transport: transport, cookies: { "" })
        do {
            _ = try await adapter.search(ZhihuSearchQuery(keyword: "露营"))
            XCTFail("expected loginRequired")
        } catch let error as PlatformError {
            XCTAssertEqual(error.kind, .loginRequired)
        } catch {
            XCTFail("unexpected \(error)")
        }
        XCTAssertTrue(transport.requests.isEmpty, "must not send a request without cookies")
    }

    func testPartialCookiesFailFast() async {
        let transport = FakeTransport()
        let adapter = ZhihuAdapter(transport: transport, cookies: { "d_c0=abc" })
        do {
            _ = try await adapter.search(ZhihuSearchQuery(keyword: "露营"))
            XCTFail("expected loginRequired")
        } catch let error as PlatformError {
            XCTAssertEqual(error.kind, .loginRequired)
        } catch {
            XCTFail("unexpected \(error)")
        }
        XCTAssertTrue(transport.requests.isEmpty)
    }

    func testSearchSignsRequestAndParsesResponse() async throws {
        let f = try searchFixture()
        let payload: [String: Any] = [
            "data": [
                ["type": "search_result", "object": try XCTUnwrap((f["search_answer_1"] as? [String: Any])?["object"])],
                ["type": "search_result", "object": try XCTUnwrap((f["search_article_1"] as? [String: Any])?["object"])],
            ],
            "paging": ["is_end": false],
        ]
        let body = try JSONSerialization.data(withJSONObject: payload)
        let transport = FakeTransport()
        transport.enqueue(pathContains: "/api/v4/search_v3", body: body)
        let adapter = ZhihuAdapter(transport: transport, cookies: { "d_c0=fixture; z_c0=session" })
        let page = try await adapter.search(ZhihuSearchQuery(keyword: "露营", page: 2, pageSize: 10))
        XCTAssertEqual(page.items.count, 2)
        XCTAssertTrue(page.hasMore)
        XCTAssertEqual(page.page, 2)

        let request = try XCTUnwrap(transport.requests.first)
        XCTAssertEqual(request.url.path, "/api/v4/search_v3")
        XCTAssertNotNil(request.headers["x-zse-96"], "request must carry x-zse-96")
        XCTAssertEqual(request.headers["x-zst-81"], ZhihuSign.headers(path: "/api/v4/me", cookie: "d_c0=x", randByte: 0)["x-zst-81"])
        XCTAssertEqual(request.headers["cookie"], "d_c0=fixture; z_c0=session")
        XCTAssertEqual(request.headers["user-agent"], BrowserIdentity.mobileSafariUserAgent)
        let query = try XCTUnwrap(request.url.query)
        XCTAssertTrue(query.contains("offset=10"), "offset must reflect page 2: \(query)")
        XCTAssertTrue(query.contains("lc_idx=10"))
        XCTAssertTrue(query.contains("limit=10"))
    }

    func testHTTPStatusMapping() {
        for (status, kind) in [(401, FailureKind.loginRequired), (403, .challenge), (412, .challenge), (429, .rateLimited), (500, .network)] {
            let response = HTTPResponse(status: status, body: Data())
            XCTAssertThrowsError(try ZhihuAdapter.checkHTTP(response)) { error in
                XCTAssertEqual((error as? PlatformError)?.kind, kind, "\(status)")
            }
        }
    }

    func testHTMLChallengePageBecomesChallenge() {
        let html = Data("<html><body>请完成验证</body></html>".utf8)
        let response = HTTPResponse(status: 200, body: html)
        XCTAssertThrowsError(try ZhihuAdapter.parseBusinessResponse(response)) { error in
            XCTAssertEqual((error as? PlatformError)?.kind, .challenge)
        }
    }

    func testNetworkErrorIsNotLoginRequired() async throws {
        let transport = FakeTransport()
        transport.enqueue(pathContains: "/api/v4/search_v3") { _, _ in
            throw TransportError.offline
        }
        let adapter = ZhihuAdapter(transport: transport, cookies: { "d_c0=fixture; z_c0=session" })
        do {
            _ = try await adapter.search(ZhihuSearchQuery(keyword: "x"))
            XCTFail("expected network")
        } catch let error as PlatformError {
            XCTAssertEqual(error.kind, .network)
        }
    }

    // MARK: 正文

    func testReadingHTMLParserBuildsBlocks() throws {
        let detail = try Fixtures.json("zhihu_detail.json")
        let html = try XCTUnwrap((detail["answer"] as? [String: Any])?["content"] as? String)
        let parsed = ReadingHTMLParser.parse(html)
        let blocks = parsed.blocks
        XCTAssertTrue(blocks.contains { if case .paragraph(let t) = $0 { t.contains("露营 5 年") } else { false } })
        XCTAssertTrue(blocks.contains { if case .heading(let level, let t) = $0 { level == 2 && t == "一、帐篷" } else { false } })
        XCTAssertTrue(blocks.contains { if case .quote(let t) = $0 { t.contains("杂牌") } else { false } })
        XCTAssertTrue(blocks.contains { if case .listItem(let ordered, let t) = $0 { !ordered && t == "双层帐" } else { false } })
        XCTAssertTrue(blocks.contains { if case .listItem(let ordered, let t) = $0 { ordered && t == "先搭内帐" } else { false } })
        XCTAssertTrue(blocks.contains { if case .code(let t) = $0 { t.contains("const tent") } else { false } })
        XCTAssertTrue(blocks.contains { if case .image(let url, let caption) = $0 { url.contains("zhimg.com") && caption == "帐篷对比" } else { false } })
        // 表格降级为提示块，不试图渲染未知结构，也不把单元格文字漏出来。
        XCTAssertTrue(blocks.contains { if case .notice(let t) = $0 { t.contains("表格") } else { false } })
        XCTAssertFalse(blocks.contains { if case .paragraph(let t) = $0 { t.contains("规格") || t.contains("重量") } else { false } },
                       "table cell text must not leak as paragraphs")
        // 表格之后的正文仍要保留。
        XCTAssertTrue(blocks.contains { if case .paragraph(let t) = $0 { t.contains("结尾一句") } else { false } })
        XCTAssertEqual(parsed.images, ["https://pic1.zhimg.com/v2-abc.jpg"])
        XCTAssertFalse(parsed.limited)
    }

    func testReadingHTMLParserHandlesNestedBlockquoteAndParagraphs() {
        let parsed = ReadingHTMLParser.parse("<blockquote><p>引用第一段</p><p>引用第二段</p></blockquote><p>正文</p>")
        XCTAssertTrue(parsed.blocks.contains { if case .quote(let t) = $0 { t.contains("引用第一段") && t.contains("引用第二段") } else { false } })
        XCTAssertTrue(parsed.blocks.contains { if case .paragraph(let t) = $0 { t == "正文" } else { false } })
    }

    func testReadingPreservesParagraphRhythmBreaksAndPreformattedText() {
        let html = "<p>甲<br>乙</p><p>丙 &amp; <strong>丁</strong></p>" +
            "<pre><code>if x &lt; 4:<br/>    print(x)\n    return</code></pre>"
        XCTAssertEqual(ReadingHTMLParser.parse(html).blocks, [
            .paragraph("甲\n乙"), .paragraph("丙 & 丁"), .code("if x < 4:\n    print(x)\n    return"),
        ])
    }

    func testReadingKeepsNumberedItemsContainingParagraphs() {
        let html = "<ol><li><p>步骤一</p><p>补充</p></li><li>步骤二</li></ol><ul><li>工具</li></ul><p>完成</p>"
        XCTAssertEqual(ReadingHTMLParser.parse(html).blocks, [
            .listItem(ordered: true, text: "步骤一\n补充"), .listItem(ordered: true, text: "步骤二"),
            .listItem(ordered: false, text: "工具"), .paragraph("完成"),
        ])
    }

    func testReadingIgnoresCommentsAndFallsBackToSafeLazyImage() {
        let html = #"<p>开始</p><!-- x > <p>隐藏</p> --><embed src="x"><img src="data:invalid" data-original="http://bad" data-actualsrc="https://pic.zhimg.com/a.jpg"><img src="https://pic.zhimg.com/a.jpg"><p>结尾</p>"#
        let parsed = ReadingHTMLParser.parse(html)
        XCTAssertEqual(parsed.images, ["https://pic.zhimg.com/a.jpg"])
        XCTAssertEqual(parsed.blocks.filter { if case .image = $0 { true } else { false } }.count, 1)
        XCTAssertFalse(parsed.blocks.contains(.paragraph("隐藏")))
        XCTAssertEqual(parsed.blocks.last, .paragraph("结尾"))
    }

    func testReadingHTMLParserDropsEmptyBlocks() {
        let parsed = ReadingHTMLParser.parse("<p>   </p><p></p><div> </div>")
        XCTAssertTrue(parsed.blocks.isEmpty)
    }

    func testReadingParserDropsUntrustedImages() {
        let parsed = ReadingHTMLParser.parse("<p>正文</p><img src=\"https://evil.example/x.jpg\"><img src=\"http://pic1.zhimg.com/a.jpg\">")
        XCTAssertTrue(parsed.images.isEmpty, "only https zhimg/zhihu images are allowed: \(parsed.images)")
        XCTAssertTrue(parsed.blocks.contains { if case .paragraph(let t) = $0 { t == "正文" } else { false } })
    }

    func testReadingParserDoesNotExecuteScripts() {
        let parsed = ReadingHTMLParser.parse("<p>safe</p><script>alert('xss')</script><style>body{}</style>")
        let text = parsed.blocks.map(\.plainText).joined()
        XCTAssertEqual(text, "safe")
        XCTAssertFalse(text.contains("alert"))
    }

    func testParseZhihuDetailFromFixture() throws {
        let detail = try Fixtures.json("zhihu_detail.json")
        let raw = try XCTUnwrap(detail["answer"] as? [String: Any])
        let item = makeItem(.zhihu, id: "answer:9876543210", title: "题目", author: "旧作者", url: "https://www.zhihu.com/question/1/answer/9876543210", type: .answer)
        let parsed = try ReadingService.parseZhihuDetail(raw, requestedID: "9876543210", item: item)
        XCTAssertFalse(parsed.blocks.isEmpty)
        XCTAssertEqual(parsed.item.title, "新手露营需要准备哪些装备？")
        XCTAssertEqual(parsed.item.author, "户外装备控")
        XCTAssertEqual(parsed.item.metrics[MetricKey.likeCount.rawValue], 3200)
        XCTAssertEqual(parsed.authorAvatarURL, "https://pic1.zhimg.com/v2-avatar.jpg")
        XCTAssertEqual(parsed.authorDescription, "露营爱好者")
        XCTAssertFalse(parsed.limited)
    }

    func testParseZhihuDetailRejectsMismatchedID() throws {
        let detail = try Fixtures.json("zhihu_detail.json")
        let raw = try XCTUnwrap(detail["mismatched"] as? [String: Any])
        let item = makeItem(.zhihu, id: "answer:43", title: "题目", type: .answer)
        XCTAssertThrowsError(try ReadingService.parseZhihuDetail(raw, requestedID: "44", item: item)) { error in
            XCTAssertEqual((error as? PlatformError)?.kind, .parse)
        }
    }

    func testParseZhihuDetailMarksPaidContent() throws {
        let detail = try Fixtures.json("zhihu_detail.json")
        let raw = try XCTUnwrap(detail["paid"] as? [String: Any])
        let item = makeItem(.zhihu, id: "answer:42", title: "题目", type: .answer)
        let parsed = try ReadingService.parseZhihuDetail(raw, requestedID: "42", item: item)
        XCTAssertTrue(parsed.limited)
        XCTAssertNotNil(parsed.notice)
    }

    func testParseZhihuDetailRejectsEmptyBodyInsteadOfUsingSnippet() throws {
        let detail = try Fixtures.json("zhihu_detail.json")
        let raw = try XCTUnwrap(detail["empty"] as? [String: Any])
        let item = makeItem(.zhihu, id: "answer:44", title: "题目", snippet: "这是搜索摘要", type: .answer)
        XCTAssertThrowsError(try ReadingService.parseZhihuDetail(raw, requestedID: "44", item: item)) { error in
            let platformError = error as? PlatformError
            XCTAssertEqual(platformError?.kind, .unsupported)
            XCTAssertFalse(platformError?.message.contains("搜索摘要") ?? true)
        }
    }

    func testSearchBodyIsReusedWithoutExtraRequest() async throws {
        let transport = FakeTransport()
        let reader = ReadingService(transport: transport, cookies: { _ in "d_c0=fixture; z_c0=session" })
        let item = makeItem(.zhihu, id: "answer:9876543210", title: "题目", type: .answer)
        reader.rememberZhihuSearchBody(item: item, html: "<p>搜索已带正文</p>")
        let detail = try await reader.detail(for: item)
        XCTAssertTrue(transport.requests.isEmpty, "reusing the search body must not issue another request")
        XCTAssertEqual(detail.source, ReadingSource.search)
        XCTAssertEqual(detail.blocks.first, ReadingBlock.paragraph("搜索已带正文"))
    }

    func testSearchBodyCacheIsBounded() async {
        let reader = ReadingService(transport: FakeTransport(), cookies: { _ in "" })
        // 超过 120 条后应淘汰最早的，不能无限增长。
        for index in 0..<130 {
            let item = makeItem(.zhihu, id: "answer:\(index)", title: "t", type: .answer)
            reader.rememberZhihuSearchBody(item: item, html: "<p>body \(index)</p>")
        }
        let old = makeItem(.zhihu, id: "answer:0", title: "t", type: .answer)
        let detail = try? await reader.detail(for: old)
        // 旧条目已被淘汰，会尝试请求详情（无 cookie → loginRequired）。
        XCTAssertNil(detail)
    }
}

extension ZhihuTests {
    func testCoordinatorDeliversOnlyAuthorizedBodiesToReader() async throws {
        let transport = FakeTransport()
        transport.enqueue(pathContains: ZhihuAdapter.searchPath, status: 200, text: """
        {"data":[
            {"object":{"type":"topic","id":99,"title":"话题"}},
            {"object":{"type":"answer","id":"12","title":"正文","content":"<p>真实段落</p>"}},
            {"object":{"type":"answer","id":"13","title":"只有摘要","excerpt":"不应变成正文"}},
            {"object":{"type":"article","id":"14","title":"隐藏","can_read":false,"content":"保密"}},
            {"object":{"type":"answer","id":"15","title":"截断","is_truncated":true,"content":"半篇"}}
        ],"paging":{"is_end":true}}
        """)
        let reader = ReadingService(transport: transport, cookies: { _ in "" })
        let coordinator = SearchCoordinator(transport: transport, cookies: { _ in "d_c0=fixture; z_c0=mock" }, reading: reader)
        coordinator.search(keyword: "测试", platforms: [.zhihu])
        for _ in 0..<200 where coordinator.snapshot().isRunning { try await Task.sleep(for: .milliseconds(10)) }
        let items = coordinator.snapshot().results
        XCTAssertEqual(items.count, 4)
        let answer = try XCTUnwrap(items.first)
        let detail = try await reader.detail(for: answer)
        XCTAssertEqual(detail.source, .search)
        XCTAssertEqual(detail.blocks, [.paragraph("真实段落")])
        XCTAssertTrue(answer.snippet.isEmpty, "正文不写进持久化的搜索条目")
        for item in items.dropFirst() {
            let invalid = try? await reader.detail(for: item)
            XCTAssertNil(invalid)
        }
        XCTAssertEqual(transport.requests.count, 1)
    }

    func testSessionResetRejectsLateSearchBodiesAndStaleDetails() async throws {
        let reader = ReadingService(transport: FakeTransport(), cookies: { _ in "" })
        let item = makeItem(.zhihu, id: "answer:1", title: "标题", type: .answer)
        let deliver = reader.searchBodyReceiver()
        deliver(item, "<p>旧内容</p>")
        _ = try await reader.detail(for: item)
        reader.clearCache()
        deliver(item, "<p>延迟的旧内容</p>")
        let stale = try? await reader.detail(for: item)
        XCTAssertNil(stale)
        reader.searchBodyReceiver()(item, "<p>新内容</p>")
        let fresh = try await reader.detail(for: item)
        XCTAssertEqual(fresh.blocks, [.paragraph("新内容")])
    }

    func testSessionResetWhileLoadingCannotRepopulateCache() async throws {
        let bridge = SuspendedReadingBridge()
        let reader = ReadingService(transport: FakeTransport(), cookies: { _ in "" }, webBridge: bridge)
        let item = makeItem(.xhs, title: "会话", type: .note)
        let request = Task { try await reader.detail(for: item) }
        for _ in 0..<200 where !bridge.started.get() { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertTrue(bridge.started.get())
        reader.clearCache()
        bridge.signal.yield()
        bridge.signal.finish()
        let old = try? await request.value
        XCTAssertNil(old)
        let fresh = try await reader.detail(for: item)
        XCTAssertEqual(fresh.blocks, [.paragraph("本次会话")])
    }
}

private final class SuspendedReadingBridge: WebReadingBridge {
    let started = Locked(false)
    let stream: AsyncStream<Void>
    let signal: AsyncStream<Void>.Continuation

    init() {
        (stream, signal) = AsyncStream<Void>.makeStream()
    }

    func readDetail(for item: SearchItem) async throws -> ReadingDetail {
        if !started.swap(true) {
            for await _ in stream { break }
            return ReadingDetail(item: item, blocks: [.paragraph("先前会话")])
        }
        return ReadingDetail(item: item, blocks: [.paragraph("本次会话")])
    }

    func search(platform: Platform, keyword: String, page: Int) async throws -> SearchPage {
        throw PlatformError(.unsupported)
    }

    func probeSession(platform: Platform) async -> SessionProbeResult { .unknown }
}
