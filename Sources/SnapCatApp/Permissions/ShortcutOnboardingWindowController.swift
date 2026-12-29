import AppKit
import Carbon
import SnapCatCore
import SwiftUI

/// Single-instance 580×560 onboarding window displayed once after the very first
/// Screen Recording permission grant. Features a live 78-key Magic Keyboard view,
/// interactive shortcut highlight groups, and immediate hotkey/Escape completion.
@MainActor
public final class ShortcutOnboardingWindowController {
    private final class OnboardingWindow: NSWindow {
        override var canBecomeKey: Bool { true }
        override var canBecomeMain: Bool { true }
    }

    private var window: OnboardingWindow?
    private var stateModel: OnboardingStateModel?
    private var keyDownMonitor: Any?
    private var keyUpMonitor: Any?
    private var flagsMonitor: Any?
    private var resignKeyObserver: NSObjectProtocol?
    private var completionHandler: (@MainActor (ShortcutOnboardingOutcome) -> Void)?
    private var screenshotHotkey: HotkeyBinding = .defaultScreenshot
    private var recordingHotkey: HotkeyBinding = .defaultRecording
    private var presentationGeneration: UInt64 = 0

    public var isPresented: Bool {
        window?.isVisible == true
    }

    public init() {}

    public func present(
        screenshotHotkey: HotkeyBinding,
        recordingHotkey: HotkeyBinding,
        onComplete: @escaping @MainActor (ShortcutOnboardingOutcome) -> Void
    ) {
        isFinishing = false
        presentationGeneration &+= 1
        self.screenshotHotkey = screenshotHotkey
        self.recordingHotkey = recordingHotkey
        self.completionHandler = onComplete

        if let existing = window, let model = stateModel {
            model.screenshotHotkey = screenshotHotkey
            model.recordingHotkey = recordingHotkey
            model.hoveredGroup = nil
            model.lockedGroup = nil
            model.pressedKeyCodes.removeAll()
            model.pressedModifiers = []
            existing.alphaValue = 1
            centerOnActiveScreen(existing)
            existing.makeKeyAndOrderFront(nil)
            NSApplication.shared.activate(ignoringOtherApps: true)
            installEventMonitors(for: existing)
            return
        }

        let model = OnboardingStateModel(
            screenshotHotkey: screenshotHotkey,
            recordingHotkey: recordingHotkey
        )
        self.stateModel = model

        let contentView = ShortcutOnboardingView(
            model: model,
            onClose: { [weak self] in
                self?.finish(outcome: .cancelled)
            },
            onGetStarted: { [weak self] in
                self?.finish(outcome: .resumePending)
            }
        )

        let hostingView = NSHostingView(rootView: contentView)
        let newWindow = OnboardingWindow(
            contentRect: NSRect(x: 0, y: 0, width: 580, height: 560),
            styleMask: [.borderless, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )
        newWindow.isOpaque = false
        newWindow.backgroundColor = .clear
        newWindow.hasShadow = true
        newWindow.isMovableByWindowBackground = true
        newWindow.level = .floating
        newWindow.contentView = hostingView
        newWindow.collectionBehavior = [.moveToActiveSpace]

        centerOnActiveScreen(newWindow)
        self.window = newWindow

        newWindow.alphaValue = 0
        newWindow.makeKeyAndOrderFront(nil)
        NSApplication.shared.activate(ignoringOtherApps: true)

        let fadeDuration = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
            ? SnapCatTokens.Motion.reducedFadeDuration
            : 0.16

        NSAnimationContext.runAnimationGroup { context in
            context.duration = fadeDuration
            context.timingFunction = CAMediaTimingFunction(name: .easeOut)
            newWindow.animator().alphaValue = 1
        }

        installEventMonitors(for: newWindow)
    }

    private var isFinishing = false

    public func dismiss() {
        isFinishing = false
        presentationGeneration &+= 1
        removeEventMonitors()
        completionHandler = nil
        stateModel?.pressedKeyCodes.removeAll()
        stateModel?.pressedModifiers = []
        window?.orderOut(nil)
        window?.alphaValue = 1
    }

    private func finish(outcome: ShortcutOnboardingOutcome) {
        guard !isFinishing else { return }
        isFinishing = true
        presentationGeneration &+= 1
        let closingGeneration = presentationGeneration
        removeEventMonitors()
        let handler = completionHandler
        completionHandler = nil

        guard let win = window else {
            isFinishing = false
            handler?(outcome)
            return
        }

        let fadeDuration = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
            ? SnapCatTokens.Motion.reducedFadeDuration
            : 0.12

        NSAnimationContext.runAnimationGroup({ context in
            context.duration = fadeDuration
            context.timingFunction = CAMediaTimingFunction(name: .easeIn)
            win.animator().alphaValue = 0
        }, completionHandler: { [weak self] in
            Task { @MainActor in
                guard let self, self.presentationGeneration == closingGeneration else {
                    return
                }
                self.isFinishing = false
                win.orderOut(nil)
                win.alphaValue = 1
                self.stateModel?.pressedKeyCodes.removeAll()
                self.stateModel?.pressedModifiers = []
                handler?(outcome)
            }
        })
    }

    private func centerOnActiveScreen(_ win: NSWindow) {
        let mouseLocation = NSEvent.mouseLocation
        let screen = NSScreen.screens.first(where: { $0.frame.contains(mouseLocation) })
            ?? NSScreen.main
            ?? NSScreen.screens.first
        guard let visible = screen?.visibleFrame else {
            win.center()
            return
        }
        let originX = visible.midX - win.frame.width / 2
        let originY = visible.midY - win.frame.height / 2 + 12
        win.setFrameOrigin(NSPoint(x: round(originX), y: round(originY)))
    }

    private func installEventMonitors(for targetWindow: NSWindow) {
        removeEventMonitors()

        resignKeyObserver = NotificationCenter.default.addObserver(
            forName: NSWindow.didResignKeyNotification,
            object: targetWindow,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor in
                self?.stateModel?.pressedKeyCodes.removeAll()
                self?.stateModel?.pressedModifiers = []
            }
        }

        keyDownMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard let self, self.isPresented, event.window === self.window else { return event }

            if event.keyCode == UInt16(kVK_Escape) {
                self.finish(outcome: .cancelled)
                return nil
            }

            let pressedMods = Self.keyModifiers(from: event.modifierFlags)
            self.stateModel?.pressedKeyCodes.insert(event.keyCode)
            self.stateModel?.pressedModifiers = pressedMods

            if self.matches(event: event, modifiers: pressedMods, binding: self.screenshotHotkey) {
                self.finish(outcome: .capture(.screenshot))
                return nil
            }
            if self.matches(event: event, modifiers: pressedMods, binding: self.recordingHotkey) {
                self.finish(outcome: .capture(.recording))
                return nil
            }
            return event
        }

        keyUpMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyUp) { [weak self] event in
            guard let self, event.window === self.window else { return event }
            self.stateModel?.pressedKeyCodes.remove(event.keyCode)
            return event
        }

        flagsMonitor = NSEvent.addLocalMonitorForEvents(matching: .flagsChanged) { [weak self] event in
            guard let self, event.window === self.window else { return event }
            self.stateModel?.pressedModifiers = Self.keyModifiers(from: event.modifierFlags)
            return event
        }
    }

    private func removeEventMonitors() {
        if let m = keyDownMonitor { NSEvent.removeMonitor(m); keyDownMonitor = nil }
        if let m = keyUpMonitor { NSEvent.removeMonitor(m); keyUpMonitor = nil }
        if let m = flagsMonitor { NSEvent.removeMonitor(m); flagsMonitor = nil }
        if let obs = resignKeyObserver { NotificationCenter.default.removeObserver(obs); resignKeyObserver = nil }
    }

    private func matches(event: NSEvent, modifiers: KeyModifiers, binding: HotkeyBinding) -> Bool {
        UInt32(event.keyCode) == binding.keyCode && modifiers == binding.modifiers
    }

    private static func keyModifiers(from flags: NSEvent.ModifierFlags) -> KeyModifiers {
        let clean = flags.intersection(.deviceIndependentFlagsMask)
        var mods: KeyModifiers = []
        if clean.contains(.command) { mods.insert(.command) }
        if clean.contains(.shift) { mods.insert(.shift) }
        if clean.contains(.option) { mods.insert(.option) }
        if clean.contains(.control) { mods.insert(.control) }
        return mods
    }
}

