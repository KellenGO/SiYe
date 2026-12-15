// 四野 iOS 核心库 —— HTTP 传输层。
//
// 平台适配器只依赖 ``HTTPTransport`` 协议，不直接碰 URLSession：
// 1. 测试里可以注入假响应，把「签名对不对、解析对不对」与网络解耦；
// 2. 真实实现能统一加超时、重试、Cookie 注入和脱敏；、
// 3. iOS 的 `URLSession` 与 Windows 上的 `FoundationNetworking` 都满足协议。
//
// 纪律：错误文案只带失败原因与 HTTP 状态码，绝不把 Cookie、URL query
// 或响应体透传给调用方。

import Foundation

public struct HTTPResponse: Sendable {
    public let status: Int
    public let body: Data
    public let headers: [String: String]
    /// 最终请求的 URL（跟随重定向之后）。只用于内部判断，不写日志。
    public let url: URL?

    public init(status: Int, body: Data, headers: [String: String] = [:], url: URL? = nil) {
        self.status = status
        self.body = body
        self.headers = headers
        self.url = url
    }

    public var text: String { String(decoding: body, as: UTF8.self) }
}

/// 平台取数用的传输接口。GET 为主，个别接口需要 POST（B站/抖音的提交类请求不用，
/// 但知乎与部分搜索端点可能改用 POST，所以保留方法参数）。
public protocol HTTPTransport: Sendable {
    func send(
        method: String,
        url: URL,
        headers: [String: String],
        body: Data?,
        timeoutSeconds: TimeInterval
    ) async throws -> HTTPResponse
}

public extension HTTPTransport {
    func get(_ url: URL, headers: [String: String] = [:], timeoutSeconds: TimeInterval = 20) async throws -> HTTPResponse {
        try await send(method: "GET", url: url, headers: headers, body: nil, timeoutSeconds: timeoutSeconds)
    }

    func post(_ url: URL, headers: [String: String] = [:], body: Data, timeoutSeconds: TimeInterval = 20) async throws -> HTTPResponse {
        try await send(method: "POST", url: url, headers: headers, body: body, timeoutSeconds: timeoutSeconds)
    }
}

/// 网络层抛出的错误。调用方一律翻译成 ``PlatformError(.network)``。
public enum TransportError: Error, Sendable {
    case timedOut
    case offline
    case tls
    case cancelled
    case invalidURL
    case other(String)
}

#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// 接口请求可能包含本机登录信息。拒绝跨域、降级和带 URL 凭据的跳转。
final class APIRequestPolicy: NSObject, URLSessionTaskDelegate {
    static func permits(_ url: URL) -> Bool {
        url.scheme?.lowercased() == "https" && url.host?.isEmpty == false &&
            url.user == nil && url.password == nil && (url.port ?? 443) == 443
    }

    static func permitsRedirect(from: URL?, to: URL?) -> Bool {
        guard let from, let to, permits(from), permits(to) else { return false }
        return from.host?.lowercased() == to.host?.lowercased()
    }

    func urlSession(
        _ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest, completionHandler: @escaping @Sendable (URLRequest?) -> Void
    ) {
        let allowed = Self.permitsRedirect(from: task.originalRequest?.url, to: request.url)
        completionHandler(allowed ? request : nil)
    }
}

/// 基于 `URLSession` 的真实传输实现。
///
/// 移动网络下超时、断网、TLS 失败远比桌面常见，所以这里把 `URLError` 的
/// 常见分支显式映射成 ``TransportError``，让上层能区分「网络失败」与「平台拒绝」。
public final class URLSessionTransport: HTTPTransport, @unchecked Sendable {
    private let session: URLSession

    public init(configuration: URLSessionConfiguration = .ephemeral) {
        let config = configuration
        config.timeoutIntervalForRequest = 20
        config.timeoutIntervalForResource = 40
        config.httpCookieAcceptPolicy = .never
        config.httpShouldSetCookies = false
        config.httpCookieStorage = nil
        config.requestCachePolicy = .reloadIgnoringLocalCacheData
        config.urlCache = nil
        config.urlCredentialStorage = nil
        self.session = URLSession(configuration: config, delegate: APIRequestPolicy(), delegateQueue: nil)
    }

