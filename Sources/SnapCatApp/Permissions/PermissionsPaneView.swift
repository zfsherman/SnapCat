import AppKit
import SnapCatCore
import SwiftUI

/// Permissions workbench pane embedded inside InlinePreferencesView.
/// Reports the exact global AppKit screen rect of the Screen Recording row
/// so PermissionTrackingPanelController can launch Card Detach & Morph-Glide seamlessly.
public struct PermissionsPaneView: View {
    public let permissions: PermissionSnapshot
    public let isScreenRowDetached: Bool
    public let onRequestPermission: (PermissionKind, CGRect?) -> Void
    public let onRelaunchAndContinue: () -> Void

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var screenRowScreenRect: CGRect?

    public init(
        permissions: PermissionSnapshot,
        isScreenRowDetached: Bool = false,
        onRequestPermission: @escaping (PermissionKind, CGRect?) -> Void,
        onRelaunchAndContinue: @escaping () -> Void
    ) {
        self.permissions = permissions
        self.isScreenRowDetached = isScreenRowDetached
        self.onRequestPermission = onRequestPermission
        self.onRelaunchAndContinue = onRelaunchAndContinue
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("截图与录屏需开启屏幕录制权限，录人声时开启麦克风权限。")
                .font(.system(size: 13))
                .foregroundStyle(SnapCatTokens.secondaryInk)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)

            VStack(spacing: 0) {
                // Row 1: Screen & System Audio Recording (Required)
                screenRecordingRow
                    .background(
                        ScreenRectReporter { rect in
                            screenRowScreenRect = rect
                        }
                    )

                Divider()
                    .overlay(SnapCatTokens.hairline)
                    .padding(.leading, 16)
                    .padding(.trailing, 16)

                // Row 2: Microphone (Optional — never shows warning triangle or relaunch branch)
                microphoneRow
            }
            .background(
                RoundedRectangle(cornerRadius: SnapCatTokens.Radius.group, style: .continuous)
                    .fill(SnapCatTokens.groupSurface)
            )
            .overlay(
                RoundedRectangle(cornerRadius: SnapCatTokens.Radius.group, style: .continuous)
                    .strokeBorder(SnapCatTokens.hairline, lineWidth: 1)
            )

