// 四野 iOS 核心库 —— 文本清洗与归一化。
//
// 平台返回的标题和摘要到处是 HTML 标签（B站 `<em class="keyword">`）、
// HTML 实体（`&amp;`、`&#39;`）、零宽字符与多余空白。桌面端在
// `aggregate_search/models.py` 的 `clean_title` / `clean_snippet` 里处理过这些，
// 这里把同一套规则搬过来，并补上 iOS 需要的全半角归一。

import Foundation

public enum TextClean {
    /// 平台标题里常见的后缀噪声。桌面端会剥掉「（附完整文档）」之类。
    private static let noiseSuffixes = [
        "（附完整文档）", "(附完整文档)", "【附完整文档】",
        "（完整版）", "(完整版)", "（全文）", "(全文)",
    ]

    private static let tagPattern = try! NSRegularExpression(pattern: "<[^>]+>", options: [])
    private static let entityPattern = try! NSRegularExpression(
        pattern: "&(#[0-9]{1,7}|#[xX][0-9a-fA-F]{1,6}|[a-zA-Z]{2,10});",
        options: []
    )
    private static let whitespacePattern = try! NSRegularExpression(pattern: "\\s+", options: [])
    private static let scriptOrStylePattern = try! NSRegularExpression(
        pattern: "(?is)<(script|style|noscript)[^>]*>.*?</\\1>",
        options: []
    )

