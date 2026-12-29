import AppKit
import Carbon
import SnapCatCore
import SwiftUI

/// Owns the macOS `NSStatusItem` and the single morphing borderless popover panel
/// (`368×adaptive ⇄ 520×tabAdaptive`) with a dynamic top arrow anchored to the status item.
@MainActor
public final class StatusBarController: NSObject {
    private final class PopoverPanel: NSPanel {
        override var canBecomeKey: Bool { true }
        override var canBecomeMain: Bool { false }
    }

    public var isPopoverVisible: Bool {
        panel?.isVisible == true
    }

    public var isPermissionsTabVisible: Bool {
        isPopoverVisible && state.expandedTab == .permissions
    }

    public var popoverScreenFrame: CGRect? {
        panel?.isVisible == true ? panel?.frame : nil
    }

    private let actions: any SnapCatAppActions
    private let statusItem: NSStatusItem
    private let state: MenuBarPopoverState
    private var panel: PopoverPanel?
    private var arrowView: ArrowPopoverBackgroundView?
    private var hostingView: NSHostingView<MenuBarPopoverView>?

    private var globalClickMonitor: Any?
    private var localKeyMonitor: Any?
    private var resignKeyObserver: NSObjectProtocol?
    private var morphTimer: Timer?
    private var currentVelocity = CGSize.zero
    private var animatedSize = CGSize(width: SnapCatTokens.PopoverSize.menuWidth, height: SnapCatTokens.PopoverSize.menuEmptyHeight)
    private var targetSize = CGSize(width: SnapCatTokens.PopoverSize.menuWidth, height: SnapCatTokens.PopoverSize.menuEmptyHeight)
    private var morphStartTime: CFTimeInterval = 0
    private var presentationGeneration: UInt64 = 0
    private let arrowHeight: CGFloat = 8
    private let maxMorphDuration: CFTimeInterval = 0.65

    public init(actions: any SnapCatAppActions) {
        self.actions = actions
        self.statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        self.state = MenuBarPopoverState(
            expandedTab: nil,
            settings: actions.settings,
            recentCaptures: actions.recentCaptures,
            permissions: actions.permissions,
            recordingSnapshot: actions.recordingSnapshot,
            availableMicrophones: actions.availableMicrophones
        )
        super.init()

        configureStatusButton()
        updateRecordingSnapshot(actions.recordingSnapshot)
    }

    // MARK: - Public API

    public func showPopover(expandedTo tab: WorkbenchTab? = nil) {
        presentationGeneration &+= 1
        refreshContent()

        let previous = state.expandedTab
        if let tab {
            if previous == .permissions && tab != .permissions && !state.isScreenRowDetached {
                actions.cancelPendingPermissionFlow()
            }
            cancelHotkeyRecording()
            state.previousTab = previous ?? tab
            state.expandedTab = tab
        } else {
            if previous == .permissions && !state.isScreenRowDetached {
                actions.cancelPendingPermissionFlow()
            }
            cancelHotkeyRecording()
            state.expandedTab = nil
        }

        let popoverPanel = ensurePanel()
        let desired = state.targetPopoverSize
        targetSize = desired

        let wasVisible = popoverPanel.isVisible
        if wasVisible {
            popoverPanel.alphaValue = 1
            animateMorph(to: desired)
            popoverPanel.makeKeyAndOrderFront(nil)
            installMonitors()
            return
        }

        // First open: snap cleanly to desired size under the status item arrow, fade in 120ms
        currentVelocity = .zero
        animatedSize = desired
        let frame = computeAnchoredFrame(contentSize: desired)
        popoverPanel.setFrame(frame.panelRect, display: true)
        arrowView?.arrowCenterX = frame.arrowCenterX

        popoverPanel.alphaValue = 0
        popoverPanel.makeKeyAndOrderFront(nil)
        NSApplication.shared.activate(ignoringOtherApps: true)

        let duration = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
            ? SnapCatTokens.Motion.reducedFadeDuration
            : 0.12

        NSAnimationContext.runAnimationGroup { context in
            context.duration = duration
            context.timingFunction = CAMediaTimingFunction(name: .easeOut)
            popoverPanel.animator().alphaValue = 1
        }

        installMonitors()
    }

