# 追踪搜索

在结果页选好平台标签、排序和筛选，等搜索及详情补全结束后点「追踪搜索」。回到首页的「我的追踪」，点「检查更新」按同样条件重搜。展开一条追踪可查看条件、最近一次检查的新来源、原帖链接，也可以取消追踪。

## 范围

- 「全部」标签保存本次实际请求的平台，单一平台标签只保存该平台。每次检查采用当时的每平台数量设置，跳过短期结果缓存，遵守原有冷却、登录和并发限制。打开首页不会启动检查。
- 首次保存会记住本轮及前面批次中匹配的来源。按平台和内容 ID 识别，跨平台合并卡片里的各版本单独计数。每条追踪保留最近 5,000 个匹配身份。新发现指当前窗口中首次遇到的来源，可能包含旧帖。普通搜索、换一批、单平台重试不会更新记录。
- 检查只比较这次手动重搜返回的内容。部分失败时只计已成功或明确返回空的平台，并显示不完整提示。整轮失败、取消、旧任务回包、后到的过期检查均不替换记录。「只看新发现」可一键切回全部匹配。
- 追踪按关键词、平台集合与筛选条件去重。更换排序不会创建重复追踪。取消后会移除这条追踪的记录，保留收藏和浏览历史。
- 记录仅保存在当前浏览器、当前站点的本地存储中。保留筛选条件、检查时间、来源身份、最近新增的简短摘要和两次少量样本，不保留带签名的封面及链接查询参数。清除站点数据会清除追踪。存储不可用会提示。

## 代码入口

- 在更新结果里，或在首页「我的追踪」的「检查更新」旁直接点「AI 对比两次发现」，可预览并修改问题，发送后才开始读取。`webui/src/lib/trackedSearch.ts` 的 `comparisonPosts` 按保存的排序，从上次样本和本次新发现中各选最多 5 篇链接合规的原帖，两组都有资料时才显示入口。原文与评论反映读取时的内容，不代表历史版本。详情见[选中问答](ai-mode.md)。

- `webui/src/lib/trackedSearch.ts` 的 `createTrack`、`refreshTrack`、`freshResults` 和 `readTracks` 管理样本、去重与本地存储格式。
- `webui/src/hooks/useSearchExperience.ts` 的 `handleFullSearch` 返回已接受的任务编号。`webui/src/hooks/useSearchTracks.ts` 的 `useSearchTracks` 用任务编号与检查前的记录核对结果。
- `webui/src/components/search/SearchPage.tsx` 的 `refreshTrackedSearch` 恢复条件并发起检查。`webui/src/components/search/TrackedSearch.tsx` 的 `TrackAction`、`TrackedSearchShelf`、`TrackDelta` 分别提供追踪入口、首页和结果视图。
- `webui/tests/trackedSearch.test.ts` 与 `scripts/tracked_search_smoke.py` 覆盖去重、迟到任务、取消、重新加载和窄屏交互。
