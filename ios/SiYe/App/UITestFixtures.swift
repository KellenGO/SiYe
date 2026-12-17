#if DEBUG
// 仅供 UI 测试使用。使用真实编排器、解析器与阅读服务，网络边界返回固定的虚构数据。
import Foundation
import SiYeCore
import WebKit

struct UITestFixtures: HTTPTransport, WebReadingBridge {
    @MainActor
    static func makeModel() -> AppModel {
        let name = "com.kellengo.siye.ui-test"
        guard let defaults = UserDefaults(suiteName: name) else { fatalError("无法创建 UI 测试偏好") }
        defaults.removePersistentDomain(forName: name)
        let preferences = AppPreferences(defaults: defaults)
        let fixtures = UITestFixtures()
        return AppModel(
            preferences: preferences, library: LibraryStore(storage: MemoryLibraryStorage()),
            transport: fixtures, webBridge: fixtures,
            cookies: { platform in platform == .zhihu ? "d_c0=fixture; z_c0=fixture" : "" }
        )
    }

    static func media(_ resource: String, extension fileType: String) throws -> Data {
        guard let url = Bundle.main.url(forResource: "SiYeDemo" + resource, withExtension: fileType) else {
            throw PlatformError(.parse, "找不到离线样本")
        }
        return try Data(contentsOf: url)
    }

    static func playerHTML(coast: Bool = false) throws -> String {
        let poster = try media(coast ? "Coast" : "Valley", extension: "jpg").base64EncodedString()
        let clip = try media("Motion", extension: "mp4").base64EncodedString()
        return """
        <!doctype html><html><head><meta name="viewport" content="width=device-width, initial-scale=1">
        <meta http-equiv="Content-Security-Policy" content="default-src 'none'; img-src data:; media-src data:; style-src 'unsafe-inline'">
        <style>html,body,video{margin:0;width:100%;height:100%;display:block;background:black;object-fit:cover}</style>
        </head><body><video aria-label="离线样片" playsinline muted controls loop preload="none"
        poster="data:image/jpeg;base64,\(poster)" src="data:video/mp4;base64,\(clip)"></video></body></html>
        """
    }

