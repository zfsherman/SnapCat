import CoreGraphics
import Foundation

/// A visible, capturable macOS window discovered for WeChat-style hover snapping.
public struct WindowCandidate: Identifiable, Hashable, Sendable {
    public var id: CGWindowID { windowID }
    public var windowID: CGWindowID
    public var ownerPID: pid_t
    public var ownerName: String
    public var title: String
    /// Frame in global AppKit screen coordinates (bottom-left origin of primary display).
    public var frame: CGRect
    /// Z-order index where smaller means closer to the front.
    public var zIndex: Int

    public init(
        windowID: CGWindowID,
        ownerPID: pid_t,
        ownerName: String,
        title: String,
        frame: CGRect,
        zIndex: Int
    ) {
        self.windowID = windowID
        self.ownerPID = ownerPID
        self.ownerName = ownerName
        self.title = title
        self.frame = frame
        self.zIndex = zIndex
    }
}

/// Frozen snapshot of a single display for screenshot selection & annotation.
public struct DisplaySnapshot: @unchecked Sendable {
    public var displayID: CGDirectDisplayID
    /// Frame of the display in AppKit global screen coordinates (points).
    public var frame: CGRect
    /// Backing scale factor (e.g., 2.0 on Retina displays).
    public var scaleFactor: CGFloat
    /// Frozen full-resolution screenshot image of this display.
    public var image: CGImage

    public init(
        displayID: CGDirectDisplayID,
        frame: CGRect,
        scaleFactor: CGFloat,
        image: CGImage
    ) {
        self.displayID = displayID
        self.frame = frame
        self.scaleFactor = scaleFactor
        self.image = image
    }
}

/// Recording target selected via the unified "选区 | 全屏" prep workflow.
public enum CaptureTarget: Hashable, Sendable {
    case fullDisplay(displayID: CGDirectDisplayID, frame: CGRect)
    case window(windowID: CGWindowID, displayID: CGDirectDisplayID, frame: CGRect, ownerName: String)
    case region(displayID: CGDirectDisplayID, rectInDisplayPoints: CGRect)
}

public enum RecordingPrepMode: String, Hashable, Sendable {
    case region
    case fullScreen
}

/// Draft configuration for a single recording session (overrides do not mutate long-term AppSettings).
public struct RecordingSessionConfig: Hashable, Sendable {
    public var target: CaptureTarget
    public var fps: RecordingFPS
    public var captureSystemAudio: Bool
    public var captureMicrophone: Bool
    public var microphoneDeviceID: String?
    public var outputDirectory: URL
    public var showCursor: Bool
    public var showFloatingControlBar: Bool
    public var countdownEnabled: Bool
    public var excludedWindowIDs: [CGWindowID]

    public init(
        target: CaptureTarget,
        fps: RecordingFPS = .fps60,
        captureSystemAudio: Bool = true,
        captureMicrophone: Bool = false,
        microphoneDeviceID: String? = nil,
        outputDirectory: URL,
        showCursor: Bool = true,
        showFloatingControlBar: Bool = true,
        countdownEnabled: Bool = false,
        excludedWindowIDs: [CGWindowID] = []
    ) {
        self.target = target
        self.fps = fps
        self.captureSystemAudio = captureSystemAudio
        self.captureMicrophone = captureMicrophone
        self.microphoneDeviceID = microphoneDeviceID
        self.outputDirectory = outputDirectory
        self.showCursor = showCursor
        self.showFloatingControlBar = showFloatingControlBar
        self.countdownEnabled = countdownEnabled
        self.excludedWindowIDs = excludedWindowIDs
    }
}

/// Normalized 4-bar RMS levels mapped from -48...0 dBFS for live HUD meters.
public struct RecordingAudioLevels: Hashable, Sendable {
    public var systemAudioNormalized: Float
    public var microphoneNormalized: Float
    public var systemBars: [Float]
    public var microphoneBars: [Float]

    public init(
        systemAudioNormalized: Float = 0,
        microphoneNormalized: Float = 0,
        systemBars: [Float] = [0, 0, 0, 0],
        microphoneBars: [Float] = [0, 0, 0, 0]
    ) {
        self.systemAudioNormalized = systemAudioNormalized
        self.microphoneNormalized = microphoneNormalized
        self.systemBars = systemBars
        self.microphoneBars = microphoneBars
    }

