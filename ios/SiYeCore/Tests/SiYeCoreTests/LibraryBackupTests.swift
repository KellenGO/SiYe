import XCTest
@testable import SiYeCore

final class LibraryBackupTests: XCTestCase {
    private let example = """
    {
        "version":5,
        "collections":[{"id":4,"name":"Board","description":"参考资料"},{"id":5,"name":"留空"}],
        "items":[
            {"result":{"platform":"zhihu","content_id":"120","content_type":"answer",
             "url":"https://www.zhihu.com/question/12/answer/120","title":"示例回答",
             "published_at":"2026-11-10T05:06:07+00:00","metrics":{"like_count":8}},
             "saved_at":"2026-12-08T04:05:06.123456+00:00","note":"桌面备注","saved":true,
             "watch_later":true,"collections":[{"id":4,"name":"Board","added_at":"2026-12-08"}]},
            {"result":{"platform":"xhs","content_id":"abc","content_type":"note","title":"示例笔记",
             "url":"https://www.xiaohongshu.com/explore/abc?xsec_token=private","cover_url":"https://unrelated.invalid/image"},
             "saved":false,"watch_later":true,"collections":[]}
        ]
    }
    """

    func testImportDesktopObjectsDatesAndIndependentMembership() throws {
        let store = LibraryStore(storage: MemoryLibraryStorage())
        XCTAssertEqual(try store.importBackup(Data(example.utf8)), 2)
        let answer = try XCTUnwrap(store.favorites(folder: "Board").first)
        XCTAssertEqual(answer.item.contentID, "answer:120")
        XCTAssertEqual(answer.item.metrics["like_count"], 8)
        XCTAssertEqual(answer.note, "桌面备注")
        XCTAssertTrue(answer.watchLater)
        XCTAssertEqual(answer.savedAt.timeIntervalSince1970, 1796702706.123, accuracy: 0.01)
        XCTAssertEqual(answer.item.publishedAt, ISO8601DateFormatter().date(from: "2026-11-10T05:06:07Z"))
        XCTAssertEqual(store.snapshot().folders.map(\.name), ["Board", "留空"])
        XCTAssertEqual(store.snapshot().folders.first?.summary, "参考资料")
        XCTAssertEqual(store.watchLater().count, 2)
        let note = try XCTUnwrap(store.watchLater().first { $0.item.platform == .xhs })
        XCTAssertNil(note.item.coverURL)
        XCTAssertFalse(note.item.url.contains("private"))
        XCTAssertEqual(try store.importBackup(Data(example.utf8)), 0)
        XCTAssertEqual(store.folderCounts(), ["Board": 1])
    }

    func testExportAsDesktopV5AndReadBackWithoutLeakingAccessParameters() throws {
        let store = LibraryStore(storage: MemoryLibraryStorage())
        try store.importBackup(Data(example.utf8))
        var note = try XCTUnwrap(store.watchLater().first(where: { $0.item.platform == .xhs })?.item)
        note.xsecToken = "secret"
        note.url += "?xsec_token=secret#private"
        note.coverURL = "https://a.xhscdn.com/cover?key=secret"
        try store.addWatchLater(note)
        try store.recordVisit(note)
        try store.recordSearch(keyword: "local-only", platforms: [.zhihu])
        let data = try store.exportBackup()
        let json = String(decoding: data, as: UTF8.self)
        for hidden in ["secret", "private", "local-only", "visitedAt", "xsecToken"] {
            XCTAssertFalse(json.contains(hidden))
        }
        let root = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        XCTAssertEqual(root["version"] as? Int, 5)
        let rows = try XCTUnwrap(root["items"] as? [[String: Any]])
        XCTAssertEqual((rows[0]["result"] as? [String: Any])?["content_id"] as? String, "120")
        XCTAssertEqual((rows[0]["collections"] as? [[String: String]])?.first?["name"], "Board")
        let other = LibraryStore(storage: MemoryLibraryStorage())
        XCTAssertEqual(try other.importBackup(data), 2)
        XCTAssertEqual(other.favorites().first?.item.contentID, "answer:120")
        XCTAssertEqual(other.watchLater().count, 2)
        XCTAssertEqual(other.folderCounts(), ["Board": 1])
    }

