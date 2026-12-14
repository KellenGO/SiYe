// 四野 iOS 核心库 —— 跨平台排序与去重。
//
// 直接对应桌面端 `webui/src/lib/search/ranking.ts` 与 `results.ts`。这些东西
// 看起来像「美化」其实是产品行为：用户会拿手机和桌面比结果顺序，两边差太多
// 就是 bug。所以阈值、权重、缩写规则都按桌面端抄，只有「现在时间」必须注入，
// 否则测试没法复现。
//
// 三个纪律：
// 1. 排序只作用于已经返回的结果，**绝不为排序去额外请求平台**。
// 2. 去重宁可漏合并也不误合并 —— 合并错了用户看不出原因。
// 3. 所有浮点比较都在 1e-9 内做确定性 tie-break，不依赖字典/集合的遍历顺序。

import Foundation

// MARK: - 关键词相关性

/// 关键词与文本的归一化：NFKC、小写、只留字母与数字。
public enum RelevanceText {
    public static func normalize(_ value: String) -> String {
        var out = ""
        for scalar in value.precomposedStringWithCompatibilityMapping.lowercased().unicodeScalars {
            if CharacterSet.alphanumerics.contains(scalar) {
                out.unicodeScalars.append(scalar)
            }
        }
        return out
    }

    /// 中文按相邻双字切，英文与数字按整段切。**不按单字累计**，
    /// 否则「自行车」会靠「自」「行」「车」命中一切含这几个字的标题。
    public static func tokens(_ keyword: String) -> [String] {
        let normalized = keyword.precomposedStringWithCompatibilityMapping.lowercased()
        var runs: [String] = []
        var asciiRun = ""
        var cjkRun = ""
        func flushASCII() {
            if !asciiRun.isEmpty {
                runs.append(asciiRun)
                asciiRun = ""
            }
        }
        func flushCJK() {
            if !cjkRun.isEmpty {
                runs.append(cjkRun)
                cjkRun = ""
            }
        }
        for character in normalized {
            if character.isCJKUnifiedIdeograph {
                flushASCII()
                cjkRun.append(character)
            } else if character.isASCIILetterOrDigit {
                flushCJK()
                asciiRun.append(character)
            } else {
                flushASCII()
                flushCJK()
            }
        }
        flushASCII()
        flushCJK()

        var tokens: [String] = []
        for run in runs {
            if run.first?.isCJKUnifiedIdeograph == true {
                let characters = Array(run)
                if characters.count == 1 {
                    tokens.append(run)
                } else {
                    for index in 0..<(characters.count - 1) {
                        tokens.append(String(characters[index...index + 1]))
                    }
                }
            } else {
                tokens.append(run)
            }
        }
        var seen = Set<String>()
        return tokens.filter { seen.insert($0).inserted }
    }

    static func fieldScore(_ value: String, normalizedKeyword: String, tokens: [String]) -> Double {
        let normalizedValue = normalize(value)
        if normalizedValue.isEmpty { return 0 }
        if !normalizedKeyword.isEmpty && normalizedValue.contains(normalizedKeyword) { return 1 }
        if tokens.isEmpty { return 0 }
        let matched = tokens.filter { normalizedValue.contains($0) }.count
        return matched == 0 ? 0 : 0.7 * Double(matched) / Double(tokens.count)
    }

    /// 标题 > 摘要 > 作者；范围 0–1。完整短语命中优先于保守 token 命中。
    public static func relevance(of item: SearchItem, keyword: String) -> Double {
        let normalizedKeyword = normalize(keyword)
        if normalizedKeyword.isEmpty { return 0 }
        let tokens = tokens(keyword)
        let title = max(
            fieldScore(item.title, normalizedKeyword: normalizedKeyword, tokens: tokens),
            fieldScore(item.parentQuestionTitle ?? "", normalizedKeyword: normalizedKeyword, tokens: tokens)
        )
        let snippet = fieldScore(item.snippet, normalizedKeyword: normalizedKeyword, tokens: tokens)
        let author = fieldScore(item.author ?? "", normalizedKeyword: normalizedKeyword, tokens: tokens)
        return min(1, title * 0.6 + snippet * 0.3 + author * 0.1)
    }
}

