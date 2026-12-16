// 文本清洗、指标格式化与 URL 安全测试。
//
// 这些函数看起来平淡，但它们决定了：标题里会不会漏出 `<em class="keyword">`、
// 卡片会不会因为 `https://www.bilibili.com.evil.net/…` 被点开、指标会不会把
// 缺失值显示成 0。全部按「平台真实返回的形状」写用例。

import XCTest
@testable import SiYeCore

final class TextTests: XCTestCase {
    // MARK: 标题 / 摘要清洗

    func testStripsBilibiliHighlightTags() {
        let raw = "突破<em class=\"keyword\">DeepSeek</em> 正式发布新模型 <em class=\"keyword\">DeepSeek</em>-V4"
        XCTAssertEqual(TextClean.title(raw), "突破DeepSeek 正式发布新模型 DeepSeek-V4")
    }

    func testDecodesEntities() {
        XCTAssertEqual(TextClean.plain("A &amp; B &lt;tag&gt; &quot;q&quot; &#39;s&#39;"), "A & B <tag> \"q\" 's'")
        XCTAssertEqual(TextClean.plain("emoji &#x1F600;"), "emoji 😀")
        XCTAssertEqual(TextClean.plain("中文&hellip;"), "中文…")
        XCTAssertEqual(TextClean.plain("&unknown; stays"), "&unknown; stays")
    }

    func testCollapsesWhitespaceAndZeroWidth() {
        XCTAssertEqual(TextClean.plain("a\u{200B}b  c\n\td"), "ab c d")
        XCTAssertEqual(TextClean.plain("  padded  "), "padded")
    }

    func testSnippetPlaceholdersBecomeEmpty() {
        XCTAssertEqual(TextClean.snippet("-"), "")
        XCTAssertEqual(TextClean.snippet("暂无简介"), "")
        XCTAssertEqual(TextClean.snippet(""), "")
        XCTAssertEqual(TextClean.snippet("真实简介"), "真实简介")
    }

    func testStripsNoiseSuffix() {
        XCTAssertEqual(TextClean.title("某教程（附完整文档）"), "某教程")
        XCTAssertEqual(TextClean.title("某教程（完整版）"), "某教程")
        XCTAssertEqual(TextClean.title("正常标题"), "正常标题")
    }

    func testNormalizeForMatchHandlesFullWidthAndCase() {
        XCTAssertEqual(TextClean.normalizeForMatch("ＤｅｅｐＳｅｅｋ"), "deepseek")
        XCTAssertEqual(TextClean.normalizeForMatch("DeepSeek"), "deepseek")
        XCTAssertEqual(TextClean.normalizeForMatch("全　角"), "全 角")
    }

    func testHTMLToPlainKeepsBlockBreaks() {
        let html = "<p>第一段</p><p>第二段<br>换行</p><div>块</div><script>alert(1)</script>"
        let text = TextClean.htmlToPlain(html)
        XCTAssertTrue(text.contains("第一段"))
        XCTAssertTrue(text.contains("第二段\n换行"))
        XCTAssertFalse(text.contains("<p>"))
        XCTAssertFalse(text.contains("alert(1)"), "scripts must not survive htmlToPlain")
    }

    // MARK: URL 安全

    func testHTTPSURLChecksHostNotPrefix() {
        // 历史教训：前缀匹配会放过 `bilibili.com.evil.net`。
        XCTAssertNil(URLSafety.httpsURL("https://www.bilibili.com.evil.net/video/BV1", allowedHosts: ["bilibili.com"]))
        XCTAssertNotNil(URLSafety.httpsURL("https://www.bilibili.com/video/BV1", allowedHosts: ["bilibili.com"]))
        XCTAssertNotNil(URLSafety.httpsURL("https://bilibili.com/video/BV1", allowedHosts: ["bilibili.com"]))
    }

