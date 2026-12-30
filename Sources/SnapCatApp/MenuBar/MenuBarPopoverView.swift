import AppKit
import AVFoundation
import Combine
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
    public var recentCaptures: [RecentCaptureItem] {
        didSet {
            if Self.rowCount(for: oldValue.count) != menuRowCount {
                measuredMenuContentHeight = 0
            }
        }
    }

    private static func rowCount(for count: Int) -> Int {
        (min(count, 4) + 1) / 2
    }

    fileprivate var menuRowCount: Int { Self.rowCount(for: recentCaptures.count) }
    fileprivate(set) var measuredMenuContentHeight: CGFloat = 0

    public var permissions: PermissionSnapshot {
        didSet {
            if (oldValue.screenRecording == .needsRelaunch) != (permissions.screenRecording == .needsRelaunch) {
                measuredSettingsContentHeight[.permissions] = nil
            }
        }
    }
    public var recordingSnapshot: RecordingSessionSnapshot
    public var updateState: UpdateButtonState
    public var availableMicrophones: [AudioInputDevice]
    public var isScreenRowDetached: Bool = false {
        didSet {
            if oldValue != isScreenRowDetached { measuredSettingsContentHeight[.permissions] = nil }
        }
    }
    public var activeHotkeyRecorder: CaptureKind? = nil
    public var hotkeyError: [CaptureKind: String] = [:] {
        didSet {
            if oldValue != hotkeyError { measuredSettingsContentHeight[.general] = nil }
        }
    }
    private(set) var measuredSettingsContentHeight: [WorkbenchTab: CGFloat] = [:]
    var canvasLayout: PopoverCanvasLayout?
    var displayOptions = PopoverDisplayOptions.current

    public init(
        expandedTab: WorkbenchTab? = nil,
        settings: AppSettings,
        recentCaptures: [RecentCaptureItem],
        permissions: PermissionSnapshot,
        recordingSnapshot: RecordingSessionSnapshot,
        availableMicrophones: [AudioInputDevice],
        updateState: UpdateButtonState = .hidden
    ) {
        self.expandedTab = expandedTab
        self.settings = settings
        self.recentCaptures = recentCaptures
        self.permissions = permissions
        self.recordingSnapshot = recordingSnapshot
        self.availableMicrophones = availableMicrophones
        self.updateState = updateState
    }

    fileprivate func recordHeight(_ height: CGFloat, for tab: WorkbenchTab) {
        guard expandedTab == tab, height > 10, measuredSettingsContentHeight[tab] != height else { return }
        measuredSettingsContentHeight[tab] = height
    }

    public var targetPopoverSize: CGSize {
        guard let tab = expandedTab else {
            let baseline: CGFloat = switch menuRowCount {
            case 0: SnapCatTokens.PopoverSize.menuEmptyHeight
            case 1: SnapCatTokens.PopoverSize.menuSingleRowHeight
            default: SnapCatTokens.PopoverSize.menuPopulatedHeight
            }
            let height = measuredMenuContentHeight > 10 ? ceil(measuredMenuContentHeight) : baseline
            return CGSize(width: SnapCatTokens.PopoverSize.menuWidth, height: height)
        }

        let baseline: CGFloat
        switch tab {
        case .general:
            baseline = SnapCatTokens.PopoverSize.generalHeight
        case .recording:
            baseline = SnapCatTokens.PopoverSize.recordingHeight
        case .permissions:
            baseline = permissions.screenRecording == .needsRelaunch && !isScreenRowDetached
                ? SnapCatTokens.PopoverSize.permissionsRelaunchHeight
                : SnapCatTokens.PopoverSize.permissionsHeight
        }

        return CGSize(
            width: SnapCatTokens.PopoverSize.settingsWidth,
            height: measuredSettingsContentHeight[tab] ?? baseline
        )
    }
}

struct PopoverDisplayOptions: Equatable {
    var reduceTransparency: Bool
    var increaseContrast: Bool
    var reduceMotion: Bool

    @MainActor static var current: Self {
        let workspace = NSWorkspace.shared
        return Self(reduceTransparency: workspace.accessibilityDisplayShouldReduceTransparency,
                    increaseContrast: workspace.accessibilityDisplayShouldIncreaseContrast,
                    reduceMotion: workspace.accessibilityDisplayShouldReduceMotion)
    }
}

/// Screen-space canvas and top-leading SwiftUI coordinates share one unrounded anchor.
struct PopoverCanvasLayout: Equatable {
    private typealias Metrics = SnapCatTokens.PopoverSize
    let frame: CGRect
    let maxCardHeight: CGFloat
    private let anchorX: CGFloat
    private let visibleFrame: CGRect
    private let buttonRect: CGRect

    init(
        buttonRect: CGRect,
        visibleFrame: CGRect,
        minCardHeight: CGFloat = Metrics.maxCardHeight
    ) {
        self.buttonRect = buttonRect
        self.anchorX = buttonRect.midX
        self.visibleFrame = visibleFrame

        let top = buttonRect.minY - Metrics.menuBarGap
        let room = max(1, floor(top - visibleFrame.minY - 8))
        let bottom = min(Metrics.shadowPadBottom, max(0, room - 180))
        maxCardHeight = min(max(Metrics.maxCardHeight, ceil(minCardHeight)), room - bottom)
        let width = Metrics.settingsWidth
        frame = CGRect(
            x: Self.left(anchorX, width, visibleFrame) - Metrics.shadowPadH,
            y: top - maxCardHeight - bottom,
            width: width + 2 * Metrics.shadowPadH,
            height: Metrics.shadowPadTop + maxCardHeight + bottom
        )
    }

