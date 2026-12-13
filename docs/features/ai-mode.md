# 核心 AI 模式

## 一句话

保留极简首页搜索框，在其右侧提供 Google 风格的「AI 模式」二合一入口：框内有字时直接基于勾选的四平台内容检索并流式生成带可点击原帖引用的回答（类似小红书“点点”，扩展到小红书 / 抖音 / B站 / 知乎四平台），框内留空时打开 AI 对话与本机历史页；模型配置内建于「设置 · AI 模型」。

## 代码入口

| 职责 | 位置 |
|---|---|
| 本机 AI 配置、DPAPI 加密与旧配置兼容 | `api/services/ai_config.py`（`AiConfig`） |
| OpenAI 兼容 HTTP JSON / SSE 客户端 | `api/services/ai_llm.py`（`chat_json`、`stream_chat`、`test_connection`） |
| 本机对话与来源快照持久化 | `api/services/ai_store.py`（`AiStore`） |
| 五阶段四平台编排（拆词 → 搜索 → 精选 → 深读 → 流式回答） | `api/services/ai_mode.py`（`AiModeService`） |
| 视频字幕、分集与章节 | `api/services/platform_materials.py`（`MaterialCollector.subtitles`、`caption_entries`、`subtitle_entries`、`bilibili_view_points`、`douyin_chapters`），`api/services/public_network.py` 的 `public_get_subtitle` |
| 本机 AI 接口（含流式 SSE） | `api/routers/ai.py`（`ai_router`） |
| 多来源核对与相似段落识别 | `api/services/ai_evidence.py` 的 `overlapping_sources`、`comparison_context`，`api/services/ai_mode.py` 的 `_build_answer_messages`，`webui/src/components/ai/AiSources.tsx` 的 `AiSources` |
| 追踪对比样本与引用 | `api/schemas/ai.py` 的 `AiSelectedPost.discovery_group` 保存发现批次，`api/services/ai_mode.py` 的 `_discovery_context` 按实际可用的编号分组。资料不足时要求说明缺口，不能用抽样差异断言整体变化。 |
| 前端接口与流式订阅、Markdown 引用解析 | `webui/src/lib/aiApi.ts`、`webui/src/lib/aiMarkdown.ts`、`webui/src/hooks/useAiMode.ts` |
| 首页搜索框右侧「AI 模式」入口 | `webui/src/components/search/SearchBar.tsx`、`webui/src/components/search/SearchPage.tsx` |
| 全页 AI 对话、按天分组历史栏、过程时间线与输入框 | `webui/src/components/ai/AiModePage.tsx`、`webui/src/components/ai/PlatformGlyph.tsx`、`webui/src/lib/aiHistoryGroups.ts`、`webui/src/components/ai/AiAnswerView.tsx`、`webui/src/components/ai/AiComposerModelMenu.tsx` |
| 本轮资料、评论节选、引用核对 | `webui/src/components/ai/AiSources.tsx`（`AiSources`、`AiSourcePreview`）、`webui/src/lib/aiMarkdown.ts`（`extractCitedRefs`） |
| 设置页 AI 模型配置 | `webui/src/components/accounts/AiSettings.tsx`、`webui/src/components/accounts/AccountsPage.tsx` |
| 旧问答与空间笔记导出 | `scripts/export_legacy_research.py`（`export_legacy_research`） |

## 关键决定

- 选购、对比、口碑和体验类问题按本轮实际材料组织回答。独立材料一致时要求就近列举多个出处，分歧处分别标注使用条件、结果和反例。缺少评论、只有摘要、同平台同署名或只有一篇材料时给模型相应限制。单纯改写省略这段比较说明。输出仍由用户配置的模型生成，不能保证每项判断都正确。
- 「文字重合」检查每轮送入模型的正文或摘要。去除标点并统一全半角后至少 48 个字符、至少 32 个不同的连续六字片段，组内两两重合量达到较大者的 83% 才提示。标题和评论不参加比对，不推断作者身份或转发方向。只保留本轮重合的资料编号，锁定选中的来源照常保留，历史会话不回填。点击「核对原文」筛出相关来源，还可以单看「仅摘要」的资料。

