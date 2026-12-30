# 002 — SnapCat 静默后台下载与极简一键重启更新：行动日志

## 时间线

| 日期 | 变更内容 | 引用 |
| --- | --- | --- |
| 2026-12-30 | 完成需求收敛、Sparkle 2.11.2 静默下载协议预研、多轮极简底栏设计迭代与视觉盲审，归档方案与原型 | `be1ee44` |
| 2026-12-30 | 完成 **S0**：`Package.swift`/`project.yml` 双轨集成 Sparkle 2.11.2，生成独立 `--account snapcat` EdDSA 密钥并写入 `Resources/Info.plist`，新增 `UpdateModels` 与契约 | `5f94941` |
| 2026-12-30 | 完成 **S2**：实现本地一键发版脚本 `scripts/release.sh` 与 `scripts/lib/appcast.py` 及 14 个回归单测，经 Codex 独立审阅修复历史拉取阻断、防吞选项、严格 build 递增与临时仓库测试隔离后通过 | `ebd459c`、`18dc0cb`、`3b54add` |
| 2026-12-30 | 完成 **S1**：实现 `SparkleSilentUpdater`（静默后台下载、`willInstallUpdateOnQuit` 接管、捕获安全护栏）与底栏微按钮，经 Gemini Neon 独立强审补全退出取消与 5s 宽限期恢复兜底后合入 | `37c016c`、`eb15882`、`00253de` |
| 2026-12-30 | 按用户验收反馈升级底栏为「左版本号 `v<shortVersion>` + 右侧 `28×28pt` 图标群 `[↓] ⚙ ⏻`」，归档最终 4 张 1:1 定稿并修复 TC4 `__pycache__` 忽略问题，独立复审通过 | `210d5cc`、`5333251` |
| 2026-12-30 | 独立黑盒 QA 完成第 2 轮全量回归（TC1–TC4 4/4 全通过），含真机本地 HTTP Feed + 真 EdDSA 签名包从 `1.0.0 (1)` 自动升级至 `1.1.0 (2)` 的 60fps 录屏与篡改包拒绝实测 | 见下方证据 |

## 落地结果与现状（截至 2026-12-30）

- **依赖与签名清单**：
  - `Package.swift`、`Package.resolved`、`project.yml`：仅 `SnapCatApp` / `SnapCat` 目标接入 `Sparkle` `2.11.2`，`SnapCatCore` 维持零外部依赖。
  - `Resources/Info.plist`：配置 `SUFeedURL`（`https://github.com/zfsherman/SnapCat/releases/latest/download/appcast.xml`）、独立 `--account snapcat` 公钥 `SUPublicEDKey`、`SUEnableAutomaticChecks = true`、`SUAutomaticallyUpdate = true`、`SUScheduledCheckInterval = 86400`。
- **更新状态机与原生界面**：
  - `Sources/SnapCatCore/Models/UpdateModels.swift`：`UpdateButtonState` 与 `currentVersionLabel(bundle:)`。
  - `Sources/SnapCatApp/App/FlowProtocols.swift`、`Sources/SnapCatApp/App/AppCoordinator.swift`：`UpdateServiceControlling`、捕获安全护栏联动、重启期间阻止新捕获启动与退出取消恢复钩子。
  - `Sources/SnapCatApp/Updater/SparkleSilentUpdater.swift`：`@MainActor` 静默更新驱动，覆盖全静默下载、零弹窗、`willInstallUpdateOnQuit` 接管、`dismissUpdateInstallation()` 防误清、5 秒退出未生效宽限期恢复及 `SNAPCAT_UPDATE_FEED_URL` 本地验收覆写。
  - `Sources/SnapCatApp/MenuBar/MenuBarPopoverView.swift`、`Sources/SnapCatApp/MenuBar/StatusBarController.swift`：既有 `44pt` 底栏落地「左 `v<shortVersion>` + 右 `[↓] ⚙ ⏻`」（三枚按钮统一 `28×28pt`、圆角 `7pt`、间距 `6pt`，主面板保持 `358/362/500pt` 零增高，设置页零改动）。
