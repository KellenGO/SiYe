// 四野 iOS —— 应用级状态容器。
//
// 把 `SiYeCore` 的服务对象（搜索协调器、阅读服务、收藏库、热搜）组装起来，
// 并暴露给 SwiftUI。这里**不写业务规则**：规则都在 `SiYeCore` 里并有测试；
// 这一层只做「把回调变成 `@Published`」的转接，方便测试与替换。

import Foundation
import SwiftUI
import SiYeCore

@MainActor
final class AppModel: ObservableObject {
    let preferences: AppPreferences
    let library: LibraryStore
    let coordinator: SearchCoordinator
    let reading: ReadingService
    let trending: TrendingService
    let webBridge: OfficialPageBridge
    let transport: URLSessionTransport

    // MARK: 对外状态

    @Published private(set) var searchSnapshot: SearchSnapshot
    @Published private(set) var librarySnapshot: LibrarySnapshot
    @Published private(set) var trendingResults: [Platform: TrendingResult] = [:]
    @Published private(set) var trendingLoading = false
    @Published private(set) var sessionStatuses: [Platform: SessionStore.SessionStatus] = [:]
    @Published var toast: ToastMessage?
    /// 当前阅读的内容（从搜索结果 / 收藏 / 历史进入）。
    @Published var activeReading: ReadingTarget?

    /// 订阅令牌。显式保存（而不是丢弃返回值）是为了将来能在 `unobserve` 时
    /// 精准退订；当前观察闭包对 `self` 弱引用，随对象释放自然失效。
    private var searchObserver: UUID?
    private var libraryObserver: UUID?
    private var trendingLoadedOnce = false
    /// 已经提示过「自动取消勾选」的关键词 + 平台组合，避免同一次终态被重复观察时
    /// 反复弹 toast（协调器每次终态变化都会回调）。
    private var uncheckNotified = Set<String>()

    init(
        preferences: AppPreferences? = nil,
        library: LibraryStore? = nil,
        transport: URLSessionTransport = URLSessionTransport(),
        webBridge: OfficialPageBridge? = nil
    ) {
        // 不用 `= .shared` 作默认参数：`AppPreferences` 是 `@MainActor` 的，
        // 默认参数表达式在调用方上下文求值，容易踩隔离规则的坑。在这里取
        // 单例（本类同样 MainActor 隔离），语义一样。
        let preferences = preferences ?? AppPreferences.shared
        self.preferences = preferences
        self.transport = transport
        let bridge = webBridge ?? OfficialPageBridge()
        self.webBridge = bridge
        let store = library ?? AppModel.makeDefaultLibrary()
        self.library = store

        let cookies = SessionCookies.reader()
        self.coordinator = SearchCoordinator(
            transport: transport,
            cookies: cookies,
            webBridge: bridge,
            limitPerPlatform: preferences.limitPerPlatform
        )
        self.reading = ReadingService(
            transport: transport,
            cookies: cookies,
            webBridge: bridge
        )
        self.trending = TrendingService(transport: transport)

        self.searchSnapshot = coordinator.snapshot()
        self.librarySnapshot = store.snapshot()
        self.sessionStatuses = SessionStore.shared.allStatuses()

        self.searchObserver = coordinator.observe { [weak self] snapshot in
            Task { @MainActor [weak self] in
                self?.searchSnapshot = snapshot
                self?.handle(snapshot: snapshot)
            }
        }
        self.libraryObserver = store.observe { [weak self] snapshot in
            Task { @MainActor [weak self] in
                self?.librarySnapshot = snapshot
            }
        }
    }

    // 刻意不写 `deinit` 里反注册观察者：`deinit` 是 nonisolated 的，碰不到
    // actor 隔离的状态；而观察闭包对 `self` 都是弱引用，AppModel 释放后
    // 协调器与收藏库也随之释放，不会留下循环引用。

    // MARK: 初始化辅助

    static func makeDefaultLibrary() -> LibraryStore {
        let documents = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        let directory = documents.appendingPathComponent("SiYe", isDirectory: true)
        let file = directory.appendingPathComponent("library.json")
        return LibraryStore(storage: FileLibraryStorage(fileURL: file))
    }

    // MARK: 搜索

