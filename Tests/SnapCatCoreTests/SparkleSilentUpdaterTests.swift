import AppKit
import SnapCatCore
import Sparkle
import SwiftUI
import XCTest
@testable import SnapCatApp

@MainActor
final class SparkleSilentUpdaterTests: XCTestCase {
    private let ready = UpdateButtonState.readyToRestart(version: "1.1.0")
    private let restarting = UpdateButtonState.restarting(version: "1.1.0")

    func testNonAppStartupAndFeedValidation() {
        let service = SparkleSilentUpdater()
        let localFeed = "http://127.0.0.1:8080/appcast.xml"
        XCTAssertEqual(SparkleSilentUpdater.validFeedURL(localFeed), localFeed)
        XCTAssertNotNil(SparkleSilentUpdater.validFeedURL("https://example.com/appcast.xml"))
        for invalid in ["", "relative/path", "https://", "http://bad host/feed", "file:///tmp/appcast.xml"] {
            XCTAssertNil(SparkleSilentUpdater.validFeedURL(invalid))
        }
        service.start(environment: ["SNAPCAT_UPDATE_FEED_URL": localFeed])
        service.triggerRestartToUpdate()
        XCTAssertEqual(service.state, .hidden)
        service.shutdown()
    }

    #if DEBUG
    func testMockVersionIsOptInAndDoesNotLaunchSparkle() {
        let service = SparkleSilentUpdater()
        service.start(environment: ["SNAPCAT_MOCK_UPDATE_VERSION": "  "])
        XCTAssertEqual(service.state, .hidden)
        service.start(environment: ["SNAPCAT_MOCK_UPDATE_VERSION": " 1.1.0 "])
        XCTAssertEqual(service.state, ready)
        service.triggerRestartToUpdate()
        XCTAssertEqual(service.state, restarting)
        service.shutdown()
        XCTAssertEqual(service.state, .hidden)
    }
    #endif