@MainActor
@Observable
private final class OnboardingStateModel {
    var screenshotHotkey: HotkeyBinding
    var recordingHotkey: HotkeyBinding
    var hoveredGroup: CaptureKind?
    var lockedGroup: CaptureKind?
    var pressedKeyCodes: Set<UInt16> = []
    var pressedModifiers: KeyModifiers = []

    init(screenshotHotkey: HotkeyBinding, recordingHotkey: HotkeyBinding) {
        self.screenshotHotkey = screenshotHotkey
        self.recordingHotkey = recordingHotkey
    }

    var effectiveFocusedGroup: CaptureKind? {
        hoveredGroup ?? lockedGroup
    }
}

private struct ShortcutOnboardingView: View {
    @Bindable var model: OnboardingStateModel
    let onClose: () -> Void
    let onGetStarted: () -> Void

    @Environment(\.colorScheme) private var colorScheme
    @State private var isCloseHovered = false
    @FocusState private var focusedChip: CaptureKind?

    private var screenshotTextColor: Color {
        colorScheme == .dark
            ? Color(red: 0x66 / 255.0, green: 0xAD / 255.0, blue: 0xFF / 255.0)
            : Color(red: 0x18 / 255.0, green: 0x68 / 255.0, blue: 0xDB / 255.0)
    }

    private var recordingTextColor: Color {
        colorScheme == .dark
            ? Color(red: 0xFF / 255.0, green: 0x81 / 255.0, blue: 0x81 / 255.0)
            : Color(red: 0xDC / 255.0, green: 0x26 / 255.0, blue: 0x26 / 255.0)
    }

    var body: some View {
        VStack(spacing: 0) {
            // Top 346pt: atmospheric soft gradient backdrop + centered Magic Keyboard
            ZStack {
                topAtmosphericGradient

                // Standard top-left red close button (24×24 hit target)
                VStack {
                    HStack {
                        Button(action: onClose) {
                            ZStack {
                                Circle()
                                    .fill(Color(red: 1.0, green: 0.37, blue: 0.34))
                                    .frame(width: 12, height: 12)
                                if isCloseHovered {
                                    Image(systemName: "xmark")
                                        .font(.system(size: 7.5, weight: .bold))
                                        .foregroundStyle(Color.black.opacity(0.62))
                                }
                            }
                            .frame(width: 24, height: 24)
                            .contentShape(Circle())
                        }
                        .buttonStyle(.plain)
                        .onHover { isCloseHovered = $0 }
                        .help("关闭")
                        .accessibilityLabel("关闭快捷键引导窗口")

                        Spacer()
                    }
                    .padding(.leading, 12)
                    .padding(.top, 12)

                    Spacer()
                }

                MagicKeyboardView(
                    screenshotHotkey: model.screenshotHotkey,
                    recordingHotkey: model.recordingHotkey,
                    focusedGroup: model.effectiveFocusedGroup,
                    pressedKeyCodes: model.pressedKeyCodes,
                    pressedModifiers: model.pressedModifiers
                )
                .offset(y: 4)
            }
            .frame(height: 346)
            .clipped()

            // Bottom 214pt: pure opaque surface with interactive shortcut headline
            ZStack {
                SnapCatTokens.surface

                VStack(spacing: 12) {
                    Spacer(minLength: 10)

                    HStack(spacing: 0) {
                        Text("按 ")
                            .font(.system(size: 22, weight: .semibold))
                            .foregroundStyle(SnapCatTokens.primaryInk)

                        shortcutChip(
                            binding: model.screenshotHotkey,
                            color: screenshotTextColor,
                            group: .screenshot,
                            label: "截图快捷键 \(model.screenshotHotkey.displayString)"
                        )

                        Text(" 截图，按 ")
                            .font(.system(size: 22, weight: .semibold))
                            .foregroundStyle(SnapCatTokens.primaryInk)

                        shortcutChip(
                            binding: model.recordingHotkey,
                            color: recordingTextColor,
                            group: .recording,
                            label: "录屏快捷键 \(model.recordingHotkey.displayString)"
                        )

                        Text(" 录屏")
                            .font(.system(size: 22, weight: .semibold))
                            .foregroundStyle(SnapCatTokens.primaryInk)
                    }

                    Text("可随时在偏好设置中修改快捷键。")
                        .font(.system(size: 13))
                        .foregroundStyle(SnapCatTokens.secondaryInk)

                    Spacer(minLength: 0)

                    HStack {
                        Spacer()
                        Button(action: onGetStarted) {
                            Text("开始使用")
                                .font(.system(size: 13.5, weight: .medium))
                                .foregroundStyle(Color.white)
                                .padding(.horizontal, 20)
                                .padding(.vertical, 8)
                                .background(
                                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                                        .fill(SnapCatTokens.accentPrimary)
                                )
                        }
                        .buttonStyle(.plain)
                        .keyboardShortcut(.defaultAction)
                    }
                    .padding(.horizontal, 24)
                    .padding(.bottom, 22)
                }
            }
            .frame(height: 214)
        }
        .frame(width: 580, height: 560)
        .clipShape(RoundedRectangle(cornerRadius: SnapCatTokens.Radius.trackerBanner, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: SnapCatTokens.Radius.trackerBanner, style: .continuous)
                .strokeBorder(
                    colorScheme == .dark ? Color.white.opacity(0.14) : Color.black.opacity(0.08),
                    lineWidth: 1
                )
        )
    }