    func send(method: String, url: URL, headers: [String: String], body: Data?, timeoutSeconds: TimeInterval) async throws -> HTTPResponse {
        if let name = ["/siye-demo/valley.jpg":"Valley", "/siye-demo/coast.jpg":"Coast", "/siye-demo/bridge.jpg":"Bridge"][url.path] {
            return HTTPResponse(status: 200, body: try Self.media(name, extension: "jpg"), url: url)
        }
        let json: String
        switch url.path {
        case TrendingEndpoints.bilibili.path:
            json = """
            {"data":{"trending":{"list":[
                {"keyword":"周末徒步","heat_score":3218000},
                {"keyword":"在城市里寻找候鸟","heat_score":1806000},
                {"keyword":"从竹林走到海边","heat_score":958000},
                {"keyword":"一周便当灵感","heat_score":756000},
                {"keyword":"用手机记录蓝调时刻","heat_score":589000},
                {"keyword":"窗台能种什么菜","heat_score":357000},
                {"keyword":"手工木船的诞生","heat_score":276000}
            ]}}}
            """
        case TrendingEndpoints.douyin.path:
            json = """
            {"word_list":[{"word":"沿着海岸线骑行","hot_value":2903000},{"word":"跟着季节去旅行","hot_value":1660000},
                          {"word":"烤一盘柠檬饼干","hot_value":869000},{"word":"听见风穿过竹林","hot_value":670000}]}
            """
        case TrendingEndpoints.zhihu.path:
            json = """
            {"data":[{"target":{"type":"question","title":"城市观鸟有哪些乐趣？"},"detail_text":"68 万热度"}]}
            """
        case "/":
            json = "{}"
        case BilibiliAdapter.navPath:
            json = """
            {"code":0,"data":{"wbi_img":{"img_url":"https://fixture.invalid/11111111111111111111111111111111.png",
            "sub_url":"https://fixture.invalid/22222222222222222222222222222222.png"}}}
            """
        case "/x/web-interface/view":
            let second = url.query?.contains("BV2222222222") == true
            json = second ? #"{"code":0,"data":{"bvid":"BV2222222222","aid":2}}"# : #"{"code":0,"data":{"bvid":"BV1111111111","aid":1}}"#
        case "/x/v2/reply/main":
            json = """
            {"code":0,"data":{"cursor":{"is_end":true},"replies":[
                {"rpid":1,"member":{"uname":"一朵云"},"content":{"message":"脚步声和风声都录进去了，好喜欢。"},"like":36},
                {"rpid":2,"member":{"uname":"春树"},"content":{"message":"下次也想带上相机，慢慢走。"},"like":9}]}}
            """
        case BilibiliAdapter.searchPath:
            json = """
            {"code":0,"data":{"numPages":1,"result":[
                {"bvid":"BV1111111111","title":"徒步影像｜山谷里的清晨","author":"山外有山","play":28510,"duration":"5:21","review":2,"like":1600,
                 "pic":"https://i1.hdslb.com/siye-demo/valley.jpg","description":"早上五点出发，走过松林时刚好看见山谷里的第一束光。"},
                {"bvid":"BV2222222222","title":"沿着海岸线徒步到日落","author":"浮光","play":8256,"duration":"2:09",
                 "pic":"//i1.hdslb.com/siye-demo/coast.jpg","description":"沿海边的小路一直往西，走到天色变成橙红。"}
            ]}}
            """
        case "/api/v4/comment_v5/articles/12345/root_comment":
            json = """
            {"data":[{"id":"c1","author":{"name":"小满"},"content":"旧石桥那段路，清晨能看到雾吗？","vote_count":12,
             "child_comments":[{"id":"r1","author":{"name":"林间来信"},"content":"我到桥边是六点半，雾还没散。"}]},
             {"id":"c2","author":{"name":"青禾"},"content":"沿着水声走，偶尔停下来拍一张。","vote_count":6}],
             "paging":{"is_end":true}}
            """
        case ZhihuAdapter.searchPath:
            json = """
            {"data":[{"object":{"type":"article","id":"12345","title":"第一次徒步，如何规划路线？",
            "author":{"name":"林间来信"},"voteup_count":1024,"comment_count":2,
            "title_image":"https://pic1.zhimg.com/siye-demo/bridge.jpg",
            "excerpt":"从熟悉的城市边缘出发，把路程切成几段，给停下来观察留一点时间。",
            "content":"<p>清晨的山谷还蒙着薄雾。我们在旧石桥旁停下，听水声从脚下流过。</p><h2>从地图上的一个点开始</h2><figure><img src='https://pic1.zhimg.com/siye-demo/bridge.jpg'><figcaption>沿途的旧石桥</figcaption></figure><p>第一条路线可以从熟悉的城市边缘出发。沿着河岸走一段，经过竹林，在视野开阔的地方休息。</p><blockquote>给停下来观察留一点时间。</blockquote><ol><li>标记起点和终点</li><li>记下沿途的地标</li></ol>"}},
            {"object":{"type":"answer","id":"67890","title":"周末徒步一般带些什么？","author":{"name":"青禾"},"voteup_count":263,
            "excerpt":"我的背包里有水壶、相机和观鸟手册。",
            "question":{"id":"45678","title":"周末徒步一般带些什么？"},"content":"<p>我会带上水壶、相机和一小本观鸟手册。</p>"}}],
            "paging":{"is_end":true}}
            """
        default:
            throw PlatformError(.network)
        }
        return HTTPResponse(status: 200, body: Data(json.utf8), url: url)
    }

    private let noteID = "111111111111111111111111"
    private static let videoID = "222222222222222222222222"

    /// 同一笔记的桌面入口返回失效页，手机入口才有可播放的离线样片。
    static func xhsVideoHTML(url: URL, desktop: Bool) throws -> String {
        let path = (desktop ? "/explore/" : "/discovery/item/") + videoID
        guard url.path == path, url.query == "xsec_token=sample" else { throw PlatformError(.parse) }
        if desktop {
            return """
            <!doctype html><meta charset="utf-8">
            <meta http-equiv="Content-Security-Policy" content="default-src 'none'">
            <main>你访问的页面不见了，你还可以</main><button>返回上一步</button>
            """
        }
        return try playerHTML(coast: true).replacingOccurrences(of: "object-fit:cover", with: "object-fit:contain")
    }

