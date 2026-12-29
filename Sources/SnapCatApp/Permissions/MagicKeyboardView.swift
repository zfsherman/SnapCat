import AppKit
import Carbon
import SnapCatCore
import SwiftUI

/// Precision 78-key US ANSI 15u Apple Magic Keyboard top-down vector view.
/// Dynamically highlights screenshot & recording hotkeys with collision handling,
/// homing bars on F/J (inverted white when lit), and tactile press feedback.
public struct MagicKeyboardView: View {
    public let screenshotHotkey: HotkeyBinding
    public let recordingHotkey: HotkeyBinding
    public var focusedGroup: CaptureKind?
    public var pressedKeyCodes: Set<UInt16>
    public var pressedModifiers: KeyModifiers

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    public init(
        screenshotHotkey: HotkeyBinding,
        recordingHotkey: HotkeyBinding,
        focusedGroup: CaptureKind? = nil,
        pressedKeyCodes: Set<UInt16> = [],
        pressedModifiers: KeyModifiers = []
    ) {
        self.screenshotHotkey = screenshotHotkey
        self.recordingHotkey = recordingHotkey
        self.focusedGroup = focusedGroup
        self.pressedKeyCodes = pressedKeyCodes
        self.pressedModifiers = pressedModifiers
    }

    private enum KeyRole {
        case none
        case sharedModifier
        case screenshotAccent
        case recordingAccent
    }

    private enum KeyAlignment {
        case center
        case leading
        case trailing
    }

    private enum KeyGlyph: Hashable {
        case single(String, size: CGFloat = 10.5, weight: Font.Weight = .regular)
        case dual(top: String, bottom: String)
        case function(symbol: String, label: String)
        case cornerModifier(symbol: String, label: String, leading: Bool)
        case arrow(rotation: Double)
        case touchID
        case space
    }

    private struct KeySpec: Identifiable {
        let id: String
        let width: CGFloat
        let height: CGFloat
        let keyCode: UInt32?
        let modifier: KeyModifiers?
        let glyph: KeyGlyph
        let alignment: KeyAlignment
        let hasHomingBar: Bool

        init(
            id: String,
            width: CGFloat = 30,
            height: CGFloat = 30,
            keyCode: UInt32? = nil,
            modifier: KeyModifiers? = nil,
            glyph: KeyGlyph,
            alignment: KeyAlignment = .center,
            hasHomingBar: Bool = false
        ) {
            self.id = id
            self.width = width
            self.height = height
            self.keyCode = keyCode
            self.modifier = modifier
            self.glyph = glyph
            self.alignment = alignment
            self.hasHomingBar = hasHomingBar
        }
    }

    // DESIGN.md ANSI 15u geometry constants (520 × 214 total, 7pt inner bezel, 4pt key gap)
    private let chassisWidth: CGFloat = 520
    private let chassisHeight: CGFloat = 214
    private let keyGap: CGFloat = 4
    private let horizontalInset: CGFloat = 7
    private let verticalInset: CGFloat = 7

    private var primaryKeysCollide: Bool {
        screenshotHotkey.keyCode == recordingHotkey.keyCode
    }

    private var showScreenshotGroup: Bool {
        switch focusedGroup {
        case .screenshot: return true
        case .recording: return false
        case nil: return true
        }
    }

    private var showRecordingGroup: Bool {
        switch focusedGroup {
        case .screenshot: return false
        case .recording: return true
        case nil: return !primaryKeysCollide
        }
    }