- `webui/src/components/search/ResultTabs.tsx` 的 `ResultTabs` 在搜索、本机和跨平台收藏、历史的工具栏提供「选择」。勾选后，在同一操作栏点击「向 AI 提问」或「AI 对比」。`webui/src/lib/aiSelection.ts` 的 `selectionPosts` 仅从本次筛选下明确勾选的条目展开具体版本，知乎问题按回答勾选。未选时不能发送，超过 10 篇需减少选择。选「AI 对比」预填可修改的问题，选「向 AI 提问」自由输入。`webui/src/components/ai/AiModePage.tsx` 的 `AiModePage` 支持预览、移除和取消，发送时才请求模型。选中草稿在本次页面内独立保存，重载页面会清空。限定对话的输入区可以核对清单或勾选「本轮允许补搜」。不支持的原帖地址须移除。

- `api/routers/ai.py` 的 `ask_ai` 接受新对话的 `selection`，上限 10 篇。`api/schemas/ai.py` 的 `AiSelectedPost.as_result` 复用站内阅读的地址与编号校验，仅接收原帖字段。收藏备注、收藏夹归属、浏览时间和其他版本均不在请求模型中。小红书读取需要的原文参数留在本机会话记录，选中资料预览和模型正文不带这些参数。
- `api/services/ai_mode.py` 的 `AiModeService.start_ask`、`_execute_run` 按平台和内容编号去重。选中模式跳过拆词、搜索和自动精选，仍按原有预算从所选原帖深读正文、讨论、字幕和图片。无法读取时提示范围，全部不可用时停止，不自动找替代帖。普通追问复用对应快照，核实时只重读所选范围。已有对话不能更换选中清单。显式传入 `expand_search` 允许这一轮按平台补搜，受原有 10 篇上限约束。下轮恢复限定范围并隔离补搜的问答和来源。重试沿用原轮的范围。

- `api/services/ai_mode.py` 的 `_discussion_rows` 对没有跟帖、经历或数值细节的短问句，去掉「怎么样」等问法再匹配主题。未匹配的略过，匹配的降低优先级。用户询问大家在问什么时保留提问。仅按可见讨论判断，平台未返回的回复也会影响结果。

- 抖音详情直接给出带时间的字幕行时，`libs/reading_douyin_captions.js` 也保留这些行。通过页面状态或页面脚本转交时，每条视频最多取 1000 行、64000 字符，超过上限时标记为部分字幕。`api/services/platform_materials.py` 的 `MaterialCollector.subtitles` 已有可用字幕时不再下载同帖字幕轨。

- `api/services/ai_mode.py` 的 `_format_material_context` 为主节选之外的图片文字、画面解读、字幕或章节保留 `media_excerpts`。可在 `webui/src/components/ai/AiSources.tsx` 的 `SourceExcerpt` 中展开资料行或打开引用详情核对，内容来自本轮送入模型的文字。旧记录不会据此重新访问平台。

- 「设置 → AI 模型 → 编辑 → 图片理解」按配置启用，默认关闭。更换服务地址或模型后需重新开启，调整推理强度不影响开关。开启后，`api/services/ai_mode.py` 的 `_describe_images` 用当前兼容图片输入的模型，集中解读最多三篇小红书或抖音图集的前两张缩略图。只向所选服务提交本轮问题、图片编号和缩略图，可能额外计费，20 秒超时或不支持时退回文字资料。连接测试只检查文字请求。图像描述是模型推断，按原图编号与 OCR 文字分开保存，可用于后续追问。详见[本机图片处理](image-ocr.md)。

- `api/services/reading_browser.py` 的 `douyin_page_detail` 在 AI 读取时把 `libs/reading_douyin_captions.js` 注入页面状态和响应采集两条路径，保留匹配原帖的字幕地址和章节。支持平台提供的 JSON、SRT 和 WebVTT 字幕。每分集最多尝试三个不同地址，B 站最多读取前 20 个分集，优先中文，有缺集会标注。字幕带时间点和可用的分集号，未获取字幕时只把章节当作目录。无原生字幕时不下载整段视频或自动转写音频。

