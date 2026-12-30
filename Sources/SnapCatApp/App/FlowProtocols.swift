import AppKit
import Foundation
import SnapCatCore

/// Settings workbench tabs inside the morphing menu bar popover.
public enum WorkbenchTab: Int, CaseIterable, Hashable, Sendable {
    case general = 0
    case recording = 1
    case permissions = 2

    public var title: String {
        switch self {
        case .general: return "通用"
        case .recording: return "录屏与音频"
        case .permissions: return "权限"
        }
    }
}

public enum ShortcutOnboardingOutcome: Equatable, Sendable {
    case cancelled
    case resumePending
    case capture(CaptureKind)
}

/// Silent background updater service contract owned by AppCoordinator.
@MainActor
public protocol UpdateServiceControlling: AnyObject {
    var state: UpdateButtonState { get }
    var onStateChange: ((UpdateButtonState) -> Void)? { get set }
    var onUserNotice: ((String) -> Void)? { get set }

    func start()
    func shutdown()
    func triggerRestartToUpdate()
    func handleTerminationCancelled()
    func setCaptureGuard(active: Bool, reason: String?)
}

/// Actions dispatched by UI surfaces (S4, S5, S6) up to AppCoordinator (S7).
@MainActor
public protocol SnapCatAppActions: AnyObject {
    var settings: AppSettings { get }
    var recentCaptures: [RecentCaptureItem] { get }
    var permissions: PermissionSnapshot { get }
    var recordingSnapshot: RecordingSessionSnapshot { get }
    var availableMicrophones: [AudioInputDevice] { get }
    var updateState: UpdateButtonState { get }

    // Capture Entrypoints
    func startScreenshotFlow()
    func startRecordingPrepFlow()
    func openPreferences(tab: WorkbenchTab)

    // Recording Live Controls
    func toggleRecordingPause()
    func toggleSystemAudioMute()
    func toggleMicrophoneMute()
    func stopRecording()

    // Recent Capture Actions
    func pruneMissingRecentCaptures()
    func copyRecentCapture(_ item: RecentCaptureItem)
    func revealInFinder(_ url: URL)
    func openOutputDirectory()

    // Settings Mutations
    func chooseDefaultOutputDirectory()
    func updateScreenshotHotkey(_ binding: HotkeyBinding) -> Bool
    func updateRecordingHotkey(_ binding: HotkeyBinding) -> Bool
    func resetHotkeysToDefault()
    func updateSettings(_ mutate: (inout AppSettings) -> Void)

    // Permission & Onboarding Actions
    func requestPermission(_ kind: PermissionKind, sourceRowScreenRect: CGRect?)
    func relaunchAndContinuePermissionFlow()
    func dismissPermissionTracker()
    func cancelPendingPermissionFlow()
    func refreshPermissionsNow()
    func completeShortcutOnboarding(_ outcome: ShortcutOnboardingOutcome)

    // App Lifecycle & Updates
    func triggerRestartToUpdate()
    func requestQuit()
}

/// Coordinator interface for Screenshot Overlay & Annotation flow (implemented in S5).
@MainActor
public protocol ScreenshotFlowControlling: AnyObject {
    var isActive: Bool { get }
    func present(
        snapshots: [DisplaySnapshot],
        windows: [WindowCandidate],
        defaultSaveDirectory: URL,
        onCompleted: @escaping @MainActor (ScreenshotFlowOutcome) -> Void
    )
    func dismiss()
}

public enum ScreenshotFlowOutcome: Sendable {
    case copiedToClipboard
    case copiedAndSaved(URL, PixelSize, Int64)
    case savedToFile(URL, PixelSize, Int64)
    case cancelled
    case failed(String)
}

/// Coordinator interface for Screen Recording Prep & Live HUD flow (implemented in S6).
@MainActor
public protocol RecordingFlowControlling: AnyObject {
    var isPrepActive: Bool { get }
    var excludedWindowIDs: [CGWindowID] { get }
    func presentPrep(
        settings: AppSettings,
        windows: [WindowCandidate],
        microphones: [AudioInputDevice],
        onStartRecording: @escaping @MainActor (RecordingSessionConfig) -> Void,
        onCancel: @escaping @MainActor () -> Void
    )
    func dismissPrep()
    func updateLiveHUD(snapshot: RecordingSessionSnapshot, showFloatingBar: Bool)
    func dismissLiveHUD()
}
