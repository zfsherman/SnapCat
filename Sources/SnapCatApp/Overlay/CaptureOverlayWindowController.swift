import AppKit
import SnapCatCore
import UniformTypeIdentifiers

@MainActor
public final class CaptureOverlayWindowController: ScreenshotFlowControlling {
    private var panels: [CapturePanel] = []
    private weak var selectedCanvas: ScreenshotCanvasView?
    private var saveDirectory = OutputPathManager.defaultDirectoryURL()
    private var savePanel: NSSavePanel?
    private var completion: (@MainActor (ScreenshotFlowOutcome) -> Void)?

    public init() {}

    public var isActive: Bool { completion != nil }

    static func activeDisplayIndex(at mouse: CGPoint, frames: [CGRect]) -> Int? {
        frames.firstIndex { $0.contains(mouse) } ?? frames.firstIndex {
            ($0.minX...$0.maxX).contains(mouse.x) && ($0.minY...$0.maxY).contains(mouse.y)
        }
    }

    public func present(
        snapshots: [DisplaySnapshot],
        windows: [WindowCandidate],
        defaultSaveDirectory: URL,
        onCompleted: @escaping @MainActor (ScreenshotFlowOutcome) -> Void
    ) {
        guard !isActive else { return }
        guard !snapshots.isEmpty else {
            onCompleted(.failed("没有可用的屏幕快照，请重试。"))
            return
        }

        saveDirectory = defaultSaveDirectory
        completion = onCompleted
        panels = snapshots.map { snapshot in
            let canvas = ScreenshotCanvasView(snapshot: snapshot, candidates: windows)
            canvas.controller = self
            return CapturePanel(canvas: canvas)
        }
        let mouse = NSEvent.mouseLocation
        let active = panels[Self.activeDisplayIndex(at: mouse, frames: panels.map(\.frame)) ?? 0]
        active.canvas?.track(globalPoint: mouse)
        NSApp.activate(ignoringOtherApps: true)
        for panel in panels {
            panel.orderFrontRegardless()
            panel.displayIfNeeded()
        }
        active.makeKeyAndOrderFront(nil)
    }

    public func dismiss() {
        finish(.cancelled)
    }

    private func finish(_ outcome: ScreenshotFlowOutcome) {
        guard let callback = completion else { return }
        completion = nil
        selectedCanvas = nil
        savePanel?.cancel(nil)
        savePanel = nil
        for panel in panels {
            panel.orderOut(nil)
            panel.contentView = nil
            panel.close()
        }
        panels.removeAll()
        NSCursor.arrow.set()
        callback(outcome)
    }

    func focus(_ canvas: ScreenshotCanvasView) {
        for panel in panels where panel.canvas !== canvas {
            panel.canvas?.hidePointerOverlay()
        }
        guard savePanel == nil, canvas.window?.isKeyWindow == false else { return }
        if selectedCanvas !== canvas, selectedCanvas?.isEditingText == true { return }
        canvas.window?.makeKey()
    }

    func canSnap(on canvas: ScreenshotCanvasView) -> Bool {
        selectedCanvas == nil || selectedCanvas === canvas
    }

    func select(_ canvas: ScreenshotCanvasView) {
        for panel in panels where panel.canvas !== canvas {
            panel.canvas?.clearSelection()
        }
        selectedCanvas = canvas
        focus(canvas)
    }

    fileprivate func handle(_ event: NSEvent, in panel: CapturePanel) -> Bool {
        guard isActive, savePanel == nil else { return false }
        if event.keyCode == 53, selectedCanvas?.dismissFontList() == true { return true }
        guard !(panel.firstResponder is NSTextView) else { return false }
        if event.keyCode == 53 {
            if selectedCanvas?.deselectAnnotation() != true { dismiss() }
            return true
        }
        guard let canvas = selectedCanvas else { return false }
        if event.modifierFlags.contains(.command), event.charactersIgnoringModifiers?.lowercased() == "z" {
            canvas.changeHistory(redo: event.modifierFlags.contains(.shift))
            return true
        }
        let step: CGFloat = event.modifierFlags.contains(.shift) ? 10 : 1
        switch event.keyCode {
        case 51, 117: return canvas.deleteSelectedAnnotation()
        case 36, 76: copySelection()
        case 123: canvas.nudge(dx: -step, dy: 0)
        case 124: canvas.nudge(dx: step, dy: 0)
        case 125: canvas.nudge(dx: 0, dy: step)
        case 126: canvas.nudge(dx: 0, dy: -step)
        default: return false
        }
        return true
    }