- AI 资料的列表模式由 `webui/src/components/ai/AiSources.tsx` 的 `SourceRow` 复用历史页的 `webui/src/components/search/ResultCard.tsx`（`ResultCard`）。保留 S 编号，按原帖展示封面、标题、平台、作者、发布时间和互动指标。摘要优先显示回答时的节选，行内展开可查看完整节选和讨论。封面、标题和信息按钮均打开资料详情。历史页专用的浏览时间与移除操作不出现在这里。

- `webui/src/components/ai/AiSources.tsx` 的 `SourcePoster` 复用历史页的 `LocalContentCover`。展开资料默认按可用宽度排成 2 至 4 列，保留来源编号。封面上的互动指标来自原帖，作者旁的讨论数仅计本轮纳入的评论与回复。点击卡片打开原帖详情和回答时的节选。切换列表保留本轮筛选。`webui/src/lib/contentView.ts` 的 `readContentView` 和 `writeContentView` 单独保存 AI 资料视图，不影响历史或收藏。

- `api/services/ai_mode.py` 的 `_section_passage` 按问题和检索词的文字匹配挑选连续节选。正文、图片文字或字幕过长时先保留开头，若后面的片段覆盖更多尚未出现的词，保留该片段及前后文，用省略号分隔。未命中时沿用开头。公开预览取自送给模型的文本，片段匹配不判断观点真伪。

- `api/services/ai_mode.py` 的 `_execute_run` 保留多词搜索中成功的结果，同一 ID 优先较完整摘要；`_distinct_candidates` 在标题、摘要及作者均相同且信息充足时去重。跨平台同稿只将实际读取的代表版本作为引用。超过本轮可用深读名额时，`_build_select_messages` 附作者、日期和已知互动数；模型明确选择空列表时提示换词，调用失败或返回无效时由 `_heuristic_select` 兜底。兜底有文字匹配时不为凑数补入零匹配平台，互动加分低于一个摘要命中。以上规则不能保证相关性或来源独立性。

- AI 历史栏搜索标题和各轮问题、回答，匹配时忽略大小写、全半角和连续空白。每条对话展示最近命中的一轮与短摘录，点击定位到该轮。沿用原有本机索引和列表上限，输入停顿后由 `api/services/ai_store.py` 的 `AiStore.list_conversations` 和 `_turn_match` 读取匹配内容，空查询不逐个读文件。原始资料和链接字段不加入检索，匹配摘录不写入索引。

- `webui/src/components/ai/AiModePage.tsx` 的 `AiModePage` 用可编辑问题示例引导输入，点击示例只填入空草稿。未提交草稿按会话暂存于 `webui/src/App.tsx` 的 `AppContent` 内存，切换会话、进设置或提交失败后可继续写，刷新或关闭页面即丢弃。流式输出跟随底部，向上翻阅时暂停，点击「回到最新回答」恢复。`webui/src/hooks/useAiMode.ts` 的 `useAiMode` 切换会话时不展示上一会话内容。

- 回答上方按本轮实际资料列出平台，展开可切换全部、已引用、有讨论。评论数是纳入的评论和回复条数，旧记录没有统计时不推算。点击正文引用或资料标题打开原帖详情，保留收藏操作。资料和评论为生成时的节选，不表示模型的每句话都得到验证。仅有摘要、没有引用或编号不匹配时提示核对。复制只附正文中确实标注且可匹配的链接，代码示例内的编号不算引用。

- `api/services/ai_mode.py` 的 `_format_material_context` 在每条 4600 字符的材料中先为评论保留最多 2000 字符，再按剩余空间分配正文、图片文字和字幕。由 `_discussion_rows` 在本次取回的前 35 条中按问题和检索词匹配、亲历描述、时长与数值细节排列讨论，回复跟随主评论，过滤空白、明显引流、重复及无信息跟帖。简单规则可能误判，不能据此认定账号真实或经历可靠。仅把实际选入的评论与回复文本按顺序放入 `comment_previews`，`comment_reply_indexes` 标出回复位置。`webui/src/components/ai/AiSources.tsx` 的 `SourceExcerpt` 标注内容节选出处，默认显示前两条，可在资料栏或引用详情展开后续讨论。旧快照只显示已保存的节选，不补取评论。搜索摘要单独标明，不能据此判断看过完整原帖。回答提示词要求标注个例、分歧和材料局限，程序不验证发帖人身份。

