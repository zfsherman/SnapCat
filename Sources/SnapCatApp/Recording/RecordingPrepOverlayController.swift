import AppKit
import SnapCatCore
import SwiftUI

@MainActor
public final class RecordingFlowController: RecordingFlowControlling {
    private let hud = RecordingLiveHUDController()
    private let permissions = PermissionService()
    private var panels: [PrepPanel] = []
    private weak var activeCanvas: PrepCanvas?
    private var draft: RecordingPrepDraft?
    private var windows: [WindowCandidate] = []
    private var selection: PrepSelection?
    private var drag: PrepDrag?
    private var directoryPanel: NSOpenPanel?
    private var preparation: Task<Void, Never>?
    private var countdown: Int?
    private var onStart: (@MainActor (RecordingSessionConfig) -> Void)?
    private var onCancel: (@MainActor () -> Void)?

    /// S7 may inject the coordinator after initializing its stored properties.
    public weak var actions: (any SnapCatAppActions)? {
        didSet { hud.state.actions = actions }
    }

    public init(actions: (any SnapCatAppActions)? = nil) {
        self.actions = actions
        hud.state.actions = actions
    }

    public var isPrepActive: Bool { draft != nil }

    public var excludedWindowIDs: [CGWindowID] {
        var ids = Set<CGWindowID>()
        if let id = hud.windowID { ids.insert(id) }
        for window in NSApp.windows + panels {
            let number = window.windowNumber
            if number > 0, let id = CGWindowID(exactly: number) { ids.insert(id) }
        }
        return ids.sorted()
    }

    public func presentPrep(
        settings: AppSettings,
        windows: [WindowCandidate],
        microphones: [AudioInputDevice],
        onStartRecording: @escaping @MainActor (RecordingSessionConfig) -> Void,
        onCancel: @escaping @MainActor () -> Void
    ) {
        dismissPrep()
        let session = RecordingPrepDraft(settings: settings, microphones: microphones, flow: self)
        draft = session
        self.windows = windows
        onStart = onStartRecording
        self.onCancel = onCancel
        panels = NSScreen.screens.compactMap { PrepPanel(screen: $0, draft: session) }
        guard let canvas = canvasAtPointer ?? panels.first?.canvas else {
            cancelPrep()
            return
        }
        activeCanvas = canvas
        selectMode(.region)
        for panel in panels { panel.orderFrontRegardless() }
        activatePrep()
        NotificationCenter.default.addObserver(
            self, selector: #selector(screenLayoutChanged),
            name: NSApplication.didChangeScreenParametersNotification, object: nil
        )
    }

    private func activatePrep() {
        guard let canvas = activeCanvas, let window = canvas.window else { return }
        NSApp.activate(ignoringOtherApps: true)
        window.makeKeyAndOrderFront(nil)
        window.makeFirstResponder(canvas)
    }

    // The system permission prompt must remain above every display's overlay.
    private func setWaitingForMicrophone(_ waiting: Bool) {
        for panel in panels {
            panel.level = waiting ? .normal : PrepPanel.overlayLevel
            panel.ignoresMouseEvents = waiting
        }
        if !waiting { activatePrep() }
    }

    public func dismissPrep() {
        if isPrepActive { NSCursor.arrow.set() }
        NotificationCenter.default.removeObserver(
            self, name: NSApplication.didChangeScreenParametersNotification, object: nil
        )
        preparation?.cancel()
        preparation = nil
        countdown = nil
        draft?.flow = nil
        draft = nil
        directoryPanel?.cancel(nil)
        directoryPanel = nil
        for panel in panels {
            panel.orderOut(nil)
            panel.close()
        }
        panels.removeAll()
        activeCanvas = nil
        selection = nil
        drag = nil
        windows.removeAll()
        onStart = nil
        onCancel = nil
    }

    public func updateLiveHUD(snapshot: RecordingSessionSnapshot, showFloatingBar: Bool) {
        hud.update(snapshot: snapshot, showFloatingBar: showFloatingBar)
    }

    public func dismissLiveHUD() { hud.dismiss() }

    func cancelPrep() {
        let cancel = onCancel
        dismissPrep()
        cancel?()
    }

    func showPermissions() {
        cancelPrep()
        actions?.openPreferences(tab: .permissions)
    }

