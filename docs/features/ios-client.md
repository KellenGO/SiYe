# iOS 客户端

## 一句话

四野的原生 iOS 客户端（目标 iOS 27.0，最低部署 17.0）：在手机上完成 B站、知乎、小红书、抖音的聚合搜索、站内阅读、收藏与历史，全部数据只保存在本机，不依赖 Windows 主机或任何云端服务。

## 代码入口

| 职责 | 位置 |
|---|---|
| 工程与构建 | `ios/SiYe.xcodeproj`、`ios/SiYe.xcodeproj/xcshareddata/xcschemes/SiYe.xcscheme`、`.github/workflows/ios.yml` |
| 核心库（纯 Swift，可无 Xcode 测试） | `ios/SiYeCore/Package.swift` |
| 数据模型、平台与失败原因 | `ios/SiYeCore/Sources/SiYeCore/Models/{Platform,SearchItem}.swift` |
| 文本清洗、HTML 实体、URL 安全 | `ios/SiYeCore/Sources/SiYeCore/Text/TextClean.swift` |
| 摘要算法（MD5 / SM3） | `ios/SiYeCore/Sources/SiYeCore/Support/Crypto.swift` |
| 请求签名（B站 WBI、知乎 x-zse-96） | `ios/SiYeCore/Sources/SiYeCore/Signing/Signers.swift` |
| B站搜索适配器 | `ios/SiYeCore/Sources/SiYeCore/Adapters/Bilibili/BilibiliAdapter.swift` |
| 知乎搜索与详情适配器 | `ios/SiYeCore/Sources/SiYeCore/Adapters/Zhihu/ZhihuAdapter.swift` |
| 小红书 / 抖音页面脚本与解析 | `ios/SiYeCore/Sources/SiYeCore/Adapters/Web/{WebScripts,WebAdapters}.swift` |
| 正文 HTML 解析与阅读模型 | `ios/SiYeCore/Sources/SiYeCore/Reading/ReadingHTMLParser.swift` |
| 排序、去重、交错合并 | `ios/SiYeCore/Sources/SiYeCore/Ranking/Ranking.swift` |
| 收藏库（收藏 / 稍后再看 / 收藏夹 / 备注 / 历史 / 备份） | `ios/SiYeCore/Sources/SiYeCore/Services/LibraryStore.swift` |
| 搜索编排（并发、取消、渐进、单平台重搜） | `ios/SiYeCore/Sources/SiYeCore/Services/SearchCoordinator.swift` |
| 阅读服务（知乎正文复用、缓存界限） | `ios/SiYeCore/Sources/SiYeCore/Services/ReadingService.swift` |
| 热搜（抖音 / B站 / 知乎） | `ios/SiYeCore/Sources/SiYeCore/Services/TrendingService.swift` |
| 应用入口、主题、路由 | `ios/SiYe/App/{SiYeApp,MainTabs,AppModel,AppPreferences}.swift`、`ios/SiYe/DesignSystem/Theme.swift` |
| 会话与官方页面桥 | `ios/SiYe/Platform/{SessionStore,OfficialPageBridge}.swift` |
| 页面 | `ios/SiYe/Features/{Search,Reading,Favorites,History,Accounts,Detail,Settings,Onboarding}/` |
| 工程校验脚本 | `ios/scripts/validate_project.py` |
| 核心测试 | `ios/SiYeCore/Tests/SiYeCoreTests/` |
| 模拟器单元测试 | `ios/SiYeTests/SiYeAppTests.swift` |

## 关键决定

