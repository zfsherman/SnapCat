import AppKit
import CoreImage
import SnapCatCore

final class ScreenshotCanvasView: NSView {
    private enum Phase {
        case selection
        case annotating
        case textEditing(InlineTextView, AnnotationItem)
    }

    private enum Drag {
        case select(CGPoint, snapped: CGRect?)
        case adjust(CGPoint, original: CGRect, handle: SelectionHandle?)
        case draw
    }

    let snapshot: DisplaySnapshot
    weak var controller: CaptureOverlayWindowController?
    private let candidates: [WindowCandidate]
    private var phase = Phase.selection
    private var drag: Drag?
    private var selection: CGRect?
    private var hover: CGRect?
    private var freeSelection: CGRect?
    private var document = AnnotationDocument()
    private var activeDraftItem: AnnotationItem?
    private var beforeSingleClick: AnnotationDocument?
    private var preview: CGImage?
    private let toolbar = AnnotationToolbarView()
    private let loupe = MagnifierLoupeView()
    private var failure: NSView?
    private lazy var filters: CIContext = {
        let space = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
        return CIContext(options: [.workingColorSpace: space, .outputColorSpace: space])
    }()

    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { true }
    override var isOpaque: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    var isEditingText: Bool {
        if case .textEditing = phase { return true }
        return false
    }
    var readyForExport: Bool { selection != nil && !isEditingText && drag == nil }

    init(snapshot: DisplaySnapshot, candidates: [WindowCandidate]) {
        self.snapshot = snapshot
        self.candidates = candidates
        super.init(frame: CGRect(origin: .zero, size: snapshot.frame.size))
        wantsLayer = true
        addSubview(loupe)
        addSubview(toolbar)
        toolbar.onAction = { [weak self] in self?.performAction($0) }
        addTrackingArea(NSTrackingArea(
            rect: .zero, options: [.activeAlways, .inVisibleRect, .mouseMoved, .mouseEnteredAndExited, .cursorUpdate],
            owner: self
        ))
    }

    required init?(coder: NSCoder) { nil }

    private func pixelRect(_ rect: CGRect) -> CGRect {
        SelectionGeometry.imagePixelRect(
            fromDisplayLocalRect: rect, scaleFactor: snapshot.scaleFactor,
            imageWidth: snapshot.image.width, imageHeight: snapshot.image.height
        )
    }

    private func aligned(_ rect: CGRect) -> CGRect {
        SelectionGeometry.displayLocalRect(fromImagePixelRect: pixelRect(rect), scaleFactor: snapshot.scaleFactor)
    }

    func renderSelection() throws -> CGImage {
        guard let selection else { throw ScreenshotError.invalidCropRect }
        return try AnnotationRenderer().render(
            baseImage: snapshot.image, cropRectInImagePixels: pixelRect(selection),
            scaleFactor: snapshot.scaleFactor, items: document.items
        )
    }

    func clearSelection() {
        endText(commit: false)
        phase = .selection
        selection = nil
        hover = nil
        freeSelection = nil
        activeDraftItem = nil
        beforeSingleClick = nil
        drag = nil
        document.clear()
        preview = nil
        toolbar.isHidden = true
        loupe.isHidden = true
        clearFailure()
        needsDisplay = true
    }

    private func refreshDocument() {
        beforeSingleClick = nil
        clearFailure()
        preview = nil
        toolbar.update(document: document)
        needsDisplay = true
    }

    private func performAction(_ action: AnnotationToolbarView.Action) {
        guard let selection, drag == nil else { return }
        if isEditingText {
            endText(commit: true)
            switch action {
            case .copy, .save: return
            default: break
            }
        }
        switch action {
        case .undo: changeHistory(redo: false)
        case .redo: changeHistory(redo: true)
        case .save: controller?.saveSelection()
        case .cancel: controller?.dismiss()
        case .copy: controller?.copySelection()
        case .tool, .size, .color:
            toolbar.update(action, document: document)
            toolbar.position(around: selection, in: bounds)
        }
    }

    func changeHistory(redo: Bool) {
        guard readyForExport else { return }
        let changed = redo ? document.redo() : document.undo()
        if changed != nil { refreshDocument() }
    }

    func nudge(dx: CGFloat, dy: CGFloat) {
        guard let selection, readyForExport else { return }
        let moved = SelectionGeometry.movedRect(selection, delta: CGSize(width: dx, height: dy), bounds: bounds)
        adjust(to: moved, dragging: false)
    }