    private func shortcutChip(
        binding: HotkeyBinding,
        color: Color,
        group: CaptureKind,
        label: String
    ) -> some View {
        let isFocused = (model.effectiveFocusedGroup == group)
        return Button {
            model.lockedGroup = (model.lockedGroup == group) ? nil : group
        } label: {
            Text(binding.keycapSymbols.joined(separator: " "))
                .font(.system(size: 21, weight: .bold))
                .foregroundStyle(color)
                .padding(.horizontal, 6)
                .padding(.vertical, 2)
                .background(
                    RoundedRectangle(cornerRadius: 7, style: .continuous)
                        .fill(isFocused ? color.opacity(colorScheme == .dark ? 0.16 : 0.10) : Color.clear)
                )
        }
        .buttonStyle(.plain)
        .focused($focusedChip, equals: group)
        .onChange(of: focusedChip) { _, newValue in
            model.hoveredGroup = newValue
        }
        .onHover { hovering in
            if hovering {
                model.hoveredGroup = group
            } else if model.hoveredGroup == group && focusedChip != group {
                model.hoveredGroup = nil
            }
        }
        .help("点击锁定高亮此组快捷键")
        .accessibilityLabel(label)
    }

    private var topAtmosphericGradient: some View {
        Group {
            if colorScheme == .dark {
                LinearGradient(
                    colors: [
                        Color(red: 0.08, green: 0.12, blue: 0.24),
                        Color(red: 0.14, green: 0.15, blue: 0.27),
                        Color(red: 0.36, green: 0.26, blue: 0.30),
                        Color(red: 0.68, green: 0.49, blue: 0.45)
                    ],
                    startPoint: .top,
                    endPoint: .bottom
                )
            } else {
                LinearGradient(
                    colors: [
                        Color(red: 0.63, green: 0.77, blue: 0.93),
                        Color(red: 0.80, green: 0.84, blue: 0.90),
                        Color(red: 0.95, green: 0.85, blue: 0.76),
                        Color(red: 0.95, green: 0.74, blue: 0.56)
                    ],
                    startPoint: .top,
                    endPoint: .bottom
                )
            }
        }
    }
}