    public func closePopover() {
        presentationGeneration &+= 1
        let closingGeneration = presentationGeneration
        cancelHotkeyRecording()
        stopMorphTimer()
        removeMonitors()

        guard let popoverPanel = panel, popoverPanel.isVisible else { return }

        let duration = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
            ? SnapCatTokens.Motion.reducedFadeDuration
            : 0.09

        NSAnimationContext.runAnimationGroup({ context in
            context.duration = duration
            context.timingFunction = CAMediaTimingFunction(name: .easeIn)
            popoverPanel.animator().alphaValue = 0
        }, completionHandler: { [weak self] in
            Task { @MainActor in
                guard let self, self.presentationGeneration == closingGeneration else {
                    return
                }
                popoverPanel.orderOut(nil)
                popoverPanel.alphaValue = 1
            }
        })
    }

    private func cancelHotkeyRecording() {
        if state.activeHotkeyRecorder != nil {
            state.activeHotkeyRecorder = nil
        }
        if !state.hotkeyError.isEmpty {
            state.hotkeyError.removeAll()
        }
    }

    public func togglePopover() {
        if isPopoverVisible {
            closePopover()
        } else {
            showPopover(expandedTo: nil)
        }
    }

    public func setScreenRowDetached(_ detached: Bool) {
        state.isScreenRowDetached = detached
    }

    public func refreshContent() {
        state.settings = actions.settings
        state.recentCaptures = actions.recentCaptures
        state.permissions = actions.permissions
        state.recordingSnapshot = actions.recordingSnapshot
        state.availableMicrophones = actions.availableMicrophones

        updateStatusButtonAppearance(for: actions.recordingSnapshot)

        if isPopoverVisible {
            let desired = state.targetPopoverSize
            if abs(desired.width - targetSize.width) > 0.5 || abs(desired.height - targetSize.height) > 0.5 {
                animateMorph(to: desired)
            }
        }
    }

    public func updateRecordingSnapshot(_ snapshot: RecordingSessionSnapshot) {
        state.recordingSnapshot = snapshot
        updateStatusButtonAppearance(for: snapshot)
    }

    // MARK: - Status Item Configuration

    private func configureStatusButton() {
        guard let button = statusItem.button else { return }
        button.target = self
        button.action = #selector(handleStatusButtonClick(_:))
        button.sendAction(on: [.leftMouseUp, .rightMouseUp])
        button.imagePosition = .imageOnly
        button.image = SnapCatStatusBarIcon.makeTemplateImage()
        button.title = ""
        button.toolTip = "SnapCat"
        button.setAccessibilityLabel("SnapCat 菜单栏")
    }

    @objc private func handleStatusButtonClick(_ sender: NSStatusBarButton) {
        togglePopover()
    }

    private func updateStatusButtonAppearance(for snapshot: RecordingSessionSnapshot) {
        guard let button = statusItem.button else { return }

        switch snapshot.state {
        case .recording, .paused, .finalizing:
            let dotColor: NSColor = (snapshot.state == .paused)
                ? SnapCatTokens.warningAmberNS
                : SnapCatTokens.recordingSymbolNS
            button.image = Self.makeStatusDotImage(color: dotColor)
            button.imagePosition = .imageLeft
            let timeText = snapshot.formattedElapsedTime
            button.attributedTitle = NSAttributedString(
                string: " \(timeText)",
                attributes: [
                    .font: NSFont.monospacedDigitSystemFont(ofSize: 12.5, weight: .medium),
                    .foregroundColor: NSColor.labelColor
                ]
            )
            let stateWord = (snapshot.state == .paused) ? "已暂停" : "录制中"
            button.toolTip = "SnapCat · \(stateWord) \(timeText)"
            button.setAccessibilityLabel("SnapCat，\(stateWord)，时长 \(timeText)")

        case .idle, .preparing, .countdown, .error:
            button.image = SnapCatStatusBarIcon.makeTemplateImage()
            button.imagePosition = .imageOnly
            button.attributedTitle = NSAttributedString()
            button.title = ""
            button.toolTip = "SnapCat"
            button.setAccessibilityLabel("SnapCat 菜单栏")
        }
    }

