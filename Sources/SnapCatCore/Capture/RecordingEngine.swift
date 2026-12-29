import AVFoundation
import Observation
import ScreenCaptureKit
import os

@MainActor @Observable
public final class RecordingEngine {
    public private(set) var snapshot = RecordingSessionSnapshot() {
        didSet { onSnapshotChange?(snapshot) }
    }
    @ObservationIgnored public var onSnapshotChange: (@MainActor (RecordingSessionSnapshot) -> Void)?
    @ObservationIgnored private var stream: SCStream?
    @ObservationIgnored private var output: RecordingOutput?
    @ObservationIgnored private var timer: Task<Void, Never>?
    @ObservationIgnored private var pendingError: RecordingError?

    public init() {}

    public func startRecording(config: RecordingSessionConfig, outputFileURL: URL) async throws {
        switch snapshot.state {
        case .idle, .error: break
        default: throw RecordingError.invalidState
        }
        snapshot = RecordingSessionSnapshot(
            state: .preparing, isSystemAudioAvailable: config.captureSystemAudio,
            isSystemAudioMuted: !config.captureSystemAudio, isMicrophoneAvailable: config.captureMicrophone,
            isMicrophoneMuted: !config.captureMicrophone, outputDirectory: outputFileURL.deletingLastPathComponent()
        )
        pendingError = nil
        do {
            let selectedMicrophone: AVCaptureDevice?
            if config.captureMicrophone, let id = config.microphoneDeviceID, !id.isEmpty {
                guard let device = AVCaptureDevice(uniqueID: id), device.isConnected, device.hasMediaType(.audio) else {
                    throw RecordingError.streamFailed("麦克风已断开。请选择其他设备。")
                }
                selectedMicrophone = device
            } else {
                selectedMicrophone = nil
            }
            let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: false)
            let (filter, settings) = try Self.captureSettings(config, content: content)
            let width = settings.width
            let height = settings.height
            let writer = try await Task.detached(priority: .userInitiated) {
                try RecordingWriter(outputFileURL: outputFileURL, width: width, height: height,
                                    fps: config.fps, includeAudio: config.captureMicrophone || config.captureSystemAudio)
            }.value
            let output = RecordingOutput(writer: writer, config: config) { [weak self] source, error in
                guard let self, self.output === source else { return }
                if self.snapshot.state == .preparing {
                    self.pendingError = error
                } else if self.snapshot.state == .recording || self.snapshot.state == .paused {
                    _ = try? await self.finish(interruption: error)
                }
            }
            self.output = output
            let stream = SCStream(filter: filter, configuration: settings, delegate: output)
            self.stream = stream
            try stream.addStreamOutput(output, type: .screen, sampleHandlerQueue: output.callbacks)
            if config.captureSystemAudio {
                try stream.addStreamOutput(output, type: .audio, sampleHandlerQueue: output.callbacks)
            }
            if config.captureMicrophone {
                try stream.addStreamOutput(output, type: .microphone, sampleHandlerQueue: output.callbacks)
                if let selectedMicrophone, !selectedMicrophone.isConnected {
                    throw RecordingError.streamFailed("麦克风已断开。请选择其他设备。")
                }
                snapshot.microphoneDeviceName = (selectedMicrophone ?? AVCaptureDevice.default(for: .audio))?.localizedName
            }
            try await stream.startCapture()
            if let pendingError { throw pendingError }
            timer = Task { [weak self] in
                while !Task.isCancelled {
                    try? await Task.sleep(for: .milliseconds(67))
                    guard !Task.isCancelled, let self else { return }
                    self.updateMeters()
                }
            }
            snapshot.state = .recording
        } catch {
            let failure = Self.recordingError(error)
            if let stream { try? await stream.stopCapture() }
            let url = try? await output?.finishResult(at: now).result.get()
            self.stream = nil
            self.output = nil
            snapshot.lastSavedFileURL = url
            snapshot.state = .error(message: failure.localizedDescription)
            throw failure
        }
    }

    public func pauseRecording() {
        guard snapshot.state == .recording else { return }
        output?.pause(at: now)
        var value = snapshot
        value.state = .paused
        value.audioLevels = .silent
        snapshot = value
    }

    public func resumeRecording() {
        guard snapshot.state == .paused else { return }
        output?.resume(at: now)
        snapshot.state = .recording
    }

    public func toggleSystemAudioMute() {
        guard snapshot.isSystemAudioAvailable, snapshot.state == .recording || snapshot.state == .paused else { return }
        var value = snapshot
        value.isSystemAudioMuted.toggle()
        output?.mute(.systemAudio, value.isSystemAudioMuted)
        value.audioLevels.systemAudioNormalized = 0
        value.audioLevels.systemBars = RecordingAudioLevels.silent.systemBars
        snapshot = value
    }

    public func toggleMicrophoneMute() {
        guard snapshot.isMicrophoneAvailable, snapshot.state == .recording || snapshot.state == .paused else { return }
        var value = snapshot
        value.isMicrophoneMuted.toggle()
        output?.mute(.microphone, value.isMicrophoneMuted)
        value.audioLevels.microphoneNormalized = 0
        value.audioLevels.microphoneBars = RecordingAudioLevels.silent.microphoneBars
        snapshot = value
    }

    public func stopRecording() async throws -> URL {
        try await finish(interruption: nil)
    }

    private var now: CMTime {
        CMClockGetTime(stream?.synchronizationClock ?? CMClockGetHostTimeClock())
    }

    private func updateMeters() {
        guard let output else { return }
        output.poll(at: now) { [weak self, weak output] seconds, levels in
            guard let self, let output, self.output === output, self.snapshot.state == .recording else { return }
            var value = self.snapshot
            value.elapsedSeconds = seconds
            value.audioLevels = levels
            if value.isSystemAudioMuted {
                value.audioLevels.systemAudioNormalized = 0
                value.audioLevels.systemBars = RecordingAudioLevels.silent.systemBars
            }
            if value.isMicrophoneMuted {
                value.audioLevels.microphoneNormalized = 0
                value.audioLevels.microphoneBars = RecordingAudioLevels.silent.microphoneBars
            }
            self.snapshot = value
        }
    }

    private func finish(interruption: RecordingError?) async throws -> URL {
        guard snapshot.state == .recording || snapshot.state == .paused,
              let stream, let output else { throw RecordingError.invalidState }
        let end = now
        timer?.cancel()
        timer = nil
        snapshot.state = .finalizing
        snapshot.audioLevels = .silent
        var failure = interruption
        do { try await stream.stopCapture() } catch { failure = failure ?? Self.recordingError(error) }
        let (result, audioFailure) = await output.finishResult(at: end)
        failure = failure ?? audioFailure
        self.stream = nil
        self.output = nil
        return try publishFinish(result, failure: failure)
    }

    /// A salvaged file is useful even when the session ended with an error.
    func publishFinish(_ result: Result<URL, RecordingError>, failure: RecordingError?) throws -> URL {
        var value = snapshot
        switch result {
        case .success(let url):
            value.lastSavedFileURL = url
            value.state = failure.map { .error(message: $0.localizedDescription) } ?? .idle
            snapshot = value
            if let failure { throw failure }
            return url
        case .failure(let error):
            value.state = .error(message: (failure ?? error).localizedDescription)
            snapshot = value
            throw failure ?? error
        }
    }

    private static func recordingError(_ error: Error) -> RecordingError {
        if let failure = error as? RecordingError { return failure }
        if let scError = error as? SCStreamError, scError.code == .userDeclined { return .permissionDenied }
        return .streamFailed(error.localizedDescription)
    }

    private static func captureSettings(
        _ config: RecordingSessionConfig, content: SCShareableContent
    ) throws -> (SCContentFilter, SCStreamConfiguration) {
        let filter: SCContentFilter
        let settings = SCStreamConfiguration()
        let size: CGSize
        let pid = ProcessInfo.processInfo.processIdentifier
        let ids = Set(config.excludedWindowIDs)
        switch config.target {
        case .window(let id, _, _, _):
            guard let window = content.windows.first(where: { $0.windowID == id }),
                  window.owningApplication?.processID != pid, !ids.contains(id) else {
                throw RecordingError.targetUnavailable
            }
            filter = SCContentFilter(desktopIndependentWindow: window)
            settings.ignoreShadowsSingleWindow = true
            size = window.frame.size
        case .fullDisplay(let id, _), .region(let id, _):
            guard let display = content.displays.first(where: { $0.displayID == id }) else {
                throw RecordingError.targetUnavailable
            }
            let excluded = content.windows.filter { ids.contains($0.windowID) || $0.owningApplication?.processID == pid }
            // The live HUD may be created *after* discovery. Exclude its whole process when
            // available, retaining the explicit window filter for missing owner metadata.
            if let app = content.applications.first(where: { $0.processID == pid }),
               excluded.allSatisfy({ $0.owningApplication?.processID == pid }) {
                filter = SCContentFilter(display: display, excludingApplications: [app], exceptingWindows: [])
            } else {
                filter = SCContentFilter(display: display, excludingWindows: excluded)
            }
            let bounds = CGRect(origin: .zero, size: display.frame.size)
            if case .region(_, let rect) = config.target {
                let crop = bounds.intersection(rect.standardized)
                guard !crop.isEmpty else { throw RecordingError.targetUnavailable }
                settings.sourceRect = crop
                size = crop.size
            } else {
                size = bounds.size
            }
        }
        let scale = max(1, CGFloat(filter.pointPixelScale))
        let aligned = RecordingWriter.alignedEvenDimensions(
            width: Int((size.width * scale).rounded()), height: Int((size.height * scale).rounded())
        )
        settings.width = aligned.width
        settings.height = aligned.height
        settings.minimumFrameInterval = CMTime(value: 1, timescale: CMTimeScale(config.fps.rawValue))
        settings.pixelFormat = kCVPixelFormatType_32BGRA
        settings.queueDepth = 6
        settings.showsCursor = config.showCursor
        settings.capturesAudio = config.captureSystemAudio
        settings.excludesCurrentProcessAudio = true
        settings.sampleRate = 48_000
        settings.channelCount = 2
        settings.captureMicrophone = config.captureMicrophone
        if config.captureMicrophone, let id = config.microphoneDeviceID, !id.isEmpty {
            settings.microphoneCaptureDeviceID = id
        }
        return (filter, settings)
    }
}

