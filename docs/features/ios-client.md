# 四野 iOS 客户端

**iOS 1.0.0（1）** 支持 iPhone 和 iPad，最低系统 27.0。默认 Bundle ID 为 `com.kellengo.siye`。使用、自签和构建命令见[打包说明](../../ios/README.md)，平台选择与存储取舍见[架构记录](../decisions/2026-12-15-iOS客户端架构.md)。

## 开发版反馈

Debug 和通过 `ios/scripts/ios.sh package` 构建的 `codex/*` 分支真机包启用反馈，其他分支可设置 `SIYE_FEEDBACK=1`。常规 Release 默认关闭。拖动右侧瓢虫可避开控件。遇到问题立即点它，补充操作、预期和实际表现，复制文本或分享报告。截图在点击时取自当前应用窗口，仅在内存中预览，默认不附带。分享前检查私人信息。点击分享时，`FeedbackExport.init` 会生成 UTF-8 文本和可选的 PNG 文件，分享完成或取消后清理本次临时文件。

`ios/SiYe/App/DeveloperFeedback.swift` 的 `FeedbackLog.report` 汇总版本、系统、窗口尺寸、所在标签或阅读页、弹窗状态、平台会话状态和搜索结果数量。`Features/Reading/ReadingView.swift` 的 `feedbackLocation` 标明平台、内容类型和当前面板，`FeedbackLog.commentSummary` 只记录主评、已归组回复和未归组回复的数量。`FeedbackLog.record` 只在内存保留最近 60 条事件，重启清空。日志不写搜索词、账号标识、Cookie、原始错误和网址，不自动上传。`FeedbackAnchor.Anchor.openReport` 打开本地预览。进入首页后，`App/AppModel.swift` 的 `syncStoredSessions` 通过 `Platform/SessionStore.swift` 的 `scanAll` 从本地恢复状态，无需先打开账号页，也不发起网络核验。

## 平台能力

