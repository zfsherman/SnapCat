import AppKit
import AVFoundation
import CoreGraphics
import Foundation

/// Read-only TCC permission checks, explicit request/settings entrypoints,
/// app relaunch helper, and audio input device discovery.
@MainActor
public final class PermissionService {
    public static let screenRecordingSettingsURL = URL(
        string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture"
    )!
    public static let microphoneSettingsURL = URL(
        string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Microphone"
    )!

    public enum RelaunchError: LocalizedError, Sendable {
        case bundleURLUnavailable
        case launchFailed(String)

        public var errorDescription: String? {
            switch self {
            case .bundleURLUnavailable:
                return "无法定位应用路径，请手动重新打开 SnapCat。"
            case .launchFailed(let detail):
                return "重启 SnapCat 失败：\(detail)"
            }
        }
    }

    public struct Dependencies: Sendable {
        public var checkScreenRecording: @Sendable () -> Bool
        public var checkMicrophoneStatus: @Sendable () -> AVAuthorizationStatus
        public var requestMicrophone: @Sendable () async -> Bool
        public var openURL: @MainActor @Sendable (URL) -> Bool
        public var relaunchHandler: @MainActor @Sendable () throws -> Void
        public var discoverMicrophones: @Sendable () -> [AudioInputDevice]

        public init(
            checkScreenRecording: @escaping @Sendable () -> Bool = {
                CGPreflightScreenCaptureAccess()
            },
            checkMicrophoneStatus: @escaping @Sendable () -> AVAuthorizationStatus = {
                AVCaptureDevice.authorizationStatus(for: .audio)
            },
            requestMicrophone: @escaping @Sendable () async -> Bool = {
                await AVCaptureDevice.requestAccess(for: .audio)
            },
            openURL: @escaping @MainActor @Sendable (URL) -> Bool = { url in
                NSWorkspace.shared.open(url)
            },
            relaunchHandler: @escaping @MainActor @Sendable () throws -> Void = {
                try PermissionService.defaultRelaunchApplication()
            },
            discoverMicrophones: @escaping @Sendable () -> [AudioInputDevice] = {
                PermissionService.defaultAvailableAudioInputDevices()
            }
        ) {
            self.checkScreenRecording = checkScreenRecording
            self.checkMicrophoneStatus = checkMicrophoneStatus
            self.requestMicrophone = requestMicrophone
            self.openURL = openURL
            self.relaunchHandler = relaunchHandler
            self.discoverMicrophones = discoverMicrophones
        }
    }

    private let dependencies: Dependencies
    private var awaitingApproval: Set<PermissionKind> = []
    private var screenRecordingNeedsRelaunch = false

    public init(dependencies: Dependencies = Dependencies()) {
        self.dependencies = dependencies
    }

    // MARK: - Read-Only Detection (safe for polling; never triggers system prompts)

    public func isScreenRecordingGranted() -> Bool {
        dependencies.checkScreenRecording()
    }

    public func microphoneAuthorizationStatus() -> AVAuthorizationStatus {
        dependencies.checkMicrophoneStatus()
    }

    public func currentSnapshot() -> PermissionSnapshot {
        let screenGranted = dependencies.checkScreenRecording()
        if screenGranted {
            awaitingApproval.remove(.screenRecording)
            screenRecordingNeedsRelaunch = false
        }

        let micAuth = dependencies.checkMicrophoneStatus()
        if micAuth == .authorized {
            awaitingApproval.remove(.microphone)
        }

        return PermissionSnapshot(
            screenRecording: Self.mapScreenRecordingStatus(
                isGranted: screenGranted,
                awaitingApproval: awaitingApproval.contains(.screenRecording),
                needsRelaunch: screenRecordingNeedsRelaunch
            ),
            microphone: Self.mapMicrophoneStatus(
                micAuth,
                awaitingApproval: awaitingApproval.contains(.microphone)
            )
        )
    }