- **两层结构：`SiYeCore`（纯 Swift）+ `SiYe`（SwiftUI）。** 签名、解析、排序、去重、收藏库这些「错了没人看得出来」的逻辑全部放进 `SiYeCore`，不依赖 SwiftUI / UIKit / CryptoKit，因此可以在 Windows 的 SwiftPM 上直接 `swift test`（开发机没有 Xcode）。App 层只做状态转接与界面。取舍见[决策记录](../decisions/2026-12-15-iOS客户端架构.md)。
- **B站与知乎走原生 HTTP，小红书与抖音走官方页面内取数。** B站 WBI 与知乎 `x-zse-96` 是纯函数，可在设备端重算，所以原生请求更快、更省电。小红书 `x-s` / 抖音 `a_bogus` 与前端脚本强绑定且频繁改版，移动端不重算——改用隐藏 `WKWebView` 加载官方页面，注入只读脚本读页面已经渲染的结果。代价是慢几秒、依赖页面结构；收益是不会因签名过期整条链路失效。取舍见[决策记录](../decisions/2026-12-15-iOS客户端架构.md)。
- **B站请求使用桌面 Chrome UA，不是 iPhone UA。** 2026-12-15 实测：同一 WBI 参数下，iPhone UA 请求 `/x/web-interface/wbi/search/type` 直接返回 `v_voucher` 风控凭证与 0 条结果，桌面 UA 正常返回。App 发的是普通 HTTP 请求而不是网页导航，UA 与内核不一致不会被察觉。
- **B站无效 WBI 签名表现为 challenge，不是错误码。** 实测坏 `w_rid` 时平台返回 `200 + code:0 + v_voucher`，与真实风控无法区分。因此第一次遇到 challenge/signature 时刷新 WBI 密钥重试一次（只多一次 nav + 一次搜索），仍失败就如实报风控，不无限重试。
- **会话只存一份，在系统 `WKWebsiteDataStore`。** 官方页面取数与原生请求共用同一份 Cookie；`SessionStore` 只按平台域名过滤读出，绝不把 A 平台的 Cookie 发到 B 平台。四野不保存账号密码、不代填表单。
- **失败原因分开，不把网络错误翻译成「未登录」。** `FailureKind` 区分 loginRequired / challenge / rateLimited / network / signature / parse / unsupported / cancelled；只有「重试也不会好」的原因（登录、验证、限流、签名）才在下一轮自动取消平台勾选，断网不取消。桌面端踩过「网络失败被兜成 login_required」的坑。
- **知乎搜索只认 answer / article / zvideo。** `search_v3` 里混着问题、话题、用户卡片；`answer_count=0` 是占位不是真实总数。回答的 `visits_count` 在不同回答间会重复，不当阅读量。
- **正文不拿摘要冒充。** 知乎搜索响应自带 `content` 时零额外请求复用；没有就按需请求详情接口，权限拒绝、空正文、付费/截断分别处理（付费是「只看到部分」= limited，不是「无权读取」）。
- **收藏与稍后再看是两条独立的线。** 一条内容可以属于多个自建收藏夹，底层只存一份。取消收藏 = 从本机彻底移除（连备注与归属一起删）；重复收藏（`addFavorite`）幂等，保留首次收藏时间与备注，指标只补全不倒退。
- **排序与去重阈值照抄桌面端并更保守。** 综合排序 = 相关度 0.55 + 平台内名次 0.20 + 时效 0.15 + 互动 0.10；跨平台去重标题最短 6 字（完全相同放宽到 4 字）、模糊阈值 0.9、摘要最短 20 字，宁可漏合并也不误合并。修正了桌面端两个坑：单平台唯一命中不再被系统性压底；平台内相对互动分按每条自己的分数算，而不是整组取第一条。
- **热搜只做抖音 / B站 / 知乎。** 小红书没有全站热榜，桌面端已决定不接入，移动端沿用。
- **主题色只管色相，深浅独立。** 8 色 × 浅色/深色/跟随系统，与桌面端 `themeStore.ts` 一致；平台自身品牌色不随主题色变化。
- **不签名、不内置证书。** CI 产出未签名 IPA，使用者自行重签（见下）。仓库不持有也不应该持有任何开发者证书与描述文件。

## 构建与自签

开发机为 Windows、没有 Xcode，所以编译验证与 IPA 打包在 GitHub Actions 上完成：核心库测试跑在 `ubuntu-24.04`（只需要 Swift 工具链，不占 macOS 运行器），App 编译、模拟器单元测试与 IPA 打包跑在 `xcode-27` 运行器（Xcode 27.1 + iOS 27.0 SDK）。

