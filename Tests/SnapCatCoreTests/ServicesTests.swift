import AppKit
import AVFoundation
import Carbon
import CoreGraphics
import ImageIO
import os
import XCTest
@testable import SnapCatCore

final class ServicesTests: XCTestCase {
    // MARK: - Helpers

    private func makeTempDirectory() throws -> URL {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("SnapCatServicesTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        addTeardownBlock {
            try? FileManager.default.removeItem(at: url)
        }
        return url
    }

    private func makeIsolatedUserDefaults() -> UserDefaults {
        let suiteName = "com.snapcat.tests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defaults.removePersistentDomain(forName: suiteName)
        addTeardownBlock {
            UserDefaults(suiteName: suiteName)?.removePersistentDomain(forName: suiteName)
        }
        return defaults
    }

    private func makeTestImage(width: Int = 64, height: Int = 40) throws -> CGImage {
        let colorSpace = CGColorSpaceCreateDeviceRGB()
        guard let context = CGContext(
            data: nil,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: width * 4,
            space: colorSpace,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else {
            throw ScreenshotError.renderFailed
        }
        context.setFillColor(red: 0.1, green: 0.55, blue: 0.95, alpha: 1.0)
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        context.setFillColor(red: 1.0, green: 0.25, blue: 0.2, alpha: 1.0)
        context.fill(CGRect(x: 8, y: 8, width: 20, height: 16))
        guard let image = context.makeImage() else {
            throw ScreenshotError.renderFailed
        }
        return image
    }

    private func imageSize(from data: Data) -> PixelSize? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              let image = CGImageSourceCreateImageAtIndex(source, 0, nil) else {
            return nil
        }
        return PixelSize(width: image.width, height: image.height)
    }

    // MARK: - OutputPathManager

    func testOutputPathManagerDefaultAndDisplayPaths() {
        let fakeHome = URL(fileURLWithPath: "/Users/tester", isDirectory: true)
        let defaultURL = OutputPathManager.defaultDirectoryURL(homeDirectory: fakeHome)
        XCTAssertEqual(defaultURL.path, "/Users/tester/Downloads/SnapCat")

        XCTAssertEqual(
            OutputPathManager.localizedBreadcrumb(for: defaultURL, homeDirectory: fakeHome),
            "下载 › SnapCat"
        )
        XCTAssertEqual(
            OutputPathManager.compactDisplayPath(for: defaultURL, homeDirectory: fakeHome),
            "下载/SnapCat"
        )

        let customUnderHome = fakeHome.appendingPathComponent("Captures/Demo", isDirectory: true)
        XCTAssertEqual(
            OutputPathManager.localizedBreadcrumb(for: customUnderHome, homeDirectory: fakeHome),
            "~ › Captures › Demo"
        )
        XCTAssertEqual(
            OutputPathManager.compactDisplayPath(for: customUnderHome, homeDirectory: fakeHome),
            "~/Captures/Demo"
        )

        let external = URL(fileURLWithPath: "/Volumes/Work/Clips", isDirectory: true)
        XCTAssertEqual(
            OutputPathManager.localizedBreadcrumb(for: external, homeDirectory: fakeHome),
            "Volumes › Work › Clips"
        )
        XCTAssertEqual(
            OutputPathManager.compactDisplayPath(for: external, homeDirectory: fakeHome),
            "Volumes/Work/Clips"
        )
    }

    func testOutputPathManagerCreatesDirectoryAndRejectsFilePath() throws {
        let tempRoot = try makeTempDirectory()
        let nestedDir = tempRoot.appendingPathComponent("Nested/SnapCat", isDirectory: true)
        XCTAssertFalse(FileManager.default.fileExists(atPath: nestedDir.path))

        try OutputPathManager.ensureDirectoryExists(at: nestedDir)

        var isDir: ObjCBool = false
        XCTAssertTrue(FileManager.default.fileExists(atPath: nestedDir.path, isDirectory: &isDir))
        XCTAssertTrue(isDir.boolValue)

        let regularFile = tempRoot.appendingPathComponent("not-a-dir.txt")
        try Data("hello".utf8).write(to: regularFile)
        XCTAssertThrowsError(try OutputPathManager.ensureDirectoryExists(at: regularFile)) { error in
            guard case RecordingError.outputDirectoryNotWritable = error else {
                XCTFail("Expected outputDirectoryNotWritable, got \(error)")
                return
            }
        }
    }