    public func send(
        method: String,
        url: URL,
        headers: [String: String],
        body: Data?,
        timeoutSeconds: TimeInterval
    ) async throws -> HTTPResponse {
        guard APIRequestPolicy.permits(url) else { throw TransportError.invalidURL }
        var request = URLRequest(url: url)
        request.httpShouldHandleCookies = false
        request.httpMethod = method
        request.timeoutInterval = timeoutSeconds
        request.httpBody = body
        // 平台都要求浏览器 UA；调用方没给时不伪造一个具体版本。
        request.setValue("Mozilla/5.0 (iPhone; CPU iPhone OS 27_0 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/27.0 Mobile/15E148 Safari/604.1", forHTTPHeaderField: "User-Agent")
        request.setValue("zh-CN,zh;q=0.9,en;q=0.8", forHTTPHeaderField: "Accept-Language")
        for (key, value) in headers {
            request.setValue(value, forHTTPHeaderField: key)
        }

        do {
            let (data, response) = try await session.data(for: request)
            guard let http = response as? HTTPURLResponse else {
                throw TransportError.other("non-http-response")
            }
            var normalizedHeaders: [String: String] = [:]
            for (key, value) in http.allHeaderFields {
                normalizedHeaders[String(describing: key).lowercased()] = String(describing: value)
            }
            return HTTPResponse(status: http.statusCode, body: data, headers: normalizedHeaders, url: http.url)
        } catch let error as URLError {
            switch error.code {
            case .timedOut: throw TransportError.timedOut
            case .notConnectedToInternet, .networkConnectionLost, .dataNotAllowed, .internationalRoamingOff:
                throw TransportError.offline
            case .cancelled: throw TransportError.cancelled
            case .secureConnectionFailed, .serverCertificateUntrusted, .serverCertificateHasBadDate,
                 .serverCertificateNotYetValid, .serverCertificateHasUnknownRoot, .clientCertificateRejected:
                throw TransportError.tls
            default:
                throw TransportError.other("urlerror-\(error.code.rawValue)")
            }
        } catch is CancellationError {
            throw TransportError.cancelled
        } catch {
            throw TransportError.other("transport")
        }
    }
}

/// 把传输层错误统一成 ``PlatformError``。
public enum TransportFailure {
    public static func platformError(_ error: any Error) -> PlatformError {
        if let platform = error as? PlatformError { return platform }
        if let transport = error as? TransportError {
            switch transport {
            case .cancelled: return PlatformError(.cancelled)
            case .timedOut, .offline, .tls: return PlatformError(.network)
            case .invalidURL, .other: return PlatformError(.network)
            }
        }
        if error is CancellationError { return PlatformError(.cancelled) }
        return PlatformError(.network)
    }
}

/// 轻量 JSON 读取helper。平台响应字段类型极不稳定（数字与字符串混用），
/// 到处写 `as? Int` 会漏掉一半数据，所以统一收在这里。
public enum JSONValue {
    public static func object(_ value: Any?) -> [String: Any]? {
        value as? [String: Any]
    }

    public static func array(_ value: Any?) -> [Any]? {
        value as? [Any]
    }

    public static func string(_ value: Any?) -> String? {
        switch value {
        case let text as String:
            return text
        case let number as NSNumber:
            // 注意：JSON 里的 bool 也是 NSNumber，调用方按需先排除。
            return number.stringValue
        default:
            return nil
        }
    }

    public static func int(_ value: Any?) -> Int? {
        switch value {
        case let number as NSNumber:
            return number.intValue
        case let text as String:
            let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
            if let direct = Int(trimmed) { return direct }
            if let parsed = MetricFormatter.parseCount(trimmed) { return parsed.value }
            return nil
        case let double as Double:
            guard double.isFinite, double >= Double(Int.min), double < Double(Int.max) else { return nil }
            return Int(double)
        default:
            return nil
        }
    }

    public static func double(_ value: Any?) -> Double? {
        switch value {
        case let number as NSNumber:
            return number.doubleValue
        case let text as String:
            return Double(text.trimmingCharacters(in: .whitespacesAndNewlines))
        default:
            return nil
        }
    }

    public static func bool(_ value: Any?) -> Bool? {
        switch value {
        case let flag as Bool:
            return flag
        case let number as NSNumber:
            return number.boolValue
        case let text as String:
            switch text.lowercased() {
            case "true", "1": return true
            case "false", "0": return false
            default: return nil
            }
        default:
            return nil
        }
    }

    /// 从多个候选键里取第一个非空字符串。
    public static func firstString(_ dict: [String: Any], _ keys: String...) -> String? {
        for key in keys {
            if let value = string(dict[key]), !value.isEmpty {
                return value
            }
        }
        return nil
    }

    /// 时间戳：秒或毫秒都接受（大于 1e12 视为毫秒）。
    public static func date(_ value: Any?) -> Date? {
        guard let raw = double(value), raw > 0 else { return nil }
        let seconds = raw > 1_000_000_000_000 ? raw / 1000 : raw
        guard seconds.isFinite, seconds > 946_684_800, seconds < 253_402_300_800 else { return nil }
        return Date(timeIntervalSince1970: seconds)
    }

    /// 从多个候选键里取第一个合法整数（可指定负数是否有效）。
    public static func firstInt(_ dict: [String: Any], _ keys: String..., nonNegative: Bool = true) -> Int? {
        for key in keys {
            if let value = int(dict[key]) {
                if nonNegative && value < 0 { continue }
                return value
            }
        }
        return nil
    }

    public static func jsonObject(from data: Data) throws -> [String: Any] {
        guard let object = try? JSONSerialization.jsonObject(with: data, options: [.fragmentsAllowed]) as? [String: Any] else {
            throw PlatformError(.parse, "平台返回的数据格式错误")
        }
        return object
    }

    /// 支持 `RENDER_DATA` 这种 URL 编码的 JSON。
    public static func jsonObject(fromMaybeEncoded text: String) -> [String: Any]? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.hasPrefix("{") {
            if let data = trimmed.data(using: .utf8),
               let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
                return object
            }
            return nil
        }
        guard let decoded = trimmed.removingPercentEncoding,
              let data = decoded.data(using: .utf8),
              let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return nil
        }
        return object
    }
}
