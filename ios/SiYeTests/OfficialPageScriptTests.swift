import XCTest
import WebKit
import SiYeCore

/// 在真实 WebKit 布局引擎中跑生产脚本。HTML 全部内联，禁止子资源，隔离网页登录数据。
@MainActor
final class OfficialPageScriptTests: XCTestCase {
    private func run(_ script: String, html: String, at url: URL, setup: String = "") async throws -> WebScriptEnvelope {
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = .nonPersistent()
        configuration.defaultWebpagePreferences.preferredContentMode = .desktop
        let page = WKWebView(frame: CGRect(x: 0, y: 0, width: 1200, height: 900), configuration: configuration)
        page.isHidden = true
        let document = """
        <!doctype html><html><head><meta charset="utf-8">
        <meta http-equiv="Content-Security-Policy" content="default-src 'none'">
        </head><body>\(html)</body></html>
        """
        _ = try XCTUnwrap(page.loadHTMLString(document, baseURL: url))
        defer { page.stopLoading() }
        for _ in 0..<300 {
            if !page.isLoading { break }
            try await Task.sleep(for: .milliseconds(50))
        }
        XCTAssertFalse(page.isLoading)
        // 内存文档的地址可能是 about:blank。用传给 WebKit 的 baseURL 表示对应的平台路由。
        let source = "((location) => { \(setup); return (\(script)); })(new URL(document.baseURI))"
        let raw: String = try await withCheckedThrowingContinuation { continuation in
            page.evaluateJavaScript(source) { result, error in
                if let error { continuation.resume(throwing: error) }
                else if let value = result as? String { continuation.resume(returning: value) }
                else { continuation.resume(throwing: PlatformError(.parse)) }
            }
        }
        return try XCTUnwrap(WebScriptEnvelope.decode(scriptResult: raw))
    }

    func testXHSOnlyOpensVisibleSearchCardAndItsNote() async throws {
        let search = try XCTUnwrap(OfficialPageURLs.searchURL(platform: .xhs, keyword: "徒步"))
        let id = "0123456789abcdef01234567"
        let envelope = try await run(XHSWebScripts.extractResults, html: """
        <section class="note-item" hidden>
            <a class="cover" href="/explore/111111111111111111111111">忽略</a><b class="title">不可见</b>
        </section>
        <section class="note-item">
            <a class="cover" href="/explore/\(id)"><img data-src="//ci.xhscdn.com/a.jpg" alt="">封面</a>
            <span class="title">沿河徒步</span><span class="name">清风</span><span class="count">1.2万</span>
        </section>
        """, at: search)
        let results = try XCTUnwrap(OfficialPageResponse.search(envelope, at: search, platform: .xhs, keyword: "徒步", page: 1))
        XCTAssertEqual(results.items.map(\.contentID), [id])
        let item = try XCTUnwrap(results.items.first)
        XCTAssertEqual(item.author, "清风")
        XCTAssertEqual(item.coverURL, "https://ci.xhscdn.com/a.jpg")
        XCTAssertEqual(item.metrics[MetricKey.likeCount.rawValue], 12000)
        let url = try XCTUnwrap(URL(string: item.url))
        let note = try await run(XHSWebScripts.extractNoteDetail, html: """
        <article><h1 id="detail-title">沿河徒步</h1><p id="detail-desc">河边的柳树发芽了。</p></article>
        """, at: url)
        let detail = try XCTUnwrap(OfficialPageResponse.detail(note, at: url, item: item))
        XCTAssertTrue(detail.blocks.contains(.paragraph("河边的柳树发芽了。")))
    }

    func testXHSDetailUsesExplicitTypeEvenWithoutDescriptionOrWithEmptyVideoField() async throws {
        let id = "0123456789abcdef01234567"
        let url = try XCTUnwrap(URL(string: "https://www.xiaohongshu.com/explore/" + id))
        let item = SearchItem(platform: .xhs, contentID: id, contentType: .note, title: "海边", url: url.absoluteString)
        let setup = """
        window.__INITIAL_STATE__ = {note:{currentNoteId:{_rawValue:'\(id)'},noteDetailMap:{_rawValue:{
          '\(id)':{note:{_value:{noteId:'\(id)',type:'video'}}}
        }}}}
        """
        let video = try await run(XHSWebScripts.extractNoteDetail, html: "", at: url, setup: setup)
        let detail = try XCTUnwrap(OfficialPageResponse.detail(video, at: url, item: item))
        XCTAssertEqual(detail.item.contentType, .video)
        XCTAssertEqual(detail.item.title, "海边")
        let note = try await run(XHSWebScripts.extractNoteDetail, html: "", at: url,
                                 setup: setup.replacingOccurrences(of: "type:'video'", with: "type:'normal',video:{},desc:'图文'"))
        let article = try XCTUnwrap(OfficialPageResponse.detail(note, at: url, item: item))
        XCTAssertEqual(article.item.contentType, .note)
        XCTAssertEqual(article.blocks, [.paragraph("图文")])
    }

