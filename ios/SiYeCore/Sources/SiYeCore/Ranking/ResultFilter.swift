// 每个来源独立匹配。跨平台合并后，不让某一条代表内容遮住其他平台的命中。
import Foundation

public struct ResultFilter: Sendable {
    public enum Format: String, Sendable, CaseIterable, Identifiable {
        case all, video, text
        public var id: String { rawValue }
        public var label: String {
            switch self {
            case .all: "全部"
            case .video: "视频"
            case .text: "图文"
            }
        }
    }

    private let platform: Platform?
    private let format: Format
    private let required: [String]
    private let excluded: [String]

    public init(platform: Platform? = nil, format: Format = .all, text: String = "", excluding: String = "") {
        self.platform = platform
        self.format = format
        self.required = Self.terms(text)
        self.excluded = Self.terms(excluding)
    }

    public var isActive: Bool { platform != nil || format != .all || !required.isEmpty || !excluded.isEmpty }

    public func matches(_ item: SearchItem, note: String = "", folders: [String] = []) -> Bool {
        if let platform, platform != item.platform { return false }
        if format == .video && item.contentType != .video { return false }
        if format == .text && item.contentType == .video { return false }
        if required.isEmpty && excluded.isEmpty { return true }
        let fields = [item.title, item.snippet, item.author ?? "", item.parentQuestionTitle ?? "", note] + folders
        let text = TextClean.normalizeForMatch(fields.joined(separator: " "))
        return required.allSatisfy { text.contains($0) } && !excluded.contains { text.contains($0) }
    }

    public func apply(to groups: [ResultGroup]) -> [ResultGroup] {
        guard isActive else { return groups }
        return groups.compactMap { group in
            let sources = group.sources.filter { matches($0) }
            guard let first = sources.first else { return nil }
            return ResultGroup(representative: first, sources: sources)
        }
    }

    private static func terms(_ input: String) -> [String] {
        TextClean.normalizeForMatch(input).split(whereSeparator: \.isWhitespace).map(String.init)
    }
}
