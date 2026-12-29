import CoreGraphics
import Foundation

public enum ToolbarEdge: String, Hashable, Sendable {
    case bottom
    case top
    case insideBottom
    case insideTop
}

public struct ToolbarPlacement: Hashable, Sendable {
    public var toolbarFrame: CGRect
    public var popoverFrame: CGRect?
    public var edge: ToolbarEdge

    public init(toolbarFrame: CGRect, popoverFrame: CGRect? = nil, edge: ToolbarEdge) {
        self.toolbarFrame = toolbarFrame
        self.popoverFrame = popoverFrame
        self.edge = edge
    }
}

/// Pure geometry, coordinate-conversion, snapping, magnifier-sampling, and toolbar-placement
/// utilities for SnapCat's screenshot and recording selection engines.
///
/// Coordinate conventions:
/// - **AppKit global**: origin at bottom-left of primary display, +Y up (points).
/// - **CoreGraphics global**: origin at top-left of primary display, +Y down (points).
/// - **Display-local**: origin at top-left of the target display, +Y down (points).
/// - **Image pixel**: origin at top-left of the frozen `CGImage`, +Y down (physical pixels).
public enum SelectionGeometry {

    // MARK: - CoreGraphics <-> AppKit Global Conversion

    public static func appKitRect(
        fromCGGlobalRect cgRect: CGRect,
        primaryDisplayHeight: CGFloat
    ) -> CGRect {
        let standardized = cgRect.standardized
        return CGRect(
            x: standardized.minX,
            y: primaryDisplayHeight - standardized.maxY,
            width: standardized.width,
            height: standardized.height
        )
    }

    public static func cgGlobalRect(
        fromAppKitRect appKitRect: CGRect,
        primaryDisplayHeight: CGFloat
    ) -> CGRect {
        let standardized = appKitRect.standardized
        return CGRect(
            x: standardized.minX,
            y: primaryDisplayHeight - standardized.maxY,
            width: standardized.width,
            height: standardized.height
        )
    }

    // MARK: - AppKit Global <-> Display-Local (Top-Left Origin)

    public static func displayLocalPoint(
        fromAppKitGlobalPoint globalPoint: CGPoint,
        displayFrame: CGRect
    ) -> CGPoint {
        CGPoint(
            x: globalPoint.x - displayFrame.minX,
            y: displayFrame.maxY - globalPoint.y
        )
    }

    public static func appKitGlobalPoint(
        fromDisplayLocalPoint localPoint: CGPoint,
        displayFrame: CGRect
    ) -> CGPoint {
        CGPoint(
            x: displayFrame.minX + localPoint.x,
            y: displayFrame.maxY - localPoint.y
        )
    }

    public static func displayLocalRect(
        fromAppKitGlobalRect globalRect: CGRect,
        displayFrame: CGRect
    ) -> CGRect {
        let standardized = globalRect.standardized
        return CGRect(
            x: standardized.minX - displayFrame.minX,
            y: displayFrame.maxY - standardized.maxY,
            width: standardized.width,
            height: standardized.height
        )
    }

    public static func appKitGlobalRect(
        fromDisplayLocalRect localRect: CGRect,
        displayFrame: CGRect
    ) -> CGRect {
        let standardized = localRect.standardized
        return CGRect(
            x: displayFrame.minX + standardized.minX,
            y: displayFrame.maxY - standardized.maxY,
            width: standardized.width,
            height: standardized.height
        )
    }

    // MARK: - Display-Local <-> Frozen CGImage Pixel Coordinates

    public static func imagePixelPoint(
        fromDisplayLocalPoint localPoint: CGPoint,
        scaleFactor: CGFloat,
        imageWidth: Int,
        imageHeight: Int
    ) -> CGPoint {
        guard scaleFactor > 0, imageWidth > 0, imageHeight > 0 else { return .zero }
        let rawX = (localPoint.x * scaleFactor).rounded()
        let rawY = (localPoint.y * scaleFactor).rounded()
        return CGPoint(
            x: min(max(0, rawX), CGFloat(imageWidth)),
            y: min(max(0, rawY), CGFloat(imageHeight))
        )
    }

