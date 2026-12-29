# 001 — SnapCat macOS 原生截图与带本地音频录屏工具 MVP：方案

| | |
| --- | --- |
| **状态** | 开发中（阶段 3 全合入；TC1–TC4 已通过，待 macOS TCC 授权复测 TC5/TC6） |
| **锚定日期** | 2026-12-29 |
| **主要 PR / Commit** | `feat/snapcat-mvp`：`c36bc68`..`1f4af36`（见 `001-action.md`） |
| **关联文档** | `DESIGN.md`、`docs-ai/001-snapcat-mvp/ui/`、[001-action.md](001-action.md) |

## 背景

在 macOS 日常沟通与演示场景中，需要一款轻量、响应迅速的本地原生桌面工具，同时解决两类高频需求：
1. 类似微信 Mac 截图的精准选区与即时标注（框选/窗口吸附 + 常见标注工具 + 一键确认复制到系统剪贴板）；
2. 免虚拟声卡即可录制系统本地音频与麦克风的高清录屏，并灵活输出到指定目录（默认落盘于下载目录子文件夹）。

项目存放于 `/Users/sim/code/SnapCat`，定位为纯 macOS 15.0+ 非沙盒原生菜单栏应用（Swift 6 + SwiftUI / AppKit + ScreenCaptureKit + AVFoundation）。

## 目标

- **常驻形态与全局唤起**：菜单栏常驻（`LSUIElement = true`，不占 Dock）；全局快捷键默认 `⌘⇧A` 启动截图、`⌘⇧R` 启动录屏（支持偏好设置自定义，无需辅助功能权限）；菜单栏面板提供快速入口、最近截图/录屏列表（复制/在 Finder 显示）、输出目录展示与权限状态引导。
- **截图与微信风格标注**：
  - 全屏冻结底图选区覆盖层（支持多显示器）：鼠标悬停自动吸附窗口，支持拖拽自定义框选、8 锚点微调、整体拖动、1:1 实时放大镜（十字准星 + 像素坐标/RGB）与选区尺寸提示。
  - 完整微信常用标注工具集：矩形、椭圆、箭头、自由画笔、文字输入、马赛克/高斯模糊打码、序号气泡（①②③ 自动递增），配备调色板、3 档粗细/字号、多步撤销/重做（`⌘Z` / `⌘⇧Z`）。
  - 确认后导出：点击「完成（✓）」、按 `Enter` 或双击选区，按 Retina 原始分辨率渲染标注并写入系统剪贴板（PNG + TIFF），弹出轻量完成反馈；工具栏同步提供「保存 PNG（↓）」按钮（默认定位到当前输出目录）与「取消（Esc / ✕）」。
- **带本地音频的高清录屏**：
  - 采集交互与微信截图保持一致，支持「**选区（悬停自动识别吸附窗口，点击选窗口、拖拽框选自定义区域） / 全屏**」无缝切换，默认导出 H.264 + AAC 的 `.mp4`（默认 60fps，偏好设置可选 30fps）。
  - 本地音频双路独立采集与实时软件混音：支持系统内录音频（桌面/App 声音，默认开启，自动排除 SnapCat 自身声音）与本机麦克风（默认关闭，支持选择输入设备），独立开关天然覆盖静音/单路/双路混录，并支持录制中实时静音切换。
  - 录制控制：录屏准备浮条支持切换模式、音源开关与当次改选输出目录；录制中顶部菜单栏展示红点与实时计时，桌面角落展示自动排除出录屏画面（防入镜）的悬浮控制条（停止、暂停/恢复、实时静音系统音/麦克风）；偏好设置支持可选 3 秒倒计时（默认关闭）。
- **输出目录管理**：
  - 默认输出目录为 `~/Downloads/SnapCat`（首次或写入前自动创建）；支持在偏好设置中修改长期默认路径，也支持在录屏准备浮条上当次一键改选输出目录。
  - 录屏按时间戳自动命名（`SnapCat_YYYY-MM-DD_HH-mm-ss.mp4`），录制完成后提供非打扰反馈并支持一键在 Finder 中定位。
