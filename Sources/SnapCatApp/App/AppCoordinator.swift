import AppKit
import AVFoundation
import CoreGraphics
import ImageIO
import SnapCatCore

/// End-to-end application coordinator assembling menu bar UI, global hotkeys,
/// TCC permission tracking/onboarding, screenshot overlay, and screen recording engine.
@MainActor
public final class AppCoordinator: SnapCatAppActions {
    // MARK: - Core Services
    private let settingsStore: SettingsStore
    private let permissionService: PermissionService
    private let hotkeyManager: GlobalHotkeyManager
    private let snapshotService: ScreenSnapshotService
    private let recordingEngine: RecordingEngine
    private let updateService: any UpdateServiceControlling

    // MARK: - UI Controllers
    private var statusBarController: StatusBarController?
    private let permissionTracker: PermissionTrackingPanelController
    private let onboardingController: ShortcutOnboardingWindowController
    private let toastController: FeedbackToastController
    private let screenshotController: any ScreenshotFlowControlling
    private let recordingFlowController: RecordingFlowController

    // MARK: - Lifecycle & Mutual Exclusion State
    private var isStarted = false
    private var isPreparingScreenshot = false
    private var isStartingRecording = false
    private var isStoppingRecording = false
    private var isFinalizingRecordingPostProcess = false
    private var isShortcutOnboardingVisible = false
    private var isApprovedToTerminate = false
    private var isHandlingQuit = false

    private var recordingSessionID: UInt64 = 0
    private var activeRecordingSessionID: UInt64?
    private var handledTerminalSessionID: UInt64?
    private var activeRecordingConfig: RecordingSessionConfig?
    private var previousRecordingState: RecordingSessionState = .idle
    private var activeRecordingPostProcessTask: Task<Void, Never>?
    private var activeQuitTask: Task<Void, Never>?
    private var directoryPanel: NSOpenPanel?

    // Permission tracking & polling
    public private(set) var permissions: PermissionSnapshot
    public private(set) var availableMicrophones: [AudioInputDevice]
    private var pendingCaptureIntent: CaptureKind?
    private var screenAwaitStartedAt: Date?
    private var permissionPollTask: Task<Void, Never>?
    private var lastObservedScreenGranted: Bool

    private var startWaiters: [CheckedContinuation<Void, Never>] = []
    private var quitWaiters: [CheckedContinuation<Void, Never>] = []
    private var startingRecordingSessionID: UInt64?
    private var activeRecordingPostProcessSessionID: UInt64?

    // Observers
    private var didBecomeActiveObserver: NSObjectProtocol?
    private var deviceConnectedObserver: NSObjectProtocol?
    private var deviceDisconnectedObserver: NSObjectProtocol?

    // MARK: - SnapCatAppActions State

    public var settings: AppSettings {
        settingsStore.settings
    }

    public var recentCaptures: [RecentCaptureItem] {
        settingsStore.recentCaptures
    }

    public var recordingSnapshot: RecordingSessionSnapshot {
        recordingEngine.snapshot
    }

    public var updateState: UpdateButtonState {
        updateService.state
    }

    private var isRestartingForUpdate: Bool {
        if case .restarting = updateState { return true }
        return false
    }

    private var isScreenshotBusy: Bool {
        isPreparingScreenshot || screenshotController.isActive
    }

    private var isRecordingSessionActive: Bool {
        if isStartingRecording || isStoppingRecording || isFinalizingRecordingPostProcess {
            return true
        }
        return Self.isActiveRecordingState(recordingEngine.snapshot.state)
    }

    static func isActiveRecordingState(_ state: RecordingSessionState) -> Bool {
        switch state {
        case .preparing, .countdown, .recording, .paused, .finalizing:
            return true
        case .idle, .error:
            return false
        }
    }

    private var isRecordingBusy: Bool {
        isRecordingSessionActive || recordingFlowController.isPrepActive
    }

    private func syncUpdateCaptureGuard() {
        updateService.setCaptureGuard(active: isScreenshotBusy || isRecordingBusy, reason: nil)
    }

    // MARK: - Initialization

    public init(
        settingsStore: SettingsStore? = nil,
        permissionService: PermissionService? = nil,
        hotkeyManager: GlobalHotkeyManager? = nil,
        snapshotService: ScreenSnapshotService = ScreenSnapshotService(),
        recordingEngine: RecordingEngine? = nil,
        permissionTracker: PermissionTrackingPanelController? = nil,
        onboardingController: ShortcutOnboardingWindowController? = nil,
        toastController: FeedbackToastController? = nil,
        screenshotController: (any ScreenshotFlowControlling)? = nil,
        recordingFlowController: RecordingFlowController? = nil,
        updateService: (any UpdateServiceControlling)? = nil
    ) {
        let resolvedSettings = settingsStore ?? SettingsStore()
        let resolvedPermissions = permissionService ?? PermissionService()
        self.settingsStore = resolvedSettings
        self.permissionService = resolvedPermissions
        self.hotkeyManager = hotkeyManager ?? GlobalHotkeyManager()
        self.snapshotService = snapshotService
        self.recordingEngine = recordingEngine ?? RecordingEngine()
        self.updateService = updateService ?? SparkleSilentUpdater()
        self.permissionTracker = permissionTracker ?? PermissionTrackingPanelController()
        self.onboardingController = onboardingController ?? ShortcutOnboardingWindowController()
        self.toastController = toastController ?? FeedbackToastController()
        self.screenshotController = screenshotController ?? CaptureOverlayWindowController()
        self.recordingFlowController = recordingFlowController ?? RecordingFlowController()

        let initialSnapshot = resolvedPermissions.currentSnapshot()
        self.permissions = initialSnapshot
        self.lastObservedScreenGranted = initialSnapshot.isScreenCaptureReady
        self.availableMicrophones = resolvedPermissions.availableAudioInputDevices()

        self.recordingFlowController.actions = self
    }

    // MARK: - Startup & Shutdown

