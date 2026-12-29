import AppKit
import Carbon
import SnapCatCore
import SwiftUI

/// Tactile sculpted 46×43pt keycap hotkey recorder.
/// Recording lifecycle & local NSEvent monitoring are owned by `StatusBarController`
/// so monitors are always scoped to the popover window and cleanly torn down on
/// close, tab switch, back navigation, or window deactivation.
public struct HotkeyRecorderView: View {
    public let title: String
    public let symbolName: String
    public let symbolColor: Color
    public let binding: HotkeyBinding
    public let isRecording: Bool
    public let errorMessage: String?
    public let onRecordingChanged: (Bool) -> Void
    public let onHoverOrFocusChanged: (Bool) -> Void

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var isPressed = false
    @State private var isHovered = false
    @FocusState private var isFocused: Bool

    public init(
        title: String,
        symbolName: String,
        symbolColor: Color,
        binding: HotkeyBinding,
        isRecording: Bool,
        errorMessage: String?,
        onRecordingChanged: @escaping (Bool) -> Void,
        onHoverOrFocusChanged: @escaping (Bool) -> Void = { _ in }
    ) {
        self.title = title
        self.symbolName = symbolName
        self.symbolColor = symbolColor
        self.binding = binding
        self.isRecording = isRecording
        self.errorMessage = errorMessage
        self.onRecordingChanged = onRecordingChanged
        self.onHoverOrFocusChanged = onHoverOrFocusChanged
    }