    public static let silent = RecordingAudioLevels()
}

public enum RecordingSessionState: Equatable, Sendable {
    case idle
    case preparing
    case countdown(remaining: Int)
    case recording
    case paused
    case finalizing
    case error(message: String)
}

/// Unified @MainActor snapshot observed by both the menu bar status item and floating live HUD.
public struct RecordingSessionSnapshot: Equatable, Sendable {
    public var state: RecordingSessionState
    public var elapsedSeconds: TimeInterval
    public var isSystemAudioAvailable: Bool
    public var isSystemAudioMuted: Bool
    public var isMicrophoneAvailable: Bool
    public var isMicrophoneMuted: Bool
    public var microphoneDeviceName: String?
    public var audioLevels: RecordingAudioLevels
    public var outputDirectory: URL?
    public var lastSavedFileURL: URL?

    public init(
        state: RecordingSessionState = .idle,
        elapsedSeconds: TimeInterval = 0,
        isSystemAudioAvailable: Bool = true,
        isSystemAudioMuted: Bool = false,
        isMicrophoneAvailable: Bool = false,
        isMicrophoneMuted: Bool = true,
        microphoneDeviceName: String? = nil,
        audioLevels: RecordingAudioLevels = .silent,
        outputDirectory: URL? = nil,
        lastSavedFileURL: URL? = nil
    ) {
        self.state = state
        self.elapsedSeconds = elapsedSeconds
        self.isSystemAudioAvailable = isSystemAudioAvailable
        self.isSystemAudioMuted = isSystemAudioMuted
        self.isMicrophoneAvailable = isMicrophoneAvailable
        self.isMicrophoneMuted = isMicrophoneMuted
        self.microphoneDeviceName = microphoneDeviceName
        self.audioLevels = audioLevels
        self.outputDirectory = outputDirectory
        self.lastSavedFileURL = lastSavedFileURL
    }

    public var formattedElapsedTime: String {
        let total = max(0, Int(elapsedSeconds.rounded(.down)))
        let hours = total / 3600
        let minutes = (total % 3600) / 60
        let seconds = total % 60
        if hours > 0 {
            return String(format: "%d:%02d:%02d", hours, minutes, seconds)
        }
        return String(format: "%02d:%02d", minutes, seconds)
    }
}

public enum RecordingError: LocalizedError, Sendable {
    case permissionDenied
    case targetUnavailable
    case outputDirectoryNotWritable(URL)
    case writerSetupFailed(String)
    case writerFinishFailed(String)
    case streamFailed(String)
    case invalidState

    public var errorDescription: String? {
        switch self {
        case .permissionDenied:
            return "未开启屏幕录制权限，无法开始录屏。"
        case .targetUnavailable:
            return "窗口已关闭。请选择其他窗口。"
        case .outputDirectoryNotWritable:
            return "无法写入这个文件夹。请重新选择。"
        case .writerSetupFailed(let detail):
            return "无法初始化录屏输出：\(detail)"
        case .writerFinishFailed(let detail):
            return "录屏文件保存失败：\(detail)"
        case .streamFailed(let detail):
            return "录屏采集意外中断：\(detail)"
        case .invalidState:
            return "当前录屏状态不支持该操作。"
        }
    }
}

public enum ScreenshotError: LocalizedError, Sendable {
    case permissionDenied
    case captureFailed(String)
    case invalidCropRect
    case renderFailed
    case clipboardWriteFailed
    case saveFailed(String)

    public var errorDescription: String? {
        switch self {
        case .permissionDenied:
            return "未开启屏幕录制权限，无法开始截图。"
        case .captureFailed(let detail):
            return "屏幕捕获失败：\(detail)"
        case .invalidCropRect:
            return "选区尺寸无效，请重新框选。"
        case .renderFailed:
            return "截图合成失败，请重试。"
        case .clipboardWriteFailed:
            return "未能复制截图。标注已保留。"
        case .saveFailed(let detail):
            return "保存截图失败：\(detail)"
        }
    }
}