/// All mutable fields below belong to 'media'. The SCStream callback only retains and
/// transfers a read-only sample; conversion, encoding and window liveness checks run separately.
private final class RecordingOutput: NSObject, SCStreamDelegate, SCStreamOutput, @unchecked Sendable {
    private struct Sample: @unchecked Sendable {
        let buffer: CMSampleBuffer
    }

    let callbacks = DispatchQueue(label: "SnapCat.stream.callbacks", qos: .userInitiated)
    private let media = DispatchQueue(label: "SnapCat.recording.media", qos: .userInitiated, autoreleaseFrequency: .workItem)
    // Screen surfaces are scarce. Bound retained samples even if the encoder stalls.
    private let pending = OSAllocatedUnfairLock(initialState: 0)
    private let writer: RecordingWriter
    private let mixer: AudioMixer
    private let windowID: CGWindowID?
    private let onError: @MainActor @Sendable (RecordingOutput, RecordingError) async -> Void
    private var paused = false
    private var firstVideo: CMTime?
    private var resumeFloor: CMTime?
    private var closed = false
    private var nextWindowCheck = CMTime.zero

    init(writer: RecordingWriter, config: RecordingSessionConfig,
         onError: @escaping @MainActor @Sendable (RecordingOutput, RecordingError) async -> Void) {
        self.writer = writer
        mixer = AudioMixer(captureSystemAudio: config.captureSystemAudio, captureMicrophone: config.captureMicrophone)
        if case .window(let id, _, _, _) = config.target { windowID = id } else { windowID = nil }
        self.onError = onError
    }