    func reanchoredIfNeeded(
        buttonRect: CGRect, visibleFrame: CGRect, requiredHeight: CGFloat
    ) -> PopoverCanvasLayout? {
        guard abs(buttonRect.midX - anchorX) > 0.5
                || abs(buttonRect.minY - self.buttonRect.minY) > 0.5
                || visibleFrame != self.visibleFrame else { return nil }
        return PopoverCanvasLayout(
            buttonRect: buttonRect, visibleFrame: visibleFrame,
            minCardHeight: max(maxCardHeight, requiredHeight)
        )
    }

    func expandedIfNeeded(for requiredHeight: CGFloat) -> PopoverCanvasLayout? {
        guard requiredHeight > maxCardHeight else { return nil }
        let expanded = PopoverCanvasLayout(
            buttonRect: buttonRect,
            visibleFrame: visibleFrame,
            minCardHeight: requiredHeight
        )
        guard expanded.maxCardHeight > maxCardHeight else { return nil }
        return expanded
    }

    private static func left(_ anchor: CGFloat, _ width: CGFloat, _ screen: CGRect) -> CGFloat {
        min(max(anchor - width / 2, screen.minX + 10), screen.maxX - width - 10)
    }

    func presentationAnchor(for card: PopoverCard) -> CGPoint {
        let rect = card.rect
        let fraction = (anchorX - frame.minX - rect.minX) / rect.width
        return CGPoint(x: rect.minX + rect.width * min(0.88, max(0.12, fraction)), y: rect.minY)
    }

    func card(for size: CGSize) -> PopoverCard {
        // Derive both offsets from the same interpolated width, including at a screen edge.
        let width = min(max(size.width, Metrics.menuWidth), Metrics.settingsWidth)
        let height = min(max(size.height, 1), maxCardHeight)
        let left = Self.left(anchorX, width, visibleFrame)
        let rect = CGRect(x: left - frame.minX, y: Metrics.shadowPadTop,
                          width: width, height: height)
        return PopoverCard(rect: rect)
    }
}

struct NavPillMetrics: Equatable {
    let offsetX: CGFloat
    let width: CGFloat

    static func forTab(_ tab: WorkbenchTab) -> NavPillMetrics {
        switch tab {
        case .general:
            NavPillMetrics(offsetX: 0, width: 74)
        case .recording:
            NavPillMetrics(offsetX: 76, width: 98)
        case .permissions:
            NavPillMetrics(offsetX: 176, width: 74)
        }
    }
}

struct PopoverCard: Equatable {
    let rect: CGRect
    static var shape: RoundedRectangle {
        RoundedRectangle(cornerRadius: SnapCatTokens.Radius.popover, style: .continuous)
    }

    func screenFrame(in canvas: CGRect) -> CGRect {
        CGRect(x: canvas.minX + rect.minX, y: canvas.maxY - rect.maxY, width: rect.width, height: rect.height)
    }

    func contains(_ point: CGPoint) -> Bool {
        guard rect.contains(point) else { return false }
        // Mouse movement over the controls needs no path construction.
        let margin = SnapCatTokens.Radius.popover * 2
        if point.y > rect.minY + margin,
           point.y < rect.maxY - margin { return true }
        return Self.shape.path(in: rect).contains(point)
    }
}

/// Background only. The SwiftUI document is a sibling above the glass, never an
/// arbitrary subview of NSGlassEffectView. No secondary animation or outer mask.
@available(macOS 26.0, *)
private struct PopoverGlass: NSViewRepresentable {
    final class Background: NSGlassEffectView {
        override func hitTest(_ point: NSPoint) -> NSView? { nil }
    }

    func makeNSView(context: Context) -> Background {
        let glass = Background(frame: .zero)
        glass.style = .regular
        glass.cornerRadius = SnapCatTokens.Radius.popover
        glass.tintColor = nil
        return glass
    }

    func updateNSView(_ nsView: Background, context: Context) {}
}

struct PopoverFrost: NSViewRepresentable {
    let dark: Bool
    let size: CGSize
    let pixel: CGFloat

    final class Background: NSVisualEffectView {
        var maskPixel: CGFloat = 0
        override func hitTest(_ point: NSPoint) -> NSView? { nil }
    }

    func makeNSView(context: Context) -> Background {
        let effect = Background(frame: .zero)
        effect.blendingMode = .behindWindow
        effect.state = .active
        return effect
    }

    func updateNSView(_ effect: Background, context: Context) {
        effect.material = dark ? .hudWindow : .popover
        guard effect.maskImage?.size != size || effect.maskPixel != pixel else { return }
        effect.maskPixel = pixel
        let path = PopoverCard.shape.path(in: CGRect(origin: .zero, size: size)).cgPath
        effect.maskImage = NSImage(size: size, flipped: false) { _ in
            guard let cg = NSGraphicsContext.current?.cgContext else { return false }
            cg.setFillColor(gray: 1, alpha: 1)
            cg.addPath(path)
            cg.fillPath()
            return true
        }
    }
}

struct PopoverBackdrop: View {
    let size: CGSize
    @Environment(\.popoverAppearance) private var palette

