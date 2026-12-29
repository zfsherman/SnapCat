import AppKit
import CoreGraphics
import CoreImage
import CoreText
import Foundation
import ImageIO
import UniformTypeIdentifiers

/// Full-resolution Retina offscreen renderer for all 8 WeChat-style SnapCat annotation tools.
///
/// `AnnotationItem` coordinates are display-local points (top-left origin). During rendering
/// each coordinate is scaled by `scaleFactor` and translated by `-cropRectInImagePixels.origin`
/// with zero downsampling.
public struct AnnotationRenderer: Sendable {
    enum RedactionKind: Sendable {
        case mosaic
        case blur
    }

    typealias RedactionImageProvider = @Sendable (
        _ snapshot: CGImage,
        _ kind: RedactionKind,
        _ parameter: CGFloat,
        _ extent: CGRect,
        _ ciContext: CIContext
    ) -> CGImage?

    private let redactionProvider: RedactionImageProvider

    public init() {
        self.redactionProvider = Self.defaultRedactionImage
    }

    init(redactionProvider: @escaping RedactionImageProvider) {
        self.redactionProvider = redactionProvider
    }

    public func render(
        baseImage: CGImage,
        cropRectInImagePixels: CGRect,
        scaleFactor: CGFloat,
        items: [AnnotationItem]
    ) throws -> CGImage {
        guard scaleFactor > 0 else {
            throw ScreenshotError.invalidCropRect
        }

        let imageBounds = CGRect(x: 0, y: 0, width: baseImage.width, height: baseImage.height)
        let standardized = cropRectInImagePixels.standardized
        let alignedCrop = CGRect(
            x: standardized.minX.rounded(),
            y: standardized.minY.rounded(),
            width: standardized.width.rounded(),
            height: standardized.height.rounded()
        ).intersection(imageBounds)

        let outWidth = Int(alignedCrop.width.rounded())
        let outHeight = Int(alignedCrop.height.rounded())
        guard !alignedCrop.isNull, outWidth > 0, outHeight > 0 else {
            throw ScreenshotError.invalidCropRect
        }

        guard let croppedBase = baseImage.cropping(to: alignedCrop) else {
            throw ScreenshotError.invalidCropRect
        }

        let colorSpace = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
        let bitmapInfo = CGImageAlphaInfo.premultipliedLast.rawValue
        guard let context = CGContext(
            data: nil,
            width: outWidth,
            height: outHeight,
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: colorSpace,
            bitmapInfo: bitmapInfo
        ) else {
            throw ScreenshotError.renderFailed
        }

        // Draw base image 1:1 at native physical pixel resolution.
        context.interpolationQuality = .none
        context.draw(croppedBase, in: CGRect(x: 0, y: 0, width: outWidth, height: outHeight))

        // Switch to top-left origin pixel coordinates matching display-local annotation items.
        context.saveGState()
        context.translateBy(x: 0, y: CGFloat(outHeight))
        context.scaleBy(x: 1, y: -1)
        context.interpolationQuality = .high
        context.setAllowsAntialiasing(true)
        context.setShouldAntialias(true)

        let ciContext = items.contains(where: { $0.tool == .mosaic || $0.tool == .blur })
            ? CIContext(options: [.workingColorSpace: colorSpace, .outputColorSpace: colorSpace])
            : nil

        let cropOrigin = alignedCrop.origin
        let outputSize = CGSize(width: outWidth, height: outHeight)

        for item in items {
            switch item.tool {
            case .rectangle:
                drawRectangle(item, in: context, scaleFactor: scaleFactor, cropOrigin: cropOrigin)
            case .ellipse:
                drawEllipse(item, in: context, scaleFactor: scaleFactor, cropOrigin: cropOrigin)
            case .arrow:
                drawArrow(item, in: context, scaleFactor: scaleFactor, cropOrigin: cropOrigin)
            case .brush:
                drawBrush(item, in: context, scaleFactor: scaleFactor, cropOrigin: cropOrigin)
            case .text:
                drawText(
                    item,
                    in: context,
                    scaleFactor: scaleFactor,
                    cropOrigin: cropOrigin,
                    outputSize: outputSize
                )
            case .mosaic:
                guard let ciContext else {
                    throw ScreenshotError.renderFailed
                }
                try drawRedaction(
                    item,
                    kind: .mosaic,
                    in: context,
                    ciContext: ciContext,
                    scaleFactor: scaleFactor,
                    cropOrigin: cropOrigin,
                    outputSize: outputSize
                )
            case .blur:
                guard let ciContext else {
                    throw ScreenshotError.renderFailed
                }
                try drawRedaction(
                    item,
                    kind: .blur,
                    in: context,
                    ciContext: ciContext,
                    scaleFactor: scaleFactor,
                    cropOrigin: cropOrigin,
                    outputSize: outputSize
                )
            case .stepNumber:
                drawStepNumber(item, in: context, scaleFactor: scaleFactor, cropOrigin: cropOrigin)
            }
        }

        context.restoreGState()

        guard let outputImage = context.makeImage() else {
            throw ScreenshotError.renderFailed
        }
        return outputImage
    }