    func copySelection() {
        guard let canvas = selectedCanvas, canvas.readyForExport, savePanel == nil else { return }
        do {
            let image = try canvas.renderSelection()
            try ClipboardService.copyImage(image)
            finish(Self.autoSaveCopiedImage(image, in: saveDirectory))
        } catch {
            canvas.showFailure(error.localizedDescription)
        }
    }

    // The clipboard already holds the image. A disk failure must still close the overlay.
    static func autoSaveCopiedImage(
        _ image: CGImage,
        in directory: URL,
        now: Date = Date(),
        writePNG: (CGImage, URL) throws -> Void = { try AnnotationRenderer.writePNG($0, to: $1) }
    ) -> ScreenshotFlowOutcome {
        guard let url = try? OutputPathManager.reserveUniqueFileURL(
            in: directory, now: now, fileExtension: "png"
        ) else { return .copiedToClipboard }

        do {
            try writePNG(image, url)
            let attributes = try FileManager.default.attributesOfItem(atPath: url.path)
            guard let bytes = attributes[.size] as? NSNumber, bytes.int64Value > 0 else {
                throw ScreenshotError.saveFailed("无法读取有效文件大小。")
            }
            let size = PixelSize(width: image.width, height: image.height)
            return .copiedAndSaved(url, size, bytes.int64Value)
        } catch {
            try? FileManager.default.removeItem(at: url)
            return .copiedToClipboard
        }
    }

    func saveSelection() {
        guard let canvas = selectedCanvas, canvas.readyForExport, savePanel == nil else { return }
        let dialog = NSSavePanel()
        dialog.allowedContentTypes = [.png]
        dialog.canCreateDirectories = true
        // Keep Save As available even if the configured directory has gone offline.
        try? OutputPathManager.ensureDirectoryExists(at: saveDirectory)
        dialog.directoryURL = saveDirectory
        dialog.nameFieldStringValue = OutputPathManager.makeScreenshotFileURL(in: saveDirectory).lastPathComponent
        savePanel = dialog
        // System file and overwrite dialogs must stay above every frozen display.
        for panel in panels { panel.level = .normal }
        dialog.level = .modalPanel
        let response = dialog.runModal()
        guard savePanel === dialog else { return }
        savePanel = nil
        for panel in panels {
            panel.level = .screenSaver
            panel.orderFrontRegardless()
        }
        canvas.window?.makeKeyAndOrderFront(nil)
        guard response == .OK, let url = dialog.url else { return }

        do {
            let image = try canvas.renderSelection()
            try AnnotationRenderer.writePNG(image, to: url)
            let attributes = try FileManager.default.attributesOfItem(atPath: url.path)
            guard let bytes = attributes[.size] as? NSNumber else {
                throw ScreenshotError.saveFailed("无法读取文件大小。")
            }
            let size = PixelSize(width: image.width, height: image.height)
            finish(.savedToFile(url, size, bytes.int64Value))
        } catch {
            canvas.showFailure(error.localizedDescription)
        }
    }
}

private final class CapturePanel: NSPanel {
    var canvas: ScreenshotCanvasView? { contentView as? ScreenshotCanvasView }
    override var canBecomeKey: Bool { true }

    init(canvas: ScreenshotCanvasView) {
        let frame = canvas.snapshot.frame
        super.init(contentRect: frame, styleMask: [.borderless], backing: .buffered, defer: false)
        isReleasedWhenClosed = false
        hidesOnDeactivate = false
        hasShadow = false
        isMovable = false
        animationBehavior = .none
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        level = .screenSaver
        acceptsMouseMovedEvents = true
        contentView = canvas
        setFrame(frame, display: false)
        makeFirstResponder(canvas)
    }

    override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect {
        frameRect
    }

    override func sendEvent(_ event: NSEvent) {
        if event.type == .leftMouseDown, canvas?.prepareForMouseDown(event) == true { return }
        if event.type == .keyDown, canvas?.controller?.handle(event, in: self) == true { return }
        super.sendEvent(event)
    }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        if event.modifierFlags.contains(.command), event.charactersIgnoringModifiers?.lowercased() == "z",
           canvas?.controller?.handle(event, in: self) == true { return true }
        return super.performKeyEquivalent(with: event)
    }

    override func resignKey() {
        super.resignKey()
        canvas?.endText(commit: true)
    }
}
