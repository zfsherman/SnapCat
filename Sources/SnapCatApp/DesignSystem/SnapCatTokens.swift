import AppKit
import SwiftUI

/// Dynamic Light / Dark design tokens faithfully matching DESIGN.md Section 2
/// (Crisp Atelier Light · Satin Ink Dark).
public enum SnapCatTokens {
    // MARK: - Helper

    private static func dynamic(light: NSColor, dark: NSColor) -> NSColor {
        NSColor(name: nil) { appearance in
            let match = appearance.bestMatch(from: [.darkAqua, .aqua])
            return match == .darkAqua ? dark : light
        }
    }

    fileprivate static func hex(_ value: UInt32, alpha: CGFloat = 1.0) -> NSColor {
        let r = CGFloat((value >> 16) & 0xFF) / 255.0
        let g = CGFloat((value >> 8) & 0xFF) / 255.0
        let b = CGFloat(value & 0xFF) / 255.0
        return NSColor(srgbRed: r, green: g, blue: b, alpha: alpha)
    }

    // MARK: - Surfaces & Hairlines

    /// Opaque surface for standalone panels and tools.
    public static let surfaceNS = dynamic(light: hex(0xFFFFFF), dark: hex(0x1A1C20))
    public static let surface = Color(nsColor: surfaceNS)

    /// Secondary recessed well: micro-preview well, drag source row (light).
    public static let surfaceWellNS = dynamic(light: hex(0xF7F8FA), dark: hex(0x131417))
    public static let surfaceWell = Color(nsColor: surfaceWellNS)

    /// Single-layer group & hero tile surface.
    public static let groupSurfaceNS = dynamic(light: hex(0xFFFFFF), dark: hex(0x21242A))
    public static let groupSurface = Color(nsColor: groupSurfaceNS)

    /// 1px hairline border & divider.
    public static let hairlineNS = dynamic(light: hex(0xE5E8EE), dark: hex(0xFFFFFF, alpha: 0.09))
    public static let hairline = Color(nsColor: hairlineNS)

    /// HUD overlay tint over `.hudWindow` material.
    public static let hudSurfaceNS = dynamic(light: hex(0xFFFFFF, alpha: 0.96), dark: hex(0x181A1E, alpha: 0.94))
    public static let hudSurface = Color(nsColor: hudSurfaceNS)

    // MARK: - Bottom Drag Permission Dock Tokens (DESIGN.md Section 2)

    public static let trackerBannerNS = dynamic(light: hex(0xFFFFFF), dark: hex(0x2A2C32))
    public static let trackerBanner = Color(nsColor: trackerBannerNS)

    public static let trackerBannerBorderNS = dynamic(light: hex(0xE5E8EE), dark: hex(0xFFFFFF, alpha: 0.12))
    public static let trackerBannerBorder = Color(nsColor: trackerBannerBorderNS)

    public static let trackerBackButtonNS = dynamic(light: hex(0xF1F3F7), dark: hex(0x3A3D45))
    public static let trackerBackButton = Color(nsColor: trackerBackButtonNS)

    public static let trackerDragRowNS = dynamic(light: hex(0xF7F8FA), dark: hex(0x32353D))
    public static let trackerDragRow = Color(nsColor: trackerDragRowNS)

    public static let trackerDragRowBorderNS = dynamic(light: hex(0xD6DCE5), dark: hex(0x4A505C))
    public static let trackerDragRowBorder = Color(nsColor: trackerDragRowBorderNS)

    // MARK: - Typography Ink

    public static let primaryInkNS = dynamic(light: hex(0x111827), dark: hex(0xF8FAFC))
    public static let primaryInk = Color(nsColor: primaryInkNS)

    public static let secondaryInkNS = dynamic(light: hex(0x475569), dark: hex(0x94A3B8))
    public static let secondaryInk = Color(nsColor: secondaryInkNS)

    public static let tertiaryInkNS = dynamic(light: hex(0x64748B), dark: hex(0x94A3B8))
    public static let tertiaryInk = Color(nsColor: tertiaryInkNS)

    // MARK: - Navigation & Controls

    public static let navTrackNS = dynamic(light: hex(0xF1F3F7), dark: hex(0x24272F))
    public static let navTrack = Color(nsColor: navTrackNS)

    public static let navThumbNS = dynamic(light: hex(0xFFFFFF), dark: hex(0x323641))
    public static let navThumb = Color(nsColor: navThumbNS)

