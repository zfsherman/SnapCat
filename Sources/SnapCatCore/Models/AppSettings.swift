import Foundation

/// Keyboard modifier flags stored independently from AppKit/Carbon bitmasks.
public struct KeyModifiers: OptionSet, Codable, Hashable, Sendable {
    public let rawValue: UInt32

    public init(rawValue: UInt32) {
        self.rawValue = rawValue
    }

    public static let command = KeyModifiers(rawValue: 1 << 0)
    public static let shift = KeyModifiers(rawValue: 1 << 1)
    public static let option = KeyModifiers(rawValue: 1 << 2)
    public static let control = KeyModifiers(rawValue: 1 << 3)
}

/// Persisted global hotkey binding (Carbon virtual key code + modifiers).
public struct HotkeyBinding: Codable, Hashable, Sendable {
    /// Carbon virtual key code (e.g. `0` for `A`, `15` for `R`).
    public var keyCode: UInt32
    public var modifiers: KeyModifiers
    /// Uppercase display character (e.g. "A", "R").
    public var keyDisplay: String

    public init(keyCode: UInt32, modifiers: KeyModifiers, keyDisplay: String) {
        self.keyCode = keyCode
        self.modifiers = modifiers
        self.keyDisplay = keyDisplay
    }

    /// Default screenshot hotkey: ⌘⇧A (kVK_ANSI_A = 0).
    public static let defaultScreenshot = HotkeyBinding(
        keyCode: 0,
        modifiers: [.command, .shift],
        keyDisplay: "A"
    )

    /// Default screen recording hotkey: ⌘⇧R (kVK_ANSI_R = 15).
    public static let defaultRecording = HotkeyBinding(
        keyCode: 15,
        modifiers: [.command, .shift],
        keyDisplay: "R"
    )

    /// Ordered individual keycap symbols for UI display (matches DESIGN.md `⌘ ⇧ A`).
    public var keycapSymbols: [String] {
        var result: [String] = []
        if modifiers.contains(.control) { result.append("⌃") }
        if modifiers.contains(.option) { result.append("⌥") }
        if modifiers.contains(.command) { result.append("⌘") }
        if modifiers.contains(.shift) { result.append("⇧") }
        result.append(keyDisplay.uppercased())
        return result
    }

    /// Compact string representation (e.g. "⌘⇧A").
    public var displayString: String {
        keycapSymbols.joined()
    }
}

public enum RecordingFPS: Int, Codable, CaseIterable, Hashable, Sendable {
    case fps30 = 30
    case fps60 = 60

    public var displayLabel: String {
        "\(rawValue) fps"
    }
}

public enum CaptureKind: String, Codable, Hashable, Sendable {
    case screenshot
    case recording
}

public struct PixelSize: Codable, Hashable, Sendable {
    public var width: Int
    public var height: Int

    public init(width: Int, height: Int) {
        self.width = width
        self.height = height
    }
}

/// Only persisted file exports (saved PNG or finished MP4) are stored as recent captures.
public struct RecentCaptureItem: Codable, Identifiable, Hashable, Sendable {
    public var id: UUID
    public var kind: CaptureKind
    public var createdAt: Date
    public var fileURL: URL
    public var fileSizeBytes: Int64
    public var pixelSize: PixelSize
    public var durationSeconds: TimeInterval?

    public init(
        id: UUID = UUID(),
        kind: CaptureKind,
        createdAt: Date = Date(),
        fileURL: URL,
        fileSizeBytes: Int64,
        pixelSize: PixelSize,
        durationSeconds: TimeInterval? = nil
    ) {
        self.id = id
        self.kind = kind
        self.createdAt = createdAt
        self.fileURL = fileURL
        self.fileSizeBytes = fileSizeBytes
        self.pixelSize = pixelSize
        self.durationSeconds = durationSeconds
    }
}

public enum PermissionKind: String, Codable, Hashable, Sendable {
    case screenRecording
    case microphone
}