    @objc private func screenLayoutChanged() {
        guard let draft, let onStart, let onCancel else { return }
        let screens = NSScreen.screens
        guard panels.count != screens.count || panels.contains(where: { panel in
            !screens.contains { $0.recordingDisplayID == panel.canvas.id && $0.frame == panel.canvas.displayFrame }
        }) else { return }
        // A changed coordinate system invalidates the crop, including during countdown.
        presentPrep(settings: draft.settings, windows: ScreenSnapshotService().discoverVisibleWindows(),
                    microphones: draft.microphones, onStartRecording: onStart, onCancel: onCancel)
    }

    func chooseDirectory() {
        guard let draft, !draft.checking, directoryPanel == nil else { return }
        let panel = NSOpenPanel()
        directoryPanel = panel
        panel.title = "本次录制的输出目录"
        panel.prompt = "选择"
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.allowsMultipleSelection = false
        panel.directoryURL = draft.settings.defaultOutputDirectoryURL
        panel.level = .init(rawValue: NSWindow.Level.statusBar.rawValue + 2)
        NSApp.activate()
        panel.begin { [weak self, weak panel] response in
            guard let self, let panel, self.directoryPanel === panel else { return }
            self.directoryPanel = nil
            if response == .OK, let url = panel.url {
                draft.settings.defaultOutputDirectoryPath = url.path
                draft.clearError()
            }
            self.activatePrep()
        }
    }

    // MARK: - Selection (display-local points, origin at top left)

    private var canvasAtPointer: PrepCanvas? {
        let location = NSEvent.mouseLocation
        return panels.first { $0.canvas.displayFrame.contains(location) }?.canvas
    }

    func selectMode(_ mode: RecordingPrepMode) {
        guard let draft, !draft.checking, let canvas = canvasAtPointer ?? activeCanvas else { return }
        draft.mode = mode
        draft.clearError()
        drag = nil
        activeCanvas = canvas
        selection = nil
        let local = SelectionGeometry.displayLocalPoint(
            fromAppKitGlobalPoint: NSEvent.mouseLocation, displayFrame: canvas.displayFrame
        )
        hover(on: canvas, at: local)
        refresh()
    }

    private func candidate(on canvas: PrepCanvas, at point: CGPoint) -> PrepSelection? {
        let global = SelectionGeometry.appKitGlobalPoint(
            fromDisplayLocalPoint: point, displayFrame: canvas.displayFrame
        )
        guard let window = SelectionGeometry.topmostWindow(
            at: global, in: windows, excludingPID: ProcessInfo.processInfo.processIdentifier
        ) else { return nil }
        return PrepSelection(canvas: canvas, window: window)
    }

    fileprivate func hover(on canvas: PrepCanvas, at point: CGPoint) {
        guard let draft, !draft.checking, directoryPanel == nil, drag == nil else { return }
        if draft.mode == .fullScreen {
            guard selection?.canvas !== canvas else { return }
            selection = PrepSelection(canvas: canvas, rect: canvas.bounds)
        } else {
            guard selection?.locked != true, !canvas.overBar(point) else { return }
            let hit = candidate(on: canvas, at: point)
            guard activeCanvas !== canvas || hit?.window != selection?.window else { return }
            selection = hit
        }
        if activeCanvas !== canvas { canvas.window?.makeKey() }
        activeCanvas = canvas
        refresh()
    }

    fileprivate var activeResizeHandle: SelectionHandle? { drag?.handle }
    fileprivate var isDragging: Bool { drag != nil }
    fileprivate var isInteractive: Bool { draft?.checking != true && directoryPanel == nil }

    fileprivate func hoverHandle(on canvas: PrepCanvas, at point: CGPoint) -> SelectionHandle? {
        guard drag == nil, selection?.canvas === canvas else { return nil }
        return selection?.handle(at: point)
    }

    fileprivate func press(on canvas: PrepCanvas, at point: CGPoint) {
        guard let draft, !draft.checking, directoryPanel == nil, !canvas.overBar(point) else { return }
        if draft.mode == .fullScreen {
            hover(on: canvas, at: point)
            return
        }
        draft.clearError()
        let handle = hoverHandle(on: canvas, at: point)
        drag = PrepDrag(start: point, before: selection, handle: handle)
        activeCanvas = canvas
        canvas.window?.makeKey()
        canvas.window?.makeFirstResponder(canvas)
    }

