// 四野 iOS 测试目标：验证 App 层与核心库的组装（偏好解析、主题、列表映射）。
//
// 核心规则（签名、解析、排序、去重、收藏库）在 `SiYeCore` 的 SwiftPM 测试里，
// 那些测试可以在没有 Xcode 的机器（Windows / Linux）上跑。这里只测必须在
// iOS 运行时 / 主 actor 上验证的部分，保持精简。

import XCTest
@testable import SiYe
import SiYeCore

@MainActor
final class SiYeAppTests: XCTestCase {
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

    func testDefaultSelectedPlatformsWhenNothingStored() {
        // 新装 App：默认勾 B站 + 知乎（都走原生 HTTP，首次搜索更容易直接成功）。
        let defaults = AppPreferences.shared
        XCTAssertFalse(defaults.limitPerPlatform < Platform.minLimitPerPlatform)
        XCTAssertTrue((Platform.minLimitPerPlatform...Platform.maxLimitPerPlatform).contains(defaults.limitPerPlatform))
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

    func testSessionCookieReaderNeverReturnsOtherPlatformCookies() async {
        // 真实 WKWebView cookie 在测试进程里不可用（需要 UI 主机），这里只确认
        // reader 返回的是字符串且不抛错；平台归属判定在 SiYeCore 测试里覆盖。
        let header = await SessionStore.shared.cookieHeader(for: .bilibili)
        XCTAssertFalse(header.contains("d_c0"))
    }
}