extension Character {
    var isCJKUnifiedIdeograph: Bool {
        guard let scalar = unicodeScalars.first, unicodeScalars.count == 1 else { return false }
        return (0x4E00...0x9FFF).contains(scalar.value)
    }

    var isASCIILetterOrDigit: Bool {
        guard let scalar = unicodeScalars.first, unicodeScalars.count == 1 else { return false }
        return (0x61...0x7A).contains(scalar.value) || (0x30...0x39).contains(scalar.value)
    }

    var isLetterOrNumber: Bool {
        isLetter || isNumber
    }
}

// MARK: - 排序

public enum SearchSortMode: String, Codable, Sendable, CaseIterable {
    case comprehensive = "default"
    case latest
    case engagement

    public var displayName: String {
        switch self {
        case .comprehensive: "综合"
        case .latest: "最新"
        case .engagement: "互动"
        }
    }
}

public enum Ranking {
    /// 综合排序权重。与桌面端 `AGGREGATE_WEIGHTS` 一致。
    static let weightRelevance = 0.55
    static let weightRank = 0.20
    static let weightFreshness = 0.15
    static let weightEngagement = 0.10
    static let freshnessHalfLifeDays = 30.0
    static let relevanceWindow = 0.12
    static let diversityConsecutivePenalty = 0.14
    static let diversityOverrepresentationPenalty = 0.04

    /// 互动强度的跨平台权重（log1p 压缩后加权）。
    static let interactionWeights: [MetricKey: Double] = [
        .commentCount: 5,
        .collectCount: 3.5,
        .coinCount: 3,
        .shareCount: 3,
        .likeCount: 2,
        .danmakuCount: 1,
        .viewCount: 0.15,
    ]

    static func engagementScore(_ metrics: [String: Int]) -> Double {
        let like = Double(metrics[MetricKey.likeCount.rawValue] ?? 0)
        let collect = Double(metrics[MetricKey.collectCount.rawValue] ?? 0)
        let comment = Double(metrics[MetricKey.commentCount.rawValue] ?? 0)
        let share = Double(metrics[MetricKey.shareCount.rawValue] ?? 0)
        let coin = Double(metrics[MetricKey.coinCount.rawValue] ?? 0)
        let danmaku = Double(metrics[MetricKey.danmakuCount.rawValue] ?? 0)
        let view = Double(metrics[MetricKey.viewCount.rawValue] ?? 0)
        return like + collect * 2 + comment * 2 + share * 3 + coin * 2 + danmaku + view * 0.01
    }

    static func interactionStrength(_ metrics: [String: Int]) -> Double {
        interactionWeights.reduce(0) { total, pair in
            let value = max(0, Double(metrics[pair.key.rawValue] ?? 0))
            return total + pair.value * log1p(value)
        }
    }

    /// 组内相对名次分（0–1）。组里只有一个取值时给中性 0.5 ——
    /// 桌面端踩过这个坑：唯一一条 rank=0 被判成最差，单平台的唯一命中被系统性压底。
    static func relativeRankScore(_ value: Double, _ values: [Double], descending: Bool) -> Double {
        let unique = Array(Set(values)).sorted(by: descending ? (>) : (<))
        if unique.count <= 1 { return 0.5 }
        guard let index = unique.firstIndex(of: value) else { return 0.5 }
        return 1 - Double(index) / Double(unique.count - 1)
    }

    /// 平台内相对互动分。跨平台公平的前提：各平台量级差两个数量级。
    public static func platformRelativeEngagement(_ items: [SearchItem]) -> [Double] {
        var grouped: [Platform: [Int]] = [:]
        for (index, item) in items.enumerated() {
            grouped[item.platform, default: []].append(index)
        }
        var scores = [Double](repeating: 0, count: items.count)
        for (_, indexes) in grouped {
            let values = indexes.map { engagementScore(items[$0].metrics) }
            for (offset, index) in indexes.enumerated() {
                // 用该条目自己的互动分，不是组里第一条的 —— 否则整组会拿到同一个分数。
                scores[index] = relativeRankScore(values[offset], values, descending: true)
            }
        }
        return scores
    }

    static func freshnessScore(_ publishedAt: Date?, now: Date) -> Double {
        guard let publishedAt else { return 0 }
        let ageDays = max(0, now.timeIntervalSince(publishedAt) / 86_400)
        return 1 / (1 + ageDays / freshnessHalfLifeDays)
    }