    func testHTTPSURLRejectsInsecureAndOddForms() {
        XCTAssertNil(URLSafety.httpsURL("http://www.bilibili.com/video/BV1", allowedHosts: ["bilibili.com"]))
        XCTAssertNil(URLSafety.httpsURL("https://user:pw@www.bilibili.com/x", allowedHosts: ["bilibili.com"]))
        XCTAssertNil(URLSafety.httpsURL("https://www.bilibili.com:8080/x", allowedHosts: ["bilibili.com"]))
        XCTAssertNil(URLSafety.httpsURL("javascript:alert(1)", allowedHosts: ["bilibili.com"]))
        XCTAssertNil(URLSafety.httpsURL("", allowedHosts: ["bilibili.com"]))
        XCTAssertNil(URLSafety.httpsURL(nil, allowedHosts: ["bilibili.com"]))
    }

    func testHTTPSURLUpgradesProtocolRelative() {
        // B站封面给的是 `//i1.hdslb.com/...`。
        XCTAssertEqual(
            URLSafety.httpsURL("//i1.hdslb.com/bfs/a.jpg", allowedHosts: ["hdslb.com"])?.absoluteString,
            "https://i1.hdslb.com/bfs/a.jpg"
        )
    }

    func testContentURLUsesPerPlatformHosts() {
        XCTAssertNotNil(URLSafety.contentURL("https://www.zhihu.com/question/1/answer/2", platform: .zhihu))
        XCTAssertNil(URLSafety.contentURL("https://www.zhihu.com.evil.net/x", platform: .zhihu))
        XCTAssertNotNil(URLSafety.contentURL("https://zhuanlan.zhihu.com/p/1", platform: .zhihu))
        XCTAssertNotNil(URLSafety.contentURL("https://www.xiaohongshu.com/explore/abc", platform: .xhs))
        XCTAssertNotNil(URLSafety.contentURL("https://www.douyin.com/video/1", platform: .douyin))
    }

    // MARK: 指标格式化

    func testCompactNumbers() {
        XCTAssertEqual(MetricFormatter.compact(0), "0")
        XCTAssertEqual(MetricFormatter.compact(999), "999")
        XCTAssertEqual(MetricFormatter.compact(9_999), "9999")
        XCTAssertEqual(MetricFormatter.compact(10_000), "1万")
        XCTAssertEqual(MetricFormatter.compact(12_345), "1.2万")
        XCTAssertEqual(MetricFormatter.compact(154_000), "15.4万")
        XCTAssertEqual(MetricFormatter.compact(100_000_000), "1亿")
        XCTAssertEqual(MetricFormatter.compact(-5_000), "-5000")
    }

    func testParseCountHandlesPlatformShapes() {
        XCTAssertEqual(MetricFormatter.parseCount("1.2万")?.value, 12_000)
        XCTAssertEqual(MetricFormatter.parseCount("1.2万")?.approximate, true)
        XCTAssertEqual(MetricFormatter.parseCount("15.4k")?.value, 15_400)
        XCTAssertEqual(MetricFormatter.parseCount("1,234")?.value, 1_234)
        XCTAssertEqual(MetricFormatter.parseCount("99+")?.value, 99)
        XCTAssertEqual(MetricFormatter.parseCount("1.2M")?.value, 1_200_000)
        XCTAssertEqual(MetricFormatter.parseCount("1234")?.approximate, false)
        XCTAssertNil(MetricFormatter.parseCount("赞"))
        XCTAssertNil(MetricFormatter.parseCount(""))
        XCTAssertNil(MetricFormatter.parseCount(nil))
    }

    // MARK: 时长与相对时间

    func testDurationFormatting() {
        XCTAssertEqual(SearchItem.formatDuration(0), "0:00")
        XCTAssertEqual(SearchItem.formatDuration(106), "1:46")
        XCTAssertEqual(SearchItem.formatDuration(3723), "1:02:03")
    }

    func testRelativeTime() {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        XCTAssertEqual(RelativeTime.text(from: now.addingTimeInterval(-30), now: now), "刚刚")
        XCTAssertEqual(RelativeTime.text(from: now.addingTimeInterval(-120), now: now), "2 分钟前")
        XCTAssertEqual(RelativeTime.text(from: now.addingTimeInterval(-7200), now: now), "2 小时前")
        XCTAssertEqual(RelativeTime.text(from: now.addingTimeInterval(-86_400 * 3), now: now), "3 天前")
        // 未来时间不显示负数分钟。
        let future = RelativeTime.text(from: now.addingTimeInterval(600), now: now)
        XCTAssertFalse(future.contains("-"), "future timestamps must not render negative ages: \(future)")
    }

