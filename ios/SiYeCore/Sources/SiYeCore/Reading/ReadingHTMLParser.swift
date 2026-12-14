// 四野 iOS 核心库 —— 站内阅读的正文模型与 HTML 解析。
//
// 只做「可读」这一件事：把平台返回的正文 HTML 拆成结构化块，交给 SwiftUI
// 渲染。**绝不执行脚本、不保留原始 HTML、不把搜索摘要冒充正文。**
//
// 与桌面端 `api/services/reading_content.py` 的边界一致：
// - 只接受段落、标题、引用、代码、列表、图片；
// - 表格、公式、嵌入媒体降级为「去原文查看」的提示块；
// - 付费 / 截断 / 隐藏内容明确标记 `limited`，不假装读全了。

import Foundation

/// 正文块。
public enum ReadingBlock: Sendable, Equatable, Codable {
    case paragraph(String)
    case heading(level: Int, text: String)
    case quote(String)
    case code(String)
    case listItem(ordered: Bool, text: String)
    /// 图片：只保留 HTTPS 可信 CDN 的 URL；拿不到就整块丢弃，不显示裂图。
    case image(url: String, caption: String?)
    /// 无法还原的结构（表格、公式、嵌入视频等），给一句提示。
    case notice(String)

    public var plainText: String {
        switch self {
        case .paragraph(let text), .quote(let text), .code(let text), .heading(_, let text):
            return text
        case .listItem(_, let text):
            return text
        case .image(_, let caption):
            return caption ?? ""
        case .notice(let text):
            return text
        }
    }
}

/// 一篇可站内阅读的内容。
public struct ReadingDetail: Sendable, Equatable, Codable {
    public var item: SearchItem
    public var blocks: [ReadingBlock]
    public var imageURLs: [String]
    public var authorAvatarURL: String?
    public var authorDescription: String?
    /// 平台明确标记为付费 / 截断，或解析发现正文不完整。
    public var limited: Bool
    public var notice: String?
    /// 正文来源：`search`（搜索响应已带正文，零额外请求）或 `detail`（按需读取）。
    public var source: ReadingSource

    public init(
        item: SearchItem,
        blocks: [ReadingBlock],
        imageURLs: [String] = [],
        authorAvatarURL: String? = nil,
        authorDescription: String? = nil,
        limited: Bool = false,
        notice: String? = nil,
        source: ReadingSource = .detail
    ) {
        self.item = item
        self.blocks = blocks
        self.imageURLs = imageURLs
        self.authorAvatarURL = authorAvatarURL
        self.authorDescription = authorDescription
        self.limited = limited
        self.notice = notice
        self.source = source
    }

    /// 给列表 / 收藏用的正文预览（前 200 字），绝不当作正文用。
    public var bodyPreview: String {
        let text = blocks.compactMap { block -> String? in
            switch block {
            case .notice: return nil
            default: return block.plainText
            }
        }.joined(separator: " ")
        return String(text.prefix(200))
    }
}

public enum ReadingSource: String, Sendable, Codable {
    case search
    case detail
}

/// 知乎正文 HTML 解析器。
///
/// 知乎正文来自富文本编辑器，结构是 `<p>`、`<h2>`、`<blockquote>`、`<figure>`、
/// `<pre>`、`<ol>/<ul><li>`，偶尔夹 `<table>`、公式 `<mjx-container>` 和视频。
/// 这里用自带的极简 HTML 扫描器，不用 `NSAttributedString`（它在非 Apple
/// 平台没有，而且解析结果不可测）。
public enum ReadingHTMLParser {
    /// 知乎图片只接受 `pic*.zhimg.com` 这类可信 CDN。
    static let imageHosts = ["zhimg.com", "zhihu.com"]

    public static func parse(_ html: String?) -> (blocks: [ReadingBlock], images: [String], notices: [String], limited: Bool) {
        guard let html, !html.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return ([], [], [], false)
        }
        var blocks: [ReadingBlock] = []
        var images: [String] = []
        var notices: [String] = []
        var limited = false

        let normalized = html.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n")
        let tokens = tokenize(normalized)