    func testOutputPathManagerCollisionSafeFilenames() throws {
        let tempRoot = try makeTempDirectory()
        let timeZone = TimeZone(secondsFromGMT: 0)!
        let date = Date(timeIntervalSince1970: 1_766_997_615) // 2025-12-29 08:40:15 UTC

        let firstVideo = OutputPathManager.makeRecordingFileURL(in: tempRoot, now: date, timeZone: timeZone)
        XCTAssertEqual(firstVideo.lastPathComponent, "SnapCat_2025-12-29_08-40-15.mp4")
        try Data([0x00]).write(to: firstVideo)

        let secondVideo = OutputPathManager.makeRecordingFileURL(in: tempRoot, now: date, timeZone: timeZone)
        XCTAssertEqual(secondVideo.lastPathComponent, "SnapCat_2025-12-29_08-40-15_2.mp4")
        try Data([0x00]).write(to: secondVideo)

        let thirdVideo = OutputPathManager.makeRecordingFileURL(in: tempRoot, now: date, timeZone: timeZone)
        XCTAssertEqual(thirdVideo.lastPathComponent, "SnapCat_2025-12-29_08-40-15_3.mp4")

        let firstShot = OutputPathManager.makeScreenshotFileURL(in: tempRoot, now: date, timeZone: timeZone)
        XCTAssertEqual(firstShot.lastPathComponent, "SnapCat_2025-12-29_08-40-15.png")
        try Data([0x89]).write(to: firstShot)

        let secondShot = OutputPathManager.makeScreenshotFileURL(in: tempRoot, now: date, timeZone: timeZone)
        XCTAssertEqual(secondShot.lastPathComponent, "SnapCat_2025-12-29_08-40-15_2.png")
    }

    func testOutputPathManagerReserveUniqueAndWriteExclusivelyPreventOverwrite() throws {
        let tempRoot = try makeTempDirectory()
        let timeZone = TimeZone(secondsFromGMT: 0)!
        let date = Date(timeIntervalSince1970: 1_766_997_615) // 2025-12-29 08:40:15 UTC

        // Two sequential un-written reservations for the exact same timestamp must yield distinct files.
        let reserved1 = try OutputPathManager.reserveUniqueFileURL(
            in: tempRoot,
            now: date,
            fileExtension: "mp4",
            timeZone: timeZone
        )
        let reserved2 = try OutputPathManager.reserveUniqueFileURL(
            in: tempRoot,
            now: date,
            fileExtension: "mp4",
            timeZone: timeZone
        )
        XCTAssertEqual(reserved1.lastPathComponent, "SnapCat_2025-12-29_08-40-15.mp4")
        XCTAssertEqual(reserved2.lastPathComponent, "SnapCat_2025-12-29_08-40-15_2.mp4")
        XCTAssertTrue(FileManager.default.fileExists(atPath: reserved1.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: reserved2.path))

        // Concurrent reservations must produce unique filenames without collisions.
        let concurrentDir = tempRoot.appendingPathComponent("concurrent", isDirectory: true)
        let lock = OSAllocatedUnfairLock(initialState: [URL]())
        let group = DispatchGroup()
        for _ in 0..<8 {
            group.enter()
            DispatchQueue.global(qos: .userInitiated).async {
                defer { group.leave() }
                if let url = try? OutputPathManager.reserveUniqueFileURL(
                    in: concurrentDir,
                    now: date,
                    fileExtension: "mp4",
                    timeZone: timeZone
                ) {
                    lock.withLock { $0.append(url) }
                }
            }
        }
        group.wait()
        let reservedURLs = lock.withLock { $0 }
        XCTAssertEqual(reservedURLs.count, 8)
        XCTAssertEqual(Set(reservedURLs.map(\.lastPathComponent)).count, 8)

        // Exclusive write must never overwrite an existing file.
        let firstPayload = Data("first-image".utf8)
        let secondPayload = Data("second-image".utf8)
        let written1 = try OutputPathManager.writeExclusively(
            data: firstPayload,
            in: tempRoot,
            fileExtension: "png",
            now: date,
            timeZone: timeZone
        )
        let written2 = try OutputPathManager.writeExclusively(
            data: secondPayload,
            in: tempRoot,
            fileExtension: "png",
            now: date,
            timeZone: timeZone
        )
        XCTAssertEqual(written1.lastPathComponent, "SnapCat_2025-12-29_08-40-15.png")
        XCTAssertEqual(written2.lastPathComponent, "SnapCat_2025-12-29_08-40-15_2.png")
        XCTAssertEqual(try Data(contentsOf: written1), firstPayload)
        XCTAssertEqual(try Data(contentsOf: written2), secondPayload)
    }