    private static func makeStatusDotImage(color: NSColor) -> NSImage {
        let size = NSSize(width: 9, height: 9)
        let image = NSImage(size: size)
        image.lockFocus()
        color.setFill()
        NSBezierPath(ovalIn: NSRect(x: 0.5, y: 0.5, width: 8, height: 8)).fill()
        image.unlockFocus()
        image.isTemplate = false
        return image
    }

    // MARK: - Single Morphing Popover Panel

    private func ensurePanel() -> PopoverPanel {
        if let existing = panel {
            return existing
        }

        let initialSize = state.targetPopoverSize
        let newPanel = PopoverPanel(
            contentRect: NSRect(x: 0, y: 0, width: initialSize.width, height: initialSize.height + arrowHeight),
            styleMask: [.borderless],
            backing: .buffered,
            defer: false
        )
        newPanel.level = .popUpMenu
        newPanel.isOpaque = false
        newPanel.backgroundColor = .clear
        newPanel.hasShadow = true
        newPanel.hidesOnDeactivate = false
        newPanel.collectionBehavior = [.transient, .moveToActiveSpace, .ignoresCycle]

        let bg = ArrowPopoverBackgroundView(
            frame: NSRect(x: 0, y: 0, width: initialSize.width, height: initialSize.height + arrowHeight),
            arrowHeight: arrowHeight,
            cornerRadius: SnapCatTokens.Radius.popover
        )

        let rootView = MenuBarPopoverView(
            state: state,
            actions: actions,
            onTargetSizeChanged: { [weak self] newSize in
                guard let self, self.isPopoverVisible else { return }
                self.animateMorph(to: newSize)
            },
            onRequestCollapse: { [weak self] in
                guard let self else { return }
                let wasPermissions = (self.state.expandedTab == .permissions)
                self.cancelHotkeyRecording()
                self.state.expandedTab = nil
                if wasPermissions {
                    self.state.isScreenRowDetached = false
                    self.actions.cancelPendingPermissionFlow()
                }
                self.animateMorph(to: self.state.targetPopoverSize)
            },
            onRequestSwitchTab: { [weak self] newTab in
                guard let self else { return }
                let previous = self.state.expandedTab ?? .general
                self.cancelHotkeyRecording()
                if previous == .permissions && newTab != .permissions {
                    self.state.isScreenRowDetached = false
                    self.actions.cancelPendingPermissionFlow()
                }
                self.state.previousTab = previous
                self.state.expandedTab = newTab
                self.state.measuredSettingsContentHeight = 0
                if newTab == .permissions {
                    self.actions.refreshPermissionsNow()
                }
                self.animateMorph(to: self.state.targetPopoverSize)
            },
            onRequestOpenSettings: { [weak self] tab in
                guard let self else { return }
                self.cancelHotkeyRecording()
                self.state.previousTab = self.state.expandedTab ?? .general
                self.state.expandedTab = tab
                self.state.measuredSettingsContentHeight = 0
                if tab == .permissions {
                    self.actions.refreshPermissionsNow()
                }
                self.animateMorph(to: self.state.targetPopoverSize)
            }
        )

        let hosting = NSHostingView(rootView: rootView)
        hosting.translatesAutoresizingMaskIntoConstraints = false
        bg.addSubview(hosting)

        NSLayoutConstraint.activate([
            hosting.leadingAnchor.constraint(equalTo: bg.leadingAnchor),
            hosting.trailingAnchor.constraint(equalTo: bg.trailingAnchor),
            hosting.topAnchor.constraint(equalTo: bg.topAnchor, constant: arrowHeight),
            hosting.bottomAnchor.constraint(equalTo: bg.bottomAnchor)
        ])

        newPanel.contentView = bg
        self.panel = newPanel
        self.arrowView = bg
        self.hostingView = hosting
        return newPanel
    }