- **运行与分发**：非沙盒本地原生 `.app`（支持 macOS 15.0+），免 App Store 沙盒限制，内置清晰的屏幕录制与麦克风 TCC 权限引导。

## 非目标（Out-of-Scope）

- **滚动长截图（自动滚动拼接长网页/长窗口）** — 理由：涉及模拟滚动事件、辅助功能权限与复杂图像拼接纠错，首版不引入。
- **OCR 图片文字识别与翻译** — 理由：偏离首版“截图+标注+剪贴板 / 录屏+音频+目录输出”核心闭环。
- **桌面悬浮贴图（类似 Snipaste Pin 到屏幕顶层）** — 理由：首版收拢窗口层级管理复杂度，后续可独立迭代。
- **录屏后期视频剪辑、GIF 动图转换与摄像头画中画** — 理由：避免首版引入重型时间轴编辑与多路视频合成。
- **云端图床上传、外链分享与账号登录系统** — 理由：纯本地隐私优先桌面工具，无需网络后端与账号体系。
- **Windows / Linux 跨平台支持与 Mac App Store 沙盒分发** — 理由：聚焦 macOS 原生 ScreenCaptureKit 音视频内录与系统材质体验。

## Spike / 前置验证结论

- **SDK 实测结论（MacOSX27.0.sdk，部署目标 macOS 15.0+）**：
  - `SCStream.h` 原生提供 `SCStreamOutputType.screen`、`SCStreamOutputType.audio`（macOS 13+ 系统音频）与 `SCStreamOutputType.microphone`（macOS 15+ 麦克风），以及 `SCStreamConfiguration.captureMicrophone`。
  - **关键约束发现**：`SCStream.h` 明确注明，使用 `SCRecordingOutput` 时若录制途中调用 `updateConfiguration` 修改流配置，录制会被强制中止；且多轨音频在部分播放器/微信中兼容性不佳。因此确定采用 **`SCStream` + `SCStreamOutput` + 自定义实时 PCM 软混音器 + `AVAssetWriter`（单轨立体声 48kHz AAC + H.264 MP4）**，从而原生支持录制中无中断暂停/恢复（时间戳偏移）与系统音/麦克风即时静音开关。

## UI / UX 设计锚点

- **风格基线与出稿路径**：分支 B 全新项目 · 界面模式 **`Operate`** · **纯净明亮高对比工作室美学（Things 3 × Linear Light × Craft 精神 · 浅色纯白 `#FFFFFF` + 锐利 `1px #E5E8EE` 极细线 + 实体键帽 + 清爽天蓝柔选态，深色纯墨 `#141517`/`#1A1C20` 高对比自适应，告别灰蒙雾感与旧式表格表单）** + 微信 Mac 风格胶囊悬浮标注栏。采用 **路径 1A（离线自包含 HTML 隔离原型）+ 真实生成「款 A · 晴空蓝小猫举选择框相机」品牌 Logo（`assets/app-icon.png`）+ 本机 SF Symbols**。
- **标志性设计（Signature Move）**：**单弹窗丝滑变形工作台、脱壳飞落贴底拖拽授权与精密光学取景 HUD**——「款 A · 晴空蓝小猫举选择框相机」品牌图标 + 菜单栏指挥中心（双雕塑感快捷瓷片 + 2×2 画廊）**点击「偏好设置」原地弹簧变形（`368×510 ⇄ 520×自适应高`）展开为顶部胶囊导航与实时录制微预览工作台**（无需弹出独立设置窗）+ **卡片脱壳变形飞落至系统设置列表底部的向上拖拽授权横幅** + **首次授权完成后的 Apple Magic Keyboard 快捷键引导窗** + 近光标 20px 贴身 1:1 像素放大镜 + 防入镜双路 4 柱电平录制胶囊。
- **设计系统与资产归档路径（用户拍板后正式落库）**：
  - 仓库正本：`DESIGN.md`（唯一真相源，含完整浅/深色令牌、弹窗弹簧变形动效规范、卡片脱壳飞落与贴底拖拽条规范、快捷键引导窗规范、统一 ≥3:1 无障碍关闭态开关令牌、SF Symbols 字典、状态机与微文案；待用户确认后由 `/Users/sim/.local/state/devflow/ui/snapcat-mvp/DESIGN.md` 归档至仓库根目录）；
  - 确认稿归档：`docs-ai/001-snapcat-mvp/ui/`（归档全部 18 张最终 1:1 截图、支持真实交互演示的离线原型 `index.html` 与真实栅格 `assets/{app-icon.png,statusbar-icon-template.png,Day.jpg,Night.jpg}`；**严禁复制 `DESIGN.md` 或本机个人品味档案进 `ui/`**）。
