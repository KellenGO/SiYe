// 四野 iOS 测试目标：验证 App 层与核心库的组装（偏好解析、主题、列表映射）。
//
// 核心规则（签名、解析、排序、去重、收藏库）在 `SiYeCore` 的 SwiftPM 测试里，
// 那些测试可以在没有 Xcode 的机器（Windows / Linux）上跑。这里只测必须在
// iOS 运行时 / 主 actor 上验证的部分，保持精简。

import XCTest
import UIKit
@testable import SiYe
import SiYeCore

@MainActor
final class SiYeAppTests: XCTestCase {
    #if DEBUG
    func testFeedbackExcludesRawFailureAndBoundsHistory() {
        let state = PlatformSearchState(platform: .xhs, status: .failed,
                                        failure: PlatformError(.parse, "secret URL and keyword"))
        XCTAssertEqual(FeedbackLog.summary(state), "xhs failed page=0 count=0 error=parse")
        for i in 0...60 { FeedbackLog.record("sample \(i)") }
        XCTAssertEqual(FeedbackLog.lines.count, 60)
        XCTAssertTrue(FeedbackLog.lines.first?.hasSuffix("sample 1") == true)
        XCTAssertTrue(FeedbackLog.lines.last?.hasSuffix("sample 60") == true)
    }

    func testFeedbackReaderContextAndCountsDoNotExposeContentOrURLs() throws {
        let id = "111111111111111111111111"
        let url = try XCTUnwrap(URL(string: "https://www.xiaohongshu.com/explore/\(id)?xsec_token=private"))
        let item = SearchItem(platform: .xhs, contentID: id, contentType: .video, title: "不记录标题", url: url.absoluteString)
        XCTAssertEqual(FeedbackLog.readingPage(item, panel: .comments), "小红书 · 视频 · 评论")
        let data = WebScriptEnvelope(json: [
            "id": id, "url": url.absoluteString, "items": [
                ["id": "1", "text": "不记录正文", "author": "不记录名字"],
                ["id": "2", "text": "不记录回复", "threadID": "1"],
                ["id": "3", "text": "未归组回复", "parentID": "missing"]
            ]
        ])
        let page = try XCTUnwrap(OfficialPageResponse.comments(data, at: url, item: item))
        XCTAssertEqual(FeedbackLog.commentSummary(page, platform: .xhs), "comments xhs roots=1 replies=1 ungrouped=1")
    }

    func testFeedbackSharesReadableFilesWithOptInScreenshotAndIsolatedCleanup() throws {
        let report = "复现步骤\n搜索 → 点视频\n四野"
        let plain = try FeedbackExport(text: report, png: nil)
        let text = try XCTUnwrap(plain.urls.first)
        XCTAssertEqual(plain.urls.map(\.pathExtension), ["txt"])
        XCTAssertEqual(try Data(contentsOf: text), Data(report.utf8))
        let renderer = UIGraphicsImageRenderer(size: CGSize(width: 2, height: 2))
        let png = renderer.pngData { context in
            UIColor.blue.setFill()
            context.fill(CGRect(x: 0, y: 0, width: 2, height: 2))
        }
        var attachments: FeedbackExport? = try FeedbackExport(text: report, png: png)
        let urls = try XCTUnwrap(attachments?.urls)
        XCTAssertEqual(urls.map(\.pathExtension), ["txt", "png"])
        let image = try XCTUnwrap(urls.last)
        XCTAssertEqual(try Data(contentsOf: image), png)
        XCTAssertNotNil(UIImage(contentsOfFile: image.path))
        XCTAssertNotEqual(text.deletingLastPathComponent(), image.deletingLastPathComponent())
        plain.removeFiles()
        XCTAssertFalse(FileManager.default.fileExists(atPath: text.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: image.path))
        attachments = nil
        XCTAssertFalse(FileManager.default.fileExists(atPath: image.deletingLastPathComponent().path))
    }
    #endif

