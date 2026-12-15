// 四野 iOS 核心库 —— 本地收藏库。
//
// 数据落在沙盒里的一个 JSON 文件（`Documents/SiYe/library.json`），不用 SQLite：
// 上限只有 500 条收藏 + 1000 条历史，JSON + 原子写完全够用，而且能在
// Windows/Linux 上跑单元测试（`SQLite3` 模块在非 Apple 平台不可用）。
//
// 与桌面端的语义对齐：
// - 「已收藏」「稍后再看」「在哪些收藏夹」是三条独立的线；
// - 一条内容可以属于多个自建收藏夹，底层只存一份；
// - 取消收藏 = 从本机彻底移除（连备注和归属一起删）；
// - 重复收藏只刷新内容快照，**保留首次收藏时间与已有备注**；
// - 互动指标只合并、不倒退（先搜到、后补全的数值不能被旧快照清掉）。

import Foundation

// MARK: - 模型

public struct LibraryEntry: Codable, Sendable, Equatable, Identifiable {
    public var item: SearchItem
    public var savedAt: Date
    /// 是否已收藏。决定它出现在不在「全部」里。
    public var saved: Bool
    /// 稍后再看。与收藏相互独立。
    public var watchLater: Bool
    /// 自建收藏夹名称。
    public var folders: [String]
    /// 备注，最多 1000 字。
    public var note: String
    /// 用户最后一次看到它的时间（用于「最近」，与观看历史分开存）。
    public var updatedAt: Date

    public var id: String { item.dedupKey }

    public init(
        item: SearchItem,
        savedAt: Date,
        saved: Bool = true,
        watchLater: Bool = false,
        folders: [String] = [],
        note: String = "",
        updatedAt: Date? = nil
    ) {
        self.item = item
        self.savedAt = savedAt
        self.saved = saved
        self.watchLater = watchLater
        self.folders = folders
        self.note = note
        self.updatedAt = updatedAt ?? savedAt
    }
}

public struct HistoryEntry: Codable, Sendable, Equatable, Identifiable {
    public var item: SearchItem
    public var visitedAt: Date

    public var id: String { item.dedupKey }

    public init(item: SearchItem, visitedAt: Date) {
        self.item = item
        self.visitedAt = visitedAt
    }
}

/// 收藏夹。内置两个（默认收藏夹、稍后再看）不可删除、不可改名。
public struct LibraryFolder: Codable, Sendable, Equatable, Identifiable, Hashable {
    public var name: String
    public var summary: String
    public var createdAt: Date

    public var id: String { name }

    public init(name: String, summary: String = "", createdAt: Date = Date()) {
        self.name = name
        self.summary = summary
        self.createdAt = createdAt
    }

    /// 内置收藏夹名，用户不能新建或改名为这些。
    public static let reservedNames: Set<String> = ["全部", "全部收藏", "默认收藏夹", "稍后再看"]
}

/// 一条搜索历史（最近搜索词）。
public struct SearchHistoryEntry: Codable, Sendable, Equatable {
    public var keyword: String
    public var at: Date
    public var platforms: [Platform]

    public init(keyword: String, at: Date, platforms: [Platform]) {
        self.keyword = keyword
        self.at = at
        self.platforms = platforms
    }
}

/// 落盘格式。`version` 用于将来迁移。
public struct LibrarySnapshot: Codable, Sendable, Equatable {
    public static let currentVersion = 1

    public var version: Int
    public var entries: [LibraryEntry]
    public var history: [HistoryEntry]
    public var folders: [LibraryFolder]
    public var searchHistory: [SearchHistoryEntry]

    public init(
        version: Int = LibrarySnapshot.currentVersion,
        entries: [LibraryEntry] = [],
        history: [HistoryEntry] = [],
        folders: [LibraryFolder] = [],
        searchHistory: [SearchHistoryEntry] = []
    ) {
        self.version = version
        self.entries = entries
        self.history = history
        self.folders = folders
        self.searchHistory = searchHistory
    }
}