    private func adjust(to rect: CGRect, dragging: Bool) {
        guard let original = selection else { return }
        let next = aligned(rect)
        if next != original {
            // Only the crop moves. Redactions and ink stay anchored to the frozen display.
            selection = next
            preview = nil
            needsDisplay = true
            clearFailure()
        }
        toolbar.position(around: next, in: bounds, dragging: dragging)
    }

    // MARK: - Display-local pointer tracking

    private func point(_ event: NSEvent) -> CGPoint {
        convert(event.locationInWindow, from: nil)
    }

    private func snapped(at p: CGPoint) -> CGRect? {
        let global = SelectionGeometry.appKitGlobalPoint(fromDisplayLocalPoint: p, displayFrame: snapshot.frame)
        guard let window = SelectionGeometry.topmostWindow(
            at: global, in: candidates, excludingPID: ProcessInfo.processInfo.processIdentifier
        ) else { return nil }
        let rect = SelectionGeometry.displayLocalRect(fromAppKitGlobalRect: window.frame, displayFrame: snapshot.frame)
        return aligned(SelectionGeometry.clampedRect(rect, to: bounds))
    }

    func track(globalPoint: CGPoint) {
        track(SelectionGeometry.displayLocalPoint(fromAppKitGlobalPoint: globalPoint, displayFrame: snapshot.frame))
    }

    private func track(_ p: CGPoint) {
        if case .selection = phase, drag == nil {
            let next = controller?.canSnap(on: self) == true ? snapped(at: p) : nil
            if hover != next { hover = next; needsDisplay = true }
        }
        let obstacles = toolbar.obstacles + [failure?.frame].compactMap { $0 }
        if isEditingText || (drag == nil && obstacles.contains(where: { $0.contains(p) })) {
            loupe.isHidden = true
            NSCursor.arrow.set()
        } else {
            loupe.follow(p, in: snapshot, avoiding: obstacles)
            NSCursor.crosshair.set()
        }
    }

    override func mouseEntered(with event: NSEvent) { mouseMoved(with: event) }
    override func cursorUpdate(with event: NSEvent) { track(point(event)) }

    override func mouseMoved(with event: NSEvent) {
        controller?.focus(self)
        track(point(event))
    }

    override func mouseExited(with event: NSEvent) {
        hidePointerOverlay()
    }

    func hidePointerOverlay() {
        loupe.isHidden = true
        if drag == nil, hover != nil { hover = nil; needsDisplay = true }
    }

    override func mouseDown(with event: NSEvent) {
        let p = point(event)
        if isEditingText { endText(commit: true); return }
        window?.makeFirstResponder(self)
        controller?.focus(self)
        clearFailure()
        if let selection {
            if event.clickCount == 2 && selection.contains(p) {
                // A double click must not leave a brush dot or a numbered badge in the export.
                if let beforeSingleClick {
                    document = beforeSingleClick
                    refreshDocument()
                }
                controller?.copySelection()
                return
            }
            beforeSingleClick = nil
            if let handle = handle(at: p, in: selection) {
                drag = .adjust(p, original: selection, handle: handle)
            } else if selection.contains(p) {
                if let tool = toolbar.tool, !event.modifierFlags.contains(.option) {
                    let item = AnnotationItem(
                        tool: tool, color: toolbar.color, sizePreset: toolbar.preset,
                        startPoint: p, endPoint: p, points: tool == .brush ? [p] : [],
                        stepNumber: tool == .stepNumber ? document.nextStepNumber : nil
                    )
                    if tool == .text {
                        beginText(item, in: selection)
                        return
                    }
                    drag = .draw
                    activeDraftItem = item
                    needsDisplay = true
                } else {
                    drag = .adjust(p, original: selection, handle: nil)
                }
            } else {
                drag = .select(p, snapped: nil)
            }
        } else {
            let candidate = controller?.canSnap(on: self) == true ? snapped(at: p) : nil
            drag = .select(p, snapped: candidate)
        }
        track(p)
    }

    override func mouseDragged(with event: NSEvent) {
        let p = point(event)
        updateDrag(to: p)
        track(p)
    }