    public static func displayLocalPoint(
        fromImagePixelPoint pixelPoint: CGPoint,
        scaleFactor: CGFloat
    ) -> CGPoint {
        guard scaleFactor > 0 else { return .zero }
        return CGPoint(
            x: pixelPoint.x / scaleFactor,
            y: pixelPoint.y / scaleFactor
        )
    }

    public static func imagePixelRect(
        fromDisplayLocalRect localRect: CGRect,
        scaleFactor: CGFloat,
        imageWidth: Int,
        imageHeight: Int
    ) -> CGRect {
        guard scaleFactor > 0, imageWidth > 0, imageHeight > 0 else { return .zero }
        let standardized = localRect.standardized
        let maxW = CGFloat(imageWidth)
        let maxH = CGFloat(imageHeight)

        let minX = min(max(0, (standardized.minX * scaleFactor).rounded()), maxW)
        let minY = min(max(0, (standardized.minY * scaleFactor).rounded()), maxH)
        let maxX = min(max(0, (standardized.maxX * scaleFactor).rounded()), maxW)
        let maxY = min(max(0, (standardized.maxY * scaleFactor).rounded()), maxH)

        return CGRect(
            x: minX,
            y: minY,
            width: max(0, maxX - minX),
            height: max(0, maxY - minY)
        )
    }

    public static func displayLocalRect(
        fromImagePixelRect pixelRect: CGRect,
        scaleFactor: CGFloat
    ) -> CGRect {
        guard scaleFactor > 0 else { return .zero }
        let standardized = pixelRect.standardized
        return CGRect(
            x: standardized.minX / scaleFactor,
            y: standardized.minY / scaleFactor,
            width: standardized.width / scaleFactor,
            height: standardized.height / scaleFactor
        )
    }

    // MARK: - Clamping, Normalization, Moving & 8-Handle Resizing

    public static func clampedRect(_ rect: CGRect, to bounds: CGRect) -> CGRect {
        let r = rect.standardized
        let b = bounds.standardized
        let minX = min(max(b.minX, r.minX), b.maxX)
        let minY = min(max(b.minY, r.minY), b.maxY)
        let maxX = min(max(b.minX, r.maxX), b.maxX)
        let maxY = min(max(b.minY, r.maxY), b.maxY)
        return CGRect(
            x: minX,
            y: minY,
            width: max(0, maxX - minX),
            height: max(0, maxY - minY)
        )
    }

    /// Creates a positive-size rect from an arbitrary drag direction (including reversed drags),
    /// clamped within `bounds`.
    public static func normalizedRect(
        from start: CGPoint,
        to end: CGPoint,
        clampedTo bounds: CGRect
    ) -> CGRect {
        let raw = CGRect(
            x: min(start.x, end.x),
            y: min(start.y, end.y),
            width: abs(end.x - start.x),
            height: abs(end.y - start.y)
        )
        return clampedRect(raw, to: bounds)
    }

