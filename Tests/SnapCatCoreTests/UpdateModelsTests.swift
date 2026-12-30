import XCTest
@testable import SnapCatCore

final class UpdateModelsTests: XCTestCase {
    func testCurrentVersionLabelTrimsAndFallsBack() throws {
        for (version, expected): (String?, String) in [("  2.3.4\n", "v2.3.4"), (" \t\n", "v1.0.0"), (nil, "v1.0.0")] {
            let url = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID()).bundle")
            let contents = url.appendingPathComponent("Contents")
            try FileManager.default.createDirectory(at: contents, withIntermediateDirectories: true)
            defer { try? FileManager.default.removeItem(at: url) }
            var info = ["CFBundleIdentifier": "test.snapcat.\(UUID())"]
            info["CFBundleShortVersionString"] = version
            try PropertyListEncoder().encode(info).write(to: contents.appendingPathComponent("Info.plist"))
            let bundle = try XCTUnwrap(Bundle(url: url))
            XCTAssertEqual(UpdateButtonState.currentVersionLabel(bundle: bundle), expected)
        }
    }

    func testHiddenStateProperties() {
        let state = UpdateButtonState.hidden
        XCTAssertFalse(state.isVisible)
        XCTAssertFalse(state.isInteractive)
        XCTAssertNil(state.version)
        XCTAssertEqual(state.buttonTitle, "")
        XCTAssertEqual(state.helpText, "")
        XCTAssertEqual(state.accessibilityLabel, "")
    }

    func testReadyToRestartProperties() {
        let state = UpdateButtonState.readyToRestart(version: "1.1.0")
        XCTAssertTrue(state.isVisible)
        XCTAssertTrue(state.isInteractive)
        XCTAssertEqual(state.version, "1.1.0")
        XCTAssertEqual(state.buttonTitle, "更新 1.1.0")
        XCTAssertEqual(state.helpText, "点击重启并更新至 SnapCat 1.1.0")
        XCTAssertEqual(state.accessibilityLabel, "新版本 1.1.0 已就绪，点击重启更新")
    }

    func testReadyToRestartHandlesEmptyVersionGracefully() {
        let state = UpdateButtonState.readyToRestart(version: "   ")
        XCTAssertEqual(state.buttonTitle, "更新")
        XCTAssertEqual(state.helpText, "重启并更新 SnapCat")
        XCTAssertEqual(state.accessibilityLabel, "有新版本已就绪，点击重启更新")
    }

    func testRestartingProperties() {
        let state = UpdateButtonState.restarting(version: "1.1.0")
        XCTAssertTrue(state.isVisible)
        XCTAssertFalse(state.isInteractive)
        XCTAssertEqual(state.version, "1.1.0")
        XCTAssertEqual(state.buttonTitle, "重启中…")
        XCTAssertEqual(state.helpText, "正在重启并更新至 SnapCat 1.1.0…")
        XCTAssertEqual(state.accessibilityLabel, "正在重启并更新 SnapCat")
    }
}
