import AppKit
import Carbon
import SnapCatCore
import SwiftUI

/// Owns the macOS `NSStatusItem` and the single morphing borderless popover panel
/// (`368×adaptive ⇄ 520×tabAdaptive`) anchored 7 pt below the status item.
@MainActor
public final class StatusBarController: NSObject {
    private final class PopoverPanel: NSPanel {
        override var canBecomeKey: Bool { true }
        override var canBecomeMain: Bool { false }
    }

    private final class MonitorHandles: @unchecked Sendable {
        var globalClickMonitor: Any?
        var localClickMonitor: Any?
        var localKeyMonitor: Any?
        var resignKeyObserver: NSObjectProtocol?
        var screenObserver: NSObjectProtocol?
        var statusWindowObservers: [NSObjectProtocol] = []

        func removeAll() {
            if let g = globalClickMonitor { NSEvent.removeMonitor(g); globalClickMonitor = nil }
            if let click = localClickMonitor { NSEvent.removeMonitor(click); localClickMonitor = nil }
            if let obs = screenObserver { NotificationCenter.default.removeObserver(obs); screenObserver = nil }
            for observer in statusWindowObservers { NotificationCenter.default.removeObserver(observer) }
            statusWindowObservers.removeAll()
            if let l = localKeyMonitor { NSEvent.removeMonitor(l); localKeyMonitor = nil }
            if let obs = resignKeyObserver { NotificationCenter.default.removeObserver(obs); resignKeyObserver = nil }
        }
    }

    public var isPopoverVisible: Bool {
        panel?.isVisible == true && !isClosing
    }

    public var isPermissionsTabVisible: Bool {
        isPopoverVisible && state.expandedTab == .permissions
    }

    public var popoverScreenFrame: CGRect? {
        guard let panel, let canvasView, isPopoverVisible else { return nil }
        return panel.convertToScreen(canvasView.convert(canvasView.card.rect, to: nil))
    }

    weak var permissionTracker: PermissionTrackingPanelController?
    private let actions: any SnapCatAppActions
    private let statusItem: NSStatusItem
    private let state: MenuBarPopoverState
    private let monitors = MonitorHandles()
    private var panel: PopoverPanel?
    private var canvasView: PopoverCanvasView?
    private var pointerLocation = CGPoint.zero
    private let presentation = PopoverPresentation()
    private var isClosing: Bool { presentation.isClosing }
    private var isPruningBeforeShow = false

    public init(actions: any SnapCatAppActions) {
        self.actions = actions
        self.statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        self.state = MenuBarPopoverState(
            expandedTab: nil,
            settings: actions.settings,
            recentCaptures: actions.recentCaptures,
            permissions: actions.permissions,
            recordingSnapshot: actions.recordingSnapshot,
            availableMicrophones: actions.availableMicrophones,
            updateState: actions.updateState
        )
        super.init()

        configureStatusButton()
        updateRecordingSnapshot(actions.recordingSnapshot)
    }

    deinit {
        let handles = monitors
        if Thread.isMainThread {
            handles.removeAll()
        } else {
            DispatchQueue.main.async {
                handles.removeAll()
            }
        }
    }

    // MARK: - Public API

    public func showPopover(expandedTo tab: WorkbenchTab? = nil) {
        // Coalesce the synchronous prune callback into the pre-presentation refresh.
        isPruningBeforeShow = true
        actions.pruneMissingRecentCaptures()
        isPruningBeforeShow = false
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

        permissionTracker?.setPopoverVisible(true)
        let popoverPanel = ensurePanel()
        if !popoverPanel.isVisible { configureCanvas(for: popoverPanel) }
        guard let canvasView else { return }
        presentation.show(panel: popoverPanel, canvas: canvasView) { [weak self] in
            self?.updateMousePassthrough()
        }
        popoverPanel.makeKeyAndOrderFront(nil)
        NSApplication.shared.activate(ignoringOtherApps: true)
        pointerLocation = NSEvent.mouseLocation
        updateMousePassthrough()
        installMonitors()
    }

