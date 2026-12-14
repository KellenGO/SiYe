// 测试公共设施：fixture 读取与假传输层。

import Foundation
import XCTest
@testable import SiYeCore

enum Fixtures {
    /// 取 `Tests/SiYeCoreTests/Fixtures/<name>`。
    static func url(_ name: String) throws -> URL {
        guard let url = Bundle.module.url(forResource: name, withExtension: nil, subdirectory: "Fixtures") else {
            throw NSError(domain: "Fixtures", code: 1, userInfo: [NSLocalizedDescriptionKey: "missing fixture \(name)"])
        }
        return url
    }

    static func data(_ name: String) throws -> Data {
        try Data(contentsOf: url(name))
    }

    static func json(_ name: String) throws -> [String: Any] {
        guard let object = try JSONSerialization.jsonObject(with: data(name)) as? [String: Any] else {
            throw NSError(domain: "Fixtures", code: 2, userInfo: [NSLocalizedDescriptionKey: "fixture \(name) is not an object"])
        }
        return object
    }
}

/// 可编排的假传输：按 URL 匹配给响应，并记录全部请求（用于断言签名与 Cookie）。
final class FakeTransport: HTTPTransport, @unchecked Sendable {
    struct Recording: Sendable {
        let method: String
        let url: URL
        let headers: [String: String]
        let body: Data?
    }

    private struct Route {
        let match: @Sendable (URL) -> Bool
        let respond: @Sendable (URL, [String: String]) throws -> HTTPResponse
    }

    private let queue = DispatchQueue(label: "com.siye.test.fake-transport")
    private var routes: [Route] = []
    private var recorded: [Recording] = []
    private var failure: (any Error)?

    /// 自定义匹配与响应。`respond` 允许抛错，用来模拟传输层失败。
    func enqueue(
        match: @Sendable @escaping (URL) -> Bool,
        respond: @Sendable @escaping (URL, [String: String]) throws -> HTTPResponse
    ) {
        queue.sync { routes.append(Route(match: match, respond: respond)) }
    }

    /// 按 URL 字符串包含关系匹配。
    func enqueue(pathContains fragment: String, status: Int = 200, body: Data, headers: [String: String] = [:]) {
        enqueue(match: { $0.path.contains(fragment) || $0.absoluteString.contains(fragment) }) { url, _ in
            HTTPResponse(status: status, body: body, headers: headers, url: url)
        }
    }

    func enqueue(pathContains fragment: String, status: Int, text: String) {
        enqueue(pathContains: fragment, status: status, body: Data(text.utf8))
    }

    /// 按 URL 字符串包含关系匹配，自定义响应（允许抛错模拟传输失败）。
    func enqueue(
        pathContains fragment: String,
        respond: @Sendable @escaping (URL, [String: String]) throws -> HTTPResponse
    ) {
        enqueue(match: { $0.path.contains(fragment) || $0.absoluteString.contains(fragment) }, respond: respond)
    }
    func failAll(with error: any Error) {
        queue.sync { failure = error }
    }

    var requests: [Recording] {
        queue.sync { recorded }
    }

    func send(
        method: String,
        url: URL,
        headers: [String: String],
        body: Data?,
        timeoutSeconds: TimeInterval
    ) async throws -> HTTPResponse {
        let snapshot: (failure: (any Error)?, routes: [Route]) = queue.sync {
            recorded.append(Recording(method: method, url: url, headers: headers, body: body))
            return (failure, routes)
        }
        if let failure = snapshot.failure { throw failure }
        for route in snapshot.routes where route.match(url) {
            return try route.respond(url, headers)
        }
        // 没编排的请求默认 404，测试会明确失败而不是静默拿到错数据。
        return HTTPResponse(status: 404, body: Data(), url: url)
    }
}

func makeItem(
    _ platform: Platform = .bilibili,
    id: String = "1",
    title: String,
    snippet: String = "",
    author: String? = nil,
    url: String = "https://example.com",
    cover: String? = nil,
    published: Date? = nil,
    metrics: [String: Int] = [:],
    rank: Int = 0,
    type: ContentType = .video
) -> SearchItem {
    SearchItem(
        platform: platform,
        contentID: id,
        contentType: type,
        title: title,
        snippet: snippet,
        author: author,
        url: url,
        coverURL: cover,
        publishedAt: published,
        metrics: metrics,
        rank: rank
    )
}