/// 备份文件（可导出 / 导入，与桌面端 v5 结构尽力兼容，但只带移动端用得上的字段）。
public struct LibraryBackup: Codable, Sendable {
    public var version: Int
    public var exportedAt: Date
    public var app: String
    public var entries: [LibraryEntry]
    public var folders: [LibraryFolder]

    public init(version: Int = 1, exportedAt: Date = Date(), app: String = "SiYe iOS", entries: [LibraryEntry], folders: [LibraryFolder]) {
        self.version = version
        self.exportedAt = exportedAt
        self.app = app
        self.entries = entries
        self.folders = folders
    }
}

public enum LibraryError: Error, Sendable, Equatable {
    case favoriteLimitReached(Int)
    case noteTooLong(Int)
    case folderNameInvalid
    case folderNameReserved
    case folderLimitReached(Int)
    case readOnly
    case folderNameTaken
    case persistence(String)
    case backupInvalid(String)

    public var userMessage: String {
        switch self {
        case .favoriteLimitReached(let limit): "收藏已达 \(limit) 条上限，请先清理不需要的内容"
        case .noteTooLong(let limit): "备注最多 \(limit) 字"
        case .folderNameInvalid: "收藏夹名称需要 1 至 24 个字"
        case .folderNameTaken: "已有同名收藏夹"
        case .readOnly: "暂时无法读取本机资料，已保留原文件并暂停写入。请解锁设备后重新打开四野。"
        case .folderNameReserved: "这个名称是内置收藏夹，请换一个"
        case .folderLimitReached(let limit): "最多 \(limit) 个自建收藏夹"
        case .persistence: "收藏数据保存失败"
        case .backupInvalid(let reason): "备份文件无法识别：\(reason)"
        }
    }
}

// MARK: - 持久化

/// 抽象存储，便于测试注入内存实现。
public protocol LibraryStorage: Sendable {
    func read() throws -> Data?
    func write(_ data: Data) throws
}

/// 文件存储：写入临时文件后原子替换，避免写一半崩溃把库写坏。
public final class FileLibraryStorage: LibraryStorage, @unchecked Sendable {
    private let fileURL: URL
    private let queue = DispatchQueue(label: "com.siye.core.library-file")

    public init(fileURL: URL) {
        self.fileURL = fileURL
    }

    public func read() throws -> Data? {
        try queue.sync {
            do {
                return try Data(contentsOf: fileURL)
            } catch CocoaError.fileReadNoSuchFile {
                return nil
            }
        }
    }

    public func write(_ data: Data) throws {
        try queue.sync {
            let directory = fileURL.deletingLastPathComponent()
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            try data.write(to: fileURL, options: .atomic)
        }
    }
}

/// 内存存储（测试用）。
public final class MemoryLibraryStorage: LibraryStorage, @unchecked Sendable {
    private let queue = DispatchQueue(label: "com.siye.core.library-memory")
    private var data: Data?

    public init(data: Data? = nil) {
        self.data = data
    }

    public func read() throws -> Data? {
        queue.sync { data }
    }

    public func write(_ data: Data) throws {
        queue.sync { self.data = data }
    }

    /// 测试用：当前的原始 JSON。
    public func rawData() -> Data? {
        queue.sync { data }
    }
}

// MARK: - 收藏库

public final class LibraryStore: @unchecked Sendable {
    public static let maxEntries = 500
    public static let maxHistory = 1000
    public static let maxNoteLength = 1000
    public static let maxFolders = 40
    public static let maxSearchHistory = 10
    public static let maxFolderNameLength = 24
    public static let maxFolderSummaryLength = 120

    private let storage: any LibraryStorage
    private let clock: @Sendable () -> Date
    private let state: Locked<LibrarySnapshot>
    /// 文件不可读或来自更新版本时，仍允许浏览与搜索，但不覆盖原文件。
    public let loadError: LibraryError?
    /// 变更回调（SwiftUI 侧订阅刷新）。
    private let listeners = Locked<[UUID: @Sendable (LibrarySnapshot) -> Void]>([:])

