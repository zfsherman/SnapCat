import AppKit
import AVFoundation
import ImageIO
import SnapCatCore
import SwiftUI

/// Helper that crops the 1024×1024 Logo A app icon by 64px per side
/// and renders crisp rounded thumbnails with optional Light-mode inner border.
@MainActor
enum SnapCatBrandIcon {
    private static var cachedCropped: NSImage?

    static func croppedSourceImage() -> NSImage? {
        if let cached = cachedCropped {
            return cached
        }
        guard let original = SnapCatTokens.brandIconImage(),
              let cgImage = original.cgImage(forProposedRect: nil, context: nil, hints: nil) else {
            return nil
        }

        let w = cgImage.width
        let h = cgImage.height
        let insetX = Int((Double(w) * (64.0 / 1024.0)).rounded())
        let insetY = Int((Double(h) * (64.0 / 1024.0)).rounded())
        let cropRect = CGRect(
            x: insetX,
            y: insetY,
            width: max(1, w - insetX * 2),
            height: max(1, h - insetY * 2)
        )
        guard let cropped = cgImage.cropping(to: cropRect) else {
            cachedCropped = original
            return original
        }

        let image = NSImage(cgImage: cropped, size: NSSize(width: cropRect.width, height: cropRect.height))
        cachedCropped = image
        return image
    }

    static func makeRoundedIcon(size: CGFloat, cornerRadius: CGFloat) -> NSImage? {
        guard let source = croppedSourceImage() else { return nil }
        let targetSize = NSSize(width: size, height: size)
        let rendered = NSImage(size: targetSize)
        rendered.lockFocus()
        let rect = NSRect(origin: .zero, size: targetSize)
        let clip = NSBezierPath(roundedRect: rect, xRadius: cornerRadius, yRadius: cornerRadius)
        clip.addClip()
        source.draw(in: rect)
        rendered.unlockFocus()
        return rendered
    }
}

/// Shared reactive state pushed by `StatusBarController` into `MenuBarPopoverView`.
@MainActor
@Observable
public final class MenuBarPopoverState {
    public var expandedTab: WorkbenchTab?
    public var previousTab: WorkbenchTab = .general
    public var settings: AppSettings
    public var recentCaptures: [RecentCaptureItem]
    public var permissions: PermissionSnapshot
    public var recordingSnapshot: RecordingSessionSnapshot
    public var availableMicrophones: [AudioInputDevice]
    public var isScreenRowDetached: Bool = false
    public var activeHotkeyRecorder: CaptureKind? = nil
    public var hotkeyError: [CaptureKind: String] = [:]
    public var measuredSettingsContentHeight: CGFloat = 0

    public init(
        expandedTab: WorkbenchTab? = nil,
        settings: AppSettings,
        recentCaptures: [RecentCaptureItem],
        permissions: PermissionSnapshot,
        recordingSnapshot: RecordingSessionSnapshot,
        availableMicrophones: [AudioInputDevice]
    ) {
        self.expandedTab = expandedTab
        self.settings = settings
        self.recentCaptures = recentCaptures
        self.permissions = permissions
        self.recordingSnapshot = recordingSnapshot
        self.availableMicrophones = availableMicrophones
    }

    public var targetPopoverSize: CGSize {
        guard let tab = expandedTab else {
            let height = recentCaptures.isEmpty
                ? SnapCatTokens.PopoverSize.menuEmptyHeight
                : SnapCatTokens.PopoverSize.menuPopulatedHeight
            return CGSize(width: SnapCatTokens.PopoverSize.menuWidth, height: height)
        }

        let baseline: CGFloat
        switch tab {
        case .general:
            baseline = SnapCatTokens.PopoverSize.generalHeight
        case .recording:
            baseline = SnapCatTokens.PopoverSize.recordingHeight
        case .permissions:
            baseline = SnapCatTokens.PopoverSize.permissionsHeight
        }

        // Fixed 48pt header + 20pt top padding + content + 20pt bottom padding
        let measuredTotal = measuredSettingsContentHeight > 10
            ? ceil(48 + 40 + measuredSettingsContentHeight)
            : baseline
        return CGSize(
            width: SnapCatTokens.PopoverSize.settingsWidth,
            height: max(baseline, measuredTotal)
        )
    }
}