    public static let segmentTrackNS = dynamic(light: hex(0xEFF2F6), dark: hex(0x101216))
    public static let segmentTrack = Color(nsColor: segmentTrackNS)

    public static let segmentThumbNS = dynamic(light: hex(0xFFFFFF), dark: hex(0x404550))
    public static let segmentThumb = Color(nsColor: segmentThumbNS)

    public static let toolSelectedSurfaceNS = dynamic(light: hex(0xEDF5FF), dark: hex(0x3898FF, alpha: 0.16))
    public static let toolSelectedSurface = Color(nsColor: toolSelectedSurfaceNS)

    public static let toolSelectedInkNS = dynamic(light: hex(0x1458C2), dark: hex(0x60A5FA))
    public static let toolSelectedInk = Color(nsColor: toolSelectedInkNS)

    public static let keycapTopNS = dynamic(light: hex(0xFFFFFF), dark: hex(0x30343C))
    public static let keycapTop = Color(nsColor: keycapTopNS)

    public static let controlBorderNS = dynamic(light: hex(0xD6DCE5), dark: hex(0x454B56))
    public static let controlBorder = Color(nsColor: controlBorderNS)

    public static let keycapLipNS = dynamic(light: hex(0xC3CBD7), dark: hex(0x15171C))
    public static let keycapLip = Color(nsColor: keycapLipNS)

    public static let lightIconBorderNS = dynamic(light: hex(0xC5D5E3), dark: hex(0xFFFFFF, alpha: 0.0))
    public static let lightIconBorder = Color(nsColor: lightIconBorderNS)

    /// Unified accessible OFF toggle track (1.5pt inner stroke, >= 3.4:1 contrast).
    public static let toggleOffFillNS = dynamic(light: hex(0xDDE2EA), dark: hex(0x2E333D))
    public static let toggleOffFill = Color(nsColor: toggleOffFillNS)

    public static let toggleOffStrokeNS = dynamic(light: hex(0x7C8594), dark: hex(0x6E7686))
    public static let toggleOffStroke = Color(nsColor: toggleOffStrokeNS)

    // MARK: - Brand & Semantic Accents

    /// Primary solid action button (Confirm, ON switch, Authorize, Get Started).
    public static let accentPrimaryNS = dynamic(light: hex(0x1868DB), dark: hex(0x2563EB))
    public static let accentPrimary = Color(nsColor: accentPrimaryNS)

    /// Viewfinder, selection border, system audio meter bars.
    public static let viewfinderBlueNS = dynamic(light: hex(0x2684FF), dark: hex(0x60A5FA))
    public static let viewfinderBlue = Color(nsColor: viewfinderBlueNS)

    /// Recording icon & live status indicator dot.
    public static let recordingSymbolNS = dynamic(light: hex(0xEF4444), dark: hex(0xF87171))
    public static let recordingSymbol = Color(nsColor: recordingSymbolNS)

    /// Solid Start/Stop recording crimson button.
    public static let recordingCrimsonNS = hex(0xDC2626)
    public static let recordingCrimson = Color(nsColor: recordingCrimsonNS)

    /// Microphone live audio meter green.
    public static let microphoneMeterNS = dynamic(light: hex(0x10B981), dark: hex(0x34D399))
    public static let microphoneMeter = Color(nsColor: microphoneMeterNS)

    /// Required permission missing amber.
    public static let warningAmberNS = dynamic(light: hex(0xB45309), dark: hex(0xF59E0B))
    public static let warningAmber = Color(nsColor: warningAmberNS)

    public static let warningTextNS = dynamic(light: hex(0xB45309), dark: hex(0xFBBF24))
    public static let warningText = Color(nsColor: warningTextNS)

    /// Permission granted green (distinct higher-contrast text shade in Light mode).
    public static let grantedIconNS = dynamic(light: hex(0x059669), dark: hex(0x34D399))
    public static let grantedIcon = Color(nsColor: grantedIconNS)

    public static let grantedTextNS = dynamic(light: hex(0x047857), dark: hex(0x34D399))
    public static let grantedText = Color(nsColor: grantedTextNS)

    /// Selection outside dim mask (#00000077, 47% black).
    public static let selectionScrimNS = hex(0x000000, alpha: 0.47)
    public static let selectionScrim = Color(nsColor: selectionScrimNS)

