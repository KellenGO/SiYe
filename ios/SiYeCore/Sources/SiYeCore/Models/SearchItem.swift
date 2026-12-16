// 四野 iOS 核心库 —— 统一内容模型与文本清洗。
//
// 对应桌面端 `aggregate_search/models.py` 的 `UnifiedSearchResult`，但只保留
// iOS 界面真正消费的字段：桌面端有 AI 引证、空间笔记、远程收藏同步等用途，
// 移动端第一版不做这些，字段多了反而每处解析都要多写一遍。

import Foundation

/// 内容类型。决定卡片角标与「能不能站内阅读」。
public enum ContentType: String, Codable, Sendable, CaseIterable {
    case video
    case note
    case answer
    case article
    case question

    public var displayName: String {
        switch self {
        case .video: "视频"
        case .note: "笔记"
        case .answer: "回答"
        case .article: "文章"
        case .question: "问题"
        }
    }

    /// 能否在站内读正文。
    ///
    /// - 知乎回答/文章、小红书图文笔记：读正文；
    /// - 知乎视频（zvideo）与抖音视频：只有文字介绍与封面，没有播放；
    /// - B站视频：没有可读正文（简介几乎为空），直接走详情面板与原文。
    ///
    /// 注意这里只判断「内容类型」，最终能不能读到还要看平台：B站视频需要
    /// 单独排除，所以 ``supportsInAppReading(platform:)`` 才是完整判断。
    public var supportsInAppReading: Bool {
        switch self {
        case .answer, .article, .note: true
        case .video, .question: false
        }
    }

}

/// 一条归一化后的搜索结果。
///
/// **身份**由 ``dedupKey`` 决定：平台 + 内容 ID。跨平台去重另有一套更保守的
/// 规则（``TitleNormalizer`` + 相似度），不能只靠 ID。
public struct SearchItem: Identifiable, Codable, Sendable, Hashable {
    public var platform: Platform
    public var contentID: String
    public var contentType: ContentType
    public var title: String
    /// 摘要：平台列表里带的正文片段。**不是正文**，正文要另外按需读取。
    public var snippet: String
    public var author: String?
    public var url: String
    public var coverURL: String?
    public var publishedAt: Date?
    public var durationSeconds: Int?
    /// 互动数据。键是 ``MetricKey`` 的 rawValue；缺失的键绝不补零。
    public var metrics: [String: Int]
    /// 平台内的原始名次，用于相关性排序。
    public var rank: Int
    /// 小红书详情页需要的访问令牌（只放在 URL 里，不进日志）。
    public var xsecToken: String?
    /// 知乎：这条回答所属问题的标题与编号。
    public var parentQuestionTitle: String?
    public var parentQuestionID: String?

    public init(
        platform: Platform,
        contentID: String,
        contentType: ContentType,
        title: String,
        snippet: String = "",
        author: String? = nil,
        url: String = "",
        coverURL: String? = nil,
        publishedAt: Date? = nil,
        durationSeconds: Int? = nil,
        metrics: [String: Int] = [:],
        rank: Int = 0,
        xsecToken: String? = nil,
        parentQuestionTitle: String? = nil,
        parentQuestionID: String? = nil
    ) {
        self.platform = platform
        self.contentID = contentID
        self.contentType = contentType
        self.title = title
        self.snippet = snippet
        self.author = author
        self.url = url
        self.coverURL = coverURL
        self.publishedAt = publishedAt
        self.durationSeconds = durationSeconds
        self.metrics = metrics
        self.rank = rank
        self.xsecToken = xsecToken
        self.parentQuestionTitle = parentQuestionTitle
        self.parentQuestionID = parentQuestionID
    }

    mutating func removeAccessParameters() {
        func basePath(_ raw: String) -> String {
            String(raw.prefix { $0 != "?" && $0 != "#" })
        }
        url = basePath(url)
        coverURL = coverURL.map(basePath)
        xsecToken = nil
    }

    public var id: String { dedupKey }

    /// 平台内唯一键。用于「换一批」去重、收藏库主键、历史去重。
    public var dedupKey: String { SearchItem.makeDedupKey(platform: platform, contentID: contentID) }

    /// 结合平台判断：当前这条内容是否值得进阅读页。
    ///
    /// 抖音视频的正文就是 desc（很多是一句话），进阅读页比只弹详情更有用；
    /// B站视频进入阅读页只会得到「不支持」，所以直接走详情。
    public var supportsInAppReading: Bool {
        if contentType.supportsInAppReading { return true }
        return contentType == .video && platform == .douyin
    }

    public static func makeDedupKey(platform: Platform, contentID: String) -> String {
        "\(platform.rawValue):\(contentID)"
    }

    /// 卡片上最先展示的主指标：优先播放/阅读，其次点赞，再次评论。
    public var primaryMetric: (key: MetricKey, value: Int)? {
        for key in [MetricKey.viewCount, .likeCount, .commentCount, .collectCount] {
            if let value = metrics[key.rawValue], value > 0 {
                return (key, value)
            }
        }
        return nil
    }

    /// 有可靠时长时才展示。缺失不推算。
    public var durationText: String? {
        guard let seconds = durationSeconds, seconds > 0 else { return nil }
        return Self.formatDuration(seconds)
    }

    public static func formatDuration(_ seconds: Int) -> String {
        let clamped = max(0, seconds)
        let hours = clamped / 3600
        let minutes = (clamped % 3600) / 60
        let secs = clamped % 60
        if hours > 0 {
            return String(format: "%d:%02d:%02d", hours, minutes, secs)
        }
        return String(format: "%d:%02d", minutes, secs)
    }