    /// 去掉 HTML 标签、解实体、压空白、去零宽字符。**保留原文标点与大小写**。
    public static func plain(_ raw: String?) -> String {
        guard let raw, !raw.isEmpty else { return "" }
        var text = raw
        // B站标题会把关键词包进 <em class="keyword">…</em>；先剥标签再解实体，
        // 否则 `&lt;em&gt;` 这种会把标签当正文显示出来。
        text = replace(tagPattern, in: text, with: "")
        text = decodeEntities(text)
        text = replace(whitespacePattern, in: text, with: " ")
        text = text.replacingOccurrences(of: "\u{200B}", with: "")
            .replacingOccurrences(of: "\u{200C}", with: "")
            .replacingOccurrences(of: "\u{200D}", with: "")
            .replacingOccurrences(of: "\u{FEFF}", with: "")
        return text.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// 与 ``plain`` 类似，但**保留换行**并压缩行内空白。
    ///
    /// 平台正文（小红书 `desc`、抖音 `desc`）用换行分段，`plain` 会把换行压成
    /// 空格导致整段变一行，所以正文要用这个。
    public static func plainPreservingLines(_ raw: String?) -> String {
        guard let raw, !raw.isEmpty else { return "" }
        var text = raw
        text = replace(tagPattern, in: text, with: "")
        text = decodeEntities(text)
        text = text.replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
        text = text.replacingOccurrences(of: "\u{200B}", with: "")
            .replacingOccurrences(of: "\u{200C}", with: "")
            .replacingOccurrences(of: "\u{200D}", with: "")
            .replacingOccurrences(of: "\u{FEFF}", with: "")
            .replacingOccurrences(of: "\u{00A0}", with: " ")
        let lines = text.split(separator: "\n", omittingEmptySubsequences: false).map { line in
            line.replacingOccurrences(of: "\\s+", with: " ", options: .regularExpression)
                .trimmingCharacters(in: .whitespaces)
        }
        // 去掉首尾空行，连续空行压成一个。
        var collapsed: [String] = []
        var previousBlank = false
        for line in lines {
            let blank = line.isEmpty
            if blank && previousBlank { continue }
            collapsed.append(line)
            previousBlank = blank
        }
        return collapsed.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// 标题清洗：在 ``plain`` 之上再去掉尾部噪声后缀。
    public static func title(_ raw: String?) -> String {
        var text = plain(raw)
        for suffix in noiseSuffixes where text.hasSuffix(suffix) {
            text = String(text.dropLast(suffix.count)).trimmingCharacters(in: .whitespacesAndNewlines)
            break
        }
        return text
    }

    /// 摘要清洗：在 ``plain`` 之上把默认占位文案（「暂无简介」「-」）视为空。
    public static func snippet(_ raw: String?) -> String {
        let text = plain(raw)
        let placeholders = ["暂无简介", "暂无描述", "暂无内容", "-", "--", "无"]
        if placeholders.contains(text) { return "" }
        return text
    }

    /// 全角转半角、小写化、压缩空白。用于筛选与排除词的比较。
    ///
    /// 匹配时用户输入「ｄｅｅｐｓｅｅｋ」或「DeepSeek」都该命中「DeepSeek」。
    public static func normalizeForMatch(_ raw: String) -> String {
        var out = String.UnicodeScalarView()
        for scalar in raw.unicodeScalars {
            switch scalar.value {
            case 0xFF01...0xFF5E:
                // 全角 ASCII → 半角
                out.append(UnicodeScalar(scalar.value - 0xFEE0)!)
            case 0x3000:
                out.append(" ")
            default:
                out.append(scalar)
            }
        }
        return String(out).lowercased()
    }

    /// 把 HTML 片段转成纯文本（换行保留为 `\n`）。
    ///
    /// 用于知乎正文之外的少量 HTML 字段（例如问题描述、评论）。**不执行脚本**，
    /// 也不保留任何标签 —— 复杂正文由 ``ReadingHTMLParser`` 处理块级结构。
    public static func htmlToPlain(_ raw: String?) -> String {
        guard let raw, !raw.isEmpty else { return "" }
        var text = raw
        // 先把脚本/样式整段删掉：只剥标签会把 `alert(1)` 这种正文留下来。
        text = replace(scriptOrStylePattern, in: text, with: "")
        // <br>、</p>、</div> 这类块边界换成换行，其它标签直接删掉。
        text = text.replacingOccurrences(
            of: "(?i)<br\\s*/?>|</p>|</div>|</li>|</h[1-6]>",
            with: "\n",
            options: .regularExpression
        )
        text = replace(tagPattern, in: text, with: "")
        text = decodeEntities(text)
        text = text.replacingOccurrences(of: "\u{00A0}", with: " ")
        // 连续空行压成一个，行首尾空白去掉。
        let lines = text.split(separator: "\n", omittingEmptySubsequences: false)
            .map { $0.trimmingCharacters(in: .whitespaces) }
        var collapsed: [String] = []
        var previousBlank = false
        for line in lines {
            let blank = line.isEmpty
            if blank && previousBlank { continue }
            collapsed.append(line)
            previousBlank = blank
        }
        return collapsed.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// 解码常见 HTML 实体与数字实体。
    public static func decodeEntities(_ text: String) -> String {
        guard text.contains("&") else { return text }
        let named: [String: String] = [
            "amp": "&", "lt": "<", "gt": ">", "quot": "\"", "apos": "'",
            "nbsp": " ", "hellip": "…", "mdash": "—", "ndash": "–",
            "ldquo": "“", "rdquo": "”", "lsquo": "‘", "rsquo": "’",
            "middot": "·", "bull": "•", "copy": "©", "reg": "®",
            "times": "×", "divide": "÷", "deg": "°", "laquo": "«", "raquo": "»",
        ]
        let ns = text as NSString
        let matches = entityPattern.matches(in: text, options: [], range: NSRange(location: 0, length: ns.length))
        guard !matches.isEmpty else { return text }
        var out = ""
        var cursor = 0
        for match in matches {
            if match.range.location > cursor {
                out += ns.substring(with: NSRange(location: cursor, length: match.range.location - cursor))
            }
            let body = ns.substring(with: match.range(at: 1))
            if body.hasPrefix("#x") || body.hasPrefix("#X") {
                if let code = UInt32(body.dropFirst(2), radix: 16), let scalar = UnicodeScalar(code) {
                    out.append(Character(scalar))
                } else {
                    out += ns.substring(with: match.range)
                }
            } else if body.hasPrefix("#") {
                if let code = UInt32(body.dropFirst()), let scalar = UnicodeScalar(code) {
                    out.append(Character(scalar))
                } else {
                    out += ns.substring(with: match.range)
                }
            } else if let replacement = named[body.lowercased()] {
                out += replacement
            } else {
                out += ns.substring(with: match.range)
            }
            cursor = match.range.location + match.range.length
        }
        if cursor < ns.length {
            out += ns.substring(with: NSRange(location: cursor, length: ns.length - cursor))
        }
        return out
    }

    private static func replace(_ regex: NSRegularExpression, in text: String, with replacement: String) -> String {
        let range = NSRange(location: 0, length: (text as NSString).length)
        return regex.stringByReplacingMatches(in: text, options: [], range: range, withTemplate: replacement)
    }
}

/// 平台 URL 的安全校验。
///
/// 桌面端有多处教训：`startswith("https://www.bilibili.com")` 会放过
/// `https://www.bilibili.com.evil.net/…`，而 URL 会成为卡片跳转目标和收藏库字段。
/// 这里统一按 host 精确比对或真子域比对，并且只接受 https。
public enum URLSafety {
    public static func httpsURL(_ raw: String?, allowedHosts: [String]) -> URL? {
        guard let raw, let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines) as String?, !trimmed.isEmpty else {
            return nil
        }
        let normalized = trimmed.hasPrefix("//") ? "https:" + trimmed : trimmed
        guard let url = URL(string: normalized), let scheme = url.scheme?.lowercased(), scheme == "https" else {
            return nil
        }
        guard let host = url.host?.lowercased(), !host.isEmpty else { return nil }
        if let port = url.port, port != 443 { return nil }
        if url.user != nil || url.password != nil { return nil }
        for allowed in allowedHosts {
            let candidate = allowed.lowercased()
            if host == candidate || host.hasSuffix("." + candidate) {
                return url
            }
        }
        return nil
    }

    /// 平台公开内容页的主机白名单。搜索结果卡片与收藏里的 URL 只接受这些。
    public static let allowedHosts: [Platform: [String]] = [
        .bilibili: ["bilibili.com", "b23.tv"],
        .zhihu: ["zhihu.com"],
        .xhs: ["xiaohongshu.com"],
        .douyin: ["douyin.com"],
    ]

    public static func contentURL(_ raw: String?, platform: Platform) -> URL? {
        httpsURL(raw, allowedHosts: allowedHosts[platform] ?? [])
    }
}