    private func computeAnchoredFrame(contentSize: CGSize) -> (panelRect: CGRect, arrowCenterX: CGFloat) {
        let totalHeight = contentSize.height + arrowHeight
        guard let button = statusItem.button, let btnWindow = button.window else {
            let screen = NSScreen.main?.visibleFrame ?? CGRect(x: 0, y: 0, width: 1440, height: 900)
            let x = screen.midX - contentSize.width / 2
            let y = screen.maxY - totalHeight - 8
            return (CGRect(x: round(x), y: round(y), width: round(contentSize.width), height: round(totalHeight)), contentSize.width / 2)
        }

        let buttonRectInScreen = btnWindow.convertToScreen(button.convert(button.bounds, to: nil))
        let screen = NSScreen.screens.first(where: { $0.frame.contains(CGPoint(x: buttonRectInScreen.midX, y: buttonRectInScreen.midY)) })
            ?? NSScreen.main
            ?? NSScreen.screens.first
        let visibleFrame = screen?.visibleFrame ?? CGRect(x: 0, y: 0, width: 1440, height: 900)

        let idealX = buttonRectInScreen.midX - contentSize.width / 2
        let clampedX = min(max(idealX, visibleFrame.minX + 10), visibleFrame.maxX - contentSize.width - 10)
        let topY = buttonRectInScreen.minY - 2
        let originY = topY - totalHeight

        let rawArrowX = buttonRectInScreen.midX - clampedX
        let safeArrowX = min(max(rawArrowX, 26), contentSize.width - 26)

        return (
            panelRect: CGRect(
                x: round(clampedX),
                y: round(originY),
                width: round(contentSize.width),
                height: round(totalHeight)
            ),
            arrowCenterX: safeArrowX
        )
    }

    /// Velocity-preserving spring resize matching DESIGN.md (`response: 0.26, dampingFraction: 0.90`).
    /// Integrates an independent floating-point `animatedSize` (never rounded frame readbacks)
    /// and clamps duration to `maxMorphDuration` so the timer can never spin indefinitely.
    private func animateMorph(to desiredSize: CGSize) {
        targetSize = desiredSize
        morphStartTime = CACurrentMediaTime()
        guard let popoverPanel = panel else { return }

        if NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
            stopMorphTimer()
            animatedSize = desiredSize
            currentVelocity = .zero
            let frame = computeAnchoredFrame(contentSize: desiredSize)
            popoverPanel.setFrame(frame.panelRect, display: true)
            arrowView?.arrowCenterX = frame.arrowCenterX
            return
        }

        if morphTimer != nil {
            // Active spring timer automatically retargets to `targetSize` while preserving velocity!
            return
        }

        animatedSize = CGSize(
            width: popoverPanel.frame.width,
            height: popoverPanel.frame.height - arrowHeight
        )

        let omega = 2.0 * CGFloat.pi / 0.26
        let zeta: CGFloat = 0.90
        let stiffness = omega * omega
        let damping = 2.0 * zeta * omega
        var lastTick = CACurrentMediaTime()

