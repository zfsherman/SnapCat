# 002 — SnapCat 静默后台下载与极简一键重启更新：方案

| | |
| --- | --- |
| **状态** | 已实现 |
| **锚定日期** | 2026-12-30 |
| **主要 PR / Commit** | `feat/app-updater`：`be1ee44`..`5333251`（见 [001-action.md](001-action.md)） |
| **关联文档** | [001-snapcat-mvp](../001-snapcat-mvp/000-plan.md)、`DESIGN.md`、`docs-ai/002-app-updater/ui/`、[001-action.md](001-action.md) |

## 背景

SnapCat 为非沙盒 Developer ID 签名的 macOS 菜单栏常驻应用（当前版本 `1.0.0 (1)`）。需要以零打扰、极简形态提供应用内升级：新版本在后台完全静默下载并完成 EdDSA 验签解压，就绪后仅在菜单栏主面板显示一个按钮提示更新，点击后立即重启完成升级；同时配套本地一键签名发版脚本。

## 目标

- **后台全静默下载 + 就绪单按钮秒速重启（设置页零改动）**：
  - 后台静默定期检查更新（每 24 小时及启动后按 Sparkle 调度），发现新版本后在后台**静默下载、EdDSA 验签并解压就绪**——检查、下载、解压全程零 UI 变化、零弹窗打扰；偏好设置页零改动。
  - **既有 `44pt` 底栏采用「左版本号 + 右侧图标群」**：左侧静态显示淡灰等宽 `v<shortVersion>`（对齐上方目录图标左缘，升级重启后自动刷新为新版）；右侧统一为 `28×28pt`、圆角 `7pt`、间距 `6pt` 的图标按钮组（平时仅 `gearshape` 设置 + `power` 退出，快捷键 `⌘,` / `⌘Q` 照常生效）；**仅当新版已静默下载并验证就绪后**，于设置图标左侧并入 1 枚同尺寸精致淡蓝更新图标按钮（`arrow.down.circle`，悬停提示目标版本，主面板保持原高零增高）。
  - 用户点击更新图标按钮后，**立即退出并重启切换至新版**（无需等待下载、无需二次确认弹窗；退出过渡期间图标原位切换为 `12pt` 加载指示防连点）。
  - **捕获安全保护**：截图或录屏（录制中/暂停/收尾）进行中点击 `重启更新`，拒绝打断当前会话并经既有 `FeedbackToastController` 轻提示（`请先完成截图或停止录屏后再更新`），待捕获结束后可再次点击更新；触发安装前原子二次核验捕获态。
- **Sparkle 2 底座与 GitHub Releases 零配置分发**：
  - 集成 Sparkle `2.11.2+`（独立 Keychain 账户 `--account snapcat` EdDSA 验签），启用 `SUEnableAutomaticChecks = true` 与 `SUAutomaticallyUpdate = true`，通过 `SPUUpdaterDelegate.updater(_:willInstallUpdateOnQuit:immediateInstallationBlock:)` 接管静默下载就绪事件，绝不在应用运行中擅自强行重启。
  - `appcast.xml` 托管于 `https://github.com/zfsherman/SnapCat/releases/latest/download/appcast.xml`。
- **本地一键发版脚本**：
  - 新增 `scripts/release.sh` 与 `scripts/lib/appcast.py`，一键完成版本同步、Release 签名构建与 `codesign` 校验、可选 `notarytool` 公证（支持 `--skip-notarize`）、`ditto` 打包 `.zip`、自动缓存 Sparkle CLI 执行 `--account snapcat` EdDSA 签名与多版本 `appcast.xml` 生成、通过 `gh release create` 发布（支持 `--dry-run` 全流程本地演练）。

## 非目标（Out-of-Scope）

- **前台下载进度 UI、设置页更新面板、更新日志展示、跳过此版本与稍后提醒** — 理由：采用后台静默下载 + 就绪单按钮立即重启更新，极致精简。
- **Beta / 预览版多更新通道切换** — 理由：首版仅稳定版通道。
- **Delta 增量差分补丁** — 理由：原生包体轻，首版使用全量 `.zip`。
- **强制升级 / 阻断旧版本使用** — 理由：不阻断正常截图录屏使用。
- **自建更新服务器 / 独立 CDN** — 理由：直接复用公开仓库 GitHub Releases。
- **运行中无确认自动重启打断用户** — 理由：运行期间必须由用户主动点击 `重启更新` 触发，且捕获进行中严禁打断（若用户自行 `⌘Q` 正常退出，Sparkle 可按 macOS 惯例在退出后完成收尾安装）。

## Spike / 前置验证结论