    var body: some View {
        let shape = PopoverCard.shape
        if palette.solid {
            shape.fill(palette.base)
                .overlay { shape.strokeBorder(palette.divider, lineWidth: 1) }
        } else if #available(macOS 26.0, *) {
            PopoverGlass()
        } else {
            PopoverFrost(dark: palette.dark, size: size, pixel: palette.pixel)
                .overlay { shape.fill(palette.color(palette.dark ? 0x222A38 : 0xF9FCFF, 0.20)) }
                .overlay { shape.fill(reflection) }
                .overlay {
                    shape.inset(by: -palette.pixel).strokeBorder(
                        palette.dark ? .black.opacity(0.60) : palette.color(0x122134, 0.34),
                        lineWidth: palette.pixel
                    )
                    shape.strokeBorder(palette.rim(shell: true), lineWidth: palette.pixel)
                }
        }
    }

    private var reflection: LinearGradient {
        if palette.dark {
            return LinearGradient(stops: [
                .init(color: palette.color(0xF3F8FF, 0.11), location: 0),
                .init(color: .clear, location: 0.48),
                .init(color: palette.color(0xD1DDFF, 0.024), location: 0.98)
            ], startPoint: UnitPoint(x: 0.32, y: 0), endPoint: UnitPoint(x: 0.68, y: 1))
        }
        return LinearGradient(stops: [
            .init(color: .white.opacity(0.16), location: 0), .init(color: .clear, location: 0.30),
            .init(color: palette.color(0xF8FBFF, 0.52), location: 0.71),
            .init(color: palette.color(0xFBFDFF, 0.63), location: 1)
        ], startPoint: .top, endPoint: .bottom)
    }
}

/// Clip the composited shadows, not the source silhouette. The glass samples
/// the desktop through an empty center, even while the card changes size.
struct PopoverShadow: View {
    let rect: CGRect
    @Environment(\.popoverAppearance) private var palette

