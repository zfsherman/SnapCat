import CoreGraphics
import Foundation

/// Display-point outline shared by the renderer, bounds and picking.
struct ArrowOutline {
    let wingLeft: CGPoint
    let wingRight: CGPoint
    let path: CGMutablePath

    init?(_ item: AnnotationItem) {
        let start = item.startPoint
        let end = item.endPoint
        let dx = end.x - start.x
        let dy = end.y - start.y
        let length = hypot(dx, dy)
        guard length > 0 else { return nil }

        let ux = dx / length
        let uy = dy / length
        let nx = -uy
        let ny = ux

        let strokeW = item.sizePreset.strokeWidth
        let headLength = min(length * 0.55, max(strokeW * 5.0, 14))
        let headHalfWidth = headLength * 0.42
        let neckOffset = headLength * 0.78
        let neckHalfWidth = min(headHalfWidth * 0.55, max(strokeW * 1.15, 2.5))
        let tailHalfWidth = max(strokeW * 0.35, 0.8)

        let neckCenter = CGPoint(x: end.x - ux * neckOffset, y: end.y - uy * neckOffset)
        let wingBaseCenter = CGPoint(x: end.x - ux * headLength, y: end.y - uy * headLength)

        let tailLeft = CGPoint(x: start.x + nx * tailHalfWidth, y: start.y + ny * tailHalfWidth)
        let tailRight = CGPoint(x: start.x - nx * tailHalfWidth, y: start.y - ny * tailHalfWidth)
        let neckLeft = CGPoint(x: neckCenter.x + nx * neckHalfWidth, y: neckCenter.y + ny * neckHalfWidth)
        let neckRight = CGPoint(x: neckCenter.x - nx * neckHalfWidth, y: neckCenter.y - ny * neckHalfWidth)
        wingLeft = CGPoint(x: wingBaseCenter.x + nx * headHalfWidth, y: wingBaseCenter.y + ny * headHalfWidth)
        wingRight = CGPoint(x: wingBaseCenter.x - nx * headHalfWidth, y: wingBaseCenter.y - ny * headHalfWidth)

        let tailAngle = atan2(ny, nx)
        path = CGMutablePath()
        path.move(to: tailLeft)
        path.addLine(to: neckLeft)
        path.addLine(to: wingLeft)
        path.addLine(to: end)
        path.addLine(to: wingRight)
        path.addLine(to: neckRight)
        path.addLine(to: tailRight)
        path.addArc(
            center: start,
            radius: tailHalfWidth,
            startAngle: tailAngle + .pi,
            endAngle: tailAngle,
            clockwise: true
        )
        path.closeSubpath()
    }
}

public enum AnnotationGeometry {
    public static func visualBounds(for item: AnnotationItem) -> CGRect {
        switch item.tool {
        case .arrow:
            guard let head = ArrowOutline(item) else { return item.boundingRect }
            return enclosing([item.startPoint, item.endPoint, head.wingLeft, head.wingRight])
        case .brush:
            guard let first = item.points.first else { return item.boundingRect }
            if item.points.count == 1 {
                let r = item.sizePreset.strokeWidth / 2
                return CGRect(origin: first, size: .zero).insetBy(dx: -r, dy: -r)
            }
            return enclosing(item.points)
        case .stepNumber:
            let r = item.sizePreset.stepRadius
            return CGRect(origin: item.startPoint, size: .zero).insetBy(dx: -r, dy: -r)
        case .text:
            return AnnotationRenderer.textBounds(for: item)
        default:
            return item.boundingRect
        }
    }

    private static func enclosing(_ points: [CGPoint]) -> CGRect {
        points.reduce(CGRect.null) { $0.union(CGRect(origin: $1, size: .zero)) }
    }

    public static func hitTest(point: CGPoint, in items: [AnnotationItem]) -> AnnotationItem? {
        items.reversed().first { $0.tool.isSelectable && contains(point, in: $0) }
    }

    public static func contains(_ p: CGPoint, in item: AnnotationItem) -> Bool {
        let tolerance = max(8, item.sizePreset.strokeWidth / 2 + 5)
        let rect = item.boundingRect
        switch item.tool {
        case .rectangle:
            let dx = abs(p.x - rect.midX) - rect.width / 2
            let dy = abs(p.y - rect.midY) - rect.height / 2
            return abs(max(dx, dy)) <= 8
        case .ellipse:
            guard abs(p.x - rect.midX) <= rect.width / 2 + tolerance,
                  abs(p.y - rect.midY) <= rect.height / 2 + tolerance else { return false }
            return ellipseDistance(p, rect) <= tolerance + 0.0001
        case .arrow:
            if distance(p, from: item.startPoint, to: item.endPoint) <= tolerance { return true }
            guard let head = ArrowOutline(item) else { return false }
            let triangle = CGMutablePath()
            triangle.move(to: item.endPoint)
            triangle.addLine(to: head.wingLeft)
            triangle.addLine(to: head.wingRight)
            triangle.closeSubpath()
            return triangle.contains(p)
        case .brush:
            let points = item.points.isEmpty ? [item.startPoint, item.endPoint] : item.points
            if points.count == 1 { return distance(p, from: points[0], to: points[0]) <= tolerance }
            return zip(points, points.dropFirst()).contains { distance(p, from: $0, to: $1) <= tolerance }
        case .text:
            return visualBounds(for: item).insetBy(dx: -4, dy: -4).contains(p)
        case .stepNumber:
            return hypot(p.x - item.startPoint.x, p.y - item.startPoint.y) <= item.sizePreset.stepRadius + 4
        case .mosaic, .blur:
            return false
        }
    }