    public static func mapScreenRecordingStatus(
        isGranted: Bool,
        awaitingApproval: Bool = false,
        needsRelaunch: Bool = false
    ) -> PermissionStatus {
        if isGranted {
            return .granted
        }
        if needsRelaunch {
            return .needsRelaunch
        }
        if awaitingApproval {
            return .awaitingApproval
        }
        return .notGranted
    }

    /// Maps microphone authorization status. Microphone permission never triggers an app relaunch.
    public static func mapMicrophoneStatus(
        _ status: AVAuthorizationStatus,
        awaitingApproval: Bool = false
    ) -> PermissionStatus {
        if status == .authorized {
            return .granted
        }
        if awaitingApproval {
            return .awaitingApproval
        }
        return .notGranted
    }

    // MARK: - Tracking State

    public func markAwaitingApproval(_ kind: PermissionKind) {
        awaitingApproval.insert(kind)
        if kind == .screenRecording {
            screenRecordingNeedsRelaunch = false
        }
    }

    /// Marks screen recording as requiring an app relaunch. Ignored for `.microphone` (microphone never triggers relaunch).
    public func markNeedsRelaunch(_ kind: PermissionKind) {
        guard kind == .screenRecording else { return }
        awaitingApproval.remove(.screenRecording)
        screenRecordingNeedsRelaunch = true
    }

    public func clearTrackingState(for kind: PermissionKind? = nil) {
        if let kind {
            awaitingApproval.remove(kind)
            if kind == .screenRecording {
                screenRecordingNeedsRelaunch = false
            }
        } else {
            awaitingApproval.removeAll()
            screenRecordingNeedsRelaunch = false
        }
    }

    // MARK: - Explicit Requests & Settings Navigation

    public func requestMicrophoneAccess() async -> Bool {
        let granted = await dependencies.requestMicrophone()
        if granted {
            awaitingApproval.remove(.microphone)
        }
        return granted
    }

    @discardableResult
    public func openScreenRecordingSystemSettings() -> Bool {
        dependencies.openURL(Self.screenRecordingSettingsURL)
    }

    @discardableResult
    public func openMicrophoneSystemSettings() -> Bool {
        dependencies.openURL(Self.microphoneSettingsURL)
    }

    // MARK: - Relaunch

    public func relaunchApplication() throws {
        try dependencies.relaunchHandler()
    }

    // MARK: - Audio Input Discovery

    public func availableAudioInputDevices() -> [AudioInputDevice] {
        dependencies.discoverMicrophones()
    }

    // MARK: - Default System Implementations

    nonisolated public static func defaultAvailableAudioInputDevices() -> [AudioInputDevice] {
        let discovery = AVCaptureDevice.DiscoverySession(
            deviceTypes: [.microphone, .external],
            mediaType: .audio,
            position: .unspecified
        )
        let defaultID = AVCaptureDevice.default(for: .audio)?.uniqueID
        var seen = Set<String>()
        var devices: [AudioInputDevice] = []
        devices.reserveCapacity(discovery.devices.count)

        for device in discovery.devices where seen.insert(device.uniqueID).inserted {
            devices.append(
                AudioInputDevice(
                    id: device.uniqueID,
                    name: device.localizedName,
                    isDefault: device.uniqueID == defaultID
                )
            )
        }

        devices.sort { lhs, rhs in
            if lhs.isDefault != rhs.isDefault {
                return lhs.isDefault
            }
            return lhs.name.localizedCaseInsensitiveCompare(rhs.name) == .orderedAscending
        }
        return devices
    }

    public static func defaultRelaunchApplication() throws {
        let bundleURL = Bundle.main.bundleURL
        guard FileManager.default.fileExists(atPath: bundleURL.path) else {
            throw RelaunchError.bundleURLUnavailable
        }

        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/open")
        process.arguments = ["-n", bundleURL.path]

        do {
            try process.run()
        } catch {
            throw RelaunchError.launchFailed(error.localizedDescription)
        }

        NSApplication.shared.terminate(nil)
    }
}
