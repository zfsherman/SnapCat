import AppKit
import SnapCatCore

final class ScreenshotCanvasView: NSView {
    private enum Phase {
        case selection
        case annotating
        case textEditing(InlineTextView, AnnotationItem, original: AnnotationItem?)
    }

    private enum Drag {
        case select(CGPoint, snapped: CGRect?)
        case adjust(CGPoint, original: CGRect, handle: SelectionHandle?)
        case draw
        case edit(CGPoint, original: AnnotationItem, operation: Edit)
    }

    private enum Edit {
        case move
        case resize(SelectionHandle, bounds: CGRect)
        case endpoint(isStart: Bool)

        @MainActor var resizeCursor: NSCursor? {
            if case .resize(let handle, _) = self { return handle.resizeCursor }
            return nil
        }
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
    private var selectedAnnotationID: UUID?
    private var selectedAnnotation: AnnotationItem? {
        guard let id = selectedAnnotationID, let item = document.item(withID: id), item.tool.isSelectable else {
            return nil
        }
        return item
    }
    private var activeDraftItem: AnnotationItem?
    private var beforeSingleClick: AnnotationDocument?
    private var preview: CGImage?
    private let toolbar = AnnotationToolbarView()
    private let loupe = MagnifierLoupeView()
    private var failure: NSView?
    private var activeRedactionPreview: CGImage?
    private var brushCursors: [AnnotationSizePreset: NSCursor] = [:]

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
        toolbar.dismissFontList()
        endText(commit: false)
        phase = .selection
        selection = nil
        hover = nil
        freeSelection = nil
        activeDraftItem = nil
        activeRedactionPreview = nil
        beforeSingleClick = nil
        drag = nil
        document.clear()
        selectedAnnotationID = nil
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
        selectAnnotation(selectedAnnotation)
    }

    private func selectAnnotation(_ item: AnnotationItem?) {
        selectedAnnotationID = item?.tool.isSelectable == true ? item?.id : nil
        toolbar.update(document: document, selected: selectedAnnotation)
        if let selection { toolbar.position(around: selection, in: bounds) }
        needsDisplay = true
    }

    @discardableResult
    func deselectAnnotation() -> Bool {
        guard selectedAnnotationID != nil else { return false }
        if case .edit = drag {
            drag = nil
            activeDraftItem = nil
            preview = nil
        }
        selectAnnotation(nil)
        refreshPointer()
        return true
    }

    func deleteSelectedAnnotation() -> Bool {
        guard readyForExport, let item = selectedAnnotation else { return false }
        document.remove(id: item.id)
        refreshDocument()
        refreshPointer()
        return true
    }

    private func performAction(_ action: AnnotationToolbarView.Action) {
        guard let selection, drag == nil else { return }
        if case .textEditing(let editor, var draft, let original) = phase {
            switch action {
            case .size, .fontSize, .color:
                if original == nil { toolbar.update(action, document: document) }
                draft.apply(action)
                toolbar.update(document: document, selected: draft)
                editor.applyStyle(to: &draft, in: selection, preserveLayout: original != nil)
                phase = .textEditing(editor, draft, original: original)
                if window?.firstResponder !== editor { window?.makeFirstResponder(editor) }
                return
            default: break
            }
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
        case .tool:
            beforeSingleClick = nil
            activeRedactionPreview = nil
            selectedAnnotationID = nil
            toolbar.update(action, document: document)
            toolbar.position(around: selection, in: bounds)
            needsDisplay = true
            refreshPointer()
        case .size, .fontSize, .color:
            if let item = selectedAnnotation {
                document.update(id: item.id) { draft in
                    draft.apply(action)
                    if case .fontSize = action {
                        draft = AnnotationGeometry.clampedTextLayout(draft, in: InlineTextView.contentRect(in: selection))
                    }
                }
                refreshDocument()
            } else {
                toolbar.update(action, document: document)
            }
            refreshPointer()
        }
    }

    func changeHistory(redo: Bool) {
        guard readyForExport else { return }
        let changed = redo ? document.redo() : document.undo()
        if changed != nil {
            refreshDocument()
            refreshPointer()
        }
    }