    public func start() {
        guard !isStarted else { return }
        isStarted = true

        // 1. Ensure default output directory exists without blocking launch.
        let defaultDir = settingsStore.settings.defaultOutputDirectoryURL
        Task.detached(priority: .utility) {
            try? OutputPathManager.ensureDirectoryExists(at: defaultDir)
        }

        // 2. Wire reactive callbacks.
        settingsStore.onRecentCapturesPruned = { [weak self] removed in
            Task { await ThumbnailLoader.shared.evict(removed) }
            self?.statusBarController?.refreshContent()
        }

        recordingEngine.onSnapshotChange = { [weak self] snapshot in
            self?.handleRecordingSnapshotChange(snapshot)
        }

        wirePermissionTrackerCallbacks()

        // 3. Register Carbon global hotkeys.
        hotkeyManager.onHotkeyTriggered = { [weak self] kind in
            guard let self else { return }
            if self.isShortcutOnboardingVisible {
                self.completeShortcutOnboarding(.capture(kind))
                return
            }
            switch kind {
            case .screenshot:
                self.startScreenshotFlow()
            case .recording:
                self.startRecordingPrepFlow()
            }
        }
        registerConfiguredHotkeys()

        // 4. Create Status Bar Controller.
        statusBarController = StatusBarController(actions: self)
        statusBarController?.permissionTracker = permissionTracker
        updateService.onStateChange = { [weak self] _ in
            self?.statusBarController?.refreshContent()
        }
        updateService.onUserNotice = { [weak self] message in
            self?.toastController.show(message: message, iconName: "info.circle", isError: false)
        }
        syncUpdateCaptureGuard()
        updateService.start()

        // 5. Subscribe to app activation and audio device changes.
        registerNotificationObservers()

        // 6. Initial read-only permission check & one-shot cross-relaunch handoff consumption.
        refreshMicrophones()
        let consumedHandoff = settingsStore.consumePermissionHandoff()
        permissions = permissionService.currentSnapshot()
        lastObservedScreenGranted = permissions.isScreenCaptureReady
        statusBarController?.refreshContent()

        if let handoff = consumedHandoff {
            handleConsumedPermissionHandoff(handoff)
        }
    }

    public func shutdown() {
        updateService.onStateChange = nil
        updateService.onUserNotice = nil
        updateService.shutdown()
        stopPermissionPolling()
        removeNotificationObservers()

        activeQuitTask?.cancel()
        activeQuitTask = nil

        hotkeyManager.onHotkeyTriggered = nil
        hotkeyManager.unregisterAll()

        settingsStore.onRecentCapturesPruned = nil
        recordingEngine.onSnapshotChange = nil

        permissionTracker.onReturnTapped = nil
        permissionTracker.onReopenSettingsTapped = nil
        permissionTracker.onDismissTapped = nil
        permissionTracker.onDragDropped = nil
        permissionTracker.dismiss(animated: false)

        isShortcutOnboardingVisible = false
        onboardingController.dismiss()
        screenshotController.dismiss()
        recordingFlowController.dismissPrep()
        recordingFlowController.dismissLiveHUD()
        recordingFlowController.actions = nil

        directoryPanel?.cancel(nil)
        directoryPanel = nil

        // Break retain cycle between AppCoordinator and StatusBarController.
        statusBarController?.closePopover()
        statusBarController = nil

        resumeStartWaiters()
        resumeQuitWaiters()
    }

    /// Guards NSApplication termination so an active recording is never killed mid-file.
    public func handleApplicationShouldTerminate() -> NSApplication.TerminateReply {
        if isApprovedToTerminate {
            return .terminateNow
        }

        if isHandlingQuit {
            updateService.handleTerminationCancelled()
            return .terminateCancel
        }

        let state = recordingEngine.snapshot.state
        if (state == .recording || state == .paused), !isStoppingRecording {
            isHandlingQuit = true
            guard presentActiveRecordingQuitAlert() else {
                isHandlingQuit = false
                updateService.handleTerminationCancelled()
                return .terminateCancel
            }
            activeQuitTask = Task { @MainActor [weak self] in
                guard let self else { return }
                await self.finishRecordingForTermination()
                self.isApprovedToTerminate = true
                self.isHandlingQuit = false
                self.activeQuitTask = nil
                NSApp.reply(toApplicationShouldTerminate: true)
            }
            return .terminateLater
        }

        if isRecordingSessionActive || activeRecordingPostProcessTask != nil {
            isHandlingQuit = true
            activeQuitTask = Task { @MainActor [weak self] in
                guard let self else { return }
                await self.finishRecordingForTermination()
                self.isApprovedToTerminate = true
                self.isHandlingQuit = false
                self.activeQuitTask = nil
                NSApp.reply(toApplicationShouldTerminate: true)
            }
            return .terminateLater
        }

        isApprovedToTerminate = true
        return .terminateNow
    }

    // MARK: - Capture Entrypoints

    public func startScreenshotFlow() {
        guard !isRestartingForUpdate, !isHandlingQuit, !isApprovedToTerminate, !isScreenshotBusy, !isRecordingBusy else {
            return
        }

        guard ensureScreenPermissionOrPrompt(for: .screenshot) else {
            return
        }

        statusBarController?.closePopover(animated: false)
        isPreparingScreenshot = true
        syncUpdateCaptureGuard()

        let defaultSaveDir = settings.defaultOutputDirectoryURL
        let service = snapshotService

        Task { @MainActor [weak self] in
            guard let self else { return }
            defer { self.syncUpdateCaptureGuard() }
            do {
                let snapshots = try await service.captureAllDisplays()
                let windows = service.discoverVisibleWindows(includeMenuBar: true)
                self.isPreparingScreenshot = false
                guard !self.isRecordingBusy else { return }
                self.screenshotController.present(
                    snapshots: snapshots,
                    windows: windows,
                    defaultSaveDirectory: defaultSaveDir
                ) { [weak self] outcome in
                    self?.handleScreenshotOutcome(outcome)
                }
            } catch ScreenshotError.permissionDenied {
                self.isPreparingScreenshot = false
                self.pendingCaptureIntent = .screenshot
                self.refreshPermissionsNow()
                self.openPreferences(tab: .permissions)
            } catch {
                self.isPreparingScreenshot = false
                self.toastController.show(
                    message: error.localizedDescription,
                    iconName: "exclamationmark.triangle.fill",
                    isError: true
                )
            }
        }
    }