    func search(platform: Platform, keyword: String, page: Int) async throws -> SearchPage {
        guard platform == .xhs, keyword == "从竹林走到海边" else { throw PlatformError(.loginRequired) }
        let data = WebScriptEnvelope(json: [
            "items": [["id": noteID, "title": "从竹林走到海边，沿途的三种绿", "author": "长夏",
                       "url": "https://www.xiaohongshu.com/explore/" + noteID, "kind": "normal",
                       "thumbnail": "https://ci.xhscdn.com/siye-demo/bridge.jpg", "metric": "322"],
                      ["id": Self.videoID, "title": "山谷的清晨", "author": "海风", "kind": "video",
                       "url": "https://www.xiaohongshu.com/search_result/" + Self.videoID + "?xsec_token=sample",
                       "thumbnail": "https://ci.xhscdn.com/siye-demo/coast.jpg", "metric": "25"]],
            "hasMore": false
        ])
        return try XHSWebParser.parseResults(data, page: page)
    }

    func readDetail(for item: SearchItem) async throws -> ReadingDetail {
        guard item.platform == .xhs, item.contentID == noteID else { throw PlatformError(.unsupported) }
        let data = WebScriptEnvelope(json: [
            "id": noteID, "complete": true, "limited": false, "author": "长夏",
            "description": "桥下的苔藓，清晨的山谷，还有日落前的海水。一路走来，最喜欢的还是竹林里的光。",
            "images": ["bridge", "valley", "coast"].map { ["url": "https://ci.xhscdn.com/siye-demo/\($0).jpg"] }
        ])
        return try XHSWebParser.parseNoteDetail(data, item: item)
    }

    func readComments(for item: SearchItem) async throws -> CommentPage {
        guard item.platform == .xhs, [noteID, Self.videoID].contains(item.contentID), let url = URL(string: item.url) else {
            throw PlatformError(.unsupported)
        }
        let data = WebScriptEnvelope(json: [
            "id": item.contentID, "url": item.url,
            "items": [
                ["id": "1", "author": "岛屿", "text": "第二张的光真好。"],
                ["id": "2", "author": "长夏", "text": "清晨拍的。", "threadID": "1"],
                ["id": "3", "author": "海风", "text": "我也想去。", "threadID": "1", "parentID": "2"],
                ["id": "4", "author": "云朵", "text": "好美。", "threadID": "1"],
                ["id": "5", "author": "细雨", "text": "下次一起走吧。", "threadID": "1"]
            ]
        ])
        guard let page = try OfficialPageResponse.comments(data, at: url, item: item) else { throw PlatformError(.parse) }
        return page
    }

    func probeSession(platform: Platform) async -> SessionProbeResult { .unknown }
}

/// 只为离线 UI 样片报告浏览器的真实加载与出帧状态。测试仍需亲自点系统播放键。
@MainActor
final class SamplePlaybackProbe: NSObject, WKScriptMessageHandler {
    static func install(in configuration: WKWebViewConfiguration) {
        let controller = configuration.userContentController
        controller.add(SamplePlaybackProbe(), name: "siyeVideoProbe")
        let source = """
        (() => {
            const video = document.querySelector('video');
            if (!video) return;
            const report = value => window.webkit.messageHandlers.siyeVideoProbe.postMessage(value);
            const ready = () => report('ready');
            if (document.readyState === 'complete') ready();
            else window.addEventListener('load', ready, {once:true});
            video.addEventListener('error', () => report('failed'), {once:true});
            const frame = (_, metadata) => {
                if (!video.paused && video.videoWidth === 480 && video.videoHeight === 270 &&
                    video.currentTime > 0.10 && metadata.mediaTime > 0.10) {
                    report('playing');
                } else {
                    video.requestVideoFrameCallback(frame);
                }
            };
            video.requestVideoFrameCallback(frame);
        })();
        """
        controller.addUserScript(WKUserScript(source: source, injectionTime: .atDocumentEnd, forMainFrameOnly: true))
    }

    func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
        guard message.frameInfo.isMainFrame, let value = message.body as? String,
              ["ready", "failed", "playing"].contains(value) else { return }
        message.webView?.accessibilityIdentifier = "inlinePlayer." + value
    }
}
#endif
