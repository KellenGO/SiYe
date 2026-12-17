// 每个平台独立执行。刷新或重试只替换该平台，新关键词和用户取消会终止全部在途请求。
import Foundation

public struct PlatformSearchState: Sendable, Equatable, Identifiable {
    public let platform: Platform
    public var status: PlatformStatus
    public var failure: PlatformError?
    /// 本轮已收到的全部页，按平台顺序去重。
    public var items: [SearchItem]
    public var resultCount: Int { items.count }
    public var id: String { platform.rawValue }
    public fileprivate(set) var page = 0
    public fileprivate(set) var hasMore = false
    fileprivate var requestedPage = 1

    public init(platform: Platform, status: PlatformStatus = .pending, failure: PlatformError? = nil, items: [SearchItem] = []) {
        self.platform = platform
        self.status = status
        self.failure = failure
        self.items = items
    }

    public var shouldUncheck: Bool {
        status == .failed && failure?.kind.shouldUncheckPlatform == true
    }

    public var canLoadMore: Bool {
        (status == .succeeded || status == .empty) && hasMore
    }
}

public struct SearchSnapshot: Sendable, Equatable {
    public var keyword: String
    public var platforms: [Platform]
    public var states: [Platform: PlatformSearchState]
    /// 所有来源，切换排序时也不能只留下代表条目。
    public var results: [SearchItem]
    public var groups: [ResultGroup]
    public var sortMode: SearchSortMode
    public var isRunning: Bool
    public var startedAt: Date
    public fileprivate(set) var revision: UInt64 = 0

    public var isTerminal: Bool {
        platforms.allSatisfy { states[$0]?.status.isTerminal == true }
    }

    public var failedPlatforms: [Platform] {
        platforms.filter { states[$0]?.status == .failed }
    }

    public var platformsToUncheck: [Platform] {
        platforms.filter { states[$0]?.shouldUncheck == true }
    }

    public var platformsForNextPage: [Platform] {
        platforms.filter { states[$0]?.canLoadMore == true }
    }

    public var succeededCount: Int {
        platforms.filter { states[$0]?.status == .succeeded }.count
    }
}

public typealias SearchObserver = @Sendable (SearchSnapshot) -> Void

public final class SearchCoordinator: Sendable {
    private let transport: any HTTPTransport
    private let cookies: @Sendable (_ platform: Platform) async -> String
    private let webBridge: (any WebReadingBridge)?
    private let reading: ReadingService?
    private let douyinAdapter: DouyinAdapter
    private let clock: @Sendable () -> Date
    private let fallbackLimit: Int
    private let state: Locked<RunState>

    private struct Pending {
        let id: UUID
        let task: Task<Void, Never>
    }

    private struct RunState {
        var snapshot: SearchSnapshot
        var observers: [UUID: SearchObserver] = [:]
        var pending: [Platform: Pending] = [:]
        var pageSize: Int
    }

    public init(
        transport: any HTTPTransport,
        cookies: @escaping @Sendable (_ platform: Platform) async -> String,
        webBridge: (any WebReadingBridge)? = nil,
        reading: ReadingService? = nil,
        limitPerPlatform: Int = Platform.defaultLimitPerPlatform,
        sortMode: SearchSortMode = .comprehensive,
        clock: @escaping @Sendable () -> Date = { Date() }
    ) {
        self.transport = transport
        self.cookies = cookies
        self.webBridge = webBridge
        self.reading = reading
        self.douyinAdapter = DouyinAdapter(transport: transport, cookies: { await cookies(.douyin) }, clock: clock)
        self.clock = clock
        let size = Self.clamp(limitPerPlatform)
        self.fallbackLimit = size
        let snapshot = SearchSnapshot(keyword: "", platforms: [], states: [:], results: [], groups: [],
                                      sortMode: sortMode, isRunning: false, startedAt: clock())
        self.state = Locked(RunState(snapshot: snapshot, pageSize: size))
    }

    private static func clamp(_ count: Int) -> Int {
        max(Platform.minLimitPerPlatform, min(count, Platform.maxLimitPerPlatform))
    }

    public func snapshot() -> SearchSnapshot { state.get().snapshot }