    public func startRecordingPrepFlow() {
        guard !isRestartingForUpdate, !isHandlingQuit, !isApprovedToTerminate else {
            return
        }
        if isRecordingSessionActive {
            let state = recordingEngine.snapshot.state
            if state == .recording || state == .paused || state == .finalizing {
                let showBar = activeRecordingConfig?.showFloatingControlBar ?? settings.showFloatingControlBar
                recordingFlowController.updateLiveHUD(snapshot: recordingEngine.snapshot, showFloatingBar: showBar)
                if !showBar {
                    statusBarController?.showPopover(expandedTo: nil)
                }
            }
            return
        }

        guard !recordingFlowController.isPrepActive, !isScreenshotBusy else {
            return
        }

        guard ensureScreenPermissionOrPrompt(for: .recording) else {
            return
        }

        statusBarController?.closePopover()
        refreshMicrophones()
        let windows = snapshotService.discoverVisibleWindows()

        recordingFlowController.presentPrep(
            settings: settings,
            windows: windows,
            microphones: availableMicrophones,
            onStartRecording: { [weak self] config in
                self?.beginRecording(with: config)
            },
            onCancel: { [weak self] in
                self?.syncUpdateCaptureGuard()
            }
        )
        syncUpdateCaptureGuard()
    }

    public func openPreferences(tab: WorkbenchTab) {
        refreshMicrophones()
        statusBarController?.showPopover(expandedTo: tab)
        if tab == .permissions {
            refreshPermissionsNow()
        }
    }

    // MARK: - Recording Live Controls

    public func toggleRecordingPause() {
        switch recordingEngine.snapshot.state {
        case .recording:
            recordingEngine.pauseRecording()
        case .paused:
            recordingEngine.resumeRecording()
        default:
            break
        }
    }

    public func toggleSystemAudioMute() {
        recordingEngine.toggleSystemAudioMute()
    }

    public func toggleMicrophoneMute() {
        recordingEngine.toggleMicrophoneMute()
    }

    public func stopRecording() {
        Task { @MainActor [weak self] in
            await self?.stopRecordingAndWait()
        }
    }

    // MARK: - Recent Capture Actions

    public func copyRecentCapture(_ item: RecentCaptureItem) {
        let url = item.fileURL.standardizedFileURL
        guard isRegularFile(at: url) else {
            handleMissingRecentFile()
            return
        }

        do {
            switch item.kind {
            case .screenshot:
                guard let imageSource = CGImageSourceCreateWithURL(url as CFURL, nil),
                      let cgImage = CGImageSourceCreateImageAtIndex(imageSource, 0, nil) else {
                    throw ScreenshotError.clipboardWriteFailed
                }
                try ClipboardService.copyImage(cgImage)
                toastController.show(message: "截图已复制")

            case .recording:
                try ClipboardService.copyFileURL(url)
                toastController.show(message: "录屏文件已复制")
            }
        } catch {
            toastController.show(
                message: error.localizedDescription,
                iconName: "exclamationmark.triangle.fill",
                isError: true
            )
        }
    }

    // Keep Finder and window effects replaceable without launching either in tests.
    struct FinderActions {
        var open: (URL) -> Bool
        var reveal: (URL) -> Void
        var closePopover: () -> Void
        var showError: (String) -> Void
    }

    lazy var finderActions = FinderActions(
        open: { NSWorkspace.shared.open($0) },
        reveal: { NSWorkspace.shared.activateFileViewerSelecting([$0]) },
        closePopover: { [weak self] in self?.statusBarController?.closePopover() },
        showError: { [weak self] message in
            self?.toastController.show(
                message: message,
                iconName: "exclamationmark.triangle.fill",
                isError: true
            )
        }
    )

    public func revealInFinder(_ url: URL) {
        let standardized = url.standardizedFileURL
        guard isRegularFile(at: standardized) else {
            handleMissingRecentFile()
            return
        }
        finderActions.reveal(standardized)
        finderActions.closePopover()
    }

    public func openOutputDirectory() {
        let dirURL = settings.defaultOutputDirectoryURL.standardizedFileURL
        var isDir: ObjCBool = false
        if !FileManager.default.fileExists(atPath: dirURL.path, isDirectory: &isDir) || !isDir.boolValue {
            do {
                try OutputPathManager.ensureDirectoryExists(at: dirURL)
            } catch {
                finderActions.showError(error.localizedDescription)
                return
            }
        }
        guard finderActions.open(dirURL) else {
            finderActions.showError("无法打开输出目录，请检查路径和访问权限。")
            return
        }
        finderActions.closePopover()
    }

    // MARK: - Settings Mutations

    public func chooseDefaultOutputDirectory() {
        if let existing = directoryPanel {
            existing.makeKeyAndOrderFront(nil)
            NSApp.activate(ignoringOtherApps: true)
            return
        }

        let panel = NSOpenPanel()
        directoryPanel = panel
        panel.title = "选择默认输出目录"
        panel.prompt = "选择"
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.allowsMultipleSelection = false
        panel.directoryURL = settings.defaultOutputDirectoryURL
        panel.level = NSWindow.Level(rawValue: NSWindow.Level.popUpMenu.rawValue + 1)

        NSApp.activate(ignoringOtherApps: true)
        panel.begin { [weak self, weak panel] response in
            guard let self, let panel, self.directoryPanel === panel else { return }
            self.directoryPanel = nil
            if response == .OK, let selectedURL = panel.url {
                self.settingsStore.updateSettings {
                    $0.defaultOutputDirectoryPath = selectedURL.standardizedFileURL.path
                }
                self.statusBarController?.refreshContent()
            }
        }
    }

    public func updateScreenshotHotkey(_ binding: HotkeyBinding) -> Bool {
        guard hotkeyManager.register(binding, for: .screenshot) else {
            return false
        }
        settingsStore.updateSettings {
            $0.screenshotHotkey = binding
        }
        statusBarController?.refreshContent()
        return true
    }

    public func updateRecordingHotkey(_ binding: HotkeyBinding) -> Bool {
        guard hotkeyManager.register(binding, for: .recording) else {
            return false
        }
        settingsStore.updateSettings {
            $0.recordingHotkey = binding
        }
        statusBarController?.refreshContent()
        return true
    }

