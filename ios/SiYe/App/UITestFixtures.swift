#if DEBUG
// 仅供 UI 测试使用。使用真实编排器、解析器与阅读服务，网络边界返回固定的虚构数据。
import Foundation
import SiYeCore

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

    func send(method: String, url: URL, headers: [String: String], body: Data?, timeoutSeconds: TimeInterval) async throws -> HTTPResponse {
        let json: String
        switch url.path {
        case TrendingEndpoints.bilibili.path:
            json = """
            {"data":{"trending":{"list":[
                {"keyword":"周末徒步","heat_score":3218000},
                {"keyword":"在城市里寻找候鸟","heat_score":1806000},
                {"keyword":"入门咖啡豆怎么选","heat_score":958000},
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
        case BilibiliAdapter.searchPath:
            json = """
            {"code":0,"data":{"numPages":1,"result":[
                {"bvid":"BV1111111111","title":"徒步影像｜山谷里的清晨","author":"山外有山","play":28510,"duration":"5:21"},
                {"bvid":"BV2222222222","title":"沿着海岸线徒步到日落","author":"浮光","play":8256,"duration":"2:09"}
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
            "author":{"name":"林间来信"},"voteup_count":1024,"comment_count":42,
            "excerpt":"从熟悉的城市边缘出发，把路程切成几段，给停下来观察留一点时间。",
            "content":"<p>清晨的山谷还蒙着薄雾。我们在旧石桥旁停下，听水声从脚下流过。</p><h2>从地图上的一个点开始</h2><p>第一条路线可以从熟悉的城市边缘出发。沿着河岸走一段，经过竹林，在视野开阔的地方休息。</p><blockquote>给停下来观察留一点时间。</blockquote><ol><li>标记起点和终点</li><li>记下沿途的地标</li></ol>"}},
            {"object":{"type":"answer","id":"67890","title":"周末徒步一般带些什么？","author":{"name":"青禾"},
            "question":{"id":"45678","title":"周末徒步一般带些什么？"},"content":"<p>我会带上水壶、相机和一小本观鸟手册。</p>"}}],
            "paging":{"is_end":true}}
            """
        default:
            throw PlatformError(.network)
        }
        return HTTPResponse(status: 200, body: Data(json.utf8), url: url)
    }

    func search(platform: Platform, keyword: String, page: Int) async throws -> SearchPage {
        throw PlatformError(.loginRequired)
    }

    func readDetail(for item: SearchItem) async throws -> ReadingDetail { throw PlatformError(.unsupported) }
    func probeSession(platform: Platform) async -> SessionProbeResult { .unknown }
}
#endif