    /// Resizes a display-local (top-left origin) rect by dragging one of the 8 selection handles.
    /// Opposite edges remain strictly anchored even when dragging past the minimum size or bounds.
    public static func resizedRect(
        from original: CGRect,
        handle: SelectionHandle,
        delta: CGSize,
        bounds: CGRect,
        minimumSize: CGSize = CGSize(width: 8, height: 8)
    ) -> CGRect {
        let r = clampedRect(original, to: bounds)
        let b = bounds.standardized
        let requestedMinW = max(0, minimumSize.width)
        let requestedMinH = max(0, minimumSize.height)

        var minX = r.minX
        var minY = r.minY
        var maxX = r.maxX
        var maxY = r.maxY

        // Cap effective minimum size by the space available between the fixed opposite edge
        // and the corresponding display bound so tiny edge-flush selections never escape `bounds`.
        switch handle {
        case .topLeft:
            let minW = min(requestedMinW, maxX - b.minX)
            let minH = min(requestedMinH, maxY - b.minY)
            minX = min(max(b.minX, r.minX + delta.width), maxX - minW)
            minY = min(max(b.minY, r.minY + delta.height), maxY - minH)
        case .top:
            let minH = min(requestedMinH, maxY - b.minY)
            minY = min(max(b.minY, r.minY + delta.height), maxY - minH)
        case .topRight:
            let minW = min(requestedMinW, b.maxX - minX)
            let minH = min(requestedMinH, maxY - b.minY)
            maxX = max(min(b.maxX, r.maxX + delta.width), minX + minW)
            minY = min(max(b.minY, r.minY + delta.height), maxY - minH)
        case .right:
            let minW = min(requestedMinW, b.maxX - minX)
            maxX = max(min(b.maxX, r.maxX + delta.width), minX + minW)
        case .bottomRight:
            let minW = min(requestedMinW, b.maxX - minX)
            let minH = min(requestedMinH, b.maxY - minY)
            maxX = max(min(b.maxX, r.maxX + delta.width), minX + minW)
            maxY = max(min(b.maxY, r.maxY + delta.height), minY + minH)
        case .bottom:
            let minH = min(requestedMinH, b.maxY - minY)
            maxY = max(min(b.maxY, r.maxY + delta.height), minY + minH)
        case .bottomLeft:
            let minW = min(requestedMinW, maxX - b.minX)
            let minH = min(requestedMinH, b.maxY - minY)
            minX = min(max(b.minX, r.minX + delta.width), maxX - minW)
            maxY = max(min(b.maxY, r.maxY + delta.height), minY + minH)
        case .left:
            let minW = min(requestedMinW, maxX - b.minX)
            minX = min(max(b.minX, r.minX + delta.width), maxX - minW)
        }

        return CGRect(
            x: minX,
            y: minY,
            width: max(0, maxX - minX),
            height: max(0, maxY - minY)
        )
    }

    /// Translates `rect` by `delta` while keeping its full size clamped inside `bounds`.
    public static func movedRect(
        _ rect: CGRect,
        delta: CGSize,
        bounds: CGRect
    ) -> CGRect {
        let r = rect.standardized
        let b = bounds.standardized
        let width = min(r.width, b.width)
        let height = min(r.height, b.height)
        let maxOriginX = max(b.minX, b.maxX - width)
        let maxOriginY = max(b.minY, b.maxY - height)
        let newX = min(max(b.minX, r.minX + delta.width), maxOriginX)
        let newY = min(max(b.minY, r.minY + delta.height), maxOriginY)
        return CGRect(x: newX, y: newY, width: width, height: height)
    }

    // MARK: - Window Hit Testing

    /// Returns the frontmost (smallest `zIndex`) visible window containing `globalPoint`
    /// while excluding windows owned by `excludingPID`.
    public static func topmostWindow(
        at globalPoint: CGPoint,
        in windows: [WindowCandidate],
        excludingPID: pid_t? = nil
    ) -> WindowCandidate? {
        windows
            .filter { candidate in
                if let excludingPID, candidate.ownerPID == excludingPID {
                    return false
                }
                return candidate.frame.contains(globalPoint)
            }
            .min(by: { $0.zIndex < $1.zIndex })
    }

    // MARK: - Optical Magnifier Sampling (1:1 Frozen Pixels)