    fileprivate func move(on canvas: PrepCanvas, to point: CGPoint) {
        guard var drag, canvas === activeCanvas else { return }
        let delta = CGSize(width: point.x - drag.start.x, height: point.y - drag.start.y)
        if let handle = drag.handle, let before = drag.before {
            guard drag.moved || delta != .zero else { return }
            // Use the original grab offset for every event, not the last resized frame.
            let rect = SelectionGeometry.resizedRect(
                from: before.rect, handle: handle, delta: delta, bounds: canvas.bounds
            )
            selection = PrepSelection(canvas: canvas, rect: rect)
        } else {
            guard drag.moved || hypot(delta.width, delta.height) >= 3 else { return }
            let rect = SelectionGeometry.normalizedRect(from: drag.start, to: point, clampedTo: canvas.bounds)
            selection = PrepSelection(canvas: canvas, rect: rect)
        }
        drag.moved = true
        self.drag = drag
        refresh()
    }

    fileprivate func release(on canvas: PrepCanvas, at point: CGPoint) {
        move(on: canvas, to: point)
        guard let drag else { return }
        self.drag = nil
        if drag.moved {
            if selection?.valid != true { selection = drag.before }
        } else if drag.handle == nil {
            selection = candidate(on: canvas, at: drag.start)
            selection?.locked = true
        }
        activeCanvas = selection?.canvas ?? canvas
        refresh()
    }

    fileprivate func escape() {
        if let drag {
            selection = drag.before
            activeCanvas = selection?.canvas ?? activeCanvas
            self.drag = nil
        } else if preparation != nil {
            preparation?.cancel()
            preparation = nil
            countdown = nil
            draft?.checking = false
            setWaitingForMicrophone(false)
        } else {
            cancelPrep()
            return
        }
        refresh()
    }

    fileprivate func nudge(_ delta: CGSize, on canvas: PrepCanvas) -> Bool {
        guard let draft, !draft.checking, draft.mode == .region, drag == nil, directoryPanel == nil,
              let selected = selection, selected.canvas === canvas else { return false }
        let rect = SelectionGeometry.movedRect(selected.rect, delta: delta, bounds: canvas.bounds)
        selection = PrepSelection(canvas: canvas, rect: rect)
        refresh()
        return true
    }

    private func refresh() {
        draft?.hasTarget = selection?.valid == true && drag == nil
        for panel in panels {
            let canvas = panel.canvas
            canvas.bar.isHidden = canvas !== activeCanvas || countdown != nil
            canvas.update(selection: selection, countdown: countdown, full: draft?.mode == .fullScreen)
        }
        if drag == nil, let canvas = canvasAtPointer {
            canvas.updateCursor(at: SelectionGeometry.displayLocalPoint(
                fromAppKitGlobalPoint: NSEvent.mouseLocation, displayFrame: canvas.displayFrame
            ))
        }
    }

    // MARK: - Preflight and countdown

    func start() {
        guard let draft, !draft.checking, directoryPanel == nil, drag == nil,
              let selection, selection.valid else { return }
        draft.clearError()
        draft.checking = true
        let settings = draft.settings
        preparation = Task { [weak self] in
            guard let self, !Task.isCancelled else { return }
            guard permissions.isScreenRecordingGranted() else {
                return fail("请先开启屏幕录制权限。", repair: .permissions)
            }
            if settings.defaultCaptureMicrophone {
                if permissions.microphoneAuthorizationStatus() == .notDetermined {
                    setWaitingForMicrophone(true)
                    _ = await permissions.requestMicrophoneAccess()
                    guard !Task.isCancelled else { return }
                    setWaitingForMicrophone(false)
                }
                guard permissions.microphoneAuthorizationStatus() == .authorized else {
                    return fail("请开启麦克风权限，或关闭本次麦克风。", repair: .permissions)
                }
                draft.microphones = permissions.availableAudioInputDevices()
                let connected = draft.microphones.contains { device in
                    settings.preferredMicrophoneID.map { $0 == device.id } ?? device.isDefault
                }
                guard connected else {
                    return fail("麦克风已断开。请选择其他设备。", repair: .microphone)
                }
            }
            guard validatedTarget(selection) != nil else { return }
            do {
                try await Task.detached(priority: .userInitiated) {
                    try OutputPathManager.ensureDirectoryExists(at: settings.defaultOutputDirectoryURL)
                }.value
            } catch {
                guard !Task.isCancelled else { return }
                return fail(error.localizedDescription, repair: .directory)
            }
            guard !Task.isCancelled else { return }
            if settings.countdownEnabled {
                activatePrep()
                for remaining in (1...3).reversed() {
                    countdown = remaining
                    refresh()
                    do { try await Task.sleep(for: .seconds(1)) } catch { return }
                }
            }
            guard !Task.isCancelled, let start = onStart else { return }
            // Recheck liveness after filesystem I/O and countdown. Never broaden
            // a closed window into a region or a full-display capture.
            guard let target = validatedTarget(selection) else { return }
            hud.dock(on: selection.canvas.screen)
            let config = RecordingSessionConfig(
                target: target, fps: settings.recordingFPS,
                captureSystemAudio: settings.defaultCaptureSystemAudio,
                captureMicrophone: settings.defaultCaptureMicrophone,
                microphoneDeviceID: settings.preferredMicrophoneID,
                outputDirectory: settings.defaultOutputDirectoryURL,
                showCursor: settings.showCursorInRecording,
                showFloatingControlBar: settings.showFloatingControlBar,
                countdownEnabled: settings.countdownEnabled,
                excludedWindowIDs: excludedWindowIDs
            )
            preparation = nil
            dismissPrep()
            start(config)
        }
    }