    public func resetHotkeysToDefault() {
        let previousScreenshot = settings.screenshotHotkey
        let previousRecording = settings.recordingHotkey

        // Unregister both first so swapping ⌘⇧A / ⌘⇧R does not falsely conflict.
        hotkeyManager.unregisterAll()
        let screenshotOK = hotkeyManager.register(.defaultScreenshot, for: .screenshot)
        let recordingOK = hotkeyManager.register(.defaultRecording, for: .recording)

        if screenshotOK && recordingOK {
            settingsStore.resetHotkeysToDefault()
        } else {
            hotkeyManager.unregisterAll()
            _ = hotkeyManager.register(previousScreenshot, for: .screenshot)
            _ = hotkeyManager.register(previousRecording, for: .recording)
            toastController.show(
                message: "快捷键已占用，请换一个组合。",
                iconName: "exclamationmark.triangle.fill",
                isError: true
            )
        }
        statusBarController?.refreshContent()
    }

    public func updateSettings(_ mutate: (inout AppSettings) -> Void) {
        settingsStore.updateSettings(mutate)
        statusBarController?.refreshContent()
    }

    // MARK: - Permission & Onboarding Actions

    public func requestPermission(_ kind: PermissionKind, sourceRowScreenRect: CGRect?) {
        switch kind {
        case .screenRecording:
            let snapshot = permissionService.currentSnapshot()
            if handleObservedScreenPermission(snapshot, triggerOnboardingOrResumeOnGrant: true) {
                return
            }
            if snapshot.isScreenCaptureReady {
                handleScreenRecordingBecameGranted()
                return
            }

            // Persist one-shot handoff BEFORE opening System Settings so neither OS
            // "Quit & Reopen" nor in-app "重启并继续" loses pending intent or onboarding.
            settingsStore.savePermissionHandoff(
                PendingPermissionHandoff(
                    requestedCaptureIntent: pendingCaptureIntent,
                    wasScreenGrantedBefore: false
                )
            )

            permissionService.markAwaitingApproval(.screenRecording)
            screenAwaitStartedAt = Date()
            permissions = permissionService.currentSnapshot()
            statusBarController?.refreshContent()

            let anchorFallback = statusBarController?.popoverScreenFrame
            permissionTracker.present(
                sourceRowScreenRect: sourceRowScreenRect,
                anchorFallbackRect: anchorFallback
            )
            // Release the high-level menu immediately. The tracker now owns the wait.
            statusBarController?.closePopover()
            statusBarController?.setScreenRowDetached(false)
            ensurePermissionPollingRunning()
            openScreenRecordingSettingsInFront()

        case .microphone:
            let authStatus = permissionService.microphoneAuthorizationStatus()
            if authStatus == .authorized {
                refreshPermissionsNow()
                return
            }

            permissionService.markAwaitingApproval(.microphone)
            permissions = permissionService.currentSnapshot()
            statusBarController?.refreshContent()
            updatePermissionPollingLifecycle()

            if authStatus == .notDetermined {
                Task { @MainActor [weak self] in
                    guard let self else { return }
                    let granted = await self.permissionService.requestMicrophoneAccess()
                    if !granted {
                        self.permissionService.clearTrackingState(for: .microphone)
                    }
                    self.refreshMicrophones()
                    self.refreshPermissionsNow()
                }
            } else {
                _ = permissionService.openMicrophoneSystemSettings()
            }
        }
    }

    public func relaunchAndContinuePermissionFlow() {
        // Guarantee handoff is persisted right before triggering relaunch.
        settingsStore.savePermissionHandoff(
            PendingPermissionHandoff(
                requestedCaptureIntent: pendingCaptureIntent,
                wasScreenGrantedBefore: false
            )
        )
        do {
            try permissionService.relaunchApplication()
        } catch {
            toastController.show(
                message: error.localizedDescription,
                iconName: "exclamationmark.triangle.fill",
                isError: true
            )
        }
    }

    public func dismissPermissionTracker() {
        permissionTracker.dismiss(animated: true)
        statusBarController?.setScreenRowDetached(false)
        let snapshot = permissionService.currentSnapshot()
        if handleObservedScreenPermission(snapshot, triggerOnboardingOrResumeOnGrant: true) {
            return
        }
        if snapshot.screenRecording == .awaitingApproval {
            permissionService.markNeedsRelaunch(.screenRecording)
            screenAwaitStartedAt = nil
        }
        if !isPermissionsSurfaceVisible {
            permissionService.clearTrackingState(for: .microphone)
        }
        permissions = permissionService.currentSnapshot()
        statusBarController?.refreshContent()
        updatePermissionPollingLifecycle()
    }

    public func cancelPendingPermissionFlow() {
        stopPermissionPolling()
        permissionTracker.dismiss(animated: true)
        statusBarController?.setScreenRowDetached(false)
        pendingCaptureIntent = nil
        screenAwaitStartedAt = nil
        permissionService.clearTrackingState()
        settingsStore.clearPermissionHandoff()
        permissions = permissionService.currentSnapshot()
        statusBarController?.refreshContent()
    }

    public func refreshPermissionsNow() {
        refreshMicrophones()
        let updated = permissionService.currentSnapshot()

        if handleObservedScreenPermission(updated, triggerOnboardingOrResumeOnGrant: true) {
            return
        }

        if updated.screenRecording == .awaitingApproval,
           let startedAt = screenAwaitStartedAt,
           Date().timeIntervalSince(startedAt) >= 6.0 {
            permissionService.markNeedsRelaunch(.screenRecording)
            screenAwaitStartedAt = nil
        }

        if !isPermissionsSurfaceVisible {
            permissionService.clearTrackingState(for: .microphone)
        }

        permissions = permissionService.currentSnapshot()
        statusBarController?.refreshContent()
        updatePermissionPollingLifecycle()
    }

    public func completeShortcutOnboarding(_ outcome: ShortcutOnboardingOutcome) {
        let intent = pendingCaptureIntent
        pendingCaptureIntent = nil
        isShortcutOnboardingVisible = false

        if onboardingController.isPresented {
            onboardingController.dismiss()
        }

        switch outcome {
        case .cancelled:
            break
        case .resumePending:
            if let intent {
                resumeCaptureIntent(intent)
            } else {
                statusBarController?.showPopover(expandedTo: nil)
            }
        case .capture(let kind):
            resumeCaptureIntent(kind)
        }
    }

    // MARK: - App Lifecycle

    public func triggerRestartToUpdate() {
        syncUpdateCaptureGuard()
        updateService.triggerRestartToUpdate()
    }