    /// Optical magnifier & dimension badge opaque ink pill.
    public static let readoutSurfaceNS = hex(0x19191B, alpha: 0.94)
    public static let readoutSurface = Color(nsColor: readoutSurfaceNS)

    // MARK: - Radii & Layout Metrics

    public enum Radius {
        public static let button: CGFloat = 6
        public static let navThumb: CGFloat = 7
        public static let thumbnail: CGFloat = 8
        public static let navTrack: CGFloat = 9
        public static let keycap: CGFloat = 9
        public static let heroTile: CGFloat = 11
        public static let group: CGFloat = 12
        public static let popover: CGFloat = 20
        public static let trackerBanner: CGFloat = 16
    }

    public enum PopoverSize {
        public static let menuWidth: CGFloat = 368
        // 240pt chrome + 118pt empty state or 122pt per gallery row with a 16pt gap.
        public static let menuEmptyHeight: CGFloat = 358
        public static let menuSingleRowHeight: CGFloat = 362
        public static let menuPopulatedHeight: CGFloat = 500
        public static let settingsWidth: CGFloat = 520
        public static let generalHeight: CGFloat = 380
        public static let recordingHeight: CGFloat = 496
        public static let permissionsHeight: CGFloat = 263
        public static let permissionsRelaunchHeight: CGFloat = 322
        public static let arrowHeight: CGFloat = 0
        public static let menuBarGap: CGFloat = 7
        public static let maxCardHeight: CGFloat = 580
        public static let shadowPadH: CGFloat = 36
        public static let shadowPadTop: CGFloat = menuBarGap
        public static let shadowPadBottom: CGFloat = 46
    }

    // MARK: - Motion Springs (DESIGN.md Section 5)

    public enum Motion {
        static let unfoldDuration = 0.23
        static let tuckDuration = 0.12
        public static let popoverMorph = Animation.spring(response: 0.28, dampingFraction: 0.88)
        public static let navPillSlide = Animation.spring(response: 0.22, dampingFraction: 1.0)
        public static let attributeReveal = Animation.spring(response: 0.24, dampingFraction: 1.0, blendDuration: 0)
        public static let cardDetachGlide = Animation.spring(response: 0.36, dampingFraction: 0.86)
        public static let tabFadeOutDuration: Double = 0.05
        public static let tabFadeInDuration: Double = 0.11
        public static let contentFadeDuration: Double = 0.18
        public static let reducedFadeDuration: Double = 0.08
    }

    // MARK: - Brand Image Loader

    public static func brandIconImage() -> NSImage? {
        if let appAsset = NSImage(named: "AppIcon"), appAsset.size.width > 0 {
            return appAsset
        }
        if let url = Bundle.main.url(forResource: "BrandIcon", withExtension: "png"),
           let image = NSImage(contentsOf: url) {
            return image
        }
        #if SWIFT_PACKAGE
        if let url = Bundle.module.url(forResource: "BrandIcon", withExtension: "png"),
           let image = NSImage(contentsOf: url) {
            return image
        }
        #endif
        return nil
    }
}