    @discardableResult
    public func observe(_ observer: @escaping SearchObserver) -> UUID {
        let token = UUID()
        let current = state.update { run in
            run.observers[token] = observer
            return run.snapshot
        }
        observer(current)
        return token
    }

    public func unobserve(_ token: UUID) {
        state.update { $0.observers.removeValue(forKey: token) }
    }

    private func publish() {
        let current = state.get()
        for observer in current.observers.values { observer(current.snapshot) }
    }

    public func search(
        keyword: String,
        platforms: [Platform],
        mode: SearchMode = .replace,
        limitPerPlatform: Int? = nil
    ) {
        let trimmed = keyword.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, !platforms.isEmpty else { return }
        var seen = Set<Platform>()
        let selected = platforms.filter { seen.insert($0).inserted }
        var superseded: [Pending] = []
        let changed = state.update { run -> Bool in
            if mode == .append && trimmed == run.snapshot.keyword {
                // 同一关键词翻页固定每页条数，避免偏好变化导致 offset 跨过未读结果。
                guard !run.snapshot.isRunning else { return false }
                let more = run.snapshot.platformsForNextPage.filter { selected.contains($0) }
                guard !more.isEmpty else { return false }
                for platform in more {
                    let page = (run.snapshot.states[platform]?.page ?? 0) + 1
                    start(platform, page: page, run: &run)
                }
            } else {
                superseded = Array(run.pending.values)
                run.pending.removeAll()
                run.pageSize = Self.clamp(limitPerPlatform ?? fallbackLimit)
                run.snapshot = SearchSnapshot(keyword: trimmed, platforms: selected, states: [:],
                                              results: [], groups: [], sortMode: run.snapshot.sortMode,
                                              isRunning: true, startedAt: clock(), revision: run.snapshot.revision)
                for platform in selected { start(platform, page: 1, run: &run) }
            }
            run.snapshot.revision += 1
            return true
        }
        for request in superseded { request.task.cancel() }
        if changed { publish() }
    }

    /// 翻页失败时重试原页，主动刷新已成功的平台则从首页重新取。
    public func refreshPlatform(_ platform: Platform) {
        let changed = state.update { run -> Bool in
            guard let current = run.snapshot.states[platform], current.status != .running else { return false }
            let page = current.status == .failed ? current.requestedPage : 1
            start(platform, page: page, run: &run)
            run.snapshot.revision += 1
            return true
        }
        if changed { publish() }
    }

    /// 退出账号时连同已完成的结果一起清理，旧请求随后返回也无法重新发布。
    public func reset() {
        douyinAdapter.resetState()
        let pending = state.update { run -> [Pending] in
            let tasks = Array(run.pending.values)
            run.pending.removeAll()
            run.snapshot = SearchSnapshot(keyword: "", platforms: [], states: [:], results: [], groups: [],
                                          sortMode: run.snapshot.sortMode, isRunning: false, startedAt: clock(),
                                          revision: run.snapshot.revision + 1)
            return tasks
        }
        for request in pending { request.task.cancel() }
        publish()
    }

    public func cancel() {
        let pending = state.update { run -> [Pending] in
            guard !run.pending.isEmpty else { return [] }
            for platform in run.pending.keys {
                run.snapshot.states[platform]?.status = .failed
                run.snapshot.states[platform]?.failure = PlatformError(.cancelled)
            }
            let tasks = Array(run.pending.values)
            run.pending.removeAll()
            run.snapshot.isRunning = false
            run.snapshot.revision += 1
            return tasks
        }
        for request in pending { request.task.cancel() }
        if !pending.isEmpty { publish() }
    }

    /// 保留组里的所有来源，重排时不访问平台。
    public func setSortMode(_ mode: SearchSortMode) {
        state.update { current in
            current.snapshot.sortMode = mode
            current.snapshot.groups = Ranking.sortModeApply(
                current.snapshot.groups, mode: mode, keyword: current.snapshot.keyword, now: clock()
            )
            current.snapshot.revision += 1
        }
        publish()
    }