            // Relaunch recovery banner appears ONLY when screenRecording == .needsRelaunch
            if permissions.screenRecording == .needsRelaunch && !isScreenRowDetached {
                HStack(spacing: 12) {
                    Text("若已在系统设置中开启，请重启 SnapCat 后再试。")
                        .font(.system(size: 12))
                        .foregroundStyle(SnapCatTokens.secondaryInk)
                        .fixedSize(horizontal: false, vertical: true)

                    Spacer(minLength: 8)

                    Button(action: onRelaunchAndContinue) {
                        Text("重启并继续")
                            .font(.system(size: 12, weight: .medium))
                            .foregroundStyle(SnapCatTokens.primaryInk)
                            .padding(.horizontal, 12)
                            .padding(.vertical, 5)
                            .background(
                                RoundedRectangle(cornerRadius: SnapCatTokens.Radius.button, style: .continuous)
                                    .fill(SnapCatTokens.keycapTop)
                            )
                            .overlay(
                                RoundedRectangle(cornerRadius: SnapCatTokens.Radius.button, style: .continuous)
                                    .strokeBorder(SnapCatTokens.controlBorder, lineWidth: 1)
                            )
                    }
                    .buttonStyle(.plain)
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 10)
                .background(
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .fill(SnapCatTokens.surfaceWell)
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .strokeBorder(SnapCatTokens.hairline, lineWidth: 1)
                )
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    @ViewBuilder
    private var screenRecordingRow: some View {
        if isScreenRowDetached {
            ZStack {
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .strokeBorder(
                        SnapCatTokens.controlBorder,
                        style: StrokeStyle(lineWidth: 1, dash: [4, 3])
                    )
                Text("请在系统设置中完成")
                    .font(.system(size: 12))
                    .foregroundStyle(SnapCatTokens.tertiaryInk)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 10)
            .frame(height: 72)
            .accessibilityElement(children: .combine)
            .accessibilityLabel("屏幕与系统音频录制，请在系统设置中完成")
        } else {
            HStack(spacing: 14) {
                Image(systemName: "display")
                    .font(.system(size: 20, weight: .regular))
                    .foregroundStyle(SnapCatTokens.secondaryInk)
                    .frame(width: 24, height: 24)
                    .accessibilityHidden(true)

                Text("屏幕与系统音频录制")
                    .font(.system(size: 13.5, weight: .medium))
                    .foregroundStyle(SnapCatTokens.primaryInk)

                Spacer(minLength: 8)

                screenStatusBadge

                screenActionButton
            }
            .padding(.horizontal, 16)
            .frame(height: 72)
        }
    }

    @ViewBuilder
    private var screenStatusBadge: some View {
        switch permissions.screenRecording {
        case .notGranted:
            HStack(spacing: 5) {
                Image(systemName: "exclamationmark.triangle.fill")
                    .font(.system(size: 13))
                    .foregroundStyle(SnapCatTokens.warningAmber)
                Text("未授权")
                    .font(.system(size: 12.5, weight: .medium))
                    .foregroundStyle(SnapCatTokens.warningText)
            }
            .accessibilityElement(children: .combine)

        case .awaitingApproval:
            HStack(spacing: 6) {
                if reduceMotion {
                    Image(systemName: "clock")
                        .font(.system(size: 13))
                        .foregroundStyle(SnapCatTokens.secondaryInk)
                } else {
                    IndeterminateSmallSpinner()
                        .frame(width: 14, height: 14)
                }
                Text("等待授权…")
                    .font(.system(size: 12.5, weight: .medium))
                    .foregroundStyle(SnapCatTokens.secondaryInk)
            }
            .accessibilityElement(children: .combine)

        case .needsRelaunch:
            HStack(spacing: 5) {
                Image(systemName: "clock")
                    .font(.system(size: 13))
                    .foregroundStyle(SnapCatTokens.warningAmber)
                Text("尚未检测到")
                    .font(.system(size: 12.5, weight: .medium))
                    .foregroundStyle(SnapCatTokens.warningText)
            }
            .accessibilityElement(children: .combine)

        case .granted:
            HStack(spacing: 5) {
                Image(systemName: "checkmark.circle.fill")
                    .font(.system(size: 15))
                    .foregroundStyle(SnapCatTokens.grantedIcon)
                Text("已授权")
                    .font(.system(size: 12.5, weight: .medium))
                    .foregroundStyle(SnapCatTokens.grantedText)
            }
            .accessibilityElement(children: .combine)
        }
    }

    @ViewBuilder
    private var screenActionButton: some View {
        switch permissions.screenRecording {
        case .notGranted:
            Button {
                onRequestPermission(.screenRecording, screenRowScreenRect)
            } label: {
                Text("去授权")
                    .font(.system(size: 12.5, weight: .medium))
                    .foregroundStyle(Color.white)
                    .frame(minWidth: 70)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 6)
                    .background(
                        RoundedRectangle(cornerRadius: SnapCatTokens.Radius.button, style: .continuous)
                            .fill(SnapCatTokens.accentPrimary)
                    )
            }
            .buttonStyle(.plain)
            .accessibilityLabel("去授权屏幕与系统音频录制")

        case .awaitingApproval, .needsRelaunch:
            Button {
                onRequestPermission(.screenRecording, screenRowScreenRect)
            } label: {
                Text("再次打开")
                    .font(.system(size: 12.5, weight: .medium))
                    .foregroundStyle(SnapCatTokens.primaryInk)
                    .frame(minWidth: 70)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 6)
                    .background(
                        RoundedRectangle(cornerRadius: SnapCatTokens.Radius.button, style: .continuous)
                            .fill(SnapCatTokens.keycapTop)
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: SnapCatTokens.Radius.button, style: .continuous)
                            .strokeBorder(SnapCatTokens.controlBorder, lineWidth: 1)
                    )
            }
            .buttonStyle(.plain)
            .accessibilityLabel("再次打开屏幕与系统音频录制设置")

