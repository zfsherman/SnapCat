import Foundation

/// Minimal UI state for the compact footer update button in the menu bar popover.
///
/// Checking, downloading, EdDSA verification, and extraction all happen silently in the background.
/// The button remains `.hidden` until a verified update is fully staged and ready to relaunch.
public enum UpdateButtonState: Equatable, Hashable, Sendable {
    case hidden
    case readyToRestart(version: String)
    case restarting(version: String)

    public static func currentVersionLabel(bundle: Bundle = .main) -> String {
        guard let version = bundle.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String else {
            return "v1.0.0"
        }
        let trimmed = version.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? "v1.0.0" : "v\(trimmed)"
    }

    public var isVisible: Bool {
        switch self {
        case .hidden:
            return false
        case .readyToRestart, .restarting:
            return true
        }
    }

    public var isInteractive: Bool {
        if case .readyToRestart = self {
            return true
        }
        return false
    }

    public var version: String? {
        switch self {
        case .hidden:
            return nil
        case .readyToRestart(let version), .restarting(let version):
            return version
        }
    }

    public var buttonTitle: String {
        switch self {
        case .hidden:
            return ""
        case .readyToRestart(let version):
            let trimmed = version.trimmingCharacters(in: .whitespacesAndNewlines)
            return trimmed.isEmpty ? "更新" : "更新 \(trimmed)"
        case .restarting:
            return "重启中…"
        }
    }

    public var helpText: String {
        switch self {
        case .hidden:
            return ""
        case .readyToRestart(let version):
            let trimmed = version.trimmingCharacters(in: .whitespacesAndNewlines)
            return trimmed.isEmpty ? "重启并更新 SnapCat" : "点击重启并更新至 SnapCat \(trimmed)"
        case .restarting(let version):
            let trimmed = version.trimmingCharacters(in: .whitespacesAndNewlines)
            return trimmed.isEmpty ? "正在重启并安装更新…" : "正在重启并更新至 SnapCat \(trimmed)…"
        }
    }

    public var accessibilityLabel: String {
        switch self {
        case .hidden:
            return ""
        case .readyToRestart(let version):
            let trimmed = version.trimmingCharacters(in: .whitespacesAndNewlines)
            return trimmed.isEmpty ? "有新版本已就绪，点击重启更新" : "新版本 \(trimmed) 已就绪，点击重启更新"
        case .restarting:
            return "正在重启并更新 SnapCat"
        }
    }
}