    public var body: some View {
        VStack(spacing: keyGap) {
            rowView(Self.functionRow)
            rowView(Self.numberRow)
            rowView(Self.qRow)
            rowView(Self.aRow)
            rowView(Self.zRow)
            bottomRowView
        }
        .padding(.horizontal, horizontalInset)
        .padding(.vertical, verticalInset)
        .frame(width: chassisWidth, height: chassisHeight)
        .background(chassisBackground)
        .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .strokeBorder(
                    LinearGradient(
                        colors: [Color.white.opacity(0.85), Color.black.opacity(0.18)],
                        startPoint: .top,
                        endPoint: .bottom
                    ),
                    lineWidth: 1
                )
        )
        .shadow(
            color: Color.black.opacity(colorScheme == .dark ? 0.42 : 0.18),
            radius: 14,
            x: 0,
            y: 8
        )
        .shadow(
            color: Color.black.opacity(colorScheme == .dark ? 0.25 : 0.08),
            radius: 2,
            x: 0,
            y: 1
        )
        .accessibilityHidden(true)
    }

    private var chassisBackground: some View {
        LinearGradient(
            colors: [
                Color(red: 0.94, green: 0.945, blue: 0.955),
                Color(red: 0.87, green: 0.88, blue: 0.90),
                Color(red: 0.82, green: 0.835, blue: 0.86)
            ],
            startPoint: .top,
            endPoint: .bottom
        )
    }

    private func rowView(_ keys: [KeySpec]) -> some View {
        HStack(spacing: keyGap) {
            ForEach(keys) { key in
                keyCapView(key)
            }
        }
    }

    private var bottomRowView: some View {
        HStack(spacing: keyGap) {
            ForEach(Self.bottomLeftKeys) { key in
                keyCapView(key)
            }
            // Inverted-T arrow cluster: 3 columns × 27.71, outer height 14, vertical gap 2
            HStack(spacing: keyGap) {
                VStack(spacing: 0) {
                    Spacer(minLength: 0)
                    keyCapView(Self.arrowLeft)
                }
                .frame(width: 27.71, height: 30)

                VStack(spacing: 2) {
                    keyCapView(Self.arrowUp)
                    keyCapView(Self.arrowDown)
                }
                .frame(width: 27.71, height: 30)

                VStack(spacing: 0) {
                    Spacer(minLength: 0)
                    keyCapView(Self.arrowRight)
                }
                .frame(width: 27.71, height: 30)
            }
        }
    }

    private func role(for key: KeySpec) -> KeyRole {
        if let mod = key.modifier {
            // Highlight left-side modifier keys when mapped (matches Apple reference shot)
            guard key.id.hasSuffix("-left") else { return .none }
            let inShot = showScreenshotGroup && screenshotHotkey.modifiers.contains(mod)
            let inRec = showRecordingGroup && recordingHotkey.modifiers.contains(mod)
            let isSingleGroupDisplay = !(showScreenshotGroup && showRecordingGroup)
            if isSingleGroupDisplay {
                // Single-group mode (explicit focus or same-primary-key default):
                // keep active modifiers neutral dark graphite, highlighting only the primary key.
                return (inShot || inRec) ? .sharedModifier : .none
            }
            if inShot && inRec { return .sharedModifier }
            if inShot { return .screenshotAccent }
            if inRec { return .recordingAccent }
            return .none
        }

        if let code = key.keyCode {
            let inShot = showScreenshotGroup && screenshotHotkey.keyCode == code
            let inRec = showRecordingGroup && recordingHotkey.keyCode == code
            if inShot { return .screenshotAccent }
            if inRec { return .recordingAccent }
        }
        return .none
    }

    private func isPressed(_ key: KeySpec) -> Bool {
        if let mod = key.modifier, key.id.hasSuffix("-left"), pressedModifiers.contains(mod) {
            return true
        }
        if let code = key.keyCode, pressedKeyCodes.contains(UInt16(code)) {
            return true
        }
        return false
    }

    private func fillStyle(for role: KeyRole) -> Color {
        switch role {
        case .none:
            return Color.white
        case .sharedModifier:
            return Color(red: 0x35 / 255.0, green: 0x42 / 255.0, blue: 0x57 / 255.0)
        case .screenshotAccent:
            return colorScheme == .dark
                ? Color(red: 0x25 / 255.0, green: 0x63 / 255.0, blue: 0xEB / 255.0)
                : Color(red: 0x18 / 255.0, green: 0x68 / 255.0, blue: 0xDB / 255.0)
        case .recordingAccent:
            return Color(red: 0xDC / 255.0, green: 0x26 / 255.0, blue: 0x26 / 255.0)
        }
    }

    private func lipColor(for role: KeyRole) -> Color {
        switch role {
        case .none:
            return Color(red: 0.72, green: 0.74, blue: 0.78)
        case .sharedModifier:
            return Color(red: 0x20 / 255.0, green: 0x28 / 255.0, blue: 0x36 / 255.0)
        case .screenshotAccent:
            return Color(red: 0x0F / 255.0, green: 0x43 / 255.0, blue: 0x99 / 255.0)
        case .recordingAccent:
            return Color(red: 0x99 / 255.0, green: 0x1B / 255.0, blue: 0x1B / 255.0)
        }
    }

    private func inkColor(for role: KeyRole) -> Color {
        role == .none
            ? Color(red: 0.14, green: 0.17, blue: 0.22)
            : Color.white
    }

    private func keyCapView(_ key: KeySpec) -> some View {
        let keyRole = role(for: key)
        let pressed = isPressed(key)
        let isLit = keyRole != .none
        let cornerRadius: CGFloat = key.height < 20 ? 3.5 : 5
        let ink = inkColor(for: keyRole)
        let yOffset: CGFloat = (pressed && !reduceMotion) ? 1.0 : 0.0

        return ZStack {
            // Key bottom lip
            RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                .fill(lipColor(for: keyRole))
                .offset(y: pressed ? 0.5 : 1.5)

            // Key top cap
            RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                .fill(fillStyle(for: keyRole))
                .overlay(
                    RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                        .strokeBorder(
                            isLit ? Color.white.opacity(0.16) : Color.black.opacity(0.12),
                            lineWidth: 0.7
                        )
                )

            // Glyph content
            keyGlyphContent(key, ink: ink, isLit: isLit)

            // Homing tactile bar on F and J (8 × 1.2pt, 4pt above bottom edge; inverted white when lit!)
            if key.hasHomingBar {
                VStack {
                    Spacer(minLength: 0)
                    RoundedRectangle(cornerRadius: 0.6, style: .continuous)
                        .fill(
                            isLit
                                ? Color.white.opacity(0.6)
                                : Color(red: 0xA2 / 255.0, green: 0xA6 / 255.0, blue: 0xAD / 255.0)
                        )
                        .frame(width: 8, height: 1.2)
                        .padding(.bottom, 4)
                }
            }
        }
        .frame(width: key.width, height: key.height)
        .offset(y: yOffset)
        .animation(reduceMotion ? nil : .easeOut(duration: 0.09), value: pressed)
    }

    @ViewBuilder
    private func keyGlyphContent(_ key: KeySpec, ink: Color, isLit: Bool) -> some View {
        switch key.glyph {
        case .single(let text, let size, let weight):
            switch key.alignment {
            case .center:
                Text(text)
                    .font(.system(size: size, weight: isLit ? .semibold : weight))
                    .foregroundStyle(ink)
            case .leading:
                VStack {
                    Spacer(minLength: 0)
                    HStack {
                        Text(text)
                            .font(.system(size: size, weight: isLit ? .semibold : weight))
                            .foregroundStyle(ink)
                            .padding(.leading, 5)
                            .padding(.bottom, 4)
                        Spacer(minLength: 0)
                    }
                }
            case .trailing:
                VStack {
                    Spacer(minLength: 0)
                    HStack {
                        Spacer(minLength: 0)
                        Text(text)
                            .font(.system(size: size, weight: isLit ? .semibold : weight))
                            .foregroundStyle(ink)
                            .padding(.trailing, 5)
                            .padding(.bottom, 4)
                    }
                }
            }

        case .dual(let top, let bottom):
            VStack(spacing: 1) {
                Text(top)
                    .font(.system(size: 7.5, weight: .regular))
                Text(bottom)
                    .font(.system(size: 8.5, weight: isLit ? .semibold : .regular))
            }
            .foregroundStyle(ink)

        case .function(let symbol, let label):
            VStack(spacing: 2) {
                Image(systemName: symbol)
                    .font(.system(size: 7.5, weight: .regular))
                Text(label)
                    .font(.system(size: 6.2, weight: .regular))
            }
            .foregroundStyle(ink.opacity(0.86))

        case .cornerModifier(let symbol, let label, let leading):
            VStack(spacing: 0) {
                HStack {
                    if !leading { Spacer(minLength: 0) }
                    Image(systemName: symbol)
                        .font(.system(size: 7.5, weight: isLit ? .semibold : .regular))
                    if leading { Spacer(minLength: 0) }
                }
                .padding(.horizontal, 4)
                .padding(.top, 3.5)

                Spacer(minLength: 0)

                HStack {
                    if !leading { Spacer(minLength: 0) }
                    Text(label)
                        .font(.system(size: 6.4, weight: isLit ? .semibold : .regular))
                        .lineLimit(1)
                    if leading { Spacer(minLength: 0) }
                }
                .padding(.horizontal, 3.5)
                .padding(.bottom, 3)
            }
            .foregroundStyle(ink)

        case .arrow(let rotation):
            Image(systemName: "triangle.fill")
                .font(.system(size: 4.8))
                .foregroundStyle(ink.opacity(0.82))
                .rotationEffect(.degrees(rotation))

        case .touchID:
            ZStack {
                Circle()
                    .fill(Color(red: 0.96, green: 0.965, blue: 0.975))
                    .frame(width: 22, height: 22)
                Circle()
                    .strokeBorder(Color.black.opacity(0.22), lineWidth: 0.9)
                    .frame(width: 22, height: 22)
            }

        case .space:
            EmptyView()
        }
    }

    // MARK: - ANSI 15u Key Rows (Exact DESIGN.md widths)

    private static let functionRow: [KeySpec] = [
        KeySpec(id: "esc", width: 47, keyCode: UInt32(kVK_Escape), glyph: .single("esc", size: 8), alignment: .leading),
        KeySpec(id: "f1", width: 31.42, keyCode: UInt32(kVK_F1), glyph: .function(symbol: "sun.min", label: "F1")),
        KeySpec(id: "f2", width: 31.42, keyCode: UInt32(kVK_F2), glyph: .function(symbol: "sun.max", label: "F2")),
        KeySpec(id: "f3", width: 31.42, keyCode: UInt32(kVK_F3), glyph: .function(symbol: "rectangle.3.group", label: "F3")),
        KeySpec(id: "f4", width: 31.42, keyCode: UInt32(kVK_F4), glyph: .function(symbol: "magnifyingglass", label: "F4")),
        KeySpec(id: "f5", width: 31.42, keyCode: UInt32(kVK_F5), glyph: .function(symbol: "mic", label: "F5")),
        KeySpec(id: "f6", width: 31.42, keyCode: UInt32(kVK_F6), glyph: .function(symbol: "moon", label: "F6")),
        KeySpec(id: "f7", width: 31.42, keyCode: UInt32(kVK_F7), glyph: .function(symbol: "backward.fill", label: "F7")),
        KeySpec(id: "f8", width: 31.42, keyCode: UInt32(kVK_F8), glyph: .function(symbol: "playpause.fill", label: "F8")),
        KeySpec(id: "f9", width: 31.42, keyCode: UInt32(kVK_F9), glyph: .function(symbol: "forward.fill", label: "F9")),
        KeySpec(id: "f10", width: 31.42, keyCode: UInt32(kVK_F10), glyph: .function(symbol: "speaker.slash.fill", label: "F10")),
        KeySpec(id: "f11", width: 31.42, keyCode: UInt32(kVK_F11), glyph: .function(symbol: "speaker.wave.1.fill", label: "F11")),
        KeySpec(id: "f12", width: 31.42, keyCode: UInt32(kVK_F12), glyph: .function(symbol: "speaker.wave.3.fill", label: "F12")),
        KeySpec(id: "touchid", width: 30, glyph: .touchID)
    ]

    private static let numberRow: [KeySpec] = [
        KeySpec(id: "grave", keyCode: UInt32(kVK_ANSI_Grave), glyph: .dual(top: "~", bottom: "`")),
        KeySpec(id: "1", keyCode: UInt32(kVK_ANSI_1), glyph: .dual(top: "!", bottom: "1")),
        KeySpec(id: "2", keyCode: UInt32(kVK_ANSI_2), glyph: .dual(top: "@", bottom: "2")),
        KeySpec(id: "3", keyCode: UInt32(kVK_ANSI_3), glyph: .dual(top: "#", bottom: "3")),
        KeySpec(id: "4", keyCode: UInt32(kVK_ANSI_4), glyph: .dual(top: "$", bottom: "4")),
        KeySpec(id: "5", keyCode: UInt32(kVK_ANSI_5), glyph: .dual(top: "%", bottom: "5")),
        KeySpec(id: "6", keyCode: UInt32(kVK_ANSI_6), glyph: .dual(top: "^", bottom: "6")),
        KeySpec(id: "7", keyCode: UInt32(kVK_ANSI_7), glyph: .dual(top: "&", bottom: "7")),
        KeySpec(id: "8", keyCode: UInt32(kVK_ANSI_8), glyph: .dual(top: "*", bottom: "8")),
        KeySpec(id: "9", keyCode: UInt32(kVK_ANSI_9), glyph: .dual(top: "(", bottom: "9")),
        KeySpec(id: "0", keyCode: UInt32(kVK_ANSI_0), glyph: .dual(top: ")", bottom: "0")),
        KeySpec(id: "minus", keyCode: UInt32(kVK_ANSI_Minus), glyph: .dual(top: "_", bottom: "-")),
        KeySpec(id: "equal", keyCode: UInt32(kVK_ANSI_Equal), glyph: .dual(top: "+", bottom: "=")),
        KeySpec(id: "delete", width: 64, keyCode: UInt32(kVK_Delete), glyph: .single("delete", size: 7.5), alignment: .trailing)
    ]

    private static let qRow: [KeySpec] = [
        KeySpec(id: "tab", width: 47, keyCode: UInt32(kVK_Tab), glyph: .single("tab", size: 8), alignment: .leading),
        KeySpec(id: "q", keyCode: UInt32(kVK_ANSI_Q), glyph: .single("Q")),
        KeySpec(id: "w", keyCode: UInt32(kVK_ANSI_W), glyph: .single("W")),
        KeySpec(id: "e", keyCode: UInt32(kVK_ANSI_E), glyph: .single("E")),
        KeySpec(id: "r", keyCode: UInt32(kVK_ANSI_R), glyph: .single("R")),
        KeySpec(id: "t", keyCode: UInt32(kVK_ANSI_T), glyph: .single("T")),
        KeySpec(id: "y", keyCode: UInt32(kVK_ANSI_Y), glyph: .single("Y")),
        KeySpec(id: "u", keyCode: UInt32(kVK_ANSI_U), glyph: .single("U")),
        KeySpec(id: "i", keyCode: UInt32(kVK_ANSI_I), glyph: .single("I")),
        KeySpec(id: "o", keyCode: UInt32(kVK_ANSI_O), glyph: .single("O")),
        KeySpec(id: "p", keyCode: UInt32(kVK_ANSI_P), glyph: .single("P")),
        KeySpec(id: "lbracket", keyCode: UInt32(kVK_ANSI_LeftBracket), glyph: .dual(top: "{", bottom: "[")),
        KeySpec(id: "rbracket", keyCode: UInt32(kVK_ANSI_RightBracket), glyph: .dual(top: "}", bottom: "]")),
        KeySpec(id: "backslash", width: 47, keyCode: UInt32(kVK_ANSI_Backslash), glyph: .dual(top: "|", bottom: "\\"))
    ]

    private static let aRow: [KeySpec] = [
        KeySpec(id: "caps", width: 55.5, keyCode: UInt32(kVK_CapsLock), glyph: .single("caps lock", size: 7.3), alignment: .leading),
        KeySpec(id: "a", keyCode: UInt32(kVK_ANSI_A), glyph: .single("A")),
        KeySpec(id: "s", keyCode: UInt32(kVK_ANSI_S), glyph: .single("S")),
        KeySpec(id: "d", keyCode: UInt32(kVK_ANSI_D), glyph: .single("D")),
        KeySpec(id: "f", keyCode: UInt32(kVK_ANSI_F), glyph: .single("F"), hasHomingBar: true),
        KeySpec(id: "g", keyCode: UInt32(kVK_ANSI_G), glyph: .single("G")),
        KeySpec(id: "h", keyCode: UInt32(kVK_ANSI_H), glyph: .single("H")),
        KeySpec(id: "j", keyCode: UInt32(kVK_ANSI_J), glyph: .single("J"), hasHomingBar: true),
        KeySpec(id: "k", keyCode: UInt32(kVK_ANSI_K), glyph: .single("K")),
        KeySpec(id: "l", keyCode: UInt32(kVK_ANSI_L), glyph: .single("L")),
        KeySpec(id: "semicolon", keyCode: UInt32(kVK_ANSI_Semicolon), glyph: .dual(top: ":", bottom: ";")),
        KeySpec(id: "quote", keyCode: UInt32(kVK_ANSI_Quote), glyph: .dual(top: "\"", bottom: "'")),
        KeySpec(id: "return", width: 72.5, keyCode: UInt32(kVK_Return), glyph: .single("return", size: 7.5), alignment: .trailing)
    ]

    private static let zRow: [KeySpec] = [
        KeySpec(id: "shift-left", width: 72.5, modifier: .shift, glyph: .cornerModifier(symbol: "shift", label: "shift", leading: true)),
        KeySpec(id: "z", keyCode: UInt32(kVK_ANSI_Z), glyph: .single("Z")),
        KeySpec(id: "x", keyCode: UInt32(kVK_ANSI_X), glyph: .single("X")),
        KeySpec(id: "c", keyCode: UInt32(kVK_ANSI_C), glyph: .single("C")),
        KeySpec(id: "v", keyCode: UInt32(kVK_ANSI_V), glyph: .single("V")),
        KeySpec(id: "b", keyCode: UInt32(kVK_ANSI_B), glyph: .single("B")),
        KeySpec(id: "n", keyCode: UInt32(kVK_ANSI_N), glyph: .single("N")),
        KeySpec(id: "m", keyCode: UInt32(kVK_ANSI_M), glyph: .single("M")),
        KeySpec(id: "comma", keyCode: UInt32(kVK_ANSI_Comma), glyph: .dual(top: "<", bottom: ",")),
        KeySpec(id: "period", keyCode: UInt32(kVK_ANSI_Period), glyph: .dual(top: ">", bottom: ".")),
        KeySpec(id: "slash", keyCode: UInt32(kVK_ANSI_Slash), glyph: .dual(top: "?", bottom: "/")),
        KeySpec(id: "shift-right", width: 89.5, modifier: .shift, glyph: .cornerModifier(symbol: "shift", label: "shift", leading: false))
    ]

    private static let bottomLeftKeys: [KeySpec] = [
        KeySpec(id: "fn", width: 31.71, glyph: .cornerModifier(symbol: "globe", label: "fn", leading: true)),
        KeySpec(id: "control-left", width: 31.71, modifier: .control, glyph: .cornerModifier(symbol: "control", label: "control", leading: false)),
        KeySpec(id: "option-left", width: 31.71, modifier: .option, glyph: .cornerModifier(symbol: "option", label: "option", leading: false)),
        KeySpec(id: "command-left", width: 41.9, modifier: .command, glyph: .cornerModifier(symbol: "command", label: "command", leading: false)),
        KeySpec(id: "space", width: 176.2, keyCode: UInt32(kVK_Space), glyph: .space),
        KeySpec(id: "command-right", width: 41.9, modifier: .command, glyph: .cornerModifier(symbol: "command", label: "command", leading: true)),
        KeySpec(id: "option-right", width: 31.71, modifier: .option, glyph: .cornerModifier(symbol: "option", label: "option", leading: true))
    ]

    private static let arrowLeft = KeySpec(id: "left", width: 27.71, height: 14, keyCode: UInt32(kVK_LeftArrow), glyph: .arrow(rotation: -90))
    private static let arrowUp = KeySpec(id: "up", width: 27.71, height: 14, keyCode: UInt32(kVK_UpArrow), glyph: .arrow(rotation: 0))
    private static let arrowDown = KeySpec(id: "down", width: 27.71, height: 14, keyCode: UInt32(kVK_DownArrow), glyph: .arrow(rotation: 180))
    private static let arrowRight = KeySpec(id: "right", width: 27.71, height: 14, keyCode: UInt32(kVK_RightArrow), glyph: .arrow(rotation: 90))
}