    private func validatedTarget(_ selected: PrepSelection) -> CaptureTarget? {
        let canvas = selected.canvas
        guard NSScreen.screens.contains(where: {
            $0.recordingDisplayID == canvas.id && $0.frame == canvas.displayFrame
        }) else {
            fail("显示器已断开。请重新选择。", repair: .selection)
            return nil
        }
        if draft?.mode == .fullScreen {
            return .fullDisplay(displayID: canvas.id, frame: canvas.displayFrame)
        }
        if let candidate = selected.window {
            windows = ScreenSnapshotService().discoverVisibleWindows()
            guard let window = windows.first(where: {
                $0.windowID == candidate.windowID && $0.ownerPID == candidate.ownerPID
            }) else {
                selection = nil
                fail(RecordingError.targetUnavailable.localizedDescription, repair: .selection)
                return nil
            }
            return .window(windowID: window.windowID, displayID: canvas.id,
                           frame: window.frame, ownerName: window.ownerName)
        }
        return .region(displayID: canvas.id, rectInDisplayPoints: selected.rect)
    }

    private func fail(_ message: String, repair: RecordingPrepDraft.Repair) {
        preparation = nil
        countdown = nil
        draft?.checking = false
        draft?.message = message
        draft?.repair = repair
        refresh()
    }
}

private extension NSScreen {
    var recordingDisplayID: CGDirectDisplayID? {
        (deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value
    }
}

private struct PrepDrag {
    let start: CGPoint
    let before: PrepSelection?
    let handle: SelectionHandle?
    var moved = false
}

@MainActor
private struct PrepSelection {
    let canvas: PrepCanvas
    let rect: CGRect
    let window: WindowCandidate?
    var locked: Bool
    var valid: Bool {
        let size = window?.frame.size ?? rect.size
        return size.width >= 8 && size.height >= 8
    }

    init(canvas: PrepCanvas, window: WindowCandidate) {
        self.canvas = canvas
        self.window = window
        let local = SelectionGeometry.displayLocalRect(
            fromAppKitGlobalRect: window.frame, displayFrame: canvas.displayFrame
        )
        rect = SelectionGeometry.clampedRect(local, to: canvas.bounds)
        locked = false
    }

    init(canvas: PrepCanvas, rect: CGRect) {
        self.canvas = canvas
        self.rect = rect
        window = nil
        locked = true
    }

    func handle(at point: CGPoint) -> SelectionHandle? {
        locked ? SelectionHandle.hitTest(point, in: rect) : nil
    }
}

@MainActor
private final class PrepPanel: NSPanel {
    static let overlayLevel = NSWindow.Level(rawValue: NSWindow.Level.statusBar.rawValue + 1)
    let canvas: PrepCanvas
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }

    init?(screen: NSScreen, draft: RecordingPrepDraft) {
        guard let id = screen.recordingDisplayID else { return nil }
        canvas = PrepCanvas(screen: screen, id: id, draft: draft)
        super.init(contentRect: screen.frame, styleMask: [.borderless],
                   backing: .buffered, defer: false)
        isReleasedWhenClosed = false
        animationBehavior = .none
        level = Self.overlayLevel
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        isOpaque = false
        backgroundColor = .clear
        hasShadow = false
        hidesOnDeactivate = false
        sharingType = .none
        acceptsMouseMovedEvents = true
        isMovable = false
        contentView = canvas
        setFrame(screen.frame, display: true)
        makeFirstResponder(canvas)
    }

