# 功能地图

一行一个功能 → 详细文档 + 主要代码入口。**新增功能请在这里加一行。**
（项目背景、硬规则、环境坑见根目录 `AGENTS.md`。）

| 功能 | 文档 | 主要代码入口 |
|---|---|---|
| 核心 AI 模式（搜索框右置入口 + 四平台流式直答与对话） | [features/ai-mode.md](features/ai-mode.md) | `api/services/ai_mode.py`、`api/routers/ai.py`、`webui/src/components/ai/AiModePage.tsx`、`webui/src/components/accounts/AiSettings.tsx` |
| 选中原帖提问与对比、按轮补搜 | [features/ai-mode.md](features/ai-mode.md) | `api/schemas/ai.py`、`api/services/ai_mode.py`、`api/routers/ai.py`、`webui/src/lib/aiSelection.ts`、`webui/src/components/search/ResultTabs.tsx` |
| AI 追问补搜、讨论筛选和原生字幕 | [features/ai-mode.md](features/ai-mode.md) | `api/services/ai_mode.py`、`api/services/platform_materials.py`、`libs/reading_douyin_captions.js` |
| AI 比较反馈、对照分歧和检查文字重合 | [features/ai-mode.md](features/ai-mode.md) | `api/services/ai_evidence.py`、`webui/src/components/ai/AiSources.tsx` |
| AI 模型可选图片理解 | [features/image-ocr.md](features/image-ocr.md) | `api/services/ai_mode.py`、`api/services/ai_config.py`、`webui/src/components/accounts/AiSettings.tsx` |
| AI 资料封面网格与图文列表、来源核对、展开评论与回复、引用筛选 | [features/ai-mode.md](features/ai-mode.md) | `webui/src/components/ai/AiSources.tsx`、`webui/src/components/search/ResultCard.tsx`、`webui/src/lib/aiMarkdown.ts` |
| 在本机搜索历史提问与回答、定位命中轮次 | [features/ai-mode.md](features/ai-mode.md) | `api/services/ai_store.py`、`webui/src/components/ai/AiModePage.tsx` |
| 站内阅读、知乎问题与多回答、视频播放及评论 | [features/content-reading.md](features/content-reading.md) | `api/services/reading.py`、`webui/src/components/reading/ReadingBody.tsx`、`webui/src/lib/zhihuQuestions.ts` |
| 按筛选后的列表连续阅读、翻篇并返回当前条目 | [features/content-reading.md](features/content-reading.md) | `webui/src/components/search/ResultTabs.tsx`、`webui/src/components/favorites/LocalContentDrawer.tsx` |
| 小红书和抖音图集文字 OCR（本地中文识别 + 多图缓存与分区读取） | [features/image-ocr.md](features/image-ocr.md) | `api/services/research_ocr.py`、`scripts/research_ocr_worker.ps1` |
| 主要页面与内容视图切换动效 | [features/interface-transitions.md](features/interface-transitions.md) | `webui/src/App.tsx`、`webui/src/hooks/useSlidingIndicator.ts`、`webui/src/components/search/ResultTabs.tsx`、`webui/src/components/accounts/AccountsPage.tsx` |
| 界面渲染异常兜底 | [features/ui-error-recovery.md](features/ui-error-recovery.md) | `webui/src/components/layout/AppErrorBoundary.tsx`、`webui/src/main.tsx` |
| 可跳过的新手引导（七步逐页导览，关键步骤带框选高亮） | [features/getting-started.md](features/getting-started.md) | `webui/src/lib/onboarding.ts`、`webui/src/components/help/GettingStarted.tsx`、`webui/src/components/help/GuideSpotlight.tsx`、`webui/src/components/help/GuideExit.tsx`、`webui/src/hooks/useOnboarding.ts`、`webui/src/components/help/HelpPage.tsx` |
| 本机诊断报告与问题反馈 | [features/support-diagnostics.md](features/support-diagnostics.md) | `webui/src/lib/supportDiagnostics.ts`、`webui/src/components/help/SupportDiagnostics.tsx` |
| 本地收藏夹（内置分类 + 自建收藏夹） | [features/favorites-library.md](features/favorites-library.md) | `api/services/library_store.py`、`api/services/library_migration.py`、`webui/src/hooks/useBookmarks.ts` |
| 将多选原帖批量加入本地收藏 | [features/favorites-library.md](features/favorites-library.md) | `webui/src/components/search/ResultTools.tsx` |
| 跨平台收藏同步（分页导入、轻量更新） | [features/remote-favorites-sync.md](features/remote-favorites-sync.md) | `api/services/remote_favorites_store.py`、`api/services/favorites_job_manager.py`、`aggregate_search/favorites_sync.py` |
| 搜索体验（排序 / 去重 / 渐进展示 / 冷却） | [features/search-experience.md](features/search-experience.md) | `webui/src/lib/searchExperience.ts`、`webui/src/lib/platformMeta.ts`、`api/services/result_cache.py` |
| 搜索框快捷键、最近搜索选词和帮助页按键速查 | [features/search-experience.md](features/search-experience.md)、[使用帮助](features/getting-started.md) | `webui/src/components/search/SearchBar.tsx`、`webui/src/components/search/SearchPopover.tsx`、`webui/src/components/help/HelpPage.tsx` |
| 搜索、收藏和历史筛选的排除词 | [features/search-experience.md](features/search-experience.md) | `webui/src/lib/resultTools.ts`、`webui/src/components/search/ResultTabs.tsx` |
| 逐项撤销筛选、按可找回条数放宽条件 | [features/search-experience.md](features/search-experience.md) | `webui/src/lib/filterRecovery.ts`、`webui/src/components/search/ResultTabs.tsx` |
| 保存搜索条件、手动检查与查看新发现 | [features/tracked-search.md](features/tracked-search.md) | `webui/src/lib/trackedSearch.ts`、`webui/src/hooks/useSearchTracks.ts`、`webui/src/components/search/TrackedSearch.tsx` |
| 搜索、收藏与历史的本地筛选（类型、时间、讨论、备注与重复浏览） | [features/search-experience.md](features/search-experience.md)、[收藏](features/favorites-library.md)、[历史](features/watch-history.md) | `webui/src/components/search/ResultTabs.tsx`、`webui/src/lib/resultTools.ts` |
| 环境自检（`/api/health` 与 Platform Doctor） | [features/environment-health.md](features/environment-health.md) | `api/services/environment_health.py`、`webui/src/components/search/PlatformStatus.tsx` |
| 无窗口启动（托盘启动器） | [features/tray-launcher.md](features/tray-launcher.md) | `tray_main.py`、`MediaCrawler.spec` |
| Windows 安装器（默认发布方式） | [features/windows-installer.md](features/windows-installer.md) | `installer/SiYe.iss`、`scripts/build_installer.ps1`、`.github/workflows/release-package.yml` |
| 登录与账号（扩展 / 扫码 / profile） | [features/extension-login.md](features/extension-login.md) | `api/services/accounts.py`、`aggregate_search/worker.py` |
| 许可与免责声明（首次启动接受门） | [features/license-disclaimer.md](features/license-disclaimer.md) | `webui/src/components/license/LicenseDisclaimer.tsx`、`webui/src/App.tsx` |
| 观看历史（自动记录点开看过的内容） | [features/watch-history.md](features/watch-history.md) | `api/services/watch_history_store.py`、`webui/src/components/history/HistoryPage.tsx` |
| 本机统一搜索（一次检索收藏、同步归档、历史、备注与 AI 对话） | [features/local-search.md](features/local-search.md) | `api/services/local_search.py`、`api/routers/local_search.py`、`webui/src/components/localSearch/LocalSearchPage.tsx` |
| 外观与主题色（8 种色 × 深浅） | [features/appearance-themes.md](features/appearance-themes.md) | `webui/src/store/themeStore.ts`、`webui/src/index.css` |
| 界面语言（中英双语、`<html lang>` 与标签页标题跟随） | [features/i18n.md](features/i18n.md) | `webui/src/i18n/index.ts`、`webui/src/components/layout/LanguageSwitch.tsx` |
| 热搜卡片（各平台热词 → 一键聚合搜索） | [features/trending-board.md](features/trending-board.md) | `api/services/trending.py`、`webui/src/components/trending/TrendingBoard.tsx` |
| 返回首页（首页 / 结果页两个视图） | [features/back-to-home.md](features/back-to-home.md) | `webui/src/components/search/SearchPage.tsx`、`webui/src/index.css` |
| 长列表的「显示更多」与「返回顶部」 | [features/long-list-navigation.md](features/long-list-navigation.md) | `webui/src/components/search/ResultTabs.tsx`、`webui/src/components/layout/ScrollToTopButton.tsx`、`webui/src/index.css` |
| 本机接口来源校验（只允许本机页面调用） | [features/local-api-guard.md](features/local-api-guard.md) | `api/routers/local_guard.py`、`api/routers/*.py` |
| 平台没搜到时的原因提示（含疑似风控） | [features/platform-failure-reasons.md](features/platform-failure-reasons.md) | `webui/src/components/search/{SearchPage,PlatformStatus}.tsx`、`aggregate_search/worker.py` |
| 四野 iOS 27.0、站内阅读、开发版反馈、收藏互导与自签 | [features/ios-client.md](features/ios-client.md) · [打包说明](../ios/README.md) | `ios/SiYe/App/AppModel.swift`、`ios/SiYeCore/`、`ios/SiYe.xcodeproj`、`ios/scripts/ios.sh`、`.github/workflows/ios.yml` |