    func nudge(dx: CGFloat, dy: CGFloat) {
        guard let selection, readyForExport else { return }
        let delta = CGSize(width: dx, height: dy)
        if let item = selectedAnnotation {
            document.replace(id: item.id, with: AnnotationGeometry.translated(item, by: delta))
            refreshDocument()
            refreshPointer()
            return
        }
        let moved = SelectionGeometry.movedRect(selection, delta: delta, bounds: bounds)
        adjust(to: moved, dragging: false)
        refreshPointer()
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
        let global = Self.snapPoint(p, displayFrame: snapshot.frame)
        guard let window = SelectionGeometry.topmostWindow(
            at: global, in: candidates, excludingPID: ProcessInfo.processInfo.processIdentifier
        ) else { return nil }
        let rect = SelectionGeometry.displayLocalRect(fromAppKitGlobalRect: window.frame, displayFrame: snapshot.frame)
        return aligned(SelectionGeometry.clampedRect(rect, to: bounds))
    }

    static func snapPoint(_ p: CGPoint, displayFrame: CGRect) -> CGPoint {
        var global = SelectionGeometry.appKitGlobalPoint(fromDisplayLocalPoint: p, displayFrame: displayFrame)
        // The local top edge maps to the excluded maxY of an AppKit CGRect.
        if p.y == 0 { global.y = displayFrame.maxY.nextDown }
        return global
    }

    func track(globalPoint: CGPoint) {
        track(SelectionGeometry.displayLocalPoint(fromAppKitGlobalPoint: globalPoint, displayFrame: snapshot.frame))
    }

    private func brushCursor(for preset: AnnotationSizePreset) -> NSCursor {
        if let cursor = brushCursors[preset] { return cursor }
        let diameter = preset.redactionBrushDiameter
        let size = CGSize(width: diameter + 4, height: diameter + 4)
        let image = NSImage(size: size, flipped: false) { rect in
            let ring = NSBezierPath(ovalIn: rect.insetBy(dx: 2, dy: 2))
            NSColor.black.withAlphaComponent(0.8).setStroke()
            ring.lineWidth = 3
            ring.stroke()
            NSColor.white.setStroke()
            ring.lineWidth = 1
            ring.stroke()
            return true
        }
        let cursor = NSCursor(image: image, hotSpot: CGPoint(x: size.width / 2, y: size.height / 2))
        brushCursors[preset] = cursor
        return cursor
    }

    private enum Target {
        case annotation(AnnotationItem, Edit)
        case crop(SelectionHandle?)
        case draw(AnnotationTool)
        case outside
    }

    private func anchors(for item: AnnotationItem, bounds: CGRect? = nil) -> [(Edit, CGPoint)] {
        if item.tool == .arrow {
            return [(.endpoint(isStart: true), item.startPoint), (.endpoint(isStart: false), item.endPoint)]
        }
        let handles: [SelectionHandle]
        switch item.tool {
        case .rectangle, .ellipse: handles = SelectionHandle.allCases
        case .brush: handles = item.points.count > 1 ? [.topLeft, .topRight, .bottomLeft, .bottomRight] : []
        case .text: handles = [.left, .right]
        default: return []
        }
        let box = bounds ?? AnnotationGeometry.visualBounds(for: item)
        return SelectionHandle.anchors(box)
            .filter { handles.contains($0.0) }.map { (.resize($0.0, bounds: box), $0.1) }
    }

    private func selectedHandle(at p: CGPoint, in selection: CGRect) -> Edit? {
        guard let item = selectedAnnotation else { return nil }
        func distance(_ point: CGPoint) -> CGFloat { hypot(point.x - p.x, point.y - p.y) }
        let visible = anchors(for: item).filter { selection.insetBy(dx: -1, dy: -1).contains($0.1) }
        guard let nearest = visible.min(by: { distance($0.1) < distance($1.1) }),
              distance(nearest.1) <= 7 else { return nil }
        return nearest.0
    }

    enum CropHit: Equatable {
        case move
        case resize(SelectionHandle)
    }