    func search(keyword: String) {
        let trimmed = keyword.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            toast = ToastMessage(text: "先输入要搜的关键词", kind: .info)
            return
        }
        guard !preferences.selectedPlatforms.isEmpty else {
            toast = ToastMessage(text: "先勾选至少一个平台", kind: .warning)
            return
        }
        try? library.recordSearch(keyword: trimmed, platforms: preferences.selectedPlatforms)
        coordinator.search(
            keyword: trimmed,
            platforms: preferences.selectedPlatforms,
            mode: .replace,
            limitPerPlatform: preferences.limitPerPlatform
        )
    }

    /// 换一批：往后翻页，新内容叠加在已有结果后面。
    ///
    /// B站/知乎支持页码；小红书/抖音的官方网页只有首屏，翻页对它们没有新内容
    /// （协调器会返回空页）。所以这里只对「还有下一页」的平台翻页；全都没有时
    /// 明确告诉用户，而不是发一轮注定空手而归的请求。
    func loadMore() {
        let snapshot = searchSnapshot
        guard !snapshot.keyword.isEmpty, !snapshot.isRunning else { return }
        let platforms = snapshot.platforms.filter { platform in
            let state = snapshot.states[platform]
            let succeeded = (state?.status ?? .empty) == .succeeded
            let webOnlyFirstPage = platform == .xhs || platform == .douyin
            return succeeded && !webOnlyFirstPage
        }
        guard !platforms.isEmpty else {
            let webOnly = snapshot.platforms.allSatisfy { $0 == .xhs || $0 == .douyin }
            toast = ToastMessage(
                text: webOnly
                    ? "小红书与抖音的官方网页只提供首屏结果，暂时无法继续翻页"
                    : "没有可以继续翻页的平台",
                kind: .info
            )
            return
        }
        coordinator.search(
            keyword: snapshot.keyword,
            platforms: platforms,
            mode: .append,
            limitPerPlatform: preferences.limitPerPlatform
        )
    }

    /// 刷新结果：整组重搜，替换当前视图。
    func refreshResults() {
        let snapshot = searchSnapshot
        guard !snapshot.keyword.isEmpty else { return }
        coordinator.search(
            keyword: snapshot.keyword,
            platforms: snapshot.platforms,
            mode: .replace,
            limitPerPlatform: preferences.limitPerPlatform
        )
    }

    /// 单平台重搜：只换该平台，其它平台不动。
    func refreshPlatform(_ platform: Platform) {
        coordinator.refreshPlatform(platform)
    }

    func setSortMode(_ mode: SearchSortMode) {
        preferences.sortMode = mode
        coordinator.setSortMode(mode)
    }

    func cancelSearch() {
        coordinator.cancel()
    }

    private func handle(snapshot: SearchSnapshot) {
        // 某个平台失败且属于「重试也不会好」的原因时，自动取消它的勾选，
        // 并提示一次（与桌面端一致：下次不白搜一遍）。
        guard !snapshot.isRunning, snapshot.isTerminal else { return }
        let toUncheck = snapshot.platformsToUncheck
        for platform in toUncheck {
            preferences.selectedPlatforms.removeAll { $0 == platform }
        }
        if !toUncheck.isEmpty {
            let signature = snapshot.keyword + "|" + toUncheck.map(\.rawValue).sorted().joined(separator: ",")
            guard !uncheckNotified.contains(signature) else { return }
            uncheckNotified.insert(signature)
            let names = toUncheck.map(\.displayName).joined(separator: "、")
            let reasons = toUncheck.compactMap { snapshot.states[$0]?.failure?.userMessage }.unique
            let detail = reasons.isEmpty ? "" : "：\(reasons.joined(separator: "；"))"
            toast = ToastMessage(
                text: "\(names) 本轮未搜到，已取消勾选\(detail)",
                kind: .warning
            )
        }
        // 知乎：把搜索响应里带的正文留给阅读（零额外请求）。当前知乎搜索走
        // `ZhihuAdapter.search`，正文只在详情接口返回，因此这里只做状态收尾。
    }

    // MARK: 收藏 / 稍后再看

    func toggleFavorite(_ item: SearchItem) {
        do {
            let isNowFavorite = library.isFavorite(item)
            if isNowFavorite {
                // 取消收藏需要确认（破坏性且会连备注一起删）—— 由调用方先弹确认。
                _ = try library.toggleFavorite(item)
                toast = ToastMessage(text: "已取消收藏", kind: .info)
            } else {
                _ = try library.addFavorite(item)
                toast = ToastMessage(text: "已加入收藏", kind: .success)
            }
        } catch let error as LibraryError {
            toast = ToastMessage(text: error.userMessage, kind: .error)
        } catch {
            toast = ToastMessage(text: "收藏数据保存失败", kind: .error)
        }
    }

    /// 直接加入收藏（不切换），用于多选批量与「收藏后编辑归属」。
    func addFavorite(_ item: SearchItem) {
        do {
            _ = try library.addFavorite(item)
        } catch let error as LibraryError {
            toast = ToastMessage(text: error.userMessage, kind: .error)
        } catch {
            toast = ToastMessage(text: "收藏数据保存失败", kind: .error)
        }
    }

    func toggleWatchLater(_ item: SearchItem) {
        do {
            let wasLater = library.isWatchLater(item)
            _ = try library.toggleWatchLater(item)
            toast = ToastMessage(text: wasLater ? "已从稍后再看移除" : "已加入稍后再看", kind: .success)
        } catch let error as LibraryError {
            toast = ToastMessage(text: error.userMessage, kind: .error)
        } catch {
            toast = ToastMessage(text: "保存失败", kind: .error)
        }
    }

    func removeFavorite(_ item: SearchItem) {
        do {
            try library.remove(item)
            toast = ToastMessage(text: "已从本机移除", kind: .info)
        } catch {
            toast = ToastMessage(text: "移除失败", kind: .error)
        }
    }

    func updateNote(_ item: SearchItem, note: String) {
        do {
            try library.updateNote(item, note: note)
            toast = ToastMessage(text: "备注已保存", kind: .success)
        } catch let error as LibraryError {
            toast = ToastMessage(text: error.userMessage, kind: .error)
        } catch {
            toast = ToastMessage(text: "备注保存失败", kind: .error)
        }
    }

    // MARK: 阅读

    func openReading(_ item: SearchItem, fromSnapshot: Bool = true) {
        activeReading = ReadingTarget(item: item)
        if fromSnapshot {
            try? library.recordVisit(item)
        }
    }

    /// 读取正文（由阅读页调用）。失败时抛 ``PlatformError``，由调用方决定保留
    /// 已有正文还是展示错误 —— 这里不吞异常，否则阅读页无法区分「空正文」与
    /// 「没读到」。
    func loadReading(_ item: SearchItem) async throws -> ReadingDetail {
        do {
            return try await reading.detail(for: item)
        } catch let error as PlatformError {
            throw error
        } catch {
            throw PlatformError(.network)
        }
    }

    // MARK: 热搜

    /// 进入 App 时取一次全部平台热词。
    func loadTrendingIfNeeded() async {
        guard !trendingLoadedOnce else { return }
        trendingLoadedOnce = true
        await loadTrending(refresh: false)
    }

    /// 手动刷新热词。
    func refreshTrending() async {
        await loadTrending(refresh: true)
    }

    private func loadTrending(refresh: Bool) async {
        trendingLoading = true
        let results = await trending.loadAll(refresh: refresh)
        trendingResults = results
        trendingLoading = false
    }

    // MARK: 账号

    /// 探测一个平台的登录态（进入账号页、或网页登录完成后调用）。
    func refreshSessionStatus(for platform: Platform) async {
        let result = await webBridge.probeSession(platform: platform)
        let status: SessionStore.SessionStatus
        switch result {
        case .authenticated: status = .signedIn
        case .anonymous: status = .signedOut
        case .unknown: status = .unknown
        }
        SessionStore.shared.setStatus(status, for: platform)
        sessionStatuses = SessionStore.shared.allStatuses()
        if status == .signedIn {
            // 账号变化后，之前缓存的正文可能来自旧会话，清掉。
            reading.clearCache()
        }
    }

    func refreshAllSessions() async {
        for platform in Platform.allCases {
            await refreshSessionStatus(for: platform)
        }
    }

    func signOutAll() async {
        await SessionStore.shared.clearWebData()
        reading.clearCache()
        sessionStatuses = [:]
        toast = ToastMessage(text: "已清除本机网页登录数据", kind: .info)
    }
}

/// 阅读目标。用小包装避免在 `@Published` 里直接放可选结构体带来的 SwiftUI 更新问题。
///
/// `Hashable` 是 `navigationDestination(item:)` 的要求；`SearchItem` 本身已是
/// `Hashable`，所以这里能自动合成。**不要**把 id 换成 `item.dedupKey`：同一篇
/// 内容重复打开时应当重建阅读页（重新取正文、重置字号滚动），而不是复用旧状态。
struct ReadingTarget: Identifiable, Hashable {
    let id: UUID
    let item: SearchItem

    init(item: SearchItem) {
        self.id = UUID()
        self.item = item
    }
}

/// 轻量 Toast。
struct ToastMessage: Identifiable, Equatable {
    enum Kind { case info, success, warning, error }
    let id = UUID()
    let text: String
    let kind: Kind
}

extension Array where Element: Hashable {
    var unique: [Element] {
        var seen = Set<Element>()
        return filter { seen.insert($0).inserted }
    }
}