/// Root SwiftUI view hosting the seamless single-popover morph between:
/// - Menu Bar Command Center (368pt wide)
/// - Inline Settings Workbench (520pt wide)
public struct MenuBarPopoverView: View {
    @Bindable public var state: MenuBarPopoverState
    public let actions: any SnapCatAppActions
    public let onTargetSizeChanged: (CGSize) -> Void
    public let onRequestCollapse: () -> Void
    public let onRequestSwitchTab: (WorkbenchTab) -> Void
    public let onRequestOpenSettings: (WorkbenchTab) -> Void

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Namespace private var navNamespace

    public init(
        state: MenuBarPopoverState,
        actions: any SnapCatAppActions,
        onTargetSizeChanged: @escaping (CGSize) -> Void,
        onRequestCollapse: @escaping () -> Void,
        onRequestSwitchTab: @escaping (WorkbenchTab) -> Void,
        onRequestOpenSettings: @escaping (WorkbenchTab) -> Void
    ) {
        self.state = state
        self.actions = actions
        self.onTargetSizeChanged = onTargetSizeChanged
        self.onRequestCollapse = onRequestCollapse
        self.onRequestSwitchTab = onRequestSwitchTab
        self.onRequestOpenSettings = onRequestOpenSettings
    }

    public var body: some View {
        Group {
            if let activeTab = state.expandedTab {
                settingsShell(activeTab: activeTab)
                    .transition(reduceMotion ? .opacity : .opacity.combined(with: .offset(y: 6)))
            } else {
                menuCommandCenter
                    .transition(reduceMotion ? .opacity : .opacity.combined(with: .offset(y: -6)))
            }
        }
        .animation(
            reduceMotion
                ? .linear(duration: SnapCatTokens.Motion.reducedFadeDuration)
                : .easeOut(duration: SnapCatTokens.Motion.contentFadeDuration),
            value: state.expandedTab == nil
        )
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
    }

    // MARK: - Menu Bar Command Center (368pt wide)

    private var menuCommandCenter: some View {
        VStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 18) {
                // Top Dual Hero Tiles (162 × 78 each, 12pt gap)
                HStack(spacing: 12) {
                    screenshotHeroTile
                    recordingHeroTile
                }

                // Recent Captures 2×2 Gallery
                VStack(alignment: .leading, spacing: 12) {
                    Text("最近捕获")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(SnapCatTokens.primaryInk)

                    if state.recentCaptures.isEmpty {
                        emptyGalleryView
                    } else {
                        recentGalleryGrid
                    }
                }
            }
            .padding(.horizontal, 16)
            .padding(.top, 16)
            .padding(.bottom, 16)

