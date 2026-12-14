// 四野 iOS —— 偏好设置与本地状态。
//
// 所有会跨启动保留的轻量偏好都放这里，用 `UserDefaults`（与桌面端的
// localStorage 对应）。收藏/历史这类较大的数据在 `SiYeCore.LibraryStore`。

import Foundation
import SwiftUI
import SiYeCore

/// 可观察的应用偏好。
@MainActor
final class AppPreferences: ObservableObject {
    static let shared = AppPreferences()

    private let defaults = UserDefaults.standard

    // MARK: 外观

    @Published var themeMode: ThemeMode {
        didSet { defaults.set(themeMode.rawValue, forKey: Keys.themeMode) }
    }

    @Published var accent: AccentColorChoice {
        didSet { defaults.set(accent.rawValue, forKey: Keys.accent) }
    }

    // MARK: 搜索

    /// 已勾选的平台。空数组表示还没选过（首次进入引导用户勾一个）。
    @Published var selectedPlatforms: [Platform] {
        didSet { defaults.set(selectedPlatforms.map(\.rawValue), forKey: Keys.selectedPlatforms) }
    }

    @Published var sortMode: SearchSortMode {
        didSet { defaults.set(sortMode.rawValue, forKey: Keys.sortMode) }
    }

    /// 列表 / 网格视图偏好。
    @Published var usesGridLayout: Bool {
        didSet { defaults.set(usesGridLayout, forKey: Keys.gridLayout) }
    }

    /// 每平台搜索数量（1–40）。
    @Published var limitPerPlatform: Int {
        didSet {
            let clamped = max(Platform.minLimitPerPlatform, min(limitPerPlatform, Platform.maxLimitPerPlatform))
            if clamped != limitPerPlatform {
                limitPerPlatform = clamped
                return
            }
            defaults.set(limitPerPlatform, forKey: Keys.limitPerPlatform)
        }
    }

    // MARK: 首次运行

    /// 是否已接受使用须知（免责声明）。
    @Published var licenseAccepted: Bool {
        didSet { defaults.set(licenseAccepted, forKey: Keys.licenseAccepted) }
    }

    /// 是否已看过新手引导（或选择跳过）。
    @Published var onboardingCompleted: Bool {
        didSet { defaults.set(onboardingCompleted, forKey: Keys.onboardingCompleted) }
    }

    /// 用户是否明确关闭了新手引导的自动弹出（与「已完成」分开：关闭后不再
    /// 自动弹，但帮助页仍可手动重开）。
    @Published var onboardingDismissedForever: Bool {
        didSet { defaults.set(onboardingDismissedForever, forKey: Keys.onboardingDismissedForever) }
    }

    // MARK: 阅读

    /// 站内阅读字号（16–24，默认 18）。
    @Published var readerFontSize: Double {
        didSet {
            let clamped = max(16, min(readerFontSize, 24))
            if clamped != readerFontSize {
                readerFontSize = clamped
                return
            }
            defaults.set(readerFontSize, forKey: Keys.readerFontSize)
        }
    }

    private init() {
        let defaults = UserDefaults.standard
        // UI 冒烟测试用：每次都以「全新安装」状态启动（不认已接受的使用须知、
        // 已完成的引导与上次勾选），保证截图与断言可重复。只在调试/测试进程里用。
        if ProcessInfo.processInfo.arguments.contains("-siye.uiTestReset") {
            for key in [Keys.themeMode, Keys.accent, Keys.selectedPlatforms, Keys.sortMode,
                        Keys.gridLayout, Keys.limitPerPlatform, Keys.licenseAccepted,
                        Keys.onboardingCompleted, Keys.onboardingDismissedForever,
                        Keys.readerFontSize] {
                defaults.removeObject(forKey: key)
            }
        }
        let modeRaw = defaults.string(forKey: Keys.themeMode) ?? ""
        themeMode = ThemeMode(rawValue: modeRaw) ?? .system
        let accentRaw = defaults.string(forKey: Keys.accent) ?? ""
        accent = AccentColorChoice(rawValue: accentRaw) ?? .azure
        let savedPlatforms = (defaults.array(forKey: Keys.selectedPlatforms) as? [String]) ?? []
        let parsedPlatforms = savedPlatforms.compactMap { Platform(rawValue: $0) }
        // 首次运行（键不存在）默认勾选 B站 + 知乎：这两个平台原生 HTTP 可用，
        // 不依赖网页登录，用户第一次搜索更容易直接成功；其余平台由用户勾选。
        selectedPlatforms = parsedPlatforms.isEmpty && defaults.object(forKey: Keys.selectedPlatforms) == nil
            ? [.bilibili, .zhihu]
            : parsedPlatforms
        let sortRaw = defaults.string(forKey: Keys.sortMode) ?? ""
        sortMode = SearchSortMode(rawValue: sortRaw) ?? .comprehensive
        usesGridLayout = defaults.object(forKey: Keys.gridLayout) as? Bool ?? false
        let limit = defaults.integer(forKey: Keys.limitPerPlatform)
        limitPerPlatform = limit == 0 ? Platform.defaultLimitPerPlatform : max(1, min(limit, Platform.maxLimitPerPlatform))
        licenseAccepted = defaults.bool(forKey: Keys.licenseAccepted)
        onboardingCompleted = defaults.bool(forKey: Keys.onboardingCompleted)
        onboardingDismissedForever = defaults.bool(forKey: Keys.onboardingDismissedForever)
        let fontSize = defaults.double(forKey: Keys.readerFontSize)
        readerFontSize = fontSize == 0 ? 18 : max(16, min(fontSize, 24))
    }

    /// 根据系统深浅解析出当前调色板。
    func palette(systemIsDark: Bool) -> ThemePalette {
        let isDark: Bool
        switch themeMode {
        case .light: isDark = false
        case .dark: isDark = true
        case .system: isDark = systemIsDark
        }
        return ThemePalette(mode: themeMode, accent: accent, isDark: isDark)
    }

    private enum Keys {
        static let themeMode = "siye.themeMode"
        static let accent = "siye.accent"
        static let selectedPlatforms = "siye.selectedPlatforms"
        static let sortMode = "siye.sortMode"
        static let gridLayout = "siye.gridLayout"
        static let limitPerPlatform = "siye.limitPerPlatform"
        static let licenseAccepted = "siye.licenseAccepted"
        static let onboardingCompleted = "siye.onboardingCompleted"
        static let onboardingDismissedForever = "siye.onboardingDismissedForever"
        static let readerFontSize = "siye.readerFontSize"
    }
}