- **Sparkle 2.11.2 静默下载机制实测**：
  - 官方 SwiftPM（`https://github.com/sparkle-project/Sparkle`，`2.11.2`）通过 `binaryTarget` 提供 `Sparkle.xcframework`，兼容 `Package.swift` 与 XcodeGen `project.yml`。
  - 在 `Info.plist` 配置 `SUEnableAutomaticChecks = true` + `SUAutomaticallyUpdate = true`（不禁用 `SUAllowsAutomaticUpdates`），配合 `SPUUpdaterDelegate.updaterShouldPromptForPermissionToCheckForUpdates(_:) -> false` 与 `updater(_:willInstallUpdateOnQuit:immediateInstallationBlock:) -> true`，Sparkle 会在后台静默完成检查、下载、EdDSA 验签与解压，就绪后把可重复安全调用的 `immediateInstallationBlock` 交给宿主（Sparkle 2.3+ 文档明确支持在退出被取消时再次调用），实现“平时零打扰、就绪出单按钮、点击秒重启”。
- **本机环境实测**：本机已就绪 `Developer ID Application: AUTUMUS TECHNOLOGY JOINT STOCK COMPANY (56G4374H4G)`、`xcrun notarytool 1.1.3`、`xcodegen` 与 `gh`（`zfsherman`）；本机 Keychain 已有默认 Sparkle 密钥而 `--account snapcat` 槽位空闲，须显式使用 `--account snapcat` 隔离。

## UI / UX 设计锚点

- **风格基线与定稿**：分支 A 沿用 `DESIGN.md`（Crisp Atelier 浅色 / Satin Ink 深色 + Liquid Glass 单弹窗），已通过异构视觉总监盲审与 Verdict Pass（`disposition: ship`，0 回归）。
- **唯一新增界面元素**：菜单栏指挥中心（`368pt`）既有 `44pt` 底栏统一采用「左版本号 `v<shortVersion>` + 右侧 `28×28pt` 图标群 `[↓] ⚙ ⏻`」（圆角 `7pt`、间距 `6pt`，主面板零增高）；静默下载就绪时在设置图标左侧浮现淡蓝 `arrow.down.circle` 图标按钮（浅色 `#EDF5FF` 底 + `1px` `#C7E0FF` 边 + `#1458C2` 图标，深色 `#1F3044` 底 + `1px` `#2B4667` 边 + `#60A5FA` 图标，零外阴影；点击过渡原位显示 `12pt` 加载指示），无更新或静默下载期间仅显示左版本号与右设置/退出两枚图标。4 张 1:1 视觉定稿归档于 `docs-ai/002-app-updater/ui/`。

## 设计方案与关键接口

### 涉及文件清单（既有文件均已核验存在）
- **修改既有文件**：
  - `Package.swift`、`project.yml`、`Resources/Info.plist`
  - `Sources/SnapCatApp/App/FlowProtocols.swift`（新增 `UpdateServiceControlling` 与 `SnapCatAppActions` 的 `updateState` / `triggerRestartToUpdate()`）
  - `Sources/SnapCatApp/App/AppCoordinator.swift`（启动 `SparkleSilentUpdater`、同步捕获保护态、透传点击重启更新与捕获拦截轻提示）
  - `Sources/SnapCatApp/MenuBar/StatusBarController.swift`（在 `refreshContent()` 同步 `state.updateState`）
  - `Sources/SnapCatApp/MenuBar/MenuBarPopoverView.swift`（`MenuBarPopoverState` 增加 `updateState`；仅在既有 `44pt` 底栏 `偏好设置 ⌘,` 与 `退出 ⌘Q` 之间按需渲染紧凑 `25pt` 更新小按钮，主面板零增高）
- **新增文件**：
  - `Sources/SnapCatCore/Models/UpdateModels.swift`（`UpdateButtonState`：`.hidden` | `.readyToRestart(version: String)` | `.restarting(version: String)`）
  - `Sources/SnapCatApp/Updater/SparkleSilentUpdater.swift`（`@MainActor` 实现 `SPUUserDriver`、`SPUUpdaterDelegate`、`UpdateServiceControlling`；全静默后台下载、接管 `willInstallUpdateOnQuit` 回调、点击一键触发 `immediateInstallationBlock`、捕获护栏拦截、一次性续体安全管理、非 `.app` 回退与本地 `SNAPCAT_UPDATE_FEED_URL` 验收覆盖）
  - `scripts/release.sh`、`scripts/lib/appcast.py`（本地一键签名构建、可选公证、Sparkle CLI `--account snapcat` 签名与 `appcast.xml` 生成、`gh release create` 及 `--dry-run` 演练）
  - `Tests/SnapCatCoreTests/UpdateModelsTests.swift`、`Tests/SnapCatCoreTests/SparkleSilentUpdaterTests.swift`

## 决策切片与检查点

共 3 个精简高内聚切片、2 个波次（W0 → W1 双路并发），0 个中间 C 节点，合入后直通阶段 4 真机实测：