/// Bespoke 18×18pt pure monochrome template vector icon for the macOS menu bar
/// derived from Logo A (Cat ears + 4-anchor selection-box camera + peeking eyes & nose dot).
/// Strictly `isTemplate = true` with zero brand colors.
public enum SnapCatStatusBarIcon {
    public static func makeTemplateImage() -> NSImage {
        let size = NSSize(width: 18, height: 18)
        let image = NSImage(size: size, flipped: true) { _ in
            NSColor.black.setStroke()
            NSColor.black.setFill()

            // 1. Cat ears rising cleanly from the top edge of the selection frame
            let leftEar = NSBezierPath()
            leftEar.move(to: NSPoint(x: 3.4, y: 6.1))
            leftEar.line(to: NSPoint(x: 4.1, y: 2.3))
            leftEar.curve(
                to: NSPoint(x: 5.5, y: 2.3),
                controlPoint1: NSPoint(x: 4.3, y: 1.6),
                controlPoint2: NSPoint(x: 5.1, y: 1.6)
            )
            leftEar.line(to: NSPoint(x: 7.4, y: 5.3))
            leftEar.lineWidth = 1.55
            leftEar.lineCapStyle = .round
            leftEar.lineJoinStyle = .round
            leftEar.stroke()

            let rightEar = NSBezierPath()
            rightEar.move(to: NSPoint(x: 14.6, y: 6.1))
            rightEar.line(to: NSPoint(x: 13.9, y: 2.3))
            rightEar.curve(
                to: NSPoint(x: 12.5, y: 2.3),
                controlPoint1: NSPoint(x: 13.7, y: 1.6),
                controlPoint2: NSPoint(x: 12.9, y: 1.6)
            )
            rightEar.line(to: NSPoint(x: 10.6, y: 5.3))
            rightEar.lineWidth = 1.55
            rightEar.lineCapStyle = .round
            rightEar.lineJoinStyle = .round
            rightEar.stroke()

            // 2. Selection-box camera frame with crisp 4 corner anchors
            let frameRect = NSRect(x: 2.6, y: 5.6, width: 12.8, height: 9.8)
            let framePath = NSBezierPath(roundedRect: frameRect, xRadius: 2.4, yRadius: 2.4)
            framePath.lineWidth = 1.45
            framePath.stroke()

            // 4 corner anchor nodes (2.4 × 2.4 pt rounded squares)
            let anchorSize: CGFloat = 2.5
            let corners: [NSPoint] = [
                NSPoint(x: frameRect.minX, y: frameRect.minY),
                NSPoint(x: frameRect.maxX, y: frameRect.minY),
                NSPoint(x: frameRect.minX, y: frameRect.maxY),
                NSPoint(x: frameRect.maxX, y: frameRect.maxY)
            ]
            for pt in corners {
                let rect = NSRect(
                    x: pt.x - anchorSize / 2,
                    y: pt.y - anchorSize / 2,
                    width: anchorSize,
                    height: anchorSize
                )
                NSBezierPath(roundedRect: rect, xRadius: 0.7, yRadius: 0.7).fill()
            }

            // 3. Peeking minimalist cat eyes & tiny nose dot inside the viewfinder
            NSBezierPath(ovalIn: NSRect(x: 5.7, y: 8.6, width: 2.0, height: 2.2)).fill()
            NSBezierPath(ovalIn: NSRect(x: 10.3, y: 8.6, width: 2.0, height: 2.2)).fill()

            let nose = NSBezierPath(ovalIn: NSRect(x: 8.25, y: 11.2, width: 1.5, height: 1.2))
            nose.fill()

            return true
        }
        image.isTemplate = true
        return image
    }
}

/// Scoped to the status panel. Capture tools and the permission tracker keep their own surfaces.
struct PopoverAppearance: Equatable {
    let dark: Bool
    let solid: Bool
    let reduceMotion: Bool
    let pixel: CGFloat

    func color(_ rgb: UInt32, _ alpha: CGFloat = 1) -> Color {
        Color(nsColor: SnapCatTokens.hex(rgb, alpha: alpha))
    }

    var base: Color { color(dark ? 0x303641 : 0xEEF3FA) }
    var secondary: Color {
        if solid { return color(dark ? 0xE0E8F5 : 0x27374B) }
        return color(dark ? 0xC4CEDC : 0x28364A)
    }
    var divider: Color {
        if solid { return color(dark ? 0x8894A7 : 0x596579) }
        return dark ? .white.opacity(0.212) : color(0x17283F, 0.20)
    }
    var camera: Color { color(dark ? 0x69B4FF : 0x1164D7) }
    var record: Color { color(dark ? 0xFF8080 : 0xDC3034) }
    var hover: Color {
        if solid { return color(dark ? 0x465163 : 0xD2DFEF) }
        return .white.opacity(dark ? 0.085 : 0.54)
    }
    var header: Color { solid ? .clear : .white.opacity(dark ? 0.048 : 0.23) }
    var footer: Color { solid ? .clear : dark ? color(0x0A0F19, 0.12) : .white.opacity(0.15) }
    var keyInk: Color { dark ? .white : color(0x2D3A4D) }
    var lip: Color { color(dark ? 0x242A35 : 0xAFBACC) }

    var group: LinearGradient {
        let fill = dark ? color(0x363E4B) : Color.white
        return LinearGradient(colors: solid ? [fill, fill] : [
            .white.opacity(dark ? 0.095 : 0.76), .white.opacity(dark ? 0.06 : 0.50)
        ], startPoint: .top, endPoint: .bottom)
    }

