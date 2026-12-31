import AppKit
import CoreGraphics
import Foundation
import ImageIO
import Testing
@testable import SnapCatCore
@testable import SnapCatApp

@Suite("AnnotationEngineTests")
struct AnnotationEngineTests {

    // MARK: - SelectionGeometry Tests

    @Test("AppKit global, display-local, and Retina pixel coordinate conversions")
    func coordinateConversions() {
        let primaryFrame = CGRect(x: 0, y: 0, width: 1440, height: 900)

        // CoreGraphics global (top-left) <-> AppKit global (bottom-left)
        let cgWindow = CGRect(x: 100, y: 120, width: 500, height: 300)
        let appKitWindow = SelectionGeometry.appKitRect(
            fromCGGlobalRect: cgWindow,
            primaryDisplayHeight: primaryFrame.height
        )
        #expect(appKitWindow == CGRect(x: 100, y: 480, width: 500, height: 300))
        #expect(
            SelectionGeometry.cgGlobalRect(
                fromAppKitRect: appKitWindow,
                primaryDisplayHeight: primaryFrame.height
            ) == cgWindow
        )

        // Secondary display to the right and shifted vertically
        let secondaryFrame = CGRect(x: 1440, y: -180, width: 1280, height: 1080)
        let globalPoint = CGPoint(x: 1540, y: 800) // 100 pt from left, 100 pt from top (maxY = 900)
        let localPoint = SelectionGeometry.displayLocalPoint(
            fromAppKitGlobalPoint: globalPoint,
            displayFrame: secondaryFrame
        )
        #expect(localPoint == CGPoint(x: 100, y: 100))
        #expect(
            SelectionGeometry.appKitGlobalPoint(
                fromDisplayLocalPoint: localPoint,
                displayFrame: secondaryFrame
            ) == globalPoint
        )

        let globalRect = CGRect(x: 1540, y: 500, width: 400, height: 300)
        let localRect = SelectionGeometry.displayLocalRect(
            fromAppKitGlobalRect: globalRect,
            displayFrame: secondaryFrame
        )
        #expect(localRect == CGRect(x: 100, y: 100, width: 400, height: 300))
        #expect(
            SelectionGeometry.appKitGlobalRect(
                fromDisplayLocalRect: localRect,
                displayFrame: secondaryFrame
            ) == globalRect
        )

        // Retina 2× conversion & edge clamping
        let pixelRect = SelectionGeometry.imagePixelRect(
            fromDisplayLocalRect: CGRect(x: -10, y: 50.2, width: 120.4, height: 900),
            scaleFactor: 2.0,
            imageWidth: 2560,
            imageHeight: 1600
        )
        #expect(pixelRect.minX == 0)
        #expect(pixelRect.minY == 100)
        #expect(pixelRect.maxX == 221)
        #expect(pixelRect.maxY == 1600)

        let roundTrip = SelectionGeometry.displayLocalRect(
            fromImagePixelRect: CGRect(x: 600, y: 348, width: 1840, height: 1080),
            scaleFactor: 2.0
        )
        #expect(roundTrip == CGRect(x: 300, y: 174, width: 920, height: 540))
    }

    @Test("Normalized rect supports reverse drags and clamping")
    func normalizedRectReverseDrag() {
        let bounds = CGRect(x: 0, y: 0, width: 1000, height: 600)

        let reversed = SelectionGeometry.normalizedRect(
            from: CGPoint(x: 420, y: 350),
            to: CGPoint(x: 120, y: 90),
            clampedTo: bounds
        )
        #expect(reversed == CGRect(x: 120, y: 90, width: 300, height: 260))

        let clamped = SelectionGeometry.normalizedRect(
            from: CGPoint(x: 1100, y: -40),
            to: CGPoint(x: 800, y: 200),
            clampedTo: bounds
        )
        #expect(clamped == CGRect(x: 800, y: 0, width: 200, height: 200))
    }

    @Test("All 8 handles resize cleanly while keeping opposite edges anchored", arguments: SelectionHandle.allCases)
    func resizeAllEightHandles(handle: SelectionHandle) {
        let bounds = CGRect(x: 0, y: 0, width: 800, height: 600)
        let original = CGRect(x: 200, y: 150, width: 300, height: 200)
        let minSize = CGSize(width: 40, height: 30)

        // Pull sharply beyond the opposite edge and out of bounds to confirm no jumping.
        let extremeDelta = CGSize(
            width: handle == .topLeft || handle == .left || handle == .bottomLeft ? 900 : -900,
            height: handle == .topLeft || handle == .top || handle == .topRight ? 900 : -900
        )
        let resized = SelectionGeometry.resizedRect(
            from: original,
            handle: handle,
            delta: extremeDelta,
            bounds: bounds,
            minimumSize: minSize
        )

        #expect(bounds.contains(resized))
        #expect(resized.width >= minSize.width)
        #expect(resized.height >= minSize.height)

        switch handle {
        case .topLeft:
            #expect(resized.maxX == original.maxX)
            #expect(resized.maxY == original.maxY)
        case .top:
            #expect(resized.minX == original.minX)
            #expect(resized.maxX == original.maxX)
            #expect(resized.maxY == original.maxY)
        case .topRight:
            #expect(resized.minX == original.minX)
            #expect(resized.maxY == original.maxY)
        case .right:
            #expect(resized.minX == original.minX)
            #expect(resized.minY == original.minY)
            #expect(resized.maxY == original.maxY)
        case .bottomRight:
            #expect(resized.minX == original.minX)
            #expect(resized.minY == original.minY)
        case .bottom:
            #expect(resized.minX == original.minX)
            #expect(resized.maxX == original.maxX)
            #expect(resized.minY == original.minY)
        case .bottomLeft:
            #expect(resized.maxX == original.maxX)
            #expect(resized.minY == original.minY)
        case .left:
            #expect(resized.maxX == original.maxX)
            #expect(resized.minY == original.minY)
            #expect(resized.maxY == original.maxY)
        }
    }

    @Test("Moving selection clamps to display bounds without shrinking")
    func movedRectClamping() {
        let bounds = CGRect(x: 0, y: 0, width: 1000, height: 700)
        let rect = CGRect(x: 100, y: 120, width: 300, height: 200)

        let movedOut = SelectionGeometry.movedRect(rect, delta: CGSize(width: 900, height: -300), bounds: bounds)
        #expect(movedOut == CGRect(x: 700, y: 0, width: 300, height: 200))
    }

    @Test("Topmost window hit-test picks smallest zIndex and excludes SnapCat PID")
    func topmostWindowHitTest() {
        let selfPID: pid_t = 4242
        let windows = [
            WindowCandidate(windowID: 1, ownerPID: selfPID, ownerName: "SnapCat", title: "Overlay", frame: CGRect(x: 0, y: 0, width: 1000, height: 800), zIndex: 0),
            WindowCandidate(windowID: 2, ownerPID: 100, ownerName: "Safari", title: "Docs", frame: CGRect(x: 100, y: 100, width: 600, height: 400), zIndex: 2),
            WindowCandidate(windowID: 3, ownerPID: 200, ownerName: "Xcode", title: "SnapCat", frame: CGRect(x: 200, y: 150, width: 500, height: 350), zIndex: 1),
            WindowCandidate(windowID: 4, ownerPID: 300, ownerName: "Finder", title: "Downloads", frame: CGRect(x: 800, y: 500, width: 200, height: 200), zIndex: 3)
        ]

        let hit = SelectionGeometry.topmostWindow(at: CGPoint(x: 250, y: 250), in: windows, excludingPID: selfPID)
        #expect(hit?.windowID == 3)
        #expect(hit?.ownerName == "Xcode")

        let miss = SelectionGeometry.topmostWindow(at: CGPoint(x: 50, y: 50), in: windows, excludingPID: selfPID)
        #expect(miss == nil)
    }

    @Test("1:1 optical magnifier samples exact sRGB pixels and safely black-fills out-of-bounds edges")
    func magnifierExactSampling() throws {
        // 30×22 checkerboard with alternating 1×1 known sRGB colors.
        let width = 30
        let height = 22
        let colorA: (UInt8, UInt8, UInt8) = (96, 68, 161)   // #6044A1 from DESIGN.md
        let colorB: (UInt8, UInt8, UInt8) = (201, 163, 255) // #C9A3FF from DESIGN.md
        let checkerboard = try makeCheckerboardImage(
            width: width,
            height: height,
            cellSize: 1,
            colorA: colorA,
            colorB: colorB
        )

        // Sample interior even-sum pixel (colorA)
        let interiorA = SelectionGeometry.sampleMagnifier(from: checkerboard, atImagePixelX: 14, y: 10)
        #expect(interiorA.pixelX == 14)
        #expect(interiorA.pixelY == 10)
        #expect(interiorA.red == colorA.0)
        #expect(interiorA.green == colorA.1)
        #expect(interiorA.blue == colorA.2)
        #expect(interiorA.hexString == "#6044A1")

        let patch = try #require(interiorA.patchImage)
        #expect(patch.width == 15)
        #expect(patch.height == 11)
        let patchPixels = try readRGBA8Pixels(from: patch)
        // Center of 15×11 patch is (7, 5); adjacent right pixel (8, 5) must be colorB!
        #expect(pixelRGB(in: patchPixels, width: 15, x: 7, y: 5) == [colorA.0, colorA.1, colorA.2])
        #expect(pixelRGB(in: patchPixels, width: 15, x: 8, y: 5) == [colorB.0, colorB.1, colorB.2])

        // Sample top-left corner (0, 0): out-of-bounds top-left area of patch must be solid black (0, 0, 0)
        let corner = SelectionGeometry.sampleMagnifier(from: checkerboard, atImagePixelX: 0, y: 0)
        #expect(corner.red == colorA.0)
        #expect(corner.green == colorA.1)
        #expect(corner.blue == colorA.2)
        let cornerPatch = try #require(corner.patchImage)
        let cornerPixels = try readRGBA8Pixels(from: cornerPatch)
        #expect(pixelRGB(in: cornerPixels, width: 15, x: 0, y: 0) == [0, 0, 0])
        #expect(pixelRGB(in: cornerPixels, width: 15, x: 7, y: 5) == [colorA.0, colorA.1, colorA.2])
        #expect(pixelRGB(in: cornerPixels, width: 15, x: 8, y: 5) == [colorB.0, colorB.1, colorB.2])
    }

    @Test("Toolbar placement prefers below, flips above, then docks inside free edge")
    func toolbarPlacementEdges() {
        let display = CGRect(x: 0, y: 0, width: 1440, height: 900)
        let toolbarSize = CGSize(width: 460, height: 46)
        let popoverSize = CGSize(width: 280, height: 40)

        // 1. Comfortable room below -> docks below, right-aligned
        let midSelection = CGRect(x: 300, y: 174, width: 920, height: 540)
        let below = SelectionGeometry.toolbarPlacement(
            selectionRect: midSelection,
            toolbarSize: toolbarSize,
            popoverSize: popoverSize,
            displayBounds: display,
            margin: 10
        )
        #expect(below.edge == .bottom)
        #expect(below.toolbarFrame.maxX == midSelection.maxX)
        #expect(below.toolbarFrame.minY == midSelection.maxY + 12)
        #expect(below.popoverFrame?.maxX == below.toolbarFrame.maxX)
        #expect(below.popoverFrame?.minY == below.toolbarFrame.maxY + 10)

        // 2. Near bottom edge -> entire group flips above selection
        let lowSelection = CGRect(x: 300, y: 400, width: 920, height: 460)
        let above = SelectionGeometry.toolbarPlacement(
            selectionRect: lowSelection,
            toolbarSize: toolbarSize,
            popoverSize: popoverSize,
            displayBounds: display,
            margin: 10
        )
        #expect(above.edge == .top)
        #expect(above.toolbarFrame.maxY == lowSelection.minY - 12)
        #expect((above.popoverFrame?.maxY ?? 0) == above.toolbarFrame.minY - 10)
        #expect((above.popoverFrame?.minY ?? -1) >= 10)

        // 3. Near full-height selection -> docks inside free edge respecting margin
        let tallSelection = CGRect(x: 20, y: 10, width: 1400, height: 880)
        let inside = SelectionGeometry.toolbarPlacement(
            selectionRect: tallSelection,
            toolbarSize: toolbarSize,
            popoverSize: popoverSize,
            displayBounds: display,
            margin: 10
        )
        #expect(inside.edge == .insideBottom || inside.edge == .insideTop)
        #expect(display.insetBy(dx: 10, dy: 10).contains(inside.toolbarFrame))
        if let pop = inside.popoverFrame {
            #expect(display.insetBy(dx: 10, dy: 10).contains(pop))
        }
    }

    // MARK: - AnnotationDocument Tests

    @Test("AnnotationDocument undo/redo clears redo stack on new edit and keeps step numbers contiguous")
    func documentUndoRedoAndStepNumbers() {
        var doc = AnnotationDocument()
        #expect(!doc.canUndo)
        #expect(!doc.canRedo)
        #expect(doc.nextStepNumber == 1)

        let rectItem = AnnotationItem(
            tool: .rectangle,
            color: .red,
            startPoint: CGPoint(x: 10, y: 10),
            endPoint: CGPoint(x: 80, y: 60)
        )
        doc.append(rectItem)
        #expect(doc.canUndo)
        #expect(!doc.canRedo)
        #expect(doc.nextStepNumber == 1)

        doc.updateLast { $0.endPoint = CGPoint(x: 100, y: 70) }
        #expect(doc.items.last?.endPoint == CGPoint(x: 100, y: 70))

        let step1 = doc.appendStepNumber(at: CGPoint(x: 20, y: 20), color: .red)
        let step2 = doc.appendStepNumber(at: CGPoint(x: 50, y: 20), color: .blue)
        #expect(step1.stepNumber == 1)
        #expect(step2.stepNumber == 2)
        #expect(doc.nextStepNumber == 3)

        // Undo step 2 -> nextStepNumber MUST drop back to 2 (no skipped number!)
        let undone = doc.undo()
        #expect(undone?.id == step2.id)
        #expect(doc.canRedo)
        #expect(doc.nextStepNumber == 2)

        // Redo restores step 2 -> nextStepNumber returns to 3
        let redone = doc.redo()
        #expect(redone?.id == step2.id)
        #expect(!doc.canRedo)
        #expect(doc.nextStepNumber == 3)

        // Undo step 2 again, add a new step -> gets number 2 and clears redoStack
        doc.undo()
        #expect(doc.canRedo)
        let replacementStep = doc.appendStepNumber(at: CGPoint(x: 90, y: 90), color: .green)
        #expect(replacementStep.stepNumber == 2)
        #expect(!doc.canRedo)
        #expect(doc.nextStepNumber == 3)

        doc.clear()
        #expect(doc.items.isEmpty)
        #expect(!doc.canUndo)
        #expect(!doc.canRedo)
        #expect(doc.nextStepNumber == 1)
    }

    // MARK: - AnnotationRenderer Tests

    @Test("All 8 annotation tools modify only their target regions and output exact Retina pixel size")
    func renderAllEightToolsIndividually() throws {
        let renderer = AnnotationRenderer()
        let base = try makeCheckerboardImage(
            width: 400,
            height: 300,
            cellSize: 4,
            colorA: (245, 245, 247),
            colorB: (20, 24, 30)
        )
        let basePixels = try readRGBA8Pixels(from: base)
        let fullCrop = CGRect(x: 0, y: 0, width: 400, height: 300)

        let items: [(String, AnnotationItem, CGRect)] = [
            (
                "rectangle",
                AnnotationItem(tool: .rectangle, color: .red, sizePreset: .medium, startPoint: CGPoint(x: 20, y: 20), endPoint: CGPoint(x: 80, y: 60)),
                CGRect(x: 24, y: 24, width: 144, height: 112)
            ),
            (
                "ellipse",
                AnnotationItem(tool: .ellipse, color: .blue, sizePreset: .large, startPoint: CGPoint(x: 20, y: 20), endPoint: CGPoint(x: 80, y: 60)),
                CGRect(x: 24, y: 24, width: 144, height: 112)
            ),
            (
                "arrow",
                AnnotationItem(tool: .arrow, color: .green, sizePreset: .medium, startPoint: CGPoint(x: 20, y: 50), endPoint: CGPoint(x: 110, y: 50)),
                CGRect(x: 24, y: 64, width: 212, height: 76)
            ),
            (
                "brush",
                AnnotationItem(
                    tool: .brush,
                    color: .orange,
                    sizePreset: .large,
                    points: [CGPoint(x: 25, y: 30), CGPoint(x: 55, y: 65), CGPoint(x: 90, y: 40)]
                ),
                CGRect(x: 34, y: 44, width: 164, height: 108)
            ),
            (
                "text",
                AnnotationItem(
                    tool: .text,
                    color: .purple,
                    sizePreset: .large,
                    startPoint: CGPoint(x: 25, y: 25),
                    endPoint: CGPoint(x: 150, y: 90),
                    text: "SnapCat 标注\n第二行"
                ),
                CGRect(x: 36, y: 40, width: 280, height: 160)
            ),
            (
                "mosaic",
                AnnotationItem(tool: .mosaic, sizePreset: .large, startPoint: CGPoint(x: 30, y: 30), endPoint: CGPoint(x: 90, y: 80)),
                CGRect(x: 60, y: 60, width: 120, height: 100)
            ),
            (
                "blur",
                AnnotationItem(tool: .blur, sizePreset: .large, startPoint: CGPoint(x: 30, y: 30), endPoint: CGPoint(x: 90, y: 80)),
                CGRect(x: 60, y: 60, width: 120, height: 100)
            ),
            (
                "stepNumber",
                AnnotationItem(tool: .stepNumber, color: .yellow, sizePreset: .large, startPoint: CGPoint(x: 60, y: 60), endPoint: CGPoint(x: 60, y: 60), stepNumber: 12),
                CGRect(x: 76, y: 76, width: 88, height: 88)
            )
        ]

        for (name, item, regionInPixels) in items {
            let output = try renderer.render(
                baseImage: base,
                cropRectInImagePixels: fullCrop,
                scaleFactor: 2.0,
                items: [item]
            )
            #expect(output.width == 400, "Output width mismatch for \(name)")
            #expect(output.height == 300, "Output height mismatch for \(name)")

            let outPixels = try readRGBA8Pixels(from: output)
            let changedInside = countChangedPixels(
                before: basePixels,
                after: outPixels,
                width: 400,
                inRect: regionInPixels
            )
            #expect(changedInside > 50, "Expected \(name) to modify pixels inside target region")

            // Untouched bottom-right corner must remain strictly identical to base image!
            let untouchedCorner = CGRect(x: 340, y: 240, width: 55, height: 55)
            let changedOutside = countChangedPixels(
                before: basePixels,
                after: outPixels,
                width: 400,
                inRect: untouchedCorner
            )
            #expect(changedOutside == 0, "Expected \(name) not to alter untouched corner pixels")
        }
    }

    @Test("Combined cropped render writes a valid PNG matching cropRectInImagePixels dimensions")
    func combinedCroppedRenderAndWritePNG() throws {
        let renderer = AnnotationRenderer()
        let base = try makeCheckerboardImage(
            width: 600,
            height: 400,
            cellSize: 6,
            colorA: (250, 250, 252),
            colorB: (32, 36, 44)
        )
        let cropPixels = CGRect(x: 100, y: 80, width: 400, height: 240)
        let items: [AnnotationItem] = [
            AnnotationItem(tool: .mosaic, sizePreset: .medium, startPoint: CGPoint(x: 60, y: 50), endPoint: CGPoint(x: 110, y: 90)),
            AnnotationItem(tool: .blur, sizePreset: .medium, startPoint: CGPoint(x: 120, y: 50), endPoint: CGPoint(x: 170, y: 90)),
            AnnotationItem(tool: .rectangle, color: .red, sizePreset: .medium, startPoint: CGPoint(x: 60, y: 50), endPoint: CGPoint(x: 170, y: 90)),
            AnnotationItem(tool: .arrow, color: .blue, sizePreset: .medium, startPoint: CGPoint(x: 180, y: 120), endPoint: CGPoint(x: 230, y: 70)),
            AnnotationItem(tool: .ellipse, color: .green, sizePreset: .small, startPoint: CGPoint(x: 180, y: 110), endPoint: CGPoint(x: 235, y: 150)),
            AnnotationItem(tool: .brush, color: .orange, sizePreset: .small, points: [CGPoint(x: 70, y: 120), CGPoint(x: 100, y: 140), CGPoint(x: 130, y: 115)]),
            AnnotationItem(tool: .text, color: .red, sizePreset: .medium, startPoint: CGPoint(x: 70, y: 145), text: "测试输出"),
            AnnotationItem(tool: .stepNumber, color: .red, sizePreset: .medium, startPoint: CGPoint(x: 225, y: 60), stepNumber: 1)
        ]

        let output = try renderer.render(
            baseImage: base,
            cropRectInImagePixels: cropPixels,
            scaleFactor: 2.0,
            items: items
        )
        #expect(output.width == 400)
        #expect(output.height == 240)

        let pngData = try AnnotationRenderer.pngData(from: output)
        let pngSignature: [UInt8] = [0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A]
        #expect(Array(pngData.prefix(8)) == pngSignature)

        let tempURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("SnapCat_Test_\(UUID().uuidString).png")
        defer { try? FileManager.default.removeItem(at: tempURL) }

        try AnnotationRenderer.writePNG(output, to: tempURL)
        let source = try #require(CGImageSourceCreateWithURL(tempURL as CFURL, nil))
        let decoded = try #require(CGImageSourceCreateImageAtIndex(source, 0, nil))
        #expect(decoded.width == 400)
        #expect(decoded.height == 240)
    }

    @Test("Tiny edge-flush selections stay strictly inside display bounds across all 4 edges and 4 corners")
    func tinyEdgeFlushSelectionsStayInBounds() {
        let bounds = CGRect(x: 0, y: 0, width: 800, height: 600)
        let minSize = CGSize(width: 8, height: 8)
        let cases: [(SelectionHandle, CGRect, CGSize)] = [
            // 4 edges
            (.left, CGRect(x: 0, y: 200, width: 4, height: 40), CGSize(width: 20, height: 0)),
            (.right, CGRect(x: 796, y: 200, width: 4, height: 40), CGSize(width: -20, height: 0)),
            (.top, CGRect(x: 200, y: 0, width: 40, height: 4), CGSize(width: 0, height: 20)),
            (.bottom, CGRect(x: 200, y: 596, width: 40, height: 4), CGSize(width: 0, height: -20)),
            // 4 corners
            (.topLeft, CGRect(x: 0, y: 0, width: 4, height: 4), CGSize(width: 20, height: 20)),
            (.topRight, CGRect(x: 796, y: 0, width: 4, height: 4), CGSize(width: -20, height: 20)),
            (.bottomRight, CGRect(x: 796, y: 596, width: 4, height: 4), CGSize(width: -20, height: -20)),
            (.bottomLeft, CGRect(x: 0, y: 596, width: 4, height: 4), CGSize(width: 20, height: -20))
        ]

        for (handle, original, delta) in cases {
            let resized = SelectionGeometry.resizedRect(
                from: original,
                handle: handle,
                delta: delta,
                bounds: bounds,
                minimumSize: minSize
            )
            #expect(bounds.contains(resized), "Handle \(handle) escaped bounds: \(resized)")
            #expect(resized.width > 0 && resized.height > 0)
            switch handle {
            case .left:
                #expect(resized.maxX == original.maxX)
            case .right:
                #expect(resized.minX == original.minX)
            case .top:
                #expect(resized.maxY == original.maxY)
            case .bottom:
                #expect(resized.minY == original.minY)
            case .topLeft:
                #expect(resized.maxX == original.maxX && resized.maxY == original.maxY)
            case .topRight:
                #expect(resized.minX == original.minX && resized.maxY == original.maxY)
            case .bottomRight:
                #expect(resized.minX == original.minX && resized.minY == original.minY)
            case .bottomLeft:
                #expect(resized.maxX == original.maxX && resized.minY == original.minY)
            }
        }
    }

    @Test("updateLast clears redo stack on effective edit so stale redo cannot return")
    func updateLastClearsRedoStack() {
        var doc = AnnotationDocument()
        let itemA = AnnotationItem(tool: .rectangle, color: .red, startPoint: CGPoint(x: 10, y: 10), endPoint: CGPoint(x: 60, y: 50))
        let itemB = AnnotationItem(tool: .ellipse, color: .blue, startPoint: CGPoint(x: 80, y: 20), endPoint: CGPoint(x: 140, y: 90))
        doc.append(itemA)
        doc.append(itemB)

        doc.undo()
        #expect(doc.canRedo)

        // No-op update must preserve redoStack.
        doc.updateLast(itemA)
        #expect(doc.canRedo)

        // Effective mutation via closure must clear redoStack.
        doc.updateLast { $0.endPoint = CGPoint(x: 75, y: 65) }
        #expect(!doc.canRedo)
        #expect(doc.redo() == nil)
        #expect(doc.items.count == 1)
        #expect(doc.items.first?.endPoint == CGPoint(x: 75, y: 65))

        // Same contract for item replacement overload.
        doc.append(itemB)
        doc.undo()
        #expect(doc.canRedo)
        var modifiedA = doc.items[0]
        modifiedA.color = .green
        doc.updateLast(modifiedA)
        #expect(!doc.canRedo)
        #expect(doc.redo() == nil)
        #expect(doc.items.first?.color == .green)
    }

    @Test("Redaction dots, lines and curves affect only the brushed area and fail closed")
    func redactionBrushCoverage() throws {
        let base = try makeAsymmetricCheckerboardImage(width: 240, height: 200, cellSize: 4)
        let crop = CGRect(x: 0, y: 0, width: 240, height: 200)
        let original = try readRGBA8Pixels(from: base)
        let failing = AnnotationRenderer(redactionProvider: { _, _, _, _, _ in nil })
        let start = CGPoint(x: 40, y: 40)
        let cases: [(String, [CGPoint], CGPoint, CGPoint)] = [
            ("dot", [start], start, CGPoint(x: 48, y: 48)),
            ("horizontal", [start, CGPoint(x: 160, y: 40)], CGPoint(x: 100, y: 40), CGPoint(x: 100, y: 54)),
            ("vertical", [start, CGPoint(x: 40, y: 160)], CGPoint(x: 40, y: 100), CGPoint(x: 54, y: 100)),
            ("curve", [start, CGPoint(x: 40, y: 140), CGPoint(x: 180, y: 140)],
             CGPoint(x: 110, y: 140), CGPoint(x: 130, y: 80))
        ]
        for tool in [AnnotationTool.mosaic, .blur] {
            for (name, points, inside, outside) in cases {
                let item = AnnotationItem(tool: tool, startPoint: start, endPoint: try #require(points.last), points: points)
                if name == "horizontal" { #expect(item.boundingRect.height == 0) }
                let output = try AnnotationRenderer().render(
                    baseImage: base, cropRectInImagePixels: crop, scaleFactor: 1, items: [item]
                )
                let pixels = try readRGBA8Pixels(from: output)
                func changes(around point: CGPoint, radius: CGFloat) -> Int {
                    countChangedPixels(before: original, after: pixels, width: 240,
                                       inRect: CGRect(origin: point, size: .zero).insetBy(dx: -radius, dy: -radius))
                }
                #expect(changes(around: inside, radius: 5) > 20, "\(tool) \(name) missed its target")
                #expect(changes(around: outside, radius: 1) == 0, "\(tool) \(name) exceeded its mask")
                #expect(changes(around: CGPoint(x: 210, y: 170), radius: 20) == 0)
                do {
                    _ = try failing.render(baseImage: base, cropRectInImagePixels: crop, scaleFactor: 1, items: [item])
                    Issue.record("Missing renderFailed for \(tool) \(name)")
                } catch ScreenshotError.renderFailed {}
            }
        }
    }

    @Test("Extending a horizontal mosaic stroke keeps existing cells fixed")
    func redactionBrushStableGrid() throws {
        let base = try makeAsymmetricCheckerboardImage(width: 240, height: 200, cellSize: 4)
        func pixels(endingAt x: CGFloat) throws -> [UInt8] {
            let start = CGPoint(x: 40, y: 40)
            let end = CGPoint(x: x, y: 40)
            let item = AnnotationItem(tool: .mosaic, startPoint: start, endPoint: end, points: [start, end])
            let image = try AnnotationRenderer().render(
                baseImage: base, cropRectInImagePixels: CGRect(x: 0, y: 0, width: 240, height: 200),
                scaleFactor: 1, items: [item]
            )
            return try readRGBA8Pixels(from: image)
        }
        let region = CGRect(x: 50, y: 34, width: 90, height: 12)
        let short = try pixels(endingAt: 150)
        let long = try pixels(endingAt: 160)
        let original = try readRGBA8Pixels(from: base)
        #expect(countChangedPixels(before: original, after: short, width: 240, inRect: region) > 200)
        #expect(countChangedPixels(before: short, after: long, width: 240, inRect: region) == 0)
    }

    @Test("Redaction fails closed by throwing ScreenshotError.renderFailed instead of exporting unredacted image")
    func redactionFailureThrowsInsteadOfLeakingOriginal() throws {
        let failingRenderer = AnnotationRenderer(redactionProvider: { _, _, _, _, _ in nil })
        let base = try makeAsymmetricCheckerboardImage(width: 240, height: 200, cellSize: 4)
        let crop = CGRect(x: 20, y: 20, width: 200, height: 160)

        for tool in [AnnotationTool.mosaic, .blur] {
            let item = AnnotationItem(
                tool: tool,
                sizePreset: .medium,
                startPoint: CGPoint(x: 30, y: 30),
                endPoint: CGPoint(x: 80, y: 70)
            )
            do {
                _ = try failingRenderer.render(
                    baseImage: base,
                    cropRectInImagePixels: crop,
                    scaleFactor: 2.0,
                    items: [item]
                )
                Issue.record("Expected ScreenshotError.renderFailed when \(tool) filter returns nil")
            } catch ScreenshotError.renderFailed {
                // Expected fail-closed behavior.
            } catch {
                Issue.record("Unexpected error type for \(tool): \(error)")
            }
        }
    }

    @Test("Redaction orientation stays upright with non-zero crop origin at 2x Retina (target changes, vertical mirror untouched)")
    func redactionOrientationNonZeroCropRetina() throws {
        let renderer = AnnotationRenderer()
        let base = try makeAsymmetricCheckerboardImage(width: 600, height: 480, cellSize: 4)
        let crop = CGRect(x: 80, y: 60, width: 440, height: 320)
        let croppedBase = try #require(base.cropping(to: crop))
        let baseCropPixels = try readRGBA8Pixels(from: croppedBase)

        // Target region in upper half of crop (display-local points at 2x):
        // x: [60, 140] -> crop px [40, 200]
        // y: [45, 95]  -> crop px [30, 130]
        // Disjoint vertical mirror in crop px: x [40, 200], y [190, 290]
        // Disjoint side region in crop px:     x [280, 420], y [30, 290]
        let targetInCrop = CGRect(x: 40, y: 30, width: 160, height: 100)
        let verticalMirrorInCrop = CGRect(x: 40, y: 190, width: 160, height: 100)
        let sideOutsideInCrop = CGRect(x: 280, y: 30, width: 140, height: 260)

        let cases: [(String, AnnotationItem)] = [
            (
                "rectMosaic",
                AnnotationItem(
                    tool: .mosaic,
                    sizePreset: .large,
                    startPoint: CGPoint(x: 60, y: 45),
                    endPoint: CGPoint(x: 140, y: 95)
                )
            ),
            (
                "rectBlur",
                AnnotationItem(
                    tool: .blur,
                    sizePreset: .large,
                    startPoint: CGPoint(x: 60, y: 45),
                    endPoint: CGPoint(x: 140, y: 95)
                )
            ),
            (
                "freehandMosaic",
                AnnotationItem(
                    tool: .mosaic,
                    sizePreset: .medium,
                    points: [
                        CGPoint(x: 75, y: 70),
                        CGPoint(x: 100, y: 65),
                        CGPoint(x: 125, y: 72)
                    ]
                )
            ),
            (
                "freehandBlur",
                AnnotationItem(
                    tool: .blur,
                    sizePreset: .medium,
                    points: [
                        CGPoint(x: 75, y: 70),
                        CGPoint(x: 100, y: 65),
                        CGPoint(x: 125, y: 72)
                    ]
                )
            )
        ]

        for (name, item) in cases {
            let output = try renderer.render(
                baseImage: base,
                cropRectInImagePixels: crop,
                scaleFactor: 2.0,
                items: [item]
            )
            #expect(output.width == 440, "\(name) width mismatch")
            #expect(output.height == 320, "\(name) height mismatch")

            let outPixels = try readRGBA8Pixels(from: output)
            let changedTarget = countChangedPixels(before: baseCropPixels, after: outPixels, width: 440, inRect: targetInCrop)
            let changedMirror = countChangedPixels(before: baseCropPixels, after: outPixels, width: 440, inRect: verticalMirrorInCrop)
            let changedSide = countChangedPixels(before: baseCropPixels, after: outPixels, width: 440, inRect: sideOutsideInCrop)

            #expect(changedTarget > 200, "Expected \(name) to redact pixels inside target region")
            #expect(changedMirror == 0, "Expected \(name) not to touch vertical mirror region (Y-flip check)")
            #expect(changedSide == 0, "Expected \(name) not to touch pixels outside redaction region")

            // Verify redaction sampled from the upper half (mean B ~217) rather than vertically flipped lower half (mean B ~55).
            let avgChangedBlue = averageBlueOfChangedPixels(
                before: baseCropPixels,
                after: outPixels,
                width: 440,
                inRect: targetInCrop
            )
            #expect(avgChangedBlue > 170.0, "Expected \(name) redacted pixels to sample upper-half palette (B > 170), got \(avgChangedBlue)")
        }
    }

    @Test("writePNG respects overwrite flag")
    func writePNGOverwriteBehavior() throws {
        let first = try makeCheckerboardImage(width: 40, height: 30, cellSize: 4, colorA: (255, 0, 0), colorB: (0, 0, 255))
        let second = try makeCheckerboardImage(width: 40, height: 30, cellSize: 4, colorA: (0, 255, 0), colorB: (0, 0, 0))
        let tempURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("SnapCat_Overwrite_\(UUID().uuidString).png")
        defer { try? FileManager.default.removeItem(at: tempURL) }

        try AnnotationRenderer.writePNG(first, to: tempURL, overwrite: false)
        let originalBytes = try Data(contentsOf: tempURL)

        // Writing with overwrite: false must throw and leave existing file untouched.
        do {
            try AnnotationRenderer.writePNG(second, to: tempURL, overwrite: false)
            Issue.record("Expected ScreenshotError.saveFailed when overwrite is false and file exists")
        } catch ScreenshotError.saveFailed {
            #expect(try Data(contentsOf: tempURL) == originalBytes)
        }

        // Default overwrite: true replaces existing file cleanly.
        try AnnotationRenderer.writePNG(second, to: tempURL)
        #expect(try Data(contentsOf: tempURL) != originalBytes)
    }

    // MARK: - Pixel Test Helpers

    private func makeAsymmetricCheckerboardImage(
        width: Int,
        height: Int,
        cellSize: Int
    ) throws -> CGImage {
        let bytesPerRow = width * 4
        var buffer = [UInt8](repeating: 255, count: bytesPerRow * height)
        let halfHeight = height / 2
        for y in 0..<height {
            let isTopHalf = y < halfHeight
            let colorA: (UInt8, UInt8, UInt8) = isTopHalf ? (255, 40, 180) : (255, 220, 20)
            let colorB: (UInt8, UInt8, UInt8) = isTopHalf ? (20, 220, 255) : (15, 30, 90)
            for x in 0..<width {
                let isA = ((x / cellSize) + (y / cellSize)).isMultiple(of: 2)
                let color = isA ? colorA : colorB
                let offset = y * bytesPerRow + x * 4
                buffer[offset] = color.0
                buffer[offset + 1] = color.1
                buffer[offset + 2] = color.2
                buffer[offset + 3] = 255
            }
        }
        let colorSpace = try #require(CGColorSpace(name: CGColorSpace.sRGB))
        let data = Data(buffer)
        let provider = try #require(CGDataProvider(data: data as CFData))
        return try #require(
            CGImage(
                width: width,
                height: height,
                bitsPerComponent: 8,
                bitsPerPixel: 32,
                bytesPerRow: bytesPerRow,
                space: colorSpace,
                bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue),
                provider: provider,
                decode: nil,
                shouldInterpolate: false,
                intent: .defaultIntent
            )
        )
    }

    private func makeCheckerboardImage(
        width: Int,
        height: Int,
        cellSize: Int,
        colorA: (UInt8, UInt8, UInt8),
        colorB: (UInt8, UInt8, UInt8)
    ) throws -> CGImage {
        let bytesPerRow = width * 4
        var buffer = [UInt8](repeating: 255, count: bytesPerRow * height)
        for y in 0..<height {
            for x in 0..<width {
                let isA = ((x / cellSize) + (y / cellSize)).isMultiple(of: 2)
                let color = isA ? colorA : colorB
                let offset = y * bytesPerRow + x * 4
                buffer[offset] = color.0
                buffer[offset + 1] = color.1
                buffer[offset + 2] = color.2
                buffer[offset + 3] = 255
            }
        }
        let colorSpace = try #require(CGColorSpace(name: CGColorSpace.sRGB))
        let data = Data(buffer)
        let provider = try #require(CGDataProvider(data: data as CFData))
        return try #require(
            CGImage(
                width: width,
                height: height,
                bitsPerComponent: 8,
                bitsPerPixel: 32,
                bytesPerRow: bytesPerRow,
                space: colorSpace,
                bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue),
                provider: provider,
                decode: nil,
                shouldInterpolate: false,
                intent: .defaultIntent
            )
        )
    }

    private func readRGBA8Pixels(from image: CGImage) throws -> [UInt8] {
        let width = image.width
        let height = image.height
        let bytesPerRow = width * 4
        var buffer = [UInt8](repeating: 0, count: bytesPerRow * height)
        let colorSpace = try #require(CGColorSpace(name: CGColorSpace.sRGB))
        try buffer.withUnsafeMutableBytes { rawBuffer in
            let baseAddress = try #require(rawBuffer.baseAddress)
            let context = try #require(
                CGContext(
                    data: baseAddress,
                    width: width,
                    height: height,
                    bitsPerComponent: 8,
                    bytesPerRow: bytesPerRow,
                    space: colorSpace,
                    bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
                )
            )
            context.interpolationQuality = .none
            context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        }
        return buffer
    }

    private func pixelRGB(in buffer: [UInt8], width: Int, x: Int, y: Int) -> [UInt8] {
        let offset = y * width * 4 + x * 4
        return [buffer[offset], buffer[offset + 1], buffer[offset + 2]]
    }

    private func countChangedPixels(
        before: [UInt8],
        after: [UInt8],
        width: Int,
        inRect rect: CGRect
    ) -> Int {
        var changed = 0
        let startX = max(0, Int(rect.minX.rounded(.down)))
        let endX = min(width, Int(rect.maxX.rounded(.up)))
        let height = before.count / (width * 4)
        let startY = max(0, Int(rect.minY.rounded(.down)))
        let endY = min(height, Int(rect.maxY.rounded(.up)))

        for y in startY..<endY {
            for x in startX..<endX {
                let offset = y * width * 4 + x * 4
                if before[offset] != after[offset]
                    || before[offset + 1] != after[offset + 1]
                    || before[offset + 2] != after[offset + 2]
                {
                    changed += 1
                }
            }
        }
        return changed
    }

    private func averageBlueOfChangedPixels(
        before: [UInt8],
        after: [UInt8],
        width: Int,
        inRect rect: CGRect
    ) -> Double {
        var totalBlue = 0.0
        var count = 0
        let startX = max(0, Int(rect.minX.rounded(.down)))
        let endX = min(width, Int(rect.maxX.rounded(.up)))
        let height = before.count / (width * 4)
        let startY = max(0, Int(rect.minY.rounded(.down)))
        let endY = min(height, Int(rect.maxY.rounded(.up)))

        for y in startY..<endY {
            for x in startX..<endX {
                let offset = y * width * 4 + x * 4
                if before[offset] != after[offset]
                    || before[offset + 1] != after[offset + 1]
                    || before[offset + 2] != after[offset + 2]
                {
                    totalBlue += Double(after[offset + 2])
                    count += 1
                }
            }
        }
        return count > 0 ? totalBlue / Double(count) : 0
    }
}

