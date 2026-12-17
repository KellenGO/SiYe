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

/// 搜索结果里的 /search_result/{id} 是桌面搜索路由，手机网页不一定支持。
/// 两个入口都由同一篇笔记生成，临时访问参数仅随站内导航使用。
public struct XHSVideoPages: Equatable, Sendable {
    public let id: String
    public let desktop: URL
    public let mobile: URL

    public init?(_ item: SearchItem) {
        let id = item.contentID.lowercased()
        guard item.platform == .xhs, item.contentType == .video,
              id.utf8.count == 24, id.allSatisfy({ $0.isASCII && $0.isHexDigit }),
              let url = URLSafety.contentURL(item.url, platform: .xhs),
              ["www.xiaohongshu.com", "xiaohongshu.com"].contains(url.host?.lowercased() ?? ""),
              var parts = URLComponents(url: url, resolvingAgainstBaseURL: false),
              ["/search_result/", "/explore/", "/discovery/item/"].contains(where: {
                  let path = parts.percentEncodedPath.lowercased()
                  return path == $0 + id || path == $0 + id + "/"
              }) else { return nil }

        parts.fragment = nil
        let access = (parts.percentEncodedQueryItems ?? []).filter {
            ($0.name == "xsec_token" || $0.name == "xsec_source") && $0.value?.isEmpty == false
        }
        parts.percentEncodedQueryItems = access.isEmpty ? nil : access
        parts.path = "/explore/" + id
        guard let desktop = parts.url else { return nil }
        parts.path = "/discovery/item/" + id
        guard let mobile = parts.url else { return nil }
        self.id = id
        self.desktop = desktop
        self.mobile = mobile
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
