import CoreGraphics
import Foundation
import ImageIO
import Testing
@testable import SnapCatCore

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
