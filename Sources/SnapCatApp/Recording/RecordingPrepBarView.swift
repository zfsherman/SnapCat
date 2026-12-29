import AppKit
import SnapCatCore
import SwiftUI

@MainActor @Observable
final class RecordingPrepDraft {
    enum Repair: Hashable { case selection, directory, microphone, permissions }
    var settings: AppSettings
    var microphones: [AudioInputDevice]
    var mode = RecordingPrepMode.region
    var hasTarget = false
    var checking = false
    var message: String?
    var repair: Repair?
    @ObservationIgnored weak var flow: RecordingFlowController?

    init(settings: AppSettings, microphones: [AudioInputDevice], flow: RecordingFlowController) {
        self.settings = settings
        self.microphones = microphones
        self.flow = flow
    }

    func clearError() {
        message = nil
        repair = nil
    }
}

struct RecordingPrepBarView: View {
    @Bindable var draft: RecordingPrepDraft
    let screenWidth: CGFloat
    @FocusState private var focus: RecordingPrepDraft.Repair?

    private var microphone: Bool { draft.settings.defaultCaptureMicrophone }
    private var compact: Bool { screenWidth < (microphone ? 978 : 812) }

    var body: some View {
        VStack(spacing: 10) {
            if let message = draft.message {
                HStack(spacing: 12) {
                    Text(message)
                    if draft.repair == .permissions {
                        Button("前往权限设置") { draft.flow?.showPermissions() }
                            .focused($focus, equals: .permissions)
                    }
                }
                .padding(.horizontal, 16).padding(.vertical, 8)
                .background(RecordingBarSurface())
            }
            HStack(spacing: compact ? 3 : 6) {
                Group {
                    RecordingModeControl(draft: draft)
                        .frame(width: compact ? 104 : 136, height: 34)
                        .focused($focus, equals: .selection)
                    RecordingBarDivider()
                    audioToggle("系统音频", symbol: "speaker.wave.2", off: "speaker.slash",
                                isOn: $draft.settings.defaultCaptureSystemAudio)
                    HStack(spacing: 7) {
                        audioToggle("麦克风", symbol: "mic", off: "mic.slash",
                                    isOn: $draft.settings.defaultCaptureMicrophone)
                            .focused($focus, equals: .microphone)
                        if microphone {
                            RecordingMicrophonePicker(draft: draft)
                                .frame(width: 160, height: 26)
                        }
                    }
                    RecordingBarDivider()
                    directoryButton
                }
                .disabled(draft.checking)
                RecordingBarDivider()
                Button("取消") { draft.flow?.cancelPrep() }
                    .frame(width: 44, height: 34)
                Button { draft.flow?.start() } label: {
                    HStack(spacing: 7) {
                        Image(systemName: "circle.fill").font(.system(size: 10))
                        Text("开始录制").fontWeight(.semibold)
                    }
                    .foregroundStyle(.white)
                    .frame(width: 100, height: 34)
                    .background(SnapCatTokens.recordingCrimson, in: Capsule())
                    .opacity(draft.hasTarget && !draft.checking ? 1 : 0.5)
                }
                .keyboardShortcut(.defaultAction)
                .disabled(!draft.hasTarget || draft.checking)
                .help(draft.hasTarget ? "开始录制" : "请选择窗口、框选区域或切换到全屏")
            }
            .buttonStyle(.plain)
            .padding(.horizontal, 8)
            .frame(height: 50)
            .background(RecordingBarSurface())
            .shadow(color: .black.opacity(0.2), radius: 6, y: 2)
        }
        .foregroundStyle(SnapCatTokens.primaryInk)
        .font(.system(size: 13, weight: .medium))
        .lineLimit(1)
        .onChange(of: draft.repair) { _, repair in focus = repair }
        .onChange(of: microphone) { _, _ in draft.clearError() }
    }

    private func audioToggle(_ title: String, symbol: String, off: String, isOn: Binding<Bool>) -> some View {
        Toggle(isOn: isOn) {
            HStack(spacing: 7) {
                Image(systemName: isOn.wrappedValue ? symbol : off)
                    .font(.system(size: 15)).frame(width: 19)
                    .foregroundStyle(SnapCatTokens.secondaryInk)
                if !compact { Text(title) }
            }
        }
        .toggleStyle(RecordingSwitchStyle())
        .padding(.horizontal, compact ? 0 : 9)
        .accessibilityLabel(title)
        .help(title)
    }

