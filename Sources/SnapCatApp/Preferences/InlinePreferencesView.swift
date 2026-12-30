import AppKit
import SnapCatCore
import SwiftUI

/// Inline preferences workbench rendered inside the morphing 520pt popover.
public struct InlinePreferencesView: View {
    @Environment(\.popoverAppearance) private var palette
    public let tab: WorkbenchTab
    public let settings: AppSettings
    public let permissions: PermissionSnapshot
    public let microphones: [AudioInputDevice]
    public let isScreenRowDetached: Bool
    public let activeHotkeyRecorder: CaptureKind?
    public let hotkeyError: [CaptureKind: String]
    public let onChooseOutputDirectory: () -> Void
    public let onOpenOutputDirectory: () -> Void
    public let onHotkeyRecorderChanged: (CaptureKind?) -> Void
    public let onResetHotkeys: () -> Void
    public let onUpdateSettings: (@escaping (inout AppSettings) -> Void) -> Void
    public let onRequestPermission: (PermissionKind, CGRect?) -> Void
    public let onRelaunchAndContinue: () -> Void

    public init(
        tab: WorkbenchTab,
        settings: AppSettings,
        permissions: PermissionSnapshot,
        microphones: [AudioInputDevice],
        isScreenRowDetached: Bool = false,
        activeHotkeyRecorder: CaptureKind? = nil,
        hotkeyError: [CaptureKind: String] = [:],
        onChooseOutputDirectory: @escaping () -> Void,
        onOpenOutputDirectory: @escaping () -> Void,
        onHotkeyRecorderChanged: @escaping (CaptureKind?) -> Void,
        onResetHotkeys: @escaping () -> Void,
        onUpdateSettings: @escaping (@escaping (inout AppSettings) -> Void) -> Void,
        onRequestPermission: @escaping (PermissionKind, CGRect?) -> Void,
        onRelaunchAndContinue: @escaping () -> Void
    ) {
        self.tab = tab
        self.settings = settings
        self.permissions = permissions
        self.microphones = microphones
        self.isScreenRowDetached = isScreenRowDetached
        self.activeHotkeyRecorder = activeHotkeyRecorder
        self.hotkeyError = hotkeyError
        self.onChooseOutputDirectory = onChooseOutputDirectory
        self.onOpenOutputDirectory = onOpenOutputDirectory
        self.onHotkeyRecorderChanged = onHotkeyRecorderChanged
        self.onResetHotkeys = onResetHotkeys
        self.onUpdateSettings = onUpdateSettings
        self.onRequestPermission = onRequestPermission
        self.onRelaunchAndContinue = onRelaunchAndContinue
    }

    public var body: some View {
        Group {
            switch tab {
            case .general:
                generalTabContent
            case .recording:
                recordingTabContent
            case .permissions:
                PermissionsPaneView(
                    permissions: permissions,
                    isScreenRowDetached: isScreenRowDetached,
                    onRequestPermission: onRequestPermission,
                    onRelaunchAndContinue: onRelaunchAndContinue
                )
            }
        }
        .frame(width: SnapCatTokens.PopoverSize.settingsWidth - 32, alignment: .topLeading)
    }

    // MARK: - 通用 (General)

