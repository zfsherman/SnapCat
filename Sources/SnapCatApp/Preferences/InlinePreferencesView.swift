import AppKit
import SnapCatCore
import SwiftUI

/// Inline preferences workbench rendered inside the morphing 520pt popover.
public struct InlinePreferencesView: View {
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

    @State private var isScreenshotHotkeyFocusedOrHovered = false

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
            // Section 1: Output directory & live timestamp preview
            VStack(alignment: .leading, spacing: 8) {
                Text("输出目录与命名预览")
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
                    .help("将截图与录屏快捷键恢复为默认值")
                }

                HStack(spacing: 12) {
                    HotkeyRecorderView(
                        title: "开始截图",
                        symbolName: "camera.viewfinder",
                        symbolColor: SnapCatTokens.viewfinderBlue,
                        binding: settings.screenshotHotkey,
                        isRecording: activeHotkeyRecorder == .screenshot,
                        errorMessage: hotkeyError[.screenshot],
                        onRecordingChanged: { recording in
                            onHotkeyRecorderChanged(recording ? .screenshot : nil)
                        },
                        onHoverOrFocusChanged: { active in
                            isScreenshotHotkeyFocusedOrHovered = active
                        }
                    )

                    HotkeyRecorderView(
                        title: "开始录屏",
                        symbolName: "record.circle",
                        symbolColor: SnapCatTokens.recordingSymbol,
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
        let previewExt = isScreenshotHotkeyFocusedOrHovered ? "png" : "mp4"

        return HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 10) {
                Button(action: onChooseOutputDirectory) {
                    HStack(spacing: 8) {
                        Image(systemName: "folder")
                            .font(.system(size: 19, weight: .regular))
                            .foregroundStyle(SnapCatTokens.viewfinderBlue)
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

                TimelineView(.periodic(from: .now, by: 1.0)) { context in
                    let filename = Self.previewFilename(for: context.date, fileExtension: previewExt)
                    Text(filename)
                        .font(.system(size: 11.5, weight: .regular, design: .monospaced))
                        .foregroundStyle(SnapCatTokens.secondaryInk)
                        .padding(.horizontal, 9)
                        .padding(.vertical, 5)
                        .background(
                            RoundedRectangle(cornerRadius: 6, style: .continuous)
                                .fill(SnapCatTokens.surfaceWell)
                        )
                        .accessibilityLabel("文件命名示例：\(filename)")
                }
            }

            Spacer(minLength: 8)

            HStack(spacing: 8) {
                regularToolbarButton(title: "更改…", action: onChooseOutputDirectory)
                regularToolbarButton(title: "打开", action: onOpenOutputDirectory)
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 16)
        .frame(minHeight: 100)
        .background(
            RoundedRectangle(cornerRadius: SnapCatTokens.Radius.group, style: .continuous)
                .fill(SnapCatTokens.groupSurface)
        )
        .overlay(
            RoundedRectangle(cornerRadius: SnapCatTokens.Radius.group, style: .continuous)
                .strokeBorder(SnapCatTokens.hairline, lineWidth: 1)
        )
    }

    private func regularToolbarButton(title: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .font(.system(size: 12, weight: .regular))
                .foregroundStyle(SnapCatTokens.primaryInk)
                .padding(.horizontal, 11)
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

    private static func previewFilename(for date: Date, fileExtension: String) -> String {
        let components = Calendar(identifier: .gregorian).dateComponents(
            [.year, .month, .day, .hour, .minute, .second],
            from: date
        )
        let ts = String(
            format: "%04d-%02d-%02d_%02d-%02d-%02d",
            components.year ?? 2026,
            components.month ?? 12,
            components.day ?? 29,
            components.hour ?? 14,
            components.minute ?? 36,
            components.second ?? 0
        )
        return "SnapCat_\(ts).\(fileExtension)"
    }

    // MARK: - 录屏与音频 (Recording & Audio)

    private var selectedMicrophoneName: String? {
        if let preferred = settings.preferredMicrophoneID,
           let match = microphones.first(where: { $0.id == preferred }) {
            return match.name
        }
        return microphones.first(where: { $0.isDefault })?.name ?? microphones.first?.name
    }

    private var recordingTabContent: some View {
        VStack(alignment: .leading, spacing: 18) {
            LiveRecordingPreviewView(
                settings: settings,
                selectedMicrophoneName: selectedMicrophoneName
            )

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
        .background(
            RoundedRectangle(cornerRadius: SnapCatTokens.Radius.group, style: .continuous)
                .fill(SnapCatTokens.groupSurface)
        )
        .overlay(
            RoundedRectangle(cornerRadius: SnapCatTokens.Radius.group, style: .continuous)
                .strokeBorder(SnapCatTokens.hairline, lineWidth: 1)
        )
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
        .background(
            RoundedRectangle(cornerRadius: SnapCatTokens.Radius.group, style: .continuous)
                .fill(SnapCatTokens.groupSurface)
        )
        .overlay(
            RoundedRectangle(cornerRadius: SnapCatTokens.Radius.group, style: .continuous)
                .strokeBorder(SnapCatTokens.hairline, lineWidth: 1)
        )
    }

    private var rowDivider: some View {
        Rectangle()
            .fill(SnapCatTokens.hairline)
            .frame(height: 1)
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

    public init(isOn: Bool, label: String, onToggle: @escaping (Bool) -> Void) {
        self.isOn = isOn
        self.label = label
        self.onToggle = onToggle
    }

    public var body: some View {
        Button {
            onToggle(!isOn)
        } label: {
            ZStack(alignment: .leading) {
                Capsule(style: .continuous)
                    .fill(isOn ? SnapCatTokens.accentPrimary : SnapCatTokens.toggleOffFill)
                    .overlay(
                        Capsule(style: .continuous)
                            .strokeBorder(
                                isOn ? Color.clear : SnapCatTokens.toggleOffStroke,
                                lineWidth: 1.5
                            )
                    )
                    .frame(width: 34, height: 21)

                Circle()
                    .fill(Color.white)
                    .frame(width: 15, height: 15)
                    .shadow(color: Color(red: 15 / 255, green: 23 / 255, blue: 42 / 255).opacity(0.18), radius: 1, x: 0, y: 1)
                    .offset(x: isOn ? 16 : 3)
            }
            .frame(width: 34, height: 21)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .animation(reduceMotion ? nil : .easeOut(duration: 0.13), value: isOn)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(label)
        .accessibilityValue(isOn ? "已开启" : "已关闭")
        .accessibilityAddTraits(.isButton)
    }
}

private struct FPSSegmentedControl: View {
    let selection: RecordingFPS
    let onSelect: (RecordingFPS) -> Void

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorScheme) private var colorScheme
    @Namespace private var pillNamespace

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
                        .foregroundStyle(isSelected ? SnapCatTokens.primaryInk : SnapCatTokens.secondaryInk)
                        .frame(width: 60, height: 24)
                        .background {
                            if isSelected {
                                RoundedRectangle(cornerRadius: 6, style: .continuous)
                                    .fill(SnapCatTokens.segmentThumb)
                                    .overlay(
                                        RoundedRectangle(cornerRadius: 6, style: .continuous)
                                            .strokeBorder(
                                                colorScheme == .dark ? Color.white.opacity(0.08) : SnapCatTokens.hairline,
                                                lineWidth: 0.8
                                            )
                                    )
                                    .shadow(color: Color.black.opacity(colorScheme == .dark ? 0.25 : 0.08), radius: 2, x: 0, y: 1)
                                    .matchedGeometryEffect(id: "fps-thumb", in: pillNamespace)
                            }
                        }
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("录制帧率 \(option.displayLabel)")
                .accessibilityAddTraits(isSelected ? .isSelected : [])
            }
        }
        .padding(2)
        .background(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .fill(SnapCatTokens.segmentTrack)
        )
        .animation(reduceMotion ? nil : .easeOut(duration: 0.14), value: selection)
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