| 平台 | 搜索与分页 | 阅读或打开 |
|---|---|---|
| B站 | 原生请求，按返回状态翻页 | 内嵌[官方播放器](https://player.bilibili.com/)，视频评论可分页 |
| 知乎 | 需要本机登录状态，每页最多 20 条 | 回答和文章可阅读，优先使用平台随搜索返回的可见正文。文下评论可分页，视频及问题页在应用内打开官方页面 |
| 小红书 | WebKit 读取搜索页中可确认的首批笔记。搜索时由 `ios/SiYe/Platform/OfficialPageBridge.swift` 的 `HiddenWebPage.webView(_:decidePolicyFor:)` 取消所有不符合官方地址校验的主框架跳转，保留原页。拦截后仅已提交且关键词匹配的搜索页可提前轮询。首次加载遇到 HTTP 跳转时，`ios/SiYeCore/Sources/SiYeCore/Adapters/Web/WebAdapters.swift` 的 `OfficialPageURLs.xhsHTTPSRetry` 只允许官方 GET 地址用 HTTPS 重试一次。反馈仅记录页面类别、重试状态、加载阶段和匹配状态 | 原生图文和可滑动图集。视频在应用内打开同一笔记的官方桌面详情页，遇到失效页或持续跳回首页，再尝试一次手机详情页。登录、验证、访问限制及主动点击的链接保持原样。视频评论与播放器使用同一作品的桌面入口，限网页可见内容 |
| 抖音 | 优先原生请求（匿名 `ttwid` + `a_bogus` 签名，遇验证自动切视频接口，支持翻页），首屏失败时兜底 WebKit | 原生图集，视频用应用内官方页面，评论限网页可见内容 |

默认选中 B站与知乎。每个平台请求量可在 1 至 40 之间调节，默认 20，实际数量由平台上限和网页渲染情况决定。热搜只来自抖音、B站和知乎。首页榜单独立刷新，一路失败时仍能切换到其他榜单。

## 主要代码入口

应用目录为 `ios/SiYe/`。表中 Core 目录指 `ios/SiYeCore/Sources/SiYeCore/`。

| 功能 | 文件和入口 |
|---|---|
| 首次使用与导航 | 应用 `App/SiYeApp.swift` 的 `RootView`、`App/LicenseGateView.swift`、`App/MainTabs.swift`。接受须知后再加载热搜 |
| 首页与账号 | 应用 `Features/Search/SearchHomePage.swift`、`Features/Search/TrendingBoard.swift`、`Features/Accounts/AccountsPage.swift`。Core `Services/TrendingService.swift` 的 `loadAll` |
| 搜索与取消 | 应用 `App/AppModel.swift` 的 `search`、`loadMore`、`leaveResults`。Core `Services/SearchCoordinator.swift` 的 `search`、`refreshPlatform`、`finish`、`SearchComposer.compose` |
| 排序、聚合和筛选 | Core `Ranking/Ranking.swift`、`Ranking/ResultFilter.swift` 的 `apply` 和 `matches`。应用 `Features/Search/SearchResultsPage.swift`、`DesignSystem/ItemCard.swift` |
| 平台接入 | Core `Adapters/Bilibili/BilibiliAdapter.swift`、`Adapters/Zhihu/ZhihuAdapter.swift`、`Adapters/Douyin/DouyinAdapter.swift` 的 `search`。应用 `Platform/OfficialPageBridge.swift` 的 `search`、`readDetail`、`readComments` 与挂窗 `HiddenWebPage`，配合 Core `Adapters/Web/WebScripts.swift` 和 `Adapters/Web/WebAdapters.swift` 的 `OfficialPageResponse` |
| 会话与请求范围 | 应用 `Platform/SessionStore.swift` 的 `cookieHeader`、`scan`、`clearWebData` 与 `OfficialPageSheet` 内置实时登录探测。Core `Models/SessionProfile.swift` 的 `BrowserIdentity`、`SessionEvidence`、`Models/Platform.swift` 的 `loginURL(desktop:)`、`acceptsSessionCookie`、`Support/Transport.swift` 的 `permitsRedirect`、`Text/TextClean.swift` 的 `URLSafety` |
| 阅读与链接 | Core `Services/ReadingService.swift` 的 `detail`、`Reading/ReadingHTMLParser.swift` 的 `parse`。应用 `Features/Reading/ReadingView.swift`、`Features/Detail/ItemDetailSheet.swift`、`Features/Detail/ItemActions.swift` |
| 封面与媒体 | Core `Models/ItemMedia.swift` 的 `imageURL` 和 `inlinePlayerURL`。应用 `DesignSystem/ItemPhoto.swift`、`Features/Reading/MediaPreview.swift`、`Features/Reading/NoteGallery.swift` |
| 小红书视频 | Core `Models/ItemMedia.swift` 的 `XHSVideoPages.init` 校验原地址与笔记编号，保留临时访问参数。应用 `Platform/OfficialPageBridge.swift` 的 `checkVideo` 配合 `XHSWebScripts.videoStatus` 判断播放器、登录与失效页。`Features/Reading/MediaPreview.swift` 仅切换一次入口，不提取视频地址。Core `Adapters/Web/WebAdapters.swift` 的 `XHSWebParser.parseNoteDetail` 允许已确认的纯视频没有图文介绍 |
| 评论 | Core `Services/ReadingService.swift` 的 `comments`、`Adapters/Web/WebScripts.swift` 的 `WebCommentScript.visible` 和 `Reading/CommentPage.swift` 的 `CommentPage.init`。应用 `Platform/OfficialPageBridge.swift` 的 `readComments` 和 `Features/Reading/CommentsSheet.swift` 的 `thread` |
| 收藏与历史 | Core `Services/LibraryStore.swift` 的 `mutate`、`updateFavorite`、`renameFolder`、`recordVisit`、`clearAccessParameters`。应用 `Features/Favorites/FavoritesPage.swift`、`Features/Detail/LibraryEditors.swift`、`Features/History/HistoryPage.swift` |
| 备份互导 | Core `Services/LibraryBackupCodec.swift` 的 `encode`、`decode` 和 `merge`。应用 `FavoritesPage` 的 `prepareExport` 和 `handleImport` |
| 外观与记录选项 | 应用 `App/AppPreferences.swift`、`DesignSystem/Theme.swift`、`DesignSystem/Landscape.swift`、`Features/Settings/SettingsPage.swift` |

## 需要保持的行为

- 跨平台任务独立进行。停止、单平台重试和加载下一页不得用迟到的旧响应覆盖其他平台的结果。筛选对组内每个来源生效，匹配次要来源时可以从该来源进入。
- 搜索默认封面网格，可切换列表。无图时展示标题。卡片时钟只切换稍后再看，不计入浏览。搜索、其他来源、历史与收藏点开后走同一浏览页，详情面板不会重复记一次访问。
- 仅向对应平台的 HTTPS 图片主机请求媒体，缩略图与大图分开缓存。文章配图按正文顺序显示，图集以首图确定高度。浏览页关闭后暂停播放。评论仅在展开面板时读取，游标绑定内容与会话，不跨作品拼接。窗口关闭会释放评论。
- 评论按主评和回复显示。网页只读取已显示的正文，用同一作品内的评论容器、编号和回复目标关联。能确认对象时显示“甲 回复 乙”，无法确定所属主评时独立显示。每楼默认显示前三条回复，其余已加载回复可展开、收起。不会为每条评论再发请求。
- 搜索词与浏览历史分别控制。停记后已有记录保留，本次未记录的搜索在离开结果页后失效。关闭本机记录不会改变平台端的行为。
- 登录、验证码和访问限制由平台处理。登录窗口默认使用手机版 Safari 身份（右上角可切换桌面版兜底），支持页内实时识别 Cookie 与状态并在冷启动时凭 SHA-256 指纹恢复；网页不匹配所选关键词或内容编号时不展示推荐内容。没有明确的空态时，解析失败与无结果分别处理。阅读页明确区分摘要、正文和受限提示。
- 知乎搜索随附正文最多复用 10 分钟，完整阅读结果最多缓存 2 分钟。清除网页数据会取消相关请求并使缓存失效。解除授权、平台改版或临时参数过期后，已保存的原文可能需要重新搜索。
- `Documents/SiYe/library.json` 使用原子写入。iOS 写入使用[系统完整文件保护](https://developer.apple.com/documentation/foundation/nsdata/writingoptions/completefileprotection)。资料无法读取、解码或版本未知时暂停写入，保留原文件。系统偏好保存在本机 UserDefaults，声明位于 `ios/SiYe/Resources/PrivacyInfo.xcprivacy`。
- 最多 500 条收藏、1000 条收藏与稍后再看的不重复内容、1000 条浏览记录、10 条最近搜索、40 个自建夹。备注最多 1000 字。删除收藏夹只移除归属。条目仍在稍后再看时，取消收藏保留备注。
- 备份导出桌面版 v5 JSON，兼容旧 iOS v1。文件上限 16 MiB。导入使用平台与内容标识合并，本机已有的非空备注优先。文件校验或写入失败时整批回滚。分享与导出不传递临时访问参数，导入后部分封面或链接可能需要刷新。

## 验收

- SwiftPM 测试位于 `ios/SiYeCore/Tests/SiYeCoreTests/`。覆盖模拟网络响应、脚本结果、合并排序、分页、取消、正文、备份和存储异常。
- 应用测试位于 `ios/SiYeTests/`。WebKit 测试加载内联 HTML 并禁用外部资源。界面流程位于 `ios/SiYeUITests/SiYeUISmokeTests.swift`。Debug 参数 `-siye.uiTestReset YES` 选择独立偏好、内存资料和离线响应。离线样片检查视频解码、播放和暂停。`testXHSVideoRecoversFromMissingPageAndPlaysAfterViewingComments` 从模拟失效的桌面页切到同一视频的手机入口，打开、关闭评论后点击播放并检查出帧。其余界面测试检查图集、评论、收藏及隐私开关。Release 排除此入口和 `SiYeDemo*` 样本，打包脚本再次检查。
- 构建入口为 `ios/SiYe.xcodeproj`、`ios/scripts/ios.sh` 和 `.github/workflows/ios.yml`。主分支相关代码推送和面向主分支的相关 PR 运行构建。手动选择 `all` 额外执行界面测试和截图导出。校验脚本为 `ios/scripts/validate_project.py` 和 `ios/scripts/verify_ipa.py`。
- 真机签名、平台登录与验证、官网跳转及媒体播放仍需实际设备和账号。离线样本不能验证当日的线上接口或网页结构。