    public func requestQuit() {
        if isApprovedToTerminate {
            NSApp.terminate(nil)
            return
        }

        if isHandlingQuit {
            return
        }

        let state = recordingEngine.snapshot.state
        if (state == .recording || state == .paused), !isStoppingRecording {
            isHandlingQuit = true
            guard presentActiveRecordingQuitAlert() else {
                isHandlingQuit = false
                return
            }
            activeQuitTask = Task { @MainActor [weak self] in
                guard let self else { return }
                await self.finishRecordingForTermination()
                self.isApprovedToTerminate = true
                self.isHandlingQuit = false
                self.activeQuitTask = nil
                NSApp.terminate(nil)
            }
            return
        }

        if isRecordingSessionActive || activeRecordingPostProcessTask != nil {
            isHandlingQuit = true
            activeQuitTask = Task { @MainActor [weak self] in
                guard let self else { return }
                await self.finishRecordingForTermination()
                self.isApprovedToTerminate = true
                self.isHandlingQuit = false
                self.activeQuitTask = nil
                NSApp.terminate(nil)
            }
            return
        }

        isApprovedToTerminate = true
        NSApp.terminate(nil)
    }

    // MARK: - Private: Recording Flow Helpers

    private func beginRecording(with rawConfig: RecordingSessionConfig) {
        guard !isRestartingForUpdate, !isRecordingSessionActive, !isScreenshotBusy else {
            syncUpdateCaptureGuard()
            return
        }

        var config = rawConfig
        let currentExcluded = Set(config.excludedWindowIDs).union(recordingFlowController.excludedWindowIDs)
        config.excludedWindowIDs = currentExcluded.sorted()

        // Synchronously claim the session before the first await.
        recordingSessionID &+= 1
        let sessionID = recordingSessionID
        activeRecordingSessionID = sessionID
        startingRecordingSessionID = sessionID
        activeRecordingConfig = config
        isStartingRecording = true
        syncUpdateCaptureGuard()

        let outputDirectory = config.outputDirectory
        Task { @MainActor [weak self] in
            guard let self else { return }
            var didInvokeEngineStart = false
            defer {
                if self.startingRecordingSessionID == sessionID {
                    self.startingRecordingSessionID = nil
                    self.isStartingRecording = false
                    self.syncUpdateCaptureGuard()
                    self.resumeStartWaiters()
                }
            }
            do {
                try await Task.detached(priority: .userInitiated) {
                    try OutputPathManager.ensureDirectoryExists(at: outputDirectory)
                }.value
                let outputURL = OutputPathManager.makeRecordingFileURL(in: outputDirectory)
                didInvokeEngineStart = true
                try await self.recordingEngine.startRecording(config: config, outputFileURL: outputURL)
            } catch {
                let recError = error as? RecordingError
                let salvagedURL = didInvokeEngineStart ? self.recordingEngine.snapshot.lastSavedFileURL : nil
                let elapsed = didInvokeEngineStart ? self.recordingEngine.snapshot.elapsedSeconds : 0
                await self.finalizeRecordingOutcome(
                    sessionID: sessionID,
                    config: config,
                    elapsed: elapsed,
                    error: recError,
                    errorMessage: error.localizedDescription,
                    salvagedURL: salvagedURL,
                    normalSuccessURL: nil
                )
            }
        }
    }

    private func stopRecordingAndWait() async {
        guard !isStoppingRecording else {
            await waitForRecordingStop()
            return
        }

        let state = recordingEngine.snapshot.state
        if state == .finalizing || isFinalizingRecordingPostProcess || activeRecordingPostProcessTask != nil {
            await waitForRecordingStop()
            return
        }

        guard state == .recording || state == .paused else {
            return
        }

        let sessionID = activeRecordingSessionID ?? {
            recordingSessionID &+= 1
            activeRecordingSessionID = recordingSessionID
            return recordingSessionID
        }()
        let targetConfig = activeRecordingConfig
        let elapsedBeforeFinish = recordingEngine.snapshot.elapsedSeconds
        isStoppingRecording = true
        syncUpdateCaptureGuard()

        do {
            let savedURL = try await recordingEngine.stopRecording()
            let duration = max(elapsedBeforeFinish, recordingEngine.snapshot.elapsedSeconds)
            await finalizeRecordingOutcome(
                sessionID: sessionID,
                config: targetConfig,
                elapsed: duration,
                error: nil,
                errorMessage: nil,
                salvagedURL: nil,
                normalSuccessURL: savedURL
            )
        } catch {
            let recError = error as? RecordingError
            let salvagedURL = recordingEngine.snapshot.lastSavedFileURL
            let duration = max(elapsedBeforeFinish, recordingEngine.snapshot.elapsedSeconds)
            await finalizeRecordingOutcome(
                sessionID: sessionID,
                config: targetConfig,
                elapsed: duration,
                error: recError,
                errorMessage: error.localizedDescription,
                salvagedURL: salvagedURL,
                normalSuccessURL: nil
            )
        }
    }

    private func finishRecordingForTermination() async {
        while isStartingRecording {
            await withCheckedContinuation { continuation in
                startWaiters.append(continuation)
            }
        }

        let state = recordingEngine.snapshot.state
        if state == .recording || state == .paused || state == .finalizing || isStoppingRecording {
            await stopRecordingAndWait()
        }

        await waitForRecordingStop()
    }

    private func handleRecordingSnapshotChange(_ snapshot: RecordingSessionSnapshot) {
        // Include any post-processing claimed synchronously by a terminal snapshot.
        defer { syncUpdateCaptureGuard() }
        let prev = previousRecordingState
        previousRecordingState = snapshot.state

        let showFloatingBar = activeRecordingConfig?.showFloatingControlBar ?? settings.showFloatingControlBar
        statusBarController?.updateRecordingSnapshot(snapshot)
        recordingFlowController.updateLiveHUD(snapshot: snapshot, showFloatingBar: showFloatingBar)

        // Handle unexpected termination inside RecordingEngine (e.g. .recording/.paused/.finalizing -> .error/.idle).
        // Failures during startRecording() are handled directly in beginRecording()'s catch block to preserve typed errors.
        let wasActive = (prev == .preparing || prev == .recording || prev == .paused || prev == .finalizing)
        guard !isStartingRecording, !isStoppingRecording, wasActive, let sessionID = activeRecordingSessionID else {
            return
        }

        switch snapshot.state {
        case .error(let message):
            guard handledTerminalSessionID != sessionID else { break }
            let targetConfig = activeRecordingConfig
            let elapsed = snapshot.elapsedSeconds
            let salvagedURL = snapshot.lastSavedFileURL
            // Synchronously claim post-processing state before yielding to async Task
            // so quit or new captures cannot race into the gap.
            isFinalizingRecordingPostProcess = true
            activeRecordingPostProcessSessionID = sessionID
            activeRecordingPostProcessTask = Task { @MainActor [weak self] in
                await self?.finalizeRecordingOutcome(
                    sessionID: sessionID,
                    config: targetConfig,
                    elapsed: elapsed,
                    error: nil,
                    errorMessage: message,
                    salvagedURL: salvagedURL,
                    normalSuccessURL: nil
                )
            }
        case .idle:
            // Only clear if not already handled by explicit stop/finalization.
            if handledTerminalSessionID != sessionID {
                clearSessionState(for: sessionID)
                resumeQuitWaiters()
            }
        default:
            break
        }
    }