    public var body: some View {
        VStack(spacing: 16) {
            HStack(spacing: 8) {
                Image(systemName: symbolName)
                    .font(.system(size: 20, weight: .regular))
                    .foregroundStyle(symbolColor)
                    .frame(width: 24, height: 24)
                    .accessibilityHidden(true)

                Text(title)
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(SnapCatTokens.primaryInk)
            }

            keycapButton

            if let errorMessage, !errorMessage.isEmpty {
                Text(errorMessage)
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(SnapCatTokens.warningText)
                    .multilineTextAlignment(.center)
                    .transition(.opacity)
            } else if isRecording {
                Text("按下组合键")
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(SnapCatTokens.toolSelectedInk)
                    .transition(.opacity)
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 20)
        .frame(maxWidth: .infinity, minHeight: 156, maxHeight: 156)
        .background(
            RoundedRectangle(cornerRadius: SnapCatTokens.Radius.group, style: .continuous)
                .fill(SnapCatTokens.groupSurface)
        )
        .overlay(
            RoundedRectangle(cornerRadius: SnapCatTokens.Radius.group, style: .continuous)
                .strokeBorder(SnapCatTokens.hairline, lineWidth: 1)
        )
        .onHover { hovering in
            isHovered = hovering
            onHoverOrFocusChanged(hovering || isFocused || isRecording)
        }
        .onChange(of: isFocused) { _, newValue in
            onHoverOrFocusChanged(isHovered || newValue || isRecording)
        }
        .onChange(of: isRecording) { _, recording in
            onHoverOrFocusChanged(isHovered || isFocused || recording)
        }
    }

    private var keycapButton: some View {
        Button {
            onRecordingChanged(!isRecording)
        } label: {
            HStack(spacing: 8) {
                ForEach(Array(binding.keycapSymbols.enumerated()), id: \.offset) { _, symbol in
                    SculptedLargeKeycap(
                        symbol: symbol,
                        isPressed: isPressed && !reduceMotion,
                        isActive: isRecording
                    )
                }
            }
            .padding(3)
            .background(
                RoundedRectangle(cornerRadius: SnapCatTokens.Radius.keycap + 3, style: .continuous)
                    .strokeBorder(
                        isRecording
                            ? SnapCatTokens.accentPrimary
                            : (isFocused ? SnapCatTokens.accentPrimary.opacity(0.75) : Color.clear),
                        lineWidth: 2
                    )
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(PressTrackingButtonStyle(isPressed: $isPressed))
        .focused($isFocused)
        .help(isRecording ? "按下组合键，Esc 取消" : "点击修改\(title)快捷键")
        .accessibilityLabel("\(title)快捷键，当前为 \(binding.displayString)")
        .accessibilityHint(isRecording ? "正在等待新的组合键，按 Escape 取消" : "点按录入新的快捷键")
    }

    /// Converts a keyDown `NSEvent` into a validated `HotkeyBinding` requiring at least one modifier.
    public static func binding(from event: NSEvent) -> HotkeyBinding? {
        let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        var modifiers: KeyModifiers = []
        if flags.contains(.command) { modifiers.insert(.command) }
        if flags.contains(.shift) { modifiers.insert(.shift) }
        if flags.contains(.option) { modifiers.insert(.option) }
        if flags.contains(.control) { modifiers.insert(.control) }
        guard !modifiers.isEmpty else {
            return nil
        }
        guard let display = displayKey(for: event) else {
            return nil
        }
        return HotkeyBinding(
            keyCode: UInt32(event.keyCode),
            modifiers: modifiers,
            keyDisplay: display
        )
    }

    private static func displayKey(for event: NSEvent) -> String? {
        switch Int(event.keyCode) {
        case kVK_Space: return "Space"
        case kVK_Return: return "↩"
        case kVK_Tab: return "⇥"
        case kVK_Delete: return "⌫"
        case kVK_ForwardDelete: return "⌦"
        case kVK_LeftArrow: return "←"
        case kVK_RightArrow: return "→"
        case kVK_UpArrow: return "↑"
        case kVK_DownArrow: return "↓"
        case kVK_F1: return "F1"
        case kVK_F2: return "F2"
        case kVK_F3: return "F3"
        case kVK_F4: return "F4"
        case kVK_F5: return "F5"
        case kVK_F6: return "F6"
        case kVK_F7: return "F7"
        case kVK_F8: return "F8"
        case kVK_F9: return "F9"
        case kVK_F10: return "F10"
        case kVK_F11: return "F11"
        case kVK_F12: return "F12"
        default:
            guard let chars = event.charactersIgnoringModifiers?.trimmingCharacters(in: .whitespacesAndNewlines),
                  !chars.isEmpty else {
                return nil
            }
            return chars.uppercased()
        }
    }
}

private struct PressTrackingButtonStyle: ButtonStyle {
    @Binding var isPressed: Bool

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .onChange(of: configuration.isPressed) { _, newValue in
                isPressed = newValue
            }
    }
}

private struct SculptedLargeKeycap: View {
    let symbol: String
    let isPressed: Bool
    let isActive: Bool

    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        let lipHeight: CGFloat = isPressed ? 1 : 3
        let yShift: CGFloat = isPressed ? 2 : 0

        ZStack {
            // 3pt bottom sculpted lip (shortens to 1pt when pressed)
            RoundedRectangle(cornerRadius: SnapCatTokens.Radius.keycap, style: .continuous)
                .fill(SnapCatTokens.keycapLip)
                .frame(width: keyWidth, height: 43)
                .offset(y: 0)

            // Raised keycap face
            RoundedRectangle(cornerRadius: SnapCatTokens.Radius.keycap, style: .continuous)
                .fill(isActive ? SnapCatTokens.toolSelectedSurface : SnapCatTokens.keycapTop)
                .frame(width: keyWidth, height: 43 - lipHeight)
                .overlay(
                    RoundedRectangle(cornerRadius: SnapCatTokens.Radius.keycap, style: .continuous)
                        .strokeBorder(
                            isActive ? SnapCatTokens.accentPrimary.opacity(0.45) : SnapCatTokens.controlBorder,
                            lineWidth: 1
                        )
                )
                .offset(y: -lipHeight / 2 + yShift / 2)

            Text(symbol)
                .font(.system(size: fontSize, weight: .semibold))
                .foregroundStyle(isActive ? SnapCatTokens.toolSelectedInk : SnapCatTokens.primaryInk)
                .offset(y: -lipHeight / 2 + yShift / 2)
        }
        .frame(width: keyWidth, height: 43)
        .shadow(
            color: Color.black.opacity(colorScheme == .dark ? 0.25 : 0.06),
            radius: isPressed ? 1 : 3,
            x: 0,
            y: isPressed ? 1 : 2
        )
    }

    private var keyWidth: CGFloat {
        symbol.count > 2 ? 62 : 46
    }

    private var fontSize: CGFloat {
        symbol.count > 2 ? 12.5 : 18
    }
}
