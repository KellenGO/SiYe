// 四野 iOS 核心库 —— 聚合搜索编排。
//
// 一次搜索 = 四个平台各自独立跑，谁先回来谁先显示。这套「流式」语义是四野的
// 核心体验，所以时序上要严格：
// - 任一平台成功就先交出结果（不等其他平台、不等全部完成）；
// - 单平台失败只影响它自己，其余照常；
// - 用户取消/发起新搜索要真的取消旧任务（不能只是忽略它的回调，
//   否则旧平台的浏览器还在跑，占着账号与内存）；
// - 「换一批」是往后叠加，「刷新」是整组替换，两者不能混。
//
// 排序与去重在全部平台终态后再做一次最终整理，避免边搜边抖动。

import Foundation

/// 单个平台的状态。
public struct PlatformSearchState: Sendable, Equatable, Identifiable {
    public let platform: Platform
    public var status: PlatformStatus
    public var resultCount: Int
    public var failure: PlatformError?
    /// 本轮该平台最先返回的一批结果（用于渐进展示）。
    public var items: [SearchItem]

    public var id: String { platform.rawValue }

    public init(platform: Platform, status: PlatformStatus = .pending, resultCount: Int = 0, failure: PlatformError? = nil, items: [SearchItem] = []) {
        self.platform = platform
        self.status = status
        self.resultCount = resultCount
        self.failure = failure
        self.items = items
    }

    /// 失败是否需要下一轮自动取消勾选。
    public var shouldUncheck: Bool {
        guard status == .failed, let failure else { return false }
        return failure.kind.shouldUncheckPlatform
    }
}

/// 整轮搜索的状态快照。
public struct SearchSnapshot: Sendable, Equatable {
    public var keyword: String
    public var platforms: [Platform]
    public var states: [Platform: PlatformSearchState]
    public var results: [SearchItem]
    public var groups: [ResultGroup]
    public var sortMode: SearchSortMode
    public var isRunning: Bool
    public var startedAt: Date

    public var isTerminal: Bool {
        platforms.allSatisfy { (states[$0]?.status ?? .pending).isTerminal }
    }

    public var failedPlatforms: [Platform] {
        platforms.filter { states[$0]?.status == .failed }
    }

    /// 本轮自动取消勾选的平台。
    public var platformsToUncheck: [Platform] {
        platforms.filter { states[$0]?.shouldUncheck == true }
    }

    public var succeededCount: Int {
        platforms.filter { states[$0]?.status == .succeeded }.count
    }
}

/// 搜索进度回调。`@Sendable` 是为了能在后台任务里安全地调用。
public typealias SearchObserver = @Sendable (SearchSnapshot) -> Void

public final class SearchCoordinator: @unchecked Sendable {
    private let transport: any HTTPTransport
    private let cookies: @Sendable (_ platform: Platform) async -> String
    private let webBridge: (any WebReadingBridge)?
    private let clock: @Sendable () -> Date
    private let fallbackLimit: Int
    private let state: Locked<RunState>
    private var currentTask: Task<Void, Never>?

    private struct RunState {
        var snapshot: SearchSnapshot
        var observers: [UUID: SearchObserver] = [:]
        var generation: Int = 0
        /// 每个平台下一次「换一批」要取的页码（从 1 开始）。
        /// 新搜索 / 刷新清零；`.append` 时递增。
        var nextPage: [Platform: Int] = [:]
        /// 每个平台是否还有下一页（来自平台响应的 hasMore）。
        var hasMore: [Platform: Bool] = [:]
    }