        case .granted:
            EmptyView()
        }
    }

    private var microphoneRow: some View {
        HStack(spacing: 14) {
            Image(systemName: "mic")
                .font(.system(size: 20, weight: .regular))
                .foregroundStyle(SnapCatTokens.secondaryInk)
                .frame(width: 24, height: 24)
                .accessibilityHidden(true)

            Text("麦克风")
                .font(.system(size: 13.5, weight: .medium))
                .foregroundStyle(SnapCatTokens.primaryInk)

            Spacer(minLength: 8)

            switch permissions.microphone {
            case .granted:
                HStack(spacing: 5) {
                    Image(systemName: "checkmark.circle.fill")
                        .font(.system(size: 15))
                        .foregroundStyle(SnapCatTokens.grantedIcon)
                    Text("已授权")
                        .font(.system(size: 12.5, weight: .medium))
                        .foregroundStyle(SnapCatTokens.grantedText)
                }
                .accessibilityElement(children: .combine)

            case .awaitingApproval:
                HStack(spacing: 6) {
                    if reduceMotion {
                        Image(systemName: "clock")
                            .font(.system(size: 13))
                            .foregroundStyle(SnapCatTokens.secondaryInk)
                    } else {
                        IndeterminateSmallSpinner()
                            .frame(width: 14, height: 14)
                    }
                    Text("等待授权…")
                        .font(.system(size: 12.5, weight: .medium))
                        .foregroundStyle(SnapCatTokens.secondaryInk)
                }
                .accessibilityElement(children: .combine)

            case .notGranted, .needsRelaunch:
                Text("未开启")
                    .font(.system(size: 12.5))
                    .foregroundStyle(SnapCatTokens.tertiaryInk)
            }

            if permissions.microphone != .granted {
                Button {
                    onRequestPermission(.microphone, nil)
                } label: {
                    Text(permissions.microphone == .awaitingApproval ? "再次打开" : "去授权")
                        .font(.system(size: 12.5, weight: .medium))
                        .foregroundStyle(SnapCatTokens.primaryInk)
                        .frame(minWidth: 70)
                        .padding(.horizontal, 12)
                        .padding(.vertical, 6)
                        .background(
                            RoundedRectangle(cornerRadius: SnapCatTokens.Radius.button, style: .continuous)
                                .fill(SnapCatTokens.keycapTop)
                        )
                        .overlay(
                            RoundedRectangle(cornerRadius: SnapCatTokens.Radius.button, style: .continuous)
                                .strokeBorder(SnapCatTokens.controlBorder, lineWidth: 1)
                        )
                }
                .buttonStyle(.plain)
                .accessibilityLabel("去授权麦克风")
            }
        }
        .padding(.horizontal, 16)
        .frame(height: 72)
    }
}

/// Native 14pt spinning NSProgressIndicator (the sole continuous indicator per DESIGN.md).
private struct IndeterminateSmallSpinner: NSViewRepresentable {
    func makeNSView(context: Context) -> NSProgressIndicator {
        let indicator = NSProgressIndicator()
        indicator.style = .spinning
        indicator.controlSize = .small
        indicator.isIndeterminate = true
        indicator.isDisplayedWhenStopped = false
        indicator.startAnimation(nil)
        return indicator
    }

    func updateNSView(_ nsView: NSProgressIndicator, context: Context) {
        nsView.startAnimation(nil)
    }

    static func dismantleNSView(_ nsView: NSProgressIndicator, coordinator: ()) {
        nsView.stopAnimation(nil)
    }
}

/// Reports the hosting view's exact global AppKit screen rect (origin at bottom-left of primary display).
private struct ScreenRectReporter: NSViewRepresentable {
    let onRectChange: (CGRect?) -> Void

    func makeNSView(context: Context) -> ReportingNSView {
        let view = ReportingNSView()
        view.onRectChange = onRectChange
        return view
    }

    func updateNSView(_ nsView: ReportingNSView, context: Context) {
        nsView.onRectChange = onRectChange
        nsView.reportCurrentRect()
    }

    final class ReportingNSView: NSView {
        var onRectChange: ((CGRect?) -> Void)?
        private var lastReported: CGRect?

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            reportCurrentRect()
        }

        override func layout() {
            super.layout()
            reportCurrentRect()
        }

        override func setFrameSize(_ newSize: NSSize) {
            super.setFrameSize(newSize)
            reportCurrentRect()
        }

        func reportCurrentRect() {
            guard let window else {
                if lastReported != nil {
                    lastReported = nil
                    DispatchQueue.main.async { [weak self] in
                        self?.onRectChange?(nil)
                    }
                }
                return
            }
            let rectInWindow = convert(bounds, to: nil)
            let screenRect = window.convertToScreen(rectInWindow)
            if lastReported != screenRect {
                lastReported = screenRect
                DispatchQueue.main.async { [weak self] in
                    self?.onRectChange?(screenRect)
                }
            }
        }
    }
}
