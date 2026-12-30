import AppKit
import CoreGraphics
import ImageIO
import SwiftUI
import XCTest
import SnapCatCore
@testable import SnapCatApp

@MainActor
final class RecentCaptureTileHitTestTests: XCTestCase {
    private final class MockActions: SnapCatAppActions {
        var settings: AppSettings = AppSettings()
        var recentCaptures: [RecentCaptureItem] = []
        var permissions: PermissionSnapshot = PermissionSnapshot(screenRecording: .granted, microphone: .granted)
        var recordingSnapshot: RecordingSessionSnapshot = RecordingSessionSnapshot()
        var availableMicrophones: [AudioInputDevice] = []
        var updateState: UpdateButtonState = .hidden

        var screenshotStarts = 0
        var recordingStarts = 0
        var outputOpens = 0
        var copiedItems: [UUID] = []
        var revealedURLs: [URL] = []

        func startScreenshotFlow() { screenshotStarts += 1 }
        func startRecordingPrepFlow() { recordingStarts += 1 }
        func openPreferences(tab: WorkbenchTab) {}
        func toggleRecordingPause() {}
        func toggleSystemAudioMute() {}
        func toggleMicrophoneMute() {}
        func stopRecording() {}
        func pruneMissingRecentCaptures() {}
        func copyRecentCapture(_ item: RecentCaptureItem) { copiedItems.append(item.id) }
        func revealInFinder(_ url: URL) { revealedURLs.append(url) }
        func openOutputDirectory() { outputOpens += 1 }
        func chooseDefaultOutputDirectory() {}
        func updateScreenshotHotkey(_ binding: HotkeyBinding) -> Bool { true }
        func updateRecordingHotkey(_ binding: HotkeyBinding) -> Bool { true }
        func resetHotkeysToDefault() {}
        func updateSettings(_ mutate: (inout AppSettings) -> Void) {}
        func requestPermission(_ kind: PermissionKind, sourceRowScreenRect: CGRect?) {}
        func relaunchAndContinuePermissionFlow() {}
        func dismissPermissionTracker() {}
        func cancelPendingPermissionFlow() {}
        func refreshPermissionsNow() {}
        func completeShortcutOnboarding(_ outcome: ShortcutOnboardingOutcome) {}
        func triggerRestartToUpdate() {}
        func requestQuit() {}
    }

    private func writeSolidPNG(to url: URL, width: Int, height: Int, r: CGFloat, g: CGFloat, b: CGFloat) throws -> Int64 {
        let colorSpace = CGColorSpaceCreateDeviceRGB()
        let ctx = try XCTUnwrap(CGContext(
            data: nil,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: colorSpace,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ))
        ctx.setFillColor(red: r, green: g, blue: b, alpha: 1.0)
        ctx.fill(CGRect(x: 0, y: 0, width: width, height: height))
        let cg = try XCTUnwrap(ctx.makeImage())
        try AnnotationRenderer.writePNG(cg, to: url)
        return Int64(try Data(contentsOf: url).count)
    }

    private func makeItem(
        dir: URL,
        name: String,
        kind: CaptureKind = .screenshot,
        width: Int,
        height: Int,
        r: CGFloat,
        g: CGFloat,
        b: CGFloat
    ) throws -> RecentCaptureItem {
        let url = dir.appendingPathComponent(name)
        let bytes = try writeSolidPNG(to: url, width: width, height: height, r: r, g: g, b: b)
        return RecentCaptureItem(
            id: UUID(),
            kind: kind,
            createdAt: Date(),
            fileURL: url,
            fileSizeBytes: bytes,
            pixelSize: PixelSize(width: width, height: height),
            durationSeconds: kind == .recording ? 12.0 : nil
        )
    }

    private func sendClick(in window: NSWindow, topDownPoint: NSPoint, windowHeight: CGFloat, baseSeq: Int) {
        let pt = NSPoint(x: topDownPoint.x, y: windowHeight - topDownPoint.y)
        for (i, eventType) in [NSEvent.EventType.leftMouseDown, .leftMouseUp].enumerated() {
            guard let ev = NSEvent.mouseEvent(
                with: eventType,
                location: pt,
                modifierFlags: [],
                timestamp: ProcessInfo.processInfo.systemUptime,
                windowNumber: window.windowNumber,
                context: nil,
                eventNumber: baseSeq + i,
                clickCount: 1,
                pressure: i == 0 ? 1.0 : 0.0
            ) else { continue }
            window.sendEvent(ev)
            RunLoop.main.run(until: Date().addingTimeInterval(0.02))
        }
    }

    private func collectDescendantViewFrames(in view: NSView, relativeTo root: NSView) -> [CGRect] {
        var rects: [CGRect] = []
        for sub in view.subviews {
            rects.append(sub.convert(sub.bounds, to: root))
            rects.append(contentsOf: collectDescendantViewFrames(in: sub, relativeTo: root))
        }
        return rects
    }