    private func updateDrag(to p: CGPoint) {
        switch drag {
        case .select(let start, _):
            guard freeSelection != nil || hypot(p.x - start.x, p.y - start.y) >= 3 else { return }
            freeSelection = aligned(SelectionGeometry.normalizedRect(from: start, to: p, clampedTo: bounds))
            toolbar.isHidden = true
            needsDisplay = true
        case .adjust(let start, let original, let handle):
            let delta = CGSize(width: p.x - start.x, height: p.y - start.y)
            let rect = if let handle {
                SelectionGeometry.resizedRect(from: original, handle: handle, delta: delta, bounds: bounds)
            } else {
                SelectionGeometry.movedRect(original, delta: delta, bounds: bounds)
            }
            adjust(to: rect, dragging: true)
        case .draw:
            guard let selection else { return }
            let end = CGPoint(x: min(max(selection.minX, p.x), selection.maxX),
                              y: min(max(selection.minY, p.y), selection.maxY))
            activeDraftItem?.endPoint = end
            if activeDraftItem?.tool == .brush, activeDraftItem?.points.last != end {
                activeDraftItem?.points.append(end)
            }
            needsDisplay = true
        case nil: break
        }
    }

    override func mouseUp(with event: NSEvent) {
        guard let drag else { return }
        let p = point(event)
        updateDrag(to: p)
        self.drag = nil
        switch drag {
        case .select(_, let snapped):
            let rect = freeSelection ?? snapped
            freeSelection = nil
            if let rect, rect.width >= 8, rect.height >= 8 {
                controller?.select(self)
                selection = rect
                hover = nil
                phase = .annotating
                document.clear()
                refreshDocument()
            }
            needsDisplay = true
        case .adjust: break
        case .draw:
            if let item = activeDraftItem, item.isDrawable {
                let previous = document
                document.append(item)
                refreshDocument()
                if item.isSingleClick {
                    beforeSingleClick = previous
                }
            }
            activeDraftItem = nil
            needsDisplay = true
        }
        if let selection { toolbar.position(around: selection, in: bounds) }
        if bounds.contains(p) { track(p) } else { mouseExited(with: event) }
    }

    private func anchors(_ rect: CGRect) -> [(SelectionHandle, CGPoint)] {
        [
            (.topLeft, CGPoint(x: rect.minX, y: rect.minY)), (.top, CGPoint(x: rect.midX, y: rect.minY)),
            (.topRight, CGPoint(x: rect.maxX, y: rect.minY)), (.right, CGPoint(x: rect.maxX, y: rect.midY)),
            (.bottomRight, CGPoint(x: rect.maxX, y: rect.maxY)), (.bottom, CGPoint(x: rect.midX, y: rect.maxY)),
            (.bottomLeft, CGPoint(x: rect.minX, y: rect.maxY)), (.left, CGPoint(x: rect.minX, y: rect.midY))
        ]
    }

    private func handle(at p: CGPoint, in rect: CGRect) -> SelectionHandle? {
        anchors(rect).filter { abs($0.1.x - p.x) <= 8 && abs($0.1.y - p.y) <= 8 }
            .min { hypot($0.1.x - p.x, $0.1.y - p.y) < hypot($1.1.x - p.x, $1.1.y - p.y) }?.0
    }

    // MARK: - Compositing

    override func draw(_ dirtyRect: NSRect) {
        guard let context = NSGraphicsContext.current?.cgContext else { return }
        context.drawUpright(snapshot.image, in: bounds)
        let rect = freeSelection ?? selection ?? hover
        let mask = NSBezierPath(rect: bounds)
        mask.windingRule = .evenOdd
        if let rect { mask.appendRect(rect) }
        SnapCatTokens.selectionScrimNS.setFill()
        mask.fill()
        guard let rect, !rect.isEmpty else { return }
        if freeSelection == nil && selection != nil {
            context.saveGState()
            context.clip(to: rect)
            do {
                if preview == nil, !document.items.isEmpty { preview = try renderSelection() }
                if let preview { context.drawUpright(preview, in: rect) }
                if let item = activeDraftItem, item.isDrawable {
                    try drawDraft(item, in: rect, context: context)
                }
            } catch {
                if failure == nil {
                    DispatchQueue.main.async { [weak self] in self?.showFailure("无法预览标注，请重试。") }
                }
            }
            context.restoreGState()
        }
        drawFrame(rect)
    }