    func testAccentChoicesMatchDesktopPalette() {
        // 桌面端 webui/src/store/themeStore.ts 的 8 个主题色。
        XCTAssertEqual(AccentColorChoice.allCases.map(\.rawValue), [
            "azure", "graphite", "pine", "teal", "violet", "rose", "wine", "ochre",
        ])
        XCTAssertEqual(AccentColorChoice.allCases.map(\.displayName), [
            "湛蓝", "石墨", "松绿", "青碧", "紫藤", "玫瑰", "酒红", "赭橙",
        ])
    }

    func testThemePaletteModesResolve() {
        let light = ThemePalette(mode: .light, accent: .azure, isDark: false)
        let dark = ThemePalette(mode: .dark, accent: .azure, isDark: true)
        XCTAssertFalse(light.isDark)
        XCTAssertTrue(dark.isDark)
        XCTAssertNotEqual(light.background, dark.background)
        // 平台品牌色不随「主题色」变化（与桌面端一致）；抖音在深浅底上需要不同
        // 亮度才看得清，所以只比较不随主题色的平台。
        XCTAssertEqual(light.platformColor(.xhs), dark.platformColor(.xhs))
        XCTAssertEqual(light.platformColor(.bilibili), dark.platformColor(.bilibili))
    }

    func testPreferenceBoundsAndDeliberateEmptySelectionPersist() throws {
        let name = "com.kellengo.siye.test.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        let settings = AppPreferences(defaults: defaults)
        XCTAssertEqual(settings.selectedPlatforms, [.bilibili, .zhihu])
        XCTAssertFalse(settings.licenseAccepted)
        settings.limitPerPlatform = 1_000
        settings.readerFontSize = 40
        settings.selectedPlatforms = []
        XCTAssertTrue(settings.usesGridLayout)
        settings.usesGridLayout = false
        XCTAssertTrue(settings.rememberSearches)
        XCTAssertTrue(settings.rememberVisits)
        settings.rememberSearches = false
        settings.rememberVisits = false
        let restored = AppPreferences(defaults: defaults)
        XCTAssertEqual(restored.limitPerPlatform, Platform.maxLimitPerPlatform)
        XCTAssertEqual(restored.readerFontSize, 24)
        XCTAssertEqual(restored.selectedPlatforms, [])
        XCTAssertFalse(restored.usesGridLayout)
        XCTAssertFalse(restored.rememberSearches)
        XCTAssertFalse(restored.rememberVisits)
        restored.readerFontSize = .nan
        XCTAssertEqual(restored.readerFontSize, 18)
    }

    #if DEBUG
    func testOfflineModelRequiresConsentAndRestoresReaderFromSearch() async throws {
        let model = UITestFixtures.makeModel()
        await model.loadTrendingIfNeeded()
        XCTAssertTrue(model.trendingResults.isEmpty)
        model.search(keyword: "徒步")
        XCTAssertTrue(model.coordinator.snapshot().keyword.isEmpty)
        model.preferences.licenseAccepted = true
        await model.loadTrendingIfNeeded()
        XCTAssertEqual(model.trendingResults.count, 3)
        XCTAssertTrue(model.trendingResults.values.allSatisfy { !$0.failed })
        model.search(keyword: "徒步")
        for _ in 0..<150 where model.coordinator.snapshot().isRunning {
            try await Task.sleep(for: .milliseconds(40))
        }
        let response = model.coordinator.snapshot()
        XCTAssertEqual(response.succeededCount, 2)
        let article = try XCTUnwrap(response.results.first { $0.contentType == .article })
        let page = try await model.loadReading(article)
        XCTAssertEqual(page.source, .search)
        XCTAssertTrue(page.blocks.contains(.heading(level: 2, text: "从地图上的一个点开始")))
        model.toggleFavorite(article)
        XCTAssertTrue(model.library.isFavorite(article))
        XCTAssertTrue(UITestFixtures.makeModel().library.snapshot().entries.isEmpty)
    }
    func testDisabledHistoryDoesNotRecordOrReopenEvenIfEnabledAgain() {
        let model = UITestFixtures.makeModel()
        model.preferences.licenseAccepted = true
        model.preferences.rememberSearches = false
        model.preferences.rememberVisits = false
        XCTAssertTrue(model.search(keyword: "临时查询"))
        let item = SearchItem(platform: .bilibili, contentID: "BV1111111111", contentType: .video,
                              title: "样本", url: "https://www.bilibili.com/video/BV1111111111")
        model.recordVisit(item)
        XCTAssertTrue(model.library.snapshot().history.isEmpty)
        XCTAssertTrue(model.library.snapshot().searchHistory.isEmpty)
        model.preferences.rememberSearches = true
        model.leaveResults()
        XCTAssertTrue(model.searchSnapshot.keyword.isEmpty)
        XCTAssertTrue(model.coordinator.snapshot().platforms.isEmpty)
    }
    #endif