    static func cropHit(
        at point: CGPoint, in selection: CGRect, flags: NSEvent.ModifierFlags, displayBounds: CGRect? = nil
    ) -> CropHit? {
        if flags.contains(.option), selection.contains(point) { return .move }
        if let handle = SelectionHandle.hitTest(
            point, in: selection, compactInterior: true, displayBounds: displayBounds
        ) { return .resize(handle) }
        return nil
    }

    /// Hover and mouse-down use the same priority. Only the outline of a selected
    /// frame is draggable, leaving hollow interiors available for drawing and picking.
    private func target(at p: CGPoint, flags: NSEvent.ModifierFlags) -> Target {
        guard let selection else { return .outside }
        if let item = selectedAnnotation, let edit = selectedHandle(at: p, in: selection) {
            return .annotation(item, edit)
        }
        switch Self.cropHit(at: p, in: selection, flags: flags, displayBounds: bounds) {
        case .move: return .crop(nil)
        case .resize(let handle): return .crop(handle)
        case nil: break
        }
        guard selection.contains(p) else { return .outside }
        if let tool = toolbar.tool, tool.isRedaction { return .draw(tool) }
        if let item = selectedAnnotation {
            if AnnotationGeometry.contains(p, in: item) { return .annotation(item, .move) }
            if item.tool == .ellipse || item.tool == .brush {
                let box = AnnotationGeometry.visualBounds(for: item)
                if box.insetBy(dx: -3, dy: -3).contains(p) && !box.insetBy(dx: 3, dy: 3).contains(p) {
                    return .annotation(item, .move)
                }
            }
        }
        if let hit = AnnotationGeometry.hitTest(point: p, in: document.items) { return .annotation(hit, .move) }
        if let tool = toolbar.tool { return .draw(tool) }
        return .crop(nil)
    }

    private func track(_ p: CGPoint, flags: NSEvent.ModifierFlags = NSEvent.modifierFlags) {
        if case .selection = phase, drag == nil {
            let next = controller?.canSnap(on: self) == true ? snapped(at: p) : nil
            if hover != next { hover = next; needsDisplay = true }
        }
        let obstacles = toolbar.obstacles + [failure?.frame].compactMap { $0 }
        let cursor: NSCursor
        var magnify = false
        switch drag {
        case .select:
            cursor = .crosshair
            magnify = true
        case .adjust(_, _, let handle):
            cursor = handle?.resizeCursor ?? .closedHand
            magnify = handle != nil
        case .edit(_, _, let operation):
            cursor = operation.resizeCursor ?? .closedHand
        case .draw:
            cursor = activeDraftItem?.tool.isRedaction == true ? brushCursor(for: toolbar.preset) : .crosshair
        case nil:
            if obstacles.contains(where: { $0.contains(p) }) {
                cursor = .arrow
            } else if case .textEditing(let editor, _, _) = phase {
                cursor = editor.frame.contains(p) ? .iBeam : .arrow
            } else {
                switch target(at: p, flags: flags) {
                case .annotation(_, let edit): cursor = edit.resizeCursor ?? .openHand
                case .crop(let handle): cursor = handle?.resizeCursor ?? .openHand
                case .draw(.text): cursor = .iBeam
                case .draw(.mosaic), .draw(.blur): cursor = brushCursor(for: toolbar.preset)
                case .draw: cursor = .crosshair
                case .outside:
                    cursor = .crosshair
                    magnify = true
                }
            }
        }
        if magnify {
            // The live size label moves with the drag and would flip the loupe at drag onset.
            loupe.follow(p, in: snapshot, avoiding: obstacles)
        } else {
            loupe.isHidden = true
        }
        cursor.set()
    }

    private func refreshPointer(flags: NSEvent.ModifierFlags = NSEvent.modifierFlags) {
        guard let window else { return }
        let p = convert(window.mouseLocationOutsideOfEventStream, from: nil)
        if bounds.contains(p) { track(p, flags: flags) }
    }

    override func flagsChanged(with event: NSEvent) { refreshPointer(flags: event.modifierFlags) }

    // The tracking area owns the dynamic cursor, including during an active drag.
    override func resetCursorRects() { refreshPointer() }