| 切片 / 检查点 | 范围与核心改动 | 风险 | 依赖 | 波次 | 前置验收标准与证据形式 |
| --- | --- | --- | --- | --- | --- |
| S0 | `Package.swift` + `project.yml` 接入 Sparkle `2.11.2+`；为 `--account snapcat` 生成 EdDSA 密钥并将公钥、`SUFeedURL`、`SUEnableAutomaticChecks = true`、`SUAutomaticallyUpdate = true` 写入 `Resources/Info.plist`；新增 `UpdateModels.swift`、扩展 `FlowProtocols.swift` 与 `AppCoordinator.swift` 最小可编译桩、补 `UpdateModelsTests.swift` | 常规 | - | W0 | `[cmd]` `swift test --filter UpdateModelsTests && xcodegen generate` 退出码 `0` |
| S1 | 实现 `SparkleSilentUpdater.swift`（全静默后台下载 + `willInstallUpdateOnQuit` 接管 + 一键立即重启 + 捕获安全护栏）、接入 `AppCoordinator.swift` / `StatusBarController.swift` / `MenuBarPopoverView.swift`（仅底栏 1 枚 `25pt` 紧凑更新小按钮，主面板零增高、设置页零改动），补 `SparkleSilentUpdaterTests.swift` | 高风险 | S0 | W1 | `[cmd]` `swift test --filter "SparkleSilentUpdaterTests\|PopoverCanvasLayoutTests"` 退出码 `0`；验证后台下载期间保持 `.hidden`、就绪后转 `.readyToRestart`、点击立即触发安装重启、捕获保护拦截并可再次点击、弹窗高度与布局零回归 |
| S2 | 实现 `scripts/release.sh` 与 `scripts/lib/appcast.py`（版本同步、Release 签名构建与 `codesign --verify`、可选 `notarytool` 公证、自动缓存 Sparkle CLI 执行 `--account snapcat` 验签与多版本 `appcast.xml` 生成、`gh release create` 及 `--dry-run` 演练） | 常规 | S0 | W1 | `[cmd]` `python3 -m unittest` + `bash -n scripts/release.sh` + `./scripts/release.sh --version 1.0.1 --build 2 --notes "演练发版" --skip-notarize --dry-run` 退出码 `0`，产出签名 `.zip` 与合法 `appcast.xml` |

## 冒烟与验收测试用例

| 用例 | 测试场景 | 所属端 | 关联切片 | 执行命令 / 入口 | 预期结果与证据形式 |
| --- | --- | --- | --- | --- | --- |
| TC1 | 全量 `swift test`（含 `UpdateModelsTests`、`SparkleSilentUpdaterTests` 及既有全量单测回归） | Core | S0, S1 | `swift test` | `[cmd]` 退出码 `0`，全量通过 |
| TC2 | `SnapCat.app` 打包、嵌入式 `Sparkle.framework`、`Info.plist` 静默下载清单与 Developer ID 严格签名核验 | Desktop | S0, S1 | `xcodegen generate && xcodebuild -project SnapCat.xcodeproj -scheme SnapCat -configuration Debug -derivedDataPath .build/DerivedData build` | `[cmd]` 退出码 `0`；`Sparkle.framework` 已嵌入、`SUFeedURL`/`SUPublicEDKey`/`SUAutomaticallyUpdate=true` 有效且 `codesign --verify --deep --strict` 通过 |
| TC3 | 真实 Sparkle 2 静默后台下载端到端实测（本地 `127.0.0.1` HTTP Feed + 真 EdDSA 签名包）：启动后静默在后台下载验签解压（期间菜单栏保持无更新行、零弹窗）→ 下载解压就绪后菜单栏自动浮现单按钮「新版本 1.1.0 已就绪 · 重启更新」→ 点击直接触发安装重启（并验证篡改签名包被静默拒绝、捕获保护拦截） | Desktop | S1, S2 | 启动带 `SNAPCAT_UPDATE_FEED_URL=http://127.0.0.1:<port>/appcast.xml` 的 `SnapCat.app` 经 `cua-driver` 实测 | `[screenshot+video]` 实拍静默期无按钮图、就绪后出现单按钮浅/深色图与点击秒速重启交互录屏，确认零 Sparkle 默认弹窗且真签名流转就绪、篡改签名不出现更新按钮 |
| TC4 | 本地一键发版脚本 `--dry-run` 全链路验证 | CLI | S2 | `./scripts/release.sh --version 1.0.1 --build 2 --notes "自动化发版验收" --skip-notarize --dry-run` | `[cmd]` 退出码 `0`，产出 `.build/release/1.0.1/SnapCat-1.0.1.zip` 与合法 `appcast.xml`（含 `sparkle:edSignature`），工作区无残留脏改动 |

## 备选方案与决策

1. **Sparkle 2 `SUAutomaticallyUpdate = true` + `willInstallUpdateOnQuit` 静默后台下载 vs 点击后前台下载**
   - 决策：采用静默后台下载。
   - 理由：后台静默完成下载、EdDSA 验签与解压，平时完全不打扰，也无需前台进度条；用户只在就绪后看到 1 个「新版本 x.y.z 已就绪 · 重启更新」按钮，一点即重启切换新版。
2. **独立 Keychain 账户 `--account snapcat` + GitHub Releases `releases/latest/download/appcast.xml`**
   - 决策：避免与本机已有 Sparkle 密钥冲突，且零 GitHub Pages / 额外提交成本。

## 增补记录

（后续按 write-ai-doc 追加）