public enum PermissionStatus: String, Codable, Hashable, Sendable {
    case notGranted
    case awaitingApproval
    case granted
    case needsRelaunch
}

public struct PermissionSnapshot: Codable, Hashable, Sendable {
    public var screenRecording: PermissionStatus
    public var microphone: PermissionStatus

    public init(
        screenRecording: PermissionStatus = .notGranted,
        microphone: PermissionStatus = .notGranted
    ) {
        self.screenRecording = screenRecording
        self.microphone = microphone
    }

    public var isScreenCaptureReady: Bool {
        screenRecording == .granted
    }
}

/// One-shot handoff persisted before opening System Settings so neither OS "Quit & Reopen"
/// nor in-app "重启并继续" loses the user's pending capture intent or onboarding trigger.
public struct PendingPermissionHandoff: Codable, Hashable, Sendable {
    public var requestedCaptureIntent: CaptureKind?
    public var wasScreenGrantedBefore: Bool
    public var createdAt: Date

    public init(
        requestedCaptureIntent: CaptureKind?,
        wasScreenGrantedBefore: Bool,
        createdAt: Date = Date()
    ) {
        self.requestedCaptureIntent = requestedCaptureIntent
        self.wasScreenGrantedBefore = wasScreenGrantedBefore
        self.createdAt = createdAt
    }
}

public struct AudioInputDevice: Identifiable, Codable, Hashable, Sendable {
    public var id: String
    public var name: String
    public var isDefault: Bool

    public init(id: String, name: String, isDefault: Bool = false) {
        self.id = id
        self.name = name
        self.isDefault = isDefault
    }
}

public struct AppSettings: Codable, Hashable, Sendable {
    public var defaultOutputDirectoryPath: String
    public var screenshotHotkey: HotkeyBinding
    public var recordingHotkey: HotkeyBinding
    public var recordingFPS: RecordingFPS
    public var defaultCaptureSystemAudio: Bool
    public var defaultCaptureMicrophone: Bool
    public var preferredMicrophoneID: String?
    public var countdownEnabled: Bool
    public var showFloatingControlBar: Bool
    public var showCursorInRecording: Bool
    public var hasShownShortcutOnboarding: Bool

    public init(
        defaultOutputDirectoryPath: String = AppSettings.fallbackDefaultDirectoryPath(),
        screenshotHotkey: HotkeyBinding = .defaultScreenshot,
        recordingHotkey: HotkeyBinding = .defaultRecording,
        recordingFPS: RecordingFPS = .fps60,
        defaultCaptureSystemAudio: Bool = true,
        defaultCaptureMicrophone: Bool = false,
        preferredMicrophoneID: String? = nil,
        countdownEnabled: Bool = false,
        showFloatingControlBar: Bool = true,
        showCursorInRecording: Bool = true,
        hasShownShortcutOnboarding: Bool = false
    ) {
        self.defaultOutputDirectoryPath = defaultOutputDirectoryPath
        self.screenshotHotkey = screenshotHotkey
        self.recordingHotkey = recordingHotkey
        self.recordingFPS = recordingFPS
        self.defaultCaptureSystemAudio = defaultCaptureSystemAudio
        self.defaultCaptureMicrophone = defaultCaptureMicrophone
        self.preferredMicrophoneID = preferredMicrophoneID
        self.countdownEnabled = countdownEnabled
        self.showFloatingControlBar = showFloatingControlBar
        self.showCursorInRecording = showCursorInRecording
        self.hasShownShortcutOnboarding = hasShownShortcutOnboarding
    }

    public var defaultOutputDirectoryURL: URL {
        URL(fileURLWithPath: defaultOutputDirectoryPath, isDirectory: true)
    }

    public static func fallbackDefaultDirectoryPath(homeDirectory: URL = FileManager.default.homeDirectoryForCurrentUser) -> String {
        homeDirectory
            .appendingPathComponent("Downloads", isDirectory: true)
            .appendingPathComponent("SnapCat", isDirectory: true)
            .path
    }
}
