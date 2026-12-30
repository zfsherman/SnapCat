import AppKit
import SnapCatCore
import SwiftUI

/// 488×126 read-only recording micro-preview stage inside Preferences > 录屏与音频.
/// Reflects FPS, system audio, microphone, countdown, floating bar, and cursor settings
/// synchronously without requesting TCC permissions or starting capture.
public struct LiveRecordingPreviewView: View {
    public let settings: AppSettings
    public let selectedMicrophoneName: String?

    @Environment(\.colorScheme) private var colorScheme

    @Environment(\.popoverAppearance) private var palette
    @Environment(\.accessibilityReduceMotion) private var systemReduceMotion
    private var reduceMotion: Bool { systemReduceMotion || palette.reduceMotion }

    public init(settings: AppSettings, selectedMicrophoneName: String? = nil) {
        self.settings = settings
        self.selectedMicrophoneName = selectedMicrophoneName
    }

    private var audioSummary: String {
        switch (settings.defaultCaptureSystemAudio, settings.defaultCaptureMicrophone) {
        case (true, true): return "系统音频 + 麦克风"
        case (true, false): return "系统音频"
        case (false, true): return "麦克风"
        case (false, false): return "无音频"
        }
    }

    private var specText: String {
        "H.264 · \(settings.recordingFPS.displayLabel) · \(audioSummary)"
    }

    private var specAccessibilityValue: String {
        if settings.defaultCaptureMicrophone, let mic = selectedMicrophoneName, !mic.isEmpty {
            return "\(specText)，输入设备 \(mic)"
        }
        return specText
    }

    public var body: some View {
        ZStack {
            // Centered miniature code editor window (APIClient.swift)
            codeWindowMock
                .offset(y: 4)

            // Cursor positioned on the blank line below `let baseURL: URL`
            // Slightly shifted right when countdown ring is active
            if settings.showCursorInRecording {
                NativeArrowCursorImage()
                    #if SWIFT_PACKAGE && DEBUG
                    .modifier(MotionSample(name: "cursor", x: settings.countdownEnabled ? 32 : -4))
                    #endif
                    .offset(
                        x: settings.countdownEnabled ? 32 : -4,
                        y: 16
                    )
                    .transition(.opacity)
            }

            // Countdown ring
            if settings.countdownEnabled {
                ZStack {
                    Circle()
                        .fill(Color(nsColor: NSColor(srgbRed: 0.09, green: 0.10, blue: 0.12, alpha: 0.68)))
                        .frame(width: 48, height: 48)
                    Circle()
                        .strokeBorder(Color.white.opacity(0.45), lineWidth: 1.5)
                        .frame(width: 48, height: 48)
                    Text("3")
                        .font(.system(size: 24, weight: .semibold))
                        .monospacedDigit()
                        .foregroundStyle(Color.white)
                }
                .transition(reduceMotion ? .identity : .scale(scale: 0.88).combined(with: .opacity))
                .accessibilityLabel("录制前倒计时 3 秒预览")
            }

            // Top-left spec badge
            VStack {
                HStack {
                    HStack(spacing: 0) {
                        Text("H.264 · ")
                        Text(settings.recordingFPS.displayLabel)
                            .contentTransition(reduceMotion ? .identity : .numericText())
                        Text(" · \(audioSummary)")
                    }
                    .accessibilityElement(children: .ignore)
                    .font(.system(size: 10.5, weight: .semibold))
                    .monospacedDigit()
                    .foregroundStyle(SnapCatTokens.primaryInk)
                    .padding(.horizontal, 9)
                    .padding(.vertical, 4)
                    .background(
                        Capsule(style: .continuous)
                            .fill(SnapCatTokens.hudSurface)
                    )
                    .overlay(
                        Capsule(style: .continuous)
                            .strokeBorder(SnapCatTokens.hairline, lineWidth: 0.8)
                    )
                    .shadow(color: Color.black.opacity(0.10), radius: 4, x: 0, y: 2)
                    .help(specAccessibilityValue)
                    .accessibilityLabel(specAccessibilityValue)

                    Spacer(minLength: 0)
                }
                Spacer(minLength: 0)
            }
            .padding(10)

            // Bottom-right miniature floating control bar
            if settings.showFloatingControlBar {
                VStack {
                    Spacer(minLength: 0)
                    HStack {
                        Spacer(minLength: 0)
                        miniControlBar
                    }
                }
                .padding(10)
                .transition(reduceMotion ? .identity : .offset(y: 4).combined(with: .opacity))
            }
        }
        .animation(reduceMotion ? nil : .spring(response: 0.22, dampingFraction: 1), value: settings)
        .frame(width: 488, height: 126)
        .background { stageBackdrop.clipped() }
        .clipShape(RoundedRectangle(cornerRadius: SnapCatTokens.Radius.group, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: SnapCatTokens.Radius.group, style: .continuous)
                .strokeBorder(SnapCatTokens.hairline, lineWidth: 1)
        )
    }