    func testVideoSearchKeepsCardTokenAndFillsMissingAccessOnlyFromTheSameNote() async throws {
        let search = try XCTUnwrap(OfficialPageURLs.searchURL(platform: .xhs, keyword: "海边"))
        let a = "0123456789abcdef01234567", b = "111111111111111111111111"
        let page = try await run(XHSWebScripts.extractResults, html: """
        <section class="note-item"><a class="cover" href="/search_result/\(a)">封面</a><b class="title">海边</b></section>
        <section class="note-item"><a class="cover" href="/search_result/\(b)?xsec_token=original">封面</a><b class="title">海风</b></section>
        """, at: search, setup: """
        window.__INITIAL_STATE__ = {search:{feeds:{_rawValue:[
            {id:'\(b)',noteCard:{type:'video'},xsecToken:'ignore'},
            {id:'\(a)',noteCard:{type:'video'},xsecToken:'a/b+c='}
        ]}}}
        """)
        let results = try XHSWebParser.parseResults(page, page: 1)
        let links = results.items.compactMap { XHSVideoPages($0)?.desktop.absoluteString }
        XCTAssertEqual(links, [
            "https://www.xiaohongshu.com/explore/\(a)?xsec_token=a%2Fb%2Bc%3D&xsec_source=pc_search",
            "https://www.xiaohongshu.com/explore/\(b)?xsec_token=original&xsec_source=pc_search"
        ])
    }

    func testXHSVideoDistinguishesMissingPageFromPlayerAndLogin() async throws {
        let id = "0123456789abcdef01234567"
        let url = try XCTUnwrap(URL(string: "https://www.xiaohongshu.com/explore/" + id))
        let missing = try await run(XHSWebScripts.videoStatus,
                                    html: "<main>你访问的页面不见了，你还可以</main><aside><video></video></aside>", at: url)
        XCTAssertEqual(missing.raw["status"] as? String, "missing")
        let login = try await run(XHSWebScripts.videoStatus, html: "<input type=password><p>页面不存在</p>", at: url)
        XCTAssertEqual(login.raw["status"] as? String, "platform")
        let ready = try await run(XHSWebScripts.videoStatus,
                                  html: "<video width=320 height=180></video><p>页面不存在</p>", at: url)
        XCTAssertEqual(ready.raw["status"] as? String, "player")
        XCTAssertEqual(ready.raw["id"] as? String, id)
        XCTAssertNil(ready.raw["src"])
        let loading = try await run(XHSWebScripts.videoStatus, html: "<video hidden></video>", at: url)
        XCTAssertEqual(loading.raw["status"] as? String, "waiting")
    }

    func testXHSVideoRejectsHiddenPreloadsAndRecognizesWrongRoutes() async throws {
        let url = try XCTUnwrap(URL(string: "https://www.xiaohongshu.com/explore/0123456789abcdef01234567"))
        let wrong = "window.__INITIAL_STATE__={note:{currentNoteId:{_rawValue:'aaaaaaaaaaaaaaaaaaaaaaaa'}}}"
        let missing = try await run(XHSWebScripts.videoStatus, html: """
        <p>你访问的页面不见了，你还可以</p><div aria-hidden="true"><video></video></div>
        """, at: url, setup: wrong)
        XCTAssertEqual(missing.raw["status"] as? String, "missing")
        let another = try await run(XHSWebScripts.videoStatus, html: "<video></video>", at: url, setup: wrong)
        XCTAssertEqual(another.raw["status"] as? String, "redirected")
        let home = try await run(XHSWebScripts.videoStatus, html: "<div class='note-item'><video></video></div>",
                                 at: url.deletingLastPathComponent())
        XCTAssertEqual(home.raw["status"] as? String, "redirected")
        let restriction = try await run(XHSWebScripts.videoStatus, html: "<p>仅自己可见</p>", at: url, setup: wrong)
        XCTAssertEqual(restriction.raw["status"] as? String, "platform")
    }