    var body: some View {
        let contact = palette.dark ? Color.black.opacity(0.27) : palette.color(0x101727, 0.19)
        let ambient = palette.dark ? Color.black.opacity(0.33) : palette.color(0x111729, 0.27)
        Canvas { context, size in
            let path = PopoverCard.shape.path(in: rect)
            var exterior = Path(CGRect(origin: .zero, size: size))
            exterior.addPath(path)
            context.clip(to: exterior, style: FillStyle(eoFill: true))
            context.drawLayer { layer in
                layer.addFilter(.shadow(color: contact, radius: 2.5, y: 2, options: .shadowOnly))
                layer.fill(path, with: .color(.black))
            }
            context.drawLayer { layer in
                layer.addFilter(.shadow(color: ambient, radius: 12, y: 10, options: .shadowOnly))
                layer.fill(path, with: .color(.black))
            }
        }
        .mask {
            VStack(spacing: 0) {
                LinearGradient(colors: [.clear, .black], startPoint: .top, endPoint: .bottom)
                    .frame(height: rect.minY)
                Color.black
            }
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

/// Only the shell interpolates. Neither fixed-width document accepts the spring's layout proposal.
private struct PopoverCardShell: ViewModifier, Animatable {
    nonisolated var size: CGSize
    let canvas: PopoverCanvasLayout
    let onCardChanged: (PopoverCard) -> Void
    let immediateSize: CGSize?

    nonisolated var animatableData: AnimatablePair<CGFloat, CGFloat> {
        get { AnimatablePair(size.width, size.height) }
        set { size = CGSize(width: newValue.first, height: newValue.second) }
    }

    func body(content: Content) -> some View {
        let card = canvas.card(for: immediateSize ?? size)
        let rect = card.rect
        // The shell already receives interpolated sizes. Scope the reset to its
        // decorations and layout, preserving the document's incoming transaction.
        return content
            .transaction({ $0.animation = nil }) { document in
                document
                    .frame(width: rect.width, height: rect.height, alignment: .top)
                    .clipShape(PopoverCard.shape)
                    .background {
                        PopoverBackdrop(size: rect.size)
                            .allowsHitTesting(false)
                            .accessibilityHidden(true)
                    }
                    .offset(x: rect.minX, y: rect.minY)
                    .frame(width: canvas.frame.width, height: canvas.frame.height, alignment: .topLeading)
                    .background { PopoverShadow(rect: rect) }
            }
            .onChange(of: card, initial: true) { _, presented in
                onCardChanged(presented)
            }
    }
}

private extension View {
    /// Keep intrinsic measurement inside the viewport, independent of the shell's spring.
    @ViewBuilder
    func scrollOnOverflow(viewportHeight: CGFloat?) -> some View {
        if let viewportHeight {
            ScrollView(.vertical, showsIndicators: true) { self }
                .frame(height: viewportHeight)
        } else {
            self
        }
    }
}

/// Root SwiftUI view hosting the seamless single-popover morph between:
/// - Menu Bar Command Center (368pt wide)
/// - Inline Settings Workbench (520pt wide)
public struct MenuBarPopoverView: View {
    @Bindable public var state: MenuBarPopoverState
    public let actions: any SnapCatAppActions
    let canvas: PopoverCanvasLayout
    let onCardChanged: (PopoverCard) -> Void
    let onRequestExpandCanvas: (CGFloat) -> Void
    public let onRequestCollapse: () -> Void
    public let onRequestSwitchTab: (WorkbenchTab) -> Void
    public let onRequestOpenSettings: (WorkbenchTab) -> Void

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.displayScale) private var scale
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.accessibilityReduceMotion) private var systemReduceMotion
    @FocusState private var directoryFocused: Bool
    @State private var directoryHovered = false

    private var reduceMotion: Bool { systemReduceMotion || state.displayOptions.reduceMotion }
    private var palette: PopoverAppearance {
        let options = state.displayOptions
        return PopoverAppearance(
            dark: colorScheme == .dark,
            solid: reduceTransparency || contrast == .increased || options.reduceTransparency || options.increaseContrast,
            reduceMotion: reduceMotion, pixel: 1 / scale
        )
    }

    init(
        state: MenuBarPopoverState,
        actions: any SnapCatAppActions,
        canvas: PopoverCanvasLayout,
        onCardChanged: @escaping (PopoverCard) -> Void,
        onRequestExpandCanvas: @escaping (CGFloat) -> Void = { _ in },
        onRequestCollapse: @escaping () -> Void,
        onRequestSwitchTab: @escaping (WorkbenchTab) -> Void,
        onRequestOpenSettings: @escaping (WorkbenchTab) -> Void
    ) {
        self.state = state
        self.actions = actions
        self.canvas = canvas
        self.onCardChanged = onCardChanged
        self.onRequestExpandCanvas = onRequestExpandCanvas
        self.onRequestCollapse = onRequestCollapse
        self.onRequestSwitchTab = onRequestSwitchTab
        self.onRequestOpenSettings = onRequestOpenSettings
    }

    public var body: some View {
        let size = state.targetPopoverSize
        let activeCanvas = state.canvasLayout ?? canvas
        let viewportHeight = size.height > activeCanvas.maxCardHeight ? activeCanvas.maxCardHeight : nil
        ZStack(alignment: .top) {
            if let activeTab = state.expandedTab {
                SettingsWorkbenchView(
                    activeTab: activeTab,
                    viewportHeight: viewportHeight,
                    state: state,
                    actions: actions,
                    onRequestCollapse: onRequestCollapse,
                    onRequestSwitchTab: onRequestSwitchTab
                )
                .transition(pageTransition)
            } else {
                menuCommandCenter
                    .scrollOnOverflow(viewportHeight: viewportHeight)
                    .transition(pageTransition)
            }
        }
        .animation(
            reduceMotion ? .linear(duration: SnapCatTokens.Motion.reducedFadeDuration) : .easeOut(duration: 0.12),
            value: state.expandedTab == nil
        )
        .modifier(PopoverCardShell(size: size, canvas: activeCanvas, onCardChanged: onCardChanged,
                                    immediateSize: reduceMotion ? size : nil))
        .animation(reduceMotion ? nil : SnapCatTokens.Motion.popoverMorph, value: size)
        .onChange(of: size.height, initial: true) { _, requiredHeight in
            if requiredHeight > activeCanvas.maxCardHeight {
                onRequestExpandCanvas(requiredHeight)
            }
        }
        .environment(\.popoverAppearance, palette)
        .onReceive(NSWorkspace.shared.notificationCenter.publisher(
            for: NSWorkspace.accessibilityDisplayOptionsDidChangeNotification
        )) { _ in
            state.displayOptions = .current
        }
    }

    private var pageTransition: AnyTransition {
        if reduceMotion { return .opacity }
        return .asymmetric(
            insertion: .opacity.animation(.easeOut(duration: 0.12).delay(0.055)),
            removal: .opacity.animation(.easeIn(duration: 0.065))
        )
    }

    // MARK: - Menu Bar Command Center (368pt wide)

    private var menuCommandCenter: some View {
        let rows = state.menuRowCount
        return VStack(spacing: 0) {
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
        // Measure intrinsic content, independent of the panel's in-flight spring height.
        .fixedSize(horizontal: false, vertical: true)
        .onGeometryChange(for: CGFloat.self) { proxy in
            proxy.size.height
        } action: { height in
            guard state.expandedTab == nil, state.menuRowCount == rows,
                  height > 10, abs(state.measuredMenuContentHeight - height) > 0.5 else { return }
            state.measuredMenuContentHeight = height
        }
    }

    private var screenshotHeroTile: some View {
        Button {
            actions.startScreenshotFlow()
        } label: {
            HStack(spacing: 12) {
                Image(systemName: "camera.viewfinder")
                    .font(.system(size: 28, weight: .regular))
                    .foregroundStyle(palette.camera)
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
            .contentShape(RoundedRectangle(cornerRadius: SnapCatTokens.Radius.heroTile, style: .continuous))
        }
        .buttonStyle(TilePressStyle(active: false))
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
                            .foregroundStyle(palette.record)

                        Text(state.recordingSnapshot.formattedElapsedTime)
                            .font(.system(size: 12, weight: .medium))
                            .monospacedDigit()
                            .foregroundStyle(palette.secondary)
                    }
                } else {
                    Image(systemName: "record.circle")
                        .font(.system(size: 28, weight: .regular))
                        .foregroundStyle(palette.record)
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
            .contentShape(RoundedRectangle(cornerRadius: SnapCatTokens.Radius.heroTile, style: .continuous))
        }
        .buttonStyle(TilePressStyle(active: isRecordingActive))
        .accessibilityLabel(
            isRecordingActive
                ? "停止录制，当前时长 \(state.recordingSnapshot.formattedElapsedTime)"
                : "开始录屏，快捷键 \(state.settings.recordingHotkey.displayString)"
        )
    }

    private var emptyGalleryView: some View {
        VStack(spacing: 8) {
            Image(systemName: "photo")
                .font(.system(size: 28, weight: .regular))
                .foregroundStyle(palette.secondary.opacity(0.82))
                .accessibilityHidden(true)

            Text("暂无最近捕获")
                .font(.system(size: 14, weight: .semibold))
                .foregroundStyle(SnapCatTokens.primaryInk)

            Text("保存的截图和录屏会显示在这里。")
                .font(.system(size: 12))
                .foregroundStyle(palette.secondary)
        }
        .frame(maxWidth: .infinity)
        .frame(height: 118)
    }

    private var recentGalleryGrid: some View {
        let items = state.recentCaptures.prefix(4)
        return VStack(alignment: .leading, spacing: 16) {
            ForEach(0..<state.menuRowCount, id: \.self) { row in
                HStack(spacing: 12) {
                    ForEach(items.dropFirst(row * 2).prefix(2)) { item in
                        RecentCaptureTile(
                            item: item,
                            onCopy: { actions.copyRecentCapture(item) },
                            onReveal: { actions.revealInFinder(item.fileURL) }
                        )
                    }
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var footerSection: some View {
        let dirURL = state.settings.defaultOutputDirectoryURL
        let breadcrumb = OutputPathManager.localizedBreadcrumb(for: dirURL)

        return VStack(spacing: 0) {
            Rectangle().fill(palette.divider).frame(height: palette.pixel)
                .frame(height: 1, alignment: .top)

            // 38pt clickable output path row
            Button {
                actions.openOutputDirectory()
            } label: {
                HStack(spacing: 8) {
                    Image(systemName: "folder")
                        .font(.system(size: 15, weight: .regular))
                        .foregroundStyle(palette.camera)
                        .accessibilityHidden(true)

                    Text(breadcrumb)
                        .font(.system(size: 12.5, weight: .medium))
                        .foregroundStyle(SnapCatTokens.primaryInk)
                        .lineLimit(1)
                        .truncationMode(.middle)

                    Spacer(minLength: 8)

                    Image(systemName: "chevron.right")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(palette.secondary)
                        .accessibilityHidden(true)
                }
                .padding(.horizontal, 16)
                .frame(height: 38)
                .background(directoryHovered || directoryFocused ? palette.hover : Color.clear)
                .contentShape(Rectangle())
            }
            .buttonStyle(SubtleRowButtonStyle())
            .focused($directoryFocused)
            .focusEffectDisabled()
            .onHover { directoryHovered = $0 }
            .onDisappear { directoryHovered = false }
            .overlay {
                if directoryFocused {
                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                        .strokeBorder(Color(nsColor: .keyboardFocusIndicatorColor), lineWidth: palette.solid ? 3 : 2)
                        .padding(3)
                        .allowsHitTesting(false)
                }
            }
            .help(dirURL.path)
            .accessibilityLabel("打开输出目录 \(dirURL.path)")

            Rectangle().fill(palette.divider).frame(height: palette.pixel)
                .frame(height: 1, alignment: .top)

            // Keep both outer actions anchored as the update button appears.
            HStack(spacing: 0) {
                Button {
                    onRequestOpenSettings(.general)
                } label: {
                    HStack(spacing: 6) {
                        Image(systemName: "gearshape")
                            .font(.system(size: 15, weight: .regular))
                            .foregroundStyle(palette.secondary)
                        Text("偏好设置")
                            .font(.system(size: 13, weight: .medium))
                            .foregroundStyle(SnapCatTokens.primaryInk)
                        Text("⌘,")
                            .font(.system(size: 12))
                            .foregroundStyle(palette.secondary)
                            .padding(.leading, 2)
                    }
                    .padding(.vertical, 6)
                    .padding(.horizontal, 4)
                    .contentShape(Rectangle())
                }
                .buttonStyle(SubtleRowButtonStyle())
                .layoutPriority(1)

                Spacer(minLength: 4)

                if state.updateState.isVisible {
                    FooterUpdateButton(state: state.updateState, restart: actions.triggerRestartToUpdate)
                    Spacer(minLength: 4)
                }

                Button {
                    actions.requestQuit()
                } label: {
                    HStack(spacing: 6) {
                        Image(systemName: "power")
                            .font(.system(size: 14, weight: .regular))
                            .foregroundStyle(palette.secondary)
                        Text("退出")
                            .font(.system(size: 13, weight: .medium))
                            .foregroundStyle(SnapCatTokens.primaryInk)
                        Text("⌘Q")
                            .font(.system(size: 12))
                            .foregroundStyle(palette.secondary)
                            .padding(.leading, 2)
                    }
                    .padding(.vertical, 6)
                    .padding(.horizontal, 4)
                    .contentShape(Rectangle())
                }
                .buttonStyle(SubtleRowButtonStyle())
                .layoutPriority(1)
            }
            .padding(.horizontal, 14)
            .frame(height: 44)
            .background(palette.footer)
        }
    }

    // MARK: - Inline Settings Workbench Shell (520pt wide)
}

/// Single-view settings workbench shell that eliminates dual/triple text ghosting on tab switches
/// and drives a single persistent critically-damped nav pill without conditional mounting or overshoot.
private struct SettingsWorkbenchView: View {
    let activeTab: WorkbenchTab
    let viewportHeight: CGFloat?
    @Bindable var state: MenuBarPopoverState
    let actions: any SnapCatAppActions
    let onRequestCollapse: () -> Void
    let onRequestSwitchTab: (WorkbenchTab) -> Void

    @Environment(\.popoverAppearance) private var palette
    private var reduceMotion: Bool { palette.reduceMotion }

    @State private var displayedTab: WorkbenchTab
    @State private var contentOpacity: Double = 1.0
    @State private var contentOffsetX: CGFloat = 0
    @State private var isTransitioningOut = false
    @State private var transitionGeneration: UInt64 = 0
    @State private var fadeOutStartedAt: TimeInterval?
    @State private var transitionTask: Task<Void, Never>?

    init(
        activeTab: WorkbenchTab,
        viewportHeight: CGFloat?,
        state: MenuBarPopoverState,
        actions: any SnapCatAppActions,
        onRequestCollapse: @escaping () -> Void,
        onRequestSwitchTab: @escaping (WorkbenchTab) -> Void
    ) {
        self.activeTab = activeTab
        self.viewportHeight = viewportHeight
        self.state = state
        self.actions = actions
        self.onRequestCollapse = onRequestCollapse
        self.onRequestSwitchTab = onRequestSwitchTab
        _displayedTab = State(initialValue: activeTab)
    }

    var body: some View {
        VStack(spacing: 0) {
            // Fixed 48pt header bar
            settingsHeader
                .overlay(alignment: .bottom) {
                    Rectangle().fill(palette.divider).frame(height: palette.pixel)
                }

            // Single-view non-overlapping tab content: fast 50ms fade-out -> atomic swap -> 110ms fade-in
            ZStack(alignment: .topLeading) {
                InlinePreferencesView(
                    tab: displayedTab,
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
                .fixedSize(horizontal: false, vertical: true)
                .onGeometryChange(for: CGFloat.self) { proxy in
                    // 48pt header (including divider) and two 20pt insets.
                    ceil(proxy.size.height + 88)
                } action: { height in
                    guard displayedTab == activeTab, !isTransitioningOut else { return }
                    state.recordHeight(height, for: displayedTab)
                }
                .opacity(contentOpacity)
                .offset(x: reduceMotion ? 0 : contentOffsetX)
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 20)
            .frame(maxWidth: .infinity, alignment: .topLeading)
            .clipped()
            .scrollOnOverflow(viewportHeight: viewportHeight.flatMap { $0 >= 49 ? $0 - 48 : nil })
        }
        .frame(width: SnapCatTokens.PopoverSize.settingsWidth, alignment: .top)
        .fixedSize(horizontal: false, vertical: true)
        .scrollOnOverflow(viewportHeight: viewportHeight.flatMap { $0 < 49 ? $0 : nil })
        .onChange(of: reduceMotion) { _, reduced in
            if reduced { snapImmediately(to: activeTab) }
        }
        .onChange(of: activeTab) { _, newTab in
            transitionToTab(newTab)
        }
        .onAppear { snapImmediately(to: activeTab) }
        .onDisappear { snapImmediately(to: activeTab) }
    }

    private func snapImmediately(to tab: WorkbenchTab) {
        transitionTask?.cancel()
        transitionTask = nil
        transitionGeneration &+= 1

        var instant = Transaction()
        instant.disablesAnimations = true
        withTransaction(instant) {
            isTransitioningOut = false
            fadeOutStartedAt = nil
            displayedTab = tab
            contentOffsetX = 0
            contentOpacity = 1.0
        }
    }

    private func transitionToTab(_ newTab: WorkbenchTab) {
        transitionTask?.cancel()
        transitionTask = nil
        transitionGeneration &+= 1
        let generation = transitionGeneration

        // Re-selecting the currently displayed tab while fading out smoothly restores it.
        if displayedTab == newTab {
            isTransitioningOut = false
            fadeOutStartedAt = nil
            withAnimation(.easeOut(duration: 0.08)) {
                contentOpacity = 1.0
                contentOffsetX = 0
            }
            return
        }

        let movingForward = newTab.rawValue >= displayedTab.rawValue
        let enterOffset: CGFloat = reduceMotion ? 0 : movingForward ? 6 : -6
        let fadeOutDuration = reduceMotion ? 0.03 : SnapCatTokens.Motion.tabFadeOutDuration
        let fadeInDuration = reduceMotion ? 0.04 : SnapCatTokens.Motion.tabFadeInDuration

        let remainingFadeOut: TimeInterval
        if isTransitioningOut, let startedAt = fadeOutStartedAt {
            remainingFadeOut = max(0, fadeOutDuration - (CACurrentMediaTime() - startedAt))
        } else {
            isTransitioningOut = true
            fadeOutStartedAt = CACurrentMediaTime()
            remainingFadeOut = fadeOutDuration
            withAnimation(.easeIn(duration: fadeOutDuration)) {
                contentOpacity = 0.0
            }
        }

        transitionTask = Task { @MainActor in
            if remainingFadeOut > 0.002 {
                let sleepNs = UInt64((remainingFadeOut * 1_000_000_000).rounded())
                try? await Task.sleep(nanoseconds: sleepNs)
            }
            guard !Task.isCancelled, transitionGeneration == generation else { return }

            var instant = Transaction()
            instant.disablesAnimations = true
            withTransaction(instant) {
                displayedTab = newTab
                contentOffsetX = enterOffset
                contentOpacity = 0.0
                isTransitioningOut = false
                fadeOutStartedAt = nil
            }

            // Let SwiftUI commit the invisible new tab frame at its start offset before fading in.
            try? await Task.sleep(nanoseconds: 10_000_000)
            guard !Task.isCancelled, transitionGeneration == generation else { return }

            withAnimation(.easeOut(duration: fadeInDuration)) {
                contentOpacity = 1.0
                contentOffsetX = 0
            }
            transitionTask = nil
        }
    }

    private var settingsHeader: some View {
        let pill = NavPillMetrics.forTab(activeTab)

        return ZStack {
            // Left icon-only back button (28×28)
            HStack {
                BackHeaderButton(action: onRequestCollapse)
                Spacer()
            }
            .padding(.horizontal, 12)

            // Centered 3-segment capsule nav (74 / 98 / 74, height 27, gap 2, track inset 3)
            HStack(spacing: 2) {
                ForEach(WorkbenchTab.allCases, id: \.self) { tab in
                    let isSelected = (activeTab == tab)
                    let width = NavPillMetrics.forTab(tab).width
                    let showsAmberDot = (tab == .permissions && !state.permissions.isScreenCaptureReady)

                    Button {
                        guard activeTab != tab else { return }
                        onRequestSwitchTab(tab)
                    } label: {
                        HStack(spacing: 5) {
                            Text(tab.title)
                                .font(.system(size: 13, weight: isSelected ? .semibold : .medium))
                                .foregroundStyle(isSelected ? SnapCatTokens.primaryInk : palette.secondary)

                            if showsAmberDot {
                                Circle()
                                    .fill(SnapCatTokens.warningAmber)
                                    .frame(width: 6, height: 6)
                                    .accessibilityHidden(true)
                            }
                        }
                        .frame(width: width, height: 27)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(showsAmberDot ? "\(tab.title)，缺少必需权限" : tab.title)
                    .accessibilityAddTraits(isSelected ? .isSelected : [])
                }
            }
            .background(alignment: .leading) {
                PopoverControlSurface(radius: SnapCatTokens.Radius.navThumb)
                    .frame(width: pill.width, height: 27)
                    #if SWIFT_PACKAGE && DEBUG
                    .modifier(MotionSample(name: "nav", x: pill.offsetX))
                    #endif
                    .offset(x: pill.offsetX)
                    .animation(reduceMotion ? nil : SnapCatTokens.Motion.navPillSlide, value: activeTab)
            }
            .padding(3)
            .background(
                RoundedRectangle(cornerRadius: SnapCatTokens.Radius.navTrack, style: .continuous)
                    .fill(SnapCatTokens.navTrack)
            )
        }
        .frame(height: 48)
        .background(palette.header)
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

private struct MiniKeycapRow: View {
    @Environment(\.popoverAppearance) private var palette
    let symbols: [String]

    var body: some View {
        HStack(spacing: 3) {
            ForEach(Array(symbols.enumerated()), id: \.offset) { _, sym in
                Text(sym)
                    .font(.system(size: 9.5, weight: .semibold))
                    .foregroundStyle(palette.keyInk)
                    .frame(minWidth: sym.count > 2 ? 28 : 19, minHeight: 17, maxHeight: 17)
                    .padding(.horizontal, sym.count > 2 ? 4 : 0)
                    .background(PopoverControlSurface(radius: 4, key: true))
            }
        }
    }
}

struct RecentCaptureTile: View {
    @Environment(\.popoverAppearance) private var palette
    let item: RecentCaptureItem
    let onCopy: () -> Void
    let onReveal: () -> Void

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var systemReduceMotion
    private var reduceMotion: Bool { systemReduceMotion || palette.reduceMotion }
    @State private var thumbnail: NSImage?
    @State private var isHovered: Bool
    @FocusState private var isActionFocused: Bool

    init(
        item: RecentCaptureItem,
        onCopy: @escaping () -> Void,
        onReveal: @escaping () -> Void,
        initialHovered: Bool = false
    ) {
        self.item = item
        self.onCopy = onCopy
        self.onReveal = onReveal
        _isHovered = State(initialValue: initialHovered)
    }

    var body: some View {
        let tileShape = RoundedRectangle(cornerRadius: SnapCatTokens.Radius.thumbnail, style: .continuous)

        VStack(alignment: .leading, spacing: 6) {
            ZStack {
                tileShape
                    .fill(SnapCatTokens.surfaceWell)
                    .allowsHitTesting(false)

                if let thumbnail {
                    // Draw aspect-fill inside a strictly 162×101 Canvas so wide/tall images never
                    // create an oversized SwiftUI child frame that steals neighbor hover/clicks.
                    Canvas { context, size in
                        let resolved = context.resolve(Image(nsImage: thumbnail))
                        let sourceSize = resolved.size
                        guard sourceSize.width > 0, sourceSize.height > 0 else { return }
                        let scale = max(size.width / sourceSize.width, size.height / sourceSize.height)
                        let drawSize = CGSize(
                            width: sourceSize.width * scale,
                            height: sourceSize.height * scale
                        )
                        let drawRect = CGRect(
                            x: (size.width - drawSize.width) * 0.5,
                            y: (size.height - drawSize.height) * 0.5,
                            width: drawSize.width,
                            height: drawSize.height
                        )
                        context.draw(resolved, in: drawRect)
                    }
                    .frame(width: 162, height: 101)
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
                } else {
                    Image(systemName: item.kind == .recording ? "video" : "photo")
                        .font(.system(size: 20, weight: .regular))
                        .foregroundStyle(palette.secondary.opacity(0.65))
                        .allowsHitTesting(false)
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
                    .allowsHitTesting(false)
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
            .clipShape(tileShape)
            .overlay(
                tileShape
                    .strokeBorder(SnapCatTokens.hairline, lineWidth: 1)
                    .allowsHitTesting(false)
            )
            .contentShape(tileShape)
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
                    .foregroundStyle(palette.secondary)
                    .fixedSize(horizontal: true, vertical: false)
            }
            .frame(width: 162)
        }
        .task(id: item) {
            thumbnail = nil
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
    let active: Bool
    @Environment(\.popoverAppearance) private var palette
    @State private var hovered = false

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .background(PopoverGroupSurface(radius: SnapCatTokens.Radius.heroTile, active: active,
                                            highlighted: hovered && !configuration.isPressed))
            .onHover { hovered = $0 }
            .scaleEffect(configuration.isPressed && !palette.reduceMotion ? 0.985 : 1)
            .opacity(configuration.isPressed ? 0.86 : 1)
            .animation(.easeOut(duration: 0.08), value: configuration.isPressed)
    }
}

struct FooterUpdateButton: View {
    let state: UpdateButtonState
    let restart: () -> Void
    @Environment(\.popoverAppearance) private var palette

    var body: some View {
        Button(action: restart) {
            HStack(spacing: 4) {
                if state.isInteractive {
                    Image(systemName: "arrow.down.circle")
                        .font(.system(size: 13))
                } else if palette.reduceMotion {
                    Image(systemName: "clock")
                        .font(.system(size: 12))
                } else {
                    ProgressView()
                        .controlSize(.mini)
                        .frame(width: 12, height: 12)
                }
                Text(state.buttonTitle)
                    .font(.system(size: 12, weight: .medium))
                    .monospacedDigit()
                    .lineLimit(1)
            }
            .padding(.horizontal, 5)
            .frame(minWidth: 88)
            .frame(height: 25)
            .contentShape(Rectangle())
        }
        .buttonStyle(FooterUpdateStyle())
        .disabled(!state.isInteractive)
        .help(state.helpText)
        .accessibilityLabel(state.accessibilityLabel)
    }
}

private struct FooterUpdateStyle: ButtonStyle {
    @Environment(\.popoverAppearance) private var palette
    @Environment(\.isEnabled) private var isEnabled
    @State private var hovered = false

    func makeBody(configuration: Configuration) -> some View {
        let shape = RoundedRectangle(cornerRadius: 6, style: .continuous)
        let ink = palette.color(palette.dark ? 0x60A5FA : 0x1458C2)
        let border = palette.solid ? ink : palette.color(palette.dark ? 0x2B4667 : 0xC7E0FF)
        let highlighted = isEnabled && hovered
        let fill = palette.dark
            ? palette.color(highlighted ? 0x253A51 : 0x1F3044)
            : palette.color(highlighted ? 0xE2EFFF : 0xEDF5FF)
        return configuration.label
            .foregroundStyle(ink)
            .tint(ink)
            .background(shape.fill(fill))
            .overlay { shape.strokeBorder(configuration.isPressed ? ink : border, lineWidth: palette.pixel) }
            .onHover { hovered = $0 }
            .scaleEffect(configuration.isPressed && !palette.reduceMotion ? 0.98 : 1)
            .animation(palette.reduceMotion ? nil : .easeOut(duration: 0.08), value: configuration.isPressed)
    }
}

private struct SubtleRowButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .opacity(configuration.isPressed ? 0.65 : 1.0)
    }
}

/// Bounded, downsampled async thumbnail cache for recent PNG screenshots and MP4 video first frames.
actor ThumbnailLoader {
    static let shared = ThumbnailLoader()

    // A new capture can reuse a path before eviction of the previous item runs.
    private final class Entry {
        let id: UUID
        let image: NSImage

        init(id: UUID, image: NSImage) {
            self.id = id
            self.image = image
        }
    }

    private let cache: NSCache<NSURL, Entry> = {
        let c = NSCache<NSURL, Entry>()
        c.countLimit = 24
        return c
    }()
    private static let maxThumbnailPixelSize: CGFloat = 360

    func evict(_ items: [RecentCaptureItem]) {
        for item in items {
            let key = item.fileURL as NSURL
            if cache.object(forKey: key)?.id == item.id {
                cache.removeObject(forKey: key)
            }
        }
    }

    private func validateFile(_ url: URL) -> Bool {
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: url.path, isDirectory: &isDirectory),
              !isDirectory.boolValue else {
            cache.removeObject(forKey: url as NSURL)
            return false
        }
        return true
    }

    func loadThumbnail(for item: RecentCaptureItem) async -> NSImage? {
        let url = item.fileURL
        let key = url as NSURL
        guard validateFile(url) else { return nil }
        if let cached = cache.object(forKey: key), cached.id == item.id {
            return cached.image
        }

        let image: NSImage?
        switch item.kind {
        case .screenshot:
            image = Self.downsampleImage(at: url, maxPixelSize: Self.maxThumbnailPixelSize)
        case .recording:
            image = await extractVideoFirstFrame(from: url)
        }

        guard validateFile(url), !Task.isCancelled, let image else { return nil }
        cache.setObject(Entry(id: item.id, image: image), forKey: key)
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