- **异构视觉总监盲审结论**：主笔为 Codex `gpt-6.3-astra (high)`，由全新干净上下文的 Claude `claude-opus-5-6 (high)` 与 Antigravity `gemini-4-neon (high)` 完成多轮盲审与最终 Verdict Pass 复核，裁决 **`disposition: ship`**（含贴底悬浮拖拽授权条、卡片脱壳变形飞落动效与首次授权 Magic Keyboard 快捷键引导窗复审）。
- **核心 UX 状态机与关键交接规格**：
  - **菜单栏与变形设置工作台（S4）**：**定制状态栏图标（`SnapCatStatusBarIcon`）**——18×18pt 单色模板矢量剪影「双猫耳 + 选择框」（自动跟随 macOS 浅/深色状态栏，呼应款 A 品牌 Logo），录制中切为珊瑚红点 + 等宽计时 `00:42`，暂停切为暂停态指示；`MenuBar Empty / Populated (368×自适应) ⇄ Settings Morph Workbench (520×按 Tab 自适应高度：通用 436 / 录屏 504 / 权限 268)`——全应用收口于同一悬浮弹窗，点击「偏好设置 `⌘,`」以弹簧动画（`response: 0.26, dampingFraction: 0.90`，锚定顶部箭头，支持中途打断与「降低动态效果」≤80ms 淡切）原地变形展开为顶部极简 `‹` 图标返回键 + 居中 3 段胶囊导航（滑块 `matchedGeometryEffect` 弹簧滑移 + 正文 8pt 方向性淡入）+ 右上角 22×22 款 A 小猫 Logo；**切换 3 个 Tab 时弹窗高度跟随内容平滑弹簧自适应**，点击 `‹` 或 `Esc` 丝滑收拢回主面板。
  - **自研贴底悬浮拖拽授权闭环 + 首次快捷键引导窗（S4 + S1）**：零第三方库依赖；首次触发截图/录屏缺屏幕录制权限时，自动展开菜单栏弹窗并定位至「权限」页；点击「去授权」先持久化一次性捕获意图与权限快照，原权限行原地化为虚线占位槽（`请在系统设置中完成`），原卡片同屏幕坐标脱壳起飞并经 `360 ms` 重叠交叉淡化（`0→220 ms` 旧快照淡出 / `60→280 ms` 新内容淡入，原生端按弹簧位移进度驱动）变形为**贴浮在系统设置「屏幕与系统音频录制」右侧列表正下方的向上拖拽横幅条（`PermissionTrackingPanelController`）**——通过 `CGWindowListCopyWindowInfo` 避开左侧系统侧边栏实时贴底跟随（拖动高刷/静止降频、系统身份验证/「Quit & Reopen」模态弹窗或切离前台时自动隐藏），提供 `<` 返回圆钮、向上蓝箭头与原生列表比例的 `SnapCat` 可拖拽条目（起拖时留空槽，无复制/粘贴路径按钮，无手动刷新按钮）。屏幕权限首次授予后，自动收起拖拽条并首次弹出 **`ShortcutOnboardingWindowController`（620×600 Magic Keyboard 快捷键引导窗）**——以动态矢量 78 键 Apple Magic Keyboard 实时点亮当前设置的截图（蓝）与录屏（珊瑚红）快捷键（主键相同时默认亮截图组并支持悬停/聚焦切换，F/J 定位横线在亮态反白），点击「开始使用」或直接按下快捷键收起并恢复本次捕获意图。
  - **截图与标注（S5）**：`Idle → Selection → Annotating ⇄ TextEditing → Toast → Idle`。8 工具属性精准规格：矢量笔宽 `2 / 3 / 5 pt`、文字 `15 / 20 / 26 pt`、序号半径 `11 / 14 / 18 pt`、马赛克格 `4 / 6 / 10`、模糊半径 `3 / 6 / 10`、8 色固定 sRGB（外观切换不重染已有标注）。
  - **录屏与混音（S6）**：`Idle → Prep → [Countdown 3-2-1] → Recording ⇄ Paused → Finalizing → Idle`（异常进 `Error` 并尽量抢救有效片段）。准备态采用与截图一致的微信式自动识别交互（`选区 | 全屏` 两段切换：`选区` 悬停自动吸附窗口、点击即选窗口、拖拽即框选自定义区域、拖动 8 锚点自由调整）；单次目录覆盖不回写长期偏好；录制中浮条通过 `SCContentFilter` 排除出画面，状态栏红点计时独立存在。