- **本地一键发版脚本**：
  - `scripts/release.sh`、`scripts/lib/appcast.py`、`scripts/tests/test_appcast.py`、`.gitignore`：支持版本号同步、Release 签名构建与 `codesign --verify --deep --strict`、可选 `notarytool` 公证（支持 `--skip-notarize`）、`ditto` 打包 `.zip`、自动定位/缓存 Sparkle CLI 执行 `--account snapcat` EdDSA 签名复验与多版本 `appcast.xml` 生成校验、`gh release create` 及 `--dry-run` 预演。
- **设计资产与测试**：
  - `DESIGN.md`、`docs-ai/002-app-updater/ui/`（4 张最终 1:1 定稿截图与离线原型 `index.html`）。
  - `Tests/SnapCatCoreTests/UpdateModelsTests.swift`、`Tests/SnapCatCoreTests/SparkleSilentUpdaterTests.swift`。

## 真实测试与验收证据摘要

| 用例 | 结论 | 执行方 | 真实证据 |
| --- | --- | --- | --- |
| **TC1** | 通过（attempt 2） | `QA-W2 Antigravity gemini-helium (high)` | `swift test` 退出码 `0`：XCTest `66/66` + Swift Testing `45/45`（共 111 项，0 失败） |
| **TC2** | 通过（attempt 2） | `QA-W2 Antigravity gemini-helium (high)` | `SnapCat.app` 内嵌 `Sparkle.framework`（`Autoupdate`/`Updater.app`/`XPCServices`）、清单键齐全、`codesign --verify --deep --strict --verbose=2` 退出码 `0` |
| **TC3** | 通过（attempt 2） | `QA-W2 Antigravity gemini-helium (high)` | 隔离沙盒真机实测：本地 `127.0.0.1` HTTP Feed + 真 EdDSA 签名 `1.1.0 (2)` 静默拉取零弹窗 → 浅/深色底栏呈现 `v1.0.0` + `[↓] ⚙ ⏻`（窗口 `1184×1266` 零增高）→ 60fps 录屏 `recording.mp4` 实证点击 `[↓]` 自动退出并重开为 `1.1.0 (2)`、左下刷新为 `v1.1.0` 且 `[↓]` 消失；第 1 轮另实测 1 字节篡改 ZIP 被 Sparkle 静默拒绝 |
| **TC4** | 通过（attempt 2） | `QA-W2 Antigravity gemini-helium (high)` | `python3 -m unittest discover -s scripts/tests -v`（14/14 OK）、`bash -n scripts/release.sh`、`./scripts/release.sh --version 1.0.1 --build 2 --notes "自动化发版验收" --skip-notarize --dry-run` 与 `appcast.py verify` 全部退出码 `0`，且 `git status --porcelain` 输出为空 |

## 与原计划的偏差

- **底栏交互二次收敛（用户显式确认）**：初版批准方案采用底栏正中文字按钮 `更新 1.1.0` 且无平时版本号；阶段 4 中用户提出需要展示当前版本号并精简左右文字为纯图标，经重新出稿与确认后落地为最终「左 `v<shortVersion>` + 右侧 `[↓] ⚙ ⏻`」布局，并同步更新了 `DESIGN.md`、`000-plan.md` 与 `docs-ai/002-app-updater/ui/`。
- **TC4 修复补充**：初测发现运行 Python 单测后残留 `__pycache__/` 导致 `git status` 非空，已在 `.gitignore` 补充 `__pycache__/` 与 `*.pyc` 并在 `scripts/release.sh` 导出 `PYTHONDONTWRITEBYTECODE=1`，复测通过。

## 遗留问题

- 本次严格遵循本地交付边界，未执行 `git push` 或真实发布 GitHub Release，且未对 `xcrun notarytool` 线上 Apple 公证流程发起真实公证提交；首次正式发版前需按 `scripts/release.sh --help` 配置 `notarytool` Keychain profile（或明确传 `--skip-notarize`）。