    public func closePopover(animated: Bool = true) {
        cancelHotkeyRecording()
        removeMonitors()
        guard let panel, panel.isVisible, !isClosing || !animated, let canvasView else { return }
        presentation.close(panel: panel, canvas: canvasView, animated: animated) { [weak self] in
            self?.permissionTracker?.setPopoverVisible(false)
        }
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
        } else if permissionTracker?.isPresented == true {
            // Opening the menu root would cancel the pending capture and relaunch handoff.
            actions.openPreferences(tab: .permissions)
        } else {
            showPopover(expandedTo: nil)
        }
    }

    public func setScreenRowDetached(_ detached: Bool) {
        state.isScreenRowDetached = detached
    }

    public func refreshContent() {
        guard !isPruningBeforeShow else { return }
        state.settings = actions.settings
        state.recentCaptures = actions.recentCaptures
        state.permissions = actions.permissions
        state.recordingSnapshot = actions.recordingSnapshot
        state.availableMicrophones = actions.availableMicrophones
        state.updateState = actions.updateState

        updateStatusButtonAppearance(for: actions.recordingSnapshot)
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

        let previousPosition = button.imagePosition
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

        guard isPopoverVisible else { return }
        if previousPosition != button.imagePosition {
            // The variable-length item may be repositioned after the title change.
            DispatchQueue.main.async { [weak self] in self?.refreshCanvasLayoutIfNeeded() }
        } else {
            refreshCanvasLayoutIfNeeded()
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

        let newPanel = PopoverPanel(
            contentRect: .zero,
            styleMask: [.borderless],
            backing: .buffered,
            defer: false
        )
        newPanel.level = .popUpMenu
        newPanel.isOpaque = false
        newPanel.backgroundColor = .clear
        newPanel.hasShadow = false
        newPanel.acceptsMouseMovedEvents = true
        newPanel.hidesOnDeactivate = false
        newPanel.collectionBehavior = [.transient, .moveToActiveSpace, .ignoresCycle]

        panel = newPanel
        return newPanel
    }

    private var buttonScreenRect: CGRect? {
        guard let button = statusItem.button, let window = button.window else { return nil }
        return window.convertToScreen(button.convert(button.bounds, to: nil))
    }

    /// Install the hosting hierarchy once per presentation.
    private func configureCanvas(for panel: PopoverPanel) {
        state.displayOptions = .current
        let screen = statusItem.button?.window?.screen ?? NSScreen.main
        let visible = screen?.visibleFrame ?? CGRect(x: 0, y: 0, width: 1440, height: 900)
        let button = buttonScreenRect ?? CGRect(x: visible.midX, y: visible.maxY, width: 0, height: 0)
        let canvas = PopoverCanvasLayout(
            buttonRect: button,
            visibleFrame: visible,
            minCardHeight: state.targetPopoverSize.height
        )
        state.canvasLayout = canvas
        panel.setFrame(canvas.frame, display: false)
        let container = PopoverCanvasView(frame: CGRect(origin: .zero, size: canvas.frame.size),
                                          card: canvas.card(for: state.targetPopoverSize))
        let root = MenuBarPopoverView(
            state: state,
            actions: actions,
            canvas: canvas,
            onCardChanged: { [weak self, weak container] card in
                // Non-observable presentation state, never fed back into SwiftUI layout.
                container?.card = card
                self?.updateMousePassthrough()
            },
            onRequestExpandCanvas: { [weak self] requiredHeight in
                self?.expandCanvasIfNeeded(for: requiredHeight)
            },
            onRequestCollapse: { [weak self] in self?.selectTab(nil) },
            onRequestSwitchTab: { [weak self] tab in self?.selectTab(tab) },
            onRequestOpenSettings: { [weak self] tab in self?.selectTab(tab) }
        )
        let hosting = NSHostingView(rootView: root)
        hosting.sizingOptions = []
        hosting.frame = container.bounds
        container.addSubview(hosting)
        container.install(in: panel, layout: canvas)
        canvasView = container
        container.layoutSubtreeIfNeeded()
        pointerLocation = NSEvent.mouseLocation
        updateMousePassthrough()
    }

    private func refreshCanvasLayoutIfNeeded() {
        guard isPopoverVisible, let current = state.canvasLayout,
              let button = buttonScreenRect, let visible = statusItem.button?.window?.screen?.visibleFrame,
              let updated = current.reanchoredIfNeeded(
                buttonRect: button, visibleFrame: visible, requiredHeight: state.targetPopoverSize.height
              ) else { return }
        applyCanvasLayout(updated)
    }

    private func expandCanvasIfNeeded(for requiredHeight: CGFloat) {
        guard let expanded = state.canvasLayout?.expandedIfNeeded(for: requiredHeight) else { return }
        applyCanvasLayout(expanded)
    }

    private func applyCanvasLayout(_ layout: PopoverCanvasLayout) {
        guard let panel else { return }
        state.canvasLayout = layout
        if panel.frame != layout.frame {
            panel.setFrame(layout.frame, display: false)
        }
        canvasView?.updateLayout(layout)
        updateMousePassthrough()
    }

    private func selectTab(_ tab: WorkbenchTab?) {
        let previous = state.expandedTab
        cancelHotkeyRecording()
        if previous == .permissions && tab != .permissions {
            state.isScreenRowDetached = false
            actions.cancelPendingPermissionFlow()
        }
        state.previousTab = previous ?? .general
        state.expandedTab = tab
        if tab == .permissions { actions.refreshPermissionsNow() }
    }

    private func containsCard(_ point: CGPoint) -> Bool {
        guard let panel, let canvasView, panel.frame.contains(point) else { return false }
        let local = canvasView.convert(panel.convertPoint(fromScreen: point), from: nil)
        return canvasView.card.contains(local)
    }

    // A nil NSView hit alone cannot forward a click to another application's window.
    private func updateMousePassthrough() {
        guard let panel, !isClosing else { return }
        let passThrough = panel.frame.contains(pointerLocation) && !containsCard(pointerLocation)
        if panel.ignoresMouseEvents != passThrough { panel.ignoresMouseEvents = passThrough }
    }

    private static func isPointerMoveEvent(_ type: NSEvent.EventType) -> Bool {
        type == .mouseMoved
            || type == .leftMouseDragged
            || type == .rightMouseDragged
            || type == .otherMouseDragged
    }

    // MARK: - Event Monitors (Click Outside, Esc, ⌘,, ⌘Q)

    private func installMonitors() {
        removeMonitors()

        if let popoverPanel = panel {
            monitors.resignKeyObserver = NotificationCenter.default.addObserver(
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

        monitors.screenObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main
        ) { [weak self] _ in
            Task { @MainActor in
                self?.refreshCanvasLayoutIfNeeded()
            }
        }

        if let window = statusItem.button?.window {
            for name in [NSWindow.didMoveNotification, NSWindow.didResizeNotification] {
                let observer = NotificationCenter.default.addObserver(
                    forName: name, object: window, queue: .main
                ) { [weak self] _ in
                    Task { @MainActor in self?.refreshCanvasLayoutIfNeeded() }
                }
                monitors.statusWindowObservers.append(observer)
            }
        }

        let mouseEvents: NSEvent.EventTypeMask = [
            .mouseMoved,
            .leftMouseDragged, .rightMouseDragged, .otherMouseDragged,
            .leftMouseDown, .rightMouseDown, .otherMouseDown
        ]
        monitors.globalClickMonitor = NSEvent.addGlobalMonitorForEvents(matching: mouseEvents) { [weak self] event in
            guard let self, self.isPopoverVisible else { return }
            if Self.isPointerMoveEvent(event.type) {
                self.pointerLocation = NSEvent.mouseLocation
                self.updateMousePassthrough()
                return
            }
            let point = NSEvent.mouseLocation
            guard self.buttonScreenRect?.contains(point) != true, !self.containsCard(point) else { return }
            self.closePopover()
        }
        monitors.localClickMonitor = NSEvent.addLocalMonitorForEvents(matching: mouseEvents) { [weak self] event in
            guard let self, self.isPopoverVisible else { return event }
            if Self.isPointerMoveEvent(event.type) {
                self.pointerLocation = NSEvent.mouseLocation
                self.updateMousePassthrough()
            } else if event.window === self.panel, let panel = self.panel {
                let point = panel.convertPoint(toScreen: event.locationInWindow)
                if self.buttonScreenRect?.contains(point) != true, !self.containsCard(point) {
                    self.closePopover()
                    return nil
                }
            }
            return event
        }

        monitors.localKeyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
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
                    self.selectTab(.general)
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
                if self.state.expandedTab != nil {
                    self.selectTab(nil)
                } else {
                    self.closePopover()
                }
                return nil
            }

            return event
        }
    }

    private func removeMonitors() {
        monitors.removeAll()
    }
}