- **动效唯一参数源与「刻意不动清单」**：
  - **刻意不动**：热键唤起截图/录屏准备（0 ms 零缩放直出）、准星/放大镜/选框手柄/手绘路径（1:1 零滞后）、8 工具与颜色切换、录制红点与逐秒计时（不闪烁不滚动）、撤销重做。
  - **克制动效**：属性面板首次展开 `120ms` 淡入 + 临界阻尼弹簧（`response: 0.24, dampingFraction: 1.0`）、停靠栏跨选区松手翻边 `60ms/90ms` 淡出淡入、双路 4 柱 RMS 电平（`-48..0 dBFS`、15Hz、起音 `50ms` / 回落 `140ms`）、完成 Toast `110ms/90ms` 淡入淡出；全量响应 `accessibilityDisplayShouldReduceMotion`、`Reduce Transparency` 与 `Increase Contrast`。
- **跨栈工程桥接**：原生 macOS SwiftUI / AppKit 实现，阶段 3 挂载 `swiftui-pro`、`write-swift` 与 `apple-design` 规范，以 `DESIGN.md` 与 `docs-ai/001-snapcat-mvp/ui/` 1:1 截图作阶段 3/4 视觉保真对照基线。

## 设计方案与关键接口

### 工程组织与构建双轨
- **双轨构建**：根目录 `Package.swift` 定义 `SnapCatCore`（核心纯逻辑与采集/渲染/混音库）、`SnapCatApp`（纯原生零第三方依赖可执行目标）与 `SnapCatCoreTests`（秒级 `swift test` 单测）；根目录 `project.yml`（`xcodegen`）自动收录 `Sources/SnapCatCore`、`Sources/SnapCatApp` 与 `Resources/`，产出非沙盒原生 `SnapCat.app`（`LSUIElement = true`，部署目标 `macOS 15.0`）。
- **核心目录规划**：
  - `Sources/SnapCatCore/Models/`：`AppSettings.swift`、`CaptureModels.swift`、`AnnotationModels.swift`
  - `Sources/SnapCatCore/Services/`：`OutputPathManager.swift`、`SettingsStore.swift`、`PermissionService.swift`、`GlobalHotkeyManager.swift`、`ClipboardService.swift`
  - `Sources/SnapCatCore/Annotation/`：`SelectionGeometry.swift`、`AnnotationDocument.swift`、`AnnotationRenderer.swift`
  - `Sources/SnapCatCore/Capture/`：`ScreenSnapshotService.swift`、`AudioMixer.swift`、`RecordingWriter.swift`、`RecordingEngine.swift`
  - `Sources/SnapCatApp/DesignSystem/`：`SnapCatTokens.swift`（承接阶段 2B `DESIGN.md` 原生系统材质、字阶、圆角与动效令牌）
  - `Sources/SnapCatApp/App/`：`SnapCatApp.swift`、`AppCoordinator.swift`、`FlowProtocols.swift`
  - `Sources/SnapCatApp/MenuBar/`：`StatusBarController.swift`、`MenuBarPopoverView.swift`
  - `Sources/SnapCatApp/Overlay/`：`CaptureOverlayWindowController.swift`、`ScreenshotCanvasView.swift`、`AnnotationToolbarView.swift`、`MagnifierLoupeView.swift`
  - `Sources/SnapCatApp/Recording/`：`RecordingPrepOverlayController.swift`、`RecordingPrepBarView.swift`、`RecordingLiveHUDController.swift`、`RecordingLiveHUDView.swift`
  - `Sources/SnapCatApp/Preferences/`：`InlinePreferencesView.swift`、`LiveRecordingPreviewView.swift`、`HotkeyRecorderView.swift`
  - `Sources/SnapCatApp/Permissions/`：`PermissionsPaneView.swift`、`PermissionTrackingPanelController.swift`、`ShortcutOnboardingWindowController.swift`、`MagicKeyboardView.swift`
  - `Sources/SnapCatApp/Shared/`：`FeedbackToastController.swift`
  - `Tests/SnapCatCoreTests/`：`ServicesTests.swift`、`AnnotationEngineTests.swift`、`RecordingPipelineTests.swift`

