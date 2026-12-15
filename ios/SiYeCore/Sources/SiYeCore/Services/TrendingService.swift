// 四野 iOS 核心库 —— 各平台热词。
//
// 只取抖音 / B站 / 知乎：小红书站内热点榜已下线，第三方聚合源又停更，
// 桌面端已决定不接入（见 docs/decisions/2026-11-05-小红书不接入热搜.md），
// 移动端沿用同一结论，不摆一个不更新的榜。
//
// 取数时机与桌面端一致：进入 App 时取一次，之后只有用户手动刷新才重取。
// 失败结果也缓存 —— 别让一个挂掉的上游在下拉刷新时反复重试。

import Foundation

public struct TrendingWord: Sendable, Equatable, Codable, Identifiable {
    public let word: String
    public let heat: Int?
    public var id: String { word }
}

public struct TrendingResult: Sendable, Equatable, Codable {
    public let platform: Platform
    public let words: [TrendingWord]
    public let failed: Bool

    public init(platform: Platform, words: [TrendingWord], failed: Bool = false) {
        self.platform = platform
        self.words = words
        self.failed = failed
    }
}

public enum TrendingEndpoints {
    public static let douyin = URL(string: "https://www.iesdouyin.com/web/api/v2/hotsearch/billboard/word/")!
    public static let bilibili = URL(string: "https://api.bilibili.com/x/web-interface/search/square")!
    public static let zhihu = URL(string: "https://api.zhihu.com/topstory/hot-lists/total")!

    /// 参与热搜的平台，顺序即标签顺序。
    public static let platforms: [Platform] = [.douyin, .bilibili, .zhihu]
    public static let maxWords = 20
}

public final class TrendingService: @unchecked Sendable {
    private let transport: any HTTPTransport
    private let cache = Locked<[Platform: TrendingResult]>([:])

    public init(transport: any HTTPTransport) {
        self.transport = transport
    }

    /// 取单个平台的热词。`refresh == false` 时优先返回缓存（包括失败结果）。
    public func load(platform: Platform, refresh: Bool = false) async -> TrendingResult {
        if !refresh, let cached = cache.get()[platform] {
            return cached
        }
        let result = await fetch(platform)
        if result.failed, let previous = cache.get()[platform] {
            return TrendingResult(platform: platform, words: previous.words, failed: true)
        }
        if !result.failed, !Task.isCancelled { cache.update { $0[platform] = result } }
        return result
    }

    /// 并发取全部平台。单平台失败不影响其它平台。
    public func loadAll(
        refresh: Bool = false,
        onUpdate: @Sendable (TrendingResult) async -> Void = { _ in }
    ) async -> [Platform: TrendingResult] {
        var results: [Platform: TrendingResult] = [:]
        await withTaskGroup(of: TrendingResult.self) { group in
            for platform in TrendingEndpoints.platforms {
                group.addTask { await self.load(platform: platform, refresh: refresh) }
            }
            for await result in group {
                guard !Task.isCancelled else { break }
                results[result.platform] = result
                await onUpdate(result)
            }
        }
        return results
    }

    private func fetch(_ platform: Platform) async -> TrendingResult {
        switch platform {
        case .douyin:
            return await fetchDouyin()
        case .bilibili:
            return await fetchBilibili()
        case .zhihu:
            return await fetchZhihu()
        case .xhs:
            return TrendingResult(platform: platform, words: [], failed: true)
        }
    }

    private func fetchDouyin() async -> TrendingResult {
        let url = TrendingEndpoints.douyin
        let headers = ["Referer": "https://www.douyin.com/"]
        do {
            let response = try await transport.get(url, headers: headers, timeoutSeconds: 12)
            guard (200...299).contains(response.status) else {
                return TrendingResult(platform: .douyin, words: [], failed: true)
            }
            let words = try Self.parseDouyin(response.body)
            return TrendingResult(platform: .douyin, words: words, failed: words.isEmpty)
        } catch {
            return TrendingResult(platform: .douyin, words: [], failed: true)
        }
    }

    private func fetchBilibili() async -> TrendingResult {
        var components = URLComponents(url: TrendingEndpoints.bilibili, resolvingAgainstBaseURL: false)
        components?.queryItems = [URLQueryItem(name: "limit", value: String(TrendingEndpoints.maxWords))]
        guard let url = components?.url else {
            return TrendingResult(platform: .bilibili, words: [], failed: true)
        }
        do {
            let response = try await transport.get(url, headers: ["Referer": "https://www.bilibili.com/"], timeoutSeconds: 12)
            guard (200...299).contains(response.status) else {
                return TrendingResult(platform: .bilibili, words: [], failed: true)
            }
            let words = try Self.parseBilibili(response.body)
            return TrendingResult(platform: .bilibili, words: words, failed: words.isEmpty)
        } catch {
            return TrendingResult(platform: .bilibili, words: [], failed: true)
        }
    }