    // MARK: 查询条件与广告降权

    struct QueryCondition {
        let text: String
        let tokens: [String]
        /// 独立的型号（X10）不在更长的数字串（X100）里命中。
        let model: String?
    }

    static func queryConditions(_ keyword: String) -> [QueryCondition] {
        let terms = Array(Set(
            keyword.precomposedStringWithCompatibilityMapping
                .lowercased()
                .split(whereSeparator: { $0.isWhitespace })
                .map(String.init)
        ))
        var seen = Set<String>()
        var conditions: [QueryCondition] = []
        for term in terms {
            let text = RelevanceText.normalize(term)
            guard !text.isEmpty, seen.insert(text).inserted else { continue }
            let isModel = looksLikeModel(text)
            conditions.append(QueryCondition(text: text, tokens: RelevanceText.tokens(term), model: isModel ? text : nil))
        }
        return conditions
    }

    static func looksLikeModel(_ text: String) -> Bool {
        guard text.contains(where: \.isNumber) else { return false }
        let letters = text.filter { $0.isLetter }
        let digits = text.filter { $0.isNumber }
        // 形如 a123b、x10、16pro 这种「字母数字混排且以字母开头或以数字结尾」的短串。
        guard digits.count <= 6, letters.count <= 6, text.allSatisfy({ $0.isLetter || $0.isNumber }) else { return false }
        let startsWithLetter = text.first?.isLetter ?? false
        return startsWithLetter || text.last?.isNumber ?? false
    }

    static func matchesModel(_ text: String, model: String) -> Bool {
        // 边界匹配：X10 不在 X100 里命中。逐字符扫描，避免引入正则编译开销。
        let characters = Array(text)
        let target = Array(model)
        guard target.count <= characters.count else { return false }
        for start in 0...(characters.count - target.count) {
            var matched = true
            for offset in 0..<target.count where characters[start + offset] != target[offset] {
                matched = false
                break
            }
            guard matched else { continue }
            let beforeOK = start == 0 || !characters[start - 1].isLetterOrNumber
            let after = start + target.count
            let afterOK = after >= characters.count || !characters[after].isLetterOrNumber
            if beforeOK && afterOK { return true }
        }
        return false
    }

    static func searchQuality(_ item: SearchItem, keyword: String) -> Double {
        let conditions = queryConditions(keyword)
        if conditions.isEmpty { return 0 }
        let rawFields = [item.title, item.parentQuestionTitle ?? "", item.snippet]
        let normalizedFields = rawFields.map(RelevanceText.normalize)
        let raw = rawFields.map { $0.precomposedStringWithCompatibilityMapping.lowercased() }.joined(separator: " ")

        var coverage = 0.0
        for condition in conditions {
            if let model = condition.model {
                if matchesModel(raw, model: model) { coverage += 1 }
                continue
            }
            if normalizedFields.contains(where: { $0.contains(condition.text) }) {
                coverage += 1
                continue
            }
            if condition.tokens.isEmpty { continue }
            let hits = condition.tokens.filter { token in
                normalizedFields.contains { $0.contains(token) }
            }.count
            coverage += 0.85 * Double(hits) / Double(condition.tokens.count)
        }
        coverage /= Double(conditions.count)

        let joined = normalizedFields.joined(separator: " ")
        let adKeywords = ["私信我领", "评论区扣", "点击左下角", "进群领券", "限时抢购", "直播间下单"]
        let baitKeywords = ["震惊", "惊呆", "万万没想到", "看完就删", "不看后悔"]
        let keywordNormalized = RelevanceText.normalize(keyword)
        var penalty = 0.0
        if adKeywords.contains(where: { joined.contains(RelevanceText.normalize($0)) })
            && !adKeywords.contains(where: { keywordNormalized.contains(RelevanceText.normalize($0)) }) {
            penalty = 0.28
        } else if baitKeywords.contains(where: { RelevanceText.normalize(item.title).contains(RelevanceText.normalize($0)) })
            && !baitKeywords.contains(where: { keywordNormalized.contains(RelevanceText.normalize($0)) }) {
            penalty = 0.16
        }
        return 0.76 * coverage + 0.24 * RelevanceText.relevance(of: item, keyword: keyword) - penalty
    }