    public static func pngData(from cgImage: CGImage) throws -> Data {
        let data = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(
            data,
            UTType.png.identifier as CFString,
            1,
            nil
        ) else {
            throw ScreenshotError.renderFailed
        }
        CGImageDestinationAddImage(destination, cgImage, nil)
        guard CGImageDestinationFinalize(destination) else {
            throw ScreenshotError.renderFailed
        }
        return data as Data
    }

    public static func writePNG(_ cgImage: CGImage, to url: URL, overwrite: Bool = true) throws {
        let data = try pngData(from: cgImage)
        let directory = url.deletingLastPathComponent()
        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            let options: Data.WritingOptions = overwrite ? .atomic : .withoutOverwriting
            try data.write(to: url, options: options)
        } catch {
            throw ScreenshotError.saveFailed(error.localizedDescription)
        }
    }

    // MARK: - Coordinate Mapping

    private func cropPoint(_ point: CGPoint, scaleFactor: CGFloat, cropOrigin: CGPoint) -> CGPoint {
        CGPoint(
            x: point.x * scaleFactor - cropOrigin.x,
            y: point.y * scaleFactor - cropOrigin.y
        )
    }

    private func cropRect(_ rect: CGRect, scaleFactor: CGFloat, cropOrigin: CGPoint) -> CGRect {
        let standardized = rect.standardized
        return CGRect(
            x: standardized.minX * scaleFactor - cropOrigin.x,
            y: standardized.minY * scaleFactor - cropOrigin.y,
            width: standardized.width * scaleFactor,
            height: standardized.height * scaleFactor
        )
    }

    // MARK: - Individual Tool Renderers

    private func drawRectangle(
        _ item: AnnotationItem,
        in context: CGContext,
        scaleFactor: CGFloat,
        cropOrigin: CGPoint
    ) {
        let rect = cropRect(item.boundingRect, scaleFactor: scaleFactor, cropOrigin: cropOrigin)
        guard rect.width >= 0.5, rect.height >= 0.5 else { return }

        let lineWidth = item.sizePreset.strokeWidth * scaleFactor
        let cornerRadius = min(max(2, 3 * scaleFactor), min(rect.width, rect.height) * 0.25)
        let path = CGPath(
            roundedRect: rect,
            cornerWidth: cornerRadius,
            cornerHeight: cornerRadius,
            transform: nil
        )

        context.saveGState()
        context.setStrokeColor(item.color.cgColor)
        context.setLineWidth(lineWidth)
        context.setLineJoin(.round)
        context.setLineCap(.round)
        context.addPath(path)
        context.strokePath()
        context.restoreGState()
    }

    private func drawEllipse(
        _ item: AnnotationItem,
        in context: CGContext,
        scaleFactor: CGFloat,
        cropOrigin: CGPoint
    ) {
        let rect = cropRect(item.boundingRect, scaleFactor: scaleFactor, cropOrigin: cropOrigin)
        guard rect.width >= 0.5, rect.height >= 0.5 else { return }

        context.saveGState()
        context.setStrokeColor(item.color.cgColor)
        context.setLineWidth(item.sizePreset.strokeWidth * scaleFactor)
        context.strokeEllipse(in: rect)
        context.restoreGState()
    }

    /// Renders a WeChat-style tapered solid arrow with a sharp triangular arrowhead.
    private func drawArrow(
        _ item: AnnotationItem,
        in context: CGContext,
        scaleFactor: CGFloat,
        cropOrigin: CGPoint
    ) {
        let start = cropPoint(item.startPoint, scaleFactor: scaleFactor, cropOrigin: cropOrigin)
        let end = cropPoint(item.endPoint, scaleFactor: scaleFactor, cropOrigin: cropOrigin)
        let dx = end.x - start.x
        let dy = end.y - start.y
        let length = hypot(dx, dy)
        guard length >= 1 else { return }

        let ux = dx / length
        let uy = dy / length
        let nx = -uy
        let ny = ux

        let strokeW = item.sizePreset.strokeWidth * scaleFactor
        let headLength = min(length * 0.55, max(strokeW * 5.0, 14 * scaleFactor))
        let headHalfWidth = headLength * 0.42
        let neckOffset = headLength * 0.78
        let neckHalfWidth = min(headHalfWidth * 0.55, max(strokeW * 1.15, 2.5 * scaleFactor))
        let tailHalfWidth = max(strokeW * 0.35, 0.8 * scaleFactor)

        let neckCenter = CGPoint(x: end.x - ux * neckOffset, y: end.y - uy * neckOffset)
        let wingBaseCenter = CGPoint(x: end.x - ux * headLength, y: end.y - uy * headLength)

        let tailLeft = CGPoint(x: start.x + nx * tailHalfWidth, y: start.y + ny * tailHalfWidth)
        let tailRight = CGPoint(x: start.x - nx * tailHalfWidth, y: start.y - ny * tailHalfWidth)
        let neckLeft = CGPoint(x: neckCenter.x + nx * neckHalfWidth, y: neckCenter.y + ny * neckHalfWidth)
        let neckRight = CGPoint(x: neckCenter.x - nx * neckHalfWidth, y: neckCenter.y - ny * neckHalfWidth)
        let wingLeft = CGPoint(x: wingBaseCenter.x + nx * headHalfWidth, y: wingBaseCenter.y + ny * headHalfWidth)
        let wingRight = CGPoint(x: wingBaseCenter.x - nx * headHalfWidth, y: wingBaseCenter.y - ny * headHalfWidth)

        let tailAngle = atan2(ny, nx)
        let path = CGMutablePath()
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

        context.saveGState()
        context.setFillColor(item.color.cgColor)
        context.addPath(path)
        context.fillPath()
        context.restoreGState()
    }

    private func drawBrush(
        _ item: AnnotationItem,
        in context: CGContext,
        scaleFactor: CGFloat,
        cropOrigin: CGPoint
    ) {
        let rawPoints = item.points.isEmpty ? [item.startPoint, item.endPoint] : item.points
        let pts = rawPoints.map { cropPoint($0, scaleFactor: scaleFactor, cropOrigin: cropOrigin) }
        guard let first = pts.first else { return }

        let lineWidth = item.sizePreset.strokeWidth * scaleFactor

        context.saveGState()
        if pts.count == 1 {
            context.setFillColor(item.color.cgColor)
            let radius = lineWidth / 2
            context.fillEllipse(
                in: CGRect(
                    x: first.x - radius,
                    y: first.y - radius,
                    width: lineWidth,
                    height: lineWidth
                )
            )
            context.restoreGState()
            return
        }

        let path = smoothPath(through: pts)
        context.setStrokeColor(item.color.cgColor)
        context.setLineWidth(lineWidth)
        context.setLineCap(.round)
        context.setLineJoin(.round)
        context.addPath(path)
        context.strokePath()
        context.restoreGState()
    }

    private func smoothPath(through points: [CGPoint]) -> CGPath {
        let path = CGMutablePath()
        guard let first = points.first else { return path }
        path.move(to: first)

        if points.count == 2 {
            path.addLine(to: points[1])
            return path
        }

        for index in 1..<(points.count - 1) {
            let current = points[index]
            let next = points[index + 1]
            let mid = CGPoint(x: (current.x + next.x) * 0.5, y: (current.y + next.y) * 0.5)
            path.addQuadCurve(to: mid, control: current)
        }
        if let last = points.last {
            path.addLine(to: last)
        }
        return path
    }

    private func drawText(
        _ item: AnnotationItem,
        in context: CGContext,
        scaleFactor: CGFloat,
        cropOrigin: CGPoint,
        outputSize: CGSize
    ) {
        guard !item.text.isEmpty else { return }

        let origin = cropPoint(item.startPoint, scaleFactor: scaleFactor, cropOrigin: cropOrigin)
        let fontSize = item.sizePreset.fontSize * scaleFactor
        let font = NSFont.systemFont(ofSize: fontSize, weight: .semibold) as CTFont

        let paragraphStyle = NSMutableParagraphStyle()
        paragraphStyle.lineBreakMode = .byWordWrapping
        paragraphStyle.lineSpacing = fontSize * 0.14

        let attributes: [NSAttributedString.Key: Any] = [
            NSAttributedString.Key(kCTFontAttributeName as String): font,
            NSAttributedString.Key(kCTForegroundColorAttributeName as String): item.color.cgColor,
            .paragraphStyle: paragraphStyle
        ]
        let attributed = NSAttributedString(string: item.text, attributes: attributes)
        let framesetter = CTFramesetterCreateWithAttributedString(attributed as CFAttributedString)

        let explicitWidth = item.boundingRect.width * scaleFactor
        let maxAvailableWidth = max(fontSize * 2, outputSize.width - origin.x)
        let maxWidth = explicitWidth >= fontSize ? min(explicitWidth, max(explicitWidth, maxAvailableWidth)) : maxAvailableWidth
        let constraints = CGSize(width: maxWidth, height: max(fontSize * 2, outputSize.height * 4))
        let suggested = CTFramesetterSuggestFrameSizeWithConstraints(
            framesetter,
            CFRange(location: 0, length: attributed.length),
            nil,
            constraints,
            nil
        )
        let boxWidth = max(suggested.width + 2, maxWidth)
        let boxHeight = max(suggested.height + fontSize * 0.35, fontSize * 1.4)

        let framePath = CGPath(
            rect: CGRect(x: 0, y: -boxHeight, width: boxWidth, height: boxHeight),
            transform: nil
        )
        let frame = CTFramesetterCreateFrame(
            framesetter,
            CFRange(location: 0, length: attributed.length),
            framePath,
            nil
        )

        context.saveGState()
        context.translateBy(x: origin.x, y: origin.y)
        // Restore upright Y-up space for CoreText while keeping top-left anchored at `origin`.
        context.scaleBy(x: 1, y: -1)
        context.textMatrix = .identity
        CTFrameDraw(frame, context)
        context.restoreGState()
    }

    private func drawRedaction(
        _ item: AnnotationItem,
        kind: RedactionKind,
        in context: CGContext,
        ciContext: CIContext,
        scaleFactor: CGFloat,
        cropOrigin: CGPoint,
        outputSize: CGSize
    ) throws {
        let canvasBounds = CGRect(origin: .zero, size: outputSize)
        let isFreehand = item.points.count >= 2
        let strokeWidth = max(item.sizePreset.strokeWidth * 6, item.sizePreset.mosaicCellSize * 2.5) * scaleFactor

        let maskPath: CGPath
        let maskTopLeftBounds: CGRect

        if isFreehand {
            let pts = item.points.map { cropPoint($0, scaleFactor: scaleFactor, cropOrigin: cropOrigin) }
            let stroked = smoothPath(through: pts).copy(
                strokingWithWidth: strokeWidth,
                lineCap: .round,
                lineJoin: .round,
                miterLimit: 4
            )
            maskPath = stroked
            maskTopLeftBounds = stroked.boundingBoxOfPath.intersection(canvasBounds)
        } else {
            let rect = cropRect(item.boundingRect, scaleFactor: scaleFactor, cropOrigin: cropOrigin)
            let aligned = CGRect(
                x: rect.minX.rounded(.down),
                y: rect.minY.rounded(.down),
                width: (rect.maxX.rounded(.up) - rect.minX.rounded(.down)),
                height: (rect.maxY.rounded(.up) - rect.minY.rounded(.down))
            ).intersection(canvasBounds)
            maskPath = CGPath(rect: aligned, transform: nil)
            maskTopLeftBounds = aligned
        }

        // Skip only when the redaction lies completely outside the crop or has zero effective area.
        guard !maskTopLeftBounds.isNull, maskTopLeftBounds.width >= 1, maskTopLeftBounds.height >= 1 else {
            return
        }

        let ciMaskExtent = CGRect(
            x: maskTopLeftBounds.minX.rounded(.down),
            y: (outputSize.height - maskTopLeftBounds.maxY).rounded(.down),
            width: maskTopLeftBounds.maxX.rounded(.up) - maskTopLeftBounds.minX.rounded(.down),
            height: maskTopLeftBounds.maxY.rounded(.up) - maskTopLeftBounds.minY.rounded(.down)
        ).intersection(CGRect(origin: .zero, size: outputSize))

        guard !ciMaskExtent.isNull, !ciMaskExtent.isEmpty else {
            return
        }

        // Fail closed: never export an unredacted image if snapshotting or filtering fails.
        guard let snapshotCG = context.makeImage() else {
            throw ScreenshotError.renderFailed
        }

        let parameter: CGFloat = switch kind {
        case .mosaic:
            max(2, item.sizePreset.mosaicCellSize * scaleFactor)
        case .blur:
            max(1, item.sizePreset.blurRadius * scaleFactor)
        }

        guard let redactedCG = redactionProvider(snapshotCG, kind, parameter, ciMaskExtent, ciContext) else {
            throw ScreenshotError.renderFailed
        }

        context.saveGState()
        context.addPath(maskPath)
        context.clip()
        // Revert to bottom-left origin so the CoreImage output maps 1:1 onto the exact clipped region.
        context.translateBy(x: 0, y: outputSize.height)
        context.scaleBy(x: 1, y: -1)
        context.interpolationQuality = .none
        context.draw(redactedCG, in: ciMaskExtent)
        context.restoreGState()
    }

    private static func defaultRedactionImage(
        snapshot: CGImage,
        kind: RedactionKind,
        parameter: CGFloat,
        extent: CGRect,
        ciContext: CIContext
    ) -> CGImage? {
        let ciInput = CIImage(cgImage: snapshot)
        let filteredImage: CIImage?
        switch kind {
        case .mosaic:
            guard let filter = CIFilter(name: "CIPixellate") else { return nil }
            filter.setValue(ciInput.clampedToExtent(), forKey: kCIInputImageKey)
            filter.setValue(parameter, forKey: kCIInputScaleKey)
            filter.setValue(CIVector(x: extent.midX, y: extent.midY), forKey: kCIInputCenterKey)
            filteredImage = filter.outputImage?.cropped(to: extent)
        case .blur:
            guard let filter = CIFilter(name: "CIGaussianBlur") else { return nil }
            filter.setValue(ciInput.clampedToExtent(), forKey: kCIInputImageKey)
            filter.setValue(parameter, forKey: kCIInputRadiusKey)
            filteredImage = filter.outputImage?.cropped(to: extent)
        }

        guard let output = filteredImage else { return nil }
        return ciContext.createCGImage(output, from: extent)
    }

    private func drawStepNumber(
        _ item: AnnotationItem,
        in context: CGContext,
        scaleFactor: CGFloat,
        cropOrigin: CGPoint
    ) {
        let center = cropPoint(item.startPoint, scaleFactor: scaleFactor, cropOrigin: cropOrigin)
        let radius = item.sizePreset.stepRadius * scaleFactor
        let badgeRect = CGRect(
            x: center.x - radius,
            y: center.y - radius,
            width: radius * 2,
            height: radius * 2
        )

        let luminance = relativeLuminance(item.color)
        let isLightBadge = luminance > 0.6
        let rimColor = isLightBadge
            ? CGColor(red: 28.0 / 255.0, green: 28.0 / 255.0, blue: 30.0 / 255.0, alpha: 0.28)
            : CGColor(red: 1, green: 1, blue: 1, alpha: 0.92)
        let rimWidth = max(1, 1.5 * scaleFactor)

        context.saveGState()
        context.setFillColor(item.color.cgColor)
        context.fillEllipse(in: badgeRect)

        context.setStrokeColor(rimColor)
        context.setLineWidth(rimWidth)
        context.strokeEllipse(in: badgeRect.insetBy(dx: rimWidth * 0.25, dy: rimWidth * 0.25))

        let label = String(item.stepNumber ?? 1)
        let digitScale: CGFloat = label.count >= 3 ? 0.88 : (label.count == 2 ? 1.02 : 1.18)
        let font = NSFont.monospacedDigitSystemFont(ofSize: radius * digitScale, weight: .semibold) as CTFont
        let textColor = isLightBadge
            ? AnnotationColor.black.cgColor
            : CGColor(red: 1, green: 1, blue: 1, alpha: 1)

        let attributes: [NSAttributedString.Key: Any] = [
            NSAttributedString.Key(kCTFontAttributeName as String): font,
            NSAttributedString.Key(kCTForegroundColorAttributeName as String): textColor
        ]
        let line = CTLineCreateWithAttributedString(NSAttributedString(string: label, attributes: attributes))
        let bounds = CTLineGetBoundsWithOptions(line, .useGlyphPathBounds)

        context.translateBy(x: center.x, y: center.y)
        context.scaleBy(x: 1, y: -1)
        context.textMatrix = .identity
        context.textPosition = CGPoint(
            x: -(bounds.minX + bounds.width * 0.5),
            y: -(bounds.minY + bounds.height * 0.5)
        )
        CTLineDraw(line, context)
        context.restoreGState()
    }

    private func relativeLuminance(_ color: AnnotationColor) -> Double {
        func linearize(_ value: Double) -> Double {
            value <= 0.04045 ? value / 12.92 : pow((value + 0.055) / 1.055, 2.4)
        }
        return 0.2126 * linearize(color.red)
            + 0.7152 * linearize(color.green)
            + 0.0722 * linearize(color.blue)
    }
}