    public init(
        transport: any HTTPTransport,
        cookies: @escaping @Sendable (_ platform: Platform) async -> String,
        webBridge: (any WebReadingBridge)? = nil,
        limitPerPlatform: Int = Platform.defaultLimitPerPlatform,
        clock: @escaping @Sendable () -> Date = { Date() }
    ) {
        self.transport = transport
        self.cookies = cookies
        self.webBridge = webBridge
        self.clock = clock
        self.fallbackLimit = max(Platform.minLimitPerPlatform, min(limitPerPlatform, Platform.maxLimitPerPlatform))
        self.state = Locked(RunState(snapshot: SearchSnapshot(
            keyword: "",
            platforms: [],
            states: [:],
            results: [],
            groups: [],
            sortMode: .comprehensive,
            isRunning: false,
            startedAt: clock()
        )))
    }

    // MARK: 观察

    public func snapshot() -> SearchSnapshot { state.get().snapshot }

    @discardableResult
    public func observe(_ observer: @escaping SearchObserver) -> UUID {
        let token = UUID()
        var current = SearchSnapshot(keyword: "", platforms: [], states: [:], results: [], groups: [],
                                     sortMode: .comprehensive, isRunning: false, startedAt: clock())
        state.update {
            $0.observers[token] = observer
            current = $0.snapshot
        }
        observer(current)
        return token
    }

    public func unobserve(_ token: UUID) {
        state.update { $0.observers.removeValue(forKey: token) }
    }

    // MARK: 搜索

    /// 发起新一轮搜索。会取消上一轮尚未完成的任务。
    ///
    /// - Parameters:
    ///   - keyword: 关键词。
    ///   - platforms: 本轮勾选的平台（顺序即展示顺序）。
    ///   - mode: `.replace`（新搜索 / 刷新）或 `.append`（换一批）。
    ///   - bypassCache: 是否跳过短时缓存（下一批与刷新都跳过）。
    public func search(
        keyword: String,
        platforms: [Platform],
        mode: SearchMode = .replace,
        limitPerPlatform: Int? = nil
    ) {
        let trimmed = keyword.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, !platforms.isEmpty else { return }
        let previous = currentTask
        previous?.cancel()

        let limit = max(Platform.minLimitPerPlatform,
                        min(limitPerPlatform ?? fallbackLimit, Platform.maxLimitPerPlatform))
        let generation: Int = state.update {
            $0.generation += 1
            let isAppend = mode == .append
            let mergedPlatforms: [Platform]
            if isAppend {
                // 追加时保留全部已有平台，保持平台顺序稳定。
                let previousPlatforms = $0.snapshot.platforms
                mergedPlatforms = Platform.allCases.filter { previousPlatforms.contains($0) || platforms.contains($0) }
            } else {
                mergedPlatforms = platforms
            }
            var states: [Platform: PlatformSearchState] = [:]
            for platform in mergedPlatforms {
                if isAppend, let existing = $0.snapshot.states[platform] {
                    // 追加时已有平台保持原结果数，只把本轮要翻页的平台标成「搜索中」。
                    states[platform] = platforms.contains(platform)
                        ? PlatformSearchState(platform: platform, status: .running, resultCount: existing.resultCount, items: existing.items)
                        : existing
                } else {
                    states[platform] = PlatformSearchState(platform: platform, status: .running)
                }
            }
            if !isAppend {
                // 新搜索 / 刷新已取第 1 页；下一次「换一批」该取第 2 页。
                $0.nextPage = Dictionary(uniqueKeysWithValues: platforms.map { ($0, 2) })
                $0.hasMore = [:]
            }
            let snapshot = SearchSnapshot(
                keyword: trimmed,
                platforms: mergedPlatforms,
                states: states,
                results: isAppend ? $0.snapshot.results : [],
                groups: isAppend ? $0.snapshot.groups : [],
                sortMode: $0.snapshot.sortMode,
                isRunning: true,
                startedAt: clock()
            )
            $0.snapshot = snapshot
            return $0.generation
        }
        publish()

        let pages: [Platform: Int] = state.update { runState in
            var pages: [Platform: Int] = [:]
            for platform in platforms {
                if mode == .append {
                    // 追加：用上次记录的下一个页码，并把它推进一位。
                    let page = runState.nextPage[platform] ?? 2
                    pages[platform] = page
                    runState.nextPage[platform] = page + 1
                } else {
                    pages[platform] = 1
                }
            }
            return pages
        }
        let task = Task.detached(priority: .userInitiated) { [weak self] in
            guard let self else { return }
            await self.run(keyword: trimmed, platforms: platforms, pages: pages, generation: generation, limit: limit)
        }
        currentTask = task
    }