    public var publishedText: String? {
        guard let publishedAt else { return nil }
        return RelativeTime.text(from: publishedAt)
    }
}

/// 互动指标键。与桌面端 `UnifiedSearchResult.metrics` 的键名一致，
/// 这样收藏 / 历史的 JSON 备份能互相读懂。
public enum MetricKey: String, Codable, Sendable, CaseIterable {
    case viewCount = "view_count"
    case likeCount = "like_count"
    case commentCount = "comment_count"
    case collectCount = "collect_count"
    case shareCount = "share_count"
    case danmakuCount = "danmaku_count"
    case coinCount = "coin_count"

    public var displayName: String {
        switch self {
        case .viewCount: "播放"
        case .likeCount: "点赞"
        case .commentCount: "评论"
        case .collectCount: "收藏"
        case .shareCount: "分享"
        case .danmakuCount: "弹幕"
        case .coinCount: "投币"
        }
    }

    public var symbolName: String {
        switch self {
        case .viewCount: "play.circle"
        case .likeCount: "hand.thumbsup"
        case .commentCount: "bubble.right"
        case .collectCount: "star"
        case .shareCount: "square.and.arrow.up"
        case .danmakuCount: "text.bubble"
        case .coinCount: "circlebadge"
        }
    }
}

/// 一条真实的指标数值（带「约」标记）。
public struct MetricValue: Sendable, Equatable {
    public let key: MetricKey
    public let value: Int
    /// 平台给的是「1.2万」这类近似值时为 true，界面显示 ≈。
    public let approximate: Bool

    public init(key: MetricKey, value: Int, approximate: Bool = false) {
        self.key = key
        self.value = value
        self.approximate = approximate
    }
}

/// 指标数字的紧凑展示：15.4k / 1.2M / 8.3万。
///
/// 桌面端的约定是 k / M / B 加近似值标记；中文场景用户更习惯「万」「亿」，
/// 这里按中文习惯输出。**缺失值不补零，真实零照常显示 0。**
public enum MetricFormatter {
    public static func compact(_ value: Int) -> String {
        let negative = value < 0
        let magnitude = value.magnitude
        let prefix = negative ? "-" : ""
        switch magnitude {
        case 0..<10_000:
            return prefix + String(magnitude)
        case 10_000..<100_000_000:
            return prefix + trimmed(Double(magnitude) / 10_000) + "万"
        default:
            return prefix + trimmed(Double(magnitude) / 100_000_000) + "亿"
        }
    }

    private static func trimmed(_ value: Double) -> String {
        // 10.0 → 10，10.5 → 10.5，1.05 → 1.1（保留一位小数）
        let rounded = (value * 10).rounded() / 10
        if rounded == rounded.rounded() {
            return String(Int(rounded))
        }
        return String(format: "%.1f", rounded)
    }

    /// 把「1.2万」「3.4k」「1,234」这类文本解析成数字；解析不出来返回 nil。
    /// 平台返回的计数字段类型很不稳定，所以要有一个统一的兜底解析。
    public static func parseCount(_ raw: String?) -> (value: Int, approximate: Bool)? {
        guard var text = raw?.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty else {
            return nil
        }
        text = text.replacingOccurrences(of: ",", with: "")
        text = text.replacingOccurrences(of: "+", with: "")
        var multiplier = 1.0
        let suffixes: [(String, Double)] = [
            ("万", 10_000), ("亿", 100_000_000),
            ("k", 1_000), ("K", 1_000),
            ("m", 1_000_000), ("M", 1_000_000),
        ]
        var approximate = false
        for (suffix, factor) in suffixes where text.hasSuffix(suffix) {
            text = String(text.dropLast(suffix.count))
            multiplier = factor
            approximate = true
            break
        }
        guard let number = Double(text), number.isFinite, number >= 0 else { return nil }
        let scaled = number * multiplier
        guard scaled < Double(Int.max) else { return nil }
        return (Int(scaled.rounded()), approximate)
    }
}

/// 相对时间：刚刚 / 3 分钟前 / 昨天 / 2026-05-01。
///
/// 只用于展示；测试里注入固定 `now` 才能断言，所以参数不依赖 `Date()` 内部状态。
public enum RelativeTime {
    public static func text(from date: Date, now: Date = Date(), locale: Locale = Locale(identifier: "zh_CN")) -> String {
        let interval = now.timeIntervalSince(date)
        // 未来时间（时钟漂移、平台时区问题）不显示「-5 分钟前」。
        guard interval > -60 else {
            return absolute(date, now: now, locale: locale)
        }
        if interval < 60 { return "刚刚" }
        if interval < 3600 { return "\(Int(interval / 60)) 分钟前" }
        if interval < 86_400 { return "\(Int(interval / 3600)) 小时前" }

        let calendar = Calendar(identifier: .gregorian)
        if let yesterday = calendar.date(byAdding: .day, value: -1, to: now),
           calendar.isDate(date, inSameDayAs: yesterday) {
            return "昨天"
        }
        if interval < 86_400 * 7 {
            return "\(Int(interval / 86_400)) 天前"
        }
        return absolute(date, now: now, locale: locale)
    }

    private static func absolute(_ date: Date, now: Date, locale: Locale) -> String {
        let formatter = DateFormatter()
        formatter.locale = locale
        let calendar = Calendar(identifier: .gregorian)
        formatter.dateFormat = calendar.component(.year, from: date) == calendar.component(.year, from: now)
            ? "M月d日"
            : "yyyy年M月d日"
        return formatter.string(from: date)
    }
}