### 关键数据类型与模块契约
- **配置、历史与路径契约**：
  - `AppSettings`：`defaultOutputDirectory`（默认 `~/Downloads/SnapCat`）、`screenshotHotkey`（默认 `⌘⇧A`）、`recordingHotkey`（默认 `⌘⇧R`）、`recordingFPS`（`.fps60` / `.fps30`）、`defaultCaptureSystemAudio`（`true`）、`defaultCaptureMicrophone`（`false`）、`preferredMicrophoneID`、`countdownEnabled`（`false`，3 秒）、`showFloatingControlBar`（`true`）、`showCursorInRecording`（`true`）、`hasShownShortcutOnboarding`（`false`，首次完成屏幕录制授权后置 `true`）；`SettingsStore` 同步持久化一次性跨重启 `PendingPermissionHandoff`（发起来源、待恢复捕获意图与发起前授权快照，支持系统「Quit & Reopen」或「重启并继续」后消费复核）。
  - `RecentCaptureItem`：`id`、`kind`（`.screenshot` / `.recording`）、`createdAt`、`fileURL: URL`（仅保存落盘的 PNG/MP4 写入历史，纯剪贴板截图不制造虚假文件条目）、`fileSizeBytes: Int64`、`pixelSize`、`durationSeconds: TimeInterval?`；菜单栏展示最近 5 项（最多持久化 20 项），文件缺失时优雅提示并清理。
  - `OutputPathManager`：`defaultDirectoryURL()`、`ensureDirectoryExists(at:)`、`makeRecordingFileURL(in:now:)`（`SnapCat_YYYY-MM-DD_HH-mm-ss.mp4`，同秒递增防覆盖）、`makeScreenshotFileURL(in:now:)`（`.png`）。
- **截图与标注引擎契约**：
  - `AnnotationTool`：`.rectangle`、`.ellipse`、`.arrow`、`.brush`、`.text`、`.mosaic`、`.blur`、`.stepNumber`；3 档尺寸严格对齐 `DESIGN.md`（线条 `2 / 3 / 5 pt`、文字 `15 / 20 / 26 pt`、序号半径 `11 / 14 / 18 pt`、马赛克格 `4 / 6 / 10`、模糊半径 `3 / 6 / 10`）与 8 色固定 sRGB 调色板。
  - `AnnotationDocument`：纯值语义文档状态机，支持 `append` / `update` / `undo` / `redo`，`nextStepNumber` 根据当前有效序号项动态推导确保撤销重做不跳号。
  - `AnnotationRenderer.render(baseImage:cropRectInImagePixels:scaleFactor:items:) throws -> CGImage`：按 Retina 物理像素全分辨率离屏合成（`CIPixellate` 局部马赛克、`CIGaussianBlur` 局部模糊 + CoreGraphics 矢量图形/文字/序号气泡）。
  - `ClipboardService.copyImage(_:)`：向 `NSPasteboard.general` 同时写入无损 PNG 与 TIFF，保障微信、浏览器、Preview、Keynote 等粘贴目标一致清晰；另提供 `copyFileURL(_:)` 支持菜单栏最近录屏项一键复制文件引用。