    public init(storage: any LibraryStorage, clock: @escaping @Sendable () -> Date = { Date() }) {
        self.storage = storage
        self.clock = clock
        do {
            if let data = try storage.read() {
                let decoded = try Self.decoder.decode(LibrarySnapshot.self, from: data)
                guard decoded.version == LibrarySnapshot.currentVersion else { throw LibraryError.readOnly }
                self.state = Locked(Self.migrate(decoded))
            } else {
                self.state = Locked(LibrarySnapshot())
            }
            self.loadError = nil
        } catch {
            self.state = Locked(LibrarySnapshot())
            self.loadError = .readOnly
        }
    }

    /// 便捷构造：沙盒 Documents/SiYe/library.json。
    public static func defaultStore(fileURL: URL) -> LibraryStore {
        LibraryStore(storage: FileLibraryStorage(fileURL: fileURL))
    }

    // MARK: 读取

    public func snapshot() -> LibrarySnapshot { state.get() }

    /// 订阅变更，返回取消订阅的闭包。
    @discardableResult
    public func observe(_ listener: @escaping @Sendable (LibrarySnapshot) -> Void) -> UUID {
        let token = UUID()
        listeners.update { $0[token] = listener }
        listener(state.get())
        return token
    }

    public func unobserve(_ token: UUID) {
        listeners.update { $0.removeValue(forKey: token) }
    }

    /// 已收藏（saved == true）的条目，按收藏时间倒序。
    public func favorites(folder: String? = nil) -> [LibraryEntry] {
        let entries = state.get().entries.filter { $0.saved }
        let filtered: [LibraryEntry]
        if let folder, !folder.isEmpty {
            filtered = entries.filter { $0.folders.contains(folder) }
        } else {
            filtered = entries
        }
        return filtered.sorted { $0.savedAt > $1.savedAt }
    }

    /// 稍后再看，按最近更新倒序。
    public func watchLater() -> [LibraryEntry] {
        state.get().entries.filter { $0.watchLater }.sorted { $0.updatedAt > $1.updatedAt }
    }

    public func isFavorite(_ item: SearchItem) -> Bool {
        state.get().entries.contains { $0.item.dedupKey == item.dedupKey && $0.saved }
    }

    public func isWatchLater(_ item: SearchItem) -> Bool {
        state.get().entries.contains { $0.item.dedupKey == item.dedupKey && $0.watchLater }
    }

    public func entry(for item: SearchItem) -> LibraryEntry? {
        state.get().entries.first { $0.item.dedupKey == item.dedupKey }
    }

    public func folders() -> [LibraryFolder] {
        state.get().folders.sorted { $0.createdAt < $1.createdAt }
    }

    public func history() -> [HistoryEntry] {
        state.get().history.sorted { $0.visitedAt > $1.visitedAt }
    }

    public func searchHistory() -> [SearchHistoryEntry] {
        state.get().searchHistory.sorted { $0.at > $1.at }
    }

    /// 每个自建收藏夹的条目数（不含稍后再看）。
    public func folderCounts() -> [String: Int] {
        var counts: [String: Int] = [:]
        for entry in state.get().entries where entry.saved {
            for folder in entry.folders {
                counts[folder, default: 0] += 1
            }
        }
        return counts
    }

    // MARK: 收藏与稍后再看

    /// 切换收藏状态。返回切换后的状态。
    @discardableResult
    public func toggleFavorite(_ item: SearchItem) throws -> Bool {
        try mutate { snapshot in
            if let index = snapshot.entries.firstIndex(where: { $0.id == item.id && $0.saved }) {
                snapshot.entries.remove(at: index)
                return false
            }
            return try save(item, in: &snapshot)
        }
    }

    /// 重复收藏只补全内容，保留首次收藏时间与备注。
    @discardableResult
    public func addFavorite(_ item: SearchItem) throws -> Bool {
        try mutate { try save(item, in: &$0) }
    }