    private var directoryButton: some View {
        let directory = draft.settings.defaultOutputDirectoryURL
        return Button { draft.flow?.chooseDirectory() } label: {
            HStack(spacing: 7) {
                Image(systemName: "folder").foregroundStyle(SnapCatTokens.viewfinderBlue)
                Text(OutputPathManager.compactDisplayPath(for: directory))
                    .font(.system(size: 12, weight: .medium)).truncationMode(.middle)
                Image(systemName: "chevron.down").font(.system(size: 10))
            }
            .padding(.horizontal, 12)
            .frame(width: compact ? 112 : 144, height: 34)
            .background(SnapCatTokens.navTrack, in: Capsule())
        }
        .focused($focus, equals: .directory)
        .accessibilityLabel("更改本次录制的输出目录，\(directory.path)")
        .help(directory.path)
    }
}

private struct RecordingSwitchStyle: ToggleStyle {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func makeBody(configuration: Configuration) -> some View {
        Button { configuration.isOn.toggle() } label: {
            HStack(spacing: 10) {
                configuration.label
                Capsule()
                    .fill(configuration.isOn ? SnapCatTokens.accentPrimary : SnapCatTokens.toggleOffFill)
                    .overlay {
                        if !configuration.isOn {
                            Capsule().strokeBorder(SnapCatTokens.toggleOffStroke, lineWidth: 1.5)
                        }
                    }
                    .overlay(alignment: configuration.isOn ? .trailing : .leading) {
                        Circle().fill(.white).frame(width: 15, height: 15).padding(.horizontal, 3)
                            .shadow(color: .black.opacity(0.15), radius: 1, y: 0.5)
                    }
                    .frame(width: 34, height: 21)
                    .animation(reduceMotion ? nil : .easeOut(duration: 0.13), value: configuration.isOn)
            }
            .frame(height: 34).contentShape(Rectangle())
        }
        .accessibilityValue(configuration.isOn ? "已开启" : "已关闭")
        .accessibilityAddTraits(.isToggle)
    }
}

/// An action (including clicking the selected segment) re-arms window recognition.
private struct RecordingModeControl: NSViewRepresentable {
    let draft: RecordingPrepDraft
    @Environment(\.isEnabled) private var enabled

    func makeCoordinator() -> Coordinator { Coordinator(draft) }

    func makeNSView(context: Context) -> NSSegmentedControl {
        let control = NSSegmentedControl(
            labels: ["选区", "全屏"], trackingMode: .selectOne,
            target: context.coordinator, action: #selector(Coordinator.changeMode(_:))
        )
        control.segmentDistribution = .fillEqually
        control.segmentStyle = .rounded
        control.controlSize = .large
        control.setAccessibilityLabel("录制范围")
        return control
    }

    func updateNSView(_ control: NSSegmentedControl, context: Context) {
        control.selectedSegment = draft.mode == .region ? 0 : 1
        control.isEnabled = enabled
    }

    @MainActor final class Coordinator: NSObject {
        let draft: RecordingPrepDraft
        init(_ draft: RecordingPrepDraft) { self.draft = draft }
        @objc func changeMode(_ control: NSSegmentedControl) {
            draft.flow?.selectMode(control.selectedSegment == 1 ? .fullScreen : .region)
        }
    }
}

private struct RecordingMicrophonePicker: NSViewRepresentable {
    let draft: RecordingPrepDraft
    @Environment(\.isEnabled) private var enabled

    func makeCoordinator() -> Coordinator { Coordinator(draft) }

    func makeNSView(context: Context) -> NSPopUpButton {
        let popup = NSPopUpButton(frame: .zero, pullsDown: false)
        popup.target = context.coordinator
        popup.action = #selector(Coordinator.selectDevice(_:))
        popup.setAccessibilityLabel("本次录制的麦克风")
        popup.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        return popup
    }

    func updateNSView(_ popup: NSPopUpButton, context: Context) {
        let selected = draft.settings.preferredMicrophoneID
        popup.removeAllItems()
        func append(_ title: String, id: String?) {
            let item = NSMenuItem(title: title, action: nil, keyEquivalent: "")
            item.representedObject = id
            popup.menu?.addItem(item)
            if id == selected { popup.select(item) }
        }
        let current = draft.microphones.first(where: \.isDefault)
        append(current.map { "系统默认 · \($0.name)" } ?? "系统默认", id: nil)
        for device in draft.microphones { append(device.name, id: device.id) }
        if let selected, !draft.microphones.contains(where: { $0.id == selected }) {
            append("麦克风已断开", id: selected)
        }
        popup.toolTip = popup.titleOfSelectedItem
        popup.isEnabled = enabled
    }

    @MainActor final class Coordinator: NSObject {
        let draft: RecordingPrepDraft
        init(_ draft: RecordingPrepDraft) { self.draft = draft }
        @objc func selectDevice(_ popup: NSPopUpButton) {
            draft.settings.preferredMicrophoneID = popup.selectedItem?.representedObject as? String
            draft.clearError()
        }
    }
}
