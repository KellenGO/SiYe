// 四野 iOS —— 主导航。
//
// 五个标签：搜索（含首页与结果）、收藏、历史、账号、设置。
// 与桌面端一致把「搜索」做成一个连续流程（首页 → 结果），而不是两个标签：
// 手机屏幕上标签越多单个越难按，且用户搜完最常做的是「回首页再搜」。

import SwiftUI
import SiYeCore

struct MainTabs: View {
    @EnvironmentObject private var model: AppModel
    @Environment(\.theme) private var theme

    /// 当前标签。
    @State private var tab: Tab = .search
    /// 搜索页是否显示结果（false = 首页）。
    @State private var showsResults = false
    /// 上次搜索的关键词（首页「查看上次搜索」）。
    @State private var lastKeyword = ""
    /// 进入账号页时要自动打开的平台。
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
        .tint(theme.brand)
        .environment(\.openAccounts, OpenAccountsAction { platform in
            accountsFocus = platform
            tab = .accounts
        })
        .environment(\.openSearchTab, OpenSearchTabAction {
            tab = .search
        })
        .onReceive(NotificationCenter.default.publisher(for: .siyeSwitchToSearch)) { _ in
            tab = .search
            showsResults = false
        }
    }

    private var searchTab: some View {
        NavigationStack {
            Group {
                if showsResults && !model.searchSnapshot.keyword.isEmpty {
                    SearchResultsPage(onBackToHome: {
                        withAnimation(.easeInOut(duration: 0.22)) {
                            showsResults = false
                        }
                    }, onOpenReading: { item in
                        model.openReading(item)
                    })
                } else {
                    SearchHomePage(onSearch: { keyword in
                        lastKeyword = keyword
                        withAnimation(.easeInOut(duration: 0.22)) {
                            showsResults = true
                        }
                        model.search(keyword: keyword)
                    }, lastKeyword: lastKeyword, onReopenLast: {
                        guard !lastKeyword.isEmpty else { return }
                        withAnimation(.easeInOut(duration: 0.22)) {
                            showsResults = true
                        }
                    })
                }
            }
            .navigationDestination(item: $model.activeReading) { target in
                ReadingView(target: target)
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