    private func save(_ item: SearchItem, in snapshot: inout LibrarySnapshot) throws -> Bool {
        let index = snapshot.entries.firstIndex { $0.id == item.id }
        let alreadySaved = index.map { snapshot.entries[$0].saved } ?? false
        if !alreadySaved {
            guard snapshot.entries.lazy.filter(\.saved).count < Self.maxEntries,
                  index != nil || snapshot.entries.count < Self.maxEntries * 2 else {
                throw LibraryError.favoriteLimitReached(Self.maxEntries)
            }
        }
        let now = clock()
        if let index {
            var entry = snapshot.entries[index]
            if !entry.saved { entry.savedAt = now }
            entry.saved = true
            entry.updatedAt = now
            entry.item = Self.mergeItem(existing: entry.item, incoming: item)
            snapshot.entries[index] = entry
        } else {
            snapshot.entries.append(LibraryEntry(item: item, savedAt: now))
        }
        return true
    }

    /// 幂等「稍后再看」。与收藏完全独立。
    @discardableResult
    public func addWatchLater(_ item: SearchItem) throws -> Bool {
        try mutate { snapshot in
            if let index = snapshot.entries.firstIndex(where: { $0.item.dedupKey == item.dedupKey }) {
                var entry = snapshot.entries[index]
                entry.watchLater = true
                entry.updatedAt = clock()
                entry.item = Self.mergeItem(existing: entry.item, incoming: item)
                snapshot.entries[index] = entry
                return true
            }
            guard snapshot.entries.count < Self.maxEntries * 2 else {
                throw LibraryError.favoriteLimitReached(Self.maxEntries)
            }
            snapshot.entries.append(LibraryEntry(item: item, savedAt: clock(), saved: false, watchLater: true))
            return true
        }
    }

    /// 切换稍后再看。与收藏完全独立。
    @discardableResult
    public func toggleWatchLater(_ item: SearchItem) throws -> Bool {
        try mutate { snapshot in
            if let index = snapshot.entries.firstIndex(where: { $0.item.dedupKey == item.dedupKey }) {
                var entry = snapshot.entries[index]
                entry.watchLater.toggle()
                entry.updatedAt = clock()
                entry.item = Self.mergeItem(existing: entry.item, incoming: item)
                if !entry.saved && !entry.watchLater {
                    // 既没收藏也不稍后再看 → 没有任何入口能看到它，删掉。
                    snapshot.entries.remove(at: index)
                    return false
                }
                snapshot.entries[index] = entry
                return entry.watchLater
            }
            guard snapshot.entries.count < Self.maxEntries * 2 else {
                throw LibraryError.favoriteLimitReached(Self.maxEntries)
            }
            snapshot.entries.append(LibraryEntry(item: item, savedAt: clock(), saved: false, watchLater: true))
            return true
        }
    }

    public func updateNote(_ item: SearchItem, note: String) throws {
        let trimmed = note.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.count <= Self.maxNoteLength else {
            throw LibraryError.noteTooLong(Self.maxNoteLength)
        }
        try mutate { snapshot in
            guard let index = snapshot.entries.firstIndex(where: { $0.item.dedupKey == item.dedupKey }) else {
                return
            }
            snapshot.entries[index].note = trimmed
            snapshot.entries[index].updatedAt = clock()
        }
    }

    /// 设置一条内容属于哪些自建收藏夹（全量替换）。
    public func setFolders(_ item: SearchItem, folders: [String]) throws {
        try mutate { snapshot in
            guard let index = snapshot.entries.firstIndex(where: { $0.id == item.id }) else { return }
            let known = Set(snapshot.folders.map(\.name))
            let cleaned = folders.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                .filter { known.contains($0) }
            snapshot.entries[index].folders = Array(Set(cleaned)).sorted()
            snapshot.entries[index].updatedAt = clock()
        }
    }

    /// 从本机彻底删除（取消收藏的另一种入口）。
    public func remove(_ item: SearchItem) throws {
        try mutate { snapshot in
            snapshot.entries.removeAll { $0.item.dedupKey == item.dedupKey }
        }
    }

    // MARK: 收藏夹