- **纯四平台边界**：AI 模式只检索与读取用户勾选的小红书、抖音、B站、知乎四个社区平台内容，不混合泛网页搜索。
- **二合一首页入口与纯净结果页**：仅在首页大搜索框右侧展示 Google 风格的「AI 模式」按钮（去除首页多余箭头提交按钮，普通搜索直接回车触发）；框空点击进入 `#/ai` 对话与历史页，框有字点击直接发起提问。普通搜索结果页保留明确提交按钮，不插入 AI 切换按钮。
- **全屏锁定 AI 工作台与边角模型控制**：`#/ai` 页面锁定视口高度（`100dvh`）并避免整页纵向滚动，保证输入框与对话内容同屏清晰可见；历史会话栏支持平滑收起/展开侧边栏（窄屏下改为抽屉浮层）；底部输入卡片右下角内置两段式向上浮层菜单（`AiComposerModelMenu`），主视图提供 4 档胶囊滑动条直接调节推理强度（默认/低/中/高），点击模型名进入二级列表切换已保存配置、推荐模型或自定义模型，并保留前往完整「设置 · AI 模型」的入口。
- `api/services/ai_mode.py` 的 `_default_search` 每词每平台取最多 20 条，去重排序后交给模型最多 64 条候选，规划和精选分别等待最多 12 秒和 18 秒，超时走本地规则。首词已限流或未登录的平台跳过下一词。`api/services/search_job_manager.py` 的 `create_job` 仅对 AI 关闭列表后台补全。`_collect_platform_materials` 让各平台独立准备账号并深读，平台内仍串行。每平台准备完成后深读共用 60 秒，超时保留已获得的材料或摘要。每帖至多 35 条讨论，`api/services/platform_materials.py` 的 `MaterialCollector.comments` 为 AI 额外请求至多两页回复，普通阅读不变。回答提供原帖引用及追问建议。
- **内建配置与多 Key 管理**：移除独立插件和扩展管理页，模型配置移入「设置 · AI 模型」；支持保存多组模型配置与 API Key，并可随时切换当前使用的配置、直接测试已保存配置、编辑备注/模型或单独删除。密钥使用 Windows DPAPI（CurrentUser）加密存放在用户数据目录 `ai-config.json`，首次读取时兼容迁移旧版单配置 `research-ai.json`。
- **简体中文默认界面与多轮检索交接**：WebUI 默认以 `zh-CN` 简体中文显示（不再因系统或浏览器语言自动切为英文）；AI 模式每轮最多拆解 2 个短词并在多轮子检索间等待上一条搜索任务完全收尾，避免子检索间触发并发冲突。

## 已知坑 / 边界

- `_needs_search` 对「整理成表格，加上维修费用」等同时改写和追加条件的追问检查旧资料。费用、时间、流程等常见词前的事项变化时，尝试识别旧资料缺口。`_followup_queries` 在上轮检索词末尾是独立的同类条件时可直接替换，如从「X10 咖啡机 清洗费用」切换到「X10 咖啡机 维修费用」。仅是文字匹配，不能保证识别所有表达。

- `api/services/reading.py` 的 `ReadingService.cached_zhihu_body` 按账号和时间筛选缓存。核实或询问最新情况时，`AiModeService._collect_platform_materials` 只复用本轮检索开始后收到的知乎正文，未命中则尝试读原帖。普通提问与阅读仍可复用本次运行取得的正文。

- `api/services/ai_mode.py` 的 `_recent_with_origin` 在首轮和最近三轮之间额外保留最多 1400 字符的用户问题，让早先更正的预算、对象和限制继续参与规划与回答。跳过中间的简单改写和模型旧答。简单改写只复用上一轮的来源。

- `api/services/ai_mode.py` 的 `_execute_run` 在核实点名来源时优先重读该帖。没有搜回原帖时，明确重查的请求会尝试复用本机原帖入口，跳过未登录或限流平台。原链接可能已失效。重读只有摘要时保留旧正文，内容改变则使用新编号并保留原轮次快照。