    override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect { frameRect }

    override func sendEvent(_ event: NSEvent) {
        if event.type == .keyDown, event.keyCode == 53 {
            if !event.isARepeat { canvas.flow?.escape() }
            return
        }
        super.sendEvent(event)
    }
}
@MainActor
final class PrepBarRegions {
    var capsule = CGRect.zero
    var error = CGRect.zero
}

@MainActor
final class PrepBarHost: NSHostingView<RecordingPrepBarView> {
    // NSView.hitTest receives superview coordinates, as does PrepCanvas.overBar.
    func containsSurface(_ point: CGPoint) -> Bool {
        guard !isHidden, frame.contains(point) else { return false }
        let local = convert(point, from: superview)
        let regions = rootView.regions
        return regions.capsule.contains(local) || regions.error.contains(local)
    }

    override func hitTest(_ point: NSPoint) -> NSView? {
        containsSurface(point) ? super.hitTest(point) : nil
    }
}

@MainActor
final class PrepCanvas: NSView {
    let id: CGDirectDisplayID
    let screen: NSScreen
    let displayFrame: CGRect
    weak var flow: RecordingFlowController?
    let bar: PrepBarHost
    private var cutout: CGRect?
    private var anchors: [CGPoint] = []
    private var label = ""
    private var countdown: Int?
    private var full = false
    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { true }

