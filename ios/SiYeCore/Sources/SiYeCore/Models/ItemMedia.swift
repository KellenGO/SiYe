import Foundation

/// 媒体源只使用原平台的图片和播放器。视频地址由平台提供的网页控制。
public extension Platform {
    var imageHosts: [String] {
        switch self {
        case .xhs: ["xhscdn.com"]
        case .douyin: DouyinWebParser.mediaHosts
        case .zhihu: ["zhimg.com", "zhihu.com"]
        case .bilibili: ["hdslb.com", "bilibili.com"]
        }
    }

    /// 接口有时把 CDN 地址写成 http 或省略协议。只请求相同主机上的 HTTPS 资源。
    func imageURL(_ raw: String?) -> URL? {
        guard var value = raw?.trimmingCharacters(in: .whitespacesAndNewlines),
              !value.isEmpty, value.utf8.count <= 8192 else { return nil }
        if value.prefix(7).lowercased() == "http://" {
            value = "https://" + value.dropFirst(7)
        }
        return URLSafety.httpsURL(value, allowedHosts: imageHosts)
    }
}

public extension SearchItem {
    var inlinePlayerURL: URL? {
        guard platform == .bilibili, contentType == .video,
              let identifier = BilibiliVideoID(contentID) else { return nil }
        var components = URLComponents(string: "https://player.bilibili.com/player.html")
        components?.queryItems = [
            identifier.queryItem,
            URLQueryItem(name: "autoplay", value: "0"),
            URLQueryItem(name: "poster", value: "1"),
        ]
        return components?.url
    }
}

struct BilibiliVideoID {
    let queryItem: URLQueryItem

    init?(_ id: String) {
        if id.hasPrefix("BV"), id.count == 12, id.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber) }) {
            queryItem = URLQueryItem(name: "bvid", value: id)
        } else {
            let digits = id.hasPrefix("av") ? String(id.dropFirst(2)) : id
            guard !digits.isEmpty, digits.count <= 20, digits.allSatisfy({ $0.isASCII && $0.isNumber }),
                  let number = UInt64(digits), number > 0 else { return nil }
            queryItem = URLQueryItem(name: "aid", value: String(number))
        }
    }
}