- `api/services/ai_mode.py` 的 `_needs_search` 对「整理成表格」等明确改写跳过规划和检索，新增平台时仍需检索。追问用「只看 S1」可限定可用资料，无法匹配时提示核对编号。显式换话题时不带入旧问答。`_followup_queries` 在用户改预算时替换已知旧金额，保留含数字的英文型号；单独要求重搜时复用上次主题词。

- `api/services/ai_mode.py` 的 `_prior_context`、`_history_sources` 和 `_needs_search` 保留当前话题首问及最近三轮，按追问匹配旧资料，结合节选、已搜词和讨论判断缺口。明确只用旧资料时跳过规划与搜索。新增平台、明确重查、时效问题或仅有摘要而需要细节时补搜，重查和时效词会绕过搜索结果缓存。缩小平台范围后保留旧问题，排除涉及取消平台的旧回答与检索词。模型判定换题后从新主题开始。指代、换题和字面匹配仍可能误判。
- `_followup_queries` 在规划失败或只给出短片段时尝试补回前文主题。`_combine_sources` 和 `_turn_sources` 按平台、内容身份和预算保留最多 10 条，优先点名的 S 编号，通常为历史资料预留两席。未点名的同帖使用新快照，旧轮次保留原记录。补搜没有新证据时标明缺口，有旧资料则可据此有限回答，无资料则提示重试。完成时 `sources` 和 `turn.source_refs` 对应本轮交给模型的材料。

- 已保存的 API Key 可继续用于同一协议、主机和端口。更换其中任何一项时，需要填写对应服务的 Key，再保存或测试连接。
- 从输入框修改模型或推理档位时，发送和重试会等配置保存完成，编辑中的问题会保留。
- 重试会将原问题作为新一轮追加到当前对话，保留已有问答和引用。删除对话前须等待回答结束或先停止回答。
- AI 深读会等进行中的普通搜索结束，并在读取期间占用平台操作通道。等待超时会提示重试，已有搜索会继续运行。
- 平台正文、评论与字幕受各平台登录态与风控限制，未登录或受限平台会在过程中如实提示，不编造未读来源。
- **多会话并发运行**：同一会话同一时间只允许运行一个任务（防同对话并发），最多支持 4 个不同会话同时问答；平台检索与深读通道按阶段安全排队，问题拆解与模型流式生成完全并行，可随时切回任意进行中的会话查看。

## 测试怎么跑

- `tests/test_ai_evidence.py`、`tests/test_ai_selection.py` 验证相似段落、单一来源、可用评论、同署名以及不同轮次隔离。`scripts/ai_evidence_smoke.py` 验证来源筛选、列表和网格。

- 构建后运行 `.venv/Scripts/python.exe scripts/ai_evidence_smoke.py`，使用独立 Edge 实例和本机模拟数据检验来源、筛选、引用抽屉、复制和窄屏。

- 后端：`.venv/Scripts/python.exe -m pytest tests/test_ai_mode.py tests/test_local_origin_guard.py tests/test_webui_ui_contract.py tests/test_docs_wiki.py --basetemp=.tmp_pytest_aimode/ai`
- 前端：`webui/` 目录执行 `npm run test:search`、`npm run lint`、`npm run build`。

## 从旧版导出问答和空间笔记

新版历史页使用独立的对话格式。旧版问答和空间笔记可导出为本机 ZIP，打开其中的 Markdown 阅读。ZIP 同时保留旧问答 JSON 和空间笔记的格式数据。

退出四野，在仓库根目录执行以下命令。输出路径须是尚不存在的文件，默认从 `%LOCALAPPDATA%\SiYe\data` 读取旧数据。

```powershell
.venv/Scripts/python.exe scripts/export_legacy_research.py --output "$env:USERPROFILE\Desktop\四野旧版研究.zip"
```

旧数据放在其他位置时，加上 `--data-dir "旧数据目录"`。目录可来自已有备份，须包含 `research-history` 或旧版 `library.db`。导出以只读方式访问旧文件，ZIP 不包含模型配置和收藏数据库。