- **录屏与本地音频混音契约（高风险核心）**：
  - `AudioMixer`：线程安全 48kHz 立体声 Float32 PCM 实时混音器；用 `AVAudioConverter` 统一系统音频（`SCStreamOutputType.audio`）与异构采样率/单声道麦克风（`SCStreamOutputType.microphone`）；支持录制中零中断静音开关（`isSystemAudioMuted` / `isMicrophoneMuted`）、软限幅防爆音，并按 `-48..0 dBFS`（约 15Hz）输出双路 4 柱实时 RMS 电平（清晰区分静音与无输入）。
  - `RecordingWriter`：封装 `AVAssetWriter`（`AVFileType.mp4`，H.264 偶数宽高对齐 + 48kHz 立体声 192kbps 单轨 AAC）；内置暂停/恢复时间戳偏移（`pausedAccumulatedDuration`），确保暂停续录无卡顿冻结帧与音画漂移。
  - `RecordingEngine`：驱动 `SCStream`（`excludesCurrentProcessAudio = true`，`SCContentFilter` 排除 SnapCat 自身窗口实现悬浮条防入镜）并向 UI 发布 `@MainActor` `RecordingSessionSnapshot`（状态、计时、双路实时 dBFS 电平、静音态、麦克风接入态、当前会话输出目录）。

## 决策切片与检查点