            // Footer: 2 crisp hairlines wrapping 38pt output path row + 44pt actions row
            footerSection
        }
        .frame(width: SnapCatTokens.PopoverSize.menuWidth, alignment: .top)
    }

    private var screenshotHeroTile: some View {
        Button {
            actions.startScreenshotFlow()
        } label: {
            HStack(spacing: 12) {
                Image(systemName: "camera.viewfinder")
                    .font(.system(size: 28, weight: .regular))
                    .foregroundStyle(SnapCatTokens.viewfinderBlue)
                    .frame(width: 32, height: 32)
                    .accessibilityHidden(true)

                VStack(alignment: .leading, spacing: 6) {
                    Text("开始截图")
                        .font(.system(size: 14.5, weight: .semibold))
                        .foregroundStyle(SnapCatTokens.primaryInk)

                    MiniKeycapRow(symbols: state.settings.screenshotHotkey.keycapSymbols)
                }
            }
            .frame(width: 162, height: 78)
            .background(heroTileBackground(isActive: false))
            .contentShape(RoundedRectangle(cornerRadius: SnapCatTokens.Radius.heroTile, style: .continuous))
        }
        .buttonStyle(TilePressStyle())
        .accessibilityLabel("开始截图，快捷键 \(state.settings.screenshotHotkey.displayString)")
    }

    private var isRecordingActive: Bool {
        switch state.recordingSnapshot.state {
        case .recording, .paused, .countdown, .preparing, .finalizing:
            return true
        case .idle, .error:
            return false
        }
    }

    private var recordingHeroTile: some View {
        Button {
            if isRecordingActive {
                actions.stopRecording()
            } else {
                actions.startRecordingPrepFlow()
            }
        } label: {
            HStack(spacing: 12) {
                if isRecordingActive {
                    ZStack {
                        Circle()
                            .fill(SnapCatTokens.recordingCrimson)
                            .frame(width: 28, height: 28)
                        Image(systemName: "stop.fill")
                            .font(.system(size: 11, weight: .bold))
                            .foregroundStyle(Color.white)
                    }
                    .frame(width: 32, height: 32)
                    .accessibilityHidden(true)

                    VStack(alignment: .leading, spacing: 4) {
                        Text(state.recordingSnapshot.state == .paused ? "已暂停" : "停止录制")
                            .font(.system(size: 14.5, weight: .semibold))
                            .foregroundStyle(SnapCatTokens.recordingSymbol)

                        Text(state.recordingSnapshot.formattedElapsedTime)
                            .font(.system(size: 12, weight: .medium))
                            .monospacedDigit()
                            .foregroundStyle(SnapCatTokens.secondaryInk)
                    }
                } else {
                    Image(systemName: "record.circle")
                        .font(.system(size: 28, weight: .regular))
                        .foregroundStyle(SnapCatTokens.recordingSymbol)
                        .frame(width: 32, height: 32)
                        .accessibilityHidden(true)

                    VStack(alignment: .leading, spacing: 6) {
                        Text("开始录屏")
                            .font(.system(size: 14.5, weight: .semibold))
                            .foregroundStyle(SnapCatTokens.primaryInk)

                        MiniKeycapRow(symbols: state.settings.recordingHotkey.keycapSymbols)
                    }
                }
            }
            .frame(width: 162, height: 78)
            .background(heroTileBackground(isActive: isRecordingActive))
            .contentShape(RoundedRectangle(cornerRadius: SnapCatTokens.Radius.heroTile, style: .continuous))
        }
        .buttonStyle(TilePressStyle())
        .accessibilityLabel(
            isRecordingActive
                ? "停止录制，当前时长 \(state.recordingSnapshot.formattedElapsedTime)"
                : "开始录屏，快捷键 \(state.settings.recordingHotkey.displayString)"
        )
    }

    private func heroTileBackground(isActive: Bool) -> some View {
        RoundedRectangle(cornerRadius: SnapCatTokens.Radius.heroTile, style: .continuous)
            .fill(isActive ? SnapCatTokens.recordingSymbol.opacity(0.08) : SnapCatTokens.groupSurface)
            .overlay(
                RoundedRectangle(cornerRadius: SnapCatTokens.Radius.heroTile, style: .continuous)
                    .strokeBorder(
                        isActive ? SnapCatTokens.recordingSymbol.opacity(0.38) : SnapCatTokens.hairline,
                        lineWidth: 1
                    )
            )
            .shadow(
                color: Color.black.opacity(colorScheme == .dark ? 0.16 : 0.03),
                radius: 3,
                x: 0,
                y: 1
            )
    }

    private var emptyGalleryView: some View {
        VStack(spacing: 8) {
            Image(systemName: "photo")
                .font(.system(size: 28, weight: .regular))
                .foregroundStyle(SnapCatTokens.tertiaryInk.opacity(0.82))
                .accessibilityHidden(true)

            Text("暂无最近捕获")
                .font(.system(size: 14, weight: .semibold))
                .foregroundStyle(SnapCatTokens.primaryInk)

            Text("保存的截图和录屏会显示在这里。")
                .font(.system(size: 12))
                .foregroundStyle(SnapCatTokens.tertiaryInk)
        }
        .frame(maxWidth: .infinity)
        .frame(height: 118)
    }

    private var recentGalleryGrid: some View {
        let items = Array(state.recentCaptures.prefix(4))
        let columns = [
            GridItem(.fixed(162), spacing: 12),
            GridItem(.fixed(162), spacing: 12)
        ]

        return LazyVGrid(columns: columns, spacing: 16) {
            ForEach(items) { item in
                RecentCaptureTile(
                    item: item,
                    onCopy: { actions.copyRecentCapture(item) },
                    onReveal: { actions.revealInFinder(item.fileURL) }
                )
            }
        }
    }

    private var footerSection: some View {
        let dirURL = state.settings.defaultOutputDirectoryURL
        let breadcrumb = OutputPathManager.localizedBreadcrumb(for: dirURL)

        return VStack(spacing: 0) {
            Rectangle()
                .fill(SnapCatTokens.hairline)
                .frame(height: 1)

            // 38pt clickable output path row
            Button {
                actions.openOutputDirectory()
            } label: {
                HStack(spacing: 8) {
                    Image(systemName: "folder")
                        .font(.system(size: 15, weight: .regular))
                        .foregroundStyle(SnapCatTokens.viewfinderBlue)
                        .accessibilityHidden(true)

                    Text(breadcrumb)
                        .font(.system(size: 12.5, weight: .medium))
                        .foregroundStyle(SnapCatTokens.primaryInk)
                        .lineLimit(1)
                        .truncationMode(.middle)

                    Spacer(minLength: 8)

                    Image(systemName: "chevron.right")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(SnapCatTokens.tertiaryInk)
                        .accessibilityHidden(true)
                }
                .padding(.horizontal, 16)
                .frame(height: 38)
                .contentShape(Rectangle())
            }
            .buttonStyle(SubtleRowButtonStyle())
            .help(dirURL.path)
            .accessibilityLabel("打开输出目录 \(dirURL.path)")

            Rectangle()
                .fill(SnapCatTokens.hairline)
                .frame(height: 1)

            // 44pt bottom action bar: 偏好设置 ⌘,   退出 ⌘Q
            HStack {
                Button {
                    onRequestOpenSettings(.general)
                } label: {
                    HStack(spacing: 6) {
                        Image(systemName: "gearshape")
                            .font(.system(size: 15, weight: .regular))
                            .foregroundStyle(SnapCatTokens.secondaryInk)
                        Text("偏好设置")
                            .font(.system(size: 13, weight: .medium))
                            .foregroundStyle(SnapCatTokens.primaryInk)
                        Text("⌘,")
                            .font(.system(size: 12))
                            .foregroundStyle(SnapCatTokens.tertiaryInk)
                            .padding(.leading, 2)
                    }
                    .padding(.vertical, 6)
                    .padding(.horizontal, 4)
                    .contentShape(Rectangle())
                }
                .buttonStyle(SubtleRowButtonStyle())

                Spacer()

                Button {
                    actions.requestQuit()
                } label: {
                    HStack(spacing: 6) {
                        Image(systemName: "power")
                            .font(.system(size: 14, weight: .regular))
                            .foregroundStyle(SnapCatTokens.secondaryInk)
                        Text("退出")
                            .font(.system(size: 13, weight: .medium))
                            .foregroundStyle(SnapCatTokens.primaryInk)
                        Text("⌘Q")
                            .font(.system(size: 12))
                            .foregroundStyle(SnapCatTokens.tertiaryInk)
                            .padding(.leading, 2)
                    }
                    .padding(.vertical, 6)
                    .padding(.horizontal, 4)
                    .contentShape(Rectangle())
                }
                .buttonStyle(SubtleRowButtonStyle())
            }
            .padding(.horizontal, 14)
            .frame(height: 44)
        }
    }

    // MARK: - Inline Settings Workbench Shell (520pt wide)

    private func settingsShell(activeTab: WorkbenchTab) -> some View {
        let movingForward = activeTab.rawValue >= state.previousTab.rawValue
        let slideOffset: CGFloat = movingForward ? 8 : -8

        return VStack(spacing: 0) {
            // Fixed 48pt header bar
            settingsHeader(activeTab: activeTab)

            Rectangle()
                .fill(SnapCatTokens.hairline)
                .frame(height: 1)

            // Dynamic tab content with directional 180ms crossfade
            ZStack(alignment: .topLeading) {
                InlinePreferencesView(
                    tab: activeTab,
                    settings: state.settings,
                    permissions: state.permissions,
                    microphones: state.availableMicrophones,
                    isScreenRowDetached: state.isScreenRowDetached,
                    activeHotkeyRecorder: state.activeHotkeyRecorder,
                    hotkeyError: state.hotkeyError,
                    onChooseOutputDirectory: { actions.chooseDefaultOutputDirectory() },
                    onOpenOutputDirectory: { actions.openOutputDirectory() },
                    onHotkeyRecorderChanged: { recorder in
                        state.activeHotkeyRecorder = recorder
                        if recorder == nil {
                            state.hotkeyError.removeAll()
                        } else if let kind = recorder {
                            state.hotkeyError.removeValue(forKey: kind)
                        }
                    },
                    onResetHotkeys: {
                        state.activeHotkeyRecorder = nil
                        state.hotkeyError.removeAll()
                        actions.resetHotkeysToDefault()
                    },
                    onUpdateSettings: { actions.updateSettings($0) },
                    onRequestPermission: { kind, rect in
                        actions.requestPermission(kind, sourceRowScreenRect: rect)
                    },
                    onRelaunchAndContinue: { actions.relaunchAndContinuePermissionFlow() }
                )
                .id(activeTab)
                .onGeometryChange(for: CGFloat.self) { proxy in
                    proxy.size.height
                } action: { newHeight in
                    guard abs(state.measuredSettingsContentHeight - newHeight) > 0.5 else { return }
                    state.measuredSettingsContentHeight = newHeight
                    onTargetSizeChanged(state.targetPopoverSize)
                }
                .transition(
                    reduceMotion
                        ? .opacity
                        : .asymmetric(
                            insertion: .opacity.combined(with: .offset(x: slideOffset)),
                            removal: .opacity.combined(with: .offset(x: -slideOffset))
                        )
                )
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 20)
            .frame(maxWidth: .infinity, alignment: .topLeading)
            .clipped()
            .animation(
                reduceMotion
                    ? .linear(duration: SnapCatTokens.Motion.reducedFadeDuration)
                    : .easeOut(duration: SnapCatTokens.Motion.contentFadeDuration),
                value: activeTab
            )
        }
        .frame(width: SnapCatTokens.PopoverSize.settingsWidth, alignment: .top)
    }

    private func settingsHeader(activeTab: WorkbenchTab) -> some View {
        ZStack {
            // Left icon-only back button (28×28)
            HStack {
                BackHeaderButton(action: onRequestCollapse)
                Spacer()
                BrandHeaderBadge()
            }
            .padding(.horizontal, 12)

            // Centered 3-segment capsule nav (74 / 98 / 74, height 27, gap 2, track inset 3)
            HStack(spacing: 2) {
                ForEach(WorkbenchTab.allCases, id: \.self) { tab in
                    let isSelected = (activeTab == tab)
                    let width: CGFloat = (tab == .recording) ? 98 : 74
                    let showsAmberDot = (tab == .permissions && !state.permissions.isScreenCaptureReady)

                    Button {
                        guard activeTab != tab else { return }
                        onRequestSwitchTab(tab)
                    } label: {
                        HStack(spacing: 5) {
                            Text(tab.title)
                                .font(.system(size: 13, weight: isSelected ? .semibold : .medium))
                                .foregroundStyle(isSelected ? SnapCatTokens.primaryInk : SnapCatTokens.secondaryInk)

                            if showsAmberDot {
                                Circle()
                                    .fill(SnapCatTokens.warningAmber)
                                    .frame(width: 6, height: 6)
                                    .accessibilityHidden(true)
                            }
                        }
                        .frame(width: width, height: 27)
                        .background {
                            if isSelected {
                                RoundedRectangle(cornerRadius: SnapCatTokens.Radius.navThumb, style: .continuous)
                                    .fill(SnapCatTokens.navThumb)
                                    .overlay(
                                        RoundedRectangle(cornerRadius: SnapCatTokens.Radius.navThumb, style: .continuous)
                                            .strokeBorder(
                                                colorScheme == .dark ? Color.white.opacity(0.08) : SnapCatTokens.hairline,
                                                lineWidth: 0.8
                                            )
                                    )
                                    .shadow(
                                        color: Color.black.opacity(colorScheme == .dark ? 0.28 : 0.08),
                                        radius: 2,
                                        x: 0,
                                        y: 1
                                    )
                                    .matchedGeometryEffect(id: "nav-pill-thumb", in: navNamespace)
                            }
                        }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(showsAmberDot ? "\(tab.title)，缺少必需权限" : tab.title)
                    .accessibilityAddTraits(isSelected ? .isSelected : [])
                }
            }
            .padding(3)
            .background(
                RoundedRectangle(cornerRadius: SnapCatTokens.Radius.navTrack, style: .continuous)
                    .fill(SnapCatTokens.navTrack)
            )
            .animation(reduceMotion ? nil : SnapCatTokens.Motion.navPillSlide, value: activeTab)
        }
        .frame(height: 48)
    }
}

