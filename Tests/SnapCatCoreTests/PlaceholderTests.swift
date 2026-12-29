import XCTest
@testable import SnapCatCore

final class S0ModelsSmokeTests: XCTestCase {
    func testDefaultSettingsAndHotkeys() {
        let settings = AppSettings()
        XCTAssertEqual(settings.screenshotHotkey.displayString, "⌘⇧A")
        XCTAssertEqual(settings.recordingHotkey.displayString, "⌘⇧R")
        XCTAssertEqual(settings.recordingFPS, .fps60)
        XCTAssertTrue(settings.defaultCaptureSystemAudio)
        XCTAssertFalse(settings.defaultCaptureMicrophone)
        XCTAssertFalse(settings.countdownEnabled)
        XCTAssertFalse(settings.hasShownShortcutOnboarding)
        XCTAssertTrue(settings.defaultOutputDirectoryPath.hasSuffix("/Downloads/SnapCat"))
    }

    func testAnnotationPresetsMatchDesignSpec() {
        XCTAssertEqual(AnnotationTool.allCases.count, 8)
        XCTAssertEqual(AnnotationColor.palette.count, 8)
        XCTAssertEqual(AnnotationSizePreset.small.strokeWidth, 2)
        XCTAssertEqual(AnnotationSizePreset.medium.strokeWidth, 3)
        XCTAssertEqual(AnnotationSizePreset.large.strokeWidth, 5)
        XCTAssertEqual(AnnotationSizePreset.small.fontSize, 15)
        XCTAssertEqual(AnnotationSizePreset.medium.fontSize, 20)
        XCTAssertEqual(AnnotationSizePreset.large.fontSize, 26)
        XCTAssertEqual(AnnotationSizePreset.small.stepRadius, 11)
        XCTAssertEqual(AnnotationSizePreset.medium.stepRadius, 14)
        XCTAssertEqual(AnnotationSizePreset.large.stepRadius, 18)
        XCTAssertEqual(AnnotationSizePreset.small.mosaicCellSize, 4)
        XCTAssertEqual(AnnotationSizePreset.medium.mosaicCellSize, 6)
        XCTAssertEqual(AnnotationSizePreset.large.mosaicCellSize, 10)
        XCTAssertEqual(AnnotationSizePreset.small.blurRadius, 3)
        XCTAssertEqual(AnnotationSizePreset.medium.blurRadius, 6)
        XCTAssertEqual(AnnotationSizePreset.large.blurRadius, 10)
    }
}
