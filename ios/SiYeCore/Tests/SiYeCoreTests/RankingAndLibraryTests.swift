// 排序、去重、交错合并与收藏库测试。
//
// 这些规则决定了「四个平台的结果怎么排、同一条内容会不会被误合并、
// 收藏会不会丢」。桌面端在这里踩过一串坑（单平台唯一命中被压底、
// 弱链路把不同内容传递合并、取消收藏留下不可见残留），所以每条规则
// 都要有对应的用例。

import XCTest
@testable import SiYeCore

final class RankingTests: XCTestCase {
    private let now = Date(timeIntervalSince1970: 1_800_000_000)

    private func item(
        _ platform: Platform,
        _ id: String,
        title: String,
        rank: Int = 0,
        snippet: String = "",
        author: String? = nil,
        published: Date? = nil,
        metrics: [String: Int] = [:],
        type: ContentType = .video
    ) -> SearchItem {
        makeItem(platform, id: id, title: title, snippet: snippet, author: author,
                 published: published, metrics: metrics, rank: rank, type: type)
    }

    // MARK: 关键词相关性

    func testExactPhraseBeatsScatteredTokens() {
        // 完整短语命中 → 1.0；只命中部分 token → 0.7 × 覆盖率。
        let exact = item(.bilibili, "1", title: "露营装备选购指南")
        let partial = item(.bilibili, "2", title: "露营用装备清单")
        let keyword = "露营装备"
        let exactScore = RelevanceText.relevance(of: exact, keyword: keyword)
        let partialScore = RelevanceText.relevance(of: partial, keyword: keyword)
        XCTAssertEqual(exactScore, 0.6, accuracy: 0.001, "标题命中占 0.6 权重")
        XCTAssertGreaterThan(exactScore, partialScore)
        XCTAssertGreaterThan(partialScore, 0)
    }

    func testChineseTokensAreBigramsNotSingleCharacters() {
        // 「自」「行」「车」不该各自命中，否则「自行车」会匹配一切含这三字的标题。
        let tokens = RelevanceText.tokens("自行车")
        XCTAssertEqual(tokens, ["自行", "行车"])
        XCTAssertFalse(tokens.contains("自"))
    }

    func testModelNumbersDoNotMatchLongerNumbers() {
        // X10 不能在 X100 里命中。
        let x100 = item(.bilibili, "1", title: "iPhone X100 评测")
        let x10 = item(.bilibili, "2", title: "iPhone X10 评测")
        let qualityX10 = Ranking.searchQuality(x10, keyword: "X10")
        let qualityX100 = Ranking.searchQuality(x100, keyword: "X10")
        XCTAssertGreaterThan(qualityX10, qualityX100)
    }

    func testAdCopyIsPenalized() {
        let clean = item(.xhs, "1", title: "露营装备实测总结")
        let ad = item(.xhs, "2", title: "露营装备实测 私信我领优惠券")
        XCTAssertGreaterThan(
            Ranking.searchQuality(clean, keyword: "露营装备"),
            Ranking.searchQuality(ad, keyword: "露营装备")
        )
    }

    // MARK: 综合排序

    func testSortIsDeterministicAndKeepsEveryResult() {
        let items = (0..<50).map { index in
            item(Platform.allCases[index % 4], "\(index)", title: "露营装备 第\(index)篇", rank: index % 7)
        }
        let first = Ranking.comprehensive(items, keyword: "露营装备", now: now)
        let second = Ranking.comprehensive(items, keyword: "露营装备", now: now)
        XCTAssertEqual(first.map(\.dedupKey), second.map(\.dedupKey), "sort must be deterministic")
        XCTAssertEqual(Set(first.map(\.dedupKey)).count, items.count, "sort must not drop results")
    }

