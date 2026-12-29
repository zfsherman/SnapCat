import AppKit
import SwiftUI

/// Non-activating bottom-center feedback toast floating over all windows.
/// Follows DESIGN.md timing: 110ms fade-in, 90ms fade-out, 1.8s default dwell,
/// 4.5s dwell when an action button (e.g. "在 Finder 中显示") is present.
/// Hovering pauses auto-dismissal; new messages replace the active toast in place.
@MainActor
public final class FeedbackToastController {
    private final class ToastPanel: NSPanel {
        override var canBecomeKey: Bool { false }
        override var canBecomeMain: Bool { false }
    }

    private struct ToastPayload: Equatable {
        let id: UUID
        let message: String
        let iconName: String?
        let isError: Bool
        let actionTitle: String?
        let action: (() -> Void)?

        static func == (lhs: ToastPayload, rhs: ToastPayload) -> Bool {
            lhs.id == rhs.id
        }
    }

    private var panel: ToastPanel?
    private var dismissTask: Task<Void, Never>?
    private var activePayload: ToastPayload?
    private var isHovered = false
    private var isActionLocked = false

    public init() {}

    public func show(
        message: String,
        iconName: String? = "checkmark.circle.fill",
        isError: Bool = false,
        actionTitle: String? = nil,
        duration: TimeInterval? = nil,
        action: (() -> Void)? = nil
    ) {
        let hasAction = (actionTitle != nil && action != nil)
        let resolvedDuration = duration ?? (hasAction ? 4.5 : 1.8)
        let payload = ToastPayload(
            id: UUID(),
            message: message,
            iconName: iconName,
            isError: isError,
            actionTitle: actionTitle,
            action: action
        )

        activePayload = payload
        isActionLocked = false
        cancelDismissTimer()

        let toastPanel = ensurePanel()
        let hostingView = NSHostingView(
            rootView: FeedbackToastView(
                message: payload.message,
                iconName: payload.iconName,
                isError: payload.isError,
                actionTitle: payload.actionTitle,
                onAction: { [weak self] in
                    guard let self, let current = self.activePayload, current.id == payload.id else { return }
                    guard !self.isActionLocked else { return }
                    self.isActionLocked = true
                    current.action?()
                    self.dismiss()
                },
                onHoverChanged: { [weak self] hovering in
                    guard let self, self.activePayload?.id == payload.id else { return }
                    self.isHovered = hovering
                    if hovering {
                        self.cancelDismissTimer()
                    } else {
                        self.scheduleDismiss(after: resolvedDuration, payloadID: payload.id)
                    }
                }
            )
        )

        hostingView.layoutSubtreeIfNeeded()
        let fitting = hostingView.fittingSize
        let width = min(max(fitting.width, 160), 540)
        let height = max(fitting.height, 40)

        toastPanel.contentView = hostingView
        position(toastPanel, size: NSSize(width: width, height: height))

        let wasVisible = toastPanel.isVisible
        if !wasVisible {
            toastPanel.alphaValue = 0
            toastPanel.orderFrontRegardless()
        }

        let fadeDuration = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
            ? SnapCatTokens.Motion.reducedFadeDuration
            : 0.11

        NSAnimationContext.runAnimationGroup { context in
            context.duration = fadeDuration
            context.timingFunction = CAMediaTimingFunction(name: .easeOut)
            toastPanel.animator().alphaValue = 1
        }

        if !isHovered {
            scheduleDismiss(after: resolvedDuration, payloadID: payload.id)
        }
    }

    public func showSaved(
        message: String,
        fileURL: URL,
        onRevealInFinder: @escaping @MainActor (URL) -> Void
    ) {
        show(
            message: message,
            iconName: "checkmark.circle.fill",
            isError: false,
            actionTitle: "在 Finder 中显示",
            duration: 4.5,
            action: {
                onRevealInFinder(fileURL)
            }
        )
    }

