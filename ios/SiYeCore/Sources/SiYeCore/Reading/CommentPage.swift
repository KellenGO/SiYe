import Foundation

/// 只在用户打开评论时使用，保留接口已给出的回复，不逐条请求子评论。
public struct ContentComment: Identifiable, Equatable, Sendable {
    public let id: String
    public let author: String
    public let text: String
    public let likes: Int?
    public let isReply: Bool
    public internal(set) var replyToAuthor: String?
    public internal(set) var replies: [ContentComment] = []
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
        // 网页有时将整楼排成同级节点，接口也可能把楼中楼嵌在回复里。
        // 分开收集和关联，允许被回复的人晚于回复出现。编号只在本页、当前作品内有效。
        struct Entry {
            var comment: ContentComment
            let root: String?
            let parent: String?
        }
        var entries: [Entry] = []
        var seen: Set<String> = []
        func reference(_ value: String?, excluding id: String) -> String? {
            guard let value, value != id, value != "0", !value.isEmpty, value.count <= 160 else { return nil }
            return value
        }

        func collect(_ raw: Any, root: String? = nil, parent: String? = nil, depth: Int = 0) {
            guard entries.count < 120, let row = JSONValue.object(raw),
                  let id = JSONValue.firstString(row, "rpid_str", "rpid", "id", "cid"),
                  !id.isEmpty, id.count <= 160, !seen.contains(id) else { return }
            if let videoID, let oid = JSONValue.string(row["oid"]), oid != videoID { return }
            let message = JSONValue.object(row["content"])?["message"] as? String
                ?? row["text"] as? String ?? row["content"] as? String
            guard let message else { return }
            let text = TextClean.plainPreservingLines(String(message.prefix(8000)))
            guard !text.isEmpty else { return }
            seen.insert(id)
            let profile = JSONValue.object(row["member"]) ?? JSONValue.object(row["author"])
            let rawName = profile.flatMap { JSONValue.firstString($0, "uname", "name", "nickname") }
                ?? (row["author"] as? String)
            let author = String(TextClean.plain(rawName).prefix(100))
            let count = JSONValue.int(row["like"] ?? row["vote_count"] ?? row["likes"])
            let thread = root ?? reference(JSONValue.firstString(row, "threadID", "root_str", "root", "root_comment_id"), excluding: id)
            let target = reference(JSONValue.firstString(row, "parentID", "parent_str", "parent", "reply_comment_id"), excluding: id)
            let name = JSONValue.object(row["reply_to_author"])?["name"] as? String ?? row["replyTo"] as? String
            let recipient = String(TextClean.plain(name).prefix(100))
            let isReply = parent != nil || thread != nil || target != nil || !recipient.isEmpty || JSONValue.bool(row["isReply"]) == true
            let comment = ContentComment(
                id: id, author: author, text: text, likes: count.flatMap { $0 < 0 ? nil : $0 },
                isReply: isReply, replyToAuthor: recipient.isEmpty ? nil : recipient
            )
            entries.append(Entry(comment: comment, root: thread, parent: target ?? parent))
            if depth < 5, let children = JSONValue.array(row["replies"] ?? row["child_comments"]) {
                for child in children.prefix(90) where entries.count < 120 {
                    collect(child, root: thread ?? id, parent: id, depth: depth + 1)
                }
            }
        }
        for raw in rows.prefix(visibleOnly ? 90 : 30) { collect(raw) }

        let byID = Dictionary(uniqueKeysWithValues: entries.map { ($0.comment.id, $0) })
        func owner(of entry: Entry) -> String {
            var current = entry
            var visited: Set<String> = [entry.comment.id]
            while let id = current.root ?? current.parent, let next = byID[id] {
                guard visited.insert(next.comment.id).inserted else { return entry.comment.id }
                current = next
            }
            return current.comment.id
        }
        let owners = byID.mapValues(owner)
        var replies: [String: [ContentComment]] = [:]
        var roots: [ContentComment] = []
        for entry in entries {
            var comment = entry.comment
            let thread = owners[comment.id] ?? comment.id
            if thread == comment.id {
                roots.append(comment)
            } else {
                if comment.replyToAuthor == nil, let target = entry.parent, owners[target] == thread,
                   let name = byID[target]?.comment.author, !name.isEmpty {
                    comment.replyToAuthor = name
                }
                replies[thread, default: []].append(comment)
            }
        }
        let result = roots.prefix(30).map { root in
            var comment = root
            comment.replies = replies[root.id] ?? []
            return comment
        }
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