extension AnnotationEngineTests {
    @Test("Only editable ink participates in front-to-back picking")
    func editableInk() {
        let start = CGPoint(x: 20, y: 20)
        let end = CGPoint(x: 220, y: 120)
        let center = CGPoint(x: 120, y: 70)
        let box = AnnotationItem(tool: .rectangle, startPoint: start, endPoint: end)
        let oval = AnnotationItem(tool: .ellipse, startPoint: end, endPoint: start)
        let arrow = AnnotationItem(tool: .arrow, sizePreset: .large, startPoint: .init(x: 20, y: 70),
                                   endPoint: .init(x: 220, y: 70))
        let line = AnnotationItem(tool: .brush, points: [start, center, .init(x: 200, y: 20)])
        let dot = AnnotationItem(tool: .brush, points: [center])
        let badge = AnnotationItem(tool: .stepNumber, startPoint: center, stepNumber: 1)
        let text = AnnotationItem(tool: .text, startPoint: center, endPoint: end, text: "标注\nSnapCat")
        let editable = [box, oval, arrow, line, dot, badge, text]
        for item in editable { #expect(item.tool.isSelectable) }
        func pick(_ x: CGFloat, _ y: CGFloat, _ items: [AnnotationItem]) -> AnnotationItem? {
            AnnotationGeometry.hitTest(point: CGPoint(x: x, y: y), in: items)
        }
        #expect(pick(120, 70, [box, oval]) == nil)
        #expect(pick(120, 28, [box]) == box)
        #expect(pick(120, 29, [box]) == nil)
        #expect(pick(20, 20, [oval]) == nil)
        #expect(pick(120, 13, [box, oval]) == oval)
        #expect(pick(120, 13, [oval, box]) == box)
        #expect(pick(120, 70, [arrow, box, oval]) == arrow)
        #expect(pick(195.5, 79, [arrow]) == arrow)
        #expect(pick(170, 81, [arrow]) == nil)
        #expect(AnnotationGeometry.visualBounds(for: arrow).height == 21)
        #expect(pick(70, 45, [line]) == line)
        #expect(pick(160, 45, [line]) == line)
        #expect(pick(120, 30, [line]) == nil)
        #expect(pick(127, 70, [dot]) == dot)
        #expect(pick(129, 70, [dot]) == nil)
        #expect(AnnotationGeometry.visualBounds(for: dot).width == dot.sizePreset.strokeWidth)
        #expect(pick(138, 70, [badge]) == badge)
        #expect(pick(137, 87, [badge]) == nil)
        #expect(AnnotationGeometry.visualBounds(for: badge) == CGRect(x: 106, y: 56, width: 28, height: 28))
        let bounds = AnnotationGeometry.visualBounds(for: text)
        #expect(bounds.height > 40 && bounds.width <= 100)
        #expect(pick(bounds.midX, bounds.maxY + 3, [text]) == text)
        #expect(pick(bounds.midX, bounds.maxY + 5, [text]) == nil)
    }

    @Test("Legacy boxes and freehand masks never intercept ink or transform", arguments: [AnnotationTool.mosaic, .blur])
    func passThroughMasks(tool: AnnotationTool) {
        #expect(!tool.isSelectable)
        let p = CGPoint(x: 30, y: 30)
        let ink = AnnotationItem(tool: .stepNumber, startPoint: p)
        for points: [CGPoint] in [[], [p], [.zero, p]] {
            let mask = AnnotationItem(tool: tool, startPoint: .zero, endPoint: .init(x: 60, y: 60), points: points)
            #expect(AnnotationGeometry.hitTest(point: p, in: [mask]) == nil)
            #expect(AnnotationGeometry.hitTest(point: p, in: [ink, mask]) == ink)
            #expect(AnnotationGeometry.hitTest(point: p, in: [mask, ink]) == ink)
            let delta = CGSize(width: 20, height: 10)
            #expect(AnnotationGeometry.translated(mask, by: delta) == mask)
            #expect(AnnotationGeometry.resized(mask, handle: .topLeft, delta: delta) == mask)
        }
    }

    @Test("Move all editable coordinates and keep arrow endpoint edits independent")
    func moveInk() {
        let end = CGPoint(x: 80, y: 60)
        let target = CGPoint(x: 50, y: 5)
        for tool in AnnotationTool.allCases where tool.isSelectable {
            let item = AnnotationItem(tool: tool, endPoint: end, points: [.zero, end])
            let moved = AnnotationGeometry.translated(item, by: CGSize(width: 50, height: 5))
            #expect(moved.id == item.id)
            #expect(moved.startPoint == target)
            #expect(moved.endPoint == CGPoint(x: 130, y: 65))
            #expect(moved.points == [target, moved.endPoint])
        }
        let arrow = AnnotationItem(tool: .arrow, endPoint: end)
        let a = AnnotationGeometry.movedArrowEndpoint(arrow, isStart: true, to: target)
        let b = AnnotationGeometry.movedArrowEndpoint(arrow, isStart: false, to: target)
        #expect(a.startPoint == target && a.endPoint == end)
        #expect(b.startPoint == .zero && b.endPoint == target)
        #expect(AnnotationGeometry.movedArrowEndpoint(arrow, isStart: true, to: end) == arrow)
    }

    @Test("Resize against fixed opposite edges", arguments: SelectionHandle.allCases)
    func resizeInk(handle: SelectionHandle) {
        let delta = CGSize(width: [.left, .topLeft, .bottomLeft].contains(handle) ? 500 : -500,
                           height: [.top, .topLeft, .topRight].contains(handle) ? 500 : -500)
        let original = CGRect(x: 30, y: 30, width: 100, height: 100)
        let expected = SelectionGeometry.resizedRect(from: original, handle: handle, delta: delta,
                                                      bounds: .infinite, minimumSize: .init(width: 12, height: 12))
        for tool in [AnnotationTool.rectangle, .ellipse, .brush] {
            let end = CGPoint(x: 130, y: 130)
            let item = AnnotationItem(tool: tool, startPoint: end, endPoint: original.origin,
                                      points: [end, .init(x: 80, y: 80), original.origin])
            let changed = AnnotationGeometry.resized(item, handle: handle, delta: delta)
            if tool == .brush {
                if [.left, .right, .top, .bottom].contains(handle) {
                    #expect(changed == item)
                    continue
                }
                #expect(changed.points == [changed.startPoint, CGPoint(x: expected.midX, y: expected.midY), changed.endPoint])
            }
            #expect(changed.boundingRect == expected)
        }
    }

    @Test("Horizontal, vertical and dot strokes stay finite and text reflows from both sides")
    func resizeDegenerateInkAndText() {
        for end in [CGPoint(x: 100, y: 0), CGPoint(x: 0, y: 60), .zero] {
            let line = AnnotationItem(tool: .brush, endPoint: end, points: end == .zero ? [.zero] : [.zero, end])
            let changed = AnnotationGeometry.resized(line, handle: .bottomRight, delta: .init(width: 20, height: 20))
            #expect(changed.points.allSatisfy { $0.x.isFinite && $0.y.isFinite })
            if end.x > 0 { #expect(changed.endPoint == CGPoint(x: 120, y: 0)) }
            if end.y > 0 { #expect(changed.endPoint == CGPoint(x: 0, y: 80)) }
        }
        let text = AnnotationItem(tool: .text, endPoint: .init(x: 300, y: 0), text: "SnapCat 标注换行测试")
        for side in [SelectionHandle.left, .right] {
            let changed = AnnotationGeometry.resized(text, handle: side,
                                                      delta: .init(width: side == .left ? 400 : -400, height: 10))
            #expect(changed.endPoint.x - changed.startPoint.x == 48)
            #expect(changed.startPoint.x == (side == .left ? 252 : 0))
            #expect(AnnotationGeometry.visualBounds(for: changed).height > AnnotationGeometry.visualBounds(for: text).height)
        }
    }

    @Test("Resizing narrow small-font text aligns right bound to minimumTextWidth without jumping")
    func resizeNarrowSmallFontTextUsesMinimumTextWidth() {
        for size: CGFloat in [12, 16, 20] {
            let minimum: CGFloat = 48
            let start = CGPoint(x: 100, y: 80)
            let narrow = AnnotationItem(
                tool: .text,
                customFontSize: size,
                startPoint: start,
                endPoint: start,
                text: "Hi"
            )
            let leftShrink = AnnotationGeometry.resized(narrow, handle: .left, delta: CGSize(width: 10, height: 0))
            #expect(leftShrink.startPoint.x == start.x)
            #expect(leftShrink.endPoint.x == start.x + minimum)

            let leftExpand = AnnotationGeometry.resized(narrow, handle: .left, delta: CGSize(width: -20, height: 0))
            #expect(leftExpand.startPoint.x == start.x - 20)
            #expect(leftExpand.endPoint.x == start.x + minimum)

            let rightExpand = AnnotationGeometry.resized(narrow, handle: .right, delta: CGSize(width: 15, height: 0))
            #expect(rightExpand.startPoint.x == start.x)
            #expect(rightExpand.endPoint.x == start.x + minimum + 15)

            let rightShrink = AnnotationGeometry.resized(narrow, handle: .right, delta: CGSize(width: -15, height: 0))
            #expect(rightShrink.startPoint.x == start.x)
            #expect(rightShrink.endPoint.x == start.x + minimum)
        }
    }

    @Test("Legacy seeded history, draft updates and identity survive branch changes")
    func seededHistory() {
        let a = AnnotationItem(tool: .text, text: "原文")
        let b = AnnotationItem(tool: .mosaic, points: [.zero])
        let c = AnnotationItem(tool: .ellipse)
        var doc = AnnotationDocument(items: [a], redoStack: [c, b])
        doc.updateLast(clearsRedoStack: false) { $0.text = "草稿" }
        #expect(doc.redoStack == [c, b])
        #expect(doc.redo() == b)
        #expect(doc.redo() == c)
        #expect(doc.items.map(\.id) == [a.id, b.id, c.id])
        #expect(doc.items[0].text == "草稿")
        doc.undo()
        var replacement = a
        replacement.id = UUID()
        doc.replace(id: a.id, with: replacement)
        #expect(doc.items == [a, b])
        #expect(!doc.canRedo)
        doc.undo()
        #expect(doc.items[0].text == "草稿")
        doc.undo()
        doc.undo()
        #expect(!doc.canUndo && doc.items.isEmpty)
        doc.clear()
        #expect(!doc.canRedo)
    }

    @Test("A deletion can be undone on an empty canvas and narrow ellipses retain hollow centers")
    func restoreOnlyItem() {
        let oval = AnnotationItem(tool: .ellipse, endPoint: .init(x: 400, y: 20))
        #expect(!AnnotationGeometry.contains(.init(x: 200, y: 10), in: oval))
        #expect(AnnotationGeometry.contains(.init(x: 200, y: 2), in: oval))
        #expect(AnnotationGeometry.contains(.init(x: 407, y: 10), in: oval))
        var doc = AnnotationDocument(items: [oval])
        doc.remove(id: oval.id)
        #expect(doc.canUndo && doc.items.isEmpty)
        doc.undo()
        #expect(doc.items == [oval])
        doc.redo()
        #expect(doc.items.isEmpty)
    }

    @Test("Mixed edit snapshots restore exact order, masks, selection identities and numbering")
    func mixedEditSnapshots() throws {
        var doc = AnnotationDocument()
        var states: [[AnnotationItem]] = [[]]
        for tool in AnnotationTool.allCases {
            doc.append(AnnotationItem(tool: tool, endPoint: CGPoint(x: 70, y: 90), stepNumber: tool == .stepNumber ? 1 : nil))
            states.append(doc.items)
        }
        let original = doc.items[2]
        let moved = AnnotationGeometry.translated(original, by: CGSize(width: 10, height: -5))
        doc.replace(id: original.id, with: moved)
        states.append(doc.items)
        doc.update(id: original.id) { $0.color = .green; $0.sizePreset = .large }
        states.append(doc.items)
        #expect(doc.item(withID: original.id)?.color == .green)
        #expect(doc.remove(id: original.id)?.sizePreset == .large)
        states.append(doc.items)
        for expected in states.dropLast().reversed() {
            #expect(doc.undo() != nil)
            #expect(doc.items == expected)
        }
        #expect(!doc.canUndo)
        for expected in states.dropFirst() {
            #expect(doc.redo() != nil)
            #expect(doc.items == expected)
        }
        let second = doc.appendStepNumber(at: .zero)
        let first = try #require(doc.items.first { $0.stepNumber == 1 })
        doc.remove(id: first.id)
        #expect(doc.nextStepNumber == 3)
        doc.remove(id: second.id)
        #expect(doc.nextStepNumber == 1)
        doc.undo()
        doc.replace(id: second.id, with: second)
        doc.update(id: second.id) { $0.color = .red }
        #expect(doc.remove(id: UUID()) == nil)
        #expect(doc.canRedo)
        doc.update(id: second.id) { $0.color = .green }
        #expect(!doc.canRedo)
        doc.undo()
        #expect(doc.items.last == second)
        doc.undo()
        #expect(doc.items.contains(first))
    }

    @Test("Single-point and empty brush strokes stay unchanged on resize while retaining move")
    func singlePointBrushResizeIsNoOp() {
        let dot = AnnotationItem(
            tool: .brush,
            color: .blue,
            sizePreset: .large,
            startPoint: CGPoint(x: 120, y: 80),
            endPoint: CGPoint(x: 120, y: 80),
            points: [CGPoint(x: 120, y: 80)]
        )
        let emptyBrush = AnnotationItem(
            tool: .brush,
            color: .red,
            sizePreset: .medium,
            startPoint: CGPoint(x: 60, y: 60),
            endPoint: CGPoint(x: 60, y: 60),
            points: []
        )
        for item in [dot, emptyBrush] {
            for handle in SelectionHandle.allCases {
                let delta = CGSize(width: 40, height: -25)
                #expect(AnnotationGeometry.resized(item, handle: handle, delta: delta) == item)
            }
        }
        let moved = AnnotationGeometry.translated(dot, by: CGSize(width: 15, height: -10))
        #expect(moved.startPoint == CGPoint(x: 135, y: 70))
        #expect(moved.points == [CGPoint(x: 135, y: 70)])
    }

    @Test("Numeric sizes override legacy text presets without losing the fallback")
    func numericFontSizeOptions() {
        let sizes: [CGFloat] = [12, 14, 16, 18, 20, 24, 28, 32, 36, 48]
        #expect(AnnotationItem.textFontSizeOptions == sizes)
        #expect(AnnotationItem(tool: .text).effectiveFontSize == 20)
        for preset in AnnotationSizePreset.allCases {
            var item = AnnotationItem(tool: .text, sizePreset: preset)
            #expect(item.customFontSize == nil)
            #expect(item.effectiveFontSize == preset.fontSize)
            for size in sizes {
                item.customFontSize = size
                #expect(item.effectiveFontSize == size)
                let attributes = AnnotationRenderer.textAttributes(for: item)
                #expect((attributes[.font] as? NSFont)?.pointSize == size)
                #expect((attributes[.paragraphStyle] as? NSParagraphStyle)?.lineSpacing == size * 0.14)
            }
            item.customFontSize = nil
            #expect(item.effectiveFontSize == preset.fontSize)
        }
    }

    @Test("Extreme text sizes match full-frame ink after layout and resizing", arguments: [1, 2])
    func numericFontSizePixels(scale: Int) throws {
        let crop = CGRect(x: 20, y: 16, width: 240, height: 220)
        let inner = crop.insetBy(dx: 6, dy: 4)
        let pixels = crop.applying(CGAffineTransform(scaleX: CGFloat(scale), y: CGFloat(scale)))
        let base = try makeCheckerboardImage(width: 300 * scale, height: 256 * scale, cellSize: 8,
                                             colorA: (255, 255, 255), colorB: (255, 255, 255))
        let full = CGRect(x: 0, y: 0, width: base.width, height: base.height)
        func ink(_ item: AnnotationItem) throws -> CGRect {
            let renderer = AnnotationRenderer()
            let reference = try renderer.render(baseImage: base, cropRectInImagePixels: full,
                                                scaleFactor: CGFloat(scale), items: [item])
            let output = try renderer.render(baseImage: base, cropRectInImagePixels: pixels,
                                             scaleFactor: CGFloat(scale), items: [item])
            let expected = try #require(reference.cropping(to: pixels))
            let actual = try readRGBA8Pixels(from: output)
            let expectedPixels = try readRGBA8Pixels(from: expected)
            #expect(actual.elementsEqual(expectedPixels))
            let rgba = try readRGBA8Pixels(from: reference)
            var box = CGRect.null
            for i in stride(from: 0, to: rgba.count, by: 4) where rgba[i + 1] < 255 {
                box = box.union(CGRect(x: i / 4 % base.width, y: i / 4 / base.width, width: 1, height: 1))
            }
            #expect(!box.isNull)
            #expect(pixels.contains(box))
            #expect(box.maxX < pixels.maxX)
            #expect(inner.contains(AnnotationGeometry.visualBounds(for: item)))
            return box
        }

        var sizes: [CGRect] = []
        for size: CGFloat in [12, 48] {
            let item = AnnotationItem(tool: .text, customFontSize: size, startPoint: CGPoint(x: 300, y: 28),
                                      text: "HH")
            let minimum = max(48, size * 2)
            let laidOut = AnnotationGeometry.clampedTextLayout(item, in: inner)
            #expect(laidOut.startPoint.x == inner.maxX - minimum)
            #expect(AnnotationGeometry.textWrapWidth(laidOut) == minimum)
            sizes.append(try ink(laidOut))
            var wide = laidOut
            wide.startPoint.x = inner.minX
            wide.text = "HHHH"
            for handle in [SelectionHandle.left, .right] {
                let resized = AnnotationGeometry.clampedTextResize(
                    wide, handle: handle, delta: CGSize(width: handle == .left ? 500 : -500, height: 0), in: inner
                )
                #expect(AnnotationGeometry.textWrapWidth(resized) == minimum)
                let box = try ink(resized)
                if size == 48 { #expect(box.height > sizes[1].height) }
            }
        }
        #expect(sizes[1].width > 3 * sizes[0].width)
        #expect(sizes[1].height > 3 * sizes[0].height)
    }

    @Test("Text wrap boundary respects minimum width per preset and wraps strictly within clamped right edge")
    func textWrapBoundsAndMinimumWidth() throws {
        for preset in AnnotationSizePreset.allCases {
            let expectedMin = max(48, preset.fontSize * 2)
            let item = AnnotationItem(
                tool: .text,
                color: .red,
                sizePreset: preset,
                startPoint: CGPoint(x: 100, y: 100),
                endPoint: CGPoint(x: 360, y: 100),
                text: "SnapCat 文本换行边界测试内容用于验证右侧不溢出"
            )
            let fromLeft = AnnotationGeometry.resized(item, handle: .left, delta: CGSize(width: 500, height: 0))
            #expect(fromLeft.endPoint.x - fromLeft.startPoint.x == expectedMin)
            #expect(fromLeft.endPoint.x == 360)

            let fromRight = AnnotationGeometry.resized(item, handle: .right, delta: CGSize(width: -500, height: 0))
            #expect(fromRight.endPoint.x - fromRight.startPoint.x == expectedMin)
            #expect(fromRight.startPoint.x == 100)

            for vertical in [SelectionHandle.top, .bottom, .topLeft, .topRight, .bottomLeft, .bottomRight] {
                #expect(AnnotationGeometry.resized(item, handle: vertical, delta: CGSize(width: 30, height: 30)) == item)
            }
        }

        // Simulate a short label moved near the right edge of a crop (x = 700, inner.maxX = 794)
        // whose wrap width is clamped to 94pt and extended with long text.
        let wide = AnnotationItem(
            tool: .text,
            color: .red,
            sizePreset: .medium,
            startPoint: CGPoint(x: 700, y: 120),
            endPoint: CGPoint(x: 1344, y: 120),
            text: "OK 续打一段很长的中文和English测试文本验证自动换行"
        )
        let clamped = AnnotationGeometry.clampedTextLayout(
            wide, in: CGRect(x: 6, y: 4, width: 788, height: 392)
        )
        #expect(clamped.endPoint.x == 794)
        let wideBounds = AnnotationGeometry.visualBounds(for: wide)
        let clampedBounds = AnnotationGeometry.visualBounds(for: clamped)
        #expect(clampedBounds.maxX <= 795)
        #expect(clampedBounds.height > wideBounds.height)

        // Render inside an 800x400 crop at 1x to confirm right-edge margin remains unclipped.
        let base = try makeCheckerboardImage(width: 820, height: 420, cellSize: 8, colorA: (255, 255, 255), colorB: (255, 255, 255))
        let rendered = try AnnotationRenderer().render(
            baseImage: base,
            cropRectInImagePixels: CGRect(x: 0, y: 0, width: 800, height: 400),
            scaleFactor: 1.0,
            items: [clamped]
        )
        let basePixels = try readRGBA8Pixels(from: try #require(base.cropping(to: CGRect(x: 0, y: 0, width: 800, height: 400))))
        let outPixels = try readRGBA8Pixels(from: rendered)
        #expect(countChangedPixels(before: basePixels, after: outPixels, width: 800, inRect: CGRect(x: 700, y: 120, width: 94, height: Int(ceil(clampedBounds.height)))) > 100)
        #expect(countChangedPixels(before: basePixels, after: outPixels, width: 800, inRect: CGRect(x: 796, y: 120, width: 4, height: Int(ceil(clampedBounds.height)))) == 0)
    }

    @Test("Text layout and both grips keep the editor and export within the available width")
    func clampedTextLayoutAndResize() {
        let selection = CGRect(x: 100, y: 100, width: 700, height: 400)
        let normal = selection.insetBy(dx: 6, dy: 4)
        let narrow = CGRect(x: 764, y: normal.minY, width: 30, height: normal.height)
        func check(_ item: AnnotationItem, in inner: CGRect) {
            let width = item.endPoint.x - item.startPoint.x
            #expect(inner.minX <= item.startPoint.x)
            #expect(width >= min(inner.width, max(48, item.sizePreset.fontSize * 2)))
            #expect(item.endPoint.x <= inner.maxX)
            #expect(AnnotationGeometry.textWrapWidth(item) == width)
            let containerWidth = AnnotationRenderer.withTextLayout(for: item) { layout, _ in
                layout.textContainers.first?.containerSize.width
            }
            #expect(containerWidth == width)
            #expect(AnnotationGeometry.clampedTextLayout(item, in: inner) == item)
        }
        for preset in AnnotationSizePreset.allCases {
            for x: CGFloat in [700, 746, 770, 794, 850] {
                let item = AnnotationItem(
                    tool: .text, sizePreset: preset, startPoint: CGPoint(x: x, y: 600),
                    endPoint: CGPoint(x: x + 644, y: 600), text: "OK 续打自动换行"
                )
                for inner in [normal, narrow] {
                    let draft = AnnotationGeometry.clampedTextLayout(item, in: inner)
                    check(draft, in: inner)
                    let minimum = max(48, preset.fontSize * 2)
                    #expect(draft.startPoint.x == (inner == narrow ? 764 : min(x, 794 - minimum)))
                    #expect(draft.endPoint.x == 794)
                    #expect(draft.startPoint.y == inner.maxY - preset.fontSize * 1.5)
                    for handle in [SelectionHandle.left, .right] {
                        for dx: CGFloat in [-900, -12, 0, 12, 900] {
                            let resized = AnnotationGeometry.clampedTextResize(
                                item, handle: handle, delta: CGSize(width: dx, height: 0), in: inner
                            )
                            check(resized, in: inner)
                            if inner == narrow { #expect(resized == draft) }
                            if handle == .left { #expect(resized.endPoint.x == draft.endPoint.x) }
                            if handle == .right { #expect(resized.startPoint.x == draft.startPoint.x) }
                        }
                    }
                }
            }
        }
        let new = AnnotationItem(tool: .text, startPoint: .zero, endPoint: .zero)
        let draft = AnnotationGeometry.clampedTextLayout(new, in: normal)
        #expect(draft.startPoint == normal.origin)
        #expect(draft.endPoint.x == normal.maxX)
        #expect(AnnotationGeometry.textWrapWidth(new) == 48)
    }

    @Test("Arrow endpoint ignores sub-point degenerate targets and moves cleanly across opposite side")
    func arrowEndpointDegenerateBoundary() {
        let arrow = AnnotationItem(
            tool: .arrow,
            startPoint: CGPoint(x: 100, y: 100),
            endPoint: CGPoint(x: 200, y: 100)
        )
        #expect(AnnotationGeometry.movedArrowEndpoint(arrow, isStart: true, to: CGPoint(x: 199.5, y: 100)) == arrow)
        #expect(AnnotationGeometry.movedArrowEndpoint(arrow, isStart: false, to: CGPoint(x: 100.4, y: 100.4)) == arrow)
        let flipped = AnnotationGeometry.movedArrowEndpoint(arrow, isStart: true, to: CGPoint(x: 202, y: 100))
        #expect(flipped.startPoint == CGPoint(x: 202, y: 100))
        #expect(flipped.endPoint == CGPoint(x: 200, y: 100))
    }
}

@Suite("Menu bar screenshot selection")
struct MenuBarSelectionTests {
    private let display = CGRect(x: 0, y: 0, width: 1440, height: 900)
    private let loupe = CGSize(width: 154, height: 172)
    private let badge = CGSize(width: 100, height: 26)

    @Test("Menu bar detection is opt-in and preserves front-to-back order", arguments: [24, 33])
    func menuBarCandidates(height: Int) {
        func window(_ id: Int, layer: Int = 24, width: Int = 1440, height: Int,
                    pid: Int = 42, alpha: Double = 1, visible: Bool = true) -> [String: Any] {
            let bounds = CGRect(x: 0, y: 0, width: width, height: height)
            return [
                kCGWindowNumber as String: id, kCGWindowLayer as String: layer,
                kCGWindowOwnerPID as String: pid, kCGWindowAlpha as String: alpha,
                kCGWindowIsOnscreen as String: visible, kCGWindowBounds as String: bounds.dictionaryRepresentation
            ]
        }
        let windows = [
            window(1, height: height, alpha: 0), window(2, height: height, visible: false),
            window(3, width: 99, height: height), window(4, height: 15), window(5, height: 65),
            window(6, height: height, pid: 99), window(7, layer: 25, height: height),
            window(8, height: height), window(9, layer: 0, height: 900), window(10, layer: 0, height: 31)
        ]
        func parse(_ enabled: Bool) -> [WindowCandidate] {
            ScreenSnapshotService.parseWindowCandidates(
                from: windows, primaryDisplayHeight: display.height, excludingPID: 99, includeMenuBar: enabled
            )
        }
        #expect(parse(false).map(\.windowID) == [9])
        let candidates = parse(true)
        #expect(candidates.map(\.windowID) == [8, 9])
        let top = SelectionGeometry.topmostWindow(at: CGPoint(x: 300, y: 890), in: candidates)
        #expect(top?.windowID == 8)
        #expect(top?.frame == CGRect(x: 0, y: 900 - height, width: 1440, height: height))
    }

    @MainActor
    @Test("Free drags stay continuous when the readout appears and moves")
    func freeDragLoupeContinuity() throws {
        // Exercise track's actual obstacle list without a window or posting system events.
        let image = try #require(CGContext(
            data: nil, width: Int(display.width), height: Int(display.height), bitsPerComponent: 8,
            bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue
        )?.makeImage())
        let snapshot = DisplaySnapshot(displayID: 0, frame: display, scaleFactor: 1, image: image)
        let canvas = ScreenshotCanvasView(snapshot: snapshot, candidates: [])
        let lens = try #require(canvas.subviews.compactMap { $0 as? MagnifierLoupeView }.first)
        let paths: [(Int, Int, Int, Int)] = [
            (400, 400, 600, 600), (400, 400, 700, 580), (900, 300, 700, 500),
            (900, 300, 600, 480), (900, 400, 600, 100), (400, 400, 700, 100),
            (400, 400, 700, 220), (900, 400, 600, 220),
            (100, 0, 500, 33), (100, 0, 140, 24), (100, 0, 140, 33), (100, 0, 140, 38)
        ]
        for (x, y, endX, endY) in paths {
            canvas.clearSelection()
            let start = CGPoint(x: x, y: y)
            let steps = abs(endX - x)
            var previous: CGFloat?
            var largestJump: CGFloat = 0
            var largestDeviation: CGFloat = 0
            var overlaps = 0
            for i in 0...steps {
                let point = CGPoint(x: x + (endX - x) * i / steps, y: y + (endY - y) * i / steps)
                let event = try #require(NSEvent.mouseEvent(
                    with: i == 0 ? .leftMouseDown : .leftMouseDragged, location: canvas.convert(point, to: nil),
                    modifierFlags: [], timestamp: Double(i), windowNumber: 0, context: nil,
                    eventNumber: i, clickCount: 1, pressure: 1
                ))
                if i == 0 { canvas.mouseDown(with: event) } else { canvas.mouseDragged(with: event) }
                let frame = lens.frame
                largestJump = max(largestJump, abs(frame.minY - (previous ?? frame.minY)))
                largestDeviation = max(largestDeviation, abs(frame.minY - max(78, point.y - 138)))
                previous = frame.minY
                #expect(!lens.isHidden && display.contains(frame))
                if y == 0 {
                    let rect = SelectionGeometry.normalizedRect(from: start, to: point, clampedTo: display)
                    let readout = SelectionGeometry.readoutBadgeFrame(
                        for: rect, badgeSize: badge, displayBounds: display, obstacles: []
                    )
                    if frame.minY < 38 || (!rect.isEmpty && frame.intersects(readout)) { overlaps += 1 }
                }
            }
            #expect(largestJump <= 4, "Drag \(start) to (\(endX), \(endY))")
            #expect(overlaps == 0, "Top drag to (\(endX), \(endY))")
            #expect(largestDeviation == 0, "Drag \(start) to (\(endX), \(endY))")
        }
    }

    @Test("Narrow full-height selections clear real toolbar and popover placements")
    func narrowReadoutGrid() {
        var collisions = 0
        var firstFailure: String?
        for width: CGFloat in [60, 8, 34, 99, 100, 119, 120, 121, 300] {
            for x: CGFloat in [600, 0, 10, 109, 720, display.width - width - 10, display.width - width] {
                for y: CGFloat in [0, 1, 10, 24, 33, 36, 37, 38] {
                    for bottom: CGFloat in [900, 899, 890, 865, 864, 840] {
                        let rect = CGRect(x: x, y: y, width: width, height: bottom - y)
                        for popWidth: CGFloat in [0, 94, 324, 338] {
                            let placement = SelectionGeometry.toolbarPlacement(
                                selectionRect: rect, toolbarSize: CGSize(width: 549, height: 46),
                                popoverSize: popWidth == 0 ? nil : CGSize(width: popWidth, height: 36),
                                displayBounds: display
                            )
                            let obstacles = [placement.toolbarFrame, placement.popoverFrame].compactMap { $0 }
                            let frame = SelectionGeometry.readoutBadgeFrame(
                                for: rect, badgeSize: badge, displayBounds: display, obstacles: obstacles
                            )
                            if !display.contains(frame) || frame.size != badge || obstacles.contains(where: frame.intersects) {
                                collisions += 1
                                if firstFailure == nil { firstFailure = "\(rect), badge \(frame), obstacles \(obstacles)" }
                            }
                        }
                    }
                }
            }
        }
        #expect(collisions == 0, "First failure: \(firstFailure ?? "none")")
    }

    @Test("Readout can use a tight gap between obstacles when all preferred positions are blocked")
    func constrainedReadout() {
        let bounds = CGRect(x: 0, y: 0, width: 300, height: 300)
        let obstacles = [
            CGRect(x: 0, y: 0, width: 300, height: 100), CGRect(x: 0, y: 128, width: 300, height: 172),
            CGRect(x: 0, y: 100, width: 97, height: 28), CGRect(x: 201, y: 100, width: 99, height: 28)
        ]
        let frame = SelectionGeometry.readoutBadgeFrame(
            for: CGRect(x: 10, y: 0, width: 40, height: 300), badgeSize: badge,
            displayBounds: bounds, obstacles: obstacles
        )
        #expect(bounds.contains(frame) && frame.size == badge)
        #expect(!obstacles.contains { $0.intersects(frame) })
    }

    @Test("The loupe clears top readouts and joins the normal vertical offset continuously")
    func loupePlacement() {
        func origin(_ x: CGFloat, _ y: CGFloat, avoiding obstacles: [CGRect] = []) -> CGPoint {
            SelectionGeometry.magnifierOrigin(
                for: CGPoint(x: x, y: y), loupeSize: loupe, displaySize: display.size, obstacles: obstacles
            )
        }
        #expect(origin(0, 0) == CGPoint(x: 20, y: 78))
        #expect(origin(720, 33) == CGPoint(x: 740, y: 78))
        #expect(origin(1440, 44) == CGPoint(x: 1266, y: 78))
        #expect(origin(581, 638) == CGPoint(x: 601, y: 500))
        var previous = origin(100, 0).y
        for y in 0...700 {
            let current = origin(100, CGFloat(y)).y
            #expect(abs(current - previous) <= 1)
            #expect(current == max(78, CGFloat(y) - 138))
            previous = current
        }
        let lowBar = CGRect(x: 700, y: 235, width: 400, height: 46)
        let shifted = CGRect(origin: origin(720, 47, avoiding: [lowBar]), size: loupe)
        #expect(shifted.minY >= 59)
        #expect(!shifted.intersects(lowBar))
        #expect(origin(100, 500).y == 362)
        #expect(origin(100, 900).y == 718)
        let obstruction = CGRect(x: 700, y: 210, width: 400, height: 46)
        let frame = CGRect(origin: origin(720, 33, avoiding: [obstruction]), size: loupe)
        #expect(frame.minY >= 45)
        #expect(!frame.intersects(obstruction))
        #expect(display.contains(frame))
    }

    @Test("Readout stays outside a top selection and clears toolbar and popover")
    func readoutPlacement() {
        let selection = CGRect(x: 600, y: 0, width: 300, height: 33)
        func place(_ rect: CGRect, avoiding obstacles: [CGRect] = []) -> CGRect {
            SelectionGeometry.readoutBadgeFrame(
                for: rect, badgeSize: badge, displayBounds: display, obstacles: obstacles
            )
        }
        #expect(place(selection).origin == CGPoint(x: 600, y: 43))
        #expect(place(selection.offsetBy(dx: 0, dy: 37)).origin == CGPoint(x: 600, y: 0))
        #expect(place(display).origin == CGPoint(x: 10, y: 10))
        let toolbar = CGRect(x: 351, y: 45, width: 549, height: 46)
        let fullWidth = CGRect(x: 10, y: 45, width: 1420, height: 46)
        let popover = CGRect(x: 550, y: 101, width: 324, height: 36)
        let leftDocked = CGRect(x: 10, y: 45, width: 890, height: 46)
        for obstacles in [[toolbar], [leftDocked], [fullWidth, popover]] {
            let frame = place(selection, avoiding: obstacles)
            #expect(frame.minY >= selection.maxY + 10)
            #expect(display.contains(frame))
            #expect(!obstacles.contains { $0.intersects(frame) })
        }
    }

    @Test("Top crops keep the readout near the crop and outside the toolbar")
    func nearbyReadouts() {
        for rect in [CGRect(x: 1200, y: 0, width: 34, height: 33),
                     CGRect(x: 600, y: 0, width: 300, height: 33),
                     CGRect(x: 0, y: 0, width: 1440, height: 33)] {
            let bar = SelectionGeometry.toolbarPlacement(
                selectionRect: rect, toolbarSize: CGSize(width: 549, height: 46), displayBounds: display
            ).toolbarFrame
            let frame = SelectionGeometry.readoutBadgeFrame(
                for: rect, badgeSize: badge, displayBounds: display, obstacles: [bar]
            )
            #expect(display.contains(frame))
            #expect(!frame.intersects(rect))
            #expect(!frame.intersects(bar))
            if rect.width == display.width {
                #expect(frame.origin == CGPoint(x: 0, y: 43))
            } else {
                #expect(frame.minY == bar.maxY + 8)
                #expect(abs(frame.midX - rect.midX) <= 100)
            }
        }
        let window = CGRect(x: 100, y: 33, width: 1200, height: 700)
        let inside = SelectionGeometry.readoutBadgeFrame(
            for: window, badgeSize: badge, displayBounds: display, obstacles: []
        )
        #expect(inside.origin == CGPoint(x: 110, y: 43))
        #expect(window.contains(inside))
    }

    @MainActor
    @Test("Secondary display top row activates and snaps to its negative-coordinate menu bar")
    func secondaryTopRow() {
        let secondary = CGRect(x: -1440, y: 120, width: 1440, height: 900)
        let mouse = CGPoint(x: -800, y: secondary.maxY)
        #expect(CaptureOverlayWindowController.activeDisplayIndex(at: mouse, frames: [display, secondary]) == 1)
        #expect(CaptureOverlayWindowController.activeDisplayIndex(
            at: CGPoint(x: 0, y: 600), frames: [secondary, display]
        ) == 1)
        let menu = CGRect(x: -1440, y: -120, width: 1440, height: 33)
        let candidates = ScreenSnapshotService.parseWindowCandidates(
            from: [[kCGWindowNumber as String: 8, kCGWindowLayer as String: 24,
                    kCGWindowOwnerPID as String: 42, kCGWindowBounds as String: menu.dictionaryRepresentation]],
            primaryDisplayHeight: display.height, excludingPID: 99, includeMenuBar: true
        )
        let local = SelectionGeometry.displayLocalPoint(fromAppKitGlobalPoint: mouse, displayFrame: secondary)
        #expect(local.y == 0)
        let point = ScreenshotCanvasView.snapPoint(local, displayFrame: secondary)
        let hit = SelectionGeometry.topmostWindow(at: point, in: candidates)
        #expect(hit?.frame == CGRect(x: -1440, y: 987, width: 1440, height: 33))
    }

    @MainActor
    @Test("Recording retains full resize targets, screenshot handles match every visible pixel")
    func visibleHandles() {
        let thin = CGRect(x: 0, y: 0, width: 400, height: 24)
        let p = CGPoint(x: 200, y: 9)
        #expect(SelectionHandle.hitTest(p, in: thin) == .top)
        #expect(SelectionGeometry.hitTestHandle(CGPoint(x: 100, y: 4), in: thin) == .top)
        #expect(ScreenshotCanvasView.cropHit(at: p, in: thin, flags: [], displayBounds: display) == nil)
        for height in [24, 33] {
            let rect = CGRect(x: 0, y: 0, width: 400, height: height)
            let anchors = SelectionGeometry.visibleHandleAnchors(for: rect, in: display)
            #expect(anchors.count == 8)
            for (handle, center) in anchors {
                if handle == .top { #expect(center.y == 3.5) }
                for dx in -7...7 {
                    for dy in -7...7 {
                        let sample = CGPoint(x: center.x + CGFloat(dx) / 2, y: center.y + CGFloat(dy) / 2)
                        let hit = ScreenshotCanvasView.cropHit(at: sample, in: rect, flags: [], displayBounds: display)
                        #expect(hit == .resize(handle))
                    }
                }
            }
        }
    }

    @Test("Top-edge selection controls stay on small screens")
    func smallScreen() {
        let screen = CGRect(x: 0, y: 0, width: 600, height: 232)
        let origin = SelectionGeometry.magnifierOrigin(
            for: CGPoint(x: 599, y: 38), loupeSize: loupe, displaySize: screen.size, obstacles: []
        )
        #expect(origin.y >= 44)
        #expect(screen.contains(CGRect(origin: origin, size: loupe)))
        let selection = CGRect(x: 550, y: 0, width: 50, height: 24)
        let toolbar = CGRect(x: 41, y: 36, width: 549, height: 46)
        let frame = SelectionGeometry.readoutBadgeFrame(
            for: selection, badgeSize: badge, displayBounds: screen, obstacles: [toolbar]
        )
        #expect(frame.minY == toolbar.maxY + 8)
        #expect(screen.contains(frame))
    }

    @Test("Thin selections keep a 12 pt drag lane and generous exterior resize targets")
    func thinHandles() {
        let rect = CGRect(x: 0, y: 0, width: 400, height: 24)
        func hit(_ x: CGFloat, _ y: CGFloat, in box: CGRect) -> SelectionHandle? {
            SelectionGeometry.hitTestHandle(CGPoint(x: x, y: y), in: box, compactInterior: true)
        }
        for y in 6...18 {
            #expect(hit(200, CGFloat(y), in: rect) == nil)
        }
        #expect(hit(100, 3, in: rect) == nil)
        #expect(hit(100, -4, in: rect) == .top)
        #expect(hit(200, 33, in: rect) == .bottom)
        #expect(hit(-8, 12, in: rect) == .left)
        #expect(hit(399, 12, in: rect) == .right)
        #expect(hit(401, 23, in: rect) == .bottomRight)
        #expect(hit(3, 3, in: rect) == .topLeft)
        #expect(hit(6, 100, in: CGRect(x: 0, y: 0, width: 24, height: 200)) == nil)
        #expect(hit(22, 9, in: CGRect(x: 0, y: 0, width: 44, height: 44)) == .top)
        #expect(hit(100, 4, in: display) == .top)
    }

    @MainActor
    @Test("Option moves from inside a resize target without disabling exterior resizing")
    func optionMove() {
        let rect = CGRect(x: 0, y: 0, width: 400, height: 24)
        let p = CGPoint(x: 200, y: 2)
        #expect(ScreenshotCanvasView.cropHit(at: p, in: rect, flags: []) == .resize(.top))
        #expect(ScreenshotCanvasView.cropHit(at: p, in: rect, flags: .option) == .move)
        #expect(ScreenshotCanvasView.cropHit(at: CGPoint(x: 200, y: -2), in: rect, flags: .option) == .resize(.top))
    }
}