    private func finalizeRecordingOutcome(
        sessionID: UInt64,
        config: RecordingSessionConfig?,
        elapsed: TimeInterval,
        error: RecordingError?,
        errorMessage: String?,
        salvagedURL: URL?,
        normalSuccessURL: URL?
    ) async {
        // Deduplicate concurrent completion reports for the same recording session.
        if handledTerminalSessionID == sessionID {
            await activeRecordingPostProcessTask?.value
            return
        }
        handledTerminalSessionID = sessionID
        isFinalizingRecordingPostProcess = true
        syncUpdateCaptureGuard()
        activeRecordingPostProcessSessionID = sessionID

        let finishPostProcess: @MainActor () -> Void = { [weak self] in
            guard let self else { return }
            self.clearSessionState(for: sessionID)
            if self.activeRecordingPostProcessSessionID == sessionID {
                self.activeRecordingPostProcessSessionID = nil
                self.isFinalizingRecordingPostProcess = false
                self.activeRecordingPostProcessTask = nil
            }
            self.syncUpdateCaptureGuard()
            self.resumeQuitWaiters()
        }

        if let savedURL = normalSuccessURL {
            let task = Task { @MainActor [weak self] in
                guard let self else { return }
                defer { finishPostProcess() }
                let size = await self.resolveVideoPixelSize(url: savedURL, fallbackTarget: config?.target)
                self.settingsStore.recordSavedCapture(
                    kind: .recording,
                    fileURL: savedURL,
                    pixelSize: size,
                    durationSeconds: elapsed
                )
                self.statusBarController?.refreshContent()
                self.toastController.showSaved(message: "录屏已保存", fileURL: savedURL) { [weak self] url in
                    self?.revealInFinder(url)
                }
            }
            activeRecordingPostProcessTask = task
            await task.value
            return
        }

        if let salvagedURL, isRegularFile(at: salvagedURL) {
            let message = errorMessage ?? "录屏采集意外中断"
            let task = Task { @MainActor [weak self] in
                guard let self else { return }
                defer { finishPostProcess() }
                let size = await self.resolveVideoPixelSize(url: salvagedURL, fallbackTarget: config?.target)
                self.settingsStore.recordSavedCapture(
                    kind: .recording,
                    fileURL: salvagedURL,
                    pixelSize: size,
                    durationSeconds: elapsed
                )
                self.statusBarController?.refreshContent()
                self.toastController.show(
                    message: "\(message) 已保留可用片段。",
                    iconName: "exclamationmark.triangle.fill",
                    isError: true,
                    actionTitle: "在 Finder 中显示",
                    duration: 5.0
                ) { [weak self] in
                    self?.revealInFinder(salvagedURL)
                }
            }
            activeRecordingPostProcessTask = task
            await task.value
            return
        }

        // Error without salvaged file.
        recordingFlowController.dismissLiveHUD()

        if case .permissionDenied = error {
            pendingCaptureIntent = .recording
            refreshPermissionsNow()
            openPreferences(tab: .permissions)
        } else if let message = errorMessage, !message.isEmpty {
            toastController.show(
                message: message,
                iconName: "exclamationmark.triangle.fill",
                isError: true
            )
        }
        finishPostProcess()
    }

    private func clearSessionState(for sessionID: UInt64) {
        if activeRecordingSessionID == sessionID {
            activeRecordingSessionID = nil
            activeRecordingConfig = nil
            isStoppingRecording = false
        }
    }

    private func waitForRecordingStop() async {
        while isStoppingRecording || isFinalizingRecordingPostProcess || activeRecordingPostProcessTask != nil || recordingEngine.snapshot.state == .finalizing {
            if let task = activeRecordingPostProcessTask {
                await task.value
                continue
            }
            await withCheckedContinuation { continuation in
                quitWaiters.append(continuation)
            }
        }
    }

    private func resumeStartWaiters() {
        guard !startWaiters.isEmpty else { return }
        let waiters = startWaiters
        startWaiters.removeAll()
        for waiter in waiters {
            waiter.resume()
        }
    }

    private func resumeQuitWaiters() {
        guard !quitWaiters.isEmpty else { return }
        let waiters = quitWaiters
        quitWaiters.removeAll()
        for waiter in waiters {
            waiter.resume()
        }
    }

    private func resolveVideoPixelSize(url: URL, fallbackTarget: CaptureTarget?) async -> PixelSize {
        let asset = AVURLAsset(url: url)
        if let tracks = try? await asset.loadTracks(withMediaType: .video),
           let track = tracks.first,
           let naturalSize = try? await track.load(.naturalSize),
           let transform = try? await track.load(.preferredTransform) {
            let transformed = naturalSize.applying(transform)
            let w = Int(abs(transformed.width).rounded())
            let h = Int(abs(transformed.height).rounded())
            if w > 0 && h > 0 {
                return PixelSize(width: w, height: h)
            }
        }

        if let fallbackTarget {
            switch fallbackTarget {
            case .fullDisplay(_, let frame), .window(_, _, let frame, _):
                return PixelSize(width: max(1, Int(frame.width)), height: max(1, Int(frame.height)))
            case .region(_, let rect):
                return PixelSize(width: max(1, Int(rect.width)), height: max(1, Int(rect.height)))
            }
        }
        return PixelSize(width: 0, height: 0)
    }

