import CoreGraphics
import Foundation

/// WeChat-style 8 annotation tools in exact toolbar order (DESIGN.md Section 3).
public enum AnnotationTool: String, CaseIterable, Codable, Hashable, Sendable {
    case rectangle
    case ellipse
    case arrow
    case brush
    case text
    case mosaic
    case blur
    case stepNumber

    public var isSelectable: Bool {
        switch self {
        case .rectangle, .ellipse, .arrow, .brush, .text, .stepNumber: true
        case .mosaic, .blur: false
        }
    }

    public var supportsColor: Bool {
        switch self {
        case .mosaic, .blur:
            return false
        case .rectangle, .ellipse, .arrow, .brush, .text, .stepNumber:
            return true
        }
    }

    public var localizedTitle: String {
        switch self {
        case .rectangle: return "矩形"
        case .ellipse: return "椭圆"
        case .arrow: return "箭头"
        case .brush: return "画笔"
        case .text: return "文字"
        case .mosaic: return "马赛克"
        case .blur: return "模糊"
        case .stepNumber: return "序号"
        }
    }

    public var sfSymbolName: String {
        switch self {
        case .rectangle: return "rectangle"
        case .ellipse: return "oval"
        case .arrow: return "arrow.up.right"
        case .brush: return "pencil"
        case .text: return "textformat"
        case .mosaic: return "square.grid.3x3.fill"
        case .blur: return "drop.halffull"
        case .stepNumber: return "1.circle"
        }
    }
}

/// 3-tier size/strength presets strictly matching DESIGN.md Section 4 (Screenshot Attributes).
public enum AnnotationSizePreset: Int, CaseIterable, Codable, Hashable, Sendable {
    case small = 0
    case medium = 1
    case large = 2

    /// Stroke width in points for rectangle, ellipse, arrow, brush (2 / 3 / 5 pt).
    public var strokeWidth: CGFloat {
        switch self {
        case .small: return 2
        case .medium: return 3
        case .large: return 5
        }
    }

    /// Diameter shared by the live cursor, draft mask and exported stroke.
    public var redactionBrushDiameter: CGFloat {
        max(strokeWidth * 6, mosaicCellSize * 2.5)
    }

    /// Font size in points for text tool (15 / 20 / 26 pt).
    public var fontSize: CGFloat {
        switch self {
        case .small: return 15
        case .medium: return 20
        case .large: return 26
        }
    }

    /// Circle radius in points for step-number badge (11 / 14 / 18 pt).
    public var stepRadius: CGFloat {
        switch self {
        case .small: return 11
        case .medium: return 14
        case .large: return 18
        }
    }

    /// Mosaic pixel cell size in points (4 / 6 / 10 pt, scaled by Retina factor at render time).
    public var mosaicCellSize: CGFloat {
        switch self {
        case .small: return 4
        case .medium: return 6
        case .large: return 10
        }
    }

    /// Gaussian blur sigma radius in points (3 / 6 / 10 pt, scaled by Retina factor at render time).
    public var blurRadius: CGFloat {
        switch self {
        case .small: return 3
        case .medium: return 6
        case .large: return 10
        }
    }
}

/// Fixed sRGB annotation color data (never re-tinted on Light/Dark appearance switch).
public struct AnnotationColor: Codable, Hashable, Sendable {
    public var red: Double
    public var green: Double
    public var blue: Double
    public var alpha: Double
    public var hex: String

    public init(red: Double, green: Double, blue: Double, alpha: Double = 1.0, hex: String) {
        self.red = red
        self.green = green
        self.blue = blue
        self.alpha = alpha
        self.hex = hex
    }

    public var cgColor: CGColor {
        CGColor(
            colorSpace: CGColorSpace(name: CGColorSpace.sRGB)!,
            components: [CGFloat(red), CGFloat(green), CGFloat(blue), CGFloat(alpha)]
        )!
    }

