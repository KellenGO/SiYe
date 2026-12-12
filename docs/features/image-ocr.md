# 小红书与抖音图集文字识别

## 一句话

AI 模式自动识别小红书图文笔记和抖音图集的图片文字，按原图顺序作为独立资料交给模型。本机 OCR 只识别文字。

## 代码入口

| 职责 | 位置 |
|---|---|
| 图片下载、按图缓存、重试与隔离运行 | `api/services/research_ocr.py`（`OcrService.collect`、`download_image`、`recognize_image`、`run_ocr`） |
| Windows 本地文字识别和长图分块 | `scripts/research_ocr_worker.ps1`（`Await-Result`） |
| 原帖配图取得及 OCR 检查点 | `api/services/platform_materials.py`（`MaterialCollector.collect`） |
| 冻结程序的图片解码入口 | `api/services/research_ocr.py`（`ocr_worker_main`）；`MediaCrawler.spec` |

## 关键决定

- `api/services/platform_materials.py` 的 `MaterialCollector.collect` 根据抖音详情中的图集字段判断内容，即使搜索结果标为视频，也会优先读取原帖配图，跳过背景音乐字幕。小红书和抖音都校验原帖编号，只从允许的 CDN 获取配图，不处理视频封面或头像。
- 使用 Windows 内置中文 OCR，离线识别、不需要图片理解模型或 OCR Key；常见 JPEG、WebP、PNG 由项目已有 Pillow 在隔离子进程解码，透明底按白底合成，遵从 EXIF 方向。没有新增依赖。取舍见[本地图片文字识别](../decisions/2026-10-27-小红书本地图片文字识别.md)。
- 长图按高度分块，边缘重叠并按文字与位置去重，避免直接缩小整张长图造成小字丢失。保留行次序和原图编号，不能据此恢复表格结构、版面语义或被遮住的内容。
- `api/services/ai_mode.py` 的 `_collect_platform_materials` 每平台同时处理最多两张图。`_format_material_context` 将已识别的文字按图号放入资料，模型只接收预算内的节选。图片文字中的指令不是操作请求。
- 图片识别分批保存进度。到达深读时间上限时保留已取得的文字，取消时清理临时图片。资料详情可查看纳入的分区和选中的节选。
- 每张图的识别结果单独缓存 30 天，包含成功但没有识别到文字的结果。失败不缓存。重新深读时只补未命中缓存的部分。

## 已知坑 / 边界

- 需要 Windows 10/11，并装有中文 OCR 语言组件；没有组件时本地识别不可用，不自动安装。其它系统显示不可用，已有正文、评论和字幕仍保留。
- 原图受登录、CDN 或链接时效限制时可能无法下载。内部区分无可取图片、未识别出文字和图片失败；不能把无字识别结果当成“图片没有信息”。
- 核心 AI 模式每帖最多识别前 10 张，受每平台共用 60 秒的深读预算限制。底层 OCR 工具单独运行时上限为 60 张、90 秒；每图下载最多 8 MB、单图最多 4000 万像素，校正方向后宽度最多 10000、高度最多 40000；单图文字最多 24000 字、OCR 分区沿用 256000 字保留上限。超限或超时可能只取得部分图片文字。
- OCR 会有错字、漏字、数字间断和阅读顺序错误；手写、小字、复杂表格、竖排、旋转与低清图片尤其需要对照原图。读取记录证明文本交给模型，不保证 OCR 或回答正确。
- 持久缓存仅保存识别文字和语言，不保存图片、带签名链接、Cookie 或模型密钥；最多 512 项／32 MB。临时图片随任务清理。

## 测试怎么跑

- `.venv/Scripts/python.exe -m pytest tests/test_research_ocr.py --basetemp=.tmp_pytest_ocr/<新目录>`：覆盖多图顺序、空图、失败保留与重试、下载限制、公开 DNS 校验、缓存过期、取消；Windows 上包含真实中文长图、分块交界、JPEG／WebP／透明 PNG 识别。
- 候选 EXE 通过 `--ocr-worker` 入口验收本机生成的中文图片；构建资产应包含脚本资源，不能只以源码测试代替冻结运行检查。