    /// 重复文案的指纹。只压低展示顺序，不删条目。
    static func copyKeys(_ item: SearchItem) -> [String] {
        let title = RelevanceText.normalize(item.title)
        let snippet = RelevanceText.normalize(item.snippet)
        var keys: [String] = []
        if title.count >= 10 { keys.append("t:" + title) }
        if snippet.count >= 28 { keys.append("s:" + snippet) }
        return keys
    }

    // MARK: 综合排序

    struct Scored {
        let index: Int
        let item: SearchItem
        let baseScore: Double
        let relevance: Double
        let copies: [String]
    }

    /// 综合排序：先按相关度选定「接近的候选窗口」，再在窗口内考虑平台多样性、
    /// 平台内名次、时效与互动。这样相关度不会被热度碾压，也不会四个平台
    /// 排成四个连续块。
    public static func comprehensive(
        _ items: [SearchItem],
        keyword: String,
        now: Date,
        platformOrder: [Platform] = Platform.allCases
    ) -> [SearchItem] {
        guard items.count > 1 else { return items }

        var grouped: [Platform: [Int]] = [:]
        for (index, item) in items.enumerated() {
            grouped[item.platform, default: []].append(index)
        }
        let engagementScores = platformRelativeEngagement(items)

        var scored: [Scored] = []
        scored.reserveCapacity(items.count)
        for (index, item) in items.enumerated() {
            let platformIndexes = grouped[item.platform] ?? [index]
            let ranks = platformIndexes.map { Double(max(0, items[$0].rank)) }
            let rankValue = Double(max(0, item.rank))
            let relevance = searchQuality(item, keyword: keyword)
            let rank = relativeRankScore(rankValue, ranks, descending: false)
            let freshness = freshnessScore(item.publishedAt, now: now)
            let baseScore = weightRelevance * relevance
                + weightRank * rank
                + weightFreshness * freshness
                + weightEngagement * engagementScores[index]
            scored.append(Scored(index: index, item: item, baseScore: baseScore, relevance: relevance, copies: copyKeys(item)))
        }

        let platformPriority = Dictionary(
            uniqueKeysWithValues: platformOrder.enumerated().map { ($1, $0) }
        )
        var remaining = scored
        var selected: [SearchItem] = []
        selected.reserveCapacity(items.count)
        var selectedCounts: [Platform: Int] = [:]
        var seenCopies = Set<String>()
        var lastPlatform: Platform?
        var consecutiveCount = 0

        while !remaining.isEmpty {
            let qualities = remaining.map { entry -> Double in
                let repeated = entry.copies.contains { seenCopies.contains($0) }
                return entry.relevance - (repeated ? 0.2 : 0)
            }
            let cutoff = (qualities.max() ?? 0) - relevanceWindow
            var nearbyIndexes: [Int] = []
            for (offset, quality) in qualities.enumerated() where quality >= cutoff {
                nearbyIndexes.append(offset)
            }
            let availablePlatforms = Set(nearbyIndexes.map { remaining[$0].item.platform })
            let minSelected = availablePlatforms.map { selectedCounts[$0] ?? 0 }.min() ?? 0

            var bestOffset = nearbyIndexes[0]
            var bestAdjusted = -Double.infinity
            for offset in nearbyIndexes {
                let entry = remaining[offset]
                let repeated = entry.copies.contains { seenCopies.contains($0) }
                let repeatPenalty = repeated ? 0.2 : 0
                let count = selectedCounts[entry.item.platform] ?? 0
                let consecutivePenalty = entry.item.platform == lastPlatform
                    ? diversityConsecutivePenalty * Double(consecutiveCount)
                    : 0
                let overrepresentationPenalty = Double(max(0, count - minSelected)) * diversityOverrepresentationPenalty
                let adjusted = entry.baseScore - repeatPenalty - min(0.2, consecutivePenalty + overrepresentationPenalty)
                if adjusted > bestAdjusted + 1e-12 {
                    bestAdjusted = adjusted
                    bestOffset = offset
                } else if abs(adjusted - bestAdjusted) <= 1e-12 {
                    // tie-break：baseScore → 平台优先级 → 原始下标，全部确定性。
                    let current = remaining[bestOffset]
                    if entry.baseScore > current.baseScore + 1e-12 {
                        bestOffset = offset
                    } else if abs(entry.baseScore - current.baseScore) <= 1e-12 {
                        let leftPriority = platformPriority[entry.item.platform] ?? Int.max
                        let rightPriority = platformPriority[current.item.platform] ?? Int.max
                        if leftPriority < rightPriority
                            || (leftPriority == rightPriority && entry.index < current.index) {
                            bestOffset = offset
                        }
                    }
                }
            }

            let chosen = remaining.remove(at: bestOffset)
            for key in chosen.copies { seenCopies.insert(key) }
            selected.append(chosen.item)
            selectedCounts[chosen.item.platform, default: 0] += 1
            consecutiveCount = chosen.item.platform == lastPlatform ? consecutiveCount + 1 : 1
            lastPlatform = chosen.item.platform
        }
        return selected
    }

