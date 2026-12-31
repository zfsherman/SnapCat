import AppKit
import SwiftUI
import XCTest
@testable import SnapCatApp

@MainActor
final class PopoverCanvasLayoutTests: XCTestCase {
    private func layout(buttonY: CGFloat = 880, anchor: CGFloat = 600) -> PopoverCanvasLayout {
        PopoverCanvasLayout(
            buttonRect: CGRect(x: anchor - 14, y: buttonY, width: 28, height: 22),
            visibleFrame: CGRect(x: 80, y: 0, width: 1200, height: buttonY)
        )
    }

    func testPresentationAnchorTracksCurrentTopEdge() {
        for (x, ratio): (CGFloat, CGFloat) in [(600, 0.5), (20, 0.12), (1278, 0.88)] {
            let canvas = layout(anchor: x)
            for width: CGFloat in [368, 445, 520] {
                let card = canvas.card(for: CGSize(width: width, height: 358))
                let anchor = canvas.presentationAnchor(for: card)
                XCTAssertEqual(anchor.x, card.rect.minX + ratio * width, accuracy: 0.001)
                XCTAssertEqual(anchor.y, card.rect.minY)
            }
        }
    }

    func testPresentationGeometryAndReducedMotion() {
        XCTAssertEqual(PopoverPose.initial, PopoverPose(scale: 0.94, offsetY: -6, alpha: 0))
        XCTAssertEqual(PopoverPose.tucked, PopoverPose(scale: 0.96, offsetY: -5, alpha: 0))
        XCTAssertLessThanOrEqual(SnapCatTokens.Motion.reducedFadeDuration, 0.08)
        for (start, end) in [(PopoverPose.initial, PopoverPose.identity), (.identity, .tucked)] {
            for i in -1...101 {
                let t = CGFloat(i) / 100
                let pose = start.interpolated(to: end, progress: t, reduced: false)
                XCTAssertGreaterThanOrEqual(SnapCatTokens.PopoverSize.shadowPadTop + pose.offsetY, 1)
                XCTAssertTrue((0.94...1).contains(pose.scale))
                XCTAssertTrue((0...1).contains(pose.alpha))
                let reduced = start.interpolated(to: end, progress: t, reduced: true)
                XCTAssertEqual(reduced, PopoverPose(scale: 1, offsetY: 0, alpha: pose.alpha))
            }
        }
    }

    func testImmediateCloseCancelsPendingAnimationAndResetsPanel() {
        _ = NSApplication.shared
        let layout = layout()
        let panel = NSPanel(contentRect: layout.frame, styleMask: .borderless, backing: .buffered, defer: true)
        let canvas = PopoverCanvasView(frame: .zero, card: layout.card(for: CGSize(width: 368, height: 358)))
        canvas.install(in: panel, layout: layout)
        let presentation = PopoverPresentation()
        presentation.close(panel: panel, canvas: canvas) {}
        let previous = presentation.presentationGeneration
        var hiddenCount = 0
        presentation.close(panel: panel, canvas: canvas, animated: false) {
            hiddenCount += 1
            XCTAssertFalse(presentation.isClosing)
            XCTAssertEqual(canvas.pose, .identity)
            XCTAssertEqual(panel.alphaValue, 1)
            XCTAssertFalse(panel.ignoresMouseEvents)
        }
        XCTAssertGreaterThan(presentation.presentationGeneration, previous)
        XCTAssertEqual(hiddenCount, 1)
    }

