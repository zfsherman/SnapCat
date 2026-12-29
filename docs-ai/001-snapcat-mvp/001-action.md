# 001 — SnapCat macOS 原生截图与带本地音频录屏工具 MVP：行动日志

| | |
| --- | --- |
| **对应方案** | [000-plan.md](000-plan.md) |
| **当前状态** | 已实现（阶段 3 全部 8 切片 + C1 合入；阶段 4 验收 **6/6 全部通过**） |
| **分支** | `feat/snapcat-mvp` |
| **更新日期** | 2026-12-29 |

## 实施时间线与提交记录

| 阶段 / 切片 | Commit | 摘要 |
| --- | --- | --- |
| 设计定稿归档 | `c36bc68` | 归档唯一正本 `DESIGN.md` 与 18 张 1:1 定稿基准图至 `docs-ai/001-snapcat-mvp/ui/` |
| `S0` 工程骨架 | `39ff1aa` | 双轨构建（`Package.swift` + `project.yml`）、无沙盒配置、款 A `AppIcon.appiconset`、核心 Models、`SnapCatTokens`（含单色猫耳模板图标）与 `FlowProtocols` |
| `S1` 基础服务 | `8776779` | `OutputPathManager`（含独占防覆盖）、`SettingsStore`、`PermissionService`、`GlobalHotkeyManager`（Carbon）、`ClipboardService`（PNG+TIFF）与 `ServicesTests`（13/13） |
| `S2` 标注与抓屏 | `68a3033` | `SelectionGeometry`、`AnnotationDocument`、`AnnotationRenderer`（8 工具 Retina 合成 + fail-closed 打码）、`ScreenSnapshotService` 与 `AnnotationEngineTests`（15/15） |
| `S3` 混音与录屏引擎 | `43130e6` | `AudioMixer`（48kHz 立体声软混音/无 layout 多声道防崩溃/实时静音/dBFS 电平）、`RecordingWriter`（防 AAC 音画漂移补静音与重叠裁切/偶数对齐）、`RecordingEngine`（`SCStream` 应用级防入镜）与 `RecordingPipelineTests`（13/13 + ASan） |
| `C1` Core 检查点 | Gate | 全量 `swift test`（43/43）+ `ffprobe` 实测 `H.264 640×360 + AAC 48000Hz stereo` 0.800s 精确对齐 |
| `S4` 菜单栏与授权流 | `1007802` | `StatusBarController`、`MenuBarPopoverView`、`InlinePreferencesView`、`LiveRecordingPreviewView`、`HotkeyRecorderView`、`PermissionsPaneView`、`PermissionTrackingPanelController`（脱壳飞落与贴底拖拽）、`ShortcutOnboardingWindowController`、`MagicKeyboardView`、`FeedbackToastController` |
| `S6` 录屏交互与 HUD | `45d7acd` | `RecordingPrepOverlayController`、`RecordingPrepBarView`、`RecordingLiveHUDController`、`RecordingLiveHUDView`（胶囊材质裁剪、`sharingType = .none`、TCC 层级让渡） |
| `S5` 截图选区与画布 | `d65ff0e` | `CaptureOverlayWindowController`（`NSSavePanel` 层级提升）、`ScreenshotCanvasView`（8 工具实时预览、IME 安全内联文字、固定原图打码）、`AnnotationToolbarView`、`MagnifierLoupeView` |
| `S7` 全链路装配 | `ed68ca3` | `AppCoordinator` 与 `SnapCatApp` 全链路接线（热键、handoff 恢复、全阶段互斥、录制中退出保护）及 `SnapCat.app` 打包 |
| `TC4` 缺陷修复 | `1f4af36` | 修复 `LiveRecordingPreviewView` 背景椭圆撑破 488×126 容器溢出及光标压字偏移 |

## 落地现状与构建产物

- **零外部第三方依赖**的纯原生 Swift 6 / macOS 15.0+ 应用，支持 `swift test` 与 `xcodegen + xcodebuild` 双轨构建。
- 最新 Debug 产物：`/Users/sim/code/SnapCat/.build/DerivedData/Build/Products/Debug/SnapCat.app`（`LSUIElement = true`、`com.apple.security.app-sandbox = false`）。
- 全部 8 个开发切片均经过独立异构干净上下文代码 Review（及高风险专项旗舰强审）闭环。

## 真实测试与验收证据摘要