    override func mouseEntered(with event: NSEvent) { mouseMoved(with: event) }
    override func cursorUpdate(with event: NSEvent) { track(point(event), flags: event.modifierFlags) }

    override func mouseMoved(with event: NSEvent) {
        controller?.focus(self)
        track(point(event), flags: event.modifierFlags)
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
        toolbar.dismissFontList()
        if isEditingText { endText(commit: true); return }
        window?.makeFirstResponder(self)
        controller?.focus(self)
        clearFailure()
        if let selection {
            if event.clickCount == 2, selection.contains(p) {
                // Roll back the provisional first dot/badge before resolving the double click.
                if let beforeSingleClick, let first = document.items.last?.startPoint,
                   hypot(p.x - first.x, p.y - first.y) <= 6 {
                    document = beforeSingleClick
                    refreshDocument()
                }
                beforeSingleClick = nil
                if let hit = AnnotationGeometry.hitTest(point: p, in: document.items) {
                    if hit.tool == .text {
                        selectAnnotation(hit)
                        beginText(hit, in: selection)
                        return
                    }
                } else if case .annotation = target(at: p, flags: event.modifierFlags) {
                    // Fall through to keep selection, handle, or outline drag interaction.
                } else {
                    controller?.copySelection()
                    return
                }
            }
            beforeSingleClick = nil
            switch target(at: p, flags: event.modifierFlags) {
            case .annotation(let item, let edit):
                if selectedAnnotationID != item.id { selectAnnotation(item) }
                drag = .edit(p, original: item, operation: edit)
            case .crop(let handle):
                if selectedAnnotationID != nil { selectAnnotation(nil) }
                drag = .adjust(p, original: selection, handle: handle)
            case .draw(let tool):
                if selectedAnnotationID != nil { selectAnnotation(nil) }
                let item = AnnotationItem(
                    tool: tool, color: toolbar.color, sizePreset: toolbar.preset,
                    customFontSize: tool == .text ? toolbar.fontSize : nil,
                    startPoint: p, endPoint: p, points: tool.isContinuous ? [p] : [],
                    stepNumber: tool == .stepNumber ? document.nextStepNumber : nil
                )
                if tool == .text {
                    beginText(item, in: selection)
                    return
                }
                if tool.isRedaction {
                    activeRedactionPreview = nil
                    do {
                        // Normalize even the first crop to export's sRGB bitmap before filtering.
                        let base = try preview ?? renderSelection()
                        preview = base
                        activeRedactionPreview = try AnnotationRenderer().redactionPreview(
                            item, snapshot: base, scaleFactor: snapshot.scaleFactor
                        )
                    } catch {
                        // Keep the stroke in the document. Export must retry the filter or fail closed.
                        showFailure("无法预览标注，请重试。")
                    }
                }
                drag = .draw
                activeDraftItem = item
                needsDisplay = true
            case .outside:
                if selectedAnnotationID != nil { selectAnnotation(nil) }
                drag = .select(p, snapped: nil)
            }
        } else {
            let candidate = controller?.canSnap(on: self) == true ? snapped(at: p) : nil
            drag = .select(p, snapped: candidate)
        }
        track(p, flags: event.modifierFlags)
    }

