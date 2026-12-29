import CoreGraphics
import Foundation

/// Pure value-type annotation stack with deterministic undo/redo and contiguous step numbering.
public struct AnnotationDocument: Sendable, Equatable {
    public private(set) var items: [AnnotationItem]
    public private(set) var redoStack: [AnnotationItem]

    public init(items: [AnnotationItem] = [], redoStack: [AnnotationItem] = []) {
        self.items = items
        self.redoStack = redoStack
    }

    public var canUndo: Bool {
        !items.isEmpty
    }

    public var canRedo: Bool {
        !redoStack.isEmpty
    }

    /// Always computed from the currently active `.stepNumber` items so undo/redo never skips a number.
    public var nextStepNumber: Int {
        (items.compactMap { $0.tool == .stepNumber ? $0.stepNumber : nil }.max() ?? 0) + 1
    }

    public mutating func append(_ item: AnnotationItem) {
        items.append(item)
        redoStack.removeAll()
    }

    /// Convenience helper that creates and appends a `.stepNumber` item with the next contiguous badge number.
    @discardableResult
    public mutating func appendStepNumber(
        at point: CGPoint,
        color: AnnotationColor = .red,
        sizePreset: AnnotationSizePreset = .medium
    ) -> AnnotationItem {
        let item = AnnotationItem(
            tool: .stepNumber,
            color: color,
            sizePreset: sizePreset,
            startPoint: point,
            endPoint: point,
            stepNumber: nextStepNumber
        )
        append(item)
        return item
    }

    public mutating func updateLast(_ item: AnnotationItem, clearsRedoStack: Bool = true) {
        guard !items.isEmpty else { return }
        guard items[items.count - 1] != item else { return }
        items[items.count - 1] = item
        if clearsRedoStack {
            redoStack.removeAll()
        }
    }

    public mutating func updateLast(
        clearsRedoStack: Bool = true,
        _ transform: (inout AnnotationItem) -> Void
    ) {
        guard !items.isEmpty else { return }
        let previous = items[items.count - 1]
        transform(&items[items.count - 1])
        if clearsRedoStack && items[items.count - 1] != previous {
            redoStack.removeAll()
        }
    }

    @discardableResult
    public mutating func undo() -> AnnotationItem? {
        guard let last = items.popLast() else { return nil }
        redoStack.append(last)
        return last
    }

    @discardableResult
    public mutating func redo() -> AnnotationItem? {
        guard let restored = redoStack.popLast() else { return nil }
        items.append(restored)
        return restored
    }

    public mutating func clear() {
        items.removeAll()
        redoStack.removeAll()
    }
}