    // MARK: - SettingsStore

    @MainActor
    func testSettingsStoreRoundTripAllFields() throws {
        let defaults = makeIsolatedUserDefaults()
        let tempDir = try makeTempDirectory()

        let store = SettingsStore(userDefaults: defaults, keyPrefix: "test.snapcat.")
        let updated = AppSettings(
            defaultOutputDirectoryPath: tempDir.path,
            screenshotHotkey: HotkeyBinding(keyCode: 1, modifiers: [.command, .option], keyDisplay: "S"),
            recordingHotkey: HotkeyBinding(keyCode: 14, modifiers: [.control, .shift], keyDisplay: "E"),
            recordingFPS: .fps30,
            defaultCaptureSystemAudio: false,
            defaultCaptureMicrophone: true,
            preferredMicrophoneID: "mic-123",
            countdownEnabled: true,
            showFloatingControlBar: false,
            showCursorInRecording: false,
            hasShownShortcutOnboarding: true
        )
        store.saveSettings(updated)

        let reloaded = SettingsStore(userDefaults: defaults, keyPrefix: "test.snapcat.")
        XCTAssertEqual(reloaded.settings, updated)
        XCTAssertTrue(reloaded.settings.hasShownShortcutOnboarding)
        XCTAssertEqual(reloaded.settings.defaultOutputDirectoryURL.path, tempDir.path)

        reloaded.resetHotkeysToDefault()
        XCTAssertEqual(reloaded.settings.screenshotHotkey, .defaultScreenshot)
        XCTAssertEqual(reloaded.settings.recordingHotkey, .defaultRecording)
    }

    @MainActor
    func testSettingsStoreRecentCapturesCapAndPruneMissingFiles() throws {
        let defaults = makeIsolatedUserDefaults()
        let tempDir = try makeTempDirectory()
        let store = SettingsStore(userDefaults: defaults, keyPrefix: "test.recent.")

        // Non-existent file must NOT be recorded (mirrors clipboard-only rule).
        let ghostURL = tempDir.appendingPathComponent("ghost.png")
        XCTAssertNil(
            store.recordSavedCapture(kind: .screenshot, fileURL: ghostURL, pixelSize: PixelSize(width: 100, height: 100))
        )
        XCTAssertTrue(store.recentCaptures.isEmpty)

        var fileURLs: [URL] = []
        for index in 0..<25 {
            let fileURL = tempDir.appendingPathComponent("capture_\(index).mp4")
            try Data(repeating: UInt8(index), count: 16).write(to: fileURL)
            fileURLs.append(fileURL)
            let recorded = store.recordSavedCapture(
                kind: index.isMultiple(of: 2) ? .recording : .screenshot,
                fileURL: fileURL,
                pixelSize: PixelSize(width: 1920, height: 1080),
                durationSeconds: index.isMultiple(of: 2) ? 12.5 : nil
            )
            XCTAssertNotNil(recorded)
            XCTAssertEqual(recorded?.fileSizeBytes, 16)
        }

        // Retained count capped at 20, newest first.
        XCTAssertEqual(store.recentCaptures.count, 20)
        XCTAssertEqual(store.recentCaptures.first?.fileURL.lastPathComponent, "capture_24.mp4")
        XCTAssertEqual(store.recentCaptures.last?.fileURL.lastPathComponent, "capture_5.mp4")

        // Delete one retained file and verify prune callback & reload filtering.
        let deletedURL = fileURLs[24]
        try FileManager.default.removeItem(at: deletedURL)

        var prunedItems: [RecentCaptureItem] = []
        store.onRecentCapturesPruned = { prunedItems = $0 }
        let removed = store.pruneMissingRecentCaptures()
        XCTAssertEqual(removed.count, 1)
        XCTAssertEqual(removed.first?.fileURL.lastPathComponent, "capture_24.mp4")
        XCTAssertEqual(prunedItems.count, 1)
        XCTAssertEqual(store.recentCaptures.count, 19)

        // Delete another file on disk and instantiate a fresh store to confirm load-time filtering.
        try FileManager.default.removeItem(at: fileURLs[23])
        let reloaded = SettingsStore(userDefaults: defaults, keyPrefix: "test.recent.")
        XCTAssertEqual(reloaded.recentCaptures.count, 18)
        XCTAssertEqual(reloaded.recentCaptures.first?.fileURL.lastPathComponent, "capture_22.mp4")
    }

