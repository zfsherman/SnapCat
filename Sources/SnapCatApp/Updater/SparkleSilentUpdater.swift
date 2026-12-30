import Foundation
import SnapCatCore
import Sparkle

@MainActor
public final class SparkleSilentUpdater: NSObject, UpdateServiceControlling, SPUUserDriver, SPUUpdaterDelegate {
    public private(set) var state: UpdateButtonState = .hidden {
        didSet {
            guard state != oldValue else { return }
            restartTimeoutTask?.cancel()
            restartTimeoutTask = nil
            if case .restarting = state { scheduleRestartTimeout() }
            onStateChange?(state)
        }
    }
    public var onStateChange: ((UpdateButtonState) -> Void)?
    public var onUserNotice: ((String) -> Void)?

    private var updater: SPUUpdater?
    private var feedOverride: String?
    private var isShutDown = false
    private var isCaptureGuardActive = false
    private var captureGuardReason: String?

    // The automatic driver hands off a reusable action. UI driver replies only
    // belong to the current session and must be consumed at most once.
    private var immediateInstallationBlock: (() -> Void)?
    private var pendingInstallReply: ((SPUUserUpdateChoice) -> Void)?
    private var retryTerminatingApplication: (() -> Void)?
    private var downloadVersion: String?
    private let restartTimeoutNanoseconds: UInt64
    private var restartTimeoutTask: Task<Void, Never>?

    public init(restartTimeoutNanoseconds: UInt64 = 5_000_000_000) {
        self.restartTimeoutNanoseconds = restartTimeoutNanoseconds
        super.init()
    }

    public func start() {
        start(environment: ProcessInfo.processInfo.environment)
    }

    func start(environment: [String: String]) {
        guard !isShutDown, updater == nil, state == .hidden else { return }
        #if DEBUG
        if let version = environment["SNAPCAT_MOCK_UPDATE_VERSION"]?.trimmingCharacters(in: .whitespacesAndNewlines),
           !version.isEmpty {
            stageAutomaticUpdate(version: version) {}
            return
        }
        #endif

        let bundle = Bundle.main
        guard bundle.bundleURL.pathExtension == "app",
              bundle.executableURL != nil,
              let key = bundle.object(forInfoDictionaryKey: "SUPublicEDKey") as? String,
              Data(base64Encoded: key)?.count == 32 else { return }

        feedOverride = Self.validFeedURL(environment["SNAPCAT_UPDATE_FEED_URL"])
        let bundledFeed = bundle.object(forInfoDictionaryKey: "SUFeedURL") as? String
        guard feedOverride != nil || Self.validFeedURL(bundledFeed) != nil else { return }

        let driver = SPUUpdater(hostBundle: bundle, applicationBundle: bundle, userDriver: self, delegate: self)
        do {
            try driver.start()
            updater = driver
            if feedOverride != nil { driver.checkForUpdatesInBackground() }
        } catch {
            // Invalid bundle or Sparkle configuration must never interrupt capture.
            return
        }
    }

    static func validFeedURL(_ value: String?) -> String? {
        guard let value, let url = URL(string: value, encodingInvalidCharacters: false),
              let scheme = url.scheme?.lowercased(), ["http", "https"].contains(scheme),
              let host = url.host, !host.isEmpty else { return nil }
        return url.absoluteString
    }

    public func shutdown() {
        isShutDown = true
        updater = nil
        let reply = pendingInstallReply
        resetInstallation()
        reply?(.dismiss)
    }

    public func setCaptureGuard(active: Bool, reason: String?) {
        isCaptureGuardActive = active
        captureGuardReason = reason
    }

    public func triggerRestartToUpdate() {
        guard case .readyToRestart(let version) = state else { return }
        guard !isCaptureGuardActive else {
            onUserNotice?(captureGuardReason ?? "请先完成截图或停止录屏后再更新")
            return
        }
        if let restart = immediateInstallationBlock ?? retryTerminatingApplication {
            state = .restarting(version: version)
            restart()
        } else if let reply = pendingInstallReply {
            pendingInstallReply = nil
            state = .restarting(version: version)
            reply(.install)
        }
    }

    public func handleTerminationCancelled() {
        recoverRestart()
    }

    private func scheduleRestartTimeout() {
        // A modal window can prevent the app from receiving any quit event.
        restartTimeoutTask = Task { [weak self, restartTimeoutNanoseconds] in
            try? await Task.sleep(nanoseconds: restartTimeoutNanoseconds)
            guard !Task.isCancelled else { return }
            self?.recoverRestart(timeout: true)
        }
    }

    private func recoverRestart(timeout: Bool = false) {
        guard case .restarting(let version) = state else { return }
        let canRetry = immediateInstallationBlock != nil || retryTerminatingApplication != nil
        if canRetry {
            state = .readyToRestart(version: version)
        } else {
            resetInstallation()
        }
        if timeout {
            onUserNotice?("未能自动退出以完成更新，请重试")
        } else if !canRetry {
            onUserNotice?("更新未完成，请稍后重试")
        }
    }