    @discardableResult
    public func createFolder(name: String, summary: String = "") throws -> LibraryFolder {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { throw LibraryError.folderNameInvalid }
        guard trimmed.count <= Self.maxFolderNameLength else { throw LibraryError.folderNameInvalid }
        guard !LibraryFolder.reservedNames.contains(trimmed) else { throw LibraryError.folderNameReserved }
        let folder = LibraryFolder(
            name: trimmed,
            summary: String(summary.trimmingCharacters(in: .whitespacesAndNewlines).prefix(Self.maxFolderSummaryLength)),
            createdAt: clock()
        )
        try mutate { snapshot in
            guard !snapshot.folders.contains(where: { $0.name.lowercased() == trimmed.lowercased() }) else {
                throw LibraryError.folderNameTaken
            }
            guard snapshot.folders.count < Self.maxFolders else {
                throw LibraryError.folderLimitReached(Self.maxFolders)
            }
            snapshot.folders.append(folder)
        }
        return folder
    }

    public func renameFolder(from oldName: String, to newName: String) throws {
        let trimmed = newName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed.count <= Self.maxFolderNameLength else {
            throw LibraryError.folderNameInvalid
        }
        guard !LibraryFolder.reservedNames.contains(trimmed) else { throw LibraryError.folderNameReserved }
        try mutate { snapshot in
            guard let index = snapshot.folders.firstIndex(where: { $0.name == oldName }) else { return }
            guard !snapshot.folders.contains(where: {
                $0.name.lowercased() == trimmed.lowercased() && $0.name != oldName
            }) else {
                throw LibraryError.folderNameTaken
            }
            snapshot.folders[index].name = trimmed
            for entryIndex in snapshot.entries.indices {
                if let position = snapshot.entries[entryIndex].folders.firstIndex(of: oldName) {
                    snapshot.entries[entryIndex].folders[position] = trimmed
                }
            }
        }
    }

    public func updateFolder(name: String, summary: String) throws {
        let trimmed = summary.trimmingCharacters(in: .whitespacesAndNewlines)
        try mutate { snapshot in
            guard let index = snapshot.folders.firstIndex(where: { $0.name == name }) else { return }
            snapshot.folders[index].summary = String(trimmed.prefix(Self.maxFolderSummaryLength))
        }
    }

    /// 删除收藏夹默认保留内容，只解除归属。
    public func deleteFolder(name: String) throws {
        try mutate { snapshot in
            snapshot.folders.removeAll { $0.name == name }
            for index in snapshot.entries.indices {
                snapshot.entries[index].folders.removeAll { $0 == name }
            }
        }
    }

    // MARK: 观看历史

    public func recordVisit(_ item: SearchItem) throws {
        try mutate { snapshot in
            snapshot.history.removeAll { $0.item.dedupKey == item.dedupKey }
            snapshot.history.insert(HistoryEntry(item: item, visitedAt: clock()), at: 0)
            if snapshot.history.count > Self.maxHistory {
                snapshot.history = Array(snapshot.history.prefix(Self.maxHistory))
            }
        }
    }

    public func clearHistory() throws {
        try mutate { snapshot in
            snapshot.history.removeAll()
        }
    }

    public func removeHistory(_ item: SearchItem) throws {
        try mutate { snapshot in
            snapshot.history.removeAll { $0.item.dedupKey == item.dedupKey }
        }
    }

    // MARK: 搜索历史

    public func recordSearch(keyword: String, platforms: [Platform]) throws {
        let trimmed = keyword.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        try mutate { snapshot in
            snapshot.searchHistory.removeAll { $0.keyword.caseInsensitiveCompare(trimmed) == .orderedSame }
            snapshot.searchHistory.insert(SearchHistoryEntry(keyword: trimmed, at: clock(), platforms: platforms), at: 0)
            if snapshot.searchHistory.count > Self.maxSearchHistory {
                snapshot.searchHistory = Array(snapshot.searchHistory.prefix(Self.maxSearchHistory))
            }
        }
    }

    public func removeSearchHistory(keyword: String) throws {
        try mutate { snapshot in
            snapshot.searchHistory.removeAll { $0.keyword.caseInsensitiveCompare(keyword) == .orderedSame }
        }
    }