    private var generalTabContent: some View {
        VStack(alignment: .leading, spacing: 24) {
            // Section 1: Output directory
            VStack(alignment: .leading, spacing: 8) {
                Text("输出目录")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(SnapCatTokens.primaryInk)

                outputDirectoryCard
            }

            // Section 2: Global hotkeys
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Text("全局快捷键")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(SnapCatTokens.primaryInk)

                    Spacer()

                    Button(action: {
                        onHotkeyRecorderChanged(nil)
                        onResetHotkeys()
                    }) {
                        Text("恢复默认")
                            .font(.system(size: 12, weight: .regular))
                            .foregroundStyle(SnapCatTokens.primaryInk)
                            .padding(.horizontal, 10)
                            .padding(.vertical, 4)
                    }
                    .buttonStyle(PopoverButtonStyle())
                    .help("将截图与录屏快捷键恢复为默认值")
                }

                HStack(spacing: 12) {
                    HotkeyRecorderView(
                        title: "开始截图",
                        symbolName: "camera.viewfinder",
                        symbolColor: palette.camera,
                        binding: settings.screenshotHotkey,
                        isRecording: activeHotkeyRecorder == .screenshot,
                        errorMessage: hotkeyError[.screenshot],
                        onRecordingChanged: { recording in
                            onHotkeyRecorderChanged(recording ? .screenshot : nil)
                        }
                    )

                    HotkeyRecorderView(
                        title: "开始录屏",
                        symbolName: "record.circle",
                        symbolColor: palette.record,
                        binding: settings.recordingHotkey,
                        isRecording: activeHotkeyRecorder == .recording,
                        errorMessage: hotkeyError[.recording],
                        onRecordingChanged: { recording in
                            onHotkeyRecorderChanged(recording ? .recording : nil)
                        }
                    )
                }
            }
        }
    }

    private var outputDirectoryCard: some View {
        let dirURL = settings.defaultOutputDirectoryURL
        let breadcrumb = OutputPathManager.localizedBreadcrumb(for: dirURL)

        return HStack(spacing: 12) {
            Button(action: onChooseOutputDirectory) {
                HStack(spacing: 8) {
                    Image(systemName: "folder")
                        .font(.system(size: 19, weight: .regular))
                        .foregroundStyle(palette.camera)
                        .accessibilityHidden(true)

                    Text(breadcrumb)
                        .font(.system(size: 13.5, weight: .semibold))
                        .foregroundStyle(SnapCatTokens.primaryInk)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
            }
            .buttonStyle(.plain)
            .help(dirURL.path)
            .accessibilityLabel("默认输出目录：\(dirURL.path)")
            .accessibilityHint("点击更改保存文件夹")

            Spacer(minLength: 8)

            HStack(spacing: 8) {
                regularToolbarButton(title: "更改…", action: onChooseOutputDirectory)
                regularToolbarButton(title: "打开", action: onOpenOutputDirectory)
            }
            .fixedSize()
        }
        .padding(16)
        .background(PopoverGroupSurface())
    }

    private func regularToolbarButton(title: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .font(.system(size: 12, weight: .regular))
                .foregroundStyle(SnapCatTokens.primaryInk)
                .padding(.horizontal, 11)
                .padding(.vertical, 5)
        }
        .buttonStyle(PopoverButtonStyle())
    }

    // MARK: - 录屏与音频 (Recording & Audio)

    private var selectedMicrophoneName: String? {
        if let preferred = settings.preferredMicrophoneID,
           let match = microphones.first(where: { $0.id == preferred }) {
            return match.name
        }
        return microphones.first(where: { $0.isDefault })?.name ?? microphones.first?.name
    }

    #if SWIFT_PACKAGE && DEBUG
    @Environment(\.motionSample) private var motionSample
    #endif

    private var recordingTabContent: some View {
        VStack(alignment: .leading, spacing: 18) {
            LiveRecordingPreviewView(
                settings: settings,
                selectedMicrophoneName: selectedMicrophoneName
            )
            #if SWIFT_PACKAGE && DEBUG
            .transaction(value: settings) { transaction in
                motionSample?("incoming", transaction.animation == nil ? 0 : 1)
            }
            #endif

            HStack(alignment: .top, spacing: 12) {
                // Left column: 视频与画面 (238 × 240)
                VStack(alignment: .leading, spacing: 8) {
                    Text("视频与画面")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(SnapCatTokens.primaryInk)

                    videoOptionsCard
                }
                .frame(width: 238)

                // Right column: 本地音频 (238 × 240)
                VStack(alignment: .leading, spacing: 8) {
                    Text("本地音频")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(SnapCatTokens.primaryInk)

                    audioOptionsCard
                }
                .frame(width: 238)
            }
        }
    }

    private var videoOptionsCard: some View {
        VStack(spacing: 0) {
            // Row 1: Frame rate
            HStack {
                Text("帧率")
                    .font(.system(size: 13))
                    .foregroundStyle(SnapCatTokens.primaryInk)

                Spacer(minLength: 8)

                FPSSegmentedControl(
                    selection: settings.recordingFPS,
                    onSelect: { fps in
                        onUpdateSettings { $0.recordingFPS = fps }
                    }
                )
            }
            .padding(.horizontal, 14)
            .frame(height: 60)

            rowDivider

            // Row 2: Countdown
            toggleRow(
                title: "录制前倒计时 3 秒",
                isOn: settings.countdownEnabled,
                onToggle: { value in
                    onUpdateSettings { $0.countdownEnabled = value }
                }
            )

            rowDivider

            // Row 3: Floating bar
            toggleRow(
                title: "显示悬浮控制条",
                isOn: settings.showFloatingControlBar,
                onToggle: { value in
                    onUpdateSettings { $0.showFloatingControlBar = value }
                }
            )

            rowDivider

            // Row 4: Cursor visibility
            toggleRow(
                title: "录制时显示光标",
                isOn: settings.showCursorInRecording,
                onToggle: { value in
                    onUpdateSettings { $0.showCursorInRecording = value }
                }
            )
        }
        .frame(height: 240)
        .background(PopoverGroupSurface())
    }

    private var audioOptionsCard: some View {
        VStack(spacing: 0) {
            // Row 1: System audio
            toggleRow(
                title: "系统音频",
                isOn: settings.defaultCaptureSystemAudio,
                onToggle: { value in
                    onUpdateSettings { $0.defaultCaptureSystemAudio = value }
                }
            )

            rowDivider

            // Row 2: Microphone
            toggleRow(
                title: "麦克风",
                isOn: settings.defaultCaptureMicrophone,
                onToggle: { value in
                    onUpdateSettings { $0.defaultCaptureMicrophone = value }
                }
            )

            rowDivider

            // Row 3 & 4 (two lines): Input device selector (always enabled to allow pre-selection)
            VStack(alignment: .leading, spacing: 10) {
                Text("输入设备")
                    .font(.system(size: 13))
                    .foregroundStyle(SnapCatTokens.primaryInk)

                NativeMicrophonePopUpButton(
                    devices: microphones,
                    selectedDeviceID: settings.preferredMicrophoneID,
                    onSelect: { newID in
                        onUpdateSettings { $0.preferredMicrophoneID = newID }
                    }
                )
                .frame(height: 30)
                .frame(maxWidth: .infinity)
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 16)
            .frame(height: 120, alignment: .topLeading)
        }
        .frame(height: 240)
        .background(PopoverGroupSurface())
    }

    private var rowDivider: some View {
        Rectangle()
            .fill(palette.divider)
            .frame(height: palette.pixel)
            .frame(height: 1, alignment: .top)
            .padding(.horizontal, 14)
    }

    private func toggleRow(title: String, isOn: Bool, onToggle: @escaping (Bool) -> Void) -> some View {
        HStack {
            Text(title)
                .font(.system(size: 13))
                .foregroundStyle(SnapCatTokens.primaryInk)
                .lineLimit(1)

            Spacer(minLength: 8)

            SnapCatSwitch(isOn: isOn, label: title, onToggle: onToggle)
        }
        .padding(.horizontal, 14)
        .frame(height: 60)
    }
}