    func stream(_ stream: SCStream, didStopWithError error: Error) {
        let failure = RecordingError.streamFailed(error.localizedDescription)
        media.async { self.fail(failure) }
    }

    func stream(_ stream: SCStream, didOutputSampleBuffer sampleBuffer: CMSampleBuffer, of type: SCStreamOutputType) {
        let accepted = pending.withLock { count in
            guard count < 64 else { return false }
            count += 1
            return true
        }
        guard accepted else { return }
        let sample = Sample(buffer: sampleBuffer)
        media.async { [self] in
            defer { pending.withLock { $0 -= 1 } }
            let buffer = sample.buffer
            guard !closed, !paused, buffer.isValid, buffer.dataReadiness == .ready,
                  buffer.presentationTimeStamp.isNumeric,
                  resumeFloor.map({ buffer.presentationTimeStamp >= $0 }) ?? true else { return }
            do {
                switch type {
                case .screen:
                    guard let attachments = CMSampleBufferGetSampleAttachmentsArray(buffer, createIfNecessary: false)
                            as? [[SCStreamFrameInfo: Any]],
                          let raw = attachments.first?[.status] as? Int,
                          let status = SCFrameStatus(rawValue: raw), status == .complete || status == .started else { return }
                    if try writer.appendVideo(buffer), firstVideo == nil { firstVideo = buffer.presentationTimeStamp }
                case .audio, .microphone:
                    guard firstVideo != nil else { return }
                    try mixer.append(sampleBuffer: buffer, source: type == .audio ? .systemAudio : .microphone)
                    try writeAudio(flush: false)
                @unknown default: break
                }
            } catch { fail(.streamFailed(error.localizedDescription)) }
        }
    }