    func face(key: Bool) -> LinearGradient {
        let colors: [Color]
        if solid {
            let fill = dark ? color(0x555E70) : Color.white
            colors = [fill, fill]
        } else if !dark {
            colors = [.white, color(0xF5F8FC)]
        } else if key {
            colors = [color(0x737E8E, 0.933), color(0x545E70, 0.929)]
        } else {
            colors = [color(0x697384, 0.922), color(0x505A6C, 0.902)]
        }
        return LinearGradient(colors: colors, startPoint: .top, endPoint: .bottom)
    }

    func rim(shell: Bool = false) -> LinearGradient {
        let alpha: [UInt8]
        switch (shell, dark) {
        case (true, true):   alpha = [0x78,0x76,0x70,0x61,0x4E,0x42,0x3F,0x43,0x46]
        case (true, false):  alpha = [0xF0,0xEE,0xE7,0xD5,0xBC,0xA8,0xA2,0xAA,0xAE]
        case (false, true):  alpha = [0x32,0x31,0x2F,0x29,0x20,0x17,0x13,0x12,0x12]
        case (false, false): alpha = [0xE6,0xE4,0xDF,0xD4,0xC2,0xB1,0xA9,0xAA,0xAC]
        }
        let positions: [CGFloat] = [0, 0.06, 0.14, 0.26, 0.42, 0.60, 0.76, 0.91, 1]
        let stops = zip(positions, alpha).map { position, value in
            Gradient.Stop(color: solid ? divider : .white.opacity(Double(value) / 255), location: position)
        }
        return LinearGradient(stops: stops, startPoint: .top, endPoint: .bottom)
    }
}

extension EnvironmentValues {
    @Entry var popoverAppearance = PopoverAppearance(dark: false, solid: false, reduceMotion: false, pixel: 1)
}

struct PopoverGroupSurface: View {
    var radius = SnapCatTokens.Radius.group
    var active = false
    var highlighted = false
    @Environment(\.popoverAppearance) private var palette

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: radius, style: .continuous)
        shape.fill(palette.group)
            .overlay { if active { shape.fill(palette.record.opacity(0.08)) } }
            .overlay { if highlighted { shape.fill(.white.opacity(palette.dark ? 0.05 : 0.22)) } }
            .overlay { shape.strokeBorder(palette.rim(), lineWidth: palette.pixel) }
            .overlay { if active { shape.strokeBorder(palette.record.opacity(0.38), lineWidth: 1) } }
            .shadow(color: palette.dark ? .black.opacity(0.133) : palette.color(0x122343, 0.14), radius: 1, y: 1)
            .shadow(color: palette.dark ? .black.opacity(0.039) : palette.color(0x1C2942, 0.067), radius: 3.5, y: 3)
            .allowsHitTesting(false)
    }
}

/// A fixed-height key face moves over the lip without changing the button's layout or hit area.
struct PopoverControlSurface: View {
    let radius: CGFloat
    var lip: CGFloat = 1
    var key = false
    var active = false
    @Environment(\.popoverAppearance) private var palette

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: radius, style: .continuous)
        let edge = palette.dark ? Color.white.opacity(0.19) : palette.color(0x23334D, 0.24)
        ZStack {
            shape.fill(palette.lip).offset(y: lip)
            shape.fill(palette.face(key: key))
                .overlay { if active { shape.fill(SnapCatTokens.accentPrimary.opacity(0.22)) } }
                .overlay {
                    if key {
                        let top = Color.white.opacity(palette.dark ? 0.44 : 1)
                        shape.strokeBorder(LinearGradient(colors: palette.solid ? [palette.divider, palette.divider] : [top, edge, edge],
                                                          startPoint: .top, endPoint: .bottom), lineWidth: palette.pixel)
                    } else {
                        shape.strokeBorder(palette.rim(), lineWidth: palette.pixel)
                    }
                }
        }
        .shadow(color: .black.opacity(palette.dark ? 0.17 : 0.09), radius: lip > 1 ? 2 : 1, y: 1)
        .allowsHitTesting(false)
    }
}

struct PopoverButtonStyle: ButtonStyle {
    @Environment(\.popoverAppearance) private var palette

    func makeBody(configuration: Configuration) -> some View {
        let pressed = configuration.isPressed && !palette.reduceMotion
        configuration.label
            .background(PopoverControlSurface(radius: SnapCatTokens.Radius.button, lip: pressed ? 0 : 1))
            .offset(y: pressed ? 1 : 0)
            .opacity(configuration.isPressed ? 0.82 : 1)
            .animation(.easeOut(duration: 0.08), value: configuration.isPressed)
    }
}
