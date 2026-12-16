#if DEBUG
import XCTest
import UIKit
import WebKit
@testable import SiYe

/// 使用本机的五秒无声测试片，验证真实 WebKit 解码、播放和暂停。无需在线账号。
@MainActor
final class InlinePlaybackTests: XCTestCase {
    private func evaluate(_ script: String, on view: WKWebView) async throws -> String {
        try await withCheckedThrowingContinuation { continuation in
            view.evaluateJavaScript(script) { result, error in
                if let error { continuation.resume(throwing: error) }
                else { continuation.resume(returning: result as? String ?? "") }
            }
        }
    }

    func testInlineMovieDecodesAndAdvances() async throws {
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = .nonPersistent()
        configuration.allowsInlineMediaPlayback = true
        configuration.mediaTypesRequiringUserActionForPlayback = []
        let web = WKWebView(frame: CGRect(x: 0, y: 0, width: 320, height: 180), configuration: configuration)
        let scene = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first
        let window = try XCTUnwrap(scene?.windows.first(where: { $0.isKeyWindow }) ?? scene?.windows.first)
        window.addSubview(web)
        defer { web.stopLoading(); web.removeFromSuperview() }
        let document = try UITestFixtures.playerHTML()
        _ = try XCTUnwrap(web.loadHTMLString(document, baseURL: nil))
        var result = ""
        for _ in 0..<160 {
            try await Task.sleep(for: .milliseconds(100))
            if web.isLoading { continue }
            result = try await evaluate("""
            (() => {
              const v = document.querySelector('video');
              if (!v) return 'loading';
              if (v.error) return 'error ' + v.error.code;
              if (!v.dataset.started) {
                v.dataset.started = 'yes';
                v.muted = true;
                v.play().catch(e => { v.dataset.failed = e.name; });
              }
              if (v.dataset.failed) return 'error ' + v.dataset.failed;
              if (v.currentTime > 0.10 && v.videoWidth === 480 && v.videoHeight === 270 && v.playsInline) {
                v.pause();
                return v.paused ? 'played' : 'pausing';
              }
              return 'waiting ' + v.readyState;
            })()
            """, on: web)
            if result == "played" || result.hasPrefix("error") { break }
        }
        XCTAssertEqual(result, "played")
    }
}
#endif