| 切片 / 检查点 | 范围与核心改动 | 风险 | 依赖 | 波次 | 前置验收标准与证据形式 |
| --- | --- | --- | --- | --- | --- |
| S0 | 初始化 `Package.swift`、`project.yml`（零外部第三方依赖）、`Resources/`（Info.plist、无沙盒配置、款 A 小猫相机 `AppIcon.appiconset`）、`SnapCatCore/Models/`、`SnapCatApp/DesignSystem/SnapCatTokens.swift` 与 `FlowProtocols.swift` 最小可编译骨架 | 常规 | - | W0 | `[cmd]` `swift build && xcodegen generate && xcodebuild -project SnapCat.xcodeproj -scheme SnapCat -configuration Debug -derivedDataPath .build/DerivedData build` 退出码 `0` |
| S1 | `OutputPathManager`、`SettingsStore`、`PermissionService`（官方无打扰 TCC 检测 `CGPreflightScreenCaptureAccess` / `AVCaptureDevice` + 系统设置直达 + 激活自动刷新 + 应用重启辅助）、`GlobalHotkeyManager`（Carbon）、`ClipboardService` 与 `ServicesTests` | 常规 | S0 | W1 | `[cmd]` `swift test --filter ServicesTests` 退出码 `0`；验证默认路径 `~/Downloads/SnapCat`、自定义目录覆盖、同秒文件名防冲突、权限状态检测、配置持久化与 PNG+TIFF 剪贴板回读 |
| S2 | `SelectionGeometry`（坐标转换/窗口吸附/8 锚点缩放/放大镜）、`AnnotationDocument`、`AnnotationRenderer`（8 类标注含马赛克与模糊）、`ScreenSnapshotService` 与 `AnnotationEngineTests` | 常规 | S0 | W1 | `[cmd]` `swift test --filter AnnotationEngineTests` 退出码 `0`；验证 8 类标注 Retina 渲染非空像素变化、马赛克/模糊区域生效、序号撤销重做连续性、窗口吸附命中最顶层非自身窗口 |
| S3 | `AudioMixer`（48kHz 立体声软混音/重采样/实时静音/软限幅）、`RecordingWriter`（H.264+AAC MP4 + 暂停时间戳偏移）、`RecordingEngine`（SCStream 防入镜/三模式）与 `RecordingPipelineTests` | 高风险 | S0 | W1 | `[cmd]` `swift test --filter RecordingPipelineTests` 退出码 `0`；合成系统音+44.1kHz 单声道麦克风+测试帧真实产出 `.mp4`，断言静音归零、暂停续录时长连续且 `AVURLAsset` 读取到 H.264 视频轨与 AAC 音轨 |
| C1（检查点） | 汇合 S1+S2+S3 执行 Core 全量集成验证（默认自动集成通过即放行） | Gate | S1, S2, S3 | Gate | `[cmd]` 全量 `swift test` 退出码 `0`；通过测试夹具导出样本 MP4 并由 `ffprobe` 校验 `codec_name=h264` 与 `codec_name=aac`（48000Hz stereo）且无流错误 |
| S4 | 菜单栏单弹窗变形工作台（`StatusBarController`、`MenuBarPopoverView`：主面板点击「偏好设置」原地弹簧变形为顶部 `‹` 图标返回键 + 3 段胶囊导航工作台，**切换 Tab 时滑块与高度按内容平滑弹簧自适应**）、**自研贴底悬浮向上拖拽授权横幅与卡片脱壳变形飞落动画（`PermissionTrackingPanelController`）**、**首次授权完成后的 Magic Keyboard 快捷键引导窗（`ShortcutOnboardingWindowController` + `MagicKeyboardView`）**及 `FeedbackToastController`（严格对齐 `DESIGN.md` 与 `ui/`） | 常规 | C1 | W2 | `[cmd]` `swift build` 退出码 `0`；单弹窗弹簧变形与按 Tab 自适应高度设置工作台、实时录制微预览舞台、快捷键录制、贴底拖拽授权条与首次快捷键引导窗绑定完整且浅/深色令牌全部来自 `SnapCatTokens` |
| S5 | 全屏冻结截图选区覆盖层（多显示器 `NSPanel`）、窗口自动吸附、1:1 放大镜与尺寸标签、微信风格 8 工具标注画布（含内联文字编辑、颜色/粗细/撤销重做）与自适应位置悬浮标注栏 | 高风险 | C1 | W2 | `[cmd]` `swift build` 退出码 `0`；8 类标注交互、双击/Enter/✓ 确认复制剪贴板与 ↓ 保存 PNG 链路完整接入 `AnnotationRenderer` 与 `ClipboardService` |
| S6 | 录屏准备选区覆盖层（微信式窗口/区域自动识别 + `选区 \| 全屏` 切换、系统音/麦克风开关、当次改选目录浮条、可选 3 秒倒计时）与防入镜录制中悬浮控制条（实时计时、暂停/恢复、实时静音与音频微电平） | 高风险 | C1 | W2 | `[cmd]` `swift build` 退出码 `0`；准备态与录制中悬浮条严格绑定 `RecordingEngine` 状态机并注册进 `SCContentFilter` 排除窗口清单 |
| S7 | `AppCoordinator` 与 `SnapCatApp` 全链路装配、全局快捷键回调绑定、`xcodegen` + `xcodebuild` 打包验证 `SnapCat.app` | 常规 | S4, S5, S6 | W3 | `[cmd]` `swift test && xcodegen generate && xcodebuild -project SnapCat.xcodeproj -scheme SnapCat -configuration Debug -derivedDataPath .build/DerivedData build` 退出码 `0`，产出可启动 `.app` |

## 冒烟与验收测试用例

