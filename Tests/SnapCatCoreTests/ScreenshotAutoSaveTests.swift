import CoreGraphics
import ImageIO
import XCTest
import SnapCatCore
@testable import SnapCatApp

@MainActor
final class ScreenshotAutoSaveTests: XCTestCase {
    private var refreshes = 0
    private var messages: [String] = []
    private var targets: [URL?] = []

    private func fixture() throws -> (URL, CGImage, SettingsStore, AppCoordinator) {
        let id = UUID().uuidString
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(id, isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        addTeardownBlock {
            UserDefaults(suiteName: id)?.removePersistentDomain(forName: id)
            try FileManager.default.removeItem(at: root)
        }
        let store = SettingsStore(userDefaults: try XCTUnwrap(UserDefaults(suiteName: id)))
        store.updateSettings { $0.defaultOutputDirectoryPath = root.path }
        let coordinator = AppCoordinator(settingsStore: store)
        coordinator.refreshScreenshotHistory = { self.refreshes += 1 }
        coordinator.showScreenshotFeedback = { message, target in
            self.messages.append(message)
            self.targets.append(target)
        }
        let context = try XCTUnwrap(CGContext(
            data: nil, width: 7, height: 5, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ))
        return (root, try XCTUnwrap(context.makeImage()), store, coordinator)
    }

    func testSameSecondCopiesProduceDistinctPNGsAndRefreshHistory() throws {
        let (root, image, store, coordinator) = try fixture()
        let now = Date(timeIntervalSince1970: 1_700_000_000)
        let first = OutputPathManager.makeScreenshotFileURL(in: root, now: now)
        let second = root.appendingPathComponent(first.deletingPathExtension().lastPathComponent + "_2.png")
        for expected in [first, second] {
            let outcome = CaptureOverlayWindowController.autoSaveCopiedImage(image, in: root, now: now)
            guard case let .copiedAndSaved(url, size, bytes) = outcome else { return XCTFail("Expected PNG") }
            XCTAssertEqual(url, expected)
            XCTAssertEqual(size, PixelSize(width: 7, height: 5))
            let data = try Data(contentsOf: url)
            XCTAssertGreaterThan(bytes, 0)
            XCTAssertEqual(bytes, Int64(data.count))
            let source = try XCTUnwrap(CGImageSourceCreateWithData(data as CFData, nil))
            XCTAssertEqual(CGImageSourceGetType(source) as String?, "public.png")
            let decoded = try XCTUnwrap(CGImageSourceCreateImageAtIndex(source, 0, nil))
            XCTAssertEqual(decoded.width, 7)
            XCTAssertEqual(decoded.height, 5)
            coordinator.handleScreenshotOutcome(outcome)
            let item = try XCTUnwrap(store.recentCaptures.first)
            XCTAssertEqual(item.kind, .screenshot)
            XCTAssertEqual(item.pixelSize, size)
            XCTAssertEqual(item.fileSizeBytes, bytes)
        }
        XCTAssertEqual(store.reloadRecentCaptures().map(\.fileURL), [second, first])
        XCTAssertEqual(refreshes, 2)
        XCTAssertEqual(messages, ["截图已复制并保存", "截图已复制并保存"])
        XCTAssertEqual(targets, [first, second])
    }

    func testBlockedDirectoryFallsBackWithoutRecording() throws {
        let (root, image, store, coordinator) = try fixture()
        let blocked = root.appendingPathComponent("blocked")
        try Data([1]).write(to: blocked)
        let outcome = CaptureOverlayWindowController.autoSaveCopiedImage(image, in: blocked)
        guard case .copiedToClipboard = outcome else { return XCTFail("Expected clipboard fallback") }
        coordinator.handleScreenshotOutcome(outcome)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: root.path), ["blocked"])
        XCTAssertEqual(try Data(contentsOf: blocked), Data([1]))
        XCTAssertTrue(store.reloadRecentCaptures().isEmpty)
        XCTAssertEqual(refreshes, 0)
        XCTAssertEqual(messages, ["截图已复制（自动保存失败）"])
        XCTAssertEqual(targets, [nil])
    }

    func testThrowingWriterRemovesReservation() throws {
        let (root, image, store, coordinator) = try fixture()
        var attempted = false
        let outcome = CaptureOverlayWindowController.autoSaveCopiedImage(image, in: root) { _, url in
            attempted = true
            XCTAssertEqual(try Data(contentsOf: url).count, 0)
            throw ScreenshotError.saveFailed("模拟写入失败")
        }
        XCTAssertTrue(attempted)
        guard case .copiedToClipboard = outcome else { return XCTFail("Expected clipboard fallback") }
        coordinator.handleScreenshotOutcome(outcome)
        XCTAssertTrue(try FileManager.default.contentsOfDirectory(atPath: root.path).isEmpty)
        XCTAssertTrue(store.recentCaptures.isEmpty)
        XCTAssertEqual(refreshes, 0)
    }

    func testEmptyOutputIsRemoved() throws {
        let (root, image, _, _) = try fixture()
        let outcome = CaptureOverlayWindowController.autoSaveCopiedImage(image, in: root) { _, _ in }
        guard case .copiedToClipboard = outcome else { return XCTFail("Expected clipboard fallback") }
        XCTAssertTrue(try FileManager.default.contentsOfDirectory(atPath: root.path).isEmpty)
    }

    func testSaveAsKeepsCustomPathAndSeparateFeedback() throws {
        let (root, image, store, coordinator) = try fixture()
        let url = root.appendingPathComponent("custom.png")
        try AnnotationRenderer.writePNG(image, to: url)
        let bytes = try Data(contentsOf: url).count
        coordinator.handleScreenshotOutcome(.savedToFile(url, PixelSize(width: 7, height: 5), Int64(bytes)))
        XCTAssertEqual(store.reloadRecentCaptures().map(\.fileURL), [url])
        XCTAssertEqual(refreshes, 1)
        XCTAssertEqual(messages, ["截图已保存"])
        XCTAssertEqual(targets, [url])
    }
}