    // MARK: - Automatic updates

    public func feedURLString(for updater: SPUUpdater) -> String? { feedOverride }

    public func updaterShouldPromptForPermissionToCheck(forUpdates updater: SPUUpdater) -> Bool { false }

    public func updater(
        _ updater: SPUUpdater,
        willInstallUpdateOnQuit item: SUAppcastItem,
        immediateInstallationBlock: @escaping () -> Void
    ) -> Bool {
        stageAutomaticUpdate(version: item.displayVersionString, install: immediateInstallationBlock)
        return true
    }

    func stageAutomaticUpdate(version: String, install: @escaping () -> Void) {
        guard !isShutDown else { return }
        if case .restarting = state { return }
        immediateInstallationBlock = install
        state = .readyToRestart(version: version)
    }

    public func updater(_ updater: SPUUpdater, didAbortWithError error: Error) {
        // A terminal abort releases the automatic driver behind its weak install action.
        immediateInstallationBlock = nil
        handleFailure()
    }

    public func updater(_ updater: SPUUpdater, didFinishUpdateCycleFor updateCheck: SPUUpdateCheck, error: Error?) {
        // The cycle may finish without a user-driver dismissal.
        if immediateInstallationBlock == nil { dismissUpdateInstallation() }
    }

    // MARK: - Silent user driver

    public func show(_ request: SPUUpdatePermissionRequest, reply: @escaping (SUUpdatePermissionResponse) -> Void) {
        reply(SUUpdatePermissionResponse(automaticUpdateChecks: true, sendSystemProfile: false))
    }

    public func showUpdateFound(
        with appcastItem: SUAppcastItem,
        state: SPUUserUpdateState,
        reply: @escaping (SPUUserUpdateChoice) -> Void
    ) {
        handleUpdateFound(version: appcastItem.displayVersionString, informationOnly: appcastItem.isInformationOnlyUpdate,
                          stage: state.stage, reply: reply)
    }

    func handleUpdateFound(
        version: String,
        informationOnly: Bool,
        stage: SPUUserUpdateStage,
        reply: @escaping (SPUUserUpdateChoice) -> Void
    ) {
        guard !isShutDown, state == .hidden, !informationOnly else {
            reply(.dismiss)
            return
        }
        downloadVersion = version
        switch stage {
        case .notDownloaded, .downloaded:
            reply(.install)
        case .installing:
            showReady(toInstallAndRelaunch: reply)
        @unknown default:
            reply(.dismiss)
        }
    }

    public func showReady(toInstallAndRelaunch reply: @escaping (SPUUserUpdateChoice) -> Void) {
        guard !isShutDown, state == .hidden else {
            reply(.dismiss)
            return
        }
        pendingInstallReply = reply
        state = .readyToRestart(version: downloadVersion ?? "")
    }

    public func dismissUpdateInstallation() {
        // Dismissing the UI session does not revoke the install-on-quit handoff.
        pendingInstallReply = nil
        retryTerminatingApplication = nil
        downloadVersion = nil
        if immediateInstallationBlock == nil { handleFailure() }
    }

    public func showUpdateNotFoundWithError(_ error: Error, acknowledgement: @escaping () -> Void) {
        handleFailure()
        acknowledgement()
    }

    public func showUpdaterError(_ error: Error, acknowledgement: @escaping () -> Void) {
        handleFailure()
        acknowledgement()
    }

    private func handleFailure() {
        let previousState = state
        if immediateInstallationBlock == nil { resetInstallation() }
        guard case .restarting(let version) = previousState else { return }
        if immediateInstallationBlock != nil { state = .readyToRestart(version: version) }
        onUserNotice?("更新未完成，请稍后重试")
    }

    public func showUpdateInstalledAndRelaunched(_ relaunched: Bool, acknowledgement: @escaping () -> Void) {
        resetInstallation()
        acknowledgement()
    }

    private func resetInstallation() {
        immediateInstallationBlock = nil
        pendingInstallReply = nil
        retryTerminatingApplication = nil
        downloadVersion = nil
        state = .hidden
    }

    public func showUserInitiatedUpdateCheck(cancellation: @escaping () -> Void) {}
    public func showUpdateReleaseNotes(with downloadData: SPUDownloadData) {}
    public func showUpdateReleaseNotesFailedToDownloadWithError(_ error: Error) {}
    public func showDownloadInitiated(cancellation: @escaping () -> Void) {}
    public func showDownloadDidReceiveExpectedContentLength(_ expectedContentLength: UInt64) {}
    public func showDownloadDidReceiveData(ofLength length: UInt64) {}
    public func showDownloadDidStartExtractingUpdate() {}
    public func showExtractionReceivedProgress(_ progress: Double) {}
    public func showInstallingUpdate(
        withApplicationTerminated applicationTerminated: Bool,
        retryTerminatingApplication: @escaping () -> Void
    ) {
        guard case .restarting = state else { return }
        self.retryTerminatingApplication = applicationTerminated ? nil : retryTerminatingApplication
    }
}
