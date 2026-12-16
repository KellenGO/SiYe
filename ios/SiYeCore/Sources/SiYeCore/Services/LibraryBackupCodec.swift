// 四野 iOS 与桌面版共用 v5 备份。只传收藏资料，不传网页登录、历史、正文或访问令牌。
import Foundation

enum LibraryBackupCodec {
    static func encode(_ snapshot: LibrarySnapshot, at now: Date) throws -> Data {
        let dates = ISO8601DateFormatter()
        dates.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        let folders: [[String: Any]] = snapshot.folders.map {
            ["name": $0.name, "description": $0.summary, "created_at": dates.string(from: $0.createdAt)]
        }
        let items: [[String: Any]] = try snapshot.entries.filter { $0.saved || $0.watchLater }.map { entry in
            let item = entry.item
            guard let url = item.publicURL else { throw LibraryError.backupInvalid("存在无法导出的原文链接") }
            let isZhihu = item.platform == .zhihu
            let type = isZhihu && item.contentType == .video ? "zvideo" : item.contentType.rawValue
            let id = isZhihu && item.contentID.hasPrefix(type + ":")
                ? String(item.contentID.dropFirst(type.count + 1)) : item.contentID
            var result: [String: Any] = [
                "platform": item.platform.rawValue, "content_id": id, "content_type": type,
                "title": item.title, "snippet": item.snippet, "url": url.absoluteString,
                "metrics": item.metrics, "rank": item.rank,
            ]
            result["author"] = item.author
            result["cover_url"] = publicCover(item.coverURL, platform: item.platform)
            result["published_at"] = item.publishedAt.map { dates.string(from: $0) }
            result["duration_seconds"] = item.durationSeconds
            result["parent_question_title"] = item.parentQuestionTitle
            result["parent_question_id"] = item.parentQuestionID
            return [
                "result": result, "note": entry.note, "saved": entry.saved,
                "watch_later": entry.watchLater, "in_default": entry.saved && entry.folders.isEmpty,
                "saved_at": dates.string(from: entry.savedAt), "updated_at": dates.string(from: entry.updatedAt),
                "collections": entry.folders.map { ["name": $0] },
            ]
        }
        let payload: [String: Any] = [
            "version": 5, "exported_at": dates.string(from: now), "collections": folders, "items": items,
        ]
        let data = try JSONSerialization.data(withJSONObject: payload, options: [.sortedKeys, .withoutEscapingSlashes])
        guard data.count <= LibraryStore.maxBackupBytes else { throw LibraryError.backupInvalid("导出内容超过 16 MB") }
        return data
    }