    func testVisiblePopoverClosesSynchronouslyAndReopens() async throws {
        _ = NSApplication.shared
        let layout = layout(anchor: -2000)
        let panel = NSPanel(contentRect: layout.frame, styleMask: .borderless, backing: .buffered, defer: true)
        let canvas = PopoverCanvasView(frame: .zero, card: layout.card(for: CGSize(width: 368, height: 358)))
        canvas.install(in: panel, layout: layout)
        panel.setFrameOrigin(CGPoint(x: -100000, y: -100000))
        let presentation = PopoverPresentation()
        defer { presentation.close(panel: panel, canvas: canvas, animated: false) {} }
        panel.orderFront(nil)
        XCTAssertTrue(panel.isVisible)
        var hidden = false
        presentation.close(panel: panel, canvas: canvas, animated: false) { hidden = true }
        XCTAssertTrue(hidden)
        XCTAssertFalse(panel.isVisible)
        presentation.show(panel: panel, canvas: canvas) {}
        panel.orderFront(nil)
        for _ in 0..<100 where canvas.pose != .identity {
            try await Task.sleep(for: .milliseconds(20))
        }
        XCTAssertTrue(panel.isVisible)
        XCTAssertFalse(presentation.isClosing)
        XCTAssertFalse(panel.ignoresMouseEvents)
        XCTAssertEqual(panel.alphaValue, 1)
        XCTAssertEqual(canvas.pose, .identity)
    }

    func testFloatingBodySharesAnchorThroughoutMorph() {
        XCTAssertEqual(SnapCatTokens.PopoverSize.arrowHeight, 0)
        XCTAssertEqual(SnapCatTokens.PopoverSize.menuBarGap, 7)
        XCTAssertEqual(SnapCatTokens.Radius.popover, 20)
        let canvas = layout(anchor: 600.5)
        XCTAssertEqual(canvas.frame.size, CGSize(width: 592, height: 633))
        XCTAssertEqual(canvas.frame.maxY, 880)
        for width: CGFloat in [368, 427.5, 520] {
            let card = canvas.card(for: CGSize(width: width, height: 358))
            let frame = card.screenFrame(in: canvas.frame)
            XCTAssertEqual(frame.midX, 600.5)
            XCTAssertEqual(frame.maxY, 873)
            XCTAssertEqual(frame.size, CGSize(width: width, height: 358))
            XCTAssertEqual(card.rect.minY, 7)
        }
    }

    func testRoundedCornersGapAndShadowsPassThroughCanvas() {
        _ = NSApplication.shared
        let canvas = layout()
        let card = canvas.card(for: CGSize(width: 368, height: 358))
        let view = PopoverCanvasView(frame: CGRect(origin: .zero, size: canvas.frame.size), card: card)
        let parent = NSView(frame: view.bounds)
        parent.addSubview(view)
        let r = card.rect
        func check(_ point: CGPoint, _ expected: Bool) {
            XCTAssertEqual(card.contains(point), expected, "\(point)")
            XCTAssertEqual(view.hitTest(view.convert(point, to: parent)) != nil, expected, "\(point)")
        }
        for y in 0..<7 { check(CGPoint(x: r.midX, y: CGFloat(y) + 0.5), false) }
        for x in [r.minX + 1, r.maxX - 1] {
            for y in [r.minY + 1, r.maxY - 1] { check(CGPoint(x: x, y: y), false) }
        }
        check(CGPoint(x: r.midX, y: r.minY + 1), true)
        check(CGPoint(x: r.minX + 55, y: r.minY + 1), true)
        check(CGPoint(x: r.midX, y: r.maxY + 3), false)
        check(CGPoint(x: r.minX - 1, y: r.midY), false)
        check(CGPoint(x: r.midX, y: r.midY), true)
    }

    func testVeryShortScreensReleaseShadowBeforeShrinkingBody() {
        for (height, cap, bottom): (CGFloat, CGFloat, CGFloat) in [
            (500, 439, 46), (220, 180, 25), (195, 180, 0), (151, 136, 0), (55, 40, 0), (16, 1, 0)
        ] {
            let canvas = layout(buttonY: height)
            let card = canvas.card(for: CGSize(width: 520, height: 496))
            XCTAssertEqual(canvas.frame.maxY, height)
            XCTAssertEqual(canvas.maxCardHeight, cap)
            XCTAssertEqual(card.rect.height, cap)
            XCTAssertEqual(canvas.frame.height - card.rect.maxY, bottom)
            XCTAssertEqual(canvas.frame.minY, 8)
            XCTAssertNil(canvas.expandedIfNeeded(for: 650))
        }
    }