    private func presentActiveRecordingQuitAlert() -> Bool {
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = "正在录制屏幕"
        alert.informativeText = "退出前需要停止当前录制，以免视频文件损坏。"
        alert.addButton(withTitle: "停止并保存")
        alert.addButton(withTitle: "继续录制")
        NSApp.activate(ignoringOtherApps: true)
        return alert.runModal() == .alertFirstButtonReturn
    }

    // MARK: - Private: Screenshot Helpers

    lazy var refreshScreenshotHistory: () -> Void = { [weak self] in
        self?.statusBarController?.refreshContent()
    }

    lazy var showScreenshotFeedback: (String, URL?) -> Void = { [weak self] message, url in
        guard let url else {
            self?.toastController.show(message: message)
            return
        }
        self?.toastController.showSaved(message: message, fileURL: url) { [weak self] targetURL in
            self?.revealInFinder(targetURL)
        }
    }

    func handleScreenshotOutcome(_ outcome: ScreenshotFlowOutcome) {
        syncUpdateCaptureGuard()
        switch outcome {
        case .copiedToClipboard:
            showScreenshotFeedback("截图已复制（自动保存失败）", nil)

        case .copiedAndSaved(let url, let pixelSize, _), .savedToFile(let url, let pixelSize, _):
            settingsStore.recordSavedCapture(kind: .screenshot, fileURL: url, pixelSize: pixelSize)
            refreshScreenshotHistory()
            if case .copiedAndSaved = outcome {
                showScreenshotFeedback("截图已复制并保存", url)
            } else {
                showScreenshotFeedback("截图已保存", url)
            }

        case .failed(let message):
            toastController.show(
                message: message,
                iconName: "exclamationmark.triangle.fill",
                isError: true
            )

        case .cancelled:
            break
        }
    }

    // MARK: - Private: Permission Tracking & Onboarding Helpers

    private func ensureScreenPermissionOrPrompt(for intent: CaptureKind) -> Bool {
        let updated = permissionService.currentSnapshot()
        let becameGranted = !lastObservedScreenGranted && updated.isScreenCaptureReady

        if becameGranted {
            // Route through the single unified transition so stale tracker/handoff/onboarding are never skipped.
            pendingCaptureIntent = intent
            handleObservedScreenPermission(updated, triggerOnboardingOrResumeOnGrant: true)
            return false
        }

        handleObservedScreenPermission(updated, triggerOnboardingOrResumeOnGrant: false)
        if updated.isScreenCaptureReady {
            return true
        }

        pendingCaptureIntent = intent
        openPreferences(tab: .permissions)
        return false
    }

    @discardableResult
    private func handleObservedScreenPermission(
        _ updated: PermissionSnapshot,
        triggerOnboardingOrResumeOnGrant: Bool
    ) -> Bool {
        let becameGranted = !lastObservedScreenGranted && updated.isScreenCaptureReady
        lastObservedScreenGranted = updated.isScreenCaptureReady
        permissions = updated

        if becameGranted && triggerOnboardingOrResumeOnGrant {
            handleScreenRecordingBecameGranted()
            return true
        }
        return false
    }

    private func handleConsumedPermissionHandoff(_ handoff: PendingPermissionHandoff) {
        let isGranted = permissionService.isScreenRecordingGranted()
        lastObservedScreenGranted = isGranted
        pendingCaptureIntent = handoff.requestedCaptureIntent

        if isGranted {
            permissionService.clearTrackingState(for: .screenRecording)
            permissions = permissionService.currentSnapshot()
            statusBarController?.refreshContent()

            if !settingsStore.settings.hasShownShortcutOnboarding {
                presentShortcutOnboarding()
            } else if let intent = pendingCaptureIntent {
                pendingCaptureIntent = nil
                resumeCaptureIntent(intent)
            }
        } else {
            permissions = permissionService.currentSnapshot()
            openPreferences(tab: .permissions)
        }
    }

    private func handleScreenRecordingBecameGranted() {
        stopPermissionPolling()
        screenAwaitStartedAt = nil
        permissionService.clearTrackingState(for: .screenRecording)
        settingsStore.clearPermissionHandoff()
        statusBarController?.setScreenRowDetached(false)
        permissions = permissionService.currentSnapshot()
        lastObservedScreenGranted = true
        statusBarController?.refreshContent()

        let proceed: @MainActor () -> Void = { [weak self] in
            guard let self else { return }
            if !self.settingsStore.settings.hasShownShortcutOnboarding {
                self.presentShortcutOnboarding()
            } else if let intent = self.pendingCaptureIntent {
                self.pendingCaptureIntent = nil
                self.resumeCaptureIntent(intent)
            }
        }

        if permissionTracker.isPresented {
            permissionTracker.dismiss(animated: true, completion: proceed)
        } else {
            proceed()
        }
    }

    private func presentShortcutOnboarding() {
        // Persist shown flag as soon as onboarding is displayed so subsequent revokes never re-show it.
        settingsStore.updateSettings {
            $0.hasShownShortcutOnboarding = true
        }
        isShortcutOnboardingVisible = true
        statusBarController?.closePopover()
        onboardingController.present(
            screenshotHotkey: settings.screenshotHotkey,
            recordingHotkey: settings.recordingHotkey
        ) { [weak self] outcome in
            self?.completeShortcutOnboarding(outcome)
        }
    }

    private func resumeCaptureIntent(_ intent: CaptureKind) {
        switch intent {
        case .screenshot:
            startScreenshotFlow()
        case .recording:
            startRecordingPrepFlow()
        }
    }

    private func wirePermissionTrackerCallbacks() {
        permissionTracker.onReturnTapped = { [weak self] in
            self?.handlePermissionTrackerReturned()
        }
        permissionTracker.onReopenSettingsTapped = { [weak self] in
            self?.handlePermissionTrackerReopenSettings()
        }
        permissionTracker.onDismissTapped = { [weak self] in
            self?.dismissPermissionTracker()
        }
        permissionTracker.onDragDropped = { [weak self] in
            self?.handlePermissionTrackerDragDropped()
        }
    }