    private var stageBackdrop: some View {
        ZStack {
            if colorScheme == .dark {
                LinearGradient(
                    colors: [
                        Color(red: 0.16, green: 0.22, blue: 0.34),
                        Color(red: 0.22, green: 0.26, blue: 0.36),
                        Color(red: 0.11, green: 0.13, blue: 0.18)
                    ],
                    startPoint: .topLeading,
                    endPoint: .bottomTrailing
                )
                // Sculpted twilight ridge silhouette
                Ellipse()
                    .fill(
                        LinearGradient(
                            colors: [
                                Color(red: 0.34, green: 0.38, blue: 0.48).opacity(0.55),
                                Color(red: 0.10, green: 0.12, blue: 0.17).opacity(0.92)
                            ],
                            startPoint: .top,
                            endPoint: .bottom
                        )
                    )
                    .frame(width: 620, height: 180)
                    .offset(x: -110, y: 74)
            } else {
                LinearGradient(
                    colors: [
                        Color(red: 0.42, green: 0.54, blue: 0.68),
                        Color(red: 0.72, green: 0.60, blue: 0.52),
                        Color(red: 0.28, green: 0.22, blue: 0.18)
                    ],
                    startPoint: .topLeading,
                    endPoint: .bottomTrailing
                )
                // Warm sunlit sand dune silhouette
                Ellipse()
                    .fill(
                        LinearGradient(
                            colors: [
                                Color(red: 0.85, green: 0.58, blue: 0.30).opacity(0.88),
                                Color(red: 0.46, green: 0.27, blue: 0.12).opacity(0.95)
                            ],
                            startPoint: .topLeading,
                            endPoint: .bottomTrailing
                        )
                    )
                    .frame(width: 560, height: 165)
                    .offset(x: -120, y: 72)
                Ellipse()
                    .fill(
                        LinearGradient(
                            colors: [
                                Color(red: 0.28, green: 0.18, blue: 0.11).opacity(0.90),
                                Color(red: 0.14, green: 0.09, blue: 0.06).opacity(0.96)
                            ],
                            startPoint: .top,
                            endPoint: .bottom
                        )
                    )
                    .frame(width: 440, height: 140)
                    .offset(x: 155, y: 76)
            }
        }
    }

