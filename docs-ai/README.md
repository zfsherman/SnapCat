# docs-ai — 产品与架构设计档案

精选的长期设计与决策记录，帮助开发者和 AI Agent 无需翻查 git 历史就能理解“为什么这样设计”。

## 目录结构

- `NNN-<slug>/000-plan.md` — 实施前编写的类 RFC 方案文档
- `NNN-<slug>/001-action.md` — 实施后对照代码核验的行动日志
- `NNN-<slug>/002-<topic>.md` — 增补记录（后续修补、纠偏或多 PR 切片记录）
- `NNN-<slug>/<living>.md` — 无编号活文档（运维手册、协议规范、术语表等），随演进原地更新

## 活文档索引

- [`DESIGN.md`](../DESIGN.md) — SnapCat 全局视觉与交互设计系统正本（阶段 2B 归档）
- [`release-ci.md`](002-app-updater/release-ci.md) — GitHub 托管 macOS Runner 自动打包与发版 Secrets 配置手册

## 条目索引

| 编号 | 条目 | 日期 | 摘要 |
| --- | --- | --- | --- |
| 001 | [001-snapcat-mvp](001-snapcat-mvp/000-plan.md)（[行动日志](001-snapcat-mvp/001-action.md)） | 2026-12-29 | SnapCat macOS 原生截图与带本地音频录屏工具 MVP（已实现，6/6 验收用例全通过） |
| 002 | [002-app-updater](002-app-updater/000-plan.md)（[行动日志](002-app-updater/001-action.md)） | 2026-12-30 | 静默后台下载与极简底栏一键重启更新（Sparkle 2）及本地发版脚本（已实现，4/4 验收用例全通过） |