// MARK: - Subviews

private struct BackHeaderButton: View {
    let action: () -> Void
    @Environment(\.colorScheme) private var colorScheme
    @State private var isHovered = false

    var body: some View {
        Button(action: action) {
            Image(systemName: "chevron.left")
                .font(.system(size: 13.5, weight: .medium))
                .foregroundStyle(SnapCatTokens.toolSelectedInk)
                .frame(width: 28, height: 28)
                .background(
                    RoundedRectangle(cornerRadius: 7, style: .continuous)
                        .fill(
                            isHovered
                                ? (colorScheme == .dark ? Color.white.opacity(0.08) : SnapCatTokens.navTrack)
                                : Color.clear
                        )
                )
        }
        .buttonStyle(.plain)
        .onHover { isHovered = $0 }
        .help("返回")
        .accessibilityLabel("返回")
    }
}

private struct BrandHeaderBadge: View {
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        Group {
            if let nsImage = SnapCatBrandIcon.croppedSourceImage() {
                Image(nsImage: nsImage)
                    .resizable()
                    .interpolation(.high)
                    .aspectRatio(contentMode: .fill)
            } else {
                Image(nsImage: SnapCatStatusBarIcon.makeTemplateImage())
                    .resizable()
                    .renderingMode(.template)
                    .foregroundStyle(SnapCatTokens.viewfinderBlue)
                    .padding(3)
            }
        }
        .frame(width: 22, height: 22)
        .clipShape(RoundedRectangle(cornerRadius: 5.5, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 5.5, style: .continuous)
                .strokeBorder(
                    colorScheme == .dark ? Color.clear : SnapCatTokens.lightIconBorder,
                    lineWidth: 1
                )
        )
        .accessibilityHidden(true)
    }
}