    /// 最新优先：时间可解析的从新到旧，无时间的排在最后并保持原相对顺序。
    public static func latest(_ items: [SearchItem]) -> [SearchItem] {
        let indexed = items.enumerated().map { (offset: $0.offset, item: $0.element) }
        let dated = indexed.filter { $0.item.publishedAt != nil }
            .sorted { left, right in
                let leftTime = left.item.publishedAt?.timeIntervalSince1970 ?? 0
                let rightTime = right.item.publishedAt?.timeIntervalSince1970 ?? 0
                if abs(leftTime - rightTime) > 0.5 { return leftTime > rightTime }
                return left.offset < right.offset
            }
        let undated = indexed.filter { $0.item.publishedAt == nil }
        return (dated + undated).map(\.item)
    }

    /// 互动最多：平台内相对分 0.6 + 跨平台实际强度 0.4。
    /// 只用相对分会让「每个平台的第一名」全部并列；只用绝对强度会让
    /// 抖音（百万播放）压过知乎（几千赞）。
    public static func engagement(_ items: [SearchItem]) -> [SearchItem] {
        let relative = platformRelativeEngagement(items)
        let strengths = items.map { interactionStrength($0.metrics) }
        let maxStrength = strengths.max() ?? 0
        let scores = zip(relative, strengths).map { pair -> Double in
            let actual = maxStrength > 0 ? pair.1 / maxStrength : 0
            return pair.0 * 0.6 + actual * 0.4
        }
        return items.enumerated()
            .sorted { left, right in
                if abs(scores[left.offset] - scores[right.offset]) > 1e-12 {
                    return scores[left.offset] > scores[right.offset]
                }
                return left.offset < right.offset
            }
            .map(\.element)
    }

    public static func sort(
        _ items: [SearchItem],
        mode: SearchSortMode,
        keyword: String,
        now: Date,
        platformOrder: [Platform] = Platform.allCases
    ) -> [SearchItem] {
        switch mode {
        case .comprehensive: comprehensive(items, keyword: keyword, now: now, platformOrder: platformOrder)
        case .latest: latest(items)
        case .engagement: engagement(items)
        }
    }
}

// MARK: - 跨平台去重

public enum Deduplication {
    /// 阈值与桌面端一致，并刻意保守：
    /// 标题最短 6 字（完全相同放宽到 4 字）、模糊相似度 0.9、摘要最短 20 字。
    static let minTitleLength = 6
    static let minExactTitleLength = 4
    static let fuzzyThreshold = 0.9
    static let minSnippetLength = 20

    static func normalizedText(_ value: String?) -> String {
        RelevanceText.normalize(value ?? "")
    }

    static func normalizedTitle(_ value: String?) -> String {
        var text = normalizedText(value)
        // 剥掉「附完整文档」「完整版」这类后缀，否则同一条内容在两个平台会因为
        // 一个带后缀另一个不带而漏合并。
        for suffix in ["附完整文档", "附文档", "附资料", "附教程", "完整版", "完整文档"] {
            if text.hasSuffix(suffix) {
                text = String(text.dropLast(suffix.count))
                break
            }
        }
        return text
    }