    override func mouseDragged(with event: NSEvent) {
        let p = point(event)
        updateDrag(to: p)
        track(p, flags: event.modifierFlags)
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
        case .edit(let start, let original, let operation):
            let delta = CGSize(width: p.x - start.x, height: p.y - start.y)
            guard delta != .zero || activeDraftItem != nil else { return }
            if activeDraftItem == nil { preview = nil }
            switch operation {
            case .move:
                activeDraftItem = AnnotationGeometry.translated(original, by: delta)
            case .resize(let handle, let box):
                if original.tool == .text {
                    guard delta.width != 0, let selection else {
                        activeDraftItem = original
                        break
                    }
                    let inner = InlineTextView.contentRect(in: selection)
                    // Grip the visible line end, even when the saved wrap width is wider.
                    var basis = original
                    basis.endPoint.x = ceil(box.maxX)
                    let resized = AnnotationGeometry.clampedTextResize(basis, handle: handle, delta: delta, in: inner)
                    if handle == .left, resized.startPoint.x == original.startPoint.x {
                        // A blocked left grip must not shorten the saved wrap width.
                        activeDraftItem = AnnotationGeometry.clampedTextLayout(original, in: inner)
                    } else {
                        activeDraftItem = resized
                    }
                } else {
                    activeDraftItem = AnnotationGeometry.resized(original, handle: handle, delta: delta)
                }
            case .endpoint(let isStart):
                let anchor = isStart ? original.startPoint : original.endPoint
                let fixed = isStart ? original.endPoint : original.startPoint
                let next = CGPoint(x: anchor.x + delta.width, y: anchor.y + delta.height)
                if hypot(fixed.x - next.x, fixed.y - next.y) >= 1 {
                    activeDraftItem = AnnotationGeometry.movedArrowEndpoint(original, isStart: isStart, to: next)
                }
            }
            needsDisplay = true
        case .draw:
            guard let selection else { return }
            let end = CGPoint(x: min(max(selection.minX, p.x), selection.maxX),
                              y: min(max(selection.minY, p.y), selection.maxY))
            activeDraftItem?.endPoint = end
            if let last = activeDraftItem?.points.last, last != end {
                activeDraftItem?.points.append(end)
            }
            if let item = activeDraftItem, item.tool.isRedaction {
                // Adding a point only changes the previous end cap and the new quadratic segment.
                let tail = item.points.suffix(3).reduce(CGRect(origin: end, size: .zero)) {
                    $0.union(CGRect(origin: $1, size: .zero))
                }
                let margin = item.sizePreset.redactionBrushDiameter / 2 + 2
                setNeedsDisplay(tail.insetBy(dx: -margin, dy: -margin))
            } else {
                needsDisplay = true
            }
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
        case .adjust:
            // The toolbar may change docking edges on release, moving the readout.
            needsDisplay = true
        case .edit(_, let original, _):
            if let draft = activeDraftItem {
                activeDraftItem = nil
                document.replace(id: original.id, with: draft)
                refreshDocument()
            }
        case .draw:
            if let item = activeDraftItem, item.isDrawable {
                let previous = item.isSingleClick ? document : nil
                document.append(item)
                selectedAnnotationID = item.tool.isSelectable ? item.id : nil
                refreshDocument()
                beforeSingleClick = previous
            }
            activeDraftItem = nil
            activeRedactionPreview = nil
            needsDisplay = true
        }
        if let selection { toolbar.position(around: selection, in: bounds) }
        if bounds.contains(p) { track(p, flags: event.modifierFlags) } else { mouseExited(with: event) }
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
                if preview == nil, !document.items.isEmpty {
                    // Cache the base once per edit. The document remains untouched until commit.
                    let omitted = isEditingText || activeDraftItem != nil ? selectedAnnotationID : nil
                    if let omitted {
                        preview = try AnnotationRenderer().render(
                            baseImage: snapshot.image, cropRectInImagePixels: pixelRect(rect),
                            scaleFactor: snapshot.scaleFactor, items: document.items.filter { $0.id != omitted }
                        )
                    } else {
                        preview = try renderSelection()
                    }
                }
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
        if freeSelection == nil, !isEditingText, let selectedAnnotation {
            drawSelection(activeDraftItem ?? selectedAnnotation, in: rect, context: context)
        }
    }

    private func drawSelection(_ item: AnnotationItem, in crop: CGRect, context: CGContext) {
        guard item.tool.isSelectable else { return }
        context.saveGState()
        defer { context.restoreGState() }
        context.clip(to: crop.insetBy(dx: -5, dy: -5))
        let box = AnnotationGeometry.visualBounds(for: item)
        SnapCatTokens.viewfinderBlueNS.setStroke()
        NSColor.white.setFill()
        switch item.tool {
        case .stepNumber:
            let ring = NSBezierPath(ovalIn: box.insetBy(dx: -3, dy: -3))
            ring.lineWidth = 1.5
            ring.stroke()
        case .rectangle, .ellipse, .text, .brush:
            let frame = NSBezierPath(rect: box)
            if item.tool == .text || item.tool == .brush { frame.setLineDash([4, 3], count: 2, phase: 0) }
            frame.lineWidth = 1
            frame.stroke()
        case .arrow:
            context.setShadow(offset: .zero, blur: 2, color: NSColor.black.withAlphaComponent(0.3).cgColor)
        case .mosaic, .blur: return
        }
        let radius: CGFloat = item.tool == .arrow ? 4 : 3.5
        for (_, center) in anchors(for: item, bounds: box) {
            let rect = CGRect(origin: center, size: .zero).insetBy(dx: -radius, dy: -radius)
            let anchor = item.tool == .arrow ? NSBezierPath(ovalIn: rect)
                : NSBezierPath(roundedRect: rect, xRadius: 2, yRadius: 2)
            anchor.fill()
            anchor.lineWidth = 1
            anchor.stroke()
        }
    }

    private func drawFrame(_ rect: CGRect) {
        let pixel = 1 / snapshot.scaleFactor
        SnapCatTokens.viewfinderBlueNS.setStroke()
        let edge = NSBezierPath(rect: rect.insetBy(dx: pixel / 2, dy: pixel / 2))
        edge.lineWidth = pixel
        edge.stroke()
        NSColor.white.setFill()
        for (_, center) in SelectionGeometry.visibleHandleAnchors(for: rect, in: bounds) {
            let box = CGRect(x: center.x - 3.5, y: center.y - 3.5, width: 7, height: 7)
            let anchor = NSBezierPath(roundedRect: box, xRadius: 2, yRadius: 2)
            anchor.fill()
            anchor.lineWidth = 1
            anchor.stroke()
        }
        let (label, badge) = readout(for: rect)
        SnapCatTokens.readoutSurfaceNS.setFill()
        NSBezierPath(roundedRect: badge, xRadius: 6, yRadius: 6).fill()
        label.draw(at: CGPoint(x: badge.minX + 9, y: badge.midY - label.size().height / 2))
    }

    private func readout(for rect: CGRect) -> (label: NSAttributedString, frame: CGRect) {
        let pixels = pixelRect(rect)
        let label = NSAttributedString(
            string: "\(Int(pixels.width)) × \(Int(pixels.height))",
            attributes: [.font: NSFont.monospacedDigitSystemFont(ofSize: 13, weight: .semibold),
                         .foregroundColor: NSColor.white]
        )
        let width = ceil(label.size().width) + 18
        let badge = SelectionGeometry.readoutBadgeFrame(
            for: rect, badgeSize: CGSize(width: width, height: 26), displayBounds: bounds,
            obstacles: toolbar.isHidden ? [] : toolbar.obstacles
        )
        return (label, badge)
    }

    private func drawDraft(_ item: AnnotationItem, in rect: CGRect, context: CGContext) throws {
        let scale = snapshot.scaleFactor
        let crop = pixelRect(rect)
        if item.tool.isRedaction {
            guard let activeRedactionPreview else { throw ScreenshotError.renderFailed }
            // Stroke curves in output pixels, since Core Graphics flattens them at the path's scale.
            let mask = AnnotationRenderer().redactionMask(item, scaleFactor: scale, cropOrigin: crop.origin)
            context.saveGState()
            context.translateBy(x: rect.minX, y: rect.minY)
            context.scaleBy(x: 1 / scale, y: 1 / scale)
            context.addPath(mask)
            context.clip()
            context.drawUpright(activeRedactionPreview, in: CGRect(origin: .zero, size: crop.size))
            context.restoreGState()
            return
        }

        guard let base = preview ?? snapshot.image.cropping(to: crop) else { throw ScreenshotError.renderFailed }
        // Reuse the exact Core paths on just the affected tile, not the full screen or the history.
        let area = AnnotationGeometry.visualBounds(for: item).insetBy(dx: -22, dy: -22).intersection(rect)
        guard !area.isEmpty else { return }
        let tile = pixelRect(area)
        guard !tile.isEmpty else { return }
        let patch = try AnnotationRenderer().render(
            baseImage: base, cropRectInImagePixels: tile.offsetBy(dx: -crop.minX, dy: -crop.minY),
            scaleFactor: scale, items: [AnnotationGeometry.translated(item, by: CGSize(width: -rect.minX, height: -rect.minY))]
        )
        context.drawUpright(patch, in: SelectionGeometry.displayLocalRect(fromImagePixelRect: tile, scaleFactor: scale))
    }

    // MARK: - Inline text

    func dismissFontList() -> Bool { toolbar.dismissFontList() }

    /// The first click on an output button while typing commits only the text, even if
    /// AppKit moves first responder to the button before dispatching its action.
    func prepareForMouseDown(_ event: NSEvent) -> Bool {
        let p = point(event)
        if !toolbar.obstacles.contains(where: { $0.contains(p) }) { toolbar.dismissFontList() }
        guard isEditingText, toolbar.isOutputButton(at: p) else { return false }
        endText(commit: true)
        return true
    }

    private func beginText(_ item: AnnotationItem, in rect: CGRect) {
        let original = document.item(withID: item.id)
        var draft = item
        let editor = InlineTextView(frame: .zero)
        editor.isRichText = false
        editor.drawsBackground = false
        editor.isVerticallyResizable = false
        editor.isHorizontallyResizable = false
        editor.textContainer?.widthTracksTextView = false
        editor.textContainer?.heightTracksTextView = false
        editor.textContainer?.lineFragmentPadding = 0
        editor.insertionPointColor = SnapCatTokens.viewfinderBlueNS
        editor.string = item.text
        editor.applyStyle(to: &draft, in: rect, preserveLayout: original != nil)
        if original != nil {
            preview = nil
            needsDisplay = true
        }
        editor.allowsUndo = true
        editor.setAccessibilityLabel("标注文字")
        editor.onEnd = { [weak self] commit in self?.endText(commit: commit) }
        phase = .textEditing(editor, draft, original: original)
        loupe.isHidden = true
        addSubview(editor, positioned: .below, relativeTo: toolbar)
        window?.makeFirstResponder(editor)
    }

    func endText(commit: Bool) {
        guard case .textEditing(let editor, var item, let original) = phase else { return }
        phase = .annotating
        editor.onEnd = nil
        item.text = editor.string
        if !editor.isResigning && window?.firstResponder === editor { window?.makeFirstResponder(self) }
        editor.removeFromSuperview()
        if commit {
            let empty = item.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            if let original {
                // Layout corrections alone must leave both history stacks untouched.
                if item.text != original.text || item.color != original.color
                    || item.effectiveFontSize != original.effectiveFontSize {
                    if empty {
                        document.remove(id: original.id)
                    } else {
                        document.replace(id: original.id, with: item)
                    }
                }
            } else if !empty {
                document.append(item)
                selectedAnnotationID = item.id
            }
        }
        refreshDocument()
        refreshPointer()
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

    static func textInset(in selection: CGRect) -> CGSize {
        CGSize(width: min(6, selection.width / 4), height: min(4, selection.height / 4))
    }

    static func contentRect(in selection: CGRect) -> CGRect {
        let inset = textInset(in: selection)
        return selection.insetBy(dx: inset.width, dy: inset.height)
    }

    func applyStyle(to draft: inout AnnotationItem, in selection: CGRect, preserveLayout: Bool) {
        let inset = Self.textInset(in: selection)
        textContainerInset = inset
        if !preserveLayout { draft.endPoint = draft.startPoint }
        draft = AnnotationGeometry.clampedTextLayout(draft, in: Self.contentRect(in: selection))
        if !preserveLayout { draft.endPoint.y = draft.startPoint.y }
        let width = AnnotationGeometry.textWrapWidth(draft)
        setFrameOrigin(CGPoint(x: draft.startPoint.x - inset.width, y: draft.startPoint.y - inset.height))
        maxSize = CGSize(width: width + inset.width * 2, height: max(1, selection.maxY - frame.minY))
        textContainer?.containerSize = CGSize(width: width, height: .greatestFiniteMagnitude)
        let attributes = AnnotationRenderer.textAttributes(for: draft)
        font = attributes[.font] as? NSFont
        textColor = attributes[.foregroundColor] as? NSColor
        defaultParagraphStyle = attributes[.paragraphStyle] as? NSParagraphStyle
        if let storage = textStorage {
            storage.addAttributes(attributes, range: NSRange(location: 0, length: storage.length))
        }
        typingAttributes = attributes
        fitContent()
    }

    override func setMarkedText(_ string: Any, selectedRange: NSRange, replacementRange: NSRange) {
        super.setMarkedText(string, selectedRange: selectedRange, replacementRange: replacementRange)
        fitContent()
    }

    override func didChangeText() {
        super.didChangeText()
        fitContent()
    }

    private func fitContent() {
        guard let layoutManager, let textContainer, let font else { return }
        layoutManager.ensureLayout(for: textContainer)
        var height = max(layoutManager.extraLineFragmentRect.maxY, layoutManager.defaultLineHeight(for: font))
        let glyphs = layoutManager.glyphRange(for: textContainer)
        layoutManager.enumerateLineFragments(forGlyphRange: glyphs) { _, used, _, _, _ in
            height = max(height, used.maxY)
        }
        setFrameSize(CGSize(width: maxSize.width,
                            height: min(maxSize.height, ceil(height) + textContainerInset.height * 2)))
        needsDisplay = true
    }

    override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)
        let path = NSBezierPath(roundedRect: bounds.insetBy(dx: 1, dy: 1), xRadius: 4, yRadius: 4)
        path.setLineDash([4, 3], count: 2, phase: 0)
        NSColor.black.withAlphaComponent(0.5).setStroke()
        path.lineWidth = 2
        path.stroke()
        NSColor.white.withAlphaComponent(0.95).setStroke()
        path.lineWidth = 1
        path.stroke()
    }

    override func keyDown(with event: NSEvent) {
        if !hasMarkedText() {
            switch event.keyCode {
            case 36, 76:
                if event.modifierFlags.intersection([.shift, .option]).isEmpty {
                    onEnd?(true)
                } else {
                    insertNewline(nil)
                }
                return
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
    mutating func apply(_ action: AnnotationToolbarView.Action) {
        switch action {
        case .size(let value): sizePreset = value
        case .fontSize(let value): customFontSize = value
        case .color(let value): color = value
        default: break
        }
    }

    var isSingleClick: Bool {
        if tool == .stepNumber { return true }
        guard tool == .brush || tool.isRedaction else { return false }
        let extent = points.reduce(boundingRect) { $0.union(CGRect(origin: $1, size: .zero)) }
        return extent.width < 3 && extent.height < 3
    }

    var isDrawable: Bool {
        switch tool {
        case .stepNumber, .brush: true
        case .mosaic, .blur: !points.isEmpty || !boundingRect.isEmpty
        case .arrow: startPoint != endPoint
        case .text: !text.isEmpty
        default: !boundingRect.isEmpty
        }
    }
}

private extension AnnotationTool {
    var isContinuous: Bool { self == .brush || isRedaction }
    var isRedaction: Bool { self == .mosaic || self == .blur }
}

// Both overlays use display-local, top-left coordinates for drawing and hit testing.
extension SelectionHandle {
    @MainActor var resizeCursor: NSCursor {
        switch self {
        case .topLeft: .frameResize(position: .topLeft, directions: .all)
        case .top: .frameResize(position: .top, directions: .all)
        case .topRight: .frameResize(position: .topRight, directions: .all)
        case .right: .frameResize(position: .right, directions: .all)
        case .bottomRight: .frameResize(position: .bottomRight, directions: .all)
        case .bottom: .frameResize(position: .bottom, directions: .all)
        case .bottomLeft: .frameResize(position: .bottomLeft, directions: .all)
        case .left: .frameResize(position: .left, directions: .all)
        }
    }

    static func anchors(_ rect: CGRect) -> [(SelectionHandle, CGPoint)] {
        SelectionGeometry.handleAnchors(rect)
    }

    static func hitTest(
        _ point: CGPoint, in rect: CGRect, compactInterior: Bool = false, displayBounds: CGRect? = nil
    ) -> SelectionHandle? {
        SelectionGeometry.hitTestHandle(point, in: rect, compactInterior: compactInterior, displayBounds: displayBounds)
    }
}