    // MARK: 平台

    func testPlatformOrderMatchesDesktop() {
        // 桌面端 webui/src/lib/platformMeta.ts 的顺序：小红书 → 抖音 → B站 → 知乎。
        XCTAssertEqual(Platform.allCases, [.xhs, .douyin, .bilibili, .zhihu])
        XCTAssertEqual(Platform.allCases.map(\.displayName), ["小红书", "抖音", "B站", "知乎"])
    }

    func testCookieDomainOwnership() {
        XCTAssertTrue(Platform.bilibili.ownsCookieDomain(".bilibili.com"))
        XCTAssertTrue(Platform.bilibili.ownsCookieDomain("api.bilibili.com"))
        XCTAssertFalse(Platform.bilibili.ownsCookieDomain("bilibili.com.evil.net"))
        XCTAssertTrue(Platform.zhihu.ownsCookieDomain(".zhihu.com"))
        XCTAssertFalse(Platform.zhihu.ownsCookieDomain("zhihu.com.evil.net"))
        XCTAssertTrue(Platform.xhs.ownsCookieDomain(".xiaohongshu.com"))
        XCTAssertTrue(Platform.douyin.ownsCookieDomain(".douyin.com"))
    }

    func testInAppReadingCapability() {
        // 类型本身的判断。
        XCTAssertTrue(ContentType.answer.supportsInAppReading)
        XCTAssertTrue(ContentType.article.supportsInAppReading)
        XCTAssertTrue(ContentType.note.supportsInAppReading)
        XCTAssertFalse(ContentType.video.supportsInAppReading)
        XCTAssertFalse(ContentType.question.supportsInAppReading)

        // 结合平台：抖音视频有 desc 正文，值得进阅读页；B站视频没有。
        let douyinVideo = SearchItem(platform: .douyin, contentID: "1", contentType: .video, title: "t")
        XCTAssertTrue(douyinVideo.supportsInAppReading)
        let bilibiliVideo = SearchItem(platform: .bilibili, contentID: "BV1", contentType: .video, title: "t")
        XCTAssertFalse(bilibiliVideo.supportsInAppReading)
        let zhihuVideo = SearchItem(platform: .zhihu, contentID: "zvideo:42", contentType: .video, title: "视频")
        XCTAssertFalse(zhihuVideo.supportsInAppReading)
    }

    func testFailureKindUncheckPolicy() {
        // 只有「重试也不会好」的原因才自动取消勾选；断网不该取消。
        XCTAssertTrue(FailureKind.loginRequired.shouldUncheckPlatform)
        XCTAssertTrue(FailureKind.challenge.shouldUncheckPlatform)
        XCTAssertTrue(FailureKind.rateLimited.shouldUncheckPlatform)
        XCTAssertFalse(FailureKind.network.shouldUncheckPlatform)
        XCTAssertFalse(FailureKind.cancelled.shouldUncheckPlatform)
    }
}

final class RequestPolicyTests: XCTestCase {
    func testCookieScopeMatchesNativeHostsOnly() {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        XCTAssertTrue(Platform.bilibili.acceptsSessionCookie(domain: ".bilibili.com", path: "/", expires: nil))
        XCTAssertTrue(Platform.zhihu.acceptsSessionCookie(domain: "WWW.ZHIHU.COM", path: "/", expires: now.addingTimeInterval(1), now: now))
        XCTAssertTrue(Platform.bilibili.acceptsSessionCookie(domain: ".api.bilibili.com", path: "/", expires: nil))
        XCTAssertTrue(Platform.douyin.acceptsSessionCookie(domain: ".douyin.com", path: "/", expires: nil))
        XCTAssertTrue(Platform.douyin.acceptsSessionCookie(domain: "www.douyin.com", path: "/", expires: nil))
        for domain in ["bilibili.com", "www.bilibili.com", ".passport.bilibili.com", ".com", ".bilibili.com.evil.net", ".zhihu.com", ""] {
            XCTAssertFalse(Platform.bilibili.acceptsSessionCookie(domain: domain, path: "/", expires: nil), domain)
        }
        XCTAssertFalse(Platform.douyin.acceptsSessionCookie(domain: ".sso.douyin.com", path: "/", expires: nil))
        XCTAssertFalse(Platform.zhihu.acceptsSessionCookie(domain: ".zhihu.com", path: "/signin", expires: nil))
        XCTAssertFalse(Platform.zhihu.acceptsSessionCookie(domain: ".zhihu.com", path: "/", expires: now, now: now))
        XCTAssertFalse(Platform.xhs.acceptsSessionCookie(domain: ".xiaohongshu.com", path: "/", expires: nil))
        XCTAssertTrue(Platform.xhs.acceptsEvidenceCookie(domain: ".xiaohongshu.com", path: "/", expires: nil))
        XCTAssertFalse(Platform.xhs.acceptsEvidenceCookie(domain: ".xhscdn.com", path: "/", expires: nil))
    }