| 用例 | 结果 | 执行方与实测证据 |
| --- | --- | --- |
| `TC1` | `passed` | `swift test --filter ServicesTests`（13/13，退出码 0）：默认 `~/Downloads/SnapCat`、目录写校验、同秒与 8 路并发防覆盖命名、配置与 handoff 持久化 |
| `TC2` | `passed` | `swift test --filter AnnotationEngineTests\|ServicesTests`（15 + 13，退出码 0）：8 工具 Retina 合成、非对称 2× 方向性防翻转、打码 fail-closed、隔离剪贴板 PNG+TIFF 回读 |
| `TC3` | `passed` | `swift test --filter RecordingPipelineTests`（13/13 + ASan）+ `ffprobe` 样本实测：`h264 640×360` + `aac 48000Hz 2ch`，含 0.4s 静默跳空、多次非整帧暂停重叠与无 layout 4 声道兼容 |
| `TC4` | `passed`（Attempt 2） | 首轮独立黑盒 QA（`codex gpt-6.1-terra`）检出「录屏与音频」页顶部 `LiveRecordingPreviewView` 右侧溢出；经独立只读分诊与独立修复（`1f4af36`）重编 `SnapCat.app` 后，由异构黑盒 QA（`antigravity gemini-helium`）第 2 轮真机实测通过（舞台精确 `488×126pt`、规格标签/迷你控制条/空行光标/倒计时与双路电平切换联动正常，菜单栏无 Dock 图标）。证据存 `~/.local/state/devflow/evidence/snapcat-mvp/5b21ec4047f04f4f97e788ddb89f8f18/TC4/2/` |
| `TC5` | `passed`（复测通过） | 独立黑盒 QA（`antigravity gemini-helium`）真机实测通过：`⌘⇧A` 唤起全屏冻结选区，框选 `600×380 pt`（2× `1200×760`），实测矩形、箭头、马赛克、序号 `①`/`②` 及 `⌘Z` 撤销续号连续性；确认 `✓` 后系统剪贴板真实读回 `public.png`（166,813 B）与 `public.tiff`（3,651,598 B）均为 `1200×760` 且零 HUD 混入；`↓` 调起 `NSSavePanel` 正常浮于冻结层上方并落盘合法 PNG（156,975 B）至 `~/Downloads/SnapCat/`。证据存 `~/.local/state/devflow/evidence/snapcat-mvp/5b21ec4047f04f4f97e788ddb89f8f18/TC5/3/` |
| `TC6` | `passed`（复测通过） | 独立黑盒 QA（`antigravity gemini-helium`）真机实测通过：`⌘⇧R` 唤起准备层（AX 校验 `选区` 默认选中、`系统音频` 默认开、`麦克风` 默认关、输出目录 `~/Downloads/SnapCat`），框选 `720×440 pt` 开始录制；右下角 Live HUD（`340×48`、`sharing=0`）实测暂停 1.6s → 继续 1.8s → 停止并弹「录屏已保存」Toast；导出 `SnapCat_*.mp4`（3.0 MB）经 `ffprobe` 校验为 `h264 1440×880 60fps` + 单轨 `aac 48000Hz 2ch`（时长 `18.51s` 扣除暂停空洞），双帧抽样复核完全无悬浮条/选框入镜。证据存 `~/.local/state/devflow/evidence/snapcat-mvp/5b21ec4047f04f4f97e788ddb89f8f18/TC6/3/` |

## 与 000-plan.md 的实际偏差与 L1 适配

- `FlowProtocols.swift` 增补 `ShortcutOnboardingOutcome` 三态（`.cancelled` / `.resumePending` / `.capture(CaptureKind)`）与 `cancelPendingPermissionFlow()`，确保引导窗取消与恢复意图严格隔离。
- `RecordingEngine` 对全屏/区域录屏优先采用 `SCContentFilter` 应用级排除本进程（并保留窗口 ID 与 PID 双重过滤回退），确保录制启动后创建的悬浮控制条同样 100% 不入镜。
- 无架构级或范围级偏差（严格未引入 `Out-of-Scope` 功能）。

## 遗留问题与后续可选打磨观察

暂无阻塞性遗留问题（`TC1–TC6` 全部通过）。以下为真机验收顺手记录的非阻塞体验微调观察，可供后续迭代参考：
1. **中文系统文字工具图标**：macOS 简体中文环境下 SF Symbol `textformat` 渲染为「格式」而非 `Aa`，可按需改用固定 `Aa` 字形。
2. **微预览双路音源标签间距**：录屏设置页双路音源同开（`H.264 · 60 fps · 系统音频 + 麦克风`）时，左上规格胶囊略微搭到居中示例代码窗的左上三点。
3. **截图放大镜显隐与马赛克纯水平笔触**：可按需在 `NSSavePanel` 弹出或进入标注绘制时自动隐藏光学放大镜，并复查马赛克工具 `dy == 0` 极扁矩形落笔阈值。