    /// 取消当前搜索。
    public func cancel() {
        currentTask?.cancel()
        state.update {
            $0.snapshot.isRunning = false
            for platform in $0.snapshot.platforms where ($0.snapshot.states[platform]?.status ?? .pending) == .running {
                $0.snapshot.states[platform] = PlatformSearchState(
                    platform: platform,
                    status: .failed,
                    failure: PlatformError(.cancelled)
                )
            }
        }
        publish()
    }

    /// 换排序方式。只重排已返回的结果，不重新请求平台。
    public func setSortMode(_ mode: SearchSortMode) {
        state.update {
            $0.snapshot.sortMode = mode
            $0.snapshot.groups = Ranking.sortModeApply(
                $0.snapshot.groups,
                mode: mode,
                keyword: $0.snapshot.keyword,
                now: clock()
            )
            $0.snapshot.results = $0.snapshot.groups.map(\.representative)
        }
        publish()
    }

    // MARK: 执行

    private func run(keyword: String, platforms: [Platform], pages: [Platform: Int], generation: Int, limit: Int) async {
        await withTaskGroup(of: PlatformOutcome.self) { group in
            for platform in platforms {
                let pageNumber = pages[platform] ?? 1
                group.addTask { [weak self] in
                    guard let self else {
                        return PlatformOutcome(platform: platform, page: nil, error: PlatformError(.cancelled), bodies: [:])
                    }
                    if Task.isCancelled {
                        return PlatformOutcome(platform: platform, page: nil, error: PlatformError(.cancelled), bodies: [:])
                    }
                    return await self.run(platform: platform, keyword: keyword, page: pageNumber, limit: limit)
                }
            }
            for await outcome in group {
                guard !Task.isCancelled else { break }
                let accepted = self.apply(outcome, generation: generation)
                if !accepted { break }
                self.publish()
                if self.snapshot().isTerminal { break }
            }
        }
        guard !Task.isCancelled else { return }
        self.finalize(generation: generation)
    }

    private struct PlatformOutcome: Sendable {
        let platform: Platform
        let page: SearchPage?
        let error: PlatformError?
        /// 知乎搜索响应里的正文 HTML（阅读时零额外请求复用）。
        let bodies: [String: String]
    }

    private func run(platform: Platform, keyword: String, page: Int, limit: Int) async -> PlatformOutcome {
        do {
            switch platform {
            case .bilibili:
                let adapter = BilibiliAdapter(transport: transport, session: CookieSession(cookies: self.cookies))
                let result = try await adapter.search(BilibiliSearchQuery(keyword: keyword, page: page, pageSize: limit))
                return PlatformOutcome(platform: platform, page: result, error: nil, bodies: [:])
            case .zhihu:
                let cookieReader = self.cookies
                let adapter = ZhihuAdapter(transport: transport, cookies: { await cookieReader(.zhihu) }, clock: clock)
                let result = try await adapter.search(ZhihuSearchQuery(keyword: keyword, page: page, pageSize: min(limit, 20)))
                return PlatformOutcome(platform: platform, page: result, error: nil, bodies: [:])
            case .xhs, .douyin:
                guard let webBridge else {
                    return PlatformOutcome(
                        platform: platform,
                        page: nil,
                        error: PlatformError(.unsupported, "\(platform.displayName) 搜索需要官方页面，当前不可用"),
                        bodies: [:]
                    )
                }
                // 小红书与抖音的官方网页只暴露首屏；第二页起没有稳定的翻页游标，
                // 所以「换一批」对它们没有新内容 —— 由上层用 hasMore=false 提示。
                if page > 1 {
                    return PlatformOutcome(
                        platform: platform,
                        page: SearchPage(items: [], hasMore: false, page: page),
                        error: nil,
                        bodies: [:]
                    )
                }
                let result = try await webBridge.search(platform: platform, keyword: keyword, page: page)
                return PlatformOutcome(platform: platform, page: result, error: nil, bodies: [:])
            }
        } catch let error as PlatformError {
            return PlatformOutcome(platform: platform, page: nil, error: error, bodies: [:])
        } catch {
            return PlatformOutcome(platform: platform, page: nil, error: TransportFailure.platformError(error), bodies: [:])
        }
    }