    private func handlePermissionTrackerReturned() {
        statusBarController?.setScreenRowDetached(false)
        let snapshot = permissionService.currentSnapshot()
        if handleObservedScreenPermission(snapshot, triggerOnboardingOrResumeOnGrant: true) {
            return
        }
        if snapshot.isScreenCaptureReady {
            handleScreenRecordingBecameGranted()
            return
        }
        if snapshot.screenRecording == .awaitingApproval {
            permissionService.markNeedsRelaunch(.screenRecording)
            screenAwaitStartedAt = nil
        }
        permissions = permissionService.currentSnapshot()
        statusBarController?.showPopover(expandedTo: .permissions)
        updatePermissionPollingLifecycle()
    }

    private func handlePermissionTrackerReopenSettings() {
        settingsStore.savePermissionHandoff(
            PendingPermissionHandoff(
                requestedCaptureIntent: pendingCaptureIntent,
                wasScreenGrantedBefore: false
            )
        )
        permissionService.markAwaitingApproval(.screenRecording)
        screenAwaitStartedAt = Date()
        permissions = permissionService.currentSnapshot()
        statusBarController?.refreshContent()

        ensurePermissionPollingRunning()
        openScreenRecordingSettingsInFront()
    }

    private func openScreenRecordingSettingsInFront() {
        if permissionService.openScreenRecordingSystemSettings() {
            NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.systempreferences")
                .first?.activate(options: [.activateAllWindows])
        } else {
            toastController.show(
                message: "请在“系统设置”的“隐私与安全性”中开启 SnapCat。",
                iconName: "exclamationmark.triangle.fill",
                isError: true
            )
        }
    }

    private func handlePermissionTrackerDragDropped() {
        let snapshot = permissionService.currentSnapshot()
        if handleObservedScreenPermission(snapshot, triggerOnboardingOrResumeOnGrant: true) {
            return
        }
        if snapshot.isScreenCaptureReady {
            handleScreenRecordingBecameGranted()
        } else {
            permissionTracker.updateAfterDropCompleted()
            ensurePermissionPollingRunning()
        }
    }

    private var isPermissionsSurfaceVisible: Bool {
        permissionTracker.isPresented || (statusBarController?.isPermissionsTabVisible == true)
    }

    private func shouldPollPermissions() -> Bool {
        if isPermissionsSurfaceVisible { return true }
        // Keep polling only while actively waiting in System Settings for screen recording approval.
        if screenAwaitStartedAt != nil && permissions.screenRecording == .awaitingApproval {
            return true
        }
        return false
    }

    private func updatePermissionPollingLifecycle() {
        if shouldPollPermissions() {
            ensurePermissionPollingRunning()
        } else {
            stopPermissionPolling()
        }
    }

    private func ensurePermissionPollingRunning() {
        guard permissionPollTask == nil else { return }
        permissionPollTask = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(800))
                guard !Task.isCancelled, let self else { return }
                self.pollPermissionsTick()
            }
        }
    }

    private func stopPermissionPolling() {
        permissionPollTask?.cancel()
        permissionPollTask = nil
    }

    private func pollPermissionsTick() {
        if !isPermissionsSurfaceVisible {
            permissionService.clearTrackingState(for: .microphone)
        }

        if !shouldPollPermissions() {
            let refreshed = permissionService.currentSnapshot()
            if refreshed != permissions {
                permissions = refreshed
                statusBarController?.refreshContent()
            }
            stopPermissionPolling()
            return
        }

        let previousSnapshot = permissions
        let updated = permissionService.currentSnapshot()
        if handleObservedScreenPermission(updated, triggerOnboardingOrResumeOnGrant: true) {
            return
        }

        var next = updated
        if next.screenRecording == .awaitingApproval,
           let startedAt = screenAwaitStartedAt,
           Date().timeIntervalSince(startedAt) >= 6.0 {
            permissionService.markNeedsRelaunch(.screenRecording)
            screenAwaitStartedAt = nil
            next = permissionService.currentSnapshot()
        }

        if next != previousSnapshot {
            permissions = next
            statusBarController?.refreshContent()
        }

        if !shouldPollPermissions() {
            stopPermissionPolling()
        }
    }

    // MARK: - Private: Utility Helpers

    private func registerConfiguredHotkeys() {
        let screenshotOK = hotkeyManager.register(settings.screenshotHotkey, for: .screenshot)
        let recordingOK = hotkeyManager.register(settings.recordingHotkey, for: .recording)
        if !screenshotOK || !recordingOK {
            let conflicted = [!screenshotOK ? "截图" : nil, !recordingOK ? "录屏" : nil]
                .compactMap { $0 }
                .joined(separator: "、")
            toastController.show(
                message: "\(conflicted)快捷键已被占用，可在偏好设置中修改。",
                iconName: "exclamationmark.triangle.fill",
                isError: true
            )
        }
    }

    private func refreshMicrophones() {
        availableMicrophones = permissionService.availableAudioInputDevices()
    }

    public func pruneMissingRecentCaptures() {
        settingsStore.pruneMissingRecentCaptures()
    }

    private func handleMissingRecentFile() {
        finderActions.showError("找不到文件。")
        pruneMissingRecentCaptures()
    }

    private func isRegularFile(at url: URL) -> Bool {
        var isDirectory: ObjCBool = false
        return FileManager.default.fileExists(atPath: url.standardizedFileURL.path, isDirectory: &isDirectory)
            && !isDirectory.boolValue
    }

    private func registerNotificationObservers() {
        removeNotificationObservers()
        let center = NotificationCenter.default

        didBecomeActiveObserver = center.addObserver(
            forName: NSApplication.didBecomeActiveNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor in
                self?.pruneMissingRecentCaptures()
                self?.refreshPermissionsNow()
            }
        }

        deviceConnectedObserver = center.addObserver(
            forName: AVCaptureDevice.wasConnectedNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor in
                self?.refreshMicrophones()
                self?.statusBarController?.refreshContent()
            }
        }

        deviceDisconnectedObserver = center.addObserver(
            forName: AVCaptureDevice.wasDisconnectedNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor in
                self?.refreshMicrophones()
                self?.statusBarController?.refreshContent()
            }
        }
    }

    private func removeNotificationObservers() {
        let center = NotificationCenter.default
        if let obs = didBecomeActiveObserver {
            center.removeObserver(obs)
            didBecomeActiveObserver = nil
        }
        if let obs = deviceConnectedObserver {
            center.removeObserver(obs)
            deviceConnectedObserver = nil
        }
        if let obs = deviceDisconnectedObserver {
            center.removeObserver(obs)
            deviceDisconnectedObserver = nil
        }
    }
}