    func testBrowserIdentityAndSessionEvidence() {
        XCTAssertFalse(BrowserIdentity.prefersDesktopForLogin(.bilibili))
        XCTAssertFalse(BrowserIdentity.prefersDesktopForLogin(.zhihu))
        XCTAssertFalse(BrowserIdentity.prefersDesktopForLogin(.xhs))
        XCTAssertFalse(BrowserIdentity.prefersDesktopForLogin(.douyin))
        XCTAssertTrue(BrowserIdentity.mobileSafariUserAgent.contains("iPhone"))
        XCTAssertTrue(BrowserIdentity.mobileSafariUserAgent.contains("Safari/"))
        XCTAssertTrue(BrowserIdentity.desktopSafariUserAgent.contains("Version/"))
        XCTAssertEqual(Platform.bilibili.loginURL(desktop: false)?.absoluteString, "https://passport.bilibili.com/h5-app/passport/login")
        XCTAssertEqual(Platform.bilibili.loginURL(desktop: true)?.absoluteString, "https://passport.bilibili.com/login")

        XCTAssertNotNil(BrowserIdentity.loginAllowedURL("https://passport.douyin.com/login", platform: .douyin))
        XCTAssertNotNil(BrowserIdentity.loginAllowedURL("https://sso.douyin.com/auth", platform: .douyin))
        XCTAssertNil(BrowserIdentity.loginAllowedURL("https://evil.example/login", platform: .douyin))

        XCTAssertNil(SessionEvidence.fingerprint(for: .zhihu, cookieHeader: "d_c0=only_dc0"))
        let fp1 = SessionEvidence.fingerprint(for: .zhihu, cookieHeader: "z_c0=secret_val; d_c0=dev_val")
        let fp2 = SessionEvidence.fingerprint(for: .zhihu, cookieHeader: "d_c0=dev_val; z_c0=secret_val")
        XCTAssertNotNil(fp1)
        XCTAssertEqual(fp1, fp2)
        XCTAssertFalse(fp1?.contains("secret_val") ?? true)
        XCTAssertNotNil(SessionEvidence.fingerprint(for: .bilibili, cookieHeader: "SESSDATA=abc"))
        XCTAssertNotNil(SessionEvidence.fingerprint(for: .xhs, cookieHeader: "web_session=xyz"))
        XCTAssertNotNil(SessionEvidence.fingerprint(for: .douyin, cookieHeader: "sessionid_ss=123"))
    }

    func testAPIOriginIsPreservedOnRedirect() {
        let original = URL(string: "https://api.bilibili.com/path")
        let valid = URL(string: "https://API.BILIBILI.COM:443/new")
        XCTAssertTrue(APIRequestPolicy.permitsRedirect(from: original, to: valid))
        XCTAssertFalse(APIRequestPolicy.permitsRedirect(from: nil, to: valid))
        XCTAssertFalse(APIRequestPolicy.permitsRedirect(from: original, to: nil))
        for target in ["https://www.bilibili.com", "https://api.bilibili.com.evil.net",
                       "http://api.bilibili.com", "https://api.bilibili.com:8443",
                       "https://u:p@api.bilibili.com", "file:///tmp/test"] {
            XCTAssertFalse(APIRequestPolicy.permitsRedirect(from: original, to: URL(string: target)), target)
        }
    }
}