    /// Samples an exact 1:1 `patchWidth × patchHeight` sRGB pixel patch centered at
    /// `(pixelX, pixelY)` directly from the frozen `CGImage`. Out-of-bounds edges are safely
    /// black-filled without corrupting the in-bounds pixels.
    public static func sampleMagnifier(
        from image: CGImage,
        atImagePixelX pixelX: Int,
        y pixelY: Int,
        patchWidth: Int = 15,
        patchHeight: Int = 11
    ) -> MagnifierSample {
        let imgW = image.width
        let imgH = image.height
        let pw = max(1, patchWidth)
        let ph = max(1, patchHeight)

        guard imgW > 0, imgH > 0 else {
            return MagnifierSample(pixelX: 0, pixelY: 0, red: 0, green: 0, blue: 0, patchImage: nil)
        }

        let cx = min(max(0, pixelX), imgW - 1)
        let cy = min(max(0, pixelY), imgH - 1)
        let halfW = pw / 2
        let halfH = ph / 2

        let srcX0 = cx - halfW
        let srcY0 = cy - halfH
        let bytesPerRow = pw * 4
        var pixels = [UInt8](repeating: 0, count: bytesPerRow * ph)

        // Pre-fill opaque black so edges outside the frozen display stay solid black.
        for i in stride(from: 3, to: pixels.count, by: 4) {
            pixels[i] = 255
        }

        let colorSpace = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
        let bitmapInfo = CGImageAlphaInfo.premultipliedLast.rawValue

        let patchImage: CGImage? = pixels.withUnsafeMutableBytes { rawBuffer -> CGImage? in
            guard let baseAddress = rawBuffer.baseAddress,
                  let context = CGContext(
                      data: baseAddress,
                      width: pw,
                      height: ph,
                      bitsPerComponent: 8,
                      bytesPerRow: bytesPerRow,
                      space: colorSpace,
                      bitmapInfo: bitmapInfo
                  )
            else {
                return nil
            }

            let desiredRect = CGRect(x: srcX0, y: srcY0, width: pw, height: ph)
            let imageBounds = CGRect(x: 0, y: 0, width: imgW, height: imgH)
            let intersection = desiredRect.intersection(imageBounds)

            if !intersection.isNull, !intersection.isEmpty,
               let cropped = image.cropping(to: intersection) {
                let dstX = intersection.minX - CGFloat(srcX0)
                let dstY = CGFloat(srcY0 + ph) - intersection.maxY
                context.interpolationQuality = .none
                context.draw(
                    cropped,
                    in: CGRect(
                        x: dstX,
                        y: dstY,
                        width: intersection.width,
                        height: intersection.height
                    )
                )
            }

            return context.makeImage()
        }

        let centerOffset = halfH * bytesPerRow + halfW * 4
        let red = pixels[centerOffset]
        let green = pixels[centerOffset + 1]
        let blue = pixels[centerOffset + 2]

        return MagnifierSample(
            pixelX: cx,
            pixelY: cy,
            red: red,
            green: green,
            blue: blue,
            patchImage: patchImage
        )
    }

    // MARK: - Annotation Toolbar & Popover Placement (Display-Local Top-Left Origin)