    private func fetchZhihu() async -> TrendingResult {
        var components = URLComponents(url: TrendingEndpoints.zhihu, resolvingAgainstBaseURL: false)
        components?.queryItems = [
            URLQueryItem(name: "limit", value: String(TrendingEndpoints.maxWords)),
            URLQueryItem(name: "reverse_order", value: "0"),
        ]
        guard let url = components?.url else {
            return TrendingResult(platform: .zhihu, words: [], failed: true)
        }
        do {
            let response = try await transport.get(url, headers: ["Referer": "https://www.zhihu.com/"], timeoutSeconds: 12)
            guard (200...299).contains(response.status) else {
                return TrendingResult(platform: .zhihu, words: [], failed: true)
            }
            let words = try Self.parseZhihu(response.body)
            return TrendingResult(platform: .zhihu, words: words, failed: words.isEmpty)
        } catch {
            return TrendingResult(platform: .zhihu, words: [], failed: true)
        }
    }

    // MARK: 公开解析（供测试）

    public static func parseDouyin(_ body: Data) throws -> [TrendingWord] {
        let root = try JSONValue.jsonObject(from: body)
        let data = JSONValue.object(root["data"]) ?? root
        guard let list = JSONValue.array(data["word_list"]) else { return [] }
        var words: [TrendingWord] = []
        var seen = Set<String>()
        for row in list.compactMap({ JSONValue.object($0) }) {
            let word = TextClean.plain(JSONValue.firstString(row, "word", "sentence", "name"))
            guard !word.isEmpty, word.count <= 200, seen.insert(word).inserted else { continue }
            let heat = JSONValue.int(row["hot_value"])
            words.append(TrendingWord(word: word, heat: heat))
            if words.count >= TrendingEndpoints.maxWords { break }
        }
        return words
    }

    public static func parseBilibili(_ body: Data) throws -> [TrendingWord] {
        let root = try JSONValue.jsonObject(from: body)
        guard let trending = JSONValue.object(root["data"])?["trending"].flatMap(JSONValue.object),
              let list = JSONValue.array(trending["list"]) else { return [] }
        var words: [TrendingWord] = []
        var seen = Set<String>()
        for row in list.compactMap({ JSONValue.object($0) }) {
            let word = TextClean.plain(JSONValue.firstString(row, "show_name", "keyword"))
            guard !word.isEmpty, word.count <= 200, seen.insert(word).inserted else { continue }
            let heat = JSONValue.int(row["heat_score"])
            words.append(TrendingWord(word: word, heat: heat))
            if words.count >= TrendingEndpoints.maxWords { break }
        }
        return words
    }

    public static func parseZhihu(_ body: Data) throws -> [TrendingWord] {
        let root = try JSONValue.jsonObject(from: body)
        guard let items = JSONValue.array(root["data"]) else { return [] }
        var words: [TrendingWord] = []
        var seen = Set<String>()
        for row in items.compactMap({ JSONValue.object($0) }) {
            guard let target = JSONValue.object(row["target"]), JSONValue.string(target["type"]) == "question" else {
                continue
            }
            let word = TextClean.plain(JSONValue.string(target["title"]))
            guard !word.isEmpty, word.count <= 200, seen.insert(word).inserted else { continue }
            let heat = zhihuHeat(JSONValue.string(row["detail_text"]))
            words.append(TrendingWord(word: word, heat: heat))
            if words.count >= TrendingEndpoints.maxWords { break }
        }
        return words
    }

    /// 知乎热榜的 `detail_text` 是「1091 万热度」这种文案。解析不出就不补数字。
    static func zhihuHeat(_ text: String?) -> Int? {
        guard let text, text.count <= 32 else { return nil }
        let trimmed = text.trimmingCharacters(in: .whitespaces)
        for suffix in ["热度"] {
            guard trimmed.hasSuffix(suffix) else { continue }
            var body = String(trimmed.dropLast(suffix.count)).trimmingCharacters(in: .whitespaces)
            var multiplier = 1.0
            if body.hasSuffix("万") {
                multiplier = 10_000
                body = String(body.dropLast())
            } else if body.hasSuffix("亿") {
                multiplier = 100_000_000
                body = String(body.dropLast())
            }
            guard let value = Double(body.trimmingCharacters(in: .whitespaces)), value.isFinite else { return nil }
            let heat = value * multiplier
            guard heat == heat.rounded(), heat >= 0, heat < Double(Int.max) else { return nil }
            return Int(heat)
        }
        return nil
    }
}