    /// 编辑距离相似度（1 - 距离 / 较长串长度）。中文按字符算，不是 UTF-16 单元。
    static func similarity(_ left: String, _ right: String) -> Double {
        let a = Array(left)
        let b = Array(right)
        if a.isEmpty || b.isEmpty { return 0 }
        var previous = Array(0...b.count)
        var current = [Int](repeating: 0, count: b.count + 1)
        for i in 1...a.count {
            current[0] = i
            for j in 1...b.count {
                current[j] = a[i - 1] == b[j - 1]
                    ? previous[j - 1]
                    : 1 + min(previous[j - 1], previous[j], current[j - 1])
            }
            swap(&previous, &current)
        }
        return 1 - Double(previous[b.count]) / Double(max(a.count, b.count))
    }

    static func sameAuthor(_ left: String?, _ right: String?) -> Bool {
        let a = normalizedText(left)
        let b = normalizedText(right)
        if a.isEmpty || b.isEmpty { return false }
        if a == b { return true }
        let shorter = a.count <= b.count ? a : b
        let longer = a.count <= b.count ? b : a
        // 「秋芝」与「秋芝2046」：只接受明确的四位数字后缀，不泛化成别名库。
        guard shorter.count >= 2, longer.hasPrefix(shorter) else { return false }
        let suffix = String(longer.dropFirst(shorter.count))
        return suffix.count == 4 && suffix.allSatisfy(\.isNumber)
    }

    static func similarSnippets(_ left: SearchItem, _ right: SearchItem, leftTitle: String, rightTitle: String) -> Bool {
        let a = normalizedText(left.snippet)
        let b = normalizedText(right.snippet)
        guard min(a.count, b.count) >= minSnippetLength else { return false }
        guard a != leftTitle, b != rightTitle else { return false }
        return similarity(a, b) >= 0.88
    }

    static func isDuplicate(_ left: SearchItem, _ right: SearchItem) -> Bool {
        guard left.platform != right.platform else { return false }
        let leftTitle = normalizedTitle(left.title)
        let rightTitle = normalizedTitle(right.title)
        guard min(leftTitle.count, rightTitle.count) >= minExactTitleLength else { return false }
        let same = sameAuthor(left.author, right.author)
        if leftTitle == rightTitle {
            return same || similarSnippets(left, right, leftTitle: leftTitle, rightTitle: rightTitle)
        }
        guard min(leftTitle.count, rightTitle.count) >= minTitleLength else { return false }

        let shorter = leftTitle.count <= rightTitle.count ? leftTitle : rightTitle
        let longer = leftTitle.count <= rightTitle.count ? rightTitle : leftTitle
        let coreContained = shorter.count >= minTitleLength
            && Double(shorter.count) / Double(max(1, longer.count)) >= 0.65
            && longer.contains(shorter)
        let titleSimilarity = similarity(leftTitle, rightTitle)
        if same && (coreContained || titleSimilarity >= 0.86) { return true }
        if titleSimilarity < fuzzyThreshold { return false }
        return same || similarSnippets(left, right, leftTitle: leftTitle, rightTitle: rightTitle)
    }

    static func completenessScore(_ item: SearchItem) -> Double {
        var score = Double(min(normalizedText(item.title).count, 40)) / 40
        if !normalizedText(item.snippet).isEmpty { score += 3 }
        if !normalizedText(item.author).isEmpty { score += 2 }
        if item.publishedAt != nil { score += 1 }
        if item.coverURL != nil { score += 1 }
        let positiveMetrics = item.metrics.values.filter { $0 > 0 }.count
        score += Double(min(positiveMetrics, 4)) * 0.25
        return score
    }

    /// 三条以上合并时要求共享一个标题核心，防止 A~B、B~C 的弱链路把 C 传递进来。
    static func hasCommonTitleAnchor(_ indexes: [Int], _ items: [SearchItem]) -> Bool {
        if indexes.count <= 2 { return true }
        let titles = indexes.map { normalizedTitle(items[$0].title) }
        if Set(titles).count == 1 { return true }
        for anchor in titles where anchor.count >= minTitleLength {
            let allMatch = titles.allSatisfy { candidate in
                if candidate == anchor { return true }
                guard Double(anchor.count) / Double(max(1, candidate.count)) >= 0.65 else { return false }
                return candidate.contains(anchor)
            }
            if allMatch { return true }
        }
        return false
    }