    private func start(_ platform: Platform, page: Int, run: inout RunState) {
        let id = UUID()
        let keyword = run.snapshot.keyword
        let limit = run.pageSize
        var status = run.snapshot.states[platform] ?? PlatformSearchState(platform: platform)
        status.status = .running
        status.failure = nil
        status.requestedPage = page
        run.snapshot.states[platform] = status
        run.snapshot.isRunning = true
        let task = Task.detached(priority: .userInitiated) { [weak self] in
            guard let self, !Task.isCancelled else { return }
            do {
                let result = try await self.fetch(platform, keyword: keyword, page: page, limit: limit)
                self.finish(platform, id: id, result: .success(result))
            } catch {
                self.finish(platform, id: id, result: .failure(TransportFailure.platformError(error)))
            }
        }
        run.pending[platform] = Pending(id: id, task: task)
    }

    private func fetch(_ platform: Platform, keyword: String, page: Int, limit: Int) async throws -> SearchPage {
        switch platform {
        case .bilibili:
            let adapter = BilibiliAdapter(transport: transport, session: CookieSession(cookies: cookies))
            return try await adapter.search(BilibiliSearchQuery(keyword: keyword, page: page, pageSize: limit))
        case .zhihu:
            let reader = cookies
            let adapter = ZhihuAdapter(transport: transport, cookies: { await reader(.zhihu) }, clock: clock)
            let query = ZhihuSearchQuery(keyword: keyword, page: page, pageSize: min(limit, 20))
            return try await adapter.search(query, onBody: reading?.searchBodyReceiver())
        case .xhs:
            guard let webBridge else {
                throw PlatformError(.unsupported, "\(platform.displayName) 搜索需要官方页面，当前不可用")
            }
            let result: SearchPage
            do {
                result = try await webBridge.search(platform: platform, keyword: keyword, page: page)
            } catch let error as PlatformError where error.kind == .unsupported {
                throw PlatformError(.unsupported, "小红书搜索页无法打开或发生了不支持的跳转，请重试")
            }
            return SearchPage(items: Array(result.items.prefix(limit)), hasMore: false, page: 1, hintWords: result.hintWords)
        case .douyin:
            do {
                let result = try await douyinAdapter.search(DouyinSearchQuery(keyword: keyword, page: page, count: min(limit, 20)))
                return SearchPage(items: Array(result.items.prefix(limit)), hasMore: result.hasMore, page: page, hintWords: result.hintWords)
            } catch let error as PlatformError where error.kind == .cancelled {
                throw error
            } catch is CancellationError {
                throw PlatformError(.cancelled)
            } catch {
                if page == 1, let webBridge {
                    let fallback = try await webBridge.search(platform: .douyin, keyword: keyword, page: page)
                    return SearchPage(items: Array(fallback.items.prefix(limit)), hasMore: false, page: 1, hintWords: fallback.hintWords)
                }
                throw error
            }
        }
    }

    private func finish(_ platform: Platform, id: UUID, result: Result<SearchPage, PlatformError>) {
        // 计算在锁外执行。其他平台、排序或新关键词先提交时用最新快照重新合并。
        while !Task.isCancelled {
            let current = state.get()
            guard current.pending[platform]?.id == id, var status = current.snapshot.states[platform] else { return }
            var updated = current.snapshot
            switch result {
            case .failure(let error):
                status.status = .failed
                status.failure = error
                // 已读页和翻页位置完整保留。
            case .success(let page):
                if status.requestedPage == 1 { status.items.removeAll() }
                let offset = status.items.count
                var seen = Set(status.items.map(\.id))
                for var item in page.items where item.platform == platform && seen.insert(item.id).inserted {
                    item.rank = offset + min(max(0, item.rank), 1_000_000)
                    status.items.append(item)
                }
                status.page = status.requestedPage
                status.hasMore = page.hasMore
                status.status = status.items.isEmpty ? .empty : .succeeded
                updated.states[platform] = status
                updated.results = updated.platforms.flatMap { updated.states[$0]?.items ?? [] }
                updated.groups = SearchComposer.compose(updated.results, keyword: updated.keyword,
                                                        mode: updated.sortMode, now: clock())
            }
            updated.states[platform] = status
            updated.isRunning = !updated.isTerminal
            updated.revision += 1
            let committed = state.update { run -> Bool in
                guard run.pending[platform]?.id == id, run.snapshot.revision == current.snapshot.revision else { return false }
                run.pending.removeValue(forKey: platform)
                run.snapshot = updated
                return true
            }
            if committed {
                publish()
                return
            }
        }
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