        var currentText = ""
        var currentListOrdered: Bool?
        var inBlockquote = false
        var quoteText = ""
        var inCode = false
        var codeText = ""
        var headingLevel: Int?
        var headingText = ""
        var listStack: [(ordered: Bool, depth: Int)] = []
        var figureCaption = ""
        var inFigure = false
        var figureImageIndex: Int?
        var skipDepth = 0 // script/style 内部
        /// 遇到表格、嵌入媒体、公式后跳过其内部文本：这些结构在纯文本里只会
        /// 变成一串无意义的数字/字母（表格单元格），已经用 notice 提示去原文看。
        var unsupportedDepth = 0

        func flushText() {
            let cleaned = cleanInline(currentText)
            currentText = ""
            guard !cleaned.isEmpty else { return }
            if inBlockquote {
                quoteText += (quoteText.isEmpty ? "" : "\n") + cleaned
            } else if headingLevel != nil {
                headingText += cleaned
            } else if inCode {
                codeText += (codeText.isEmpty ? "" : "\n") + cleaned
            } else {
                blocks.append(.paragraph(cleaned))
            }
        }

        func flushListIfNeeded() {
            if !listStack.isEmpty {
                listStack.removeAll()
            }
        }

        for token in tokens {
            switch token {
            case .startTag(let name, let attributes):
                switch name {
                case "script", "style", "noscript":
                    skipDepth += 1
                case "table", "iframe", "video", "audio", "embed", "object", "mjx-container":
                    guard skipDepth == 0 else { break }
                    if unsupportedDepth == 0 {
                        flushText()
                        if name == "table" {
                            blocks.append(.notice("表格内容请前往知乎原文查看"))
                        } else if name == "mjx-container" {
                            blocks.append(.notice("公式请前往知乎原文查看"))
                        } else {
                            blocks.append(.notice("嵌入的媒体内容请前往知乎原文查看"))
                        }
                    }
                    unsupportedDepth += 1
                case "p", "div":
                    if skipDepth == 0 && unsupportedDepth == 0 {
                        flushText()
                        if !inBlockquote && headingLevel == nil && !inCode { flushListIfNeeded() }
                    }
                case "h1", "h2", "h3", "h4", "h5", "h6":
                    guard skipDepth == 0, unsupportedDepth == 0 else { break }
                    flushText()
                    headingLevel = Int(name.dropFirst()) ?? 2
                case "blockquote":
                    guard skipDepth == 0, unsupportedDepth == 0 else { break }
                    flushText()
                    inBlockquote = true
                case "pre":
                    guard skipDepth == 0, unsupportedDepth == 0 else { break }
                    flushText()
                    inCode = true
                case "ol", "ul":
                    guard skipDepth == 0, unsupportedDepth == 0 else { break }
                    flushText()
                    listStack.append((ordered: name == "ol", depth: listStack.count))
                case "li":
                    guard skipDepth == 0, unsupportedDepth == 0 else { break }
                    flushText()
                case "br":
                    break
                case "img":
                    guard skipDepth == 0, unsupportedDepth == 0 else { break }
                    if let source = attributes["data-original"] ?? attributes["src"] ?? attributes["data-actualsrc"],
                       let url = URLSafety.httpsURL(source, allowedHosts: imageHosts)?.absoluteString {
                        if !images.contains(url) { images.append(url) }
                        if inFigure {
                            // 图片在 <figure> 里：先记下位置，等 </figure> 拿到
                            // figcaption 后再补说明。
                            blocks.append(.image(url: url, caption: nil))
                            if figureImageIndex == nil { figureImageIndex = blocks.count - 1 }
                        } else {
                            flushText()
                            blocks.append(.image(url: url, caption: nil))
                        }
                    }
                case "figure":
                    guard skipDepth == 0, unsupportedDepth == 0 else { break }
                    flushText()
                    inFigure = true
                    figureCaption = ""
                    figureImageIndex = nil
                case "figcaption":
                    guard skipDepth == 0, unsupportedDepth == 0 else { break }
                    figureCaption = ""
                default:
                    break
                }
            case .endTag(let name):
                switch name {
                case "script", "style", "noscript":
                    skipDepth = max(0, skipDepth - 1)
                case "table", "iframe", "video", "audio", "embed", "object", "mjx-container":
                    if unsupportedDepth > 0 { unsupportedDepth -= 1 }
                case "p", "div":
                    if skipDepth == 0, unsupportedDepth == 0 {
                        flushText()
                    }
                case "h1", "h2", "h3", "h4", "h5", "h6":
                    guard skipDepth == 0, unsupportedDepth == 0 else { break }
                    flushText()
                    let text = headingText.trimmingCharacters(in: .whitespacesAndNewlines)
                    headingText = ""
                    let level = headingLevel ?? 2
                    headingLevel = nil
                    if !text.isEmpty {
                        blocks.append(.heading(level: level, text: text))
                    }
                case "blockquote":
                    guard skipDepth == 0, unsupportedDepth == 0 else { break }
                    flushText()
                    let text = quoteText.trimmingCharacters(in: .whitespacesAndNewlines)
                    quoteText = ""
                    inBlockquote = false
                    if !text.isEmpty {
                        blocks.append(.quote(text))
                    }
                case "pre":
                    guard skipDepth == 0, unsupportedDepth == 0 else { break }
                    flushText()
                    let text = codeText.trimmingCharacters(in: .whitespacesAndNewlines)
                    codeText = ""
                    inCode = false
                    if !text.isEmpty {
                        blocks.append(.code(text))
                    }
                case "ol", "ul":
                    if !listStack.isEmpty { listStack.removeLast() }
                case "li":
                    guard skipDepth == 0, unsupportedDepth == 0 else { break }
                    let ordered = listStack.last?.ordered ?? false
                    let cleaned = cleanInline(currentText)
                    currentText = ""
                    if !cleaned.isEmpty {
                        blocks.append(.listItem(ordered: ordered, text: cleaned))
                    }
                case "figure":
                    guard skipDepth == 0, unsupportedDepth == 0 else { break }
                    inFigure = false
                    let caption = cleanInline(figureCaption).trimmingCharacters(in: .whitespacesAndNewlines)
                    if !caption.isEmpty, let index = figureImageIndex, index < blocks.count,
                       case .image(let url, _) = blocks[index] {
                        blocks[index] = .image(url: url, caption: caption)
                    }
                    figureCaption = ""
                    figureImageIndex = nil
                default:
                    break
                }
            case .text(let raw):
                guard skipDepth == 0, unsupportedDepth == 0 else { break }
                let decoded = TextClean.decodeEntities(raw)
                if inFigure {
                    if !decoded.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                        figureCaption += decoded
                    }
                } else {
                    currentText += decoded
                }
            }
        }
        flushText()
        if inBlockquote {
            let text = quoteText.trimmingCharacters(in: .whitespacesAndNewlines)
            if !text.isEmpty { blocks.append(.quote(text)) }
        }
        if inCode {
            let text = codeText.trimmingCharacters(in: .whitespacesAndNewlines)
            if !text.isEmpty { blocks.append(.code(text)) }
        }

        // 付费 / 截断标记。
        let lowered = html.lowercased()
        for marker in ["付费内容", "盐选", "已截断", "内容已被折叠", "仅自己可见", "已删除"] where lowered.contains(marker) {
            limited = true
            notices.append("知乎标记该内容可能不完整，请以原文为准")
            break
        }
        blocks = mergeBlocks(blocks)
        return (blocks, images, notices, limited)
    }

    /// 合并相邻的零碎段落，避免每个 `<span>` 断行都变成一个独立段落。
    static func mergeBlocks(_ blocks: [ReadingBlock]) -> [ReadingBlock] {
        var out: [ReadingBlock] = []
        for block in blocks {
            if case .paragraph(let text) = block, case .paragraph(let previous) = out.last {
                out[out.count - 1] = .paragraph(previous + "\n" + text)
            } else {
                out.append(block)
            }
        }
        return out
    }

    static func cleanInline(_ text: String) -> String {
        var value = text.replacingOccurrences(of: "\u{00A0}", with: " ")
        value = value.replacingOccurrences(of: "\u{200B}", with: "")
        let lines = value.split(separator: "\n", omittingEmptySubsequences: false).map { line in
            line.trimmingCharacters(in: .whitespaces).replacingOccurrences(of: "  +", with: " ", options: .regularExpression)
        }
        return lines.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
    }

    // MARK: 极简 HTML 扫描

    enum Token {
        case startTag(String, [String: String])
        case endTag(String)
        case text(String)
    }

    static func tokenize(_ html: String) -> [Token] {
        var tokens: [Token] = []
        let characters = Array(html)
        var index = 0
        var textBuffer = ""

        func flushText() {
            if !textBuffer.isEmpty {
                tokens.append(.text(textBuffer))
                textBuffer = ""
            }
        }

        while index < characters.count {
            let character = characters[index]
            if character == "<", index + 1 < characters.count {
                let next = characters[index + 1]
                if next == "!" {
                    // 注释 / DOCTYPE / CDATA：跳到最近的 `>`
                    flushText()
                    index += 2
                    while index < characters.count, characters[index] != ">" { index += 1 }
                    index += 1
                    continue
                }
                if next == "/" {
                    // 结束标签
                    var cursor = index + 2
                    var name = ""
                    while cursor < characters.count, characters[cursor] != ">" {
                        if characters[cursor].isWhitespace { break }
                        name.append(characters[cursor])
                        cursor += 1
                    }
                    while cursor < characters.count, characters[cursor] != ">" { cursor += 1 }
                    flushText()
                    tokens.append(.endTag(name.lowercased()))
                    index = cursor + 1
                    continue
                }
                if next.isLetter {
                    // 开始标签：解析名字与属性
                    var cursor = index + 1
                    var name = ""
                    while cursor < characters.count {
                        let c = characters[cursor]
                        if c.isLetter || c.isNumber || c == "-" || c == ":" {
                            name.append(c)
                            cursor += 1
                        } else {
                            break
                        }
                    }
                    var attributes: [String: String] = [:]
                    var selfClosing = false
                    while cursor < characters.count, characters[cursor] != ">" {
                        let c = characters[cursor]
                        if c.isWhitespace { cursor += 1; continue }
                        if c == "/" {
                            selfClosing = true
                            cursor += 1
                            continue
                        }
                        var key = ""
                        while cursor < characters.count {
                            let kc = characters[cursor]
                            if kc == "=" || kc == ">" || kc.isWhitespace || kc == "/" { break }
                            key.append(kc)
                            cursor += 1
                        }
                        while cursor < characters.count, characters[cursor].isWhitespace { cursor += 1 }
                        var value = ""
                        if cursor < characters.count, characters[cursor] == "=" {
                            cursor += 1
                            while cursor < characters.count, characters[cursor].isWhitespace { cursor += 1 }
                            if cursor < characters.count, characters[cursor] == "\"" || characters[cursor] == "'" {
                                let quote = characters[cursor]
                                cursor += 1
                                while cursor < characters.count, characters[cursor] != quote {
                                    value.append(characters[cursor])
                                    cursor += 1
                                }
                                cursor += 1
                            } else {
                                while cursor < characters.count, !characters[cursor].isWhitespace, characters[cursor] != ">" {
                                    value.append(characters[cursor])
                                    cursor += 1
                                }
                            }
                        }
                        if !key.isEmpty {
                            attributes[key.lowercased()] = TextClean.decodeEntities(value)
                        }
                    }
                    flushText()
                    let lowerName = name.lowercased()
                    if !selfClosing || ["img", "br", "hr", "input", "meta", "link", "source"].contains(lowerName) {
                        tokens.append(.startTag(lowerName, attributes))
                        if ["img", "br", "hr", "input", "meta", "link", "source"].contains(lowerName) {
                            tokens.append(.endTag(lowerName))
                        }
                    } else {
                        tokens.append(.startTag(lowerName, attributes))
                        tokens.append(.endTag(lowerName))
                    }
                    index = cursor + 1
                    continue
                }
            }
            textBuffer.append(character)
            index += 1
        }
        flushText()
        return tokens
    }
}
