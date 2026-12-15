# 四野（SiYe）

Windows 本机跨平台社交搜索与 AI 深度阅读工具。一次搜索 **小红书、抖音、Bilibili 和知乎**，汇集图文、视频、回答与评论，并内置四平台 AI 模式，自动深读原帖后输出带 `[S1]` 引用的结构化结论。

> 产品中文名**四野**，对外与仓库标识均为 `SiYe`。  
> [下载最新版本](https://github.com/KellenGO/SiYe/releases) · [使用说明](docs/使用说明.md) · [推广落地页](https://kellengo.github.io/SiYe/) · [更新日志](CHANGELOG.md) · [功能文档](docs/index.md)

## 产品截图

**全新极简首页**：四平台范围切换、Google 风格搜索框与「AI 模式」直达入口、「我的追踪」、最近搜索与热搜榜。

![首页：搜索入口、我的追踪、最近搜索与热搜榜](docs/images/shot-home.png)

**内建 AI 模式工作台**：按时间分组的历史对话、GFM 表格与带 `[S1]` 可点击引用的流式结论，底部就地切换平台、模型与推理强度。

![AI 模式工作台：四平台流式直答、GFM 表格与原帖引用](docs/images/shot-ai-mode.png)

**AI 资料核对与重合检测**：展开本轮读取的原帖封面网格，支持按「已引用 / 有讨论 / 仅摘要 / 文字重合」筛选核对原帖节选与评论。

![AI 资料核对：封面网格、讨论统计与文字重合提示](docs/images/shot-ai-sources.png)

| 聚合搜索与多选 AI 对比 | 站内阅读与评论回复 |
| --- | --- |
| ![聚合搜索结果与多选操作栏](docs/images/shot-search.png) | ![站内阅读抽屉与评论回复](docs/images/shot-reading.png) |

| 本机统一搜索（收藏 / 历史 / 备注 / AI 对话） | 本机收藏夹与分类整理 |
| --- | --- |
| ![本机统一搜索页](docs/images/shot-local-search.png) | ![本地收藏夹分类视图](docs/images/shot-favorites-grid.png) |

| AI 模型多配置管理（DPAPI 加密） | 账号连接与平台登录 |
| --- | --- |
| ![设置：AI 模型配置](docs/images/shot-settings-ai.png) | ![设置：账号与登录](docs/images/shot-settings-account.png) |

<details>
<summary>查看更多截图：收藏列表、观看历史与浅色外观设置</summary>

| 本机收藏：列表视图 | 观看历史（含多次浏览标记） | 外观与首页设置（浅色） |
| --- | --- | --- |
| ![本机收藏列表视图](docs/images/shot-favorites.png) | ![观看历史页面](docs/images/shot-history.png) | ![设置：外观与首页](docs/images/shot-appearance-light.png) |

</details>

> 截图均使用脱敏示例数据与生成封面，仅用于展示界面结构与交互。

## 功能补充

除上方截图外，v1.3.0 的核心能力补充如下：

- **AI 五阶段四平台深读**：自动拆词并并行检索所选平台，按相关性精选最多 10 篇原帖深读正文、热评（含二级回复）、B站/抖音原生视频字幕与章节，以及小红书/抖音图文本地 Windows OCR（或按模型开启缩略图视觉读图）；支持最多 4 个 AI 对话并发、历史全文检索与多轮对话 PNG 长图分享。
- **选中原帖对比 & 追踪搜索**：在搜索结果、收藏或历史中勾选最多 10 篇帖子即可发起「向 AI 提问 / AI 对比」（默认仅限所选样本，可单轮勾选补搜）；搜索页「追踪搜索」可保存至首页随时查新并用 AI 对比新发现。
- **签名与阅读体验优化**：知乎 `x-zse-96` 与抖音 `a_bogus` 已改为纯 Python 实现免除 `execjs` 开销，抖音具备登录态与 `msToken` 时优先走无浏览器快速通道；支持站内左右键连续翻篇、`/` 快捷键、零结果筛选放宽建议与返回首页保留上次搜索现场。
- **本地优先与隐私边界**：桌面端仅监听 `127.0.0.1:8080` 并校验本机来源，收藏、历史与对话存于 `%LOCALAPPDATA%\SiYe\data\library.db`，多组 OpenAI 兼容 API Key 使用 Windows DPAPI 加密存于本机；普通搜索与本机搜索不触发 AI，只有主动发起 AI 对话时才会把问题与本轮资料发往所配模型服务。
- **v1.2 升级提示**：v1.3 移除了旧版研究空间、`SiYe-AI` 独立扩展与本地 `faster-whisper` 转写；旧版空间笔记与问答可通过 `scripts/export_legacy_research.py` 导出为 Markdown 与 JSON。

## 快速开始

### Windows 安装（推荐）

从 [Releases](https://github.com/KellenGO/SiYe/releases) 下载 **`SiYe-Setup-Windows-x64.exe`** 安装运行（或下载 `SiYe-Windows-x64.zip` 完整解压后双击 `四野.exe`），默认在浏览器打开 `http://127.0.0.1:8080`，依赖本机已有的 Chrome 或 Edge。

首次使用在「设置 · 账号与登录」通过应用自带「扫码登录」连接常用 1–2 个平台即可，也可选装 `browser_extension/` 扩展从浏览器一键同步登录态；详细教程见 [使用说明](docs/使用说明.md)。

### 从源码运行

需要 Python 3.11+、[uv](https://docs.astral.sh/uv/)、Chrome / Edge（或 Playwright Chromium）；前端开发另需 Node.js 20+：

```shell
uv sync                              # 安装依赖
uv run playwright install chromium   # 可选：安装 Playwright Chromium
MediaCrawler.bat                     # 启动应用（多实例并行可先设置 SIYE_PORT 换端口）
```

<details>
<summary>手动启动后端、构建前端或换端口</summary>

```shell
uv run uvicorn api.main:app --host 127.0.0.1 --port 8080 --reload
cd webui && npm ci && npm run dev     # 前端开发（默认 http://localhost:5173）
cd webui && npm ci && npm run build   # 构建前端产物到 webui/dist/
```

多工作区并行运行时设置 `SIYE_PORT=8090` 即可，前后端与启动脚本共用该端口变量。

</details>

## 技术栈与测试

Python 3.11+ · FastAPI / Uvicorn · React 18 / Vite / TypeScript · Playwright · SQLite（隔离 worker 子进程 + 纯 Python 签名 + Windows OCR 子进程）。

```shell
uv run pytest -q                     # 后端回归测试
cd webui && npm run test:search      # 前端搜索/AI/筛选纯逻辑测试
cd webui && npm run lint && npm run build
```

## 已知限制与反馈

- **平台字段与风控差异**：小红书、抖音搜索不返回播放量，知乎不返回收藏数；平台策略与风控可能影响稳定性（知乎部分真实会话仍可能返回 403，受限时请通过原文链接在平台查看）。
- **AI 与图文/字幕边界**：AI 结论、分歧对照与重合提示供参考，需结合原帖核对；无原生字幕的视频不再提供本地音频转写；图文 OCR 依赖 Windows 10/11 自带中文 OCR 组件（缺失时可按需开启模型「图片理解」）。
- **问题反馈**：在应用「帮助」页点击「复制诊断信息」（不含 Cookie、密码、内容或 API Key），粘贴提交到 [GitHub Issues](https://github.com/KellenGO/SiYe/issues)。

## 相关项目与许可

- **Android 同方向项目**：由 MMY 独立开发维护的 [OpenScope Android](https://github.com/metaMMY07/MediaCrawler)（Kotlin + Jetpack Compose，支持 B站 / 知乎 / 小红书，发布与问题反馈独立）。
- **上游致谢**：本项目基于 [NanmiCoder/MediaCrawler](https://github.com/NanmiCoder/MediaCrawler) 演进，在其多平台底层能力之上构建了跨平台聚合搜索、内建 AI 模式、站内阅读、本机统一搜索与 Windows 安装包等产品能力。
- **开源协议**：沿用 [NON-COMMERCIAL LEARNING LICENSE 1.1](LICENSE)，仅限个人学习、研究与非商业用途（不得用于商业盈利、大规模抓取或侵权用途，二次分发须保留原作者版权与许可证全文）。