    func testSingleResultPerPlatformIsNotPenalized() {
        // 桌面端 bug：平台内唯一一条 rank=0 被判成组内最后一名 → 被系统性压底。
        let only = item(.zhihu, "z", title: "露营装备选购", rank: 0, type: .answer)
        let others = (0..<6).map { item(.bilibili, "b\($0)", title: "露营装备 \($0)", rank: $0) }
        let sorted = Ranking.comprehensive([only] + others, keyword: "露营装备", now: now)
        let position = try? XCTUnwrap(sorted.firstIndex { $0.dedupKey == only.dedupKey })
        XCTAssertNotNil(position)
        XCTAssertLessThanOrEqual(position ?? 99, 4, "a platform's only result must not be pushed to the bottom")
    }

    func testVeryRelevantResultRanksFirst() {
        let relevant = item(.bilibili, "r", title: "露营装备完整选购指南", rank: 9)
        let irrelevant = item(.bilibili, "i", title: "完全无关的旅游记录", rank: 0)
        let sorted = Ranking.comprehensive([irrelevant, relevant], keyword: "露营装备", now: now)
        XCTAssertEqual(sorted.first?.dedupKey, relevant.dedupKey)
    }

    func testLatestSortPutsUndatedLastAndKeepsOrder() {
        let older = item(.bilibili, "1", title: "早", published: now.addingTimeInterval(-86_400 * 10))
        let newer = item(.bilibili, "2", title: "新", published: now.addingTimeInterval(-3600))
        let undated = item(.bilibili, "3", title: "无时间")
        let sorted = Ranking.latest([older, undated, newer])
        XCTAssertEqual(sorted.map(\.dedupKey), [newer.dedupKey, older.dedupKey, undated.dedupKey])
    }

    func testEngagementSortUsesPlatformRelativePlusAbsolute() {
        // 语义：平台内相对分（0.6）+ 跨平台实际强度（0.4）。
        // 该组合下：平台内的「第一名」一定排在同平台其它内容之前；
        // 且不会因为某个平台量级特别大就把另一个平台的第一名压到最后。
        let xhsTop = item(.xhs, "x1", title: "小红书一", metrics: ["like_count": 100, "collect_count": 20])
        let xhsLow = item(.xhs, "x2", title: "小红书二", metrics: ["like_count": 1])
        let douyinLow = item(.douyin, "d1", title: "抖音一", metrics: ["like_count": 100])
        let douyinTop = item(.douyin, "d2", title: "抖音二", metrics: ["like_count": 5_000])
        let sorted = Ranking.engagement([xhsTop, xhsLow, douyinLow, douyinTop])
        XCTAssertEqual(sorted.count, 4)

        let position = Dictionary(uniqueKeysWithValues: sorted.enumerated().map { ($1.dedupKey, $0) })
        // 平台内相对分的语义：每个平台的「第一名」一定排在它自己平台其它内容之前。
        // （xhsTop 与 douyinLow 的分数可能接近，因此不硬断跨平台的具体名次。）
        XCTAssertLessThan(try! XCTUnwrap(position[douyinTop.dedupKey]), try! XCTUnwrap(position[douyinLow.dedupKey]))
        XCTAssertLessThan(try! XCTUnwrap(position[xhsTop.dedupKey]), try! XCTUnwrap(position[xhsLow.dedupKey]))
        // 两个平台各自的第一名都排在前两条里（跨平台顺序由实际强度决定）。
        XCTAssertLessThanOrEqual(try! XCTUnwrap(position[douyinTop.dedupKey]), 1)
        XCTAssertLessThanOrEqual(try! XCTUnwrap(position[xhsTop.dedupKey]), 1)
        // 每个平台里互动更高的那条一定排在同平台另一条之前。
        XCTAssertLessThan(try! XCTUnwrap(position[douyinTop.dedupKey]), try! XCTUnwrap(position[douyinLow.dedupKey]))
        XCTAssertLessThan(try! XCTUnwrap(position[xhsTop.dedupKey]), try! XCTUnwrap(position[xhsLow.dedupKey]))
    }

    // MARK: 去重