    /// 合并同一内容的跨平台版本，返回保留「更完整那条」的代表，并附带其它来源。
    ///
    /// 返回值里的 ``SearchItem`` 只保留代表来源；组内其它来源通过
    /// ``ResultGroup`` 携带（`groupedSources`）。
    public static func group(
        _ items: [SearchItem],
        platformOrder: [Platform] = Platform.allCases
    ) -> [ResultGroup] {
        guard items.count > 1 else {
            return items.map { ResultGroup(representative: $0, sources: [$0]) }
        }
        var parent = Array(0..<items.count)
        func find(_ index: Int) -> Int {
            var current = index
            while parent[current] != current {
                parent[current] = parent[parent[current]]
                current = parent[current]
            }
            return current
        }
        func members(of root: Int) -> [Int] {
            (0..<items.count).filter { find($0) == root }
        }

        for i in 0..<items.count {
            for j in (i + 1)..<items.count {
                guard isDuplicate(items[i], items[j]) else { continue }
                let leftRoot = find(i)
                let rightRoot = find(j)
                if leftRoot == rightRoot { continue }
                let merged = members(of: leftRoot) + members(of: rightRoot)
                // 同一平台不互并（平台内去重是另一条路径）。
                guard Set(merged.map { items[$0].platform }).count == merged.count else { continue }
                if hasCommonTitleAnchor(merged, items) {
                    parent[rightRoot] = leftRoot
                }
            }
        }

        var groups: [Int: [Int]] = [:]
        for index in 0..<items.count {
            groups[find(index), default: []].append(index)
        }
        let priority = Dictionary(uniqueKeysWithValues: platformOrder.enumerated().map { ($1, $0) })
        var results: [(firstIndex: Int, group: ResultGroup)] = []
        for (_, indexes) in groups {
            let winner = indexes.sorted { left, right in
                let leftScore = completenessScore(items[left])
                let rightScore = completenessScore(items[right])
                if abs(leftScore - rightScore) > 1e-12 { return leftScore > rightScore }
                if items[left].rank != items[right].rank { return items[left].rank < items[right].rank }
                let leftPriority = priority[items[left].platform] ?? Int.max
                let rightPriority = priority[items[right].platform] ?? Int.max
                if leftPriority != rightPriority { return leftPriority < rightPriority }
                return left < right
            }[0]
            let rest = indexes.filter { $0 != winner }.sorted { left, right in
                if items[left].rank != items[right].rank { return items[left].rank < items[right].rank }
                let leftPriority = priority[items[left].platform] ?? Int.max
                let rightPriority = priority[items[right].platform] ?? Int.max
                if leftPriority != rightPriority { return leftPriority < rightPriority }
                return left < right
            }
            let ordered = [winner] + rest
            results.append((indexes.min() ?? winner, ResultGroup(representative: items[winner], sources: ordered.map { items[$0] })))
        }
        return results.sorted { $0.firstIndex < $1.firstIndex }.map(\.group)
    }
}

/// 一组同内容的不同平台版本。
public struct ResultGroup: Identifiable, Sendable, Hashable {
    public let representative: SearchItem
    public let sources: [SearchItem]

    public var id: String { representative.dedupKey }
    /// 跨平台版本数。>1 时卡片要标明，且**不叠加**各来源指标。
    public var sourceCount: Int { sources.count }
    public var isCrossPlatform: Bool { sources.count > 1 }
}

// MARK: - 交错合并

public enum Merging {
    /// 按平台轮流各取一条，跳过重复，直到耗尽。保持各平台内部顺序。
    /// 这样「一个平台先回来」不会让它的结果全挤在前面。
    public static func interleave(
        _ byPlatform: [Platform: [SearchItem]],
        platformOrder: [Platform] = Platform.allCases
    ) -> [SearchItem] {
        var queues = platformOrder.map { byPlatform[$0] ?? [] }
        var merged: [SearchItem] = []
        var seen = Set<String>()
        var progressed = true
        while progressed {
            progressed = false
            for queueIndex in queues.indices {
                while !queues[queueIndex].isEmpty {
                    let item = queues[queueIndex].removeFirst()
                    if seen.insert(item.dedupKey).inserted {
                        merged.append(item)
                        progressed = true
                        break
                    }
                }
            }
        }
        return merged
    }
}