    init(screen: NSScreen, id: CGDirectDisplayID, draft: RecordingPrepDraft) {
        self.screen = screen
        self.id = id
        displayFrame = screen.frame
        flow = draft.flow
        bar = PrepBarHost(rootView: RecordingPrepBarView(
            draft: draft, screenWidth: screen.frame.width, regions: PrepBarRegions()
        ))
        bar.sizingOptions = []
        super.init(frame: CGRect(origin: .zero, size: screen.frame.size))
        bar.translatesAutoresizingMaskIntoConstraints = false
        addSubview(bar)
        NSLayoutConstraint.activate([
            bar.widthAnchor.constraint(equalToConstant: min(984, screen.frame.width - 24)),
            bar.heightAnchor.constraint(equalToConstant: 112),
            bar.centerXAnchor.constraint(equalTo: centerXAnchor),
            bar.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -40)
        ])
        addTrackingArea(NSTrackingArea(
            rect: .zero, options: [.activeAlways, .inVisibleRect, .mouseMoved, .mouseEnteredAndExited, .cursorUpdate],
            owner: self
        ))
    }

    required init?(coder: NSCoder) { nil }

    func overBar(_ point: CGPoint) -> Bool { bar.containsSurface(point) }

    fileprivate func update(selection: PrepSelection?, countdown: Int?, full: Bool) {
        self.countdown = countdown
        self.full = full
        needsDisplay = true
        anchors = []
        label = ""
        cutout = nil
        guard let selection else { return }
        if let window = selection.window {
            // Draw the actual window across every intersected display. Only the
            // target display owns the readout and the independently resizable crop.
            cutout = SelectionGeometry.displayLocalRect(
                fromAppKitGlobalRect: window.frame, displayFrame: displayFrame
            )
        } else if selection.canvas === self {
            cutout = selection.rect
        }
        guard selection.canvas === self else { return }
        if selection.locked && !full { anchors = SelectionHandle.anchors(selection.rect).map(\.1) }
        let size = selection.window?.frame.size ?? selection.rect.size
        let prefix = selection.window.map { "\($0.ownerName) · " } ?? ""
        label = "\(prefix)\(Int(size.width.rounded())) × \(Int(size.height.rounded()))"
    }

    private func location(_ event: NSEvent) -> CGPoint {
        convert(event.locationInWindow, from: nil)
    }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func mouseEntered(with event: NSEvent) { mouseMoved(with: event) }

    override func keyDown(with event: NSEvent) {
        let delta: CGSize
        switch event.keyCode {
        case 123: delta = CGSize(width: -1, height: 0)
        case 124: delta = CGSize(width: 1, height: 0)
        case 125: delta = CGSize(width: 0, height: 1)
        case 126: delta = CGSize(width: 0, height: -1)
        case 36, 76:
            if !event.isARepeat { flow?.start() }
            return
        default: return super.keyDown(with: event)
        }
        if flow?.nudge(delta, on: self) != true { super.keyDown(with: event) }
    }

    func cursor(at point: CGPoint, resizing: SelectionHandle?, dragging: Bool) -> NSCursor {
        if full || countdown != nil { return .arrow }
        if let resizing { return resizing.resizeCursor }
        if dragging { return .crosshair }
        if overBar(point) || flow?.isInteractive != true { return .arrow }
        return flow?.hoverHandle(on: self, at: point)?.resizeCursor ?? .crosshair
    }

    func updateCursor(at point: CGPoint) {
        cursor(at: point, resizing: flow?.activeResizeHandle, dragging: flow?.isDragging == true).set()
    }

    override func resetCursorRects() {
        guard let window else { return }
        let point = convert(window.mouseLocationOutsideOfEventStream, from: nil)
        if bounds.contains(point) { updateCursor(at: point) }
    }

    override func cursorUpdate(with event: NSEvent) { updateCursor(at: location(event)) }

    override func mouseMoved(with event: NSEvent) {
        let point = location(event)
        if !overBar(point) { flow?.hover(on: self, at: point) }
        updateCursor(at: point)
    }

    override func mouseDown(with event: NSEvent) {
        let point = location(event)
        flow?.press(on: self, at: point)
        updateCursor(at: point)
    }

    override func mouseDragged(with event: NSEvent) {
        let point = location(event)
        flow?.move(on: self, to: point)
        updateCursor(at: point)
    }

    override func mouseUp(with event: NSEvent) {
        let point = location(event)
        flow?.release(on: self, at: point)
        updateCursor(at: point)
    }

    override func draw(_ dirtyRect: NSRect) {
        NSColor.clear.setFill()
        dirtyRect.fill(using: .copy)
        if let countdown {
            NSColor.black.withAlphaComponent(0.33).setFill()
            bounds.fill()
            if !label.isEmpty, let target = cutout?.intersection(bounds), !target.isEmpty {
                let number = styledText(String(countdown), size: 82)
                let safe = bounds.insetBy(dx: 64, dy: 64)
                let center = CGPoint(
                    x: min(max(target.midX, safe.minX), safe.maxX),
                    y: min(max(target.midY, safe.minY), safe.maxY)
                )
                SnapCatTokens.readoutSurfaceNS.setFill()
                NSBezierPath(ovalIn: CGRect(x: center.x - 60, y: center.y - 60, width: 120, height: 120)).fill()
                number.draw(at: CGPoint(x: center.x - number.size().width / 2, y: center.y - number.size().height / 2))
            }
            return
        }
        let mask = NSBezierPath(rect: bounds)
        mask.windingRule = .evenOdd
        if let cutout { mask.appendRect(cutout) }
        SnapCatTokens.selectionScrimNS.setFill()
        mask.fill()
        guard let cutout, !cutout.isEmpty, cutout.intersects(bounds) else { return }
        // Retain a hit-testable surface even inside the transparent selection.
        NSColor.black.withAlphaComponent(0.005).setFill()
        cutout.fill()
        SnapCatTokens.viewfinderBlueNS.setStroke()
        let outline = NSBezierPath(rect: full ? cutout.insetBy(dx: 0.5, dy: 0.5) : cutout)
        outline.lineWidth = 1
        outline.stroke()
        NSColor.white.setFill()
        for point in anchors {
            let rect = CGRect(x: point.x - 4, y: point.y - 4, width: 8, height: 8)
            let anchor = NSBezierPath(roundedRect: rect, xRadius: 2, yRadius: 2)
            anchor.lineWidth = 1.5
            anchor.fill()
            anchor.stroke()
        }
        if !label.isEmpty { drawReadout(at: cutout) }
    }

    private func styledText(_ value: String, size: CGFloat) -> NSAttributedString {
        NSAttributedString(string: value, attributes: [
            .foregroundColor: NSColor.white,
            .font: NSFont.monospacedDigitSystemFont(ofSize: size, weight: .semibold)
        ])
    }

    private func drawReadout(at rect: CGRect) {
        let text = styledText(label, size: 13)
        let width = min(bounds.width - 16, ceil(text.size().width) + 18)
        let badge = CGRect(
            x: max(8, min(rect.minX, bounds.width - width - 8)),
            y: rect.minY >= 45 ? rect.minY - 37 : max(8, rect.minY + 11),
            width: width, height: 26
        )
        SnapCatTokens.readoutSurfaceNS.setFill()
        NSBezierPath(roundedRect: badge, xRadius: 6, yRadius: 6).fill()
        text.draw(in: badge.insetBy(dx: 9, dy: (26 - text.size().height) / 2))
    }
}