    func testDouyinUsesSelectedEntryAndExcludesRecommendationsAndPlayback() async throws {
        let search = try XCTUnwrap(OfficialPageURLs.searchURL(platform: .douyin, keyword: "海边"))
        let id = "1234567890123456789"
        let envelope = try await run(DouyinWebScripts.extractResults, html: """
        <aside><a href="/video/87654321" title="推荐">推荐</a></aside>
        <div class="search-result-card"><a href="/video/\(id)">作品</a>
        <video poster="https://p3.douyinpic.com/clip.jpg"></video>
        <div data-e2e="video-desc">海边的日出</div><span data-e2e="video-author">朝霞</span></div>
        """, at: search)
        let results = try XCTUnwrap(OfficialPageResponse.search(envelope, at: search, platform: .douyin, keyword: "海边", page: 1))
        XCTAssertEqual(results.items.map(\.contentID), [id])
        let item = try XCTUnwrap(results.items.first)
        XCTAssertEqual(item.title, "海边的日出")
        XCTAssertEqual(item.coverURL, "https://p3.douyinpic.com/clip.jpg")
        let url = try XCTUnwrap(URL(string: item.url))
        let page = try await run(DouyinWebScripts.extractVideoDetail, html: """
        <script type="application/json">{"feed":[
          {"aweme_id":"87654321","desc":"推荐内容"},
          {"aweme_id":"\(id)","desc":"天边亮起一片橙色。","video":{"play_addr":{"url_list":["unwanted"]}}}
        ]}</script>
        """, at: url)
        let detail = try XCTUnwrap(OfficialPageResponse.detail(page, at: url, item: item))
        XCTAssertTrue(detail.blocks.contains(.paragraph("天边亮起一片橙色。")))
        XCTAssertFalse(detail.bodyPreview.contains("推荐内容"))
        let data = try XCTUnwrap(JSONValue.object(page.raw["data"]))
        let video = try XCTUnwrap(JSONValue.object(data["video"]))
        XCTAssertNil(video["play_addr"])
    }

    func testVisibleCommentsStayUnderTheirParentAndExcludeHiddenRows() async throws {
        let id = "0123456789abcdef01234567"
        let url = try XCTUnwrap(URL(string: "https://www.xiaohongshu.com/explore/" + id))
        let item = SearchItem(platform: .xhs, contentID: id, contentType: .note, title: "山谷", url: url.absoluteString)
        let page = try await run(WebCommentScript.visible, html: """
        <section class="comments-container"><div class="parent-comment">
        <div class="comment-item" id="c1"><span class="name">山林</span><div class="content">山谷里有雾吗</div></div>
        <div class="replies"><div class="comment-item" id="c2"><div class="content">清晨有</div></div></div>
        </div><div class="comment-item" hidden><span class="content">隐藏的留言</span></div></section>
        <div class="comment-item"><span class="content">推荐页</span></div>
        """, at: url)
        let result = try XCTUnwrap(OfficialPageResponse.comments(page, at: url, item: item))
        XCTAssertEqual(result.comments.map(\.text), ["山谷里有雾吗"])
        XCTAssertEqual(result.comments.first?.replies.map(\.text), ["清晨有"])
        XCTAssertTrue(result.visibleOnly)
    }

    func testXHSCommentGroupsAndSiblingReplyContainersPreserveTargets() async throws {
        let id = "0123456789abcdef01234567"
        let url = try XCTUnwrap(URL(string: "https://www.xiaohongshu.com/explore/" + id))
        let item = SearchItem(platform: .xhs, contentID: id, contentType: .video, title: "沿海", url: url.absoluteString)
        let page = try await run(WebCommentScript.visible, html: """
        <main class="comments-list">
          <div class="parent-comment">
            <div class="comment-item" id="comment-1"><b class="name">岛屿</b><div class="content">几点拍的</div></div>
            <div class="reply-container">
              <div class="comment-item" id="comment-2"><b class="name">长夏</b><div class="content">清晨</div></div>
              <div class="comment-item" data-comment-id="3" data-target-comment-id="2"><div class="content">谢谢</div></div>
            </div>
          </div>
          <div class="comment-item" id="comment-4"><div class="content">另一楼</div></div>
          <div class="reply-container">
            <div class="comment-item" id="comment-5"><div class="content">同意</div></div>
            <div aria-hidden="true"><div class="comment-item" id="comment-6"><div class="content">已隐藏</div></div></div>
          </div>
        </main>
        """, at: url)
        let result = try XCTUnwrap(OfficialPageResponse.comments(page, at: url, item: item))
        XCTAssertEqual(result.comments.map(\.id), ["1", "4"])
        XCTAssertEqual(result.comments.first?.replies.map(\.text), ["清晨", "谢谢"])
        XCTAssertEqual(result.comments.first?.replies.last?.replyToAuthor, "长夏")
        XCTAssertEqual(result.comments.last?.replies.map(\.id), ["5"])
    }