/// Accessible 34×21pt toggle matching DESIGN.md contrast spec (1.5pt inner OFF stroke >= 3.4:1).
public struct SnapCatSwitch: View {
    public let isOn: Bool
    public let label: String
    public let onToggle: (Bool) -> Void

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.popoverAppearance) private var palette

    public init(isOn: Bool, label: String, onToggle: @escaping (Bool) -> Void) {
        self.isOn = isOn
        self.label = label
        self.onToggle = onToggle
    }

    public var body: some View {
        Button {
            onToggle(!isOn)
        } label: {
            Capsule(style: .continuous)
                .fill(isOn ? SnapCatTokens.accentPrimary : SnapCatTokens.toggleOffFill)
                .overlay {
                    Capsule(style: .continuous)
                        .strokeBorder(isOn ? Color.clear : SnapCatTokens.toggleOffStroke, lineWidth: 1.5)
                }
                .frame(width: 34, height: 21)
        }
        .buttonStyle(SwitchPressStyle(isOn: isOn, label: label, reduceMotion: reduceMotion || palette.reduceMotion))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(label)
        .accessibilityValue(isOn ? "已开启" : "已关闭")
        .accessibilityAddTraits(.isButton)
    }
}

struct SwitchThumb: Equatable {
    let width: CGFloat
    let x: CGFloat

    init(isOn: Bool, pressed: Bool, reduceMotion: Bool) {
        width = pressed && !reduceMotion ? 18 : 15
        x = isOn ? 34 - 3 - width : 3
    }
}

private struct SwitchPressStyle: ButtonStyle {
    let isOn: Bool
    let label: String
    let reduceMotion: Bool

    func makeBody(configuration: Configuration) -> some View {
        let thumb = SwitchThumb(isOn: isOn, pressed: configuration.isPressed, reduceMotion: reduceMotion)
        configuration.label
            .overlay(alignment: .leading) {
                Capsule(style: .continuous)
                    .fill(.white)
                    .frame(width: thumb.width, height: 15)
                    .shadow(color: Color(red: 15 / 255, green: 23 / 255, blue: 42 / 255).opacity(0.18), radius: 1, y: 1)
                    #if SWIFT_PACKAGE && DEBUG
                    .modifier(MotionSample(name: label, x: thumb.x))
                    #endif
                    .offset(x: thumb.x)
            }
            .contentShape(Rectangle())
            .animation(reduceMotion ? nil : .spring(response: 0.24, dampingFraction: 0.82), value: thumb)
    }
}