    func testSignOutScrubsStoredLinksWithoutLosingNotesMembershipOrVisits() throws {
        let storage = MemoryLibraryStorage()
        let store = LibraryStore(storage: storage)
        var item = makeItem(.xhs, id: "aabbcc", title: "图文",
                            url: "https://www.xiaohongshu.com/explore/aabbcc?xsec_token=secret#anchor", type: .note)
        item.xsecToken = "secret"
        item.coverURL = "https://a.xhscdn.com/cover?access=secret"
        _ = try store.createFolder(name: "周末")
        try store.addFavorite(item)
        try store.addWatchLater(item)
        try store.updateFavorite(item, note: "需要带什么？#装备", folders: ["周末"])
        try store.recordVisit(item)
        let previous = LibraryStore(storage: storage).snapshot()
        XCTAssertTrue(previous.entries[0].item.url.contains("secret"))
        try store.clearAccessParameters()
        let current = LibraryStore(storage: storage).snapshot()
        let entry = try XCTUnwrap(current.entries.first)
        XCTAssertTrue(entry.saved && entry.watchLater)
        XCTAssertEqual(entry.note, "需要带什么？#装备")
        XCTAssertEqual(entry.folders, ["周末"])
        XCTAssertEqual(entry.savedAt, previous.entries[0].savedAt)
        XCTAssertEqual(entry.updatedAt, previous.entries[0].updatedAt)
        XCTAssertEqual(current.history.first?.visitedAt, previous.history.first?.visitedAt)
        XCTAssertEqual(current.history.first?.item, entry.item)
        XCTAssertEqual(entry.item.url, "https://www.xiaohongshu.com/explore/aabbcc")
        XCTAssertEqual(entry.item.coverURL, "https://a.xhscdn.com/cover")
        XCTAssertNil(entry.item.xsecToken)
        XCTAssertFalse(String(decoding: try XCTUnwrap(storage.rawData()), as: UTF8.self).contains("secret"))
        try store.clearAccessParameters()
        XCTAssertEqual(LibraryStore(storage: storage).snapshot(), current)
    }

    func testLegacyMobileBackupAndCaseInsensitiveMergeKeepLocalNote() throws {
        let store = LibraryStore(storage: MemoryLibraryStorage())
        let item = makeItem(.zhihu, id: "answer:120", title: "本机标题",
                            url: "https://www.zhihu.com/question/12/answer/120", type: .answer)
        let saved = LibraryEntry(item: item, savedAt: Date(), folders: ["board"], note: "本机备注")
        let legacy = LibraryBackup(entries: [saved], folders: [LibraryFolder(name: "board")])
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        XCTAssertEqual(try store.importBackup(encoder.encode(legacy)), 1)
        XCTAssertEqual(try store.importBackup(Data(example.utf8)), 1)
        XCTAssertEqual(store.entry(for: item)?.note, "本机备注")
        XCTAssertEqual(store.entry(for: item)?.item.title, "本机标题")
        XCTAssertEqual(store.entry(for: item)?.folders, ["board"])
        XCTAssertEqual(store.folders().count, 2)
    }

    func testInvalidLastRowOrVersionRollsBackEntireImport() throws {
        let storage = MemoryLibraryStorage()
        let store = LibraryStore(storage: storage)
        try store.createFolder(name: "已有")
        let before = storage.rawData()
        for invalid in [
            example.replacingOccurrences(of: "www.xiaohongshu.com", with: "www.xiaohongshu.com.invalid"),
            example.replacingOccurrences(of: "\"version\":5", with: "\"version\":9"),
            example.replacingOccurrences(of: "Board", with: "稍后再看"),
            example.replacingOccurrences(of: "桌面备注", with: String(repeating: "x", count: 1001))
        ] {
            XCTAssertThrowsError(try store.importBackup(Data(invalid.utf8)))
            XCTAssertTrue(store.snapshot().entries.isEmpty)
            XCTAssertEqual(storage.rawData(), before)
        }
        XCTAssertThrowsError(try store.importBackup(Data(count: LibraryStore.maxBackupBytes + 1)))
    }

    func testOneWritePerImportAndFailureIsVisible() throws {
        final class CountingStorage: LibraryStorage, Sendable {
            let writes = Locked(0)
            func read() throws -> Data? { nil }
            func write(_ data: Data) throws {
                writes.update { $0 += 1 }
                throw CocoaError(.fileWriteOutOfSpace)
            }
        }
        let storage = CountingStorage()
        let store = LibraryStore(storage: storage)
        XCTAssertThrowsError(try store.importBackup(Data(example.utf8))) {
            XCTAssertEqual($0 as? LibraryError, .persistence("write-failed"))
        }
        XCTAssertEqual(storage.writes.get(), 1)
        XCTAssertEqual(store.snapshot(), LibrarySnapshot())
    }

    func testExtremeExternalNumbersDoNotTrap() {
        XCTAssertNil(JSONValue.date("inf"))
        XCTAssertNil(JSONValue.date("1e308"))
        XCTAssertTrue(MetricFormatter.compact(Int.min).hasPrefix("-"))
    }
}