    private func writeAudio(flush: Bool) throws {
        let samples = try flush ? mixer.flushAll() : mixer.drainMixedBuffers()
        for buffer in samples { try writer.appendAudio(buffer) }
    }

    private func fail(_ error: RecordingError) {
        guard !closed else { return }
        closed = true
        Task { await onError(self, error) }
    }

    func pause(at time: CMTime) {
        media.async { [self] in
            guard !closed, !paused else { return }
            do { try writeAudio(flush: true) } catch { fail(.streamFailed(error.localizedDescription)) }
            paused = true
            writer.pause(at: time)
        }
    }

    func resume(at time: CMTime) {
        media.async { [self] in
            guard !closed, paused else { return }
            let duration = writer.resume(at: time)
            if let firstVideo { self.firstVideo = firstVideo + duration }
            paused = false
            resumeFloor = time
        }
    }

    func mute(_ source: AudioMixer.Source, _ value: Bool) {
        media.async { [self] in
            switch source {
            case .systemAudio: mixer.isSystemAudioMuted = value
            case .microphone: mixer.isMicrophoneMuted = value
            }
        }
    }

    func poll(at time: CMTime, deliver: @escaping @MainActor @Sendable (TimeInterval, RecordingAudioLevels) -> Void) {
        media.async { [self] in
            guard !closed else { return }
            if let windowID, time >= nextWindowCheck {
                nextWindowCheck = time + CMTime(value: 1, timescale: 2)
                if let windows = CGWindowListCopyWindowInfo(.optionIncludingWindow, windowID) as? [NSDictionary],
                   windows.isEmpty {
                    fail(.targetUnavailable)
                    return
                }
            }
            guard !paused, let firstVideo else { return }
            let levels = mixer.currentLevels(at: time)
            let seconds = max(0, (time - firstVideo).seconds)
            Task { @MainActor in deliver(seconds, levels) }
        }
    }

    func finishResult(at end: CMTime) async -> (result: Result<URL, RecordingError>, audioFailure: RecordingError?) {
        // Fence both queues after stopCapture so the tail cannot race markAsFinished.
        let audioFailure: RecordingError? = await withCheckedContinuation { continuation in
            callbacks.async {
                self.media.async {
                    self.closed = true
                    do {
                        try self.writeAudio(flush: true)
                        continuation.resume(returning: nil)
                    } catch {
                        // Report the audio error but still salvage any valid video.
                        continuation.resume(returning: .streamFailed(error.localizedDescription))
                    }
                }
            }
        }
        do {
            return (.success(try await writer.finish(at: end)), audioFailure)
        } catch {
            return (.failure(error as? RecordingError ?? .writerFinishFailed(error.localizedDescription)), audioFailure)
        }
    }
}
