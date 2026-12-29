import AppKit
import SnapCatCore
import SwiftUI

/// Shared by the two recording bars. Keep the blur behind the capsule, never over
/// the entire selection panel or its transparent cutout.
struct RecordingBarSurface: View {
    @Environment(\.accessibilityReduceTransparency) private var opaque
    @Environment(\.colorSchemeContrast) private var contrast

    var body: some View {
        ZStack {
            if opaque {
                SnapCatTokens.surface
            } else {
                HUDMaterial()
                SnapCatTokens.hudSurface
            }
        }
        .clipShape(Capsule())
        .overlay {
            Capsule().strokeBorder(
                contrast == .increased ? SnapCatTokens.secondaryInk : SnapCatTokens.controlBorder.opacity(0.85),
                lineWidth: 1
            )
        }
    }

    private struct HUDMaterial: NSViewRepresentable {
        func makeNSView(context: Context) -> NSVisualEffectView {
            let effect = CapsuleEffectView()
            effect.wantsLayer = true
            effect.blendingMode = .behindWindow
            effect.material = .hudWindow
            effect.state = .active
            return effect
        }

        func updateNSView(_ nsView: NSVisualEffectView, context: Context) {}

        private final class CapsuleEffectView: NSVisualEffectView {
            override func layout() {
                super.layout()
                guard !bounds.isEmpty else { return }
                let radius = bounds.height / 2
                layer?.cornerRadius = radius
                layer?.masksToBounds = true
                // The backdrop is composited behind the window. Mask it separately
                // and stretch only the center strip when the mic picker expands.
                guard maskImage?.size.height != bounds.height else { return }
                let size = NSSize(width: bounds.height + 1, height: bounds.height)
                let mask = NSImage(size: size, flipped: false) { rect in
                    NSColor.white.setFill()
                    NSBezierPath(roundedRect: rect, xRadius: radius, yRadius: radius).fill()
                    return true
                }
                mask.capInsets = NSEdgeInsets(top: 0, left: radius, bottom: 0, right: radius)
                mask.resizingMode = .stretch
                maskImage = mask
                window?.invalidateShadow()
            }
        }
    }
}

struct RecordingBarDivider: View {
    var body: some View {
        Rectangle().fill(SnapCatTokens.hairline).frame(width: 1, height: 21)
            .padding(.horizontal, 5).accessibilityHidden(true)
    }
}

struct RecordingLiveHUDView: View {
    let state: RecordingLiveState
    private var snapshot: RecordingSessionSnapshot { state.snapshot }
    private var paused: Bool { snapshot.state == .paused }
    private var saving: Bool { snapshot.state == .finalizing || state.stopRequested }

    var body: some View {
        HStack(spacing: 5) {
            if saving {
                Text("正在保存录屏…").font(.system(size: 13, weight: .medium))
            } else {
                HStack(spacing: 8) {
                    Circle()
                        .fill(paused ? SnapCatTokens.warningAmber : SnapCatTokens.recordingSymbol)
                        .frame(width: 9, height: 9)
                    Text(snapshot.formattedElapsedTime)
                        .font(.system(size: 15, weight: .semibold).monospacedDigit())
                        .lineLimit(1).minimumScaleFactor(0.75)
                        .frame(width: 57, alignment: .leading)
                }
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(paused ? "已暂停" : "正在录制")
                .accessibilityValue(snapshot.formattedElapsedTime)

                Button { state.actions?.toggleRecordingPause() } label: {
                    Image(systemName: paused ? "play.fill" : "pause.fill")
                        .font(.system(size: 14)).frame(width: 34, height: 34).contentShape(Circle())
                }
                .accessibilityLabel(paused ? "继续录制" : "暂停录制")
                .help(paused ? "继续录制" : "暂停录制")
                RecordingBarDivider()
                audioButton(microphone: false)
                audioButton(microphone: true)
                RecordingBarDivider()
                Button { state.stop() } label: {
                    Image(systemName: "stop.fill").font(.system(size: 13))
                        .foregroundStyle(.white).frame(width: 34, height: 34)
                        .background(SnapCatTokens.recordingCrimson, in: Circle())
                }
                .accessibilityLabel("停止录制")
                .help("停止录制")
            }
        }
        .disabled(saving)
        .buttonStyle(.plain)
        .foregroundStyle(SnapCatTokens.primaryInk)
        .padding(.leading, 16).padding(.trailing, 9)
        .frame(width: 340, height: 48)
        .background(RecordingBarSurface())
        .contentShape(Capsule())
        .gesture(WindowDragGesture())
    }

    private func audioButton(microphone: Bool) -> some View {
        let available = microphone ? snapshot.isMicrophoneAvailable : snapshot.isSystemAudioAvailable
        let muted = !available || (microphone ? snapshot.isMicrophoneMuted : snapshot.isSystemAudioMuted)
        let symbol = microphone ? (muted ? "mic.slash" : "mic") : (muted ? "speaker.slash" : "speaker.wave.2")
        let name = microphone ? "麦克风" : "系统音频"
        let label = microphone ? snapshot.microphoneDeviceName.map { "麦克风，\($0)" } ?? name : name
        let value = available ? (muted ? "已静音" : "已开启") : "未启用"
        return Button {
            if microphone { state.actions?.toggleMicrophoneMute() }
            else { state.actions?.toggleSystemAudioMute() }
        } label: {
            HStack(spacing: 8) {
                Image(systemName: symbol).font(.system(size: 15)).frame(width: 18)
                RecordingMeter(
                    bars: microphone ? snapshot.audioLevels.microphoneBars : snapshot.audioLevels.systemBars,
                    color: microphone ? SnapCatTokens.microphoneMeter : SnapCatTokens.viewfinderBlue,
                    silent: muted || paused
                )
            }
            .frame(width: 60, height: 34).contentShape(Capsule())
        }
        .disabled(!available)
        .opacity(available ? 1 : 0.45)
        .accessibilityLabel(label)
        .accessibilityValue(value)
        .help(available ? (muted ? "取消\(name)静音" : "静音\(name)") : "\(name)未启用")
    }
}

private struct RecordingMeter: View {
    let bars: [Float]
    let color: Color
    let silent: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var stepped: [Float] = []
    @State private var lastSample: ContinuousClock.Instant?

    var body: some View {
        HStack(alignment: .bottom, spacing: 2) {
            ForEach(0..<4, id: \.self) { index in
                let values = reduceMotion ? stepped : bars
                let level = values.indices.contains(index) ? CGFloat(values[index]) : 0
                Capsule()
                    .fill(silent ? SnapCatTokens.tertiaryInk : color)
                    .frame(width: 3, height: 17)
                    .scaleEffect(y: silent ? 3/17 : (3 + 14 * min(1, max(0, level))) / 17, anchor: .bottom)
                    // AudioMixer already applies the 50/140 ms RMS envelope.
                    .animation(reduceMotion || silent ? nil : .linear(duration: 0.05), value: level)
            }
        }
        .accessibilityHidden(true)
        .onChange(of: bars, initial: true) { _, _ in sample() }
        .onChange(of: reduceMotion) { _, _ in sample(force: true) }
        .onChange(of: silent) { _, _ in sample(force: true) }
    }

    private func sample(force: Bool = false) {
        guard reduceMotion else { return }
        let now = ContinuousClock.now
        if !force, let lastSample, now - lastSample < .milliseconds(250) { return }
        lastSample = now
        stepped = bars.map { ($0 * 4).rounded() / 4 }
    }
}