/// Match the SwiftUI canvas coordinate system. Padding, rounded corners and the
/// menu bar gap must never hit an overflowing child control.
@MainActor
final class PopoverCanvasView: NSView {
    var card: PopoverCard {
        didSet { if pose != .identity { apply(pose) } }
    }
    private var canvasLayout: PopoverCanvasLayout?
    private(set) var pose = PopoverPose.identity

    // The panel resizes its content view. Scale a child instead, keeping the
    // hosting view in logical points so AppKit also converts input correctly.
    private final class Stage: NSView {
        override var isFlipped: Bool { true }
        override func hitTest(_ point: NSPoint) -> NSView? {
            let hit = super.hitTest(point)
            return hit === self ? nil : hit
        }
    }

    func install(in panel: NSPanel, layout: PopoverCanvasLayout) {
        let stage = Stage(frame: bounds)
        autoresizesSubviews = false
        stage.addSubview(self)
        panel.contentView = stage
        updateLayout(layout)
    }

    func updateLayout(_ layout: PopoverCanvasLayout) {
        canvasLayout = layout
        apply(pose)
        subviews.first?.frame = bounds
    }

    func apply(_ pose: PopoverPose) {
        guard let canvasLayout else { return }
        self.pose = pose
        let anchor = canvasLayout.presentationAnchor(for: card)
        let size = canvasLayout.frame.size
        frame = CGRect(x: anchor.x * (1 - pose.scale),
                       y: anchor.y * (1 - pose.scale) + pose.offsetY,
                       width: size.width * pose.scale, height: size.height * pose.scale)
        bounds = CGRect(origin: .zero, size: size)
    }

