#!/usr/bin/env swift
import AppKit
import CoreGraphics
import Foundation

struct Arguments {
    var output1x: String = ""
    var output2x: String = ""
    var previewOutput: String = ""
    var version: String = "1.0.0"
    var arch: String = "arm64"
    var appIconPath: String = ""
    var catTopperPath: String = ""
}

func parseArguments() -> Arguments {
    var args = Arguments()
    let argv = Array(CommandLine.arguments.dropFirst())
    var idx = 0
    while idx < argv.count {
        let flag = argv[idx]
        func nextValue() -> String {
            idx += 1
            guard idx < argv.count else {
                fputs("Missing value for \(flag)\n", stderr)
                exit(1)
            }
            return argv[idx]
        }
        switch flag {
        case "--output-1x":
            args.output1x = nextValue()
        case "--output-2x":
            args.output2x = nextValue()
        case "--preview":
            args.previewOutput = nextValue()
        case "--version":
            args.version = nextValue()
        case "--arch":
            args.arch = nextValue()
        case "--app-icon":
            args.appIconPath = nextValue()
        case "--cat-topper":
            args.catTopperPath = nextValue()
        default:
            fputs("Unknown argument: \(flag)\n", stderr)
            exit(1)
        }
        idx += 1
    }
    return args
}

func srgb(_ hex: UInt32, alpha: CGFloat = 1.0) -> NSColor {
    let r = CGFloat((hex >> 16) & 0xFF) / 255.0
    let g = CGFloat((hex >> 8) & 0xFF) / 255.0
    let b = CGFloat(hex & 0xFF) / 255.0
    return NSColor(srgbRed: r, green: g, blue: b, alpha: alpha)
}

func archLabel(for arch: String) -> String {
    switch arch.lowercased() {
    case "arm64":
        return "Apple Silicon"
    case "x86_64":
        return "Intel"
    default:
        return arch
    }
}

