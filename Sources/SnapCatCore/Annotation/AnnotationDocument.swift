import CoreGraphics
import Foundation

/// Each operation changes one slot. Snapshot only that item and its z-order, sharing
/// unchanged stroke buffers across history entries via Swift value semantics.
public struct AnnotationDocument: Sendable, Equatable {
    private enum Snapshot: Sendable, Equatable {
        case insert(Int, AnnotationItem)
        case remove(Int, AnnotationItem)
        case replace(Int, AnnotationItem)

        var item: AnnotationItem {
            switch self {
            case .insert(_, let item), .remove(_, let item), .replace(_, let item): item
            }
        }

        func restore(in items: inout [AnnotationItem]) -> Snapshot {
            switch self {
            case .insert(let index, let item):
                items.insert(item, at: index)
                return .remove(index, item)
            case .remove(let index, _):
                return .insert(index, items.remove(at: index))
            case .replace(let index, let item):
                let previous = items[index]
                items[index] = item
                return .replace(index, previous)
            }
        }
    }

    public private(set) var items: [AnnotationItem]
    private var past: [Snapshot]
    private var future: [Snapshot]
    public var redoStack: [AnnotationItem] { future.map(\.item) }

    public init(items: [AnnotationItem] = [], redoStack: [AnnotationItem] = []) {
        self.items = items
        past = items.enumerated().map { .remove($0.offset, $0.element) }
        future = redoStack.enumerated().map { .insert(items.count + redoStack.count - 1 - $0.offset, $0.element) }
    }

    public var canUndo: Bool { !past.isEmpty }
    public var canRedo: Bool { !future.isEmpty }

    public var nextStepNumber: Int {
        (items.compactMap { $0.tool == .stepNumber ? $0.stepNumber : nil }.max() ?? 0) + 1
    }

    public func item(withID id: UUID) -> AnnotationItem? {
        items.first { $0.id == id }
    }

    private mutating func commit(_ change: Snapshot) {
        past.append(change.restore(in: &items))
        future.removeAll()
    }

    public mutating func append(_ item: AnnotationItem) {
        commit(.insert(items.count, item))
    }

    @discardableResult
    public mutating func update(id: UUID, _ transform: (inout AnnotationItem) -> Void) -> AnnotationItem? {
        guard let index = items.firstIndex(where: { $0.id == id }) else { return nil }
        var next = items[index]
        transform(&next)
        next.id = id
        if next != items[index] { commit(.replace(index, next)) }
        return next
    }

    @discardableResult
    public mutating func replace(id: UUID, with item: AnnotationItem) -> AnnotationItem? {
        update(id: id) { $0 = item }
    }

    @discardableResult
    public mutating func remove(id: UUID) -> AnnotationItem? {
        guard let index = items.firstIndex(where: { $0.id == id }) else { return nil }
        let removed = items[index]
        commit(.remove(index, removed))
        return removed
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

    /// Legacy draft refinement belongs to the previous append, without an extra undo step.
    public mutating func updateLast(_ item: AnnotationItem, clearsRedoStack: Bool = true) {
        guard let last = items.last, item != last else { return }
        items[items.count - 1] = item
        if clearsRedoStack { future.removeAll() }
    }

    public mutating func updateLast(
        clearsRedoStack: Bool = true,
        _ transform: (inout AnnotationItem) -> Void
    ) {
        guard var last = items.last else { return }
        transform(&last)
        updateLast(last, clearsRedoStack: clearsRedoStack)
    }

    @discardableResult
    public mutating func undo() -> AnnotationItem? {
        guard let snapshot = past.popLast() else { return nil }
        let inverse = snapshot.restore(in: &items)
        future.append(inverse)
        return inverse.item
    }

    @discardableResult
    public mutating func redo() -> AnnotationItem? {
        guard let snapshot = future.popLast() else { return nil }
        past.append(snapshot.restore(in: &items))
        return snapshot.item
    }

    public mutating func clear() {
        self = AnnotationDocument()
    }
}
