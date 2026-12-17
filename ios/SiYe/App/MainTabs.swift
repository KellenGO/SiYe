// 四野 iOS —— 主导航。
//
// 五个标签：搜索（含首页与结果）、收藏、历史、账号、设置。
// 与桌面端一致把「搜索」做成一个连续流程（首页 → 结果），而不是两个标签：
// 手机屏幕上标签越多单个越难按，且用户搜完最常做的是「回首页再搜」。

import SwiftUI
import SiYeCore

struct MainTabs: View {
    @EnvironmentObject private var model: AppModel
    @EnvironmentObject private var preferences: AppPreferences
    @Environment(\.theme) private var theme

    /// 当前标签。
    @State private var tab: Tab = .search
    /// 搜索页是否显示结果（false = 首页）。
    @State private var showsResults = false
    @State private var accountsFocus: Platform?

    enum Tab: Hashable {
        case search, favorites, history, accounts, settings
    }

    var body: some View {
        TabView(selection: $tab) {
            searchTab
                .tabItem { Label("搜索", systemImage: "magnifyingglass") }
                .tag(Tab.search)

            FavoritesPage()
                .tabItem { Label("收藏", systemImage: "star") }
                .tag(Tab.favorites)

            HistoryPage()
                .tabItem { Label("历史", systemImage: "clock.arrow.circlepath") }
                .tag(Tab.history)

            AccountsPage(focusPlatform: $accountsFocus)
                .tabItem { Label("账号", systemImage: "person.crop.circle") }
                .tag(Tab.accounts)

            SettingsPage()
                .tabItem { Label("设置", systemImage: "gearshape") }
                .tag(Tab.settings)
        }
        #if DEBUG || SIYE_FEEDBACK
        .onChange(of: feedbackPage, initial: true) {
            model.feedbackPage = feedbackPage
            FeedbackLog.record("page " + feedbackPage)
        }
        #endif
        .tint(theme.brand)
        .environment(\.openAccounts, OpenAccountsAction { platform in
            accountsFocus = platform
            tab = .accounts
        })
        .environment(\.openSearchTab, OpenSearchTabAction {
            tab = .search
            model.activeReading = nil
            showsResults = false
        })
        .onChange(of: showsResults) { _, visible in
            if !visible { model.leaveResults() }
        }
        .onChange(of: preferences.rememberSearches) { _, remember in
            if !remember && !showsResults { model.discardSearch() }
        }
        .onChange(of: model.searchSnapshot.keyword) { _, keyword in
            if keyword.isEmpty { showsResults = false }
        }
    }

    #if DEBUG || SIYE_FEEDBACK
    private var feedbackPage: String {
        switch tab {
        case .search:
            if let target = model.activeReading { return "阅读 " + target.item.platform.displayName }
            return showsResults ? "搜索结果" : "搜索首页"
        case .favorites: return "收藏"
        case .history: return "历史"
        case .accounts: return "账号"
        case .settings: return "设置"
        }
    }
    #endif

    private var searchTab: some View {
        NavigationStack {
            SearchHomePage(
                onSearch: { keyword in
                    if model.search(keyword: keyword) { showsResults = true }
                },
                lastKeyword: model.searchSnapshot.keyword,
                onReopenLast: { showsResults = !model.searchSnapshot.keyword.isEmpty }
            )
            .navigationDestination(isPresented: $showsResults) {
                SearchResultsPage(
                    onBackToHome: { showsResults = false },
                    onOpenReading: { item in model.openReading(item) }
                )
                .navigationDestination(item: $model.activeReading) { target in
                    ReadingView(target: target)
                }
            }
        }
    }
}

// MARK: - 跨页跳转

/// 从任意页面跳到账号页并聚焦某平台（例如「需要登录」提示的按钮）。
///
/// 不标 `Sendable`：SwiftUI 的环境值不需要它，而 `@MainActor` 闭包本身也不是
/// Sendable；强行标注会让编译失败。
struct OpenAccountsAction {
    let handler: @MainActor (Platform?) -> Void

    @MainActor
    func callAsFunction(_ platform: Platform?) {
        handler(platform)
    }
}

private struct OpenAccountsKey: EnvironmentKey {
    static let defaultValue = OpenAccountsAction { _ in }
}

/// 从任意页面切回搜索标签。
struct OpenSearchTabAction {
    let handler: @MainActor () -> Void

    @MainActor
    func callAsFunction() {
        handler()
    }
}

private struct OpenSearchTabKey: EnvironmentKey {
    static let defaultValue = OpenSearchTabAction {}
}

extension EnvironmentValues {
    var openAccounts: OpenAccountsAction {
        get { self[OpenAccountsKey.self] }
        set { self[OpenAccountsKey.self] = newValue }
    }

    var openSearchTab: OpenSearchTabAction {
        get { self[OpenSearchTabKey.self] }
        set { self[OpenSearchTabKey.self] = newValue }
    }
}