        let timer = Timer(timeInterval: 1.0 / 120.0, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, let popoverPanel = self.panel, popoverPanel.isVisible else {
                    self?.stopMorphTimer()
                    return
                }
                let now = CACurrentMediaTime()
                let elapsed = now - self.morphStartTime
                let dt = CGFloat(min(max(now - lastTick, 1.0 / 240.0), 1.0 / 30.0))
                lastTick = now

                let dx = self.targetSize.width - self.animatedSize.width
                let dy = self.targetSize.height - self.animatedSize.height

                let ax = stiffness * dx - damping * self.currentVelocity.width
                let ay = stiffness * dy - damping * self.currentVelocity.height

                self.currentVelocity.width += ax * dt
                self.currentVelocity.height += ay * dt

                self.animatedSize.width += self.currentVelocity.width * dt
                self.animatedSize.height += self.currentVelocity.height * dt

                let settled = abs(dx) < 0.35 && abs(dy) < 0.35
                    && abs(self.currentVelocity.width) < 1.5
                    && abs(self.currentVelocity.height) < 1.5

                if settled || elapsed >= self.maxMorphDuration {
                    self.animatedSize = self.targetSize
                    self.currentVelocity = .zero
                    let finalFrame = self.computeAnchoredFrame(contentSize: self.targetSize)
                    popoverPanel.setFrame(finalFrame.panelRect, display: true)
                    self.arrowView?.arrowCenterX = finalFrame.arrowCenterX
                    self.stopMorphTimer()
                    return
                }

                let stepFrame = self.computeAnchoredFrame(contentSize: self.animatedSize)
                popoverPanel.setFrame(stepFrame.panelRect, display: true)
                self.arrowView?.arrowCenterX = stepFrame.arrowCenterX
            }
        }
        RunLoop.main.add(timer, forMode: .common)
        morphTimer = timer
    }

    private func stopMorphTimer() {
        morphTimer?.invalidate()
        morphTimer = nil
    }

    // MARK: - Event Monitors (Click Outside, Esc, ⌘,, ⌘Q)

    private func installMonitors() {
        removeMonitors()

        if let popoverPanel = panel {
            resignKeyObserver = NotificationCenter.default.addObserver(
                forName: NSWindow.didResignKeyNotification,
                object: popoverPanel,
                queue: .main
            ) { [weak self] _ in
                Task { @MainActor in
                    // Always stop hotkey recording when popover loses focus so no monitor lingers.
                    // Never cancel pending permission flow here (clicking "去授权" intentionally activates System Settings).
                    self?.cancelHotkeyRecording()
                }
            }
        }

        globalClickMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] _ in
            Task { @MainActor in
                guard let self, self.isPopoverVisible else { return }
                let clickPoint = NSEvent.mouseLocation
                if let btn = self.statusItem.button, let btnWin = btn.window {
                    let btnRect = btnWin.convertToScreen(btn.convert(btn.bounds, to: nil))
                    if btnRect.contains(clickPoint) {
                        return
                    }
                }
                if let frame = self.panel?.frame, frame.contains(clickPoint) {
                    return
                }
                self.closePopover()
            }
        }

        localKeyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard let self, self.isPopoverVisible, event.window === self.panel else {
                return event
            }

            // Priority 1: Active hotkey recording owns keyDown exclusively inside the popover window.
            if let recordingKind = self.state.activeHotkeyRecorder {
                if event.keyCode == UInt16(kVK_Escape) {
                    self.cancelHotkeyRecording()
                    return nil
                }

                guard let candidate = HotkeyRecorderView.binding(from: event) else {
                    NSSound.beep()
                    return nil
                }

                let ok: Bool
                switch recordingKind {
                case .screenshot:
                    ok = self.actions.updateScreenshotHotkey(candidate)
                case .recording:
                    ok = self.actions.updateRecordingHotkey(candidate)
                }

                if ok {
                    self.state.settings = self.actions.settings
                    self.state.hotkeyError.removeValue(forKey: recordingKind)
                    self.state.activeHotkeyRecorder = nil
                } else {
                    self.state.hotkeyError[recordingKind] = "快捷键已占用，请换一个组合。"
                }
                return nil
            }

            let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)

            // ⌘, opens Settings (General)
            if flags == .command && event.charactersIgnoringModifiers == "," {
                if self.state.expandedTab == nil {
                    self.state.previousTab = .general
                    self.state.expandedTab = .general
                    self.state.measuredSettingsContentHeight = 0
                    self.animateMorph(to: self.state.targetPopoverSize)
                }
                return nil
            }

            // ⌘Q triggers Quit
            if flags == .command && event.charactersIgnoringModifiers?.lowercased() == "q" {
                self.actions.requestQuit()
                return nil
            }

            // Esc returns from Settings to Menu (cancelling pending permission flow if leaving Permissions), or closes Menu popover
            if event.keyCode == UInt16(kVK_Escape) {
                if let current = self.state.expandedTab {
                    self.state.expandedTab = nil
                    if current == .permissions {
                        self.state.isScreenRowDetached = false
                        self.actions.cancelPendingPermissionFlow()
                    }
                    self.animateMorph(to: self.state.targetPopoverSize)
                } else {
                    self.closePopover()
                }
                return nil
            }

            return event
        }
    }

    private func removeMonitors() {
        if let g = globalClickMonitor { NSEvent.removeMonitor(g); globalClickMonitor = nil }
        if let l = localKeyMonitor { NSEvent.removeMonitor(l); localKeyMonitor = nil }
        if let obs = resignKeyObserver { NotificationCenter.default.removeObserver(obs); resignKeyObserver = nil }
    }
}