    /// 8 fixed sRGB colors matching DESIGN.md Section 4.
    public static let red = AnnotationColor(red: 1.0, green: 59.0 / 255.0, blue: 48.0 / 255.0, hex: "#FF3B30")
    public static let orange = AnnotationColor(red: 1.0, green: 149.0 / 255.0, blue: 0.0, hex: "#FF9500")
    public static let yellow = AnnotationColor(red: 1.0, green: 204.0 / 255.0, blue: 0.0, hex: "#FFCC00")
    public static let green = AnnotationColor(red: 52.0 / 255.0, green: 199.0 / 255.0, blue: 89.0 / 255.0, hex: "#34C759")
    public static let blue = AnnotationColor(red: 0.0, green: 122.0 / 255.0, blue: 1.0, hex: "#007AFF")
    public static let purple = AnnotationColor(red: 175.0 / 255.0, green: 82.0 / 255.0, blue: 222.0 / 255.0, hex: "#AF52DE")
    public static let white = AnnotationColor(red: 1.0, green: 1.0, blue: 1.0, hex: "#FFFFFF")
    public static let black = AnnotationColor(red: 28.0 / 255.0, green: 28.0 / 255.0, blue: 30.0 / 255.0, hex: "#1C1C1E")

    public static let palette: [AnnotationColor] = [
        .red, .orange, .yellow, .green, .blue, .purple, .white, .black
    ]
}

/// A single vector, text, step, or redaction annotation stored in display-point coordinates
/// relative to the frozen display top-left origin.
public struct AnnotationItem: Identifiable, Hashable, Sendable {
    public var id: UUID
    public var tool: AnnotationTool
    public var color: AnnotationColor
    public var sizePreset: AnnotationSizePreset
    public static let textFontSizeOptions: [CGFloat] = [12, 14, 16, 18, 20, 24, 28, 32, 36, 48]
    public var customFontSize: CGFloat?
    public var effectiveFontSize: CGFloat { customFontSize ?? sizePreset.fontSize }
    public var startPoint: CGPoint
    public var endPoint: CGPoint
    public var points: [CGPoint]
    public var text: String
    public var stepNumber: Int?

    public init(
        id: UUID = UUID(),
        tool: AnnotationTool,
        color: AnnotationColor = .red,
        sizePreset: AnnotationSizePreset = .medium,
        customFontSize: CGFloat? = nil,
        startPoint: CGPoint = .zero,
        endPoint: CGPoint = .zero,
        points: [CGPoint] = [],
        text: String = "",
        stepNumber: Int? = nil
    ) {
        self.id = id
        self.tool = tool
        self.color = color
        self.sizePreset = sizePreset
        self.customFontSize = customFontSize
        self.startPoint = startPoint
        self.endPoint = endPoint
        self.points = points
        self.text = text
        self.stepNumber = stepNumber
    }

    public var boundingRect: CGRect {
        CGRect(
            x: min(startPoint.x, endPoint.x),
            y: min(startPoint.y, endPoint.y),
            width: abs(endPoint.x - startPoint.x),
            height: abs(endPoint.y - startPoint.y)
        )
    }
}

public enum SelectionHandle: String, CaseIterable, Hashable, Sendable {
    case topLeft
    case top
    case topRight
    case right
    case bottomRight
    case bottom
    case bottomLeft
    case left
}

/// 1:1 frozen-pixel optical magnifier sample (DESIGN.md Section 4: 15×11 pixels centered on cursor).
public struct MagnifierSample: @unchecked Sendable {
    public var pixelX: Int
    public var pixelY: Int
    public var red: UInt8
    public var green: UInt8
    public var blue: UInt8
    /// 15×11 cropped CGImage sampled directly from the frozen display snapshot.
    public var patchImage: CGImage?

    public init(
        pixelX: Int,
        pixelY: Int,
        red: UInt8,
        green: UInt8,
        blue: UInt8,
        patchImage: CGImage?
    ) {
        self.pixelX = pixelX
        self.pixelY = pixelY
        self.red = red
        self.green = green
        self.blue = blue
        self.patchImage = patchImage
    }

    public var hexString: String {
        String(format: "#%02X%02X%02X", red, green, blue)
    }

    public var rgbString: String {
        "RGB (\(red), \(green), \(blue))"
    }
}