    func testOrderedReadingRowsRestartAfterTextAndUnorderedLists() {
        let numbered = ReadingBlock.listItem(ordered: true, text: "条目")
        let rows = ReadingRow.makeRows([
            numbered, numbered, .paragraph("段落"), numbered,
            .listItem(ordered: false, text: "项目"), numbered
        ])
        XCTAssertEqual(rows.map(\.marker), ["1.", "2.", "•", "1.", "•", "1."])
        XCTAssertEqual(rows.map(\.id), Array(0..<6))
    }

    func testLibraryStoreRoundTripOnDisk() throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("siye-tests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let file = directory.appendingPathComponent("library.json")
        let store = LibraryStore(storage: FileLibraryStorage(fileURL: file))
        let item = SearchItem(
            platform: .bilibili,
            contentID: "BV1test",
            contentType: .video,
            title: "测试视频",
            url: "https://www.bilibili.com/video/BV1test"
        )
        try store.addFavorite(item)
        try store.updateNote(item, note: "测试备注")
        let reloaded = LibraryStore(storage: FileLibraryStorage(fileURL: file))
        XCTAssertTrue(reloaded.isFavorite(item))
        XCTAssertEqual(reloaded.entry(for: item)?.note, "测试备注")
    }

    func testColdLaunchUsesOnlyMatchingLocalSessionEvidence() throws {
        let name = "com.kellengo.siye.test.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        let cookie = try XCTUnwrap(HTTPCookie(properties: [
            .domain: ".xiaohongshu.com", .name: "web_session", .value: "sample", .path: "/"
        ]))
        let original = SessionStore(defaults: defaults)
        XCTAssertEqual(original.localStatuses(from: [cookie])[.xhs], .captured)
        original.markVerified(for: .xhs, fingerprint: SessionEvidence.fingerprint(for: .xhs, cookieHeader: "web_session=sample"))
        let restored = SessionStore(defaults: defaults)
        XCTAssertEqual(restored.localStatuses(from: [])[.xhs], .signedOut)
        let statuses = restored.localStatuses(from: [cookie])
        XCTAssertEqual(statuses[.xhs], .signedIn)
        XCTAssertEqual(statuses[.zhihu], .signedOut)
        let changed = try XCTUnwrap(HTTPCookie(properties: [
            .domain: ".xiaohongshu.com", .name: "web_session", .value: "different", .path: "/"
        ]))
        XCTAssertEqual(restored.localStatuses(from: [changed])[.xhs], .captured)
    }

    func testSessionCookieReaderNeverReturnsOtherPlatformCookies() async {
        // 真实 WKWebView cookie 在测试进程里不可用（需要 UI 主机），这里只确认
        // reader 返回的是字符串且不抛错；平台归属判定在 SiYeCore 测试里覆盖。
        let header = await SessionStore.shared.cookieHeader(for: .bilibili)
        XCTAssertFalse(header.contains("d_c0"))
    }
}
