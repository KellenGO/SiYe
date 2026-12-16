import XCTest
import UIKit
import SiYeCore
@testable import SiYe

private actor PhotoTransport: HTTPTransport {
    let bytes: Data
    var requests = [[String: String]]()

    init(bytes: Data) { self.bytes = bytes }

    func send(method: String, url: URL, headers: [String: String], body: Data?, timeoutSeconds: TimeInterval) async throws -> HTTPResponse {
        requests.append(headers)
        return HTTPResponse(status: 200, body: bytes, url: url)
    }
}

@MainActor
final class PhotoStoreTests: XCTestCase {
    func testThumbnailRetainsAspectDoesNotForwardSessionAndClearsOnLogout() async throws {
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        let renderer = UIGraphicsImageRenderer(size: CGSize(width: 1440, height: 810), format: format)
        let bytes = renderer.pngData { context in
            UIColor.systemIndigo.setFill()
            context.fill(CGRect(x: 0, y: 0, width: 1440, height: 810))
        }
        let transport = PhotoTransport(bytes: bytes)
        let cache = PhotoStore(transport: transport)
        let url = try XCTUnwrap(URL(string: "https://i1.hdslb.com/test.jpg"))
        let first = try await cache.photo(url, platform: .bilibili, size: .cover)
        XCTAssertEqual(first.size.width, 720, accuracy: 2)
        XCTAssertEqual(first.size.height, 405, accuracy: 2)
        _ = try await cache.photo(url, platform: .bilibili, size: .cover)
        let full = try await cache.photo(url, platform: .bilibili, size: .article)
        XCTAssertEqual(full.size.width, 1440)
        cache.clear()
        _ = try await cache.photo(url, platform: .bilibili, size: .cover)
        do {
            _ = try await cache.photo(url, platform: .xhs, size: .cover)
            XCTFail("不可发出跨平台图片请求")
        } catch let failure as PlatformError { XCTAssertEqual(failure.kind, .unsupported) }
        let requests = await transport.requests
        XCTAssertEqual(requests.count, 3)
        XCTAssertTrue(requests.allSatisfy { $0["Cookie"] == nil && $0["Referer"] == Platform.bilibili.homeURL?.absoluteString })
    }
}