    func testCrossPlatformSameTitleWithSameAuthorMerges() {
        let bili = item(.bilibili, "1", title: "同一条内容被转载了", author: "某某")
        let zhihu = item(.zhihu, "2", title: "同一条内容被转载了", author: "某某", type: .answer)
        let groups = Deduplication.group([bili, zhihu])
        XCTAssertEqual(groups.count, 1)
        XCTAssertEqual(groups[0].sources.count, 2)
        XCTAssertTrue(groups[0].isCrossPlatform)
    }

    func testSameTitleDifferentAuthorWithoutSnippetEvidenceDoesNotMerge() {
        // 宁可漏合并也不误合并：标题相同但作者不同、摘要也不相似时保持两条。
        let bili = item(.bilibili, "1", title: "露营装备怎么选", author: "甲")
        let zhihu = item(.zhihu, "2", title: "露营装备怎么选", author: "乙", type: .answer)
        XCTAssertEqual(Deduplication.group([bili, zhihu]).count, 2)
    }

    func testSamePlatformNeverMerges() {
        let a = item(.bilibili, "1", title: "完全相同的标题", author: "同一作者")
        let b = item(.bilibili, "2", title: "完全相同的标题", author: "同一作者")
        XCTAssertEqual(Deduplication.group([a, b]).count, 2, "same-platform dedup is a different path")
    }

    func testShortTitlesDoNotMerge() {
        let a = item(.bilibili, "1", title: "露营", author: "同一作者")
        let b = item(.zhihu, "2", title: "露营", author: "同一作者", type: .answer)
        XCTAssertEqual(Deduplication.group([a, b]).count, 2, "4 字以下的相同标题不足以判同一条")
    }

    func testTransitiveWeakLinksDoNotMergeDistinctContent() {
        // A~B 相似、B~C 相似，但 A 与 C 明显不同：不能传递合并。
        let a = item(.bilibili, "1", title: "露营装备完整选购指南上篇", author: "同一作者")
        let b = item(.zhihu, "2", title: "露营装备完整选购指南中篇", author: "同一作者", type: .answer)
        let c = item(.xhs, "3", title: "完全不同的露营装备选购指南下篇", author: "同一作者", type: .note)
        let groups = Deduplication.group([a, b, c])
        XCTAssertGreaterThan(groups.count, 1)
    }

    func testBoundedSimilarityMatchesFullDistanceNearThresholds() {
        func distance(_ a: [Character], _ b: [Character]) -> Int {
            var row = Array(0...b.count)
            for (i, x) in a.enumerated() {
                let previous = row
                row[0] = i + 1
                for (j, y) in b.enumerated() {
                    row[j + 1] = x == y ? previous[j] : 1 + min(previous[j], previous[j + 1], row[j])
                }
            }
            return row[b.count]
        }
        let text = Array("在城市的边界散步会遇见不一样的故事🍃允许自己慢一点再往前走")
        for n in 4...text.count {
            let a = Array(text.prefix(n))
            for drop in 0..<4 {
                for insert in 0..<4 {
                    var b = Array(a.dropFirst(drop))
                    b.insert(contentsOf: Array("不同字".prefix(insert)), at: b.count / 2)
                    let score = 1 - Double(distance(a, b)) / Double(max(a.count, b.count))
                    for threshold in [0.86, 0.88, 0.9] {
                        XCTAssertEqual(Deduplication.similar(a, b, threshold: threshold), score >= threshold)
                        XCTAssertEqual(Deduplication.similar(b, a, threshold: threshold), score >= threshold)
                    }
                }
            }
        }
    }

    func testLatestSortUsesSubsecondOrdering() {
        let items = [0.0, 0.4, 0.8].enumerated().map { offset, delta in
            item(.xhs, "\(offset)", title: "样例", published: now.addingTimeInterval(delta))
        }
        XCTAssertEqual(Ranking.latest(items).map(\.contentID), ["2", "1", "0"])
    }

    func testMatchingLongDescriptionsCannotCreateUnboundedDistanceMatrix() {
        let a = Array(String(repeating: "海", count: 12_000))
        var b = a
        b[0] = "山"
        XCTAssertFalse(Deduplication.similar(a, b, threshold: 0.88))
        XCTAssertTrue(Deduplication.similar(a, a, threshold: 0.88))
    }

