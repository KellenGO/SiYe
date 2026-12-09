# 四野仓库协作指南

四野是 Windows 上的本地跨平台搜索工具。后端为 FastAPI，前端为 React，平台访问由 Playwright 支持。项目入口、目录和运行命令见 [仓库地图](docs/repository-map.md)，功能边界见 [功能地图](docs/index.md)。

## 开工与协作

- 开工、接手或恢复上下文后，核对 `git status --short`、`git log -8 --oneline`、`git worktree list`、当前分支和 HEAD。阅读 [协作状态](docs/collaboration.md) 和相关功能文档。
- 写入前在主工作区的协作状态登记任务 ID、负责人、实际 worktree、分支、起始 HEAD 和修改范围。每个 worktree 同时只有一个写入负责人。范围重叠时先确认归属，范围或状态变化时更新登记。只读检查无需登记。
- 提交前复查 HEAD、状态和 diff，只暂存本任务的改动。结构重构和行为变更分开提交。并行分支涉及共同文件时，先在功能分支合入 `master` 并通过全量测试，再快进 `master`。
- 完成后移除当前任务行。阻塞或有未完成事项时，记录文件归属、验证限制和下一步。

## 修改与验证

- **保护本机数据。** 禁止提交 `data/`、`browser_data/`，发布包须排除两者。测试和本机验收使用临时数据目录。
- 后端运行 `.venv/Scripts/python.exe -m pytest --basetemp=.tmp_pytest_<唯一名称>`。前端在 `webui/` 运行 `npm run test:search`、`npm run build` 和 `npm run lint`。按改动范围选取回归检查。
- 有关浏览器的测试复用 `tests/fixtures/browser.py`；修改公共文案时同步两种 locale。
- 功能行为或边界变化时更新 `docs/features/` 对应文档，代码入口写文件路径和函数名。新增功能补充 `docs/index.md`。长期取舍记在 `docs/decisions/`，用户可感知变化记在 `CHANGELOG.md`。
- 提交已验证的本任务改动。无法提交时交代原因和接手方式。施工轮次和任务记录写入提交信息。