private struct MiniKeycapRow: View {
    let symbols: [String]

    var body: some View {
        HStack(spacing: 3) {
            ForEach(Array(symbols.enumerated()), id: \.offset) { _, sym in
                Text(sym)
                    .font(.system(size: 9.5, weight: .semibold))
                    .foregroundStyle(SnapCatTokens.secondaryInk)
                    .frame(minWidth: sym.count > 2 ? 28 : 19, minHeight: 17, maxHeight: 17)
                    .padding(.horizontal, sym.count > 2 ? 4 : 0)
                    .background(
                        ZStack {
                            RoundedRectangle(cornerRadius: 4, style: .continuous)
                                .fill(SnapCatTokens.keycapLip)
                                .offset(y: 1)
                            RoundedRectangle(cornerRadius: 4, style: .continuous)
                                .fill(SnapCatTokens.keycapTop)
                                .overlay(
                                    RoundedRectangle(cornerRadius: 4, style: .continuous)
                                        .strokeBorder(SnapCatTokens.controlBorder, lineWidth: 0.7)
                                )
                        }
                    )
            }
        }
    }
}

private struct RecentCaptureTile: View {
    let item: RecentCaptureItem
    let onCopy: () -> Void
    let onReveal: () -> Void

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var thumbnail: NSImage?
    @State private var isHovered = false
    @FocusState private var isActionFocused: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            ZStack {
                RoundedRectangle(cornerRadius: SnapCatTokens.Radius.thumbnail, style: .continuous)
                    .fill(SnapCatTokens.surfaceWell)

                if let thumbnail {
                    Image(nsImage: thumbnail)
                        .resizable()
                        .aspectRatio(contentMode: .fill)
                        .frame(width: 162, height: 101)
                        .clipped()
                } else {
                    Image(systemName: item.kind == .recording ? "video" : "photo")
                        .font(.system(size: 20, weight: .regular))
                        .foregroundStyle(SnapCatTokens.tertiaryInk.opacity(0.65))
                        .accessibilityHidden(true)
                }

                // Centered 28pt dark circular play badge ONLY for videos
                if item.kind == .recording {
                    ZStack {
                        Circle()
                            .fill(Color(red: 0.07, green: 0.08, blue: 0.10).opacity(0.72))
                            .frame(width: 28, height: 28)
                        Circle()
                            .strokeBorder(Color.white.opacity(0.45), lineWidth: 1)
                            .frame(width: 28, height: 28)
                        Image(systemName: "play.fill")
                            .font(.system(size: 11, weight: .bold))
                            .foregroundStyle(Color.white)
                            .offset(x: 1)
                    }
                    .accessibilityHidden(true)
                }

                // Hover / keyboard-focused bottom-right dual-button action capsule.
                // Kept mounted so keyboard Tab and VoiceOver can always reach both actions.
                VStack {
                    Spacer(minLength: 0)
                    HStack {
                        Spacer(minLength: 0)
                        HStack(spacing: 0) {
                            Button(action: onCopy) {
                                Image(systemName: "doc.on.doc")
                                    .font(.system(size: 12.5, weight: .regular))
                                    .foregroundStyle(SnapCatTokens.primaryInk)
                                    .frame(width: 27, height: 26)
                                    .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .focused($isActionFocused)
                            .help("复制")
                            .accessibilityLabel("复制 \(item.fileURL.lastPathComponent)")

                            Rectangle()
                                .fill(SnapCatTokens.hairline)
                                .frame(width: 1, height: 14)

                            Button(action: onReveal) {
                                Image(systemName: "folder")
                                    .font(.system(size: 12.5, weight: .regular))
                                    .foregroundStyle(SnapCatTokens.primaryInk)
                                    .frame(width: 27, height: 26)
                                    .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .focused($isActionFocused)
                            .help("在 Finder 中显示")
                            .accessibilityLabel("在 Finder 中显示 \(item.fileURL.lastPathComponent)")
                        }
                        .background(
                            Capsule(style: .continuous)
                                .fill(SnapCatTokens.surface)
                        )
                        .overlay(
                            Capsule(style: .continuous)
                                .strokeBorder(SnapCatTokens.hairline, lineWidth: 1)
                        )
                        .shadow(
                            color: Color.black.opacity(colorScheme == .dark ? 0.35 : 0.14),
                            radius: 5,
                            x: 0,
                            y: 2
                        )
                    }
                }
                .padding(6)
                .opacity((isHovered || isActionFocused) ? 1.0 : 0.0)
                .allowsHitTesting(isHovered || isActionFocused)
                .animation(reduceMotion ? nil : .easeOut(duration: 0.12), value: isHovered || isActionFocused)
            }
            .frame(width: 162, height: 101)
            .clipShape(RoundedRectangle(cornerRadius: SnapCatTokens.Radius.thumbnail, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: SnapCatTokens.Radius.thumbnail, style: .continuous)
                    .strokeBorder(SnapCatTokens.hairline, lineWidth: 1)
            )
            .onHover { hovering in
                if reduceMotion {
                    isHovered = hovering
                } else {
                    withAnimation(.easeOut(duration: 0.12)) {
                        isHovered = hovering
                    }
                }
            }
            .help(item.fileURL.path)

            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Text(item.fileURL.lastPathComponent)
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(SnapCatTokens.primaryInk)
                    .lineLimit(1)
                    .truncationMode(.middle)

                Spacer(minLength: 4)

                Text(metaLabel)
                    .font(.system(size: 11))
                    .monospacedDigit()
                    .foregroundStyle(SnapCatTokens.tertiaryInk)
                    .fixedSize(horizontal: true, vertical: false)
            }
            .frame(width: 162)
        }
        .task(id: item.fileURL) {
            let loaded = await ThumbnailLoader.shared.loadThumbnail(for: item)
            if !Task.isCancelled {
                thumbnail = loaded
            }
        }
    }

    private var metaLabel: String {
        if item.kind == .recording, let seconds = item.durationSeconds {
            let total = max(0, Int(seconds.rounded()))
            let m = total / 60
            let s = total % 60
            return String(format: "%02d:%02d", m, s)
        }
        return ByteCountFormatter.string(fromByteCount: item.fileSizeBytes, countStyle: .file)
    }
}