    func testFlatXHSCommentsUseOnlyMatchingNoteRelationshipsAndVisibleText() async throws {
        let id = "0123456789abcdef01234567"
        let url = try XCTUnwrap(URL(string: "https://www.xiaohongshu.com/explore/" + id))
        let item = SearchItem(platform: .xhs, contentID: id, contentType: .note, title: "山谷", url: url.absoluteString)
        let html = """
        <div class="comments-container">
          <div class="comment-item" id="comment-r"><div class="content">谢谢</div></div>
          <div class="comment-item" id="comment-p"><div class="content">地点</div></div>
          <div class="comment-item" id="comment-q"><span class="name">云朵</span><div class="content">山脚</div></div>
          <div class="comment-item" id="comment-a"><div class="content">独立</div></div>
        </div>
        """
        let setup = """
        window.__INITIAL_STATE__ = {note:{currentNoteId:{_rawValue:'\(id)'},noteDetailMap:{'\(id)':{
          comments:{list:[{id:'p',subComments:[{id:'r',targetComment:{id:'q'}},{id:'q'},{id:'z',content:'未显示'}]}]}
        }}}}
        """
        let page = try await run(WebCommentScript.visible, html: html, at: url, setup: setup)
        let result = try XCTUnwrap(OfficialPageResponse.comments(page, at: url, item: item))
        XCTAssertEqual(result.comments.map(\.id), ["p", "a"])
        XCTAssertEqual(result.comments.first?.replies.map(\.id), ["r", "q"])
        XCTAssertEqual(result.comments.first?.replies.first?.replyToAuthor, "云朵")
        let switched = try await run(WebCommentScript.visible, html: html, at: url,
                                     setup: setup + "; window.__INITIAL_STATE__.note.currentNoteId='aaaaaaaaaaaaaaaaaaaaaaaa'")
        XCTAssertNil(try OfficialPageResponse.comments(switched, at: url, item: item))
    }

    func testNestedDouyinCommentDoesNotSupplyMissingParentText() async throws {
        let id = "1234567890123456789"
        let url = try XCTUnwrap(URL(string: "https://www.douyin.com/video/" + id))
        let item = SearchItem(platform: .douyin, contentID: id, contentType: .video, title: "山谷", url: url.absoluteString)
        let page = try await run(WebCommentScript.visible, html: """
        <div data-e2e="comment-list">
          <div data-e2e="comment-item" id="p">
            <div data-e2e="comment-item" id="r"><div data-e2e="comment-text">仍可见</div></div>
          </div>
        </div>
        """, at: url)
        let result = try XCTUnwrap(OfficialPageResponse.comments(page, at: url, item: item))
        XCTAssertEqual(result.comments.map(\.id), ["r"])
        XCTAssertEqual(result.comments.first?.isReply, true)
    }

    func testLoginPromptIsNotAnEmptySuccess() async throws {
        let url = try XCTUnwrap(OfficialPageURLs.searchURL(platform: .xhs, keyword: "日落"))
        let envelope = try await run(XHSWebScripts.extractResults, html: "<input placeholder='手机号'>", at: url)
        XCTAssertThrowsError(try OfficialPageResponse.search(envelope, at: url, platform: .xhs, keyword: "日落", page: 1)) {
            XCTAssertEqual(($0 as? PlatformError)?.kind, .loginRequired)
        }
    }

    func testSessionProbeHandlesVue3RefAndDouyinProfileURL() async throws {
        let xhsURL = try XCTUnwrap(URL(string: "https://www.xiaohongshu.com/explore"))
        let xhsScript = try XCTUnwrap(SessionProbeScripts.script(for: .xhs))
        let xhsEnvelope = try await run(
            xhsScript,
            html: "<main></main>",
            at: xhsURL,
            setup: "window.__INITIAL_STATE__ = { user: { loggedIn: { _rawValue: true } } };"
        )
        XCTAssertEqual(JSONValue.bool(xhsEnvelope.raw["auth"]), true)

        let douyinURL = try XCTUnwrap(URL(string: "https://www.douyin.com/user/MS4wLjABAAAA_test_profile"))
        let douyinScript = try XCTUnwrap(SessionProbeScripts.script(for: .douyin))
        let douyinEnvelope = try await run(douyinScript, html: "<main></main>", at: douyinURL)
        XCTAssertEqual(JSONValue.bool(douyinEnvelope.raw["auth"]), true)
    }
}