    private static func distance(_ p: CGPoint, from a: CGPoint, to b: CGPoint) -> CGFloat {
        let dx = b.x - a.x, dy = b.y - a.y
        let x = p.x - a.x, y = p.y - a.y
        let square = dx * dx + dy * dy
        guard square > 0 else { return hypot(x, y) }
        let t = min(1, max(0, (x * dx + y * dy) / square))
        return hypot(x - t * dx, y - t * dy)
    }

    /// Project onto the ellipse normal in the nearest quadrant. Solving for the
    /// angle keeps the hit band in points even on very eccentric ellipses.
    private static func ellipseDistance(_ p: CGPoint, _ rect: CGRect) -> CGFloat {
        let a = rect.width / 2, b = rect.height / 2
        let x = abs(p.x - rect.midX), y = abs(p.y - rect.midY)
        if a == b { return abs(hypot(x, y) - a) }
        var low: CGFloat = 0, high = CGFloat.pi / 2
        for _ in 0..<28 {
            let angle = (low + high) / 2
            let s = sin(angle), c = cos(angle)
            if a * x * s - b * y * c + (b * b - a * a) * c * s > 0 {
                high = angle
            } else {
                low = angle
            }
        }
        return hypot(x - a * cos(low), y - b * sin(low))
    }

    public static func translated(_ item: AnnotationItem, by delta: CGSize) -> AnnotationItem {
        guard item.tool.isSelectable, delta.width.isFinite, delta.height.isFinite else { return item }
        return mapped(item) { CGPoint(x: $0.x + delta.width, y: $0.y + delta.height) }
    }

    private static func mapped(_ item: AnnotationItem, _ transform: (CGPoint) -> CGPoint) -> AnnotationItem {
        var copy = item
        copy.startPoint = transform(item.startPoint)
        copy.endPoint = transform(item.endPoint)
        copy.points = item.points.map(transform)
        return copy
    }

    private static func minimumTextWidth(_ item: AnnotationItem) -> CGFloat {
        max(48, item.effectiveFontSize * 2)
    }

    public static func textWrapWidth(_ item: AnnotationItem) -> CGFloat {
        let requested = item.endPoint.x - item.startPoint.x
        return requested > 0 ? max(1, requested) : minimumTextWidth(item)
    }

    public static func clampedTextLayout(_ item: AnnotationItem, in innerRect: CGRect) -> AnnotationItem {
        guard item.tool == .text else { return item }
        var copy = item
        let minimum = minimumTextWidth(item)
        let lastY = max(innerRect.minY, innerRect.maxY - item.effectiveFontSize * 1.5)
        copy.startPoint.y = min(max(item.startPoint.y, innerRect.minY), lastY)
        if innerRect.width < minimum {
            copy.startPoint.x = innerRect.minX
            copy.endPoint.x = max(innerRect.minX + 1, innerRect.maxX)
        } else {
            copy.startPoint.x = min(max(item.startPoint.x, innerRect.minX), innerRect.maxX - minimum)
            let right = item.endPoint.x > item.startPoint.x ? item.endPoint.x : innerRect.maxX
            copy.endPoint.x = min(max(right, copy.startPoint.x + minimum), innerRect.maxX)
        }
        return copy
    }

    public static func clampedTextResize(
        _ item: AnnotationItem, handle: SelectionHandle, delta: CGSize, in innerRect: CGRect
    ) -> AnnotationItem {
        guard item.tool == .text, handle == .left || handle == .right else { return item }
        let basis = clampedTextLayout(item, in: innerRect)
        let changed = resized(basis, handle: handle, delta: delta)
        return clampedTextLayout(changed, in: innerRect)
    }

    public static func resized(
        _ item: AnnotationItem, handle: SelectionHandle, delta: CGSize, minSize: CGFloat = 12
    ) -> AnnotationItem {
        guard delta.width.isFinite, delta.height.isFinite, minSize.isFinite, delta != .zero else { return item }
        var copy = item
        switch item.tool {
        case .text:
            guard delta.width != 0 else { return item }
            let minimum = minimumTextWidth(item)
            let right = max(item.startPoint.x + minimum, item.endPoint.x)
            if handle == .left {
                copy.startPoint.x = min(item.startPoint.x + delta.width, right - minimum)
                copy.endPoint.x = right
            } else if handle == .right {
                copy.endPoint.x = max(item.startPoint.x + minimum, right + delta.width)
            }
            return copy
        case .brush:
            guard item.points.count > 1,
                  [.topLeft, .topRight, .bottomLeft, .bottomRight].contains(handle) else { return item }
        case .rectangle, .ellipse: break
        default: return item
        }
        let original = visualBounds(for: item)
        let target = SelectionGeometry.resizedRect(
            from: original, handle: handle, delta: delta, bounds: .infinite,
            minimumSize: CGSize(width: minSize, height: minSize)
        )
        if item.tool != .brush {
            let width = max(minSize, target.width), height = max(minSize, target.height)
            if target == original && width == original.width && height == original.height { return item }
            copy.startPoint = target.origin
            copy.endPoint = CGPoint(x: target.minX + width, y: target.minY + height)
            return copy
        }
        return mapped(item) { p in
            CGPoint(
                x: original.width < 0.001 ? p.x : target.minX + (p.x - original.minX) * target.width / original.width,
                y: original.height < 0.001 ? p.y : target.minY + (p.y - original.minY) * target.height / original.height
            )
        }
    }

    public static func movedArrowEndpoint(_ item: AnnotationItem, isStart: Bool, to point: CGPoint) -> AnnotationItem {
        let fixed = isStart ? item.endPoint : item.startPoint
        guard item.tool == .arrow, point.x.isFinite, point.y.isFinite,
              hypot(fixed.x - point.x, fixed.y - point.y) >= 1 else { return item }
        var copy = item
        if isStart { copy.startPoint = point } else { copy.endPoint = point }
        return copy
    }
}