    /// Places the annotation toolbar (and optional attribute popover) right-aligned to the
    /// selection rectangle per DESIGN.md:
    /// 1. Prefer below the selection as a whole group.
    /// 2. If space below is insufficient, flip the whole group above the selection.
    /// 3. If neither fits, dock along the free edge inside the selection while honoring `margin`.
    public static func toolbarPlacement(
        selectionRect: CGRect,
        toolbarSize: CGSize,
        popoverSize: CGSize? = nil,
        displayBounds: CGRect,
        margin: CGFloat = 10,
        toolbarGap: CGFloat = 12,
        popoverGap: CGFloat = 10
    ) -> ToolbarPlacement {
        let sel = selectionRect.standardized
        let bounds = displayBounds.standardized
        let minAllowedX = bounds.minX + margin
        let maxAllowedX = bounds.maxX - margin
        let minAllowedY = bounds.minY + margin
        let maxAllowedY = bounds.maxY - margin

        func clampedX(width: CGFloat, preferredMaxX: CGFloat) -> CGFloat {
            let preferred = preferredMaxX - width
            let upper = max(minAllowedX, maxAllowedX - width)
            return min(max(minAllowedX, preferred), upper)
        }

        let toolbarX = clampedX(width: toolbarSize.width, preferredMaxX: sel.maxX)

        // 1. Try below selection (group: toolbar + optional popover below toolbar).
        let belowToolbarY = sel.maxY + toolbarGap
        let belowTotalBottom: CGFloat = if let popoverSize {
            belowToolbarY + toolbarSize.height + popoverGap + popoverSize.height
        } else {
            belowToolbarY + toolbarSize.height
        }
        if belowToolbarY >= minAllowedY, belowTotalBottom <= maxAllowedY {
            let toolbarFrame = CGRect(
                x: toolbarX,
                y: belowToolbarY,
                width: toolbarSize.width,
                height: toolbarSize.height
            )
            let popoverFrame = popoverSize.map { size in
                CGRect(
                    x: clampedX(width: size.width, preferredMaxX: toolbarFrame.maxX),
                    y: toolbarFrame.maxY + popoverGap,
                    width: size.width,
                    height: size.height
                )
            }
            return ToolbarPlacement(toolbarFrame: toolbarFrame, popoverFrame: popoverFrame, edge: .bottom)
        }

        // 2. Try above selection (group: optional popover above toolbar + toolbar).
        let aboveToolbarY = sel.minY - toolbarGap - toolbarSize.height
        let aboveTotalTop: CGFloat = if let popoverSize {
            aboveToolbarY - popoverGap - popoverSize.height
        } else {
            aboveToolbarY
        }
        if aboveTotalTop >= minAllowedY, aboveToolbarY + toolbarSize.height <= maxAllowedY {
            let toolbarFrame = CGRect(
                x: toolbarX,
                y: aboveToolbarY,
                width: toolbarSize.width,
                height: toolbarSize.height
            )
            let popoverFrame = popoverSize.map { size in
                CGRect(
                    x: clampedX(width: size.width, preferredMaxX: toolbarFrame.maxX),
                    y: toolbarFrame.minY - popoverGap - size.height,
                    width: size.width,
                    height: size.height
                )
            }
            return ToolbarPlacement(toolbarFrame: toolbarFrame, popoverFrame: popoverFrame, edge: .top)
        }

        // 3. Dock inside the selection along the edge with the most free room inside display bounds.
        let clampedSel = clampedRect(sel, to: bounds)
        let spaceBelow = maxAllowedY - sel.maxY
        let spaceAbove = sel.minY - minAllowedY
        let preferInsideTop = spaceAbove > spaceBelow && spaceBelow < 0 && clampedSel.minY + margin + toolbarSize.height <= maxAllowedY

        let upperToolbarY = max(minAllowedY, maxAllowedY - toolbarSize.height)
        if preferInsideTop {
            let toolbarY = min(max(minAllowedY, clampedSel.minY + margin), upperToolbarY)
            let toolbarFrame = CGRect(
                x: toolbarX,
                y: toolbarY,
                width: toolbarSize.width,
                height: toolbarSize.height
            )
            let popoverFrame = popoverSize.map { size -> CGRect in
                let belowY = toolbarFrame.maxY + popoverGap
                let upperPopY = max(minAllowedY, maxAllowedY - size.height)
                let popY = min(max(minAllowedY, belowY), upperPopY)
                return CGRect(
                    x: clampedX(width: size.width, preferredMaxX: toolbarFrame.maxX),
                    y: popY,
                    width: size.width,
                    height: size.height
                )
            }
            return ToolbarPlacement(toolbarFrame: toolbarFrame, popoverFrame: popoverFrame, edge: .insideTop)
        } else {
            let preferredY = clampedSel.maxY - margin - toolbarSize.height
            let toolbarY = min(max(minAllowedY, preferredY), upperToolbarY)
            let toolbarFrame = CGRect(
                x: toolbarX,
                y: toolbarY,
                width: toolbarSize.width,
                height: toolbarSize.height
            )
            let popoverFrame = popoverSize.map { size -> CGRect in
                let aboveY = toolbarFrame.minY - popoverGap - size.height
                let upperPopY = max(minAllowedY, maxAllowedY - size.height)
                let popY = min(max(minAllowedY, aboveY), upperPopY)
                return CGRect(
                    x: clampedX(width: size.width, preferredMaxX: toolbarFrame.maxX),
                    y: popY,
                    width: size.width,
                    height: size.height
                )
            }
            return ToolbarPlacement(toolbarFrame: toolbarFrame, popoverFrame: popoverFrame, edge: .insideBottom)
        }
    }
}