## 其他文档

- [当前协作状态](collaboration.md) —— 写入前核对：当前负责人、修改范围与仍需接手的事项；已完成历史查 Git。
- [`history/2026-09-15-合并后测试版交付.md`](history/2026-09-15-合并后测试版交付.md) —— 本地测试包、验证证据与待实测项目
- [`使用说明.md`](使用说明.md) —— 面向普通用户的操作步骤（网页版 `site/guide.html`）
- [`favorite-metrics.md`](favorite-metrics.md) —— 收藏指标补全的来源与字段
- [`plans/2026-09-18-更新方向与难度评估.md`](plans/2026-09-18-更新方向与难度评估.md) —— 后续更新清单、难度判断与排期
- [`plans/2026-09-18-三项执行方案.md`](plans/2026-09-18-三项执行方案.md) —— Installer 收尾 / 失败提示改弹窗 / 教程补平台勾选的具体做法
- [`plans/2026-09-18-主题色与观看历史.md`](plans/2026-09-18-主题色与观看历史.md) —— 8 种主题色与观看历史的做法与待确认点
- [`plans/2026-09-19-热搜榜方案.md`](plans/2026-09-19-热搜榜方案.md) —— 热搜榜的定位、接口可行性 spike 与分步做法
- [`plans/`](plans/) —— 一次性方案与改造计划（**不是当前行为的依据**，看功能 wiki）
- [`history/2026-09-14-三项功能审查与修复.md`](history/2026-09-14-三项功能审查与修复.md) —— 历史修复记录，当前行为以功能 wiki 为准
- [`repository-map.md`](repository-map.md) —— 目录用途、唯一启动入口与整理边界
- [`CHANGELOG.md`](../CHANGELOG.md) —— 版本更新记录
- [`decisions/`](decisions/) —— 决策记录：为什么这么选

## 发布链路（与功能无关但常要用）

`scripts/build_exe.ps1` → `scripts/package_exe.py`（校验 + 便携 ZIP）→ `scripts/build_installer.ps1`
→ `scripts/exe_clean_room_smoke.py` / `scripts/installer_clean_room_smoke.py`
→ `.github/workflows/release-package.yml`。落地页与使用说明网页在 `site/`（GitHub Pages 自动部署）。

当前 [V1.3.0 发布检查](releases/v1.3.0.md)记录候选包验证及尚待真人确认的边界。