    @MainActor
    func testRuntimePruningPersistsSurvivorsAndOnlyReportsNewlyMissingFiles() throws {
        let defaults = makeIsolatedUserDefaults()
        let directory = try makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = SettingsStore(userDefaults: defaults, keyPrefix: "runtime.")
        let items = try ["first.png", "movie.mp4", "last.png"].map { name in
            let url = directory.appendingPathComponent(name)
            try Data([1]).write(to: url)
            return try XCTUnwrap(store.recordSavedCapture(
                kind: name.hasSuffix(".mp4") ? .recording : .screenshot,
                fileURL: url, pixelSize: PixelSize(width: 1, height: 1)
            ))
        }
        // Read raw persistence so launch-time filtering cannot hide a missed write.
        func persistedIDs() throws -> [UUID] {
            let data = try XCTUnwrap(defaults.data(forKey: "runtime.recentCaptures"))
            let decoder = JSONDecoder()
            decoder.dateDecodingStrategy = .iso8601
            return try decoder.decode([RecentCaptureItem].self, from: data).map(\.id)
        }

        var callbacks: [[RecentCaptureItem]] = []
        store.onRecentCapturesPruned = { callbacks.append($0) }
        XCTAssertTrue(store.pruneMissingRecentCaptures().isEmpty)
        XCTAssertTrue(callbacks.isEmpty)

        try FileManager.default.removeItem(at: items[1].fileURL)
        XCTAssertEqual(store.pruneMissingRecentCaptures(), [items[1]])
        XCTAssertEqual(store.recentCaptures, [items[2], items[0]])
        XCTAssertEqual(try persistedIDs(), [items[2].id, items[0].id])
        XCTAssertEqual(callbacks, [[items[1]]])

        try FileManager.default.removeItem(at: items[0].fileURL)
        try FileManager.default.removeItem(at: items[2].fileURL)
        XCTAssertEqual(store.pruneMissingRecentCaptures(), [items[2], items[0]])
        XCTAssertTrue(store.recentCaptures.isEmpty)
        XCTAssertEqual(try persistedIDs(), [])
        XCTAssertTrue(store.pruneMissingRecentCaptures().isEmpty)
        XCTAssertEqual(callbacks, [[items[1]], [items[2], items[0]]])
    }

    @MainActor
    func testSettingsStorePermissionHandoffLifecycle() {
        let defaults = makeIsolatedUserDefaults()
        let store = SettingsStore(userDefaults: defaults, keyPrefix: "test.handoff.")

        XCTAssertNil(store.peekPermissionHandoff())
        XCTAssertNil(store.consumePermissionHandoff())

        let handoff = PendingPermissionHandoff(
            requestedCaptureIntent: .recording,
            wasScreenGrantedBefore: false,
            createdAt: Date(timeIntervalSince1970: 1_766_997_600)
        )
        store.savePermissionHandoff(handoff)

        // Peek is non-destructive.
        XCTAssertEqual(store.peekPermissionHandoff(), handoff)
        XCTAssertEqual(store.peekPermissionHandoff(), handoff)

        // Consume returns once and clears storage.
        XCTAssertEqual(store.consumePermissionHandoff(), handoff)
        XCTAssertNil(store.peekPermissionHandoff())
        XCTAssertNil(store.consumePermissionHandoff())

        // Clear removes unconsumed handoff.
        store.savePermissionHandoff(handoff)
        store.clearPermissionHandoff()
        XCTAssertNil(store.peekPermissionHandoff())
    }

    // MARK: - PermissionService