    @discardableResult
    private func apply(_ outcome: PlatformOutcome, generation: Int) -> Bool {
        let isCurrent = state.update { $0.generation == generation }
        guard isCurrent else { return false }
        state.update { current in
            guard let page = outcome.page else {
                var failure = outcome.error ?? PlatformError(.network)
                if Task.isCancelled { failure = PlatformError(.cancelled) }
                current.snapshot.states[outcome.platform] = PlatformSearchState(
                    platform: outcome.platform,
                    status: failure.kind == .cancelled ? .failed : .failed,
                    resultCount: 0,
                    failure: failure,
                    items: []
                )
                return
            }
            current.hasMore[outcome.platform] = page.hasMore
            // 空页有两种：首次搜索真没结果（empty），或换一批翻到末尾（保留已有结果数）。
            let hadResults = current.snapshot.states[outcome.platform]?.resultCount ?? 0 > 0
            current.snapshot.states[outcome.platform] = PlatformSearchState(
                platform: outcome.platform,
                status: page.items.isEmpty && !hadResults ? .empty : .succeeded,
                resultCount: hadResults ? (current.snapshot.states[outcome.platform]?.resultCount ?? 0) + page.items.count : page.items.count,
                failure: nil,
                items: page.items
            )
            if !page.items.isEmpty {
                let existing = Set(current.snapshot.results.map(\.dedupKey))
                let fresh = page.items.filter { !existing.contains($0.dedupKey) }
                current.snapshot.results.append(contentsOf: fresh)
                // 渐进展示：每次有新平台回来就重排一次，第一屏就有交错的四平台结果。
                current.snapshot.groups = SearchComposer.compose(
                    current.snapshot.results,
                    keyword: current.snapshot.keyword,
                    mode: current.snapshot.sortMode,
                    now: clock()
                )
            }
            if current.snapshot.isTerminal {
                current.snapshot.isRunning = false
            }
        }
        return true
    }

    private func finalize(generation: Int) {
        let isCurrent = state.update { $0.generation == generation }
        guard isCurrent else { return }
        state.update { current in
            current.snapshot.isRunning = false
            current.snapshot.groups = SearchComposer.compose(
                current.snapshot.results,
                keyword: current.snapshot.keyword,
                mode: current.snapshot.sortMode,
                now: clock()
            )
        }
        publish()
    }

    private func publish() {
        let snapshot = state.get().snapshot
        let observers = state.get().observers
        for observer in observers.values {
            observer(snapshot)
        }
    }

    // MARK: 单平台重搜