    init(frame: CGRect, card: PopoverCard) {
        self.card = card
        super.init(frame: frame)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override var isFlipped: Bool { true }

    override func hitTest(_ point: NSPoint) -> NSView? {
        guard card.contains(convert(point, from: superview)) else { return nil }
        return super.hitTest(point)
    }
}

struct PopoverPose: Equatable {
    let scale: CGFloat
    let offsetY: CGFloat
    let alpha: CGFloat

    static let identity = Self(scale: 1, offsetY: 0, alpha: 1)
    static let initial = Self(scale: 0.94, offsetY: -6, alpha: 0)
    static let tucked = Self(scale: 0.96, offsetY: -5, alpha: 0)

    func interpolated(to target: Self, progress: CGFloat, reduced: Bool) -> Self {
        let t = min(1, max(0, progress))
        return Self(scale: reduced ? 1 : scale + (target.scale - scale) * t,
                    offsetY: reduced ? 0 : offsetY + (target.offsetY - offsetY) * t,
                    alpha: alpha + (target.alpha - alpha) * t)
    }
}

/// A single display clock writes the actual panel alpha and canvas geometry.
/// Reversals start at the last submitted frame, never at an animator's target.
@MainActor
final class PopoverPresentation {
    private var link: CADisplayLink?
    private var render: ((TimeInterval) -> Void)?
    private(set) var presentationGeneration: UInt64 = 0
    private(set) var isClosing = false

    func show(panel: NSPanel, canvas: PopoverCanvasView, onFrame: @escaping () -> Void) {
        // A second show(tab:) during unfold only changes the document.
        if panel.isVisible && !isClosing { return }
        animate(panel: panel, canvas: canvas, closing: false, onFrame: onFrame, onHidden: {})
    }

    func close(panel: NSPanel, canvas: PopoverCanvasView, animated: Bool = true, onHidden: @escaping () -> Void) {
        panel.ignoresMouseEvents = true
        guard animated else {
            cancelAnimation()
            finishClosing(panel: panel, canvas: canvas, onHidden: onHidden)
            return
        }
        animate(panel: panel, canvas: canvas, closing: true, onFrame: {}, onHidden: onHidden)
    }

    private func cancelAnimation() {
        presentationGeneration &+= 1
        link?.invalidate()
        link = nil
        render = nil
    }

    private func finishClosing(panel: NSPanel, canvas: PopoverCanvasView, onHidden: () -> Void) {
        panel.orderOut(nil)
        canvas.apply(.identity)
        panel.alphaValue = 1
        panel.ignoresMouseEvents = false
        isClosing = false
        onHidden()
    }

    private func animate(panel: NSPanel, canvas: PopoverCanvasView, closing: Bool,
                         onFrame: @escaping () -> Void, onHidden: @escaping () -> Void) {
        cancelAnimation()
        let generation = presentationGeneration
        isClosing = closing
        let start = panel.isVisible ? canvas.pose : .initial
        let end: PopoverPose = closing ? .tucked : .identity
        let duration = closing ? SnapCatTokens.Motion.tuckDuration : SnapCatTokens.Motion.unfoldDuration
        var reduced = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        let began = CACurrentMediaTime()
        render = { [weak self] now in
            guard let self, generation == self.presentationGeneration else { return }
            reduced = reduced || NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
            let interval = reduced ? SnapCatTokens.Motion.reducedFadeDuration : duration
            let t = min(1, max(0, (now - began) / interval))
            let progress = reduced ? t : closing ? t * t : 1 - pow(1 - t, 3)
            let pose = start.interpolated(to: end, progress: progress, reduced: reduced)
            canvas.apply(pose)
            panel.alphaValue = pose.alpha
            onFrame()
            guard t >= 1, generation == self.presentationGeneration else { return }
            self.link?.invalidate()
            self.link = nil
            self.render = nil
            if closing {
                self.finishClosing(panel: panel, canvas: canvas, onHidden: onHidden)
            }
        }
        render?(began)
        guard generation == presentationGeneration else { return }
        guard let screen = panel.screen ?? NSScreen.main else {
            render?(.infinity)
            return
        }
        let clock = screen.displayLink(target: self, selector: #selector(tick(_:)))
        link = clock
        clock.add(to: .main, forMode: .common)
    }

    @objc private func tick(_ sender: CADisplayLink) {
        guard sender === link else { return }
        render?(CACurrentMediaTime())
    }
}
