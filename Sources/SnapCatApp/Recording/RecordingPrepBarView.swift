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

enum PrepMotion: CaseIterable {
    case mode, audio, picker

    func animation(reduceMotion: Bool) -> Animation? {
        guard !reduceMotion else { return nil }
        return .spring(response: self == .picker ? 0.26 : 0.24, dampingFraction: self == .audio ? 0.82 : 1)
    }
}

struct RecordingPrepBarView: View {
    @Bindable var draft: RecordingPrepDraft
    let screenWidth: CGFloat
    let regions: PrepBarRegions
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @FocusState private var focus: RecordingPrepDraft.Repair?

    private var microphone: Bool { draft.settings.defaultCaptureMicrophone }
    var compact: Bool { screenWidth < 978 }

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
                .onGeometryChange(for: CGRect.self) { $0.frame(in: .named("prepBar")) } action: {
                    regions.error = $0
                }
                .onDisappear { regions.error = .zero }
            }
            HStack(spacing: compact ? 3 : (screenWidth < 1008 ? 4 : 6)) {
                Group {
                    RecordingModeControl(selection: draft.mode, compact: compact) { mode in
                        draft.flow?.selectMode(mode)
                    }
                    .focused($focus, equals: .selection)
                    .overlay {
                        if focus == .selection {
                            Capsule().stroke(Color(nsColor: .keyboardFocusIndicatorColor), lineWidth: 2)
                                .allowsHitTesting(false)
                        }
                    }
                    RecordingBarDivider()
                    audioToggle("系统音频", symbol: "speaker.wave.2", off: "speaker.slash",
                                isOn: $draft.settings.defaultCaptureSystemAudio)
                    HStack(spacing: 0) {
                        audioToggle("麦克风", symbol: "mic", off: "mic.slash",
                                    isOn: $draft.settings.defaultCaptureMicrophone)
                            .focused($focus, equals: .microphone)
                        RecordingMicrophonePicker(draft: draft)
                            .frame(width: 160, height: 26)
                            .padding(.leading, 7)
                            .modifier(MicrophoneSlot(width: microphone ? 167 : 0))
                            .animation(PrepMotion.picker.animation(reduceMotion: reduceMotion),
                                       value: microphone)
                            .allowsHitTesting(microphone)
                            .disabled(!microphone)
                            .accessibilityHidden(!microphone)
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
            .onGeometryChange(for: CGRect.self) { $0.frame(in: .named("prepBar")) } action: {
                regions.capsule = $0
            }
            .shadow(color: .black.opacity(0.2), radius: 6, y: 2)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
        .coordinateSpace(name: "prepBar")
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
        .fixedSize(horizontal: true, vertical: false)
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

// Interpolate layout itself so siblings, backdrop and hit regions share each frame.
private struct MicrophoneSlot: ViewModifier, Animatable {
    nonisolated var width: CGFloat
    nonisolated var animatableData: CGFloat {
        get { width }
        set { width = min(167, max(0, newValue)) }
    }

    func body(content: Content) -> some View {
        content.frame(width: width, alignment: .leading)
            .clipped()
            .contentShape(Rectangle())
            .opacity(width / 167)
    }
}

private struct RecordingSwitchStyle: ToggleStyle {
    func makeBody(configuration: Configuration) -> some View {
        Button { configuration.isOn.toggle() } label: {
            configuration.label
        }
        .buttonStyle(RecordingSwitchButton(isOn: configuration.isOn))
        .accessibilityValue(configuration.isOn ? "已开启" : "已关闭")
        .accessibilityAddTraits(.isToggle)
    }
}

private struct RecordingSwitchButton: ButtonStyle {
    let isOn: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func makeBody(configuration: Configuration) -> some View {
        let thumb = SwitchThumb(isOn: isOn, pressed: configuration.isPressed, reduceMotion: reduceMotion)
        HStack(spacing: 10) {
            configuration.label
            Capsule()
                .fill(isOn ? SnapCatTokens.accentPrimary : SnapCatTokens.toggleOffFill)
                .overlay {
                    Capsule().strokeBorder(isOn ? .clear : SnapCatTokens.toggleOffStroke, lineWidth: 1.5)
                }
                .frame(width: 34, height: 21)
                .overlay(alignment: .leading) {
                    Capsule().fill(.white)
                        .modifier(RecordingThumb(width: thumb.width, x: thumb.x))
                        .shadow(color: .black.opacity(0.15), radius: 1, y: 0.5)
                }
                .animation(PrepMotion.audio.animation(reduceMotion: reduceMotion), value: thumb)
        }
        .frame(height: 34).contentShape(Rectangle())
    }
}

// Bound even the overshoot of the underdamped switch spring.
private struct RecordingThumb: ViewModifier, Animatable {
    nonisolated var width: CGFloat
    nonisolated var x: CGFloat
    nonisolated var animatableData: AnimatablePair<CGFloat, CGFloat> {
        get { .init(width, x) }
        set {
            width = min(18, max(15, newValue.first))
            x = min(31 - width, max(3, newValue.second))
        }
    }

    func body(content: Content) -> some View {
        content.frame(width: width, height: 15).offset(x: x)
    }
}

struct RecordingModeControl: View {
    let selection: RecordingPrepMode
    let compact: Bool
    let selectMode: (RecordingPrepMode) -> Void
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.isEnabled) private var enabled

    var segmentWidth: CGFloat { compact ? 49 : 65 }
    var offset: CGFloat { selection == .region ? 0 : segmentWidth }

    var body: some View {
        HStack(spacing: 0) {
            segment("选区", mode: .region)
            segment("全屏", mode: .fullScreen)
        }
        .background(alignment: .leading) {
            Capsule().fill(SnapCatTokens.surface)
                .frame(width: segmentWidth, height: 28)
                .shadow(color: .black.opacity(0.15), radius: 1, y: 1)
                .offset(x: offset)
                .animation(PrepMotion.mode.animation(reduceMotion: reduceMotion), value: selection)
        }
        .padding(3)
        .background(SnapCatTokens.segmentTrack, in: Capsule())
        .opacity(enabled ? 1 : 0.5)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("录制范围")
    }

    /// An action (including clicking the selected segment) re-arms window recognition.
    func activate(_ mode: RecordingPrepMode) {
        selectMode(mode)
    }

    private func segment(_ title: String, mode: RecordingPrepMode) -> some View {
        Button { activate(mode) } label: {
            Text(title)
                .foregroundStyle(selection == mode ? SnapCatTokens.primaryInk : SnapCatTokens.secondaryInk)
                .frame(width: segmentWidth, height: 28)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(selection == mode ? .isSelected : [])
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
        popup.setAccessibilityElement(draft.settings.defaultCaptureMicrophone)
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