    func testRepresentativePrefersMoreCompleteResult() {
        let thin = item(.bilibili, "1", title: "露营装备选购", author: "作者")
        let rich = item(.zhihu, "2", title: "露营装备选购",
                        snippet: "这是一段足够长的摘要，用来证明这一条更完整，值得成为代表。",
                        author: "作者", published: now, metrics: ["like_count": 10], type: .answer)
        let group = Deduplication.group([thin, rich])[0]
        XCTAssertEqual(group.representative.platform, .zhihu)
        XCTAssertEqual(group.sources.count, 2)
    }

    // MARK: 交错合并

    func testInterleaveRotatesPlatforms() {
        let byPlatform: [Platform: [SearchItem]] = [
            .bilibili: [item(.bilibili, "b1", title: "b1"), item(.bilibili, "b2", title: "b2")],
            .zhihu: [item(.zhihu, "z1", title: "z1", type: .answer)],
        ]
        let merged = Merging.interleave(byPlatform)
        XCTAssertEqual(merged.map(\.contentID), ["b1", "z1", "b2"])
    }

    func testInterleaveSkipsDuplicatesWithinSameCall() {
        let duplicated = item(.bilibili, "b1", title: "b1")
        let byPlatform: [Platform: [SearchItem]] = [.bilibili: [duplicated, duplicated]]
        XCTAssertEqual(Merging.interleave(byPlatform).count, 1)
    }

    // MARK: 组合

    func testComposerGroupsAndSorts() {
        let results = [
            item(.bilibili, "b1", title: "露营装备指南 一", rank: 0),
            item(.zhihu, "z1", title: "露营装备指南 二", rank: 0, type: .answer),
            item(.xhs, "x1", title: "露营装备指南 三", rank: 0, type: .note),
        ]
        let groups = SearchComposer.compose(results, keyword: "露营装备", mode: .comprehensive, now: now)
        XCTAssertEqual(groups.count, 3)
        XCTAssertEqual(groups.map(\.representative.platform).count, 3)
    }

    func testComposerEmptyInput() {
        XCTAssertTrue(SearchComposer.compose([], keyword: "x", mode: .comprehensive, now: now).isEmpty)
    }
}

// MARK: - 收藏库

final class LibraryStoreTests: XCTestCase {
    private func makeStore() -> (LibraryStore, MemoryLibraryStorage) {
        let storage = MemoryLibraryStorage()
        let store = LibraryStore(storage: storage)
        return (store, storage)
    }

    private func sample(_ id: String = "1") -> SearchItem {
        makeItem(.bilibili, id: id, title: "内容 \(id)", url: "https://www.bilibili.com/video/\(id)", metrics: ["like_count": 10])
    }

    func testToggleFavoriteAddsAndRemovesCompletely() throws {
        let (store, _) = makeStore()
        let item = sample()
        XCTAssertTrue(try store.toggleFavorite(item))
        XCTAssertTrue(store.isFavorite(item))
        XCTAssertEqual(store.favorites().count, 1)

        // 取消收藏 = 从本机彻底移除（连备注与归属一起删）。
        try store.updateNote(item, note: "备注")
        XCTAssertFalse(try store.toggleFavorite(item))
        XCTAssertFalse(store.isFavorite(item))
        XCTAssertTrue(store.favorites().isEmpty)
        XCTAssertNil(store.entry(for: item))
    }

    func testWatchLaterIsIndependentFromFavorite() throws {
        let (store, _) = makeStore()
        let item = sample()
        XCTAssertTrue(try store.toggleWatchLater(item))
        XCTAssertFalse(store.isFavorite(item), "watch later must not set favorite")
        XCTAssertEqual(store.watchLater().count, 1)
        XCTAssertTrue(store.favorites().isEmpty)

        XCTAssertTrue(try store.toggleFavorite(item))
        XCTAssertTrue(store.isFavorite(item))
        XCTAssertTrue(store.isWatchLater(item))
        XCTAssertEqual(store.favorites().count, 1)
        XCTAssertEqual(store.watchLater().count, 1)
    }