```bash
# 核心库测试（Windows / Linux / macOS 都能跑）
cd ios/SiYeCore && swift test

# 工程与源码静态校验（Windows / Linux，不需要 Xcode）
python ios/scripts/validate_project.py --verbose

# 模拟器单元测试 + 未签名 IPA（需要 macOS + Xcode 27）
xcodebuild test -project ios/SiYe.xcodeproj -scheme SiYe \
  -destination 'platform=iOS Simulator,name=iPhone 18 Pro,OS=27.0' -only-testing:SiYeTests
xcodebuild build -project ios/SiYe.xcodeproj -scheme SiYe -configuration Release \
  -sdk iphoneos -destination 'generic/platform=iOS' CODE_SIGNING_ALLOWED=NO
```

CI 的 `iOS Client` 工作流每次推送到 `ios/**` 都会跑核心测试、模拟器测试并产出 `SiYe-iOS-unsigned.ipa` 与 `SiYe-iOS-simulator.app.zip` 两个构建产物。

**自己签名安装：**

1. 从 Actions 下载 `SiYe-iOS-unsigned.ipa`；
2. 用 AltStore / Sideloadly / TrollStore 等工具，或用自己的开发者证书重签：替换 `Payload/SiYe.app` 里的可执行文件签名与嵌入的描述文件；
3. 用 Xcode 打开 `ios/SiYe.xcodeproj`，在 Signing & Capabilities 里选自己的 Team，改一个你自己的 Bundle ID，直接运行到真机也可以（需要 macOS）。

Bundle ID 默认 `com.kellengo.siye`，最低支持 iOS 17.0，目标 iOS 27.0。

## 已知坑 / 边界

- **小红书 / 抖音的页面结构随时会变。** 两个平台的搜索结果与详情都是解析页面 DOM 与命名状态对象，平台改版后对应平台可能读到 0 条。脚本已按「只认当前路由 / 当前内容 ID」收紧，读不到时如实报解析失败或空，不会拿推荐流顶替。改版后需要按实际页面更新 `ios/SiYeCore/Sources/SiYeCore/Adapters/Web/WebScripts.swift`。
- **小红书 / 抖音搜索只取首屏。** 网页版翻页依赖滚动与游标，首版只取第一屏，`换一批` 靠去重叠加；B站/知乎支持页码。这个边界需要后续按真实页面补。
- **知乎搜索必须登录。** `x-zse-96` 的输入含 cookie 里的 `d_c0`，且匿名搜索一律 403，所以缺 cookie 时直接提示登录，不发注定失败的请求。
- **B站视频不站内播放。** B站/抖音视频的播放地址是签名 URL 且随时失效，移动端直接播会频繁失败；站内只读文字与封面，播放跳官方 App 或网页。
- **未用真实付费/登录账号完成全量真机验收。** 核心签名（B站 WBI、知乎 x-zse-96）用桌面端 Python 参考实现生成的固定向量做了硬断言；B站搜索与三平台热搜用真实接口做了实机冒烟（2026-12-15）。知乎需要登录态、小红书与抖音需要网页取数，这三条的真实账号链路与真机 UI 仍需在有设备时补测。
- **不包含 AI 模式、研究空间、远程收藏同步。** 第一版聚焦聚合搜索、阅读与本地收藏；这些是桌面端后续可选能力，移动端暂未移植。
- **模拟器 UI 冒烟只覆盖导航。** `SiYeUITests` 在模拟器上走「使用须知 → 引导 → 首页 → 五个标签页 → 深浅切换」并截图，但**不触发真实搜索**（避免依赖账号与网络）。真实平台的搜索、登录、WebView 页面取数与正文渲染仍需真机人工验收；CI 的 `ui-smoke` 任务只在手动触发 workflow_dispatch 时运行。

## 测试怎么跑

- 核心库：`cd ios/SiYeCore && swift test`（127 项）。覆盖摘要与签名固定向量、B站/知乎解析、网页脚本信封解析、正文 HTML 解析、排序去重、收藏库语义、热搜解析。Windows 上需要先装 Swift 工具链（见仓库根 `docs/features/ios-client.md` 的构建说明）。
- 工程校验：`python ios/scripts/validate_project.py --verbose`（pbxproj、plist、资产目录、Swift 括号平衡）。
- App 层：CI 的 `xcodebuild test -only-testing:SiYeTests`（模拟器），以及 `SwfitPM` 核心测试。
- 真实接口冒烟：`ios/SiYeCore` 的临时 smoke target 曾在 2026-12-15 验证 B站搜索与三平台热搜；该 target 不随仓库保留，避免把网络测试混进单元测试。