    private func drawFrame(_ rect: CGRect) {
        let pixel = 1 / snapshot.scaleFactor
        SnapCatTokens.viewfinderBlueNS.setStroke()
        let edge = NSBezierPath(rect: rect.insetBy(dx: pixel / 2, dy: pixel / 2))
        edge.lineWidth = pixel
        edge.stroke()
        NSColor.white.setFill()
        for (_, center) in anchors(rect) {
            let box = CGRect(x: center.x - 3.5, y: center.y - 3.5, width: 7, height: 7)
            let anchor = NSBezierPath(roundedRect: box, xRadius: 2, yRadius: 2)
            anchor.fill()
            anchor.lineWidth = 1
            anchor.stroke()
        }
        let pixels = pixelRect(rect)
        let label = NSAttributedString(
            string: "\(Int(pixels.width)) × \(Int(pixels.height))",
            attributes: [.font: NSFont.monospacedDigitSystemFont(ofSize: 13, weight: .semibold),
                         .foregroundColor: NSColor.white]
        )
        let width = ceil(label.size().width) + 18
        let x = min(bounds.maxX - width, rect.minX + (rect.minY < 37 ? 10 : 0))
        let y = rect.minY >= 37 ? rect.minY - 37 : rect.minY + 10
        let badge = CGRect(x: x, y: y, width: width, height: 26)
        SnapCatTokens.readoutSurfaceNS.setFill()
        NSBezierPath(roundedRect: badge, xRadius: 6, yRadius: 6).fill()
        label.draw(at: CGPoint(x: x + 9, y: badge.midY - label.size().height / 2))
    }

    private func drawDraft(_ item: AnnotationItem, in rect: CGRect, context: CGContext) throws {
        let scale = snapshot.scaleFactor
        let crop = pixelRect(rect)
        guard let base = preview ?? snapshot.image.cropping(to: crop) else { throw ScreenshotError.renderFailed }
        if item.tool == .mosaic || item.tool == .blur {
            // Use the composited selection (including earlier ink), matching Core's bottom-up CI extent.
            let box = item.boundingRect.intersection(rect)
            guard !box.isNull, !box.isEmpty else { return }
            let region = box.applying(CGAffineTransform(scaleX: scale, y: scale)).integral
            let extent = CGRect(x: region.minX - crop.minX, y: crop.maxY - region.maxY,
                                width: region.width, height: region.height)
            let input = CIImage(cgImage: base).clampedToExtent()
            let output = item.tool == .mosaic
                ? input.applyingFilter("CIPixellate", parameters: [
                    kCIInputScaleKey: item.sizePreset.mosaicCellSize * scale,
                    kCIInputCenterKey: CIVector(x: extent.midX, y: extent.midY)
                ])
                : input.applyingFilter("CIGaussianBlur", parameters: [kCIInputRadiusKey: item.sizePreset.blurRadius * scale])
            guard let patch = filters.createCGImage(output.cropped(to: extent), from: extent) else {
                throw ScreenshotError.renderFailed
            }
            context.drawUpright(patch, in: SelectionGeometry.displayLocalRect(fromImagePixelRect: region, scaleFactor: scale))
            return
        }

        // Reuse the exact Core paths on just the affected tile, not the full screen or the history.
        let area = item.points.reduce(item.boundingRect) { $0.union(CGRect(origin: $1, size: .zero)) }
        let tile = pixelRect(area.insetBy(dx: -22, dy: -22).intersection(rect))
        guard !tile.isEmpty else { return }
        let patch = try AnnotationRenderer().render(
            baseImage: base, cropRectInImagePixels: tile.offsetBy(dx: -crop.minX, dy: -crop.minY),
            scaleFactor: scale, items: [item.offset(-rect.minX, -rect.minY)]
        )
        context.drawUpright(patch, in: SelectionGeometry.displayLocalRect(fromImagePixelRect: tile, scaleFactor: scale))
    }

    // MARK: - Inline text

    /// The first click on an output button while typing commits only the text, even if
    /// AppKit moves first responder to the button before dispatching its action.
    func commitTextBeforeOutput(_ event: NSEvent) -> Bool {
        guard isEditingText, toolbar.isOutputButton(at: point(event)) else { return false }
        endText(commit: true)
        return true
    }

    private func beginText(_ item: AnnotationItem, in rect: CGRect) {
        var draft = item
        let size = item.sizePreset.fontSize
        let x = max(rect.minX, min(item.startPoint.x, rect.maxX - size * 2))
        let y = max(rect.minY, min(item.startPoint.y, rect.maxY - size * 1.5))
        draft.startPoint = CGPoint(x: x, y: y)
        draft.endPoint = CGPoint(x: rect.maxX, y: y)
        let editor = InlineTextView(frame: CGRect(x: x, y: y, width: rect.maxX - x, height: min(size * 1.5, rect.maxY - y)))
        editor.isRichText = false
        editor.drawsBackground = false
        editor.isVerticallyResizable = true
        editor.isHorizontallyResizable = false
        editor.maxSize = CGSize(width: rect.maxX - x, height: rect.maxY - y)
        editor.textContainer?.widthTracksTextView = true
        editor.textContainer?.lineFragmentPadding = 0
        editor.textContainerInset = .zero
        editor.font = .systemFont(ofSize: size, weight: .semibold)
        editor.textColor = NSColor(cgColor: item.color.cgColor)
        editor.insertionPointColor = SnapCatTokens.viewfinderBlueNS
        let paragraph = NSMutableParagraphStyle()
        paragraph.lineSpacing = size * 0.14
        editor.defaultParagraphStyle = paragraph
        editor.allowsUndo = true
        editor.setAccessibilityLabel("标注文字")
        editor.onEnd = { [weak self] commit in self?.endText(commit: commit) }
        phase = .textEditing(editor, draft)
        loupe.isHidden = true
        addSubview(editor, positioned: .below, relativeTo: toolbar)
        window?.makeFirstResponder(editor)
    }

