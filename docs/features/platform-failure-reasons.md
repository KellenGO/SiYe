# 平台没搜到时的原因提示

## 一句话

某个平台这一轮没搜到内容时，状态条显示简短原因和错误码。需要重新登录时可直接进入账号设置，冷却期间可以看到剩余秒数。临时提醒会说明搜索范围的变化。

## 代码入口

| 职责 | 位置 |
|---|---|
| 哪些状态算"没搜到"（含 0 条 `empty`） | `webui/src/components/search/SearchPage.tsx` 的 `FAILED_PLATFORM_STATUSES` |
| 同轮合并通知及偏好更新 | `webui/src/components/search/SearchPage.tsx` 的 `SearchPage`、`handledFailureKeys` 和 `rememberHandledFailure` |
| 短原因、悬停摘要、重试与账号设置入口 | `webui/src/components/search/PlatformStatus.tsx` 的 `PlatformStatus` |
| 错误码和开发排查说明 | `webui/src/lib/failureCodes.ts` 的 `failureCodeFor`、`FAILURE_CODES` |
| 平台自报原因（抖音：0 条时区分"匿名/已登录"） | `aggregate_search/worker.py` 的 0 结果分支 |
| 把 worker 的 `error_summary` 透传到响应 | `api/services/search_job_manager.py`（`_read_worker_output` 的 status 分支） |
| 抖音搜索响应的安全诊断字段 | `media_platform/douyin/client.py`（`last_search_diag`） |

## 关键决定

- **0 条算搜索失败**（用户要求）：`empty` 与 failed / timed_out / rate_limited / login_required
  同等待遇 —— 弹提示 + **自动取消勾选并写进持久化偏好**（下次不白搜一遍）。
  代价是"关键词真的没内容"也会被取消勾选，用户已确认接受这一取舍。
- 状态条只显示当前平台的简短原因与错误码。冷却倒计时替代短原因，已取消的任务仍显示取消状态。悬停时优先展示平台自报的安全摘要 `error_summary`，缺失时使用简短原因。摘要不得包含 Cookie、URL 或原始响应。
- 部分平台没有结果时，成功返回的内容照常展示。全部失败时仅增加一行总提示，具体原因和操作统一留在状态条。开发排查步骤保留在错误码表。
- **抖音 0 条分两种情况**：
  - 匿名公开搜索（`pong` 未通过但开了 `allow_public_search`）→ `login_required`，提示去登录；
  - 已登录 → `empty` + `error_summary = "疑似平台风控"`。
  实测（2026-09-19，两个关键词）该平台的软风控签名是
  `status_code=0 / data 为空 / has_more=0 / logid 有 / 页面 xmst 有值` ——
  服务端正常应答但内容为空，换词与重新登录都无效。详见
  `docs/decisions/2026-09-19-单独获取某个平台.md`。
- **不做"连续空结果就冷却"**：`empty` 可能只是这个词没内容，加冷却会误伤正常搜索。
- 搜索结束后，状态条仅保留仍有状态需展示的平台。成功平台的结果数量由平台标签呈现；有冷却或重试进行时仍显示对应状态。

## 已知坑 / 边界

- 同一轮的失败平台合成一条品牌色通知，列出平台和对应错误码。桌面显示在顶栏下方居中，窗口不超过 700 像素时改放底部，给导航和搜索框留出空间。通知 6 秒后自动消失，也可手动关闭。全局只挂一个 `<Toaster>`。
- 同一时间只保留最新的搜索失败通知。若有平台需要登录，通知提供一个「前往账号设置」按钮，关闭后仍可从状态条进入。
- 提示的"每轮只弹一次"靠**模块级** `handledFailureKeys`（不是组件 ref）：切页再回来会重新挂载组件，
  ref 挡不住重复弹窗。
- 只有**确实勾着**的平台才会被自动取消勾选；补看一个没勾选的平台失败时，
  文案是「这次没有取到内容」而不是「已自动取消勾选」。
- worker 的 `error_summary` 以前在 manager 侧被丢掉（只读 `status`）—— 新增状态字段时
  记得同时改 `_read_worker_output` 的透传，否则前端永远看不到原因。
- **平台私有错误码不能直接进响应模型**：worker 会把 `session_expired` / `restricted` /
  `malformed_response` 这类 `safe_code` 当作错误类型抛出来，而 `PlatformStatusInfo.status`
  是 `Literal`。以前整条 job 查询会 500。现在 `aggregate_search/models.py` 的
  `platform_error_status()` 统一收敛（登录类 → `login_required`，限流类 → `rate_limited`，
  其余 → `failed`），worker 落状态和 `set_platform_status` 两处都过一遍；新增错误码时
  先看映射表，别只在 worker 里加分支。
- 平台状态条 `<small>` 显示的是原因，完整内容同时进 `title`；`tests/test_webui_ui_contract.py`
  有契约盯着这两点。

## 测试怎么跑

- `pytest -q tests/test_webui_ui_contract.py`（0 条进失败集合、原因取值、i18n 键）
- 前端构建后运行 `scripts/platform_status_smoke.py`，用模拟任务验证部分和全部失败、单次提示、取消勾选、冷却及登录入口。
- `pytest -q tests/test_search_worker_supervisor.py`（假 worker 上报 `empty` + `error_summary`
  能到达响应；日志尾部输出）
- `pytest -q tests/test_douyin_search_diag.py`（抖音诊断字段只记形状、不记凭据值）
