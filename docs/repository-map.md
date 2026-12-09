# 仓库目录与日常入口

日常测试使用 `dist/SiYe/四野.exe`，根目录 `MediaCrawler.bat` 优先打开它；`SiYe.exe` 是托盘和工作进程使用的后端程序。`启动-源码.bat` 是独立的源码开发入口，默认 8090；直接运行 `scripts/start.ps1` 默认 8080。多工作区开发用 `SIYE_PORT` 显式区分端口。

| 位置 | 放什么 |
| --- | --- |
| `api/`、`aggregate_search/`、`media_platform/` | API、任务编排与平台实现；共享机制与平台请求上下文位于 `api/services/`、`base/` |
| `base/`、`config/`、`tools/` 等 Python 目录 | 公共运行支持与原有依赖；不要仅凭目录名判断无用 |
| `webui/src/`、`webui/tests/` | 应用前端和测试 |
| `browser_extension/` | 可选浏览器登录同步扩展 |
| `assets/` | 程序图标等发布资源 |
| `site/` | 对外介绍页与使用指南 |
| `style-preview/` | UI 参考稿，保留供设计对照，不是运行入口 |
| `scripts/`、`tests/` | 可重复执行的构建、诊断与测试；一次性代码编辑脚本不保留在前端目录 |
| `docs/features/` | 当前功能 wiki |
| `docs/decisions/`、`docs/history/` | 取舍与历史记录，历史记录不代表当前验收状态 |
| `.workbuddy/memory/` | 可选的本机笔记，不入库也不承担交接 |
| `build/`、`dist/`、`.tmp_pytest_*/` | 可重建的构建、运行及测试产物；不要提交 |
| `.tmp_*/`、根目录 `.tmp_*.py`、`webui/.test-dist/` | 临时验证与一次性诊断产物；确认无在用进程、Git worktree、共享依赖链接或真实用户数据后才可清理 |
| `data/`、`browser_data/`、`.cache/` | 用户收藏、登录资料及缓存；不能当作普通构建垃圾清理 |

源码运行和 EXE 运行的数据目录不同。旧测试包资料保存在根目录 `data/version-backups/`，未自动合并数据库；发布包必须从干净目录构建，不能把日常使用后的 dist 直接上传。

`cache/` 是受跟踪的 Python 缓存实现，`.cache/` 才是本机缓存；`build/tools/` 是本机构建工具，AI 运行程序由独立 SiYe-AI 扩展仓库构建，`.venv/` 与 `webui/node_modules/` 是开发依赖。它们不能仅因未进入 Git 就当作垃圾。根目录 `.tmp_*` 的忽略规则已入库，不再依赖某一台机器的 `.git/info/exclude`。

V1.2 发布状态与尚待验收的边界见 [发布检查](releases/v1.2.0.md)。当前 `dist/` 仍是旧版本日常入口，准备候选包时使用独立目录，不覆盖已有运行环境。

## 前端构建与缓存

源码模式与打包版都由 `api/main.py` 直接服务 `webui/dist`（`resource_path("webui", "dist")`）。

- **`index.html` 必须 no-cache**：它写的是带内容 hash 的资源名。一旦被浏览器缓存住，
  重新 `npm run build` 后用户仍会加载旧 bundle —— 表现是"改了代码但界面没变"，
  而且普通刷新不一定管用（`FileResponse` 默认带 ETag/Last-Modified，会走协商缓存）。
  排查这类问题先看服务端返回的 `cache-control`，别急着怀疑构建。
- `assets/*` 的文件名自带 hash，按长缓存（`immutable`）返回。

## 本地瘦身

使用 `.venv/Scripts/python.exe scripts/cleanup_workspace.py` 预览；加 `--apply` 才删除白名单内的已退役构建、旧安装器副本、pytest 临时目录和源码编译缓存。加 `--include-browser-caches` 才纳入四个平台 profile 的下载及渲染缓存。不要用 `git clean -fdx` 替代此入口。

脚本保留开发依赖、`build/tools/`、常用 `dist/SiYe/`、全部用户数据和版本备份，以及最新发布 ZIP 与校验文件（正式 V1.2.0 ZIP 与 SHA256 在 `build/ai-extension/dist/`，验收日志在 `build/v1.2-release/`）。旧的内置 AI 运行程序 `agent_runtime/` 已退役，当前 AI 程序由独立扩展提供。未来新建的未知构建目录只报告，不自动删除；白名单中的旧候选路径不要重复用于新构建。

清理前检查 Git 跟踪文件、已登记 worktree、嵌套 Git 仓库、个人数据库和进程引用。无法读取或确认进程状态时跳过；不要为腾空间修改目录权限或关闭用户浏览器。pytest 目录只允许清理由 `test_*` 子目录明确标识的测试数据库。目录联接只删除链接本身，不遍历目标；登录 Cookie、配置、Local Storage、IndexedDB 和 Service Worker 存储保留。

当前已发布 V1.2.0；本机只保留正式 ZIP 与 SHA256，验收时解压到新的临时目录；旧构建环境和重复解包目录需要时按锁文件重建。关键验收日志、清单和未解决的依赖 audit 记录继续保留。日常 `dist/SiYe/` 仍为 V1.0.0，没有被发布构建覆盖。清理脚本的隔离测试在 `tests/test_cleanup_workspace.py`。

发布构建统一使用 `scripts/build_exe.ps1` → `package_exe.py` → `build_installer.ps1`；旧源码打包与对应 smoke 已退役。`build_exe.ps1 -OutputDir build/<候选名>/dist -PythonPath .venv/Scripts/python.exe` 可构建独立候选，默认输出仍为 `dist/`。开发用的文件头检查与 Cookie smoke 保留源码，只从 EXE 排除；CI 检查现有锁文件并按锁文件安装，不重新选择依赖版本。

其他 worktree 的实际位置和分支用 `git worktree list` 核对，不按旧目录名猜测。接手前检查其状态；若有未提交文件，先确认归属，不清理或覆盖。合并后继续开发从最新 `master` 开始。

## 本机环境

- 用 PowerShell 运行项目命令。后端可直接使用 `.venv/Scripts/python.exe`，前端在 `webui/` 下运行 `npm ci`、`npm run test:search`、`npm run build` 和 `npm run lint`。
- pytest 在项目内使用独立临时目录，如 `--basetemp=.tmp_pytest_search`。每次运行选一个新名字。旧缓存没有读取权限时，加 `-p no:cacheprovider`。
- 前端参与 Node 测试的相对导入使用 `.js` 后缀。测试通过 TypeScript 编译后按原生 ESM 运行。
- 每个 worktree 使用独立的依赖目录。多份源码同时运行时以 `SIYE_PORT` 分配端口，浏览器登录扩展仅连接默认 8080。