func renderDMGBackground(
    width: CGFloat,
    height: CGFloat,
    scale: CGFloat,
    version: String,
    arch: String,
    includeMockIcons: Bool,
    appIconPath: String,
    catTopperPath: String
) -> NSBitmapImageRep {
    let pixelW = Int(width * scale)
    let pixelH = Int(height * scale)
    guard let rep = NSBitmapImageRep(
        bitmapDataPlanes: nil,
        pixelsWide: pixelW,
        pixelsHigh: pixelH,
        bitsPerSample: 8,
        samplesPerPixel: 4,
        hasAlpha: true,
        isPlanar: false,
        colorSpaceName: .calibratedRGB,
        bytesPerRow: 0,
        bitsPerPixel: 0
    ) else {
        fputs("Failed to allocate bitmap\n", stderr)
        exit(1)
    }
    rep.size = NSSize(width: width, height: height)

    guard let rawCtx = NSGraphicsContext(bitmapImageRep: rep) else {
        fputs("Failed to create graphics context\n", stderr)
        exit(1)
    }

    let cg = rawCtx.cgContext
    cg.saveGState()
    cg.translateBy(x: 0, y: height)
    cg.scaleBy(x: 1, y: -1)
    let flippedCtx = NSGraphicsContext(cgContext: cg, flipped: true)

    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = flippedCtx
    cg.setAllowsAntialiasing(true)
    cg.setShouldAntialias(true)
    cg.interpolationQuality = .high

    let colorSpace = CGColorSpaceCreateDeviceRGB()

    // 1. Crisp sky-ice backdrop matching SnapCat's App Icon plate
    let bgColors = [
        srgb(0xF8FBFF).cgColor,
        srgb(0xEDF5FF).cgColor,
    ] as CFArray
    if let bgGrad = CGGradient(colorsSpace: colorSpace, colors: bgColors, locations: [0.0, 1.0]) {
        cg.drawLinearGradient(
            bgGrad,
            start: CGPoint(x: 0, y: 0),
            end: CGPoint(x: 0, y: height),
            options: []
        )
    }

    let auraColors = [
        srgb(0x38A3FF, alpha: 0.11).cgColor,
        srgb(0x2684FF, alpha: 0.0).cgColor,
    ] as CFArray
    if let aura = CGGradient(colorsSpace: colorSpace, colors: auraColors, locations: [0.0, 1.0]) {
        cg.drawRadialGradient(
            aura,
            startCenter: CGPoint(x: width * 0.5, y: 0),
            startRadius: 0,
            endCenter: CGPoint(x: width * 0.5, y: 0),
            endRadius: 360,
            options: [.drawsAfterEndLocation]
        )
    }

    // Subtle precision dot matrix
    cg.saveGState()
    cg.setFillColor(srgb(0x1D78F2, alpha: 0.07).cgColor)
    let step: CGFloat = 22
    var gx: CGFloat = 22
    while gx < width - 12 {
        var gy: CGFloat = 22
        while gy < height - 12 {
            cg.fillEllipse(in: CGRect(x: gx - 0.8, y: gy - 0.8, width: 1.6, height: 1.6))
            gy += step
        }
        gx += step
    }
    cg.restoreGState()

    // 2. Top Brand Header: cleanly centered above the lounging cat
    let headerCenterY: CGFloat = 33
    let titleText = "SnapCat" as NSString
    let titleFont = NSFont.systemFont(ofSize: 21, weight: .semibold)
    let titleAttrs: [NSAttributedString.Key: Any] = [
        .font: titleFont,
        .foregroundColor: srgb(0x0F172A),
        .kern: -0.4,
    ]
    let titleSize = titleText.size(withAttributes: titleAttrs)

    let pillText = "v\(version) · \(archLabel(for: arch))" as NSString
    let pillFont = NSFont.systemFont(ofSize: 11.5, weight: .medium)
    let pillAttrs: [NSAttributedString.Key: Any] = [
        .font: pillFont,
        .foregroundColor: srgb(0x1458C2),
    ]
    let pillTextSize = pillText.size(withAttributes: pillAttrs)
    let pillPadX: CGFloat = 10
    let pillHeight: CGFloat = 22
    let pillWidth = pillTextSize.width + pillPadX * 2
    let headerGap: CGFloat = 10
    let totalHeaderWidth = titleSize.width + headerGap + pillWidth
    let headerStartX = (width - totalHeaderWidth) / 2.0

    titleText.draw(
        at: NSPoint(x: headerStartX, y: headerCenterY - titleSize.height / 2.0),
        withAttributes: titleAttrs
    )

    let pillRect = CGRect(
        x: headerStartX + titleSize.width + headerGap,
        y: headerCenterY - pillHeight / 2.0 + 0.5,
        width: pillWidth,
        height: pillHeight
    )
    let pillPath = CGPath(
        roundedRect: pillRect,
        cornerWidth: pillHeight / 2.0,
        cornerHeight: pillHeight / 2.0,
        transform: nil
    )
    cg.saveGState()
    cg.addPath(pillPath)
    cg.setFillColor(srgb(0xFFFFFF, alpha: 0.92).cgColor)
    cg.fillPath()
    cg.addPath(pillPath)
    cg.setStrokeColor(srgb(0x2684FF, alpha: 0.28).cgColor)
    cg.setLineWidth(1.0)
    cg.strokePath()
    cg.restoreGState()

    pillText.draw(
        at: NSPoint(
            x: pillRect.minX + pillPadX,
            y: pillRect.midY - pillTextSize.height / 2.0
        ),
        withAttributes: pillAttrs
    )

    // 3. Signature Brand Viewfinder Stage (echoing SnapCat's icon: blue frame + 4 corner anchors + coral-red shutter button)
    let frameRect = CGRect(x: 68, y: 122, width: 524, height: 208)

    // Coral-red shutter button resting on the top-right edge of the viewfinder frame
    let shutterRect = CGRect(
        x: frameRect.maxX - 96,
        y: frameRect.minY - 11,
        width: 46,
        height: 12
    )
    let shutterPath = CGPath(
        roundedRect: shutterRect,
        cornerWidth: 6,
        cornerHeight: 6,
        transform: nil
    )
    cg.saveGState()
    cg.setShadow(
        offset: CGSize(width: 0, height: 2),
        blur: 6,
        color: srgb(0xEF4444, alpha: 0.28).cgColor
    )
    cg.addPath(shutterPath)
    cg.setFillColor(srgb(0xEF4444).cgColor)
    cg.fillPath()
    cg.restoreGState()

    cg.saveGState()
    cg.addPath(shutterPath)
    cg.clip()
    cg.setFillColor(srgb(0xFFFFFF, alpha: 0.22).cgColor)
    cg.fill(CGRect(x: shutterRect.minX, y: shutterRect.minY, width: shutterRect.width, height: 3))
    cg.restoreGState()

    // Viewfinder translucent white glass plate
    let stagePath = CGPath(roundedRect: frameRect, cornerWidth: 12, cornerHeight: 12, transform: nil)
    cg.saveGState()
    cg.setShadow(
        offset: CGSize(width: 0, height: 10),
        blur: 28,
        color: srgb(0x1D4ED8, alpha: 0.09).cgColor
    )
    cg.addPath(stagePath)
    cg.setFillColor(srgb(0xFFFFFF, alpha: 0.94).cgColor)
    cg.fillPath()
    cg.restoreGState()

    // Iconic cobalt-blue viewfinder border (#1D78F2)
    cg.saveGState()
    cg.addPath(stagePath)
    cg.setStrokeColor(srgb(0x1D78F2, alpha: 0.88).cgColor)
    cg.setLineWidth(2.4)
    cg.strokePath()
    cg.restoreGState()

    // 4 signature white-filled square anchor handles on the corners
    let anchorSize: CGFloat = 14
    let anchorCorners: [CGPoint] = [
        CGPoint(x: frameRect.minX, y: frameRect.minY),
        CGPoint(x: frameRect.maxX, y: frameRect.minY),
        CGPoint(x: frameRect.minX, y: frameRect.maxY),
        CGPoint(x: frameRect.maxX, y: frameRect.maxY),
    ]
    for pt in anchorCorners {
        let aRect = CGRect(
            x: pt.x - anchorSize / 2.0,
            y: pt.y - anchorSize / 2.0,
            width: anchorSize,
            height: anchorSize
        )
        let aPath = CGPath(roundedRect: aRect, cornerWidth: 3.5, cornerHeight: 3.5, transform: nil)
        cg.saveGState()
        cg.setShadow(
            offset: CGSize(width: 0, height: 1),
            blur: 3,
            color: srgb(0x1D4ED8, alpha: 0.16).cgColor
        )
        cg.addPath(aPath)
        cg.setFillColor(srgb(0xFFFFFF).cgColor)
        cg.fillPath()
        cg.restoreGState()

        cg.saveGState()
        cg.addPath(aPath)
        cg.setStrokeColor(srgb(0x1D78F2).cgColor)
        cg.setLineWidth(2.2)
        cg.strokePath()
        cg.restoreGState()
    }

    // 4. Composite the plush sky-blue lounging SnapCat mascot resting right on top of the viewfinder rail!
    if !catTopperPath.isEmpty, let catImg = NSImage(contentsOfFile: catTopperPath) {
        let catAspect = catImg.size.height > 0 ? (catImg.size.width / catImg.size.height) : 1.96
        let catWidth: CGFloat = 152
        let catHeight = catWidth / catAspect
        // Let the cat's soft paws gently drape ~6pt over the top blue border of the viewfinder!
        let catRect = CGRect(
            x: frameRect.minX + 38,
            y: frameRect.minY - catHeight + 6.5,
            width: catWidth,
            height: catHeight
        )

        // Subtle soft contact shadow right underneath the cat on the top rail
        cg.saveGState()
        let shadowRect = CGRect(
            x: catRect.minX + 16,
            y: frameRect.minY + 1,
            width: catRect.width - 28,
            height: 8
        )
        cg.setFillColor(srgb(0x1D4ED8, alpha: 0.10).cgColor)
        cg.fillEllipse(in: shadowRect)
        cg.restoreGState()

        // Draw cat with very subtle lift shadow
        cg.saveGState()
        cg.setShadow(
            offset: CGSize(width: 0, height: 3),
            blur: 8,
            color: srgb(0x1D4ED8, alpha: 0.14).cgColor
        )
        catImg.draw(in: catRect)
        cg.restoreGState()
    }

    // 5. Inside the viewfinder: Left icon pedestal + Right Applications drop zone + Sky-blue arrow
    // Exact Finder icon coordinates: SnapCat.app at (190, 220), Applications at (470, 220)
    let leftCenter = CGPoint(x: 190, y: 220)
    let rightCenter = CGPoint(x: 470, y: 220)

    let dropRect = CGRect(
        x: rightCenter.x - 76,
        y: rightCenter.y - 74,
        width: 152,
        height: 164
    )
    let dropPath = CGPath(roundedRect: dropRect, cornerWidth: 22, cornerHeight: 22, transform: nil)
    cg.saveGState()
    cg.addPath(dropPath)
    cg.setFillColor(srgb(0xEDF5FF, alpha: 0.62).cgColor)
    cg.fillPath()
    cg.addPath(dropPath)
    cg.setStrokeColor(srgb(0x2684FF, alpha: 0.36).cgColor)
    cg.setLineWidth(1.5)
    cg.setLineDash(phase: 0, lengths: [6, 5])
    cg.strokePath()
    cg.restoreGState()

    let leftGlowColors = [
        srgb(0x2684FF, alpha: 0.08).cgColor,
        srgb(0x2684FF, alpha: 0.0).cgColor,
    ] as CFArray
    if let leftGlow = CGGradient(colorsSpace: colorSpace, colors: leftGlowColors, locations: [0.0, 1.0]) {
        cg.drawRadialGradient(
            leftGlow,
            startCenter: leftCenter,
            startRadius: 0,
            endCenter: leftCenter,
            endRadius: 82,
            options: []
        )
    }

    let arrowY: CGFloat = 224
    let arrowCenterX = width / 2.0

    let dots: [(CGFloat, CGFloat, CGFloat)] = [
        (-36, 2.2, 0.25),
        (-24, 2.6, 0.48),
        (-11, 3.0, 0.78),
    ]
    for (dx, radius, alpha) in dots {
        cg.setFillColor(srgb(0x2684FF, alpha: alpha).cgColor)
        cg.fillEllipse(in: CGRect(
            x: arrowCenterX + dx - radius,
            y: arrowY - radius,
            width: radius * 2,
            height: radius * 2
        ))
    }

    cg.saveGState()
    cg.setStrokeColor(srgb(0x1D78F2, alpha: 0.94).cgColor)
    cg.setLineWidth(3.0)
    cg.setLineCap(.round)
    cg.setLineJoin(.round)
    cg.beginPath()
    cg.move(to: CGPoint(x: arrowCenterX + 1, y: arrowY))
    cg.addLine(to: CGPoint(x: arrowCenterX + 29, y: arrowY))
    cg.move(to: CGPoint(x: arrowCenterX + 19, y: arrowY - 9.5))
    cg.addLine(to: CGPoint(x: arrowCenterX + 30, y: arrowY))
    cg.addLine(to: CGPoint(x: arrowCenterX + 19, y: arrowY + 9.5))
    cg.strokePath()
    cg.restoreGState()

    // 6. Bottom clean instruction line (leaves generous bottom margin even when Finder Tab Bar is visible)
    let hintText = "将 SnapCat 拖入“应用程序”以完成安装" as NSString
    let hintFont = NSFont.systemFont(ofSize: 13, weight: .regular)
    let hintAttrs: [NSAttributedString.Key: Any] = [
        .font: hintFont,
        .foregroundColor: srgb(0x475569),
    ]
    let hintSize = hintText.size(withAttributes: hintAttrs)
    hintText.draw(
        at: NSPoint(x: (width - hintSize.width) / 2.0, y: 352),
        withAttributes: hintAttrs
    )

    if includeMockIcons {
        let iconDim: CGFloat = 112
        let labelFont = NSFont.systemFont(ofSize: 12.5, weight: .medium)
        let labelAttrs: [NSAttributedString.Key: Any] = [
            .font: labelFont,
            .foregroundColor: srgb(0x111827),
        ]

        if !appIconPath.isEmpty, let appImg = NSImage(contentsOfFile: appIconPath) {
            let imgRect = CGRect(
                x: leftCenter.x - iconDim / 2.0,
                y: leftCenter.y - iconDim / 2.0,
                width: iconDim,
                height: iconDim
            )
            appImg.draw(in: imgRect)
        }

        let appLabel = "SnapCat" as NSString
        let appLabelSize = appLabel.size(withAttributes: labelAttrs)
        appLabel.draw(
            at: NSPoint(x: leftCenter.x - appLabelSize.width / 2.0, y: leftCenter.y + iconDim / 2.0 + 10),
            withAttributes: labelAttrs
        )

        let appsIcon = NSWorkspace.shared.icon(forFile: "/Applications")
        let appsRect = CGRect(
            x: rightCenter.x - iconDim / 2.0,
            y: rightCenter.y - iconDim / 2.0,
            width: iconDim,
            height: iconDim
        )
        appsIcon.draw(in: appsRect)

        let appsLabel = "Applications" as NSString
        let appsLabelSize = appsLabel.size(withAttributes: labelAttrs)
        appsLabel.draw(
            at: NSPoint(x: rightCenter.x - appsLabelSize.width / 2.0, y: rightCenter.y + iconDim / 2.0 + 10),
            withAttributes: labelAttrs
        )
    }

    NSGraphicsContext.restoreGraphicsState()
    cg.restoreGState()
    return rep
}