    /// 只重搜一个平台，替换它在当前结果里的内容，其它平台完全不动。
    public func refreshPlatform(_ platform: Platform) {
        let current = snapshot()
        guard !current.keyword.isEmpty else { return }
        let keyword = current.keyword
        let generation: Int = state.update {
            $0.generation += 1
            $0.snapshot.states[platform] = PlatformSearchState(platform: platform, status: .running)
            $0.snapshot.isRunning = true
            $0.nextPage[platform] = 2
            return $0.generation
        }
        publish()
        currentTask?.cancel()
        let task = Task.detached(priority: .userInitiated) { [weak self] in
            guard let self else { return }
            let outcome = await self.run(platform: platform, keyword: keyword, page: 1, limit: self.fallbackLimit)
            guard !Task.isCancelled else { return }
            let accepted = self.state.update { $0.generation == generation }
            guard accepted else { return }
            self.state.update { current in
                // 先移除该平台旧结果，再并入新结果。
                current.snapshot.results.removeAll { $0.platform == platform }
                if let page = outcome.page {
                    current.hasMore[platform] = page.hasMore
                    current.snapshot.states[platform] = PlatformSearchState(
                        platform: platform,
                        status: page.items.isEmpty ? .empty : .succeeded,
                        resultCount: page.items.count,
                        items: page.items
                    )
                    current.snapshot.results.append(contentsOf: page.items)
                } else {
                    let failure = outcome.error ?? PlatformError(.network)
                    current.snapshot.states[platform] = PlatformSearchState(
                        platform: platform,
                        status: .failed,
                        failure: failure
                    )
                }
                current.snapshot.isRunning = false
                current.snapshot.groups = SearchComposer.compose(
                    current.snapshot.results,
                    keyword: current.snapshot.keyword,
                    mode: current.snapshot.sortMode,
                    now: self.clock()
                )
            }
            self.publish()
        }
        currentTask = task
    }
}

/// 搜索模式：替换还是追加。
public enum SearchMode: Sendable, Equatable {
    /// 新搜索 / 刷新：替换当前结果。
    case replace
    /// 换一批：往后叠加新内容，跳过已有的。
    case append
}

/// 把一批原始结果整理成展示用的分组。
public enum SearchComposer {
    public static func compose(
        _ results: [SearchItem],
        keyword: String,
        mode: SearchSortMode,
        now: Date,
        platformOrder: [Platform] = Platform.allCases
    ) -> [ResultGroup] {
        guard !results.isEmpty else { return [] }
        // 先按平台内顺序交错（平台的「第 1 条」轮流排），再去重，再排序。
        var byPlatform: [Platform: [SearchItem]] = [:]
        for item in results {
            byPlatform[item.platform, default: []].append(item)
        }
        let interleaved = Merging.interleave(byPlatform, platformOrder: platformOrder)
        let groups = Deduplication.group(interleaved, platformOrder: platformOrder)
        return Ranking.sortGroups(groups, mode: mode, keyword: keyword, now: now, platformOrder: platformOrder)
    }
}

extension Ranking {
    static func sortGroups(
        _ groups: [ResultGroup],
        mode: SearchSortMode,
        keyword: String,
        now: Date,
        platformOrder: [Platform] = Platform.allCases
    ) -> [ResultGroup] {
        guard groups.count > 1 else { return groups }
        let sorted = sort(groups.map(\.representative), mode: mode, keyword: keyword, now: now, platformOrder: platformOrder)
        var byKey = Dictionary(uniqueKeysWithValues: groups.map { ($0.representative.dedupKey, $0) })
        var out: [ResultGroup] = []
        out.reserveCapacity(sorted.count)
        for item in sorted {
            if let group = byKey.removeValue(forKey: item.dedupKey) {
                out.append(group)
            } else {
                out.append(ResultGroup(representative: item, sources: [item]))
            }
        }
        return out
    }

    static func sortModeApply(
        _ groups: [ResultGroup],
        mode: SearchSortMode,
        keyword: String,
        now: Date
    ) -> [ResultGroup] {
        sortGroups(groups, mode: mode, keyword: keyword, now: now)
    }
}

/// 把 App 层的 cookie 读取包装成 B站适配器需要的接口。
public struct CookieSession: BilibiliSessionProviding {
    private let cookies: @Sendable (_ platform: Platform) async -> String

    public init(cookies: @escaping @Sendable (_ platform: Platform) async -> String) {
        self.cookies = cookies
    }

    public func cookieHeader(for platform: Platform) async -> String {
        await cookies(platform)
    }
}