    @MainActor
    func testPermissionServiceStatusTransitionsAndActions() async throws {
        let screenGranted = OSAllocatedUnfairLock(initialState: false)
        let micStatus = OSAllocatedUnfairLock(initialState: AVAuthorizationStatus.notDetermined)
        var openedURLs: [URL] = []
        var relaunchCount = 0
        let fakeMics = [
            AudioInputDevice(id: "built-in", name: "MacBook Pro 麦克风", isDefault: true),
            AudioInputDevice(id: "usb-mic", name: "USB 电容麦", isDefault: false)
        ]

        let service = PermissionService(
            dependencies: .init(
                checkScreenRecording: { screenGranted.withLock { $0 } },
                checkMicrophoneStatus: { micStatus.withLock { $0 } },
                requestMicrophone: {
                    micStatus.withLock { $0 = .authorized }
                    return true
                },
                openURL: { url in
                    openedURLs.append(url)
                    return true
                },
                relaunchHandler: {
                    relaunchCount += 1
                },
                discoverMicrophones: { fakeMics }
            )
        )

        // Initial: notGranted
        XCTAssertEqual(service.currentSnapshot(), PermissionSnapshot(screenRecording: .notGranted, microphone: .notGranted))

        // awaitingApproval
        service.markAwaitingApproval(.screenRecording)
        service.markAwaitingApproval(.microphone)
        XCTAssertEqual(
            service.currentSnapshot(),
            PermissionSnapshot(screenRecording: .awaitingApproval, microphone: .awaitingApproval)
        )

        // needsRelaunch applies only to screenRecording; microphone never enters needsRelaunch
        service.markNeedsRelaunch(.screenRecording)
        service.markNeedsRelaunch(.microphone)
        XCTAssertEqual(service.currentSnapshot().screenRecording, .needsRelaunch)
        XCTAssertEqual(service.currentSnapshot().microphone, .awaitingApproval)
        XCTAssertFalse(service.currentSnapshot().isScreenCaptureReady)

        service.clearTrackingState(for: .microphone)
        micStatus.withLock { $0 = .denied }
        service.markNeedsRelaunch(.microphone)
        XCTAssertEqual(service.currentSnapshot().microphone, .notGranted)
        micStatus.withLock { $0 = .restricted }
        service.markNeedsRelaunch(.microphone)
        XCTAssertEqual(service.currentSnapshot().microphone, .notGranted)
        XCTAssertEqual(PermissionService.mapMicrophoneStatus(.denied, awaitingApproval: false), .notGranted)
        XCTAssertEqual(PermissionService.mapMicrophoneStatus(.restricted, awaitingApproval: false), .notGranted)
        XCTAssertEqual(PermissionService.mapMicrophoneStatus(.denied, awaitingApproval: true), .awaitingApproval)
        XCTAssertEqual(PermissionService.mapMicrophoneStatus(.authorized, awaitingApproval: true), .granted)
        micStatus.withLock { $0 = .notDetermined }

        // granted clears tracking flags
        screenGranted.withLock { $0 = true }
        XCTAssertEqual(service.currentSnapshot().screenRecording, .granted)
        XCTAssertTrue(service.currentSnapshot().isScreenCaptureReady)

        // explicit microphone request
        let grantedMic = await service.requestMicrophoneAccess()
        XCTAssertTrue(grantedMic)
        XCTAssertEqual(service.currentSnapshot().microphone, .granted)

        // System Settings deep links
        XCTAssertTrue(service.openScreenRecordingSystemSettings())
        XCTAssertTrue(service.openMicrophoneSystemSettings())
        XCTAssertEqual(
            openedURLs,
            [
                URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture")!,
                URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Microphone")!
            ]
        )

        // Relaunch helper invokes injected closure without terminating test process
        try service.relaunchApplication()
        XCTAssertEqual(relaunchCount, 1)

        // Device discovery
        XCTAssertEqual(service.availableAudioInputDevices(), fakeMics)
    }

    // MARK: - GlobalHotkeyManager