func savePNG(_ rep: NSBitmapImageRep, to path: String) {
    guard let data = rep.representation(using: .png, properties: [:]) else {
        fputs("Failed to encode PNG for \(path)\n", stderr)
        exit(1)
    }
    let url = URL(fileURLWithPath: path)
    do {
        try FileManager.default.createDirectory(
            at: url.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        try data.write(to: url)
    } catch {
        fputs("Failed to write \(path): \(error)\n", stderr)
        exit(1)
    }
}

let args = parseArguments()
let width: CGFloat = 660
let height: CGFloat = 432

if !args.output1x.isEmpty {
    let rep1x = renderDMGBackground(
        width: width,
        height: height,
        scale: 1.0,
        version: args.version,
        arch: args.arch,
        includeMockIcons: false,
        appIconPath: args.appIconPath,
        catTopperPath: args.catTopperPath
    )
    savePNG(rep1x, to: args.output1x)
}

if !args.output2x.isEmpty {
    let rep2x = renderDMGBackground(
        width: width,
        height: height,
        scale: 2.0,
        version: args.version,
        arch: args.arch,
        includeMockIcons: false,
        appIconPath: args.appIconPath,
        catTopperPath: args.catTopperPath
    )
    savePNG(rep2x, to: args.output2x)
}

if !args.previewOutput.isEmpty {
    let previewRep = renderDMGBackground(
        width: width,
        height: height,
        scale: 2.0,
        version: args.version,
        arch: args.arch,
        includeMockIcons: true,
        appIconPath: args.appIconPath,
        catTopperPath: args.catTopperPath
    )
    savePNG(previewRep, to: args.previewOutput)
}