| 用例 | 测试场景 | 所属端 | 关联切片 | 执行命令 / 入口 | 预期结果与证据形式 |
| --- | --- | --- | --- | --- | --- |
| TC1 | 默认输出目录 `~/Downloads/SnapCat` 自动创建、自定义目录持久化、当次覆盖路径与同秒防冲突命名 | Core | C1 | `swift test --filter ServicesTests` | `[cmd]` 退出码 `0`，默认路径与自定义目录读写回查完全匹配 |
| TC2 | 8 类微信风格标注（矩形/椭圆/箭头/画笔/文字/马赛克/模糊/序号气泡）Retina 合成、撤销重做及剪贴板 PNG+TIFF 回读 | Core | C1 | `swift test --filter AnnotationEngineTests\|ServicesTests` | `[cmd]` 退出码 `0`，渲染图尺寸与 Retina 比例一致且剪贴板读回有效 PNG/TIFF |
| TC3 | 系统音 + 44.1kHz 单声道麦克风实时软混音、录制中静音归零、暂停续录时间戳连续与真实 H.264+AAC MP4 校验 | Core | C1 | `swift test --filter RecordingPipelineTests` + `ffprobe` 校验样本 MP4 | `[cmd]` 退出码 `0`，`ffprobe` 确认含 `h264` 视频轨与 `aac` 48kHz 立体声单音轨且时长与暂停剔除一致 |
| TC4 | `SnapCat.app` 非沙盒打包启动、菜单栏常驻（无 Dock 图标）、单弹窗原位变形设置工作台、贴底拖拽授权条与首次授权 Magic Keyboard 快捷键引导窗浅/深外观视觉保真 | Desktop | S4, S7 | 启动 `.build/DerivedData/Build/Products/Debug/SnapCat.app` 并经 `cua-driver` 交互 | `[cmd]`+`[screenshot]` 进程存活、`LSUIElement` 生效、菜单栏面板、三页设置、贴底拖拽条与快捷键引导窗 1:1 截图对齐 `docs-ai/001-snapcat-mvp/ui/` |
| TC5 | 截图选区与微信风格标注闭环：唤起冻结选区 → 吸附/框选 → 放大镜/尺寸显示 → 绘制多类标注+马赛克+序号+撤销 → 确认复制剪贴板 & 保存 PNG | Desktop | S5, S7 | `⌘⇧A` 或菜单栏「开始截图」进入交互链路 | `[screenshot+video]` 全程交互录屏 + 标注态截图；确认后系统剪贴板真实读回含标注的 PNG 图像，保存按钮成功在目标目录产出 PNG |
| TC6 | 带本地音频录屏闭环：唤起录屏准备浮条 → 切换模式/系统音/麦克风与当次改选输出目录 → 防入镜悬浮控制条暂停/恢复/静音/停止 → 校验导出 MP4 与默认目录回落 | Desktop | S6, S7 | `⌘⇧R` 或菜单栏「开始录屏」进入录制链路 | `[screenshot+video]` 准备浮条/录制中控制条截图与录制交互过程录屏；指定目录下产出 `SnapCat_*.mp4`，`ffprobe` 验证 H.264 + AAC 音视频流有效且悬浮条未入镜 |

> 注：阶段 4 执行 `TC5` / `TC6` 真实全屏捕获前，若当前宿主机尚未为新编译的 `SnapCat.app` 授予 macOS「屏幕录制与系统音频录制」或「麦克风」TCC 权限，QA 先完成所有无权限阻塞的校验（`TC1..TC4` 及权限引导页实测），再按硬停规则提示用户在系统设置勾选权限后完成真机捕获取证。

## 备选方案与决策

1. **纯 macOS 原生 Swift + ScreenCaptureKit vs Tauri / Electron**
   - 决策：选纯 macOS 原生（Swift 6 + SwiftUI / AppKit + ScreenCaptureKit）。
   - 理由：免虚拟声卡直采系统音频与麦克风、全屏多显示器透明选区与 Retina 1:1 标注零桥接开销、内存占用极低。
2. **自定义 `SCStreamOutput` + PCM 软混音 + `AVAssetWriter` vs `SCRecordingOutput`**
   - 决策：选 `SCStreamOutput` + 自定义 PCM 混音 + `AVAssetWriter`。
   - 理由：`SCRecordingOutput` 无法在不中断录制的前提下动态修改音频静音或可靠处理暂停/恢复时间戳偏移，自定义管线同时产出单音轨通用 H.264/AAC MP4，确保微信/浏览器/QuickTime 100% 可播。
3. **非沙盒本地 `.app` + Carbon `RegisterEventHotKey` vs App Sandbox + `CGEventTap`**
   - 决策：选非沙盒本地 `.app` + Carbon `RegisterEventHotKey`。
   - 理由：任意用户自选录屏目录直接读写无书签失效风险，全局快捷键 `⌘⇧A`/`⌘⇧R` 无需额外申请系统辅助功能权限。

## 增补记录

（后续按 write-ai-doc 追加）