    @MainActor
    func testGlobalHotkeyManagerCarbonModifierConversion() {
        XCTAssertEqual(GlobalHotkeyManager.carbonModifiers(from: []), 0)
        XCTAssertEqual(GlobalHotkeyManager.carbonModifiers(from: .command), UInt32(cmdKey))
        XCTAssertEqual(GlobalHotkeyManager.carbonModifiers(from: .shift), UInt32(shiftKey))
        XCTAssertEqual(GlobalHotkeyManager.carbonModifiers(from: .option), UInt32(optionKey))
        XCTAssertEqual(GlobalHotkeyManager.carbonModifiers(from: .control), UInt32(controlKey))

        let all = GlobalHotkeyManager.carbonModifiers(from: [.command, .shift, .option, .control])
        let expected = UInt32(cmdKey | shiftKey | optionKey | controlKey)
        XCTAssertEqual(all, expected)
    }

    @MainActor
    func testGlobalHotkeyManagerConflictRollbackAndDispatch() {
        var failNextRegister = false
        let activeIDs = OSAllocatedUnfairLock(initialState: [UInt32: (keyCode: UInt32, mods: UInt32)]())
        var triggeredActions: [CaptureKind] = []

        let manager = GlobalHotkeyManager(
            backend: .init(
                register: { id, keyCode, mods in
                    if failNextRegister {
                        failNextRegister = false
                        return OSStatus(eventHotKeyExistsErr)
                    }
                    activeIDs.withLock { $0[id] = (keyCode, mods) }
                    return noErr
                },
                unregister: { id in
                    activeIDs.withLock { _ = $0.removeValue(forKey: id) }
                },
                ensureEventHandlerInstalled: { noErr }
            )
        )
        manager.onHotkeyTriggered = { action in
            triggeredActions.append(action)
        }

        XCTAssertTrue(manager.register(.defaultScreenshot, for: .screenshot))
        XCTAssertTrue(manager.register(.defaultRecording, for: .recording))
        XCTAssertEqual(activeIDs.withLock { $0.count }, 2)

        // Conflict with existing recording hotkey must fail and preserve old binding.
        XCTAssertTrue(GlobalHotkeyManager.hasConflict(.defaultRecording, .defaultRecording))
        XCTAssertFalse(manager.register(.defaultRecording, for: .screenshot))
        XCTAssertEqual(manager.binding(for: .screenshot), .defaultScreenshot)
        XCTAssertEqual(manager.binding(for: .recording), .defaultRecording)

        // Re-registering same binding for same action succeeds.
        XCTAssertTrue(manager.register(.defaultScreenshot, for: .screenshot))

        // Backend registration failure must rollback previous binding.
        let newBinding = HotkeyBinding(keyCode: 1, modifiers: [.command, .option], keyDisplay: "S")
        failNextRegister = true
        XCTAssertFalse(manager.register(newBinding, for: .screenshot))
        XCTAssertEqual(manager.binding(for: .screenshot), .defaultScreenshot)
        XCTAssertEqual(activeIDs.withLock { $0.count }, 2)

        // Trigger callback dispatch
        manager.handleHotkeyAction(.screenshot)
        manager.handleHotkeyAction(.recording)
        XCTAssertEqual(triggeredActions, [.screenshot, .recording])

        // Unregister removes handle and ignores future trigger
        manager.unregister(.screenshot)
        XCTAssertNil(manager.binding(for: .screenshot))
        XCTAssertEqual(activeIDs.withLock { $0.count }, 1)
        manager.handleHotkeyAction(.screenshot)
        XCTAssertEqual(triggeredActions, [.screenshot, .recording])

        manager.unregisterAll()
        XCTAssertTrue(activeIDs.withLock { $0.isEmpty })
    }