    public func clearSearchHistory() throws {
        try mutate { snapshot in
            snapshot.searchHistory.removeAll()
        }
    }

    // MARK: 备份

    public func exportBackup() throws -> Data {
        if let loadError { throw loadError }
        let snapshot = state.get()
        let backup = LibraryBackup(
            entries: snapshot.entries.filter { $0.saved || $0.watchLater },
            folders: snapshot.folders
        )
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        return try encoder.encode(backup)
    }

    /// 导入备份：只合并新增，不删除现有内容。
    @discardableResult
    public func importBackup(_ data: Data) throws -> Int {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        guard let backup = try? decoder.decode(LibraryBackup.self, from: data) else {
            // 也接受桌面端导出的 v5 结构（字段名不同），尽力而为。
            if let count = try? Self.importDesktopPayload(data, into: self) {
                return count
            }
            throw LibraryError.backupInvalid("缺少必要的收藏条目")
        }
        var imported = 0
        try mutate { snapshot in
            for folder in backup.folders where !snapshot.folders.contains(where: {
                $0.name.lowercased() == folder.name.lowercased()
            }) {
                snapshot.folders.append(folder)
            }
            for entry in backup.entries {
                if let index = snapshot.entries.firstIndex(where: { $0.item.dedupKey == entry.item.dedupKey }) {
                    // 已存在：只补缺失的归属和备注，不改收藏时间。
                    var existing = snapshot.entries[index]
                    existing.saved = existing.saved || entry.saved
                    existing.watchLater = existing.watchLater || entry.watchLater
                    existing.folders = Array(Set(existing.folders + entry.folders)).sorted()
                    if existing.note.isEmpty { existing.note = entry.note }
                    existing.item = Self.mergeItem(existing: existing.item, incoming: entry.item)
                    snapshot.entries[index] = existing
                } else if snapshot.entries.count < Self.maxEntries * 2 {
                    snapshot.entries.append(entry)
                    imported += 1
                }
            }
        }
        return imported
    }

    /// 桌面端备份（v5）只带 `result` 字典与 `collections`，字段名与移动端不同。
    /// 这里做一次宽松解析：认不出的条目直接跳过，不整体失败。
    static func importDesktopPayload(_ data: Data, into store: LibraryStore) throws -> Int {
        guard let root = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              let rawItems = JSONValue.array(root["items"]) else {
            throw LibraryError.backupInvalid("缺少 items 数组")
        }
        var imported = 0
        var folderNames: Set<String> = []
        for raw in rawItems {
            guard let dict = JSONValue.object(raw) else { continue }
            let result = JSONValue.object(dict["result"]) ?? dict
            guard let platformRaw = JSONValue.string(result["platform"]),
                  let platform = Platform(rawValue: platformRaw),
                  let contentID = JSONValue.string(result["content_id"]) else { continue }
            let typeRaw = JSONValue.string(result["content_type"]) ?? "video"
            let contentType = ContentType(rawValue: typeRaw) ?? .video
            let title = TextClean.title(JSONValue.string(result["title"]))
            guard !title.isEmpty else { continue }
            let item = SearchItem(
                platform: platform,
                contentID: contentID,
                contentType: contentType,
                title: title,
                snippet: TextClean.snippet(JSONValue.string(result["snippet"])),
                author: JSONValue.string(result["author"]),
                url: JSONValue.string(result["url"]) ?? "",
                coverURL: JSONValue.string(result["cover_url"]),
                publishedAt: JSONValue.date(result["published_at"]),
                durationSeconds: JSONValue.int(result["duration_seconds"]),
                metrics: JSONValue.object(result["metrics"])?.compactMapValues { JSONValue.int($0) } ?? [:],
                rank: 0
            )
            let note = String((JSONValue.string(dict["note"]) ?? "").prefix(Self.maxNoteLength))
            let savedFlag = JSONValue.bool(dict["saved"]) ?? true
            let laterFlag = JSONValue.bool(dict["watch_later"]) ?? false
            guard savedFlag || laterFlag else { continue }
            try store.mutate { snapshot in
                if let index = snapshot.entries.firstIndex(where: { $0.item.dedupKey == item.dedupKey }) {
                    var existing = snapshot.entries[index]
                    existing.saved = existing.saved || savedFlag
                    existing.watchLater = existing.watchLater || laterFlag
                    if existing.note.isEmpty { existing.note = note }
                    snapshot.entries[index] = existing
                } else if snapshot.entries.count < Self.maxEntries * 2 {
                    snapshot.entries.append(LibraryEntry(
                        item: item,
                        savedAt: JSONValue.date(dict["saved_at"]) ?? Date(),
                        saved: savedFlag,
                        watchLater: laterFlag,
                        note: note
                    ))
                    imported += 1
                }
            }
            for name in JSONValue.array(dict["collections"])?.compactMap({ JSONValue.string($0) }) ?? [] {
                let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
                if !trimmed.isEmpty, !LibraryFolder.reservedNames.contains(trimmed) {
                    folderNames.insert(trimmed)
                }
            }
        }
        for name in folderNames {
            _ = try? store.createFolder(name: name)
        }
        return imported
    }

