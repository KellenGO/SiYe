import SwiftUI
import UIKit
import SiYeCore

/// 缩略图与正文分别缓存。请求复用无 Cookie 的传输层，退出账号后丢弃迟到的结果。
@MainActor
final class PhotoStore {
    enum Size: Int { case avatar = 120, cover = 720, article = 2400 }
    private let transport: any HTTPTransport
    private let cache = NSCache<NSString, UIImage>()
    private var generation = UUID()

    init(transport: any HTTPTransport) {
        self.transport = transport
        cache.totalCostLimit = 48 * 1024 * 1024
        cache.countLimit = 90
    }

    func clear() {
        generation = UUID()
        cache.removeAllObjects()
    }

    func photo(_ url: URL, platform: Platform, size: Size) async throws -> UIImage {
        try Task.checkCancellation()
        guard platform.imageURL(url.absoluteString) == url else { throw PlatformError(.unsupported) }
        let key = "\(size.rawValue):\(url.absoluteString)" as NSString
        if let cached = cache.object(forKey: key) { return cached }
        let current = generation
        var headers = ["Accept": "image/avif,image/webp,image/*"]
        headers["Referer"] = platform.homeURL?.absoluteString
        let response = try await transport.get(url, headers: headers, timeoutSeconds: 15)
        try Task.checkCancellation()
        guard current == generation else { throw CancellationError() }
        guard (200...299).contains(response.status), response.body.count <= 16 * 1024 * 1024 else {
            throw PlatformError(.network)
        }
        let bytes = response.body
        let limit = CGFloat(size.rawValue)
        let decoded = await Task.detached(priority: .userInitiated) { () -> UIImage? in
            guard let source = UIImage(data: bytes) else { return nil }
            let longest = max(source.size.width, source.size.height)
            guard longest > 0, longest <= 32768 else { return nil }
            if longest <= limit { return source }
            let scale = limit / longest
            return source.preparingThumbnail(of: CGSize(width: max(1, source.size.width * scale),
                                                        height: max(1, source.size.height * scale)))
        }.value
        try Task.checkCancellation()
        guard current == generation else { throw CancellationError() }
        guard let image = decoded else { throw PlatformError(.parse) }
        let cost = Int(image.size.width * image.size.height * 4)
        cache.setObject(image, forKey: key, cost: cost)
        return image
    }
}

struct ItemPhoto<Content: View>: View {
    @EnvironmentObject private var model: AppModel
    let url: URL
    let platform: Platform
    let size: PhotoStore.Size
    @ViewBuilder let content: (AsyncImagePhase) -> Content
    @State private var phase: AsyncImagePhase = .empty
    @State private var requested: URL?

    var body: some View {
        content(requested == url ? phase : .empty)
            .task(id: url) {
                requested = url
                phase = .empty
                do {
                    let image = try await model.photos.photo(url, platform: platform, size: size)
                    try Task.checkCancellation()
                    phase = .success(Image(uiImage: image))
                } catch {
                    if !Task.isCancelled { phase = .failure(error) }
                }
            }
    }
}