    private func collectDescendantTrackingRects(in view: NSView, relativeTo root: NSView) -> [CGRect] {
        var rects: [CGRect] = []
        for sub in view.subviews {
            for ta in sub.trackingAreas {
                rects.append(sub.convert(ta.rect, to: root))
            }
            rects.append(contentsOf: collectDescendantTrackingRects(in: sub, relativeTo: root))
        }
        return rects
    }

    func testInterruptiblePanelPresentation() throws {
        try XCTSkipIf(
            ProcessInfo.processInfo.environment["CI"] == "true",
            "Headless CI runners have no display VSync / CADisplayLink tick"
        )
        _ = NSApplication.shared
        NSApp.setActivationPolicy(.prohibited)
        let actions = MockActions()
        let state = MenuBarPopoverState(
            settings: actions.settings, recentCaptures: [], permissions: actions.permissions,
            recordingSnapshot: actions.recordingSnapshot, availableMicrophones: []
        )
        let canvas = PopoverCanvasLayout(
            buttonRect: CGRect(x: 1400, y: 880, width: 28, height: 22),
            visibleFrame: CGRect(x: 0, y: 0, width: 1440, height: 875)
        )
        let container = PopoverCanvasView(frame: CGRect(origin: .zero, size: canvas.frame.size),
                                          card: canvas.card(for: state.targetPopoverSize))
        let hosting = NSHostingView(rootView: MenuBarPopoverView(
            state: state, actions: actions, canvas: canvas, onCardChanged: { [weak container] in container?.card = $0 },
            onRequestCollapse: {}, onRequestSwitchTab: { _ in }, onRequestOpenSettings: { _ in }
        ))
        hosting.sizingOptions = []
        hosting.frame = container.bounds
        container.addSubview(hosting)
        let panel = NSPanel(contentRect: CGRect(origin: CGPoint(x: -5000, y: -5000), size: canvas.frame.size),
                            styleMask: [.borderless], backing: .buffered, defer: false)
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        container.install(in: panel, layout: canvas)
        defer { panel.orderOut(nil) }
        let driver = PopoverPresentation()
        var hidden = 0
        func waitForFrame(_ predicate: () -> Bool) {
            let deadline = Date().addingTimeInterval(1)
            while !predicate(), Date() < deadline {
                RunLoop.main.run(until: Date().addingTimeInterval(0.004))
            }
            XCTAssertTrue(predicate())
        }
        func glass(in view: NSView) -> NSView? {
            if #available(macOS 26.0, *), view is NSGlassEffectView { return view }
            return view.subviews.lazy.compactMap { glass(in: $0) }.first
        }
        func checkFrame() throws {
            let stage = try XCTUnwrap(panel.contentView)
            stage.layoutSubtreeIfNeeded()
            stage.displayIfNeeded()
            let pose = container.pose
            let rect = container.convert(container.card.rect, to: stage)
            print("Panel sample", pose, rect, panel.alphaValue)
            XCTAssertEqual(rect.minY, 7 + pose.offsetY, accuracy: 0.01)
            XCTAssertEqual(rect.width, container.card.rect.width * pose.scale, accuracy: 0.01)
            XCTAssertEqual(panel.alphaValue, pose.alpha, accuracy: 0.005)
            XCTAssertTrue((0..<1).contains(pose.alpha))
            XCTAssertGreaterThan(pose.alpha, 0)
            XCTAssertEqual(hosting.bounds.size, canvas.frame.size)
            if #available(macOS 26.0, *), !state.displayOptions.reduceTransparency,
               !state.displayOptions.increaseContrast {
                let effect = try XCTUnwrap(glass(in: hosting))
                let material = effect.convert(effect.bounds, to: stage)
                let layer = try XCTUnwrap(effect.layer)
                let stageLayer = try XCTUnwrap(stage.layer)
                let composed = layer.convert(layer.bounds, to: stageLayer)
                print("Panel glass", material, "layer", composed)
                XCTAssertEqual(composed.width, rect.width, accuracy: 1)
                XCTAssertEqual(composed.height, rect.height, accuracy: 1)
                XCTAssertFalse(layer.shouldRasterize)
                XCTAssertEqual(material.minX, rect.minX, accuracy: 1)
                XCTAssertEqual(material.minY, rect.minY, accuracy: 1)
                XCTAssertEqual(material.width, rect.width, accuracy: 1)
                XCTAssertEqual(material.height, rect.height, accuracy: 1)
            }
        }
        panel.contentView?.layoutSubtreeIfNeeded()
        driver.show(panel: panel, canvas: container, onFrame: {})
        panel.orderBack(nil)
        waitForFrame { container.pose.alpha > 0.25 }
        try checkFrame()
        let opening = container.pose
        driver.close(panel: panel, canvas: container) { hidden += 1 }
        XCTAssertTrue(panel.ignoresMouseEvents)
        XCTAssertEqual(container.pose, opening)
        let closingGeneration = driver.presentationGeneration
        waitForFrame { container.pose.alpha < opening.alpha * 0.8 }
        try checkFrame()
        let closing = container.pose
        driver.show(panel: panel, canvas: container) { panel.ignoresMouseEvents = false }
        XCTAssertEqual(container.pose, closing)
        XCTAssertGreaterThan(driver.presentationGeneration, closingGeneration)
        state.expandedTab = .general
        driver.show(panel: panel, canvas: container, onFrame: {})
        XCTAssertEqual(container.pose, closing)
        waitForFrame { container.pose == .identity }
        XCTAssertTrue(panel.isVisible)
        XCTAssertFalse(panel.ignoresMouseEvents)
        XCTAssertEqual(hidden, 0)
        XCTAssertEqual(panel.alphaValue, 1)
        driver.close(panel: panel, canvas: container) { hidden += 1 }
        waitForFrame { container.pose.alpha < 0.9 }
        try checkFrame()
        if !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
            XCTAssertLessThan(container.pose.scale, 1)
            XCTAssertGreaterThan(container.pose.scale, 0.96)
        }
        waitForFrame { !panel.isVisible }
        XCTAssertEqual(hidden, 1)
        XCTAssertEqual(container.pose, .identity)
        XCTAssertEqual(panel.alphaValue, 1)
        XCTAssertFalse(panel.ignoresMouseEvents)
    }

    func testOffscreenPopoverMeasurementsAndMaterialSwitching() throws {
        _ = NSApplication.shared
        NSApp.setActivationPolicy(.prohibited)
        let actions = MockActions()
        let state = MenuBarPopoverState(
            settings: actions.settings, recentCaptures: [], permissions: actions.permissions,
            recordingSnapshot: actions.recordingSnapshot, availableMicrophones: []
        )
        let canvas = PopoverCanvasLayout(
            buttonRect: CGRect(x: 500, y: 880, width: 28, height: 22),
            visibleFrame: CGRect(x: 0, y: 0, width: 1440, height: 875)
        )
        let container = PopoverCanvasView(frame: CGRect(origin: .zero, size: canvas.frame.size),
                                          card: canvas.card(for: state.targetPopoverSize))
        let hosting = NSHostingView(rootView: MenuBarPopoverView(
            state: state, actions: actions, canvas: canvas, onCardChanged: { [weak container] in container?.card = $0 },
            onRequestCollapse: {}, onRequestSwitchTab: { _ in }, onRequestOpenSettings: { _ in }
        ))
        hosting.sizingOptions = []
        hosting.frame = container.bounds
        container.addSubview(hosting)
        let panel = NSPanel(contentRect: CGRect(origin: CGPoint(x: -5000, y: -5000), size: canvas.frame.size),
                            styleMask: [.borderless], backing: .buffered, defer: false)
        panel.alphaValue = 0
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        container.install(in: panel, layout: canvas)
        panel.orderBack(nil)
        defer { panel.orderOut(nil) }

        func settle(_ seconds: TimeInterval = 0.45) {
            container.layoutSubtreeIfNeeded()
            RunLoop.main.run(until: Date().addingTimeInterval(seconds))
            container.layoutSubtreeIfNeeded()
            container.displayIfNeeded()
        }
        func effects<T: NSView>(_ type: T.Type, in root: NSView) -> [T] {
            root.subviews.flatMap { view -> [T] in
                if let effect = view as? T { return [effect] }
                return effects(type, in: view)
            }
        }
        let systemSolid = state.displayOptions.reduceTransparency || state.displayOptions.increaseContrast
        var original: NSView?
        func verifyGlass() throws {
            guard #available(macOS 26.0, *), !systemSolid else { return }
            let glasses = effects(NSGlassEffectView.self, in: hosting)
            XCTAssertEqual(glasses.count, 1)
            let glass = try XCTUnwrap(glasses.first)
            XCTAssertEqual(glass.style, .regular)
            XCTAssertEqual(glass.cornerRadius, 20)
            XCTAssertNil(glass.tintColor)
            XCTAssertNil(glass.hitTest(.zero))
            if let original { XCTAssertTrue(glass === original) } else { original = glass }
            let frame = glass.convert(glass.bounds, to: container)
            print("Popover NSGlassEffectView \(ObjectIdentifier(glass)) style=\(glass.style.rawValue) radius=\(glass.cornerRadius) frame=\(frame)")
            XCTAssertEqual(frame.minX, container.card.rect.minX, accuracy: 1)
            XCTAssertEqual(frame.minY, container.card.rect.minY, accuracy: 1)
            XCTAssertEqual(frame.width, container.card.rect.width, accuracy: 1)
            XCTAssertEqual(frame.height, container.card.rect.height, accuracy: 1)
        }
        func verify(_ height: CGFloat) throws {
            settle()
            let measured = state.expandedTab.map { state.measuredSettingsContentHeight[$0] ?? 0 }
                ?? state.measuredMenuContentHeight
            print("Popover measured height=\(measured), expected=\(height)")
            XCTAssertEqual(ceil(measured), height)
            XCTAssertEqual(container.card.rect.height, height, accuracy: 0.5)
            XCTAssertEqual(container.card.rect.width, state.expandedTab == nil ? 368 : 520, accuracy: 0.5)
            try verifyGlass()
        }
        try verify(358)
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        for count in 1...4 {
            state.recentCaptures.append(try makeItem(dir: dir, name: "\(count).png", width: 200, height: 120,
                                                     r: 0.3, g: 0.5, b: 0.9))
            if count == 2 { try verify(362) }
        }
        try verify(500)
        state.expandedTab = .general
        settle(0.09)
        try verifyGlass()
        try verify(380)
        state.expandedTab = .recording
        try verify(496)
        state.expandedTab = .permissions
        try verify(263)
        state.permissions = PermissionSnapshot(screenRecording: .needsRelaunch, microphone: .notGranted)
        try verify(322)
        state.expandedTab = nil
        try verify(500)

        state.displayOptions.reduceTransparency = true
        settle(0.15)
        if #available(macOS 26.0, *) { XCTAssertTrue(effects(NSGlassEffectView.self, in: hosting).isEmpty) }
        XCTAssertTrue(effects(NSVisualEffectView.self, in: hosting).isEmpty)
        state.displayOptions.reduceTransparency = false
        state.displayOptions.increaseContrast = true
        settle(0.15)
        if #available(macOS 26.0, *) { XCTAssertTrue(effects(NSGlassEffectView.self, in: hosting).isEmpty) }
        NSWorkspace.shared.notificationCenter.post(name: NSWorkspace.accessibilityDisplayOptionsDidChangeNotification,
                                                   object: NSWorkspace.shared)
        settle(0.05)
        XCTAssertEqual(state.displayOptions, .current)
        state.displayOptions.reduceMotion = true
        original = nil
        state.expandedTab = .general
        settle(0.12)
        XCTAssertEqual(container.card.rect.size, CGSize(width: 520, height: 380))
        try verifyGlass()

        // Exercise both fixed-header scrolling and whole-document scrolling.
        // Resizing the viewport must not pollute the intrinsic height caches.
        state.expandedTab = .recording
        for buttonY: CGFloat in [500, 55] {
            let short = PopoverCanvasLayout(
                buttonRect: CGRect(x: 500, y: buttonY, width: 28, height: 22),
                visibleFrame: CGRect(x: 0, y: 0, width: 1440, height: buttonY)
            )
            state.canvasLayout = short
            panel.setContentSize(short.frame.size)
            container.updateLayout(short)
            settle(0.20)
            XCTAssertEqual(container.card.rect.height, short.maxCardHeight)
            XCTAssertEqual(state.measuredSettingsContentHeight[.recording], 496)
            try verifyGlass()
        }
        state.expandedTab = nil
        settle(0.15)
        XCTAssertEqual(container.card.rect.height, 40)
        XCTAssertEqual(state.measuredMenuContentHeight, 500)
        try verifyGlass()
    }

    func testTallAndWideThumbnailsDoNotStealHeroOrFooterClicksInMenuBarPopover() throws {
        _ = NSApplication.shared
        NSApp.setActivationPolicy(.prohibited)

        let tempDir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: tempDir) }

        // Row 0: col 0 = 180x600 tall, col 1 = 600x180 wide
        // Row 1: col 0 = 200x800 (1:4) tall, col 1 = 486x204 wide (QA-18-DESKTOP ratio)
        let item1 = try makeItem(dir: tempDir, name: "tall1.png", width: 180, height: 600, r: 0.2, g: 0.6, b: 0.2)
        let item2 = try makeItem(dir: tempDir, name: "wide2.png", width: 600, height: 180, r: 0.2, g: 0.2, b: 0.8)
        let item3 = try makeItem(dir: tempDir, name: "tall3.png", width: 200, height: 800, r: 0.8, g: 0.2, b: 0.2)
        let item4 = try makeItem(dir: tempDir, name: "wide4.png", width: 486, height: 204, r: 0.8, g: 0.5, b: 0.1)

        let actions = MockActions()
        actions.recentCaptures = [item1, item2, item3, item4]
        let state = MenuBarPopoverState(
            expandedTab: nil,
            settings: AppSettings(),
            recentCaptures: actions.recentCaptures,
            permissions: actions.permissions,
            recordingSnapshot: RecordingSessionSnapshot(),
            availableMicrophones: []
        )
        let canvas = PopoverCanvasLayout(
            buttonRect: CGRect(x: 500, y: 880, width: 28, height: 22),
            visibleFrame: CGRect(x: 0, y: 0, width: 1440, height: 875)
        )
        state.canvasLayout = canvas
        var presentedCard = canvas.card(for: state.targetPopoverSize)

        let rootView = MenuBarPopoverView(
            state: state,
            actions: actions,
            canvas: canvas,
            onCardChanged: { presentedCard = $0 },
            onRequestCollapse: {},
            onRequestSwitchTab: { _ in },
            onRequestOpenSettings: { _ in }
        )

        let hosting = NSHostingView(rootView: rootView)
        hosting.sizingOptions = []
        hosting.frame = CGRect(origin: .zero, size: canvas.frame.size)

        let window = NSWindow(
            contentRect: NSRect(x: -5000, y: -5000, width: canvas.frame.width, height: canvas.frame.height),
            styleMask: [.borderless],
            backing: .buffered,
            defer: false
        )
        window.alphaValue = 0
        window.contentView = hosting
        window.orderBack(nil)
        hosting.layoutSubtreeIfNeeded()
        hosting.displayIfNeeded()

        RunLoop.main.run(until: Date().addingTimeInterval(0.35))
        hosting.layoutSubtreeIfNeeded()
        hosting.displayIfNeeded()
        RunLoop.main.run(until: Date().addingTimeInterval(0.1))

        let cardOriginX = presentedCard.rect.minX
        let cardBodyTopY = presentedCard.rect.minY

        // Hero tile 1 ("开始截图"): padding 16 from left & top, size 162x78
        let heroLeftCenter = NSPoint(x: cardOriginX + 16 + 81, y: cardBodyTopY + 16 + 39)
        sendClick(in: window, topDownPoint: heroLeftCenter, windowHeight: canvas.frame.height, baseSeq: 1)
        XCTAssertEqual(actions.screenshotStarts, 1, "Tall thumbnail in column 0 must not steal clicks from top-left hero tile")

        // Hero tile 2 ("开始录屏")
        let heroRightCenter = NSPoint(x: cardOriginX + 190 + 81, y: cardBodyTopY + 16 + 39)
        sendClick(in: window, topDownPoint: heroRightCenter, windowHeight: canvas.frame.height, baseSeq: 10)
        XCTAssertEqual(actions.recordingStarts, 1, "Top-right hero tile must receive clicks")

        // Footer output directory row: 38pt tall, sitting 45pt above card bottom
        let footerCenter = NSPoint(x: cardOriginX + 100, y: presentedCard.rect.maxY - 45 - 19)
        sendClick(in: window, topDownPoint: footerCenter, windowHeight: canvas.frame.height, baseSeq: 20)
        XCTAssertEqual(actions.outputOpens, 1, "Tall thumbnail must not block clicks on footer output directory row")

        window.orderOut(nil)
    }

    func testAdjacentWideAndTallRecentCaptureTilesDoNotOverlapHitTargetsOrTrackingAreas() throws {
        _ = NSApplication.shared
        NSApp.setActivationPolicy(.prohibited)

        let tempDir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: tempDir) }

        // Row 0: card1 (normal 16:10) + card2 (486x204 exact QA-18-DESKTOP wide screenshot)
        // Row 1: card3 (180x600 ultra-tall) + card4 (800x200 4:1 ultra-wide)
        let card1Item = try makeItem(dir: tempDir, name: "card1.png", width: 320, height: 200, r: 0.8, g: 0.2, b: 0.2)
        let card2Item = try makeItem(dir: tempDir, name: "card2.png", width: 486, height: 204, r: 0.2, g: 0.2, b: 0.8)
        let card3Item = try makeItem(dir: tempDir, name: "card3.png", width: 180, height: 600, r: 0.2, g: 0.7, b: 0.2)
        let card4Item = try makeItem(dir: tempDir, name: "card4.png", width: 800, height: 200, r: 0.9, g: 0.5, b: 0.1)

        var copyCounts: [String: Int] = [:]
        var revealCounts: [String: Int] = [:]
        var tileTapCounts: [String: Int] = [:]

        let gridView = VStack(alignment: .leading, spacing: 16) {
            HStack(spacing: 12) {
                RecentCaptureTile(
                    item: card1Item,
                    onCopy: { copyCounts["card1", default: 0] += 1 },
                    onReveal: { revealCounts["card1", default: 0] += 1 },
                    initialHovered: true
                )
                .simultaneousGesture(TapGesture().onEnded { tileTapCounts["card1", default: 0] += 1 })

                RecentCaptureTile(
                    item: card2Item,
                    onCopy: { copyCounts["card2", default: 0] += 1 },
                    onReveal: { revealCounts["card2", default: 0] += 1 },
                    initialHovered: true
                )
                .simultaneousGesture(TapGesture().onEnded { tileTapCounts["card2", default: 0] += 1 })
            }
            HStack(spacing: 12) {
                RecentCaptureTile(
                    item: card3Item,
                    onCopy: { copyCounts["card3", default: 0] += 1 },
                    onReveal: { revealCounts["card3", default: 0] += 1 },
                    initialHovered: true
                )
                .simultaneousGesture(TapGesture().onEnded { tileTapCounts["card3", default: 0] += 1 })

                RecentCaptureTile(
                    item: card4Item,
                    onCopy: { copyCounts["card4", default: 0] += 1 },
                    onReveal: { revealCounts["card4", default: 0] += 1 },
                    initialHovered: true
                )
                .simultaneousGesture(TapGesture().onEnded { tileTapCounts["card4", default: 0] += 1 })
            }
        }
        .padding(16)
        .frame(width: 368, alignment: .topLeading)

        let hosting = NSHostingView(rootView: gridView)
        let fitting = hosting.fittingSize
        hosting.frame = CGRect(origin: .zero, size: fitting)

        let window = NSWindow(
            contentRect: NSRect(x: -5000, y: -5000, width: fitting.width, height: fitting.height),
            styleMask: [.borderless],
            backing: .buffered,
            defer: false
        )
        window.alphaValue = 0
        window.contentView = hosting
        window.orderBack(nil)
        hosting.layoutSubtreeIfNeeded()
        hosting.displayIfNeeded()

        RunLoop.main.run(until: Date().addingTimeInterval(0.35))
        hosting.layoutSubtreeIfNeeded()
        hosting.displayIfNeeded()
        RunLoop.main.run(until: Date().addingTimeInterval(0.1))

        let card1ThumbRect = CGRect(x: 16, y: 16, width: 162, height: 101)
        let card2ThumbRect = CGRect(x: 190, y: 16, width: 162, height: 101)
        let row1TopY = fitting.height - 16 - 101 - 6 - 15 // approximate; derive directly from subviews below
        _ = row1TopY

        // Verify all descendant AppKit subviews (and any trackingAreas) stay strictly within their own 162x101 tile bounds
        // and never cross the 12pt horizontal gap (x: 178..<190) or bleed from card2 into card1.
        let descendantFrames = collectDescendantViewFrames(in: hosting, relativeTo: hosting)
        let horizontalGapBand = CGRect(x: card1ThumbRect.maxX + 0.5, y: 0, width: 11.0, height: fitting.height)
        for frame in descendantFrames {
            XCTAssertFalse(
                frame.intersects(horizontalGapBand),
                "Descendant view frame \(frame) must not cross the 12pt horizontal gap \(horizontalGapBand)"
            )
            XCTAssertFalse(
                frame.intersects(card1ThumbRect) && frame.intersects(card2ThumbRect),
                "Descendant view frame \(frame) must never overlap both card1 and card2"
            )
        }
        let descendantTracking = collectDescendantTrackingRects(in: hosting, relativeTo: hosting)
        for rect in descendantTracking {
            XCTAssertFalse(
                rect.intersects(horizontalGapBand),
                "Descendant trackingArea \(rect) must not cross the 12pt horizontal gap"
            )
            XCTAssertFalse(
                rect.intersects(card1ThumbRect) && rect.intersects(card2ThumbRect),
                "Descendant trackingArea \(rect) must never overlap both card1 and card2"
            )
        }

        // Exact QA-18-DESKTOP point: card1 right-bottom folder button (card1.maxX - 14, card1.maxY - 14) = (164, 103)
        // Click 4 times consecutively to assert 4/4 hit rate on card1 and 0 leakage to card2.
        let card1FolderPt = NSPoint(x: card1ThumbRect.maxX - 14, y: card1ThumbRect.maxY - 14)
        for i in 0..<4 {
            sendClick(in: window, topDownPoint: card1FolderPt, windowHeight: fitting.height, baseSeq: 100 + i * 2)
        }
        XCTAssertEqual(revealCounts["card1"], 4, "card1 bottom-right folder button must receive all 4 clicks")
        XCTAssertNil(revealCounts["card2"], "card2 must never intercept card1 folder button clicks")
        XCTAssertNil(tileTapCounts["card2"], "card2 thumbnail must never intercept clicks inside card1")

        // Card1 copy button
        let card1CopyPt = NSPoint(x: card1ThumbRect.maxX - 42, y: card1ThumbRect.maxY - 14)
        sendClick(in: window, topDownPoint: card1CopyPt, windowHeight: fitting.height, baseSeq: 120)
        XCTAssertEqual(copyCounts["card1"], 1, "card1 copy button must remain clickable")

        // 12pt horizontal gap between card1 and card2 must hit NEITHER card
        tileTapCounts.removeAll()
        let gap12Pt = NSPoint(x: card1ThumbRect.maxX + 6, y: card1ThumbRect.midY)
        sendClick(in: window, topDownPoint: gap12Pt, windowHeight: fitting.height, baseSeq: 130)
        XCTAssertTrue(tileTapCounts.isEmpty, "12pt horizontal gap between card1 and card2 must not hit any card, got \(tileTapCounts)")

        // Derive row 1 top Y accurately from row 0 height:
        // Find the bottom-most _NSGraphicsView tile rect in col 0 (which is card3's 162x101 tile)
        let col0Tiles = descendantFrames.filter { abs($0.minX - 16) < 1 && abs($0.width - 162) < 1 && abs($0.height - 101) < 1 }
        let card3ThumbRect = try XCTUnwrap(col0Tiles.max(by: { $0.minY < $1.minY }))
        XCTAssertGreaterThan(card3ThumbRect.minY, card1ThumbRect.maxY + 16, "Row 1 must sit cleanly below Row 0 + label + 16pt vertical gap")

        // Vertical gap between row 0 (including its caption) and row 1 must hit NEITHER card1 nor card3
        tileTapCounts.removeAll()
        let verticalGapPt = NSPoint(x: card3ThumbRect.midX, y: card3ThumbRect.minY - 8)
        sendClick(in: window, topDownPoint: verticalGapPt, windowHeight: fitting.height, baseSeq: 140)
        XCTAssertTrue(tileTapCounts.isEmpty, "16pt vertical gap above tall card3 must not hit any card, got \(tileTapCounts)")

        // Card3 bottom-right folder button (immediately left of 800x200 4:1 ultra-wide card4!)
        let card3FolderPt = NSPoint(x: card3ThumbRect.maxX - 14, y: card3ThumbRect.maxY - 14)
        sendClick(in: window, topDownPoint: card3FolderPt, windowHeight: fitting.height, baseSeq: 150)
        XCTAssertEqual(revealCounts["card3"], 1, "card3 folder button must receive clicks even next to 4:1 ultra-wide card4")
        XCTAssertNil(tileTapCounts["card4"], "4:1 ultra-wide card4 must never intercept clicks inside card3")

        // Card2 & Card4 folder buttons themselves must still work
        let card2FolderPt = NSPoint(x: card2ThumbRect.maxX - 14, y: card2ThumbRect.maxY - 14)
        sendClick(in: window, topDownPoint: card2FolderPt, windowHeight: fitting.height, baseSeq: 160)
        XCTAssertEqual(revealCounts["card2"], 1, "card2 folder button must work")

        let card4ThumbRect = CGRect(x: 190, y: card3ThumbRect.minY, width: 162, height: 101)
        let card4FolderPt = NSPoint(x: card4ThumbRect.maxX - 14, y: card4ThumbRect.maxY - 14)
        sendClick(in: window, topDownPoint: card4FolderPt, windowHeight: fitting.height, baseSeq: 170)
        XCTAssertEqual(revealCounts["card4"], 1, "card4 folder button must work")

        window.orderOut(nil)
    }

    func testVideoTilePlayBadgeDoesNotBlockActionCapsuleOrOverflow() throws {
        _ = NSApplication.shared
        NSApp.setActivationPolicy(.prohibited)

        let tempDir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: tempDir) }

        let videoURL = tempDir.appendingPathComponent("clip.mp4")
        try Data([0]).write(to: videoURL)
        let videoItem = RecentCaptureItem(
            id: UUID(),
            kind: .recording,
            createdAt: Date(),
            fileURL: videoURL,
            fileSizeBytes: 1,
            pixelSize: PixelSize(width: 1920, height: 1080),
            durationSeconds: 9.0
        )

        var copied = 0
        var revealed = 0
        let hosting = NSHostingView(
            rootView: RecentCaptureTile(
                item: videoItem,
                onCopy: { copied += 1 },
                onReveal: { revealed += 1 },
                initialHovered: true
            )
            .padding(16)
        )
        let fitting = hosting.fittingSize
        hosting.frame = CGRect(origin: .zero, size: fitting)

        let window = NSWindow(
            contentRect: NSRect(x: -5000, y: -5000, width: fitting.width, height: fitting.height),
            styleMask: [.borderless],
            backing: .buffered,
            defer: false
        )
        window.alphaValue = 0
        window.contentView = hosting
        window.orderBack(nil)
        hosting.layoutSubtreeIfNeeded()
        RunLoop.main.run(until: Date().addingTimeInterval(0.08))

        let tileRect = CGRect(x: 16, y: 16, width: 162, height: 101)
        for frame in collectDescendantViewFrames(in: hosting, relativeTo: hosting) {
            XCTAssertTrue(tileRect.insetBy(dx: -1, dy: -1).contains(frame), "Video tile subview \(frame) must stay inside \(tileRect)")
        }
        sendClick(in: window, topDownPoint: NSPoint(x: tileRect.maxX - 42, y: tileRect.maxY - 14), windowHeight: fitting.height, baseSeq: 1)
        sendClick(in: window, topDownPoint: NSPoint(x: tileRect.maxX - 14, y: tileRect.maxY - 14), windowHeight: fitting.height, baseSeq: 5)
        XCTAssertEqual(copied, 1)
        XCTAssertEqual(revealed, 1)

        window.orderOut(nil)
    }
}