    func testRemovingWatchLaterWithoutFavoriteLeavesNoInvisibleResidue() throws {
        let (store, _) = makeStore()
        let item = sample()
        try store.toggleWatchLater(item)
        XCTAssertFalse(try store.toggleWatchLater(item))
        XCTAssertNil(store.entry(for: item), "neither saved nor later → must not remain invisible")
    }

    func testRefavoriteKeepsSavedAtAndNote() throws {
        let (store, _) = makeStore()
        let item = sample()
        try store.toggleFavorite(item)
        let savedAt = try XCTUnwrap(store.entry(for: item)?.savedAt)
        try store.updateNote(item, note: "第一次的备注")
        // 用幂等「加入收藏」重复收藏：必须保留备注与首次收藏时间。
        try store.addFavorite(item)
        try store.addFavorite(item)

        let entry = try XCTUnwrap(store.entry(for: item))
        XCTAssertEqual(entry.note, "第一次的备注", "re-favoriting must not wipe the note")
        XCTAssertEqual(entry.savedAt, savedAt, "re-favoriting must keep the first saved time")
    }

    func testMetricsMergeWithoutRegression() throws {
        let (store, _) = makeStore()
        var rich = sample()
        rich.metrics = ["like_count": 500, "comment_count": 20]
        try store.addFavorite(rich)
        // 后用缺指标的旧快照重复收藏：不能把已补全的其它指标清掉。
        var thin = sample()
        thin.metrics = ["like_count": 10]
        try store.addFavorite(thin)
        let metrics = try XCTUnwrap(store.entry(for: thin)?.item.metrics)
        XCTAssertEqual(metrics["like_count"], 10, "本次带了点赞，以本次的实时值为准")
        XCTAssertEqual(metrics["comment_count"], 20, "本次没带的评论数沿用旧值")
    }

    func testNoteLengthLimit() throws {
        let (store, _) = makeStore()
        let item = sample()
        try store.toggleFavorite(item)
        XCTAssertNoThrow(try store.updateNote(item, note: String(repeating: "字", count: 1000)))
        XCTAssertThrowsError(try store.updateNote(item, note: String(repeating: "字", count: 1001))) { error in
            XCTAssertEqual((error as? LibraryError)?.userMessage.contains("1000"), true)
        }
    }

    func testNotesAreTrimmed() throws {
        let (store, _) = makeStore()
        let item = sample()
        try store.toggleFavorite(item)
        try store.updateNote(item, note: "  备注  \n")
        XCTAssertEqual(store.entry(for: item)?.note, "备注")
    }

    func testFoldersCanHoldOneItemAndDeleteKeepsContent() throws {
        let (store, _) = makeStore()
        let item = sample()
        try store.toggleFavorite(item)
        let folder = try store.createFolder(name: "露营")
        try store.setFolders(item, folders: [folder.name, "不存在的夹"])
        XCTAssertEqual(store.entry(for: item)?.folders, ["露营"])
        XCTAssertEqual(store.folderCounts()["露营"], 1)

        // 删除收藏夹默认保留内容，只解除归属。
        try store.deleteFolder(name: "露营")
        XCTAssertTrue(store.isFavorite(item))
        XCTAssertTrue(store.folders().isEmpty)
        XCTAssertEqual(store.entry(for: item)?.folders, [])
    }

    func testReservedAndDuplicateFolderNamesRejected() throws {
        let (store, _) = makeStore()
        XCTAssertThrowsError(try store.createFolder(name: "稍后再看"))
        XCTAssertThrowsError(try store.createFolder(name: "默认收藏夹"))
        XCTAssertThrowsError(try store.createFolder(name: "   "))
        try store.createFolder(name: "露营")
        XCTAssertThrowsError(try store.createFolder(name: "露营"))
    }

