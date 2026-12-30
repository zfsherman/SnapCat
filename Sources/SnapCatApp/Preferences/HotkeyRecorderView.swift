import AppKit
import Carbon
import SnapCatCore
import SwiftUI

/// Tactile sculpted 46×43pt keycap hotkey recorder.
/// Recording lifecycle & local NSEvent monitoring are owned by `StatusBarController`
/// so monitors are always scoped to the popover window and cleanly torn down on
/// close, tab switch, back navigation, or window deactivation.
public struct HotkeyRecorderView: View {
    @Environment(\.popoverAppearance) private var palette
    public let title: String
    public let symbolName: String
    public let symbolColor: Color
    public let binding: HotkeyBinding
    public let isRecording: Bool
    public let errorMessage: String?
    public let onRecordingChanged: (Bool) -> Void
    public let onHoverOrFocusChanged: (Bool) -> Void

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
        .background(PopoverGroupSurface())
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
                        isPressed: isPressed && !palette.reduceMotion,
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

    @Environment(\.popoverAppearance) private var palette

    var body: some View {
        Text(symbol)
            .font(.system(size: fontSize, weight: .semibold))
            .foregroundStyle(palette.keyInk)
            .frame(width: keyWidth, height: 40)
            .background(PopoverControlSurface(radius: SnapCatTokens.Radius.keycap,
                                              lip: isPressed ? 1 : 3, key: true, active: isActive))
            .offset(y: isPressed ? 2 : 0)
            .frame(height: 43, alignment: .top)
            .animation(palette.reduceMotion ? nil : .easeOut(duration: 0.08), value: isPressed)
    }

    private var keyWidth: CGFloat {
        symbol.count > 2 ? 62 : 46
    }

    private var fontSize: CGFloat {
        symbol.count > 2 ? 12.5 : 18
    }
}