private struct TilePressStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed ? 0.985 : 1.0)
            .animation(.easeOut(duration: 0.08), value: configuration.isPressed)
    }
}

private struct SubtleRowButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .opacity(configuration.isPressed ? 0.65 : 1.0)
    }
}

/// Bounded, downsampled async thumbnail cache for recent PNG screenshots and MP4 video first frames.
private actor ThumbnailLoader {
    static let shared = ThumbnailLoader()
    private let cache: NSCache<NSURL, NSImage> = {
        let c = NSCache<NSURL, NSImage>()
        c.countLimit = 24
        return c
    }()
    private static let maxThumbnailPixelSize: CGFloat = 360

    func loadThumbnail(for item: RecentCaptureItem) async -> NSImage? {
        let url = item.fileURL
        let key = url as NSURL
        if let cached = cache.object(forKey: key) {
            return cached
        }
        guard FileManager.default.fileExists(atPath: url.path) else {
            return nil
        }

        let image: NSImage?
        switch item.kind {
        case .screenshot:
            image = Self.downsampleImage(at: url, maxPixelSize: Self.maxThumbnailPixelSize)
        case .recording:
            image = await extractVideoFirstFrame(from: url)
        }

        if let image {
            cache.setObject(image, forKey: key)
        }
        return image
    }

    private static func downsampleImage(at url: URL, maxPixelSize: CGFloat) -> NSImage? {
        let sourceOptions: [CFString: Any] = [kCGImageSourceShouldCache: false]
        guard let source = CGImageSourceCreateWithURL(url as CFURL, sourceOptions as CFDictionary) else {
            return nil
        }
        let thumbOptions: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixelSize
        ]
        guard let cgImage = CGImageSourceCreateThumbnailAtIndex(source, 0, thumbOptions as CFDictionary) else {
            return nil
        }
        return NSImage(cgImage: cgImage, size: NSSize(width: cgImage.width, height: cgImage.height))
    }

    private func extractVideoFirstFrame(from url: URL) async -> NSImage? {
        let asset = AVURLAsset(url: url)
        let generator = AVAssetImageGenerator(asset: asset)
        generator.appliesPreferredTrackTransform = true
        generator.maximumSize = CGSize(width: Self.maxThumbnailPixelSize, height: Self.maxThumbnailPixelSize)
        let time = CMTime(seconds: 0.1, preferredTimescale: 600)
        do {
            let result = try await generator.image(at: time)
            return NSImage(cgImage: result.image, size: NSSize(width: result.image.width, height: result.image.height))
        } catch {
            return nil
        }
    }
}