    func testRenameFolderMovesMembership() throws {
        let (store, _) = makeStore()
        let item = sample()
        try store.toggleFavorite(item)
        try store.createFolder(name: "旧名")
        try store.setFolders(item, folders: ["旧名"])
        try store.renameFolder(from: "旧名", to: "新名")
        XCTAssertEqual(store.entry(for: item)?.folders, ["新名"])
        XCTAssertEqual(store.folders().first?.name, "新名")
    }

    func testHistoryRecordsOnceAndCaps() throws {
        let (store, _) = makeStore()
        let item = sample()
        try store.recordVisit(item)
        try store.recordVisit(item)
        XCTAssertEqual(store.history().count, 1, "revisiting must not duplicate history")

        for index in 0..<1010 {
            try store.recordVisit(sample("h\(index)"))
        }
        XCTAssertLessThanOrEqual(store.history().count, LibraryStore.maxHistory)
    }

    func testSearchHistoryDedupesAndCaps() throws {
        let (store, _) = makeStore()
        try store.recordSearch(keyword: "露营", platforms: [.bilibili])
        try store.recordSearch(keyword: "露营", platforms: [.zhihu])
        XCTAssertEqual(store.searchHistory().count, 1)
        XCTAssertEqual(store.searchHistory().first?.platforms, [.zhihu])

        for index in 0..<20 {
            try store.recordSearch(keyword: "词\(index)", platforms: [.bilibili])
        }
        XCTAssertEqual(store.searchHistory().count, LibraryStore.maxSearchHistory)
        XCTAssertEqual(store.searchHistory().first?.keyword, "词19")
    }

    func testPersistenceSurvivesReload() throws {
        let storage = MemoryLibraryStorage()
        let item = sample()
        var folderName = ""
        do {
            let store = LibraryStore(storage: storage)
            try store.toggleFavorite(item)
            try store.updateNote(item, note: "持久化的备注")
            folderName = try store.createFolder(name: "露营").name
            try store.setFolders(item, folders: [folderName])
            try store.recordVisit(item)
            try store.recordSearch(keyword: "露营", platforms: [.bilibili])
        }
        let reloaded = LibraryStore(storage: storage)
        XCTAssertTrue(reloaded.isFavorite(item))
        XCTAssertEqual(reloaded.entry(for: item)?.note, "持久化的备注")
        XCTAssertEqual(reloaded.entry(for: item)?.folders, [folderName])
        XCTAssertEqual(reloaded.history().count, 1)
        XCTAssertEqual(reloaded.searchHistory().count, 1)
    }

    func testDamagedOrNewerLibraryCannotBeOverwrittenByFirstSearch() throws {
        let newer = try JSONEncoder().encode(LibrarySnapshot(version: 999))
        for data in [Data("{not json".utf8), newer, Data()] {
            let storage = MemoryLibraryStorage(data: data)
            let store = LibraryStore(storage: storage)
            XCTAssertEqual(store.loadError, .readOnly)
            XCTAssertThrowsError(try store.recordSearch(keyword: "新词", platforms: [.xhs]))
            XCTAssertThrowsError(try store.addFavorite(sample()))
            XCTAssertThrowsError(try store.exportBackup())
            XCTAssertEqual(storage.rawData(), data)
        }
    }