    func endText(commit: Bool) {
        guard case .textEditing(let editor, var item) = phase else { return }
        phase = .annotating
        editor.onEnd = nil
        item.text = editor.string
        if !editor.isResigning && window?.firstResponder === editor { window?.makeFirstResponder(self) }
        editor.removeFromSuperview()
        if commit && !item.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            document.append(item)
            refreshDocument()
        }
    }

    // MARK: - Recoverable output errors

    private func clearFailure() {
        failure?.removeFromSuperview()
        failure = nil
    }

    func showFailure(_ message: String) {
        clearFailure()
        loupe.isHidden = true
        let label = NSTextField(wrappingLabelWithString: message)
        label.textColor = SnapCatTokens.primaryInkNS
        label.preferredMaxLayoutWidth = min(360, bounds.width * 0.5)
        let retry = NSButton(title: "重试复制", target: self, action: #selector(retryCopy))
        let save = NSButton(title: "保存 PNG", target: self, action: #selector(retrySave))
        let actions = FailureBanner(views: [label, retry, save])
        actions.spacing = 10
        actions.edgeInsets = NSEdgeInsets(top: 10, left: 14, bottom: 10, right: 14)
        actions.wantsLayer = true
        actions.layer?.cornerRadius = 10
        actions.layer?.borderWidth = 1
        addSubview(actions)
        actions.refreshColors()
        let size = actions.fittingSize
        let y = toolbar.frame.midY > bounds.midY ? 32 : bounds.maxY - size.height - 32
        actions.frame = CGRect(x: (bounds.width - size.width) / 2, y: y, width: size.width, height: size.height)
        failure = actions
        NSAccessibility.post(element: actions, notification: .announcementRequested, userInfo: [.announcement: message])
    }

    @objc private func retryCopy() { controller?.copySelection() }
    @objc private func retrySave() { controller?.saveSelection() }
}

private final class FailureBanner: NSStackView {
    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        refreshColors()
    }

    func refreshColors() {
        effectiveAppearance.performAsCurrentDrawingAppearance {
            layer?.backgroundColor = SnapCatTokens.surfaceNS.cgColor
            layer?.borderColor = SnapCatTokens.controlBorderNS.cgColor
        }
    }
}

private final class InlineTextView: NSTextView {
    var onEnd: ((Bool) -> Void)?
    private(set) var isResigning = false

    override func keyDown(with event: NSEvent) {
        if !hasMarkedText() {
            switch event.keyCode {
            case 36, 76: onEnd?(true); return
            case 53: onEnd?(false); return
            default: break
            }
        }
        super.keyDown(with: event)
    }

    override func resignFirstResponder() -> Bool {
        isResigning = true
        defer { isResigning = false }
        guard super.resignFirstResponder() else { return false }
        onEnd?(true)
        return true
    }
}

private extension AnnotationItem {
    var isSingleClick: Bool {
        if tool == .stepNumber { return true }
        guard tool == .brush else { return false }
        let extent = points.reduce(boundingRect) { $0.union(CGRect(origin: $1, size: .zero)) }
        return extent.width < 3 && extent.height < 3
    }

    var isDrawable: Bool {
        switch tool {
        case .stepNumber, .brush: true
        case .arrow: startPoint != endPoint
        case .text: !text.isEmpty
        default: !boundingRect.isEmpty
        }
    }

    func offset(_ dx: CGFloat, _ dy: CGFloat) -> AnnotationItem {
        let transform = CGAffineTransform(translationX: dx, y: dy)
        var copy = self
        copy.startPoint = startPoint.applying(transform)
        copy.endPoint = endPoint.applying(transform)
        copy.points = points.map { $0.applying(transform) }
        return copy
    }
}