#if SWIFT_PACKAGE && DEBUG
extension RecentCaptureTileHitTestTests {
    func testRecordingControlGeometry() {
        XCTAssertEqual(FPSSegmentedControl.offset(for: .fps30), 0)
        XCTAssertEqual(FPSSegmentedControl.offset(for: .fps60), 62)
        for reduced in [false, true] {
            for pressed in [false, true] {
                for on in [false, true] {
                    let thumb = SwitchThumb(isOn: on, pressed: pressed, reduceMotion: reduced)
                    XCTAssertEqual(thumb.width, pressed && !reduced ? 18 : 15)
                    XCTAssertEqual(on ? thumb.x + thumb.width : thumb.x, on ? 31 : 3)
                    XCTAssertGreaterThanOrEqual(thumb.x, 3)
                    XCTAssertLessThanOrEqual(thumb.x + thumb.width, 31)
                }
            }
        }
    }

    func testRecordingMotionInPopover() throws {
        try XCTSkipIf(
            ProcessInfo.processInfo.environment["CI"] == "true",
            "Headless CI runners have no display VSync for SwiftUI intermediate animation frames"
        )
        _ = NSApplication.shared
        let actions = MockActions()
        let state = MenuBarPopoverState(
            expandedTab: .recording, settings: actions.settings, recentCaptures: [],
            permissions: actions.permissions, recordingSnapshot: actions.recordingSnapshot, availableMicrophones: []
        )
        state.displayOptions.reduceMotion = false
        state.settings.recordingFPS = .fps30
        state.settings.countdownEnabled = false
        state.settings.showCursorInRecording = true
        let canvas = PopoverCanvasLayout(
            buttonRect: CGRect(x: 500, y: 880, width: 28, height: 22),
            visibleFrame: CGRect(x: 0, y: 0, width: 1440, height: 875)
        )
        let recorder = MotionRecorder()
        var samples: [String: [CGFloat]] { recorder.samples }
        var cards: [CGRect] = []
        let root = MenuBarPopoverView(
            state: state, actions: actions, canvas: canvas, onCardChanged: { cards.append($0.rect) },
            onRequestCollapse: {}, onRequestSwitchTab: { _ in }, onRequestOpenSettings: { _ in }
        )
        .environment(\.motionSample, recorder)
        let host = NSHostingView(rootView: root)
        host.sizingOptions = []
        let panel = NSPanel(contentRect: CGRect(origin: CGPoint(x: -5000, y: -5000), size: canvas.frame.size),
                            styleMask: [.borderless], backing: .buffered, defer: false)
        panel.alphaValue = 0
        let container = PopoverCanvasView(frame: CGRect(origin: .zero, size: canvas.frame.size),
                                          card: canvas.card(for: state.targetPopoverSize))
        host.frame = container.bounds
        container.addSubview(host)
        container.install(in: panel, layout: canvas)
        panel.orderBack(nil)
        defer { panel.orderOut(nil) }
        func render(_ ticks: Int = 45) {
            for _ in 0..<ticks {
                host.layoutSubtreeIfNeeded()
                host.displayIfNeeded()
                RunLoop.main.run(until: Date().addingTimeInterval(0.01))
            }
        }
        render()
        let keys = ["fps", "录制前倒计时 3 秒", "显示悬浮控制条", "录制时显示光标", "系统音频", "麦克风", "cursor"]
        func change() {
            state.settings.recordingFPS = state.settings.recordingFPS == .fps30 ? .fps60 : .fps30
            state.settings.countdownEnabled.toggle()
            state.settings.showFloatingControlBar.toggle()
            state.settings.defaultCaptureSystemAudio.toggle()
            state.settings.defaultCaptureMicrophone.toggle()
        }
        // Production settings refresh has no explicit animation.
        change()
        render()
        state.settings.showCursorInRecording = false
        render()
        for key in keys {
            let frames = try XCTUnwrap(samples[key])
            let first = try XCTUnwrap(frames.first)
            let last = try XCTUnwrap(frames.last)
            let middle = try XCTUnwrap(frames.first { abs($0 - first) > 1 && abs($0 - last) > 1 }, key)
            print("Motion \(key) samples=\(frames.count) x=\(first) → \(middle) → \(last)")
            XCTAssertEqual(abs(last - first), key == "fps" ? 62 : key == "cursor" ? 36 : 13, accuracy: 0.01)
        }
        // A caller-supplied transaction must also survive the shell, before local springs.
        state.settings.showCursorInRecording = true
        render()
        recorder.samples.removeAll()
        withAnimation(.linear(duration: 0.3)) { change() }
        render(5)
        XCTAssertTrue(samples["incoming"]?.contains(1) == true)
        let turningPoint = try XCTUnwrap(samples["fps"]?.last)
        XCTAssertTrue(turningPoint > 0 && turningPoint < 62)
        change()
        render()
        XCTAssertEqual(try XCTUnwrap(samples["fps"]?.last), 62, accuracy: 0.01)
        print("Inherited animation and reversal at x=\(turningPoint) → 62")
        state.expandedTab = .general
        render()
        XCTAssertGreaterThan(samples["nav"]?.count ?? 0, 2)
        XCTAssertTrue(cards.contains { $0.height > 380 && $0.height < 496 })
        state.displayOptions.reduceMotion = true
        render()
        recorder.samples.removeAll()
        state.expandedTab = .recording
        render()
        XCTAssertEqual(samples["nav"], [76])
        recorder.samples.removeAll()
        change()
        render()
        state.settings.showCursorInRecording = false
        render()
        for key in keys {
            XCTAssertEqual(samples[key]?.count, 1, key)
        }
    }
}
#endif