    func testSideDockClampsBodyAndReanchorsAfterStatusItemChanges() throws {
        let left = layout(anchor: 12)
        let right = try XCTUnwrap(left.reanchoredIfNeeded(
            buttonRect: CGRect(x: 1340, y: 880, width: 74, height: 22),
            visibleFrame: CGRect(x: 0, y: 0, width: 1210, height: 880), requiredHeight: 496
        ))
        for width: CGFloat in [368, 414, 520] {
            let size = CGSize(width: width, height: 358)
            XCTAssertEqual(left.card(for: size).screenFrame(in: left.frame).minX, 90)
            XCTAssertEqual(right.card(for: size).screenFrame(in: right.frame).maxX, 1200)
        }
        let expanded = try XCTUnwrap(right.expandedIfNeeded(for: 615.1))
        XCTAssertEqual(expanded.maxCardHeight, 616)
        XCTAssertEqual(expanded.frame.maxY, right.frame.maxY)
    }

    func testShadowIsHollowAndAccessibilityBackgroundIsSolid() throws {
        _ = NSApplication.shared
        let rect = CGRect(x: 36, y: 7, width: 368, height: 358)
        for dark in [false, true] {
            let palette = PopoverAppearance(dark: dark, solid: true, reduceMotion: false, pixel: 0.5)
            let shadow = ImageRenderer(content: PopoverShadow(rect: rect)
                .frame(width: 440, height: 411)
                .environment(\.popoverAppearance, palette))
            let pixels = NSBitmapImageRep(cgImage: try XCTUnwrap(shadow.cgImage))
            XCTAssertEqual(pixels.colorAt(x: 220, y: 180)?.alphaComponent, 0)
            XCTAssertEqual(pixels.colorAt(x: 37, y: 180)?.alphaComponent, 0)
            XCTAssertGreaterThan(try XCTUnwrap(pixels.colorAt(x: 34, y: 180)).alphaComponent, 0.02)
            let solid = ImageRenderer(content: PopoverBackdrop(size: rect.size)
                .frame(width: rect.width, height: rect.height)
                .environment(\.popoverAppearance, palette))
            let surface = NSBitmapImageRep(cgImage: try XCTUnwrap(solid.cgImage))
            XCTAssertEqual(surface.colorAt(x: 184, y: 179)?.alphaComponent, 1)
            XCTAssertEqual(surface.colorAt(x: 0, y: 0)?.alphaComponent, 0)
        }
    }

    func testFrostedFallbackUsesActiveMaskedWindowMaterial() throws {
        _ = NSApplication.shared
        func frost(in view: NSView) -> NSVisualEffectView? {
            if let effect = view as? PopoverFrost.Background { return effect }
            return view.subviews.lazy.compactMap { frost(in: $0) }.first
        }
        for dark in [false, true] {
            let size = CGSize(width: dark ? 520 : 368, height: dark ? 380 : 358)
            let hosting = NSHostingView(rootView: PopoverFrost(dark: dark, size: size, pixel: 0.5)
                .frame(width: size.width, height: size.height))
            hosting.frame = CGRect(origin: .zero, size: size)
            hosting.layoutSubtreeIfNeeded()
            let effect = try XCTUnwrap(frost(in: hosting))
            XCTAssertEqual(effect.material, dark ? .hudWindow : .popover)
            XCTAssertEqual(effect.state, .active)
            XCTAssertEqual(effect.blendingMode, .behindWindow)
            let mask = try XCTUnwrap(effect.maskImage)
            XCTAssertEqual(mask.size, size)
            let pixels = NSBitmapImageRep(cgImage: try XCTUnwrap(mask.cgImage(forProposedRect: nil, context: nil, hints: nil)))
            XCTAssertEqual(pixels.colorAt(x: 0, y: 0)?.alphaComponent, 0)
            XCTAssertEqual(pixels.colorAt(x: 100, y: 100)?.alphaComponent, 1)
        }
    }
}