struct FPSSegmentedControl: View {
    let selection: RecordingFPS
    let onSelect: (RecordingFPS) -> Void

    @Environment(\.popoverAppearance) private var palette
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    static func offset(for fps: RecordingFPS) -> CGFloat {
        fps == .fps30 ? 0 : 62
    }

    var body: some View {
        HStack(spacing: 2) {
            ForEach(RecordingFPS.allCases, id: \.self) { option in
                let isSelected = (selection == option)
                Button {
                    if selection != option {
                        onSelect(option)
                    }
                } label: {
                    Text(option.displayLabel)
                        .font(.system(size: 12, weight: isSelected ? .medium : .regular))
                        .monospacedDigit()
                        .foregroundStyle(isSelected ? SnapCatTokens.primaryInk : palette.secondary)
                        .frame(width: 60, height: 24)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("录制帧率 \(option.displayLabel)")
                .accessibilityAddTraits(isSelected ? .isSelected : [])
            }
        }
        .background(alignment: .leading) {
            PopoverControlSurface(radius: 6)
                .frame(width: 60, height: 24)
                #if SWIFT_PACKAGE && DEBUG
                .modifier(MotionSample(name: "fps", x: Self.offset(for: selection)))
                #endif
                .offset(x: Self.offset(for: selection))
        }
        .padding(2)
        .background(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .fill(SnapCatTokens.segmentTrack)
        )
        .animation(reduceMotion || palette.reduceMotion ? nil : .spring(response: 0.24, dampingFraction: 1), value: selection)
    }
}

/// Native NSPopUpButton showing the microphone device name and system double-chevron indicator.
/// Zero duplicate overlay icons, matching DESIGN.md Section 4.
private struct NativeMicrophonePopUpButton: NSViewRepresentable {
    let devices: [AudioInputDevice]
    let selectedDeviceID: String?
    let onSelect: (String?) -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator(onSelect: onSelect)
    }

    func makeNSView(context: Context) -> NSPopUpButton {
        let popup = NSPopUpButton(frame: .zero, pullsDown: false)
        popup.target = context.coordinator
        popup.action = #selector(Coordinator.selectionChanged(_:))
        popup.font = NSFont.systemFont(ofSize: 12.5)
        popup.controlSize = .regular
        popup.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        popup.setAccessibilityLabel("麦克风输入设备")
        syncMenu(popup)
        return popup
    }

    func updateNSView(_ nsView: NSPopUpButton, context: Context) {
        context.coordinator.onSelect = onSelect
        syncMenu(nsView)
    }

    private func syncMenu(_ popup: NSPopUpButton) {
        popup.removeAllItems()
        if devices.isEmpty {
            popup.addItem(withTitle: "未检测到麦克风")
            popup.item(at: 0)?.representedObject = nil
            popup.isEnabled = false
            return
        }

        popup.isEnabled = true
        for device in devices {
            popup.addItem(withTitle: device.name)
            popup.lastItem?.representedObject = device.id
        }

        if let selectedID = selectedDeviceID,
           let index = devices.firstIndex(where: { $0.id == selectedID }) {
            popup.selectItem(at: index)
        } else if let defaultIndex = devices.firstIndex(where: { $0.isDefault }) {
            popup.selectItem(at: defaultIndex)
        } else {
            popup.selectItem(at: 0)
        }
    }

    @MainActor
    final class Coordinator: NSObject {
        var onSelect: (String?) -> Void

        init(onSelect: @escaping (String?) -> Void) {
            self.onSelect = onSelect
        }

        @objc func selectionChanged(_ sender: NSPopUpButton) {
            let deviceID = sender.selectedItem?.representedObject as? String
            onSelect(deviceID)
        }
    }
}

#if SWIFT_PACKAGE && DEBUG
// Sample the same animatable input and transaction as the adjacent offset.
// Geometry readers report only layout endpoints for composited transforms.
@MainActor
final class MotionRecorder {
    var samples: [String: [CGFloat]] = [:]
    func callAsFunction(_ name: String, _ value: CGFloat) {
        if samples[name]?.last != value { samples[name, default: []].append(value) }
    }
}

extension EnvironmentValues {
    @Entry var motionSample: MotionRecorder?
}

struct MotionSample: ViewModifier, Animatable {
    let name: String
    nonisolated var x: CGFloat
    @Environment(\.motionSample) private var sample

    nonisolated var animatableData: CGFloat {
        get { x }
        set { x = newValue }
    }

    func body(content: Content) -> some View {
        content.onChange(of: x, initial: true) { _, value in sample?(name, value) }
    }
}
#endif