/// Crisp opaque popover background shape with top pointer arrow & 1px hairline stroke.
@MainActor
private final class ArrowPopoverBackgroundView: NSView {
    let arrowHeight: CGFloat
    let cornerRadius: CGFloat
    var arrowCenterX: CGFloat = 184 {
        didSet {
            if abs(arrowCenterX - oldValue) > 0.25 {
                needsDisplay = true
            }
        }
    }

    init(frame: NSRect, arrowHeight: CGFloat, cornerRadius: CGFloat) {
        self.arrowHeight = arrowHeight
        self.cornerRadius = cornerRadius
        super.init(frame: frame)
        wantsLayer = true
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override var isOpaque: Bool { false }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        needsDisplay = true
    }

    override func draw(_ dirtyRect: NSRect) {
        let rect = bounds
        let bodyRect = NSRect(
            x: rect.minX + 0.5,
            y: rect.minY + 0.5,
            width: rect.width - 1.0,
            height: rect.height - arrowHeight - 1.0
        )

        let arrowHalfWidth: CGFloat = 9.0
        let ax = min(max(arrowCenterX, bodyRect.minX + cornerRadius + arrowHalfWidth), bodyRect.maxX - cornerRadius - arrowHalfWidth)
        let r = min(cornerRadius, min(bodyRect.width, bodyRect.height) / 2)

        // AppKit non-flipped coords: top edge is bodyRect.maxY, arrow tip is bodyRect.maxY + arrowHeight
        let path = NSBezierPath()
        // Start right after top-left corner curve, go clockwise along top edge into the arrow
        path.move(to: NSPoint(x: bodyRect.minX + r, y: bodyRect.maxY))
        path.line(to: NSPoint(x: ax - arrowHalfWidth, y: bodyRect.maxY))
        path.line(to: NSPoint(x: ax, y: bodyRect.maxY + arrowHeight - 0.5))
        path.line(to: NSPoint(x: ax + arrowHalfWidth, y: bodyRect.maxY))
        path.line(to: NSPoint(x: bodyRect.maxX - r, y: bodyRect.maxY))

        // Top-right corner
        path.appendArc(
            withCenter: NSPoint(x: bodyRect.maxX - r, y: bodyRect.maxY - r),
            radius: r,
            startAngle: 90,
            endAngle: 0,
            clockwise: true
        )
        // Right edge + bottom-right corner
        path.appendArc(
            withCenter: NSPoint(x: bodyRect.maxX - r, y: bodyRect.minY + r),
            radius: r,
            startAngle: 0,
            endAngle: -90,
            clockwise: true
        )
        // Bottom edge + bottom-left corner
        path.appendArc(
            withCenter: NSPoint(x: bodyRect.minX + r, y: bodyRect.minY + r),
            radius: r,
            startAngle: -90,
            endAngle: -180,
            clockwise: true
        )
        // Left edge + top-left corner
        path.appendArc(
            withCenter: NSPoint(x: bodyRect.minX + r, y: bodyRect.maxY - r),
            radius: r,
            startAngle: 180,
            endAngle: 90,
            clockwise: true
        )
        path.close()

        effectiveAppearance.performAsCurrentDrawingAppearance {
            SnapCatTokens.surfaceNS.setFill()
            path.fill()
            SnapCatTokens.hairlineNS.setStroke()
            path.lineWidth = 1.0
            path.stroke()
        }
    }
}