    // MARK: 内部

    static func mergeItem(existing: SearchItem, incoming: SearchItem) -> SearchItem {
        var merged = incoming
        // 保留第一次收藏时的稳定身份字段；补全新拿到的富字段。
        merged.rank = existing.rank
        if merged.title.isEmpty { merged.title = existing.title }
        if merged.snippet.isEmpty { merged.snippet = existing.snippet }
        if merged.author == nil { merged.author = existing.author }
        if merged.url.isEmpty { merged.url = existing.url }
        if merged.coverURL == nil { merged.coverURL = existing.coverURL }
        if merged.publishedAt == nil { merged.publishedAt = existing.publishedAt }
        if merged.durationSeconds == nil { merged.durationSeconds = existing.durationSeconds }
        if merged.xsecToken == nil { merged.xsecToken = existing.xsecToken }
        if merged.parentQuestionTitle == nil { merged.parentQuestionTitle = existing.parentQuestionTitle }
        if merged.parentQuestionID == nil { merged.parentQuestionID = existing.parentQuestionID }
        // 指标：**本次带了的字段以本次为准**（平台会更新计数），本次没带的沿用旧值
        // —— 先搜到、后补全的场景不能被一个「只有点赞数」的旧快照清掉其它指标。
        var metrics = existing.metrics
        for (key, value) in incoming.metrics where value >= 0 {
            metrics[key] = value
        }
        merged.metrics = metrics
        return merged
    }

    static func migrate(_ snapshot: LibrarySnapshot) -> LibrarySnapshot {
        var migrated = snapshot
        migrated.version = LibrarySnapshot.currentVersion
        // 兜底：历史里可能残留无效的收藏夹名。
        let known = Set(migrated.folders.map(\.name))
        for index in migrated.entries.indices {
            migrated.entries[index].folders = migrated.entries[index].folders.filter { known.contains($0) }
        }
        return migrated
    }

    /// 统一入口：改快照 → 落盘 → 通知。落盘失败要回滚内存状态，
    /// 否则界面显示「已收藏」但重启后丢失。
    private func mutate<T>(_ body: (inout LibrarySnapshot) throws -> T) throws -> T {
        if let loadError { throw loadError }
        // 同一次互斥操作中读、改、写，防止相邻的历史与收藏更新互相覆盖。
        let (result, draft) = try state.update { current in
            var draft = current
            let result = try body(&draft)
            do {
                try Self.persist(draft, storage: storage)
            } catch {
                throw LibraryError.persistence("write-failed")
            }
            current = draft
            return (result, draft)
        }
        // 外部回调可能取消订阅或再次写库，不能持锁调用。
        for listener in listeners.get().values { listener(draft) }
        return result
    }

    private static func persist(_ snapshot: LibrarySnapshot, storage: any LibraryStorage) throws {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        let data = try encoder.encode(snapshot)
        try storage.write(data)
    }

    static let decoder: JSONDecoder = {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return decoder
    }()
}
