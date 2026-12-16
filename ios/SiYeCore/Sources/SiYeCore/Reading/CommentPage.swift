import Foundation

/// 只在用户打开评论时使用，保留接口已给出的回复，不逐条请求子评论。
public struct ContentComment: Identifiable, Equatable, Sendable {
    public let id: String
    public let author: String
    public let text: String
    public let likes: Int?
    public let replies: [ContentComment]
}

public struct CommentCursor: Equatable, Hashable, Sendable {
    let itemID: String
    let offset: String
    var videoID: String?
    var session: UUID?
}

public struct CommentPage: Equatable, Sendable {
    public let comments: [ContentComment]
    public internal(set) var next: CommentCursor?
    public let visibleOnly: Bool

    init(rows: [Any], next: CommentCursor? = nil, visibleOnly: Bool = false, videoID: String? = nil) throws {
        var seen: Set<String> = []
        func parse(_ raw: Any, root: Bool) -> ContentComment? {
            guard let row = JSONValue.object(raw),
                  let id = JSONValue.firstString(row, "rpid_str", "rpid", "id", "cid"),
                  !id.isEmpty, id.count <= 160, !seen.contains(id) else { return nil }
            if let videoID, let oid = JSONValue.string(row["oid"]), oid != videoID { return nil }
            let message = JSONValue.object(row["content"])?["message"] as? String
                ?? row["text"] as? String ?? row["content"] as? String
            guard let message else { return nil }
            let text = TextClean.plainPreservingLines(String(message.prefix(8000)))
            guard !text.isEmpty else { return nil }
            seen.insert(id)
            let profile = JSONValue.object(row["member"]) ?? JSONValue.object(row["author"])
            let rawName = profile.flatMap { JSONValue.firstString($0, "uname", "name", "nickname") }
                ?? (row["author"] as? String)
            let author = String(TextClean.plain(rawName).prefix(100))
            let count = JSONValue.int(row["like"] ?? row["vote_count"] ?? row["likes"])
            let children = root ? JSONValue.array(row["replies"] ?? row["child_comments"]) ?? [] : []
            return ContentComment(
                id: id, author: author, text: text, likes: count.flatMap { $0 < 0 ? nil : $0 },
                replies: children.prefix(3).compactMap { parse($0, root: false) }
            )
        }
        let result = rows.prefix(30).compactMap { parse($0, root: true) }
        guard rows.isEmpty || !result.isEmpty else { throw PlatformError(.parse, "暂时无法显示评论") }
        self.comments = result
        self.next = result.isEmpty ? nil : next
        self.visibleOnly = visibleOnly
    }
}

extension ZhihuAdapter {
    func comments(for item: SearchItem, cursor: CommentCursor?) async throws -> CommentPage {
        let parts = item.contentID.split(separator: ":", maxSplits: 1)
        guard parts.count == 2, ["answer", "article", "zvideo", "question"].contains(String(parts[0])),
              (1...24).contains(parts[1].count), parts[1].allSatisfy({ $0.isASCII && $0.isNumber }) else {
            throw PlatformError(.unsupported, "请在原文查看评论")
        }
        let path = "/api/v4/comment_v5/\(parts[0])s/\(parts[1])/root_comment"
        let offset = cursor?.offset ?? ""
        let root = try await fetchSignedJSON(path: "\(path)?order=score&offset=\(Self.formEncode(offset))&limit=20")
        guard let rows = JSONValue.array(root["data"]) else { throw PlatformError(.parse, "知乎未返回评论列表") }
        var next: CommentCursor?
        if let paging = JSONValue.object(root["paging"]), JSONValue.bool(paging["is_end"]) == false,
           let raw = paging["next"] as? String, let components = URLComponents(string: raw),
           let token = components.queryItems?.first(where: { $0.name == "offset" })?.value,
           (1...500).contains(token.utf8.count), token != offset {
            // 仅取游标。下一页仍由本机拼装同一内容的固定平台地址。
            next = CommentCursor(itemID: item.id, offset: token)
        }
        return try CommentPage(rows: rows, next: next)
    }
}
