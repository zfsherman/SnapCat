import AppKit
import SnapCatCore

/// A sibling of the drawing surface. Neither cursor tracking nor sampling touches its pixels.
final class MagnifierLoupeView: NSView {
    private var sample: MagnifierSample?
    override var isFlipped: Bool { true }

    init() {
        super.init(frame: CGRect(x: 0, y: 0, width: 154, height: 172))
        wantsLayer = true
        layer?.shadowColor = NSColor.black.cgColor
        layer?.shadowOpacity = 0.27
        layer?.shadowOffset = CGSize(width: 0, height: -4)
        layer?.shadowRadius = 5
        layer?.shadowPath = CGPath(roundedRect: bounds, cornerWidth: 11, cornerHeight: 11, transform: nil)
        isHidden = true
        setAccessibilityElement(false)
    }

    required init?(coder: NSCoder) { nil }

    // NSWindow.ignoresMouseEvents would also disable the underlying selection canvas.
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    func follow(_ point: CGPoint, in snapshot: DisplaySnapshot, avoiding obstacles: [CGRect]) {
        let image = snapshot.image
        let pixel = SelectionGeometry.imagePixelPoint(
            fromDisplayLocalPoint: point, scaleFactor: snapshot.scaleFactor,
            imageWidth: image.width, imageHeight: image.height
        )
        sample = SelectionGeometry.sampleMagnifier(from: image, atImagePixelX: Int(pixel.x), y: Int(pixel.y))
        let screen = snapshot.frame.size
        let w = bounds.width, h = bounds.height
        let right = point.x + 20
        let left = point.x - 20 - w
        let x = right + w <= screen.width - 10 ? right : max(10, left)
        let minY: CGFloat = 10, maxY = max(minY, screen.height - h - 10)
        let ideal = min(max(minY, point.y - 138), maxY)
        let candidates = [ideal, minY, maxY] + obstacles.flatMap { [$0.minY - 10 - h, $0.maxY + 10] }
        let y = candidates.filter { y in
            let frame = CGRect(x: x, y: y, width: w, height: h).insetBy(dx: -8, dy: -8)
            return y >= minY && y <= maxY && !obstacles.contains { $0.intersects(frame) }
        }.min { abs($0 - ideal) < abs($1 - ideal) } ?? ideal
        setFrameOrigin(CGPoint(x: x, y: y))
        isHidden = false
        needsDisplay = true
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let sample, let context = NSGraphicsContext.current?.cgContext else { return }
        let pixel = 1 / (window?.backingScaleFactor ?? 1)
        let surface = NSBezierPath(roundedRect: bounds.insetBy(dx: pixel / 2, dy: pixel / 2), xRadius: 11, yRadius: 11)
        SnapCatTokens.readoutSurfaceNS.withAlphaComponent(1).setFill()
        surface.fill()
        NSColor.white.withAlphaComponent(0.28).setStroke()
        surface.lineWidth = pixel
        surface.stroke()

        let lens = CGRect(x: 7, y: 7, width: 140, height: 100)
        context.saveGState()
        NSBezierPath(roundedRect: lens, xRadius: 6, yRadius: 6).addClip()
        context.translateBy(x: lens.minX, y: lens.minY)
        if let patch = sample.patchImage {
            context.drawUpright(patch, in: CGRect(x: -5, y: -5, width: 150, height: 110))
        }

        // Subtract the entire center cell, including its boundary pixels, from all line work.
        context.addRect(CGRect(origin: .zero, size: lens.size))
        context.addRect(CGRect(x: 65, y: 45, width: 10, height: 10))
        context.clip(using: .evenOdd)
        context.setFillColor(NSColor.gray.withAlphaComponent(0.20).cgColor)
        for x in stride(from: 5, to: 140, by: 10) {
            context.fill(CGRect(x: CGFloat(x), y: 0, width: pixel, height: 100))
        }
        for y in stride(from: 5, to: 100, by: 10) {
            context.fill(CGRect(x: 0, y: CGFloat(y), width: 140, height: pixel))
        }
        let blue = AnnotationColor.blue.cgColor
        context.setFillColor(blue.copy(alpha: 0.67) ?? blue)
        context.fill(CGRect(x: 0, y: 50, width: 140, height: pixel))
        context.fill(CGRect(x: 70, y: 0, width: pixel, height: 100))
        context.setStrokeColor(blue)
        context.stroke(CGRect(x: 64, y: 44, width: 12, height: 12), width: 2)
        context.restoreGState()

        let color = NSColor(
            srgbRed: CGFloat(sample.red) / 255, green: CGFloat(sample.green) / 255,
            blue: CGFloat(sample.blue) / 255, alpha: 1
        )
        func label(_ text: String, y: CGFloat, size: CGFloat, offset: CGFloat = 0) -> CGFloat {
            let string = NSAttributedString(string: text, attributes: [
                .font: NSFont.monospacedDigitSystemFont(ofSize: size, weight: .medium),
                .foregroundColor: NSColor.white
            ])
            let origin = CGPoint(x: bounds.midX + offset - string.size().width / 2, y: y - string.size().height / 2)
            string.draw(at: origin)
            return origin.x
        }
        _ = label("X: \(sample.pixelX)    Y: \(sample.pixelY)", y: 121, size: 12)
        let hexX = label(sample.hexString, y: 139, size: 12, offset: 10)
        _ = label(sample.rgbString, y: 157, size: 11)
        let swatch = NSBezierPath(
            roundedRect: CGRect(x: hexX - 20, y: 132.5, width: 13, height: 13), xRadius: 3, yRadius: 3
        )
        color.setFill()
        swatch.fill()
        NSColor.white.withAlphaComponent(0.45).setStroke()
        swatch.lineWidth = pixel
        swatch.stroke()
    }
}

extension CGContext {
    /// Raw CGImage drawing in a flipped AppKit view, without resampling Retina pixels.
    func drawUpright(_ image: CGImage, in rect: CGRect) {
        saveGState()
        interpolationQuality = .none
        translateBy(x: rect.minX, y: rect.maxY)
        scaleBy(x: 1, y: -1)
        draw(image, in: CGRect(origin: .zero, size: rect.size))
        restoreGState()
    }
}
