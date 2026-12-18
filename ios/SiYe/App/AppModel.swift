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
    let photos: PhotoStore
    let trending: TrendingService
    private let transport: any HTTPTransport
    private let cookies: @Sendable (Platform) async -> String
    private let webBridge: any WebReadingBridge

    // MARK: 对外状态

    @Published private(set) var searchSnapshot: SearchSnapshot
    @Published private(set) var librarySnapshot: LibrarySnapshot
    @Published private(set) var trendingResults: [Platform: TrendingResult] = [:]
    @Published private(set) var trendingLoading = false
    @Published private(set) var sessionStatuses: [Platform: SessionStore.SessionStatus] = [:]
    @Published private(set) var isClearingSessions = false
    @Published private(set) var sessionChecks: [Platform: UUID] = [:]
    #if DEBUG || SIYE_FEEDBACK
    var feedbackPage = "使用须知"
    var feedbackReader: (id: UUID, page: String)?
    #endif
    @Published var toast: ToastMessage?
    /// 当前阅读的内容（从搜索结果 / 收藏 / 历史进入）。
    @Published var activeReading: ReadingTarget?
    private var ephemeralSearch = false

    /// 订阅令牌。显式保存（而不是丢弃返回值）是为了将来能在 `unobserve` 时
    /// 精准退订；当前观察闭包对 `self` 弱引用，随对象释放自然失效。
    private var searchObserver: UUID?
    private var libraryObserver: UUID?
    private var trendingLoadedOnce = false

    init(
        preferences: AppPreferences? = nil,
        library: LibraryStore? = nil,
        transport: any HTTPTransport = URLSessionTransport(),
        webBridge: (any WebReadingBridge)? = nil,
        cookies: @escaping @Sendable (Platform) async -> String = SessionCookies.reader()
    ) {
        // 不用 `= .shared` 作默认参数：`AppPreferences` 是 `@MainActor` 的，
        // 默认参数表达式在调用方上下文求值，容易踩隔离规则的坑。在这里取
        // 单例（本类同样 MainActor 隔离），语义一样。
        let preferences = preferences ?? AppPreferences.shared
        self.preferences = preferences
        self.transport = transport
        self.cookies = cookies
        let bridge = webBridge ?? OfficialPageBridge()
        self.webBridge = bridge
        let store = library ?? AppModel.makeDefaultLibrary()
        self.library = store
        self.photos = PhotoStore(transport: transport)

        let reader = ReadingService(transport: transport, cookies: cookies, webBridge: bridge)
        self.reading = reader
        self.coordinator = SearchCoordinator(
            transport: transport,
            cookies: cookies,
            webBridge: bridge,
            reading: reader,
            limitPerPlatform: preferences.limitPerPlatform,
            sortMode: preferences.sortMode
        )
        self.trending = TrendingService(transport: transport)

        self.searchSnapshot = coordinator.snapshot()
        self.librarySnapshot = store.snapshot()
        self.sessionStatuses = SessionStore.shared.allStatuses()

        self.searchObserver = coordinator.observe { [weak self] snapshot in
            Task { @MainActor [weak self] in
                guard let self, snapshot.revision > self.searchSnapshot.revision else { return }
                self.searchSnapshot = snapshot
            }
        }
        self.libraryObserver = store.observe { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.librarySnapshot = self.library.snapshot()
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

    @discardableResult
    func search(keyword: String) -> Bool {
        guard preferences.licenseAccepted, !isClearingSessions else { return false }
        let trimmed = keyword.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            toast = ToastMessage(text: "请输入关键词", kind: .info)
            return false
        }
        guard !preferences.selectedPlatforms.isEmpty else {
            toast = ToastMessage(text: "请先选择搜索平台", kind: .warning)
            return false
        }
        ephemeralSearch = !preferences.rememberSearches
        if !ephemeralSearch {
            changeLibrary { try library.recordSearch(keyword: trimmed, platforms: preferences.selectedPlatforms) }
        }
        coordinator.search(
            keyword: trimmed,
            platforms: preferences.selectedPlatforms,
            mode: .replace,
            limitPerPlatform: preferences.limitPerPlatform
        )
        searchSnapshot = coordinator.snapshot()
        return true
    }

    /// 只有实际持久化成功才更新界面、关闭编辑器或显示成功提示。
    @discardableResult
    func changeLibrary(_ message: String? = nil, _ change: () throws -> Void) -> Bool {
        do {
            try change()
            librarySnapshot = library.snapshot()
            if let message { toast = ToastMessage(text: message, kind: .success) }
            return true
        } catch {
            toast = ToastMessage(text: (error as? LibraryError)?.userMessage ?? "本机资料保存失败", kind: .error)
            return false
        }
    }

    /// 关闭记录后只保留当前正在浏览的结果，离开时不在首页留下可重开的查询。
    func leaveResults() {
        guard ephemeralSearch || !preferences.rememberSearches else { return }
        discardSearch()
    }

    func discardSearch() {
        ephemeralSearch = false
        coordinator.reset()
        searchSnapshot = coordinator.snapshot()
        reading.clearCache()
    }

    func loadMore() {
        let snapshot = searchSnapshot
        let platforms = snapshot.platformsForNextPage
        guard !snapshot.isRunning, !platforms.isEmpty else { return }
        coordinator.search(keyword: snapshot.keyword, platforms: platforms, mode: .append)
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

    // MARK: 收藏 / 稍后再看

    @discardableResult
    func toggleFavorite(_ item: SearchItem) -> Bool {
        if library.isFavorite(item) { return removeFavorite(item) }
        return changeLibrary("已加入收藏") { _ = try library.addFavorite(item) }
    }

    @discardableResult
    func toggleWatchLater(_ item: SearchItem, showMessage: Bool = true) -> Bool {
        let message = library.isWatchLater(item) ? "已从稍后再看移除" : "已加入稍后再看"
        return changeLibrary(showMessage ? message : nil) { _ = try library.toggleWatchLater(item) }
    }

    @discardableResult
    func removeFavorite(_ item: SearchItem) -> Bool {
        changeLibrary("已取消收藏") { try library.removeFavorite(item) }
    }

    func removalMessage(for item: SearchItem) -> String {
        library.isWatchLater(item)
            ? "将移出收藏夹，稍后再看和备注会保留。"
            : "这条内容的备注和收藏夹归属也会移除。"
    }

    func recordVisit(_ item: SearchItem) {
        guard preferences.rememberVisits else { return }
        changeLibrary { try library.recordVisit(item) }
    }

    // MARK: 阅读

    func openReading(_ item: SearchItem) {
        activeReading = ReadingTarget(item: item)
    }

    /// 读取正文（由阅读页调用）。失败时抛 ``PlatformError``，由调用方决定保留
    /// 已有正文还是展示错误 —— 这里不吞异常，否则阅读页无法区分「空正文」与
    /// 「没读到」。
    func loadReading(_ item: SearchItem) async throws -> ReadingDetail {
        do {
            let detail = try await reading.detail(for: item)
            #if DEBUG || SIYE_FEEDBACK
            FeedbackLog.record("reading \(item.platform.rawValue) loaded")
            #endif
            return detail
        } catch let error as PlatformError {
            #if DEBUG || SIYE_FEEDBACK
            FeedbackLog.record("reading \(item.platform.rawValue) \(error.kind.rawValue)")
            #endif
            throw error
        } catch {
            throw PlatformError(.network)
        }
    }

    // MARK: 热搜

    /// 进入 App 时取一次全部平台热词。
    func loadTrendingIfNeeded() async {
        guard preferences.licenseAccepted, !trendingLoadedOnce else { return }
        trendingLoadedOnce = true
        await loadTrending(refresh: false)
    }

    /// 手动刷新热词。
    func refreshTrending() async {
        await loadTrending(refresh: true)
    }

    private func loadTrending(refresh: Bool) async {
        guard preferences.licenseAccepted, !trendingLoading else { return }
        trendingLoading = true
        defer { trendingLoading = false }
        _ = await trending.loadAll(refresh: refresh) { [weak self] result in
            await self?.updateTrending(result)
        }
        if Task.isCancelled { trendingLoadedOnce = false }
    }

    private func updateTrending(_ result: TrendingResult) {
        guard !Task.isCancelled else { return }
        trendingResults[result.platform] = result
    }

    // MARK: 账号

    /// 启动或进入账号页时从本地 Cookie 与上次确认指纹恢复状态，不发网络请求。
    func syncStoredSessions() async {
        guard preferences.licenseAccepted, !isClearingSessions else { return }
        #if DEBUG
        guard !(webBridge is UITestFixtures) else { return }
        #endif
        let statuses = await SessionStore.shared.scanAll()
        guard !Task.isCancelled, !isClearingSessions else { return }
        sessionStatuses = statuses
    }

    /// 用原生 HTTP 接口直接核验 B站 / 知乎登录态（无需隐藏网页）。
    func verifyNativeSession(for platform: Platform) async -> SessionProbeResult {
        switch platform {
        case .bilibili:
            let adapter = BilibiliAdapter(transport: transport, session: CookieSession(cookies: cookies))
            do {
                let ok = try await adapter.verifySession()
                return ok ? .authenticated(name: nil) : .anonymous
            } catch {
                return .unknown
            }
        case .zhihu:
            let reader = cookies
            let adapter = ZhihuAdapter(transport: transport, cookies: { await reader(.zhihu) })
            do {
                let ok = try await adapter.verifySession()
                return ok ? .authenticated(name: nil) : .anonymous
            } catch let error as PlatformError where error.kind == .loginRequired {
                return .anonymous
            } catch {
                return .unknown
            }
        case .xhs, .douyin:
            return .unknown
        }
    }

    /// 登录页内实时确认成功后的收尾：清理读缓存、同步状态并重试受阻搜索。
    func completeInSheetLogin(for platform: Platform) {
        reading.clearCache()
        sessionStatuses = SessionStore.shared.allStatuses()
        if let failure = searchSnapshot.states[platform]?.failure,
           failure.kind == .loginRequired || failure.kind == .challenge {
            coordinator.refreshPlatform(platform)
        }
    }

    /// 探测一个平台的登录态（进入账号页手动刷新、或关闭登录页后兜底检查）。
    func refreshSessionStatus(for platform: Platform, afterLogin: Bool = false) async {
        guard preferences.licenseAccepted, !isClearingSessions else { return }
        if afterLogin {
            reading.clearCache()
        } else if sessionChecks[platform] != nil {
            return
        }

        let scan = await SessionStore.shared.scan(platform: platform)
        guard scan.status != .unknown, !Task.isCancelled, !isClearingSessions else { return }
        guard scan.hasCredentials else {
            sessionStatuses[platform] = .signedOut
            return
        }
        sessionStatuses[platform] = scan.status

        if afterLogin && scan.status == .signedIn && (platform == .xhs || platform == .douyin) {
            if let failure = searchSnapshot.states[platform]?.failure,
               failure.kind == .loginRequired || failure.kind == .challenge {
                coordinator.refreshPlatform(platform)
            }
            return
        }

        let request = UUID()
        sessionChecks[platform] = request
        let result: SessionProbeResult
        switch platform {
        case .bilibili, .zhihu:
            result = await verifyNativeSession(for: platform)
        case .xhs, .douyin:
            result = await webBridge.probeSession(platform: platform)
        }
        guard sessionChecks[platform] == request else { return }
        sessionChecks[platform] = nil
        guard !Task.isCancelled, !isClearingSessions else { return }

        let status: SessionStore.SessionStatus
        switch result {
        case .authenticated:
            SessionStore.shared.markVerified(for: platform, fingerprint: scan.fingerprint)
            status = .signedIn
        case .anonymous:
            SessionStore.shared.markSignedOut(for: platform)
            status = .signedOut
        case .unknown:
            // 已有本机凭据但后台探测暂未确认时保留 `.captured`，绝不退回未登录。
            status = scan.status
            SessionStore.shared.setStatus(status, for: platform)
        }
        sessionStatuses[platform] = status
        if afterLogin, (status == .signedIn || status == .captured),
           let failure = searchSnapshot.states[platform]?.failure,
           failure.kind == .loginRequired || failure.kind == .challenge {
            coordinator.refreshPlatform(platform)
        }
    }

    func signOutAll() async {
        guard !isClearingSessions else { return }
        isClearingSessions = true
        sessionChecks.removeAll()
        sessionStatuses.removeAll()
        discardSearch()
        activeReading = nil
        (webBridge as? OfficialPageBridge)?.cancelAll()
        photos.clear()
        defer { isClearingSessions = false }
        await SessionStore.shared.clearWebData()
        let library = self.library
        do {
            try await Task.detached(priority: .userInitiated) { try library.clearAccessParameters() }.value
            librarySnapshot = library.snapshot()
            toast = ToastMessage(text: "已清除本机网页登录数据", kind: .info)
        } catch {
            toast = ToastMessage(text: "网页登录数据已清除。本机资料未能更新，请稍后重试清理链接参数。", kind: .warning)
        }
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