    private var codeWindowMock: some View {
        let isDark = colorScheme == .dark
        let winBg = isDark ? Color(red: 0.12, green: 0.13, blue: 0.15) : Color.white
        let barBg = isDark ? Color(red: 0.16, green: 0.17, blue: 0.19) : Color(red: 0.965, green: 0.97, blue: 0.98)
        let keyword = isDark ? Color(red: 0.98, green: 0.45, blue: 0.67) : Color(red: 0.65, green: 0.15, blue: 0.52)
        let typeColor = isDark ? Color(red: 0.78, green: 0.64, blue: 1.0) : Color(red: 0.38, green: 0.24, blue: 0.65)
        let plainText = isDark ? Color(red: 0.89, green: 0.91, blue: 0.94) : Color(red: 0.14, green: 0.16, blue: 0.20)

        return VStack(spacing: 0) {
            HStack(spacing: 5) {
                Circle().fill(Color(red: 1.0, green: 0.37, blue: 0.34)).frame(width: 6.5, height: 6.5)
                Circle().fill(Color(red: 1.0, green: 0.74, blue: 0.18)).frame(width: 6.5, height: 6.5)
                Circle().fill(Color(red: 0.16, green: 0.78, blue: 0.25)).frame(width: 6.5, height: 6.5)
                Spacer()
                Text("APIClient.swift")
                    .font(.system(size: 8.5, weight: .semibold))
                    .foregroundStyle(isDark ? Color.white.opacity(0.82) : Color.black.opacity(0.75))
                Spacer()
                Color.clear.frame(width: 28, height: 6)
            }
            .padding(.horizontal, 8)
            .frame(height: 20)
            .background(barBg)

            Divider().opacity(isDark ? 0.15 : 0.6)

            VStack(alignment: .leading, spacing: 2.5) {
                HStack(spacing: 0) {
                    Text("struct ").foregroundStyle(keyword)
                    Text("APIClient").foregroundStyle(typeColor)
                    Text(" {").foregroundStyle(plainText)
                }
                HStack(spacing: 0) {
                    Text("    let ").foregroundStyle(keyword)
                    Text("baseURL: ").foregroundStyle(plainText)
                    Text("URL").foregroundStyle(typeColor)
                }
                Text(" ")
                HStack(spacing: 0) {
                    Text("    let ").foregroundStyle(keyword)
                    Text("timeout: ").foregroundStyle(plainText)
                    Text("TimeInterval").foregroundStyle(typeColor)
                }
                Text("}").foregroundStyle(plainText)
            }
            .font(.system(size: 8.5, weight: .regular, design: .monospaced))
            .padding(.horizontal, 10)
            .padding(.vertical, 8)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .background(winBg)
        }
        .frame(width: 196, height: 102)
        .clipShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 7, style: .continuous)
                .strokeBorder(Color.black.opacity(isDark ? 0.45 : 0.14), lineWidth: 0.7)
        )
        .shadow(color: Color.black.opacity(isDark ? 0.45 : 0.22), radius: 10, x: 0, y: 4)
        .accessibilityHidden(true)
    }

    private var miniControlBar: some View {
        let timerText = settings.countdownEnabled ? "00:00" : "00:12"

        return HStack(spacing: 6) {
            Circle()
                .fill(SnapCatTokens.recordingSymbol)
                .frame(width: 5.5, height: 5.5)

            Text(timerText)
                .font(.system(size: 10, weight: .semibold))
                .monospacedDigit()
                .foregroundStyle(SnapCatTokens.primaryInk)

            HStack(spacing: 4) {
                if settings.defaultCaptureSystemAudio {
                    AudioMeterMiniBars(color: SnapCatTokens.viewfinderBlue, heights: [5, 10, 7, 4])
                        .transition(.opacity)
                }
                if settings.defaultCaptureMicrophone {
                    AudioMeterMiniBars(color: SnapCatTokens.microphoneMeter, heights: [4, 8, 11, 6])
                        .transition(.opacity)
                }
                if !settings.defaultCaptureSystemAudio && !settings.defaultCaptureMicrophone {
                    // Neutral zero baseline when both audio tracks are off
                    AudioMeterMiniBars(color: SnapCatTokens.tertiaryInk.opacity(0.55), heights: [1.5, 1.5, 1.5, 1.5])
                        .transition(.opacity)
                }
            }

            ZStack {
                Circle()
                    .fill(SnapCatTokens.recordingCrimson)
                    .frame(width: 18, height: 18)
                Image(systemName: "stop.fill")
                    .font(.system(size: 7, weight: .bold))
                    .foregroundStyle(Color.white)
            }
        }
        .padding(.leading, 8)
        .padding(.trailing, 4)
        .padding(.vertical, 3.5)
        .background(
            Capsule(style: .continuous)
                .fill(SnapCatTokens.hudSurface)
        )
        .overlay(
            Capsule(style: .continuous)
                .strokeBorder(SnapCatTokens.hairline, lineWidth: 0.8)
        )
        .shadow(color: Color.black.opacity(0.18), radius: 6, x: 0, y: 2)
        .accessibilityHidden(true)
    }
}

/// Crisp 4-bar miniature audio meter matching DESIGN.md blue (system) / green (mic) specs.
public struct AudioMeterMiniBars: View {
    public let color: Color
    public let heights: [CGFloat]

    public init(color: Color, heights: [CGFloat]) {
        self.color = color
        self.heights = heights
    }

    public var body: some View {
        HStack(alignment: .bottom, spacing: 1.5) {
            ForEach(Array(heights.enumerated()), id: \.offset) { _, h in
                RoundedRectangle(cornerRadius: 0.8, style: .continuous)
                    .fill(color)
                    .frame(width: 2, height: max(1.5, h))
            }
        }
        .frame(height: 11, alignment: .bottom)
    }
}

private struct NativeArrowCursorImage: View {
    var body: some View {
        let image = NSCursor.arrow.image
        Image(nsImage: image)
            .resizable()
            .interpolation(.high)
            .scaledToFit()
            .frame(width: 21, height: 21)
            .shadow(color: Color.black.opacity(0.28), radius: 2, x: 0.5, y: 1.5)
            .accessibilityHidden(true)
    }
}