    public func dismiss() {
        cancelDismissTimer()
        isHovered = false
        let closingID = activePayload?.id
        guard let toastPanel = panel, toastPanel.isVisible else {
            activePayload = nil
            return
        }

        let fadeDuration = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
            ? SnapCatTokens.Motion.reducedFadeDuration
            : 0.09

        NSAnimationContext.runAnimationGroup({ context in
            context.duration = fadeDuration
            context.timingFunction = CAMediaTimingFunction(name: .easeIn)
            toastPanel.animator().alphaValue = 0
        }, completionHandler: { [weak self] in
            Task { @MainActor in
                guard let self else { return }
                guard self.activePayload?.id == closingID else { return }
                toastPanel.orderOut(nil)
                self.activePayload = nil
            }
        })
    }

    // MARK: - Private

    private func ensurePanel() -> ToastPanel {
        if let existing = panel {
            return existing
        }
        let newPanel = ToastPanel(
            contentRect: NSRect(x: 0, y: 0, width: 240, height: 42),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        newPanel.isFloatingPanel = true
        newPanel.level = .statusBar
        newPanel.backgroundColor = .clear
        newPanel.isOpaque = false
        newPanel.hasShadow = true
        newPanel.hidesOnDeactivate = false
        newPanel.ignoresMouseEvents = false
        newPanel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
        panel = newPanel
        return newPanel
    }

    private func position(_ toastPanel: NSPanel, size: NSSize) {
        let mouseLocation = NSEvent.mouseLocation
        let screen = NSScreen.screens.first(where: { $0.frame.contains(mouseLocation) })
            ?? NSScreen.main
            ?? NSScreen.screens.first

        guard let visibleFrame = screen?.visibleFrame else {
            toastPanel.setContentSize(size)
            return
        }

        let originX = visibleFrame.midX - size.width / 2
        let originY = visibleFrame.minY + 54
        toastPanel.setFrame(
            NSRect(x: round(originX), y: round(originY), width: ceil(size.width), height: ceil(size.height)),
            display: true
        )
    }

    private func scheduleDismiss(after delay: TimeInterval, payloadID: UUID) {
        cancelDismissTimer()
        dismissTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(delay))
            guard !Task.isCancelled else { return }
            await MainActor.run {
                guard let self, self.activePayload?.id == payloadID, !self.isHovered else { return }
                self.dismiss()
            }
        }
    }

    private func cancelDismissTimer() {
        dismissTask?.cancel()
        dismissTask = nil
    }
}

private struct FeedbackToastView: View {
    let message: String
    let iconName: String?
    let isError: Bool
    let actionTitle: String?
    let onAction: () -> Void
    let onHoverChanged: (Bool) -> Void

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var isButtonHovered = false

    var body: some View {
        HStack(spacing: 10) {
            if let iconName {
                Image(systemName: iconName)
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(isError ? SnapCatTokens.warningText : SnapCatTokens.grantedIcon)
                    .accessibilityHidden(true)
            }

            Text(message)
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(SnapCatTokens.primaryInk)
                .lineLimit(2)
                .fixedSize(horizontal: true, vertical: false)

            if let actionTitle {
                Rectangle()
                    .fill(SnapCatTokens.hairline)
                    .frame(width: 1, height: 16)
                    .padding(.horizontal, 2)

                Button(action: onAction) {
                    Text(actionTitle)
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(SnapCatTokens.toolSelectedInk)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 4)
                        .background(
                            RoundedRectangle(cornerRadius: SnapCatTokens.Radius.button, style: .continuous)
                                .fill(isButtonHovered ? SnapCatTokens.toolSelectedSurface : Color.clear)
                        )
                }
                .buttonStyle(.plain)
                .onHover { hovering in
                    if reduceMotion {
                        isButtonHovered = hovering
                    } else {
                        withAnimation(.easeOut(duration: 0.12)) {
                            isButtonHovered = hovering
                        }
                    }
                }
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .background(
            Capsule(style: .continuous)
                .fill(SnapCatTokens.surface)
        )
        .overlay(
            Capsule(style: .continuous)
                .strokeBorder(SnapCatTokens.hairline, lineWidth: 1)
        )
        .onHover(perform: onHoverChanged)
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.updatesFrequently)
    }
}