    func testDiskStorageRepeatedWritesAndReopen() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = directory.appendingPathComponent("library.json")
        let store = LibraryStore.defaultStore(fileURL: url)
        XCTAssertNil(store.loadError)
        try store.addFavorite(sample())
        try store.updateNote(sample(), note: "第一次写入")
        try store.recordVisit(sample("visit"))
        let reopened = LibraryStore.defaultStore(fileURL: url)
        XCTAssertEqual(reopened.entry(for: sample())?.note, "第一次写入")
        XCTAssertEqual(reopened.history().count, 1)
    }

    func testStoreReadAndWriteFailuresKeepOriginalState() throws {
        struct BrokenStorage: LibraryStorage {
            let failRead: Bool
            func read() throws -> Data? {
                if failRead { throw CocoaError(.fileReadNoPermission) }
                return nil
            }
            func write(_ data: Data) throws { throw CocoaError(.fileWriteOutOfSpace) }
        }
        let locked = LibraryStore(storage: BrokenStorage(failRead: true))
        XCTAssertEqual(locked.loadError, .readOnly)
        let full = LibraryStore(storage: BrokenStorage(failRead: false))
        let calls = Locked(0)
        full.observe { _ in calls.update { $0 += 1 } }
        XCTAssertThrowsError(try full.addFavorite(sample())) { error in
            XCTAssertEqual(error as? LibraryError, .persistence("write-failed"))
        }
        XCTAssertTrue(full.favorites().isEmpty)
        XCTAssertEqual(calls.get(), 1, "写入失败不能通知界面保存成功")
    }

    func testConcurrentMutationsKeepAllCommittedRecords() {
        let (store, storage) = makeStore()
        let items = (0..<32).map { sample("item\($0)") }
        DispatchQueue.concurrentPerform(iterations: items.count) { index in
            do {
                try store.addFavorite(items[index])
                try store.recordVisit(items[index])
            } catch { XCTFail("保存失败 \(error)") }
        }
        let reloaded = LibraryStore(storage: storage)
        XCTAssertEqual(reloaded.favorites().count, items.count)
        XCTAssertEqual(reloaded.history().count, items.count)
    }

    func testWatchLaterCannotBypassFavoriteLimit() throws {
        let saved = (0..<LibraryStore.maxEntries).map { LibraryEntry(item: sample(String($0)), savedAt: Date()) }
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        let store = LibraryStore(storage: MemoryLibraryStorage(data: try encoder.encode(LibrarySnapshot(entries: saved))))
        let extra = sample("extra")
        try store.addWatchLater(extra)
        XCTAssertThrowsError(try store.addFavorite(extra))
        XCTAssertNoThrow(try store.addFavorite(sample("1")))
        XCTAssertTrue(store.isWatchLater(extra))
        XCTAssertFalse(store.isFavorite(extra))
    }

    func testFullWatchLaterReportsCombinedCapacityAndCanPromoteAnExistingEntry() throws {
        let entries = (0..<LibraryStore.maxCombinedEntries).map {
            LibraryEntry(item: sample(String($0)), savedAt: Date(), saved: false, watchLater: true)
        }
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        let data = try encoder.encode(LibrarySnapshot(entries: entries))
        let store = LibraryStore(storage: MemoryLibraryStorage(data: data))
        let expected = LibraryError.entryLimitReached(1000)
        XCTAssertThrowsError(try store.addWatchLater(sample("extra"))) { XCTAssertEqual($0 as? LibraryError, expected) }
        XCTAssertThrowsError(try store.toggleWatchLater(sample("extra"))) { XCTAssertEqual($0 as? LibraryError, expected) }
        XCTAssertThrowsError(try store.addFavorite(sample("extra"))) { XCTAssertEqual($0 as? LibraryError, expected) }
        XCTAssertTrue(try store.addFavorite(sample("123")))
        XCTAssertEqual(store.favorites().count, 1)
        XCTAssertEqual(store.watchLater().count, 1000)
    }

    func testFavoriteLimitIsEnforced() throws {
        let (store, _) = makeStore()
        for index in 0..<LibraryStore.maxEntries {
            try store.toggleFavorite(sample("f\(index)"))
        }
        XCTAssertThrowsError(try store.toggleFavorite(sample("overflow"))) { error in
            XCTAssertEqual((error as? LibraryError)?.userMessage.contains("500"), true)
        }
    }

    func testExportImportRoundTripMergesWithoutDeleting() throws {
        let storage = MemoryLibraryStorage()
        let source = LibraryStore(storage: storage)
        let item = sample()
        try source.toggleFavorite(item)
        try source.updateNote(item, note: "备份里的备注")
        let folder = try source.createFolder(name: "露营")
        try source.setFolders(item, folders: [folder.name])
        let backup = try source.exportBackup()

        // 导入到一个已有其它内容的库：只合并新增，不删现有。
        let target = LibraryStore(storage: MemoryLibraryStorage())
        let existing = sample("existing")
        try target.toggleFavorite(existing)
        let imported = try target.importBackup(backup)
        XCTAssertEqual(imported, 1)
        XCTAssertTrue(target.isFavorite(item))
        XCTAssertTrue(target.isFavorite(existing))
        XCTAssertEqual(target.entry(for: item)?.note, "备份里的备注")
        XCTAssertEqual(target.entry(for: item)?.folders, ["露营"])
    }

    func testImportRejectsMalformedBackup() {
        let (store, _) = makeStore()
        XCTAssertThrowsError(try store.importBackup(Data("{}".utf8))) { error in
            XCTAssertTrue(error is LibraryError)
        }
    }

    func testRemovingStarLeavesLaterEntryAndNoteUntilLastFlagIsRemoved() throws {
        let (store, _) = makeStore()
        let item = sample()
        try store.addFavorite(item)
        try store.addWatchLater(item)
        try store.createFolder(name: "路线")
        try store.updateFavorite(item, note: "周末", folders: ["路线"])
        try store.removeFavorite(item)
        XCTAssertFalse(store.isFavorite(item))
        XCTAssertTrue(store.isWatchLater(item))
        XCTAssertEqual(store.entry(for: item)?.note, "周末")
        XCTAssertEqual(store.entry(for: item)?.folders, [])
        XCTAssertThrowsError(try store.removeFavorite(item))
        try store.addFavorite(item)
        XCTAssertEqual(store.entry(for: item)?.note, "周末")
        XCTAssertFalse(try store.toggleFavorite(item))
        XCTAssertTrue(store.isWatchLater(item))
        XCTAssertFalse(try store.toggleWatchLater(item))
        XCTAssertNil(store.entry(for: item))
    }

    func testAtomicEditorRejectsStaleFolderAndMissingEntry() throws {
        let (store, _) = makeStore()
        let item = sample()
        try store.addFavorite(item)
        try store.createFolder(name: "甲")
        try store.updateFavorite(item, note: "  原备注 ", folders: ["甲"])
        let before = store.snapshot()
        XCTAssertThrowsError(try store.updateFavorite(item, note: "新备注", folders: ["甲", "乙"]))
        XCTAssertThrowsError(try store.updateFavorite(item, note: String(repeating: "a", count: 1001), folders: []))
        XCTAssertEqual(store.snapshot(), before)
        XCTAssertEqual(store.entry(for: item)?.note, "原备注")
        try store.remove(item)
        XCTAssertThrowsError(try store.updateFavorite(item, note: "新备注", folders: []))
        XCTAssertThrowsError(try store.updateNote(item, note: "新备注"))
        XCTAssertThrowsError(try store.setFolders(item, folders: []))
    }

    func testFolderEditsApplySummaryNameAndMembershipTogether() throws {
        let (store, _) = makeStore()
        let item = sample()
        try store.createFolder(name: "旧", summary: "最初")
        try store.createFolder(name: "已占用")
        try store.addFavorite(item)
        try store.updateFavorite(item, note: "备注", folders: ["旧"])
        let before = store.snapshot()
        XCTAssertThrowsError(try store.renameFolder(from: "旧", to: " 已占用 ", summary: "不应生效"))
        XCTAssertEqual(before, store.snapshot())
        XCTAssertEqual(try store.renameFolder(from: "旧", to: " 新 ", summary: "  简介  "), "新")
        XCTAssertEqual(store.folders().first { $0.name == "新" }?.summary, "简介")
        XCTAssertEqual(store.entry(for: item)?.folders, ["新"])
        XCTAssertThrowsError(try store.renameFolder(from: "旧", to: "过期"))
    }

    func testFolderSummaryIsCappedAndUpdatable() throws {
        let (store, _) = makeStore()
        let folder = try store.createFolder(name: "露营", summary: String(repeating: "长", count: 500))
        XCTAssertEqual(folder.summary.count, LibraryStore.maxFolderSummaryLength)
        try store.updateFolder(name: "露营", summary: "新简介")
        XCTAssertEqual(store.folders().first?.summary, "新简介")
    }
}
