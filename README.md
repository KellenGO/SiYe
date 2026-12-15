# 四野（SiYe）

> 产品中文名**四野**，仓库与对外 ASCII 标识同为 `SiYe`。  
> **v1.3.0 是一次面向「跨平台搜索 × AI 深度阅读」的大改版**：在保留极简跨平台聚合搜索的同时，重构了**内建四平台 AI 模式**、**选中原帖对比**、**追踪搜索**、**本机统一搜索**、**站内连续阅读**，并首次带来**原生 iOS 客户端**。

## 中文社交平台聚合搜索与 AI 深度问答

一次搜索 **小红书、抖音、Bilibili 和知乎**，把分散在四个社区的图文、视频、回答与评论汇成同一套结果；需要直接看结论时，一键切入**内建 AI 模式**，自动深读原帖正文、精选热评、视频原生字幕/章节与图片文字，输出带 `[S1]` 原帖引用的结构化回答。

本项目的产品主体是跨平台搜索与本地信息整理，而不是通用爬虫控制台。

> **多端形态：** 本仓库包含 **Windows 桌面端**与**原生 iOS 客户端**（目标 iOS 27.0，最低 iOS 17.0，工程在 [`ios/`](ios/)）。  
> 同一聚合搜索方向的 Android 客户端由 MMY 独立开发维护：[OpenScope Android](https://github.com/metaMMY07/MediaCrawler)。

---

## v1.3.0 产品截图

**全新极简首页**：四平台范围切换、Google 风格搜索框与「AI 模式」直达入口、「我的追踪」、最近搜索与热搜榜：

![首页：搜索入口、我的追踪、最近搜索与热搜榜](docs/images/shot-home.png)

**内建 AI 模式工作台**：左侧按天分组历史对话，中间输出 GFM 表格与带 `[S1]` 可点击引用的流式结论，底部就地切换平台、已保存模型配置与推理强度：

![AI 模式工作台：四平台流式直答、GFM 表格与原帖引用](docs/images/shot-ai-mode.png)

**AI 资料核对与重合检测**：展开本轮读取的原帖封面网格，按「全部 / 已引用 / 有讨论 / 仅摘要 / 文字重合」筛选，直接核对正文、图片 OCR 与评论节选：

![AI 资料核对：封面网格、讨论统计与文字重合提示](docs/images/shot-ai-sources.png)

| 聚合搜索与多选 AI 对比 | 站内阅读与评论回复 |
| --- | --- |
| ![聚合搜索结果与多选操作栏](docs/images/shot-search.png) | ![站内阅读抽屉与评论回复](docs/images/shot-reading.png) |

| 本机统一搜索（收藏 / 历史 / 备注 / AI 对话） | 本机收藏：列表视图 |
| --- | --- |
| ![本机统一搜索页](docs/images/shot-local-search.png) | ![本机收藏列表视图](docs/images/shot-favorites.png) |

| 本机收藏夹：分类与自建收藏夹 | 观看历史（含多次浏览标记） |
| --- | --- |
| ![本地收藏夹分类视图](docs/images/shot-favorites-grid.png) | ![观看历史页面](docs/images/shot-history.png) |

| AI 模型多配置管理（DPAPI 本机加密） | 账号与登录 · 外观与首页 |
| --- | --- |
| ![设置：AI 模型配置](docs/images/shot-settings-ai.png) | ![设置：账号与登录](docs/images/shot-settings-account.png) |

<details>
<summary>查看更多截图：外观与首页设置</summary>

![设置：外观与首页](docs/images/shot-appearance-light.png)

</details>

> 截图均使用脱敏示例数据与生成封面，仅用于展示界面结构与交互。

- 推广落地页：<https://kellengo.github.io/SiYe/>（仓库内 `site/index.html`，单文件无依赖）
- 使用说明：<https://kellengo.github.io/SiYe/guide.html>（仓库内 [`docs/使用说明.md`](docs/使用说明.md)）

## 文档入口

| 开始了解 | 看哪里 |
| --- | --- |
| 新朋友？➡️ | [落地页](https://kellengo.github.io/SiYe/)（仓库文件 `site/index.html`） |
| 如何使用？➡️ | [使用说明](https://kellengo.github.io/SiYe/guide.html)（仓库文件 [`docs/使用说明.md`](docs/使用说明.md)） |
| 功能细节与边界 ➡️ | [功能地图](docs/index.md)（含全部 `docs/features/` 文档） |
| 版本变化 ➡️ | [`CHANGELOG.md`](CHANGELOG.md) |
| 维护记录 ➡️ | [`site/维护说明.md`](site/维护说明.md) |
| 源码学习 | 本文下面的「快速开始」「项目架构」「测试」 |

## 为什么做这个项目

查找一个主题时，用户通常要分别打开小红书、抖音、Bilibili 和知乎，重复搜索并逐篇翻看评论和字幕。

本项目希望把：

```text
四个平台 × 四次搜索 × 人工翻贴
```

变成：

```text
一次搜索 → 统一结果页 / AI 深度结论 + 原帖核对
```

## 核心功能（v1.3.0）

### 1. 内建核心 AI 模式（重磅重构）

- **首页双入口**：搜索框右侧「AI 模式」按钮在框为空时进入 `#/ai` 对话与历史工作台；框中有词时直接按勾选的平台发起流式深度问答，不混入普通网页搜索，只读你选中的四个社区平台。
- **五阶段四平台深度编排**：自动拆解检索词（最多 2 个）→ 四平台并发搜索 → 相关性优先精选最多 10 篇代表原帖 → 深读正文、精选讨论（含二级回复）、B站/抖音原生视频字幕与章节、小红书/抖音图文本地 Windows OCR（也可按模型开启缩略图视觉理解）→ 流式输出结构化 GFM 回答（表格、围栏代码块与可点击 `[S1]` 引用角标）及追问建议。
- **分歧对照与文字重合检测**：选购、对比、体验类问题会要求模型标注共同结论、分歧条件与反例；自动检测送入模型的正文/摘要重合度并给出「核对原文」筛选；支持展开资料栏切换海报网格/列表核对原帖节选与评论。
- **多会话并发与工作台体验**：最多支持 4 个不同 AI 对话并发运行（左侧按「今天 / 7 天内 / 30 天内 / 更早」分组并实时展示「回答中」状态）；锁定全视口无外层滚动；历史支持全文检索并直达命中轮次；支持选中回答分享为本机生成的多轮 PNG 长图。
- **多 Key 本机加密与就地切换**：在「设置 · AI 模型」配置多组 OpenAI 兼容服务（DeepSeek、Gemini、OpenAI 或自定义接口），API Key 使用 Windows DPAPI（CurrentUser）加密存于本机；支持测试连接，以及在输入区右下角直接切换模型、调整推理强度（默认 / 低 / 中 / 高）。

### 2. 选中原帖提问对比 & 追踪搜索

- **定向提问与对比**：在搜索结果、本地/跨平台收藏或观看历史中点「选择」，勾选最多 10 篇原帖即可发起「向 AI 提问」或「AI 对比」，追问默认严格限定在所选原帖范围内，也可单轮手动勾选允许补搜。
- **追踪搜索**：在结果页点「追踪搜索」保存到首页「我的追踪」，随时按原有平台、筛选条件与排序手动检查更新，查看「新发现」来源，并可一键让 AI 对比上次样本与新发现。

### 3. 跨平台聚合搜索与站内阅读

- **四平台并行 & 纯 Python 签名**：小红书、抖音、B站、知乎同时检索，单平台失败或限流不影响其他平台；知乎 `x-zse-96` 与抖音 `a_bogus` 已改为纯 Python 实现免除 `execjs` 子进程开销，抖音具备登录态与 `msToken` 时优先走无浏览器 `session_api` 快速通道并自动回退。
- **更顺手的浏览与筛选**：支持「综合 / 最新 / 互动」排序、跨平台同内容去重、单平台 `⟳` 重搜、知乎同问题多回答聚合卡片、结果内关键词与空格分隔排除词、零结果时按可找回条数一键放宽条件、`/` 快捷键与上下键选最近搜索。
- **站内阅读与连续翻篇**：在抽屉或全屏直接阅读知乎回答/文章、小红书图文、抖音/B站视频文字与评论；支持左右键连续翻篇并记忆位置与字号；回首页保留上次搜索结果，可随时「查看上次搜索」回到原位。

### 4. 本机统一搜索、收藏与历史

- **本机统一搜索（`#/local-search`）**：一次同时检索本地收藏、跨平台同步收藏、观看历史、收藏备注与 AI 对话，支持多词、排除词与分类筛选，命中 AI 对话可直接跳转到对应轮次。
- **本地收藏与跨平台归档**：收藏与备注保存在本机 SQLite（`%LOCALAPPDATA%\SiYe\data\library.db`），上限 500 条、备注最多 1000 字；支持自建收藏夹、5 秒内撤销删除、JSON 备份恢复、CSV（带 UTF-8 BOM）/ Markdown 导出与只读跨平台收藏同步。

### 5. 隐私与本地优先

- **本机隔离服务**：桌面端只监听 `127.0.0.1:8080`，并校验本机页面来源（防跨站请求与 DNS rebinding）；账号 profile、缓存、收藏、历史与 AI 对话均保存在本机。
- **透明的 AI 数据边界**：普通搜索与本机搜索不触发 AI；只有主动发起 AI 对话或测试连接时，才会把当前问题与本轮读取的资料（以及手动开启「图片理解」时的前两张缩略图）发送给你配置的模型服务，可能产生模型服务商费用。

> **从 v1.2 升级提示：** v1.3 移除了旧版「研究空间与总笔记」「独立扩展管理（SiYe-AI）」和「本地 faster-whisper 视频转写」，整合为更直接的内建 AI 模式。如需保留 v1.2 的旧问答和空间笔记，请按 [旧版数据导出说明](docs/features/ai-mode.md#从旧版导出问答和空间笔记) 运行 `scripts/export_legacy_research.py` 导出为 Markdown 与 JSON。

## 支持平台

| 平台 | 聚合搜索 | AI 深度阅读支持 |
| --- | --- | --- |
| 小红书 | ✅ | 正文、讨论、图片本地 OCR / 可选视觉读图 |
| 抖音 | ✅ | 描述、讨论、原生字幕与视频章节、图集 OCR / 视觉 |
| Bilibili | ✅ | 简介、讨论、分集原生字幕与 `view_points` 章节 |
| 知乎 | ✅ | 回答与文章正文、多回答聚合、讨论与回复 |

其他平台不在当前正式支持范围内。各平台返回的字段略有差异，见「已知限制」。

## 搜索与 AI 流程

```text
关键词 → 四平台并行搜索 → 统一结果模型 → 摘要补全 / 去重分组 / 排序 → 聚合结果页
                                                                       ↓
                        AI 模式：拆词 → 检索 → 精选 ≤10 篇 → 深读正文/评论/字幕/OCR → 流式带引用回答
```

## 快速开始

- **普通用户**：下载 Windows 安装器，按[使用说明](docs/使用说明.md)操作。
- **开发者**：从源码运行，见下面「从源码运行」。

两种方式使用同一个地址：`http://127.0.0.1:8080`。

> **先连接你常用的 1–2 个平台**：在「设置 · 账号与登录」点对应平台的「扫码登录」，程序会在本机打开一个浏览器窗口，
> 用对应平台的手机 App 扫码即可。搜索时只勾选已连接的平台，其他平台以后再添加。不需要安装任何插件。
> 如果你已经在 Chrome / Edge 里登录过这些平台，也可以选择装随包的浏览器扩展（`browser_extension/`）
> 一键同步登录状态 —— 这是**可选加速方式**，不装也能用扫码登录。

### 普通用户：Windows 安装器

1. 从 [Releases](https://github.com/KellenGO/SiYe/releases) 下载并运行 **`SiYe-Setup-Windows-x64.exe`**；安装器按当前用户安装，不需要管理员权限；
2. 安装完成后启动「四野」，以后可从开始菜单或你选择创建的桌面快捷方式打开；
3. 浏览器会自动打开；接受使用须知后，可点欢迎卡上的「带我试一次」，跟随新手引导连接平台并搜索。

需要免安装运行时，Releases 仍提供 `SiYe-Windows-x64.zip`。便携版必须完整解压，再双击其中的 `四野.exe`。

新手引导可以「这次跳过」，也可以勾选「以后不再自动提示」后关闭；完成教程后不再自动出现。在「帮助」页可随时重新开始。

关掉页面后程序仍在后台运行；右键右下角托盘图标可「打开四野 / 打开日志目录 / 退出四野」。想看控制台输出时，也可以直接双击同目录的 `SiYe.exe`（同一份程序，带控制台，也是后端与平台 worker 的实际入口）。安装包已含 Python runtime、后端和 Web UI，默认监听 `127.0.0.1:8080`，使用系统 Chrome / Edge。

### 从源码运行

需要 Python 3.11+、[uv](https://docs.astral.sh/uv/)、Chrome / Edge（或 Playwright Chromium）；前端开发另需 Node.js 20+。

```shell
uv sync                              # 安装依赖
uv run playwright install chromium   # 可选：安装 Playwright Chromium
MediaCrawler.bat                     # 有 dist/SiYe/四野.exe 时直接启动，否则走源码启动
```

也可以手动启动后端与前端：

```shell
uv run uvicorn api.main:app --host 127.0.0.1 --port 8080 --reload
cd webui && npm ci && npm run dev     # 开发，默认 http://localhost:5173
cd webui && npm ci && npm run build   # 构建，产物在 webui/dist/
```

> **多个 check-out 并行跑？** 设置环境变量 `SIYE_PORT` 换端口即可（产品默认 8080）。`api/main.py`、`desktop_main.py`、`MediaCrawler.bat`、`scripts/start.ps1`（`-Port` 参数）与 `webui` 的开发代理都读同一个变量。例如 `set SIYE_PORT=8090` 后再启动。

### 常见启动问题

- **8080 端口被占用**：关掉已经运行的本项目实例；程序不会强制抢端口，也不会自动换端口。确实要同时跑两个，用 `SIYE_PORT` 给其中一个换端口；浏览器扩展只认 8080，换端口的那份请用应用自带扫码登录。
- **提示缺少 `webui/dist`**：进 `webui` 执行 `npm ci` 和 `npm run build`。
- **环境显示 degraded**：看账号设置里的 Platform Doctor；Redis、账号验证或浏览器状态异常不一定会阻止公开搜索。
- **搜索任务失败或结果不完整**：单个平台失败不会阻止其他平台返回结果，可在结果页对失败平台单独重试（`⟳`）。

## 账号登录

四野支持两条登录路径，可以在「设置 · 账号与登录」里混用：

**① 应用自带扫码登录（推荐，默认路径）**

1. 打开「设置 · 账号与登录」，在平台卡片上点「扫码登录」；
2. 程序用系统 Chrome / Edge 打开一个可见窗口，用对应平台的手机 App 扫码；
3. 扫码成功后程序会立刻验证这次会话，验证通过才写入登录状态，卡片状态变为「登录已确认」。先连接常用平台即可，不要求四个平台全部登录。

**② 浏览器扩展同步（可选加速）**

如果浏览器里已经有现成的登录状态，装一次扩展可以省掉扫码：

1. 浏览器打开 `chrome://extensions`（Edge 为 `edge://extensions`），开启「开发者模式」；
2. 点「加载已解压的扩展程序」；安装版选择 `%LOCALAPPDATA%\Programs\SiYe\browser_extension`，便携版选择 `SiYe/browser_extension/`；
3. 在浏览器里登录对应平台，回到「账号与登录」点「从浏览器同步」。

两条路径写入同一个 profile，互不冲突；同一时间只处理一个登录或搜索（后端排他保护）。登录状态每次启动会自动复核已有 profile，详情见 [`browser_extension/README.md`](browser_extension/README.md)。

## 项目架构

```text
Web UI（含 AI 工作台 / 扫码登录）/ 浏览器插件（可选）
   ↓（127.0.0.1 来源校验）
FastAPI（搜索编排 / 内建 AI 模式 / 站内阅读 / 本地 SQLite 存储）
   ↓
隔离 worker 进程（纯 Python 签名 + Playwright 回退 + Windows OCR 子进程）→ 四平台适配层
```

技术栈：Python 3.11+ + FastAPI / Uvicorn + React 18 / Vite / TypeScript + Playwright + SQLite。

Provider fallback 只复用已有平台路径：小红书与 B 站可回退浏览器，知乎可回退页面路径，抖音在具备登录态与 `msToken` 时优先走无浏览器 `session_api` 通道并按需回退。

## 测试

```shell
uv run pytest -q                     # 后端回归测试
cd webui && npm run test:search      # 前端搜索/AI/筛选纯逻辑测试
cd webui && npm run lint && npm run build
```

CI 在 push / PR 到 `master` 时运行后端测试、前端测试与 build；`v*` tag 会自动跑干净环境 EXE 烟测与安装器静默安装/卸载烟测并发布 GitHub Release。

## 已知限制

- **各平台字段不一致**：小红书、抖音搜索不返回播放量；知乎不返回收藏数；B 站投币数只在详情里。跨平台收藏读的是收藏列表接口，字段比搜索更少。
- 平台访问策略、登录要求和返回字段可能变化，搜索与站内阅读稳定性取决于平台当前状态（知乎部分真实会话仍可能返回 403，受限时请用原文入口）。
- **AI 结论需人工核对**：AI 回答、分歧对照与文字重合提示依赖模型自身能力与当时取到的原帖/评论样本，不能保证每项判断准确；无原生字幕的视频不再提供本地音频转写，会如实标出字幕缺口。
- **Windows 本地 OCR 组件**：图文文字识别依赖 Windows 10/11 系统自带中文 OCR 语言组件；缺少该组件时会提示原因，可改为在模型设置中按需开启「图片理解」。
- CI 不进行真实平台搜索或真实付费大模型调用；真实账号风控与不同大模型服务商的适配需在本地实测确认。

## 问题反馈

在应用「帮助」页点「复制诊断信息」，预览后自行粘贴到 [GitHub Issues](https://github.com/KellenGO/SiYe/issues)。也可下载诊断 JSON；报告仅含本机环境、状态、时间及数量，不包含 Cookie、昵称、搜索词、内容、文件路径、API Key 或完整日志。

## 移动端

### iOS（本仓库）

原生 SwiftUI 客户端，目标 iOS 27.0，最低部署 iOS 17.0。工程在 [`ios/`](ios/)，功能与边界见 [iOS 客户端](docs/features/ios-client.md)。

| 首页与热搜 | 本地收藏 | 账号连接 | 外观与设置 |
| :---: | :---: | :---: | :---: |
| ![iOS 首页](docs/images/ios/home.png) | ![iOS 收藏](docs/images/ios/favorites.png) | ![iOS 账号](docs/images/ios/accounts.png) | ![iOS 设置](docs/images/ios/settings.png) |

- B站与知乎走原生请求（B站 WBI 签名、知乎 `x-zse-96` 均在设备端重算）；
- 小红书与抖音通过 App 内隐藏的官方网页读取已渲染结果，不重算随时会变的签名；
- 收藏、稍后再看、自建收藏夹、备注、历史与设置只保存在本机；
- 不含云端服务，不保存账号密码，不代过验证码（iOS 第一版暂不含桌面端的 AI 模式与远程收藏同步）。

**自己打包与自签：**

1. 在 GitHub 仓库的 **Actions → iOS Client → Run workflow**（或直接推送 `ios/**`），等 `Build app and package IPA` 完成；
2. 在该次运行页面底部下载构建产物 `siye-ios`（压缩包内是 `SiYe-iOS-unsigned.ipa`）；
3. 用 AltStore / Sideloadly / TrollStore 等工具用自己的 Apple ID 重签并安装，或者在你的 Mac 上用 Xcode 打开 `ios/SiYe.xcodeproj`，在 Signing & Capabilities 选自己的 Team、把 Bundle ID 改成你自己的，然后直接运行到真机或归档导出 IPA；
4. Bundle ID 默认 `com.kellengo.siye`，最低 iOS 17.0，目标 iOS 27.0。

也可以用命令行（macOS + Xcode 27）：

```bash
xcodebuild build -project ios/SiYe.xcodeproj -scheme SiYe -configuration Release \
  -sdk iphoneos -destination 'generic/platform=iOS' -derivedDataPath ios/build \
  CODE_SIGNING_ALLOWED=NO
# 未签名 IPA = 用 Payload/SiYe.app 打包成 zip 后改名 .ipa（CI 的 Package unsigned IPA 步骤就是这么做的）
```

核心逻辑（签名、解析、排序、去重、收藏库、网页脚本解析）是纯 Swift 包 `ios/SiYeCore`，不依赖 Xcode，可在 Windows / Linux 上 `swift test`（已有 127 项测试）；App 层与真机/模拟器构建由 CI 的 `xcode-27` 运行器验证。

### Android（独立仓库）

同一聚合搜索方向的 Android 客户端由 MMY 独立开发与维护：

- **[OpenScope Android](https://github.com/metaMMY07/MediaCrawler)** —— Kotlin + Jetpack Compose + Material 3，面向 B站 / 知乎 / 小红书；在 App 内的官方页面登录，不依赖 PC、Termux 或 root。
- 下载：<https://github.com/metaMMY07/MediaCrawler/releases/latest>

两边代码库、发布节奏与支持平台各自独立（桌面端含抖音），问题请到对应仓库反馈。移动端同样适用上游的非商业学习许可。

## 与原 MediaCrawler 的关系

本项目基于 / fork 自 [NanmiCoder/MediaCrawler](https://github.com/NanmiCoder/MediaCrawler)。感谢原作者提供底层多平台采集能力和项目基础。

当前仓库在其基础上开发并维护跨平台聚合搜索与 AI 深度阅读产品，包括统一结果模型、内建 AI 模式、站内阅读、本机统一搜索、Provider Chain、排序、Hydration、去重分组、缓存、账号状态、Windows 安装包和原生 iOS 客户端等能力。上游更新会根据需要选择性吸收。

本项目的修改与新增部分同样适用上游的非商业学习许可；上游的版权声明与 LICENSE 全文保留在仓库根目录，二次分发时请一并保留。

## License / Disclaimer

本项目保留 MediaCrawler 的 [NON-COMMERCIAL LEARNING LICENSE 1.1](LICENSE)。使用本项目之前请阅读许可证全文。

- **可以**：在个人学习、研究、非商业用途下免费下载、安装、使用，以及复制、修改、合并代码（须保留版权与许可声明）。
- **不可以**：任何商业用途或盈利活动；商用须取得版权所有者书面同意。
- **不可以**：大规模抓取，或干扰、破坏目标平台的正常运营。
- **不可以**：删除或篡改上游版权声明与许可证全文。
- 软件按「现状」提供，不提供任何明示或暗示的担保；因违规使用造成的一切后果由使用者自行承担。
- 本项目与各目标平台没有任何隶属、合作或授权关系，平台名称与商标归各自权利人所有。
- 不得侵犯他人隐私、知识产权或其他合法权益。
- 不得用于任何违法或未经授权的用途。
- 商业使用必须遵循原许可证要求，并取得版权所有者的必要书面授权。

本 README 介绍的是当前仓库的聚合搜索产品。底层能力的来源、版权和许可限制仍以本仓库的 `LICENSE` 文件及 [上游仓库](https://github.com/NanmiCoder/MediaCrawler) 的 attribution 为准。
