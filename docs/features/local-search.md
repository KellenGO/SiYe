# 本机统一搜索

## 一句话

在本机一次同时检索「我的收藏」「相关备注」「以前看过（观看历史）」「同步收藏（跨平台收藏归档）」与「AI 对话」五类个人记录，全部在本机完成，不向外部平台或模型服务发送任何记录。

## 代码入口

| 职责 | 位置 |
|---|---|
| 统一本机检索聚合与多词/排除词匹配 | `api/services/local_search.py`（`search_local_data`） |
| 只读本机检索接口（受本机来源守卫保护） | `api/routers/local_search.py`（`query_local_search`） |
| AI 会话存储依赖注入入口 | `api/services/ai_mode.py`（`get_ai_store`） |
| 前端解析与请求封装 | `webui/src/lib/localSearchApi.ts`（`fetchLocalSearch`、`toLocalSearchResponse`） |
| 复用搜索框关键词 | `webui/src/components/search/SearchBar.tsx`（`SearchBar`）、`webui/src/App.tsx`（`searchLocally`） |
| 本机搜索页面与详情/AI 跳转 | `webui/src/components/localSearch/LocalSearchPage.tsx`（`LocalSearchPage`） |
| 顶栏入口、路由与按轮定位跳转 | `webui/src/components/layout/Header.tsx`、`webui/src/App.tsx`、`webui/src/components/ai/AiModePage.tsx` |

## 关键决定

- 首页和结果页的「搜本机」带入当前搜索词，从全部分类和平台开始。顶栏「本机搜索」沿用本次打开应用期间的本机检索条件，进入 AI 对话再返回也会保留这些条件。检索条件仅保存在页面内存，刷新即清空。
- 空搜索框下可直接点某个分类限定范围，再点一次取消。「清除筛选条件」重置分类、平台和排除词，保留关键词。

- **纯本机只读边界**：`GET /api/local-search` 只查询本机 SQLite（收藏库、跨平台收藏归档、观看历史）与本机 AI 对话 JSON，不发起平台请求，不调用模型，不写入或修改任何数据。路由挂有 `local_request` 来源校验，拒绝外部或跨站请求。
- **不暴露 AI 私有上下文**：搜索 AI 对话仅匹配对话标题以及各轮用户的提问与回答，不读取或匹配 `sources`、`context_text`、签名链接或密钥字段，沿用 `api/services/ai_store.py` 的隐私边界。
- **统一全半角与多词过滤**：使用 NFKC 归一与小写折叠；空格分隔的多个关键词须在同一条目的可见文本或备注/收藏夹名中全部命中，排除词任一命中即过滤。支持按分类（全部 / 我的收藏 / 相关备注 / 以前看过 / 同步收藏 / AI 对话）与平台筛选。
- **「相关备注」单独归类**：只筛选本身写有备注且备注内容命中检索词的收藏条目，方便回找当年记下的判断；点击条目可直接打开详情抽屉阅读或编辑备注。点击命中的 AI 对话会直接打开对应对话并滚动定位到命中的轮次。

## 测试怎么跑

- 后端：`tests/test_local_search.py` 与 `tests/test_local_origin_guard.py` 覆盖五类数据命中、备注限定、跨账号去重、多词全半角、排除词、平台筛选、AI 私有字段隔离与跨站拦截。
- 前端：`webui/tests/localSearchApi.test.ts` 验证响应解析、畸形条目容错与安全链接过滤。
- 构建前端后运行 `.venv/Scripts/python.exe scripts/local_search_smoke.py`，使用本机临时库与 Edge 浏览器校验空态概览、多词+排除词检索、备注详情抽屉、AI 轮次跳转及窄屏排版。
