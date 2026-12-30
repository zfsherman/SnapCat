import XCTest
import SnapCatCore
@testable import SnapCatApp

@MainActor
final class FinderActionsTests: XCTestCase {
    private enum Event: Equatable {
        case open(URL), reveal(URL), close, error(String)
    }

    private var events: [Event] = []

    private func makeCoordinator(openSucceeds: Bool = true) throws -> (AppCoordinator, URL, SettingsStore) {
        let id = UUID().uuidString
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(id, isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        addTeardownBlock {
            try? FileManager.default.removeItem(at: root)
            UserDefaults(suiteName: id)?.removePersistentDomain(forName: id)
        }
        let store = SettingsStore(userDefaults: try XCTUnwrap(UserDefaults(suiteName: id)))
        let directory = root.appendingPathComponent("Output", isDirectory: true)
        store.updateSettings { $0.defaultOutputDirectoryPath = directory.path }
        let coordinator = AppCoordinator(settingsStore: store)
        coordinator.finderActions = .init(
            open: { self.events.append(.open($0)); return openSucceeds },
            reveal: { self.events.append(.reveal($0)) },
            closePopover: { self.events.append(.close) },
            showError: { self.events.append(.error($0)) }
        )
        return (coordinator, directory, store)
    }

    func testCreatesAndOpensDirectoryBeforeClosing() throws {
        let (coordinator, directory, _) = try makeCoordinator()
        coordinator.openOutputDirectory()
        XCTAssertTrue(try directory.resourceValues(forKeys: [.isDirectoryKey]).isDirectory == true)
        XCTAssertEqual(events, [.open(directory.standardizedFileURL), .close])
    }

    func testRejectedOpenReportsErrorWithoutClosing() throws {
        let (coordinator, directory, _) = try makeCoordinator(openSucceeds: false)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
        coordinator.openOutputDirectory()
        XCTAssertEqual(events, [.open(directory.standardizedFileURL), .error("无法打开输出目录，请检查路径和访问权限。")])
    }

    func testCreationFailureOnlyReportsError() throws {
        let (coordinator, directory, _) = try makeCoordinator()
        let parent = directory.deletingLastPathComponent()
        try FileManager.default.removeItem(at: parent)
        try Data().write(to: URL(fileURLWithPath: parent.path, isDirectory: false))
        coordinator.openOutputDirectory()
        guard case .error(let message) = events.first else { return XCTFail("Expected directory error") }
        XCTAssertFalse(message.isEmpty)
        XCTAssertEqual(events.count, 1)
    }

    func testRevealClosesOnlyWhileFileExists() throws {
        let (coordinator, directory, store) = try makeCoordinator()
        let file = directory.deletingLastPathComponent().appendingPathComponent("capture.png")
        try Data([1]).write(to: file)
        XCTAssertNotNil(store.recordSavedCapture(kind: .screenshot, fileURL: file, pixelSize: PixelSize(width: 1, height: 1)))
        coordinator.revealInFinder(file)
        XCTAssertEqual(events, [.reveal(file.standardizedFileURL), .close])
        events.removeAll()
        try FileManager.default.removeItem(at: file)
        coordinator.revealInFinder(file)
        XCTAssertEqual(events, [.error("找不到文件。")])
        XCTAssertTrue(coordinator.recentCaptures.isEmpty)
    }
}
