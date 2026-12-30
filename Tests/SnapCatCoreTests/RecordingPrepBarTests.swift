import AppKit
import SnapCatCore
import SwiftUI
import XCTest
@testable import SnapCatApp

@MainActor
final class RecordingPrepBarTests: XCTestCase {
    func testSegmentsAndReselection() {
        for compact in [false, true] {
            var calls: [RecordingPrepMode] = []
            for mode in [RecordingPrepMode.region, .fullScreen] {
                let control = RecordingModeControl(selection: mode, compact: compact) { calls.append($0) }
                let width: CGFloat = compact ? 104 : 136
                XCTAssertEqual(control.segmentWidth * 2 + 6, width)
                XCTAssertEqual(control.offset, mode == .region ? 0 : (width - 6) / 2)
                XCTAssertLessThanOrEqual(3 + control.offset + control.segmentWidth, width - 3)
                control.activate(mode)
            }
            XCTAssertEqual(calls, [.region, .fullScreen])
        }
    }

    func testReduceMotion() {
        for motion in PrepMotion.allCases {
            XCTAssertNil(motion.animation(reduceMotion: true))
            XCTAssertNotNil(motion.animation(reduceMotion: false))
        }
        XCTAssertEqual(SwitchThumb(isOn: true, pressed: true, reduceMotion: true).width, 15)
    }

    func testCompactThreshold() {
        let flow = RecordingFlowController()
        let draft = RecordingPrepDraft(settings: AppSettings(), microphones: [], flow: flow)
        for width: CGFloat in [812, 900, 977, 978, 1440] {
            let view = RecordingPrepBarView(draft: draft, screenWidth: width, regions: PrepBarRegions())
            for mic in [true, false] {
                draft.settings.defaultCaptureMicrophone = mic
                XCTAssertEqual(view.compact, width < 978)
            }
        }
    }

    func testPrepCanvasMotionAndHitTesting() throws {
        _ = NSApplication.shared
        let screen = try XCTUnwrap(NSScreen.main)
        let flow = RecordingFlowController()
        let draft = RecordingPrepDraft(settings: AppSettings(), microphones: [], flow: flow)
        draft.settings.defaultCaptureMicrophone = false
        let canvas = PrepCanvas(screen: screen, id: 1, draft: draft)
        let host = canvas.bar
        let regions = host.rootView.regions
        let panel = NSPanel(contentRect: CGRect(origin: CGPoint(x: -8000, y: -8000), size: canvas.bounds.size),
                            styleMask: [.borderless], backing: .buffered, defer: false)
        panel.alphaValue = 0
        panel.contentView = canvas
        panel.orderBack(nil)
        defer { panel.orderOut(nil) }
        func descendants(_ view: NSView) -> [NSView] {
            view.subviews.flatMap { [$0] + descendants($0) }
        }
        var frames = [CGRect]()
        var widths = [CGFloat]()
        var glass = [CGFloat]()
        func render(_ ticks: Int = 75) {
            for _ in 0..<ticks {
                RunLoop.main.run(until: Date().addingTimeInterval(0.01))
                canvas.layoutSubtreeIfNeeded()
                host.displayIfNeeded()
                frames.append(host.frame)
                widths.append(regions.capsule.width)
                if let effect = descendants(host).compactMap({ $0 as? NSVisualEffectView })
                    .first(where: { $0.bounds.height == 50 }) {
                    glass.append(effect.bounds.width)
                    XCTAssertEqual(effect.bounds.width, regions.capsule.width, accuracy: 1)
                }
            }
        }
        render(12)
        let closed = regions.capsule
        XCTAssertEqual(closed.height, 50)
        XCTAssertEqual(host.frame.maxY, canvas.bounds.maxY - 40)
        XCTAssertLessThanOrEqual(host.frame.width, screen.frame.width - 24)
        let center = host.convert(CGPoint(x: closed.midX, y: closed.midY), to: canvas)
        XCTAssertTrue(canvas.overBar(center))
        XCTAssertNotNil(host.hitTest(center))
        for x in [closed.minX - 5, closed.maxX + 5] {
            let point = host.convert(CGPoint(x: x, y: closed.midY), to: canvas)
            XCTAssertFalse(canvas.overBar(point))
            XCTAssertNil(host.hitTest(point))
            XCTAssertTrue(canvas.hitTest(point) === canvas)
            XCTAssertEqual(canvas.cursor(at: point, resizing: nil, dragging: false), .crosshair)
        }
        let anchors = SelectionHandle.anchors(CGRect(x: 20, y: 20, width: 200, height: 100))
        XCTAssertEqual(anchors.count, 8)
        for (handle, point) in anchors {
            XCTAssertEqual(SelectionHandle.hitTest(point, in: CGRect(x: 20, y: 20, width: 200, height: 100)), handle)
            XCTAssertEqual(canvas.cursor(at: center, resizing: handle, dragging: true), handle.resizeCursor)
        }
        XCTAssertEqual(canvas.cursor(at: center, resizing: nil, dragging: true), .crosshair)
        draft.message = "请开启麦克风权限"
        draft.repair = .permissions
        render(8)
        let error = host.convert(CGPoint(x: regions.error.midX, y: regions.error.midY), to: canvas)
        XCTAssertTrue(canvas.overBar(error))
        XCTAssertNotNil(host.hitTest(error))
        XCTAssertEqual(regions.capsule.width, closed.width, accuracy: 0.01)
        widths.removeAll()
        draft.settings.defaultCaptureMicrophone = true
        render()
        XCTAssertFalse(canvas.overBar(error))
        XCTAssertNil(host.hitTest(error))
        XCTAssertEqual(regions.capsule.width, closed.width + 167, accuracy: 1)
        XCTAssertEqual(regions.capsule.midX, closed.midX, accuracy: 0.5)
        let popup = try XCTUnwrap(descendants(host).compactMap { $0 as? NSPopUpButton }.first)
        XCTAssertTrue(popup.isEnabled)
        XCTAssertTrue(zip(widths, widths.dropFirst()).allSatisfy { $0 <= $1 + 0.01 })
        print("Prep host \(host.frame) capsule \(closed) expanded \(regions.capsule.width) opening samples \(Set(widths).count) glass \(Set(glass).count)")
        if !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
            XCTAssertGreaterThan(Set(widths).count, 3)
            if !NSWorkspace.shared.accessibilityDisplayShouldReduceTransparency {
                XCTAssertGreaterThan(Set(glass).count, 3)
            }
        }
        widths.removeAll()
        draft.settings.defaultCaptureMicrophone = false
        render()
        XCTAssertTrue(zip(widths, widths.dropFirst()).allSatisfy { $0 + 0.01 >= $1 })
        XCTAssertFalse(popup.isEnabled)
        XCTAssertFalse(popup.isAccessibilityElement())
        XCTAssertFalse(popup.canBecomeKeyView)
        XCTAssertEqual(regions.capsule.width, closed.width, accuracy: 0.01)
        if !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
            XCTAssertGreaterThan(Set(widths).count, 3)
        }
        draft.settings.defaultCaptureMicrophone = true
        render(6)
        let turningWidth = regions.capsule.width
        draft.settings.defaultCaptureMicrophone = false
        render()
        XCTAssertEqual(regions.capsule.width, closed.width, accuracy: 0.01)
        print("Reversal at \(turningWidth) → \(regions.capsule.width), host frames \(frames.count)")
        XCTAssertTrue(frames.allSatisfy { $0 == host.frame })
    }
}