    @MainActor
    func testGlobalHotkeyManagerReregisterAfterUnregisterAllAndDeinitCleanup() {
        let activeIDs = OSAllocatedUnfairLock(initialState: Set<UInt32>())
        let unregisteredIDs = OSAllocatedUnfairLock(initialState: [UInt32]())
        var triggeredActions: [CaptureKind] = []

        var capturedInstanceID: UInt32 = 0
        do {
            let manager = GlobalHotkeyManager(
                backend: .init(
                    register: { id, _, _ in
                        activeIDs.withLock { _ = $0.insert(id) }
                        return noErr
                    },
                    unregister: { id in
                        activeIDs.withLock { _ = $0.remove(id) }
                        unregisteredIDs.withLock { $0.append(id) }
                    },
                    ensureEventHandlerInstalled: { noErr }
                )
            )
            capturedInstanceID = manager.instanceID
            manager.onHotkeyTriggered = { action in
                triggeredActions.append(action)
            }

            let screenshotID = GlobalHotkeyManager.encodeID(instanceID: capturedInstanceID, action: .screenshot)
            let recordingID = GlobalHotkeyManager.encodeID(instanceID: capturedInstanceID, action: .recording)

            // Initial register -> dispatch via real static encodedID entrypoint
            XCTAssertTrue(manager.register(.defaultScreenshot, for: .screenshot))
            XCTAssertTrue(GlobalHotkeyManager.isRegisteredInSharedRegistry(instanceID: capturedInstanceID))
            GlobalHotkeyManager.dispatch(encodedID: screenshotID)
            XCTAssertEqual(triggeredActions, [.screenshot])

            // unregisterAll clears registry and active handles
            manager.unregisterAll()
            XCTAssertFalse(GlobalHotkeyManager.isRegisteredInSharedRegistry(instanceID: capturedInstanceID))
            XCTAssertTrue(activeIDs.withLock { $0.isEmpty })
            GlobalHotkeyManager.dispatch(encodedID: screenshotID)
            XCTAssertEqual(triggeredActions, [.screenshot])

            // Re-registering after unregisterAll MUST restore registry so static dispatch works again
            XCTAssertTrue(manager.register(.defaultScreenshot, for: .screenshot))
            XCTAssertTrue(manager.register(.defaultRecording, for: .recording))
            XCTAssertTrue(GlobalHotkeyManager.isRegisteredInSharedRegistry(instanceID: capturedInstanceID))
            GlobalHotkeyManager.dispatch(encodedID: screenshotID)
            GlobalHotkeyManager.dispatch(encodedID: recordingID)
            XCTAssertEqual(triggeredActions, [.screenshot, .screenshot, .recording])
            XCTAssertEqual(activeIDs.withLock { $0.count }, 2)
        }

        // After deinit, both shared registry entry and active handles must be cleaned up immediately.
        XCTAssertFalse(GlobalHotkeyManager.isRegisteredInSharedRegistry(instanceID: capturedInstanceID))
        XCTAssertTrue(activeIDs.withLock { $0.isEmpty })
        let expectedScreenshotID = GlobalHotkeyManager.encodeID(instanceID: capturedInstanceID, action: .screenshot)
        let expectedRecordingID = GlobalHotkeyManager.encodeID(instanceID: capturedInstanceID, action: .recording)
        let recordedUnregisters = unregisteredIDs.withLock { $0 }
        XCTAssertTrue(recordedUnregisters.contains(expectedScreenshotID))
        XCTAssertTrue(recordedUnregisters.contains(expectedRecordingID))
    }

    // MARK: - ClipboardService

    func testClipboardServiceCopiesPNGAndTIFFToIsolatedPasteboard() throws {
        let pasteboard = NSPasteboard.withUniqueName()
        defer { pasteboard.releaseGlobally() }

        let sourceImage = try makeTestImage(width: 96, height: 60)
        try ClipboardService.copyImage(sourceImage, to: pasteboard)

        let pngData = try XCTUnwrap(pasteboard.data(forType: .png))
        let tiffData = try XCTUnwrap(pasteboard.data(forType: .tiff))

        XCTAssertFalse(pngData.isEmpty)
        XCTAssertFalse(tiffData.isEmpty)
        XCTAssertEqual(imageSize(from: pngData), PixelSize(width: 96, height: 60))
        XCTAssertEqual(imageSize(from: tiffData), PixelSize(width: 96, height: 60))
    }

    func testClipboardServiceCopiesFileURLToIsolatedPasteboard() throws {
        let pasteboard = NSPasteboard.withUniqueName()
        defer { pasteboard.releaseGlobally() }

        let tempDir = try makeTempDirectory()
        let videoURL = tempDir.appendingPathComponent("SnapCat_sample.mp4")
        try Data([0x00, 0x01]).write(to: videoURL)

        try ClipboardService.copyFileURL(videoURL, to: pasteboard)

        let urls = pasteboard.readObjects(forClasses: [NSURL.self], options: nil) as? [URL]
        XCTAssertEqual(urls?.first?.standardizedFileURL, videoURL.standardizedFileURL)
    }
}