    static func decode(_ data: Data, now: Date) throws -> LibraryBackup {
        guard data.count <= LibraryStore.maxBackupBytes else { throw LibraryError.backupInvalid("文件超过 16 MB") }
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw LibraryError.backupInvalid("请选用四野导出的 JSON 文件")
        }
        if root["entries"] != nil {
            // 早期 iOS 备份使用独立的 Codable 格式。
            guard let backup = try? LibraryStore.decoder.decode(LibraryBackup.self, from: data),
                  backup.version == 1, backup.app == "SiYe iOS" else {
                throw LibraryError.backupInvalid("无法读取这个版本的 iOS 备份")
            }
            return backup
        }
        guard let rows = root["items"] as? [[String: Any]],
              let collections = (root["collections"] ?? []) as? [[String: Any]] else {
            throw LibraryError.backupInvalid("缺少收藏条目或收藏夹格式不正确")
        }
        guard let version = (root["version"] ?? 1) as? Int, (1...5).contains(version) else {
            throw LibraryError.backupInvalid("暂不支持这个备份版本")
        }
        let precise = ISO8601DateFormatter()
        precise.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        let standard = ISO8601DateFormatter()
        func date(_ input: Any?) -> Date? {
            if let text = input as? String, let value = precise.date(from: text) ?? standard.date(from: text) {
                return value
            }
            return JSONValue.date(input)
        }
        let folders: [LibraryFolder] = try collections.map { folder in
            guard let name = folder["name"] as? String else { throw LibraryError.folderNameInvalid }
            return LibraryFolder(name: name, summary: folder["description"] as? String ?? "",
                                 createdAt: date(folder["created_at"]) ?? now)
        }
        let entries: [LibraryEntry] = try rows.enumerated().map { index, row in
            let raw = JSONValue.object(row["result"]) ?? row
            guard let slug = raw["platform"] as? String, let platform = Platform(rawValue: slug),
                  var id = JSONValue.string(raw["content_id"]), let title = raw["title"] as? String,
                  let labels = (row["collections"] ?? []) as? [Any] else {
                throw LibraryError.backupInvalid("第 \(index + 1) 条内容缺少必要字段")
            }
            let rawType = raw["content_type"] as? String ?? (platform == .xhs ? "note" : "video")
            let type = rawType == "zvideo" ? ContentType.video : ContentType(rawValue: rawType) ?? .note
            if platform == .zhihu && !id.contains(":") {
                id = (type == .video ? "zvideo" : type.rawValue) + ":" + id
            }
            let names: [String] = try labels.map { label in
                guard let name = (label as? String) ?? (JSONValue.object(label)?["name"] as? String) else {
                    throw LibraryError.backupInvalid("第 \(index + 1) 条收藏夹名称无效")
                }
                return name
            }
            let item = SearchItem(
                platform: platform, contentID: id, contentType: type, title: title,
                snippet: raw["snippet"] as? String ?? "", author: raw["author"] as? String,
                url: raw["url"] as? String ?? "", coverURL: raw["cover_url"] as? String,
                publishedAt: date(raw["published_at"]), durationSeconds: JSONValue.int(raw["duration_seconds"]),
                metrics: JSONValue.object(raw["metrics"])?.compactMapValues { JSONValue.int($0) } ?? [:],
                rank: JSONValue.int(raw["rank"]) ?? 0,
                parentQuestionTitle: raw["parent_question_title"] as? String,
                parentQuestionID: JSONValue.string(raw["parent_question_id"])
            )
            return LibraryEntry(
                item: item, savedAt: date(row["saved_at"] ?? row["savedAt"]) ?? now,
                saved: JSONValue.bool(row["saved"]) ?? true, watchLater: JSONValue.bool(row["watch_later"]) ?? false,
                folders: names, note: JSONValue.firstString(row, "note", "remark") ?? "",
                updatedAt: date(row["updated_at"])
            )
        }
        return LibraryBackup(entries: entries, folders: folders)
    }

    // 导入先在副本里合并，全部验证通过后只写一次。错误、超限、磁盘写满时不留下半份备份。
    static func merge(_ backup: LibraryBackup, into snapshot: inout LibrarySnapshot) throws -> Int {
        var folders = snapshot.folders
        func resolveFolder(_ input: LibraryFolder) throws -> String {
            let name = input.name.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !name.isEmpty, name.count <= LibraryStore.maxFolderNameLength else { throw LibraryError.folderNameInvalid }
            guard !LibraryFolder.reservedNames.contains(name) else { throw LibraryError.folderNameReserved }
            if let existing = folders.first(where: { $0.name.lowercased() == name.lowercased() }) {
                return existing.name
            }
            guard folders.count < LibraryStore.maxFolders else { throw LibraryError.folderLimitReached(LibraryStore.maxFolders) }
            folders.append(LibraryFolder(name: name, summary: String(input.summary.prefix(LibraryStore.maxFolderSummaryLength)),
                                         createdAt: input.createdAt))
            return name
        }
        for folder in backup.folders { _ = try resolveFolder(folder) }
        var imported = 0
        var indices = [String: Int]()
        for (index, entry) in snapshot.entries.enumerated() { indices[entry.id] = index }
        for (offset, var entry) in backup.entries.enumerated() {
            guard entry.saved || entry.watchLater, (1...256).contains(entry.item.contentID.count),
                  !entry.item.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                  let url = entry.item.publicURL else {
                throw LibraryError.backupInvalid("第 \(offset + 1) 条内容或原文链接无效")
            }
            guard entry.note.count <= LibraryStore.maxNoteLength else { throw LibraryError.noteTooLong(LibraryStore.maxNoteLength) }
            entry.item.url = url.absoluteString
            entry.item.xsecToken = nil
            entry.item.coverURL = publicCover(entry.item.coverURL, platform: entry.item.platform)
            entry.item.metrics = entry.item.metrics.filter { $0.value >= 0 }
            entry.item.rank = max(0, min(entry.item.rank, 1_000_000))
            entry.folders = try Set(entry.folders.map { try resolveFolder(LibraryFolder(name: $0)) }).sorted()
            if let index = indices[entry.id] {
                var existing = snapshot.entries[index]
                existing.saved = existing.saved || entry.saved
                existing.watchLater = existing.watchLater || entry.watchLater
                existing.folders = Set(existing.folders + entry.folders).sorted()
                if existing.note.isEmpty { existing.note = entry.note }
                // 备份可能较旧。保留本机可用的链接、正文摘要与打开时间。
                existing.item = LibraryStore.mergeItem(existing: entry.item, incoming: existing.item)
                snapshot.entries[index] = existing
            } else {
                guard snapshot.entries.count < LibraryStore.maxCombinedEntries else {
                    throw LibraryError.entryLimitReached(LibraryStore.maxCombinedEntries)
                }
                indices[entry.id] = snapshot.entries.count
                snapshot.entries.append(entry)
                imported += 1
            }
        }
        guard snapshot.entries.lazy.filter(\.saved).count <= LibraryStore.maxEntries else {
            throw LibraryError.favoriteLimitReached(LibraryStore.maxEntries)
        }
        snapshot.folders = folders
        return imported
    }

    private static func publicCover(_ raw: String?, platform: Platform) -> String? {
        let hosts: [String] = switch platform {
        case .xhs: ["xhscdn.com"]
        case .bilibili: ["hdslb.com", "bilibili.com"]
        case .zhihu: ["zhimg.com", "zhihu.com"]
        case .douyin: DouyinWebParser.mediaHosts
        }
        return URLSafety.httpsURL(raw, allowedHosts: hosts)?.withoutQuery?.absoluteString
    }
}

extension SearchItem {
    /// 只把公开路径交给分享和备份。详情加载仍可用原先保留在设备上的完整地址。
    public var publicURL: URL? {
        URLSafety.contentURL(url, platform: platform)?.withoutQuery
    }
}

private extension URL {
    var withoutQuery: URL? {
        guard var components = URLComponents(url: self, resolvingAgainstBaseURL: false) else { return nil }
        components.query = nil
        components.fragment = nil
        return components.url
    }
}