    func testPermissionAndDownloadCallbacksStaySilent() {
        let service = SparkleSilentUpdater()
        // These delegate methods are optional. A misspelled Swift name would
        // still compile but Sparkle would silently ignore the implementation.
        XCTAssertTrue(service.responds(to: #selector(SPUUpdaterDelegate.updaterShouldPromptForPermissionToCheck(forUpdates:))))
        XCTAssertTrue(service.responds(to: #selector(SPUUpdaterDelegate.feedURLString(for:))))
        XCTAssertTrue(service.responds(to: #selector(SPUUpdaterDelegate.updater(_:willInstallUpdateOnQuit:immediateInstallationBlock:))))
        XCTAssertTrue(service.responds(to: #selector(SPUUpdaterDelegate.updater(_:didAbortWithError:))))
        XCTAssertTrue(service.responds(to: #selector(SPUUpdaterDelegate.updater(_:didFinishUpdateCycleFor:error:))))
        service.onStateChange = { _ in XCTFail("Unexpected visible state") }
        service.onUserNotice = { _ in XCTFail("Unexpected toast") }
        var permissions = [SUUpdatePermissionResponse]()
        service.show(SPUUpdatePermissionRequest(systemProfile: [])) { permissions.append($0) }
        XCTAssertEqual(permissions.map(\.automaticUpdateChecks), [true])
        XCTAssertEqual(permissions.map(\.sendSystemProfile), [false])

        var replies = [SPUUserUpdateChoice]()
        service.showUserInitiatedUpdateCheck { XCTFail("Cancelled check") }
        service.handleUpdateFound(version: "1.1.0", informationOnly: true, stage: .notDownloaded) { replies.append($0) }
        for stage: SPUUserUpdateStage in [.notDownloaded, .downloaded] {
            service.handleUpdateFound(version: "1.1.0", informationOnly: false, stage: stage) { replies.append($0) }
        }
        XCTAssertEqual(replies, [.dismiss, .install, .install])
        service.showDownloadInitiated { XCTFail("Cancelled download") }
        service.showDownloadDidReceiveExpectedContentLength(1024)
        service.showDownloadDidReceiveData(ofLength: 1024)
        service.showDownloadDidStartExtractingUpdate()
        service.showExtractionReceivedProgress(1)
        service.triggerRestartToUpdate()
        XCTAssertEqual(service.state, .hidden)

        var acknowledgements = 0
        service.showUpdateNotFoundWithError(CancellationError()) { acknowledgements += 1 }
        service.showUpdaterError(CancellationError()) { acknowledgements += 1 }
        XCTAssertEqual(acknowledgements, 2)
    }

    func testAutomaticHandoffSurvivesDismissalAndRestartIsAtomic() {
        let service = SparkleSilentUpdater()
        var states = [UpdateButtonState]()
        var installs = 0
        service.onStateChange = { states.append($0) }
        service.stageAutomaticUpdate(version: "1.1.0") { [weak service] in
            XCTAssertEqual(service?.state, self.restarting)
            installs += 1
        }
        service.dismissUpdateInstallation()
        XCTAssertEqual(service.state, ready)
        service.triggerRestartToUpdate()
        service.dismissUpdateInstallation()
        service.triggerRestartToUpdate()
        XCTAssertEqual(installs, 1)
        XCTAssertEqual(states, [ready, restarting])
    }

    func testReadyAndResumedInstallationConsumeOneReply() {
        for stage: SPUUserUpdateStage in [.downloaded, .installing] {
            let service = SparkleSilentUpdater()
            var replies = [SPUUserUpdateChoice]()
            service.handleUpdateFound(version: "1.1.0", informationOnly: false, stage: stage) { replies.append($0) }
            if stage == .downloaded {
                XCTAssertEqual(replies, [.install])
                replies.removeAll()
                service.showReady { replies.append($0) }
            }
            XCTAssertEqual(service.state, ready)
            service.setCaptureGuard(active: true, reason: nil)
            service.triggerRestartToUpdate()
            XCTAssertTrue(replies.isEmpty)
            service.setCaptureGuard(active: false, reason: nil)
            service.triggerRestartToUpdate()
            service.triggerRestartToUpdate()
            XCTAssertEqual(service.state, restarting)
            XCTAssertEqual(replies, [.install])
            var notices = [String]()
            service.onUserNotice = { notices.append($0) }
            var acknowledged = false
            service.showUpdaterError(CancellationError()) { acknowledged = true }
            XCTAssertTrue(acknowledged)
            XCTAssertEqual(service.state, .hidden)
            XCTAssertEqual(notices.count, 1)
            service.triggerRestartToUpdate()
            XCTAssertEqual(replies, [.install])
        }
    }

    func testDismissAndShutdownRevokeTemporaryReplies() {
        let service = SparkleSilentUpdater()
        var replies = [SPUUserUpdateChoice]()
        service.showReady { replies.append($0) }
        service.dismissUpdateInstallation()
        service.triggerRestartToUpdate()
        XCTAssertEqual(service.state, .hidden)
        XCTAssertTrue(replies.isEmpty)
        service.showReady { replies.append($0) }
        service.shutdown()
        service.shutdown()
        service.showReady { replies.append($0) }
        XCTAssertEqual(replies, [.dismiss, .dismiss])
        XCTAssertEqual(service.state, .hidden)
    }

    func testAbortRevokesAutomaticHandoffAndCycleCompletionDoesNotNotifyTwice() {
        let service = SparkleSilentUpdater()
        // Only supply the delegate argument. Never start this updater or schedule a check.
        let updater = SPUUpdater(hostBundle: .main, applicationBundle: .main, userDriver: service, delegate: service)
        var notices = [String]()
        var installs = 0
        service.onUserNotice = { notices.append($0) }
        service.stageAutomaticUpdate(version: "1.1.0") { installs += 1 }
        service.updater(updater, didFinishUpdateCycleFor: .updatesInBackground, error: nil)
        XCTAssertEqual(service.state, ready)
        service.triggerRestartToUpdate()
        XCTAssertEqual(service.state, restarting)
        service.updater(updater, didAbortWithError: CancellationError())
        XCTAssertEqual(service.state, .hidden)
        service.updater(updater, didFinishUpdateCycleFor: .updatesInBackground, error: CancellationError())
        service.dismissUpdateInstallation()
        XCTAssertEqual(notices, ["更新未完成，请稍后重试"])
        service.showReady { XCTAssertEqual($0, .install) }
        service.triggerRestartToUpdate()
        XCTAssertEqual(installs, 1)
        XCTAssertEqual(service.state, .restarting(version: ""))
        service.updater(updater, didFinishUpdateCycleFor: .updatesInBackground, error: nil)
        XCTAssertEqual(service.state, .hidden)
        XCTAssertEqual(notices.count, 2)
    }

    func testDismissDuringUIRestartReleasesCoordinatorCaptureLock() {
        let service = SparkleSilentUpdater()
        let permissionService = permissions()
        let coordinator = AppCoordinator(permissionService: permissionService, updateService: service)
        var notices = [String]()
        service.onUserNotice = { notices.append($0) }
        service.handleUpdateFound(version: "1.1.0", informationOnly: false, stage: .installing) {
            XCTAssertEqual($0, .install)
        }
        coordinator.triggerRestartToUpdate()
        service.showInstallingUpdate(withApplicationTerminated: false) { XCTFail("Expired retry") }
        XCTAssertEqual(coordinator.updateState, restarting)
        permissionService.markNeedsRelaunch(.screenRecording)
        coordinator.startScreenshotFlow()
        XCTAssertEqual(coordinator.permissions.screenRecording, .notGranted)

        service.dismissUpdateInstallation()
        XCTAssertEqual(coordinator.updateState, .hidden)
        XCTAssertEqual(notices, ["更新未完成，请稍后重试"])
        coordinator.startScreenshotFlow()
        XCTAssertEqual(coordinator.permissions.screenRecording, .needsRelaunch)
        permissionService.clearTrackingState(for: .screenRecording)
        coordinator.startRecordingPrepFlow()
        XCTAssertEqual(coordinator.permissions.screenRecording, .notGranted)
        coordinator.shutdown()
    }

    func testCancelledTerminationRetriesWithoutReusingInstallReply() {
        let service = SparkleSilentUpdater()
        var replies = [SPUUserUpdateChoice]()
        var retries = 0
        var notices = [String]()
        service.onUserNotice = { notices.append($0) }
        service.handleUpdateFound(version: "1.1.0", informationOnly: false, stage: .installing) { replies.append($0) }
        service.triggerRestartToUpdate()
        service.showInstallingUpdate(withApplicationTerminated: false) { retries += 1 }
        service.handleTerminationCancelled()
        XCTAssertEqual(service.state, ready)
        XCTAssertTrue(notices.isEmpty)
        service.setCaptureGuard(active: true, reason: "录屏中")
        service.triggerRestartToUpdate()
        XCTAssertEqual(retries, 0)
        service.setCaptureGuard(active: false, reason: nil)
        for count in 1...2 {
            service.triggerRestartToUpdate()
            XCTAssertEqual(service.state, restarting)
            XCTAssertEqual(retries, count)
            service.handleTerminationCancelled()
            XCTAssertEqual(service.state, ready)
        }
        XCTAssertEqual(replies, [.install])
        XCTAssertEqual(notices, ["录屏中"])
        service.dismissUpdateInstallation()
        XCTAssertEqual(service.state, .hidden)
    }

    func testCancelledTerminationWithoutLiveHandlerUnlocksAndNotifiesOnce() {
        let service = SparkleSilentUpdater()
        var notices = [String]()
        service.onUserNotice = { notices.append($0) }
        service.showReady { XCTAssertEqual($0, .install) }
        service.triggerRestartToUpdate()
        service.showInstallingUpdate(withApplicationTerminated: true) { XCTFail("Cannot retry a terminated app") }
        service.handleTerminationCancelled()
        service.handleTerminationCancelled()
        XCTAssertEqual(service.state, .hidden)
        XCTAssertEqual(notices, ["更新未完成，请稍后重试"])
    }

    func testRestartTimeoutUnlocksWithAndWithoutReusableAction() async throws {
        for canRetry in [true, false] {
            let service = SparkleSilentUpdater(restartTimeoutNanoseconds: 50_000_000)
            var notices = [String]()
            var installs = 0
            service.onUserNotice = { notices.append($0) }
            if canRetry {
                service.stageAutomaticUpdate(version: "1.1.0") { installs += 1 }
            } else {
                service.handleUpdateFound(version: "1.1.0", informationOnly: false, stage: .installing) { _ in
                    installs += 1
                }
            }
            service.triggerRestartToUpdate()
            XCTAssertEqual(service.state, restarting)
            let deadline = ContinuousClock.now + .seconds(2)
            while service.state == restarting && ContinuousClock.now < deadline {
                try await Task.sleep(for: .milliseconds(10))
            }
            XCTAssertEqual(service.state, canRetry ? ready : .hidden)
            XCTAssertEqual(notices, ["未能自动退出以完成更新，请重试"])
            service.triggerRestartToUpdate()
            XCTAssertEqual(installs, canRetry ? 2 : 1)
            service.shutdown()
            try await Task.sleep(for: .milliseconds(80))
            XCTAssertEqual(service.state, .hidden)
            XCTAssertEqual(notices.count, 1)
        }
    }

    func testRestartErrorWithReusableHandlerAllowsRetryAndAcknowledgesCompletion() {
        let service = SparkleSilentUpdater()
        var installs = 0
        var notices = [String]()
        var acknowledgements = 0
        service.onUserNotice = { notices.append($0) }
        service.stageAutomaticUpdate(version: "1.1.0") { installs += 1 }
        service.triggerRestartToUpdate()
        service.showUpdaterError(CancellationError()) { acknowledgements += 1 }
        XCTAssertEqual(acknowledgements, 1)
        XCTAssertEqual(notices.count, 1)
        XCTAssertEqual(service.state, ready)
        service.dismissUpdateInstallation()
        service.triggerRestartToUpdate()
        XCTAssertEqual(installs, 2)
        service.showUpdateInstalledAndRelaunched(true) { acknowledgements += 1 }
        XCTAssertEqual(acknowledgements, 2)
        XCTAssertEqual(service.state, .hidden)
    }

    func testRecordingGuardBlocksUntilIdle() {
        let service = SparkleSilentUpdater()
        var installs = 0
        var notices = [String]()
        service.onUserNotice = { notices.append($0) }
        service.stageAutomaticUpdate(version: "1.1.0") { installs += 1 }
        let phases: [RecordingSessionState] = [.preparing, .countdown(remaining: 3), .recording, .paused, .finalizing]
        for phase in phases {
            service.setCaptureGuard(active: AppCoordinator.isActiveRecordingState(phase), reason: "录屏尚未结束")
            service.triggerRestartToUpdate()
            XCTAssertEqual(service.state, ready, "phase: \(phase)")
            XCTAssertEqual(installs, 0)
        }
        XCTAssertEqual(notices, Array(repeating: "录屏尚未结束", count: phases.count))
        service.setCaptureGuard(active: AppCoordinator.isActiveRecordingState(.idle), reason: nil)
        service.triggerRestartToUpdate()
        XCTAssertEqual(installs, 1)
    }

    private final class ScreenshotStub: ScreenshotFlowControlling {
        var isActive = true
        func present(snapshots: [DisplaySnapshot], windows: [WindowCandidate], defaultSaveDirectory: URL,
                     onCompleted: @escaping @MainActor (ScreenshotFlowOutcome) -> Void) {
            XCTFail("Unexpected capture")
        }
        func dismiss() { isActive = false }
    }

    private func permissions() -> PermissionService {
        PermissionService(dependencies: .init(
            checkScreenRecording: { false }, checkMicrophoneStatus: { .denied }, discoverMicrophones: { [] }
        ))
    }

    func testCoordinatorRechecksScreenshotAndLocksBothEntrypointsDuringRestart() {
        let service = SparkleSilentUpdater()
        let screenshot = ScreenshotStub()
        let permissionService = permissions()
        let coordinator = AppCoordinator(permissionService: permissionService, screenshotController: screenshot,
                                         updateService: service)
        var notices = [String]()
        var installs = 0
        service.onUserNotice = { notices.append($0) }
        service.stageAutomaticUpdate(version: "1.1.0") { installs += 1 }
        coordinator.triggerRestartToUpdate()
        XCTAssertEqual(notices, ["请先完成截图或停止录屏后再更新"])
        XCTAssertEqual(installs, 0)
        XCTAssertEqual(coordinator.updateState, ready)
        screenshot.dismiss()
        coordinator.triggerRestartToUpdate()
        XCTAssertEqual(installs, 1)
        XCTAssertEqual(coordinator.updateState, restarting)

        // Either entrypoint reaching the permission check would publish .needsRelaunch.
        permissionService.markNeedsRelaunch(.screenRecording)
        coordinator.startScreenshotFlow()
        coordinator.startRecordingPrepFlow()
        XCTAssertEqual(coordinator.permissions.screenRecording, .notGranted)
        coordinator.shutdown()
        XCTAssertEqual(service.state, .hidden)
    }

    func testFooterStateDoesNotChangeMeasuredPopoverSize() throws {
        _ = NSApplication.shared
        let actions = AppCoordinator(permissionService: permissions())
        let state = MenuBarPopoverState(settings: AppSettings(), recentCaptures: [], permissions: actions.permissions,
                                        recordingSnapshot: RecordingSessionSnapshot(), availableMicrophones: [],
                                        appVersionLabel: "v2.3.4")
        state.displayOptions.reduceMotion = true
        let canvas = PopoverCanvasLayout(buttonRect: CGRect(x: 500, y: 880, width: 28, height: 22),
                                         visibleFrame: CGRect(x: 0, y: 0, width: 1440, height: 875))
        let menu = MenuBarPopoverView(
            state: state, actions: actions, canvas: canvas, onCardChanged: { _ in },
            onRequestCollapse: {}, onRequestSwitchTab: { _ in }, onRequestOpenSettings: { _ in }
        )
        func renderFooter() throws -> NSBitmapImageRep {
            let renderer = ImageRenderer(content: menu.footerActions.frame(width: 368))
            renderer.scale = 2
            let pixels = NSBitmapImageRep(cgImage: try XCTUnwrap(renderer.cgImage))
            XCTAssertEqual(pixels.pixelsHigh, 88)
            return pixels
        }
        let labeled = try renderFooter()
        state.appVersionLabel = ""
        let blank = try renderFooter()
        // Only the left version label should change when clearing the injected version.
        func differs(in columns: Range<Int>) -> Bool {
            columns.contains { x in
                (0..<88).contains { y in labeled.colorAt(x: x, y: y) != blank.colorAt(x: x, y: y) }
            }
        }
        XCTAssertFalse(differs(in: 0..<32))
        XCTAssertTrue(differs(in: 32..<150))
        XCTAssertFalse(differs(in: 540..<736))
        state.appVersionLabel = "v2.3.4"

        let hosting = NSHostingView(rootView: menu)
        hosting.sizingOptions = []
        let panel = NSPanel(contentRect: CGRect(origin: CGPoint(x: -5000, y: -5000), size: canvas.frame.size),
                            styleMask: [.borderless], backing: .buffered, defer: false)
        panel.alphaValue = 0
        panel.contentView = hosting
        panel.orderBack(nil)
        defer { panel.orderOut(nil) }

        for (count, height): (Int, CGFloat) in [(0, 358), (2, 362), (4, 500)] {
            state.recentCaptures = (0..<count).map {
                RecentCaptureItem(kind: .screenshot, fileURL: URL(fileURLWithPath: "/tmp/snapcat-\($0).png"),
                                  fileSizeBytes: 1024, pixelSize: PixelSize(width: 320, height: 200))
            }
            for update in [UpdateButtonState.hidden, ready, restarting, .hidden] {
                state.updateState = update
                hosting.layoutSubtreeIfNeeded()
                RunLoop.main.run(until: Date().addingTimeInterval(0.05))
                hosting.layoutSubtreeIfNeeded()
                XCTAssertEqual(ceil(state.measuredMenuContentHeight), height, "update: \(update)")
                XCTAssertEqual(state.targetPopoverSize, CGSize(width: 368, height: height))
            }
        }
    }

    func testFooterSettingsAndQuitButtonSizes() throws {
        _ = NSApplication.shared
        for (symbol, size): (String, CGFloat) in [("gearshape", 15), ("power", 14.5)] {
            let renderer = ImageRenderer(content: FooterIconButton(symbol: symbol, size: size, action: {}))
            renderer.scale = 2
            let image = try XCTUnwrap(renderer.cgImage)
            XCTAssertEqual(image.width, 56, symbol)
            XCTAssertEqual(image.height, 56, symbol)
        }
    }

    func testFooterButtonKeepsCompactOpaqueSurfaceInBothAppearances() throws {
        _ = NSApplication.shared
        for dark in [false, true] {
            for solid in [false, true] {
                let palette = PopoverAppearance(dark: dark, solid: solid, reduceMotion: true, pixel: 0.5)
                for state in [ready, restarting] {
                    let renderer = ImageRenderer(content: FooterUpdateButton(state: state, restart: {})
                        .environment(\.popoverAppearance, palette)
                        .environment(\.colorScheme, dark ? .dark : .light)
                        .environment(\.displayScale, 2))
                    renderer.scale = 2
                    let pixels = NSBitmapImageRep(cgImage: try XCTUnwrap(renderer.cgImage))
                    XCTAssertEqual(pixels.pixelsWide, 56)
                    XCTAssertEqual(pixels.pixelsHigh, 56)
                    XCTAssertEqual(pixels.colorAt(x: 0, y: 0)?.alphaComponent, 0)
                    // ImageRenderer already produced sRGB samples. NSBitmapImageRep
                    // labels colorAt results as calibrated RGB, so read the channels directly.
                    let fill = try XCTUnwrap(pixels.colorAt(x: 5, y: 25))
                    XCTAssertEqual(fill.alphaComponent, 1)
                    XCTAssertEqual(fill.redComponent * 255, dark ? 31 : 237, accuracy: 1)
                    XCTAssertEqual(fill.greenComponent * 255, dark ? 48 : 245, accuracy: 1)
                    XCTAssertEqual(fill.blueComponent * 255, dark ? 68 : 255, accuracy: 1)
                }
            }
        }
    }
}
