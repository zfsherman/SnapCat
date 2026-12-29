import AVFoundation
import os

/// Push-based real-time writer. Append returns false on backpressure or a discarded frame.
/// A single lock orders both tracks, pause boundaries and admission to finishWriting.
public final class RecordingWriter: Sendable {
    private let state: OSAllocatedUnfairLock<State>

    public static func alignedEvenDimensions(width: Int, height: Int) -> (width: Int, height: Int) {
        (max(2, width & ~1), max(2, height & ~1))
    }

    public init(outputFileURL: URL, width: Int, height: Int, fps: RecordingFPS, includeAudio: Bool) throws {
        let size = Self.alignedEvenDimensions(width: width, height: height)
        let writer: AVAssetWriter
        do {
            writer = try AVAssetWriter(outputURL: outputFileURL, fileType: .mp4)
        } catch {
            throw RecordingError.writerSetupFailed(error.localizedDescription)
        }
        writer.shouldOptimizeForNetworkUse = true
        let rate = fps.rawValue
        let bitRate = max(2_000_000, min(100_000_000, Int(Double(size.width * size.height * rate) * 0.16)))
        let video = AVAssetWriterInput(mediaType: .video, outputSettings: [
            AVVideoCodecKey: AVVideoCodecType.h264,
            AVVideoWidthKey: size.width,
            AVVideoHeightKey: size.height,
            AVVideoCompressionPropertiesKey: [
                AVVideoAverageBitRateKey: bitRate,
                AVVideoExpectedSourceFrameRateKey: rate,
                AVVideoMaxKeyFrameIntervalKey: rate * 2,
                AVVideoAllowFrameReorderingKey: false,
                AVVideoProfileLevelKey: AVVideoProfileLevelH264HighAutoLevel
            ] as [String: Any]
        ])
        video.expectsMediaDataInRealTime = true
        guard writer.canAdd(video) else { throw RecordingError.writerSetupFailed("无法添加 H.264 视频轨") }
        writer.add(video)
        let adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: video, sourcePixelBufferAttributes: nil)
        var audio: AVAssetWriterInput?
        if includeAudio {
            let input = AVAssetWriterInput(mediaType: .audio, outputSettings: [
                AVFormatIDKey: kAudioFormatMPEG4AAC, AVSampleRateKey: 48_000,
                AVNumberOfChannelsKey: 2, AVEncoderBitRateKey: 192_000
            ])
            input.expectsMediaDataInRealTime = true
            guard writer.canAdd(input) else { throw RecordingError.writerSetupFailed("无法添加 AAC 音频轨") }
            writer.add(input)
            audio = input
        }
        guard writer.startWriting() else {
            throw RecordingError.writerSetupFailed(writer.error?.localizedDescription ?? "无法开始写入 MP4")
        }
        state = OSAllocatedUnfairLock(uncheckedState: State(
            writer: writer, video: video, adaptor: adaptor, audio: audio,
            frameDuration: CMTime(value: 1, timescale: CMTimeScale(rate))
        ))
    }

    private struct State {
        let writer: AVAssetWriter
        let video: AVAssetWriterInput
        let adaptor: AVAssetWriterInputPixelBufferAdaptor
        let audio: AVAssetWriterInput?
        let frameDuration: CMTime
        var sessionStartPTS: CMTime?
        var pauseStartPTS: CMTime?
        var pausedAccumulatedDuration = CMTime.zero
        var lastAppendedVideoPTS: CMTime?
        var lastAppendedAudioPTS: CMTime?
        var audioEnd: CMTime?
        var resumeFloor: CMTime?
        var finishTask: Task<URL, Error>?

        var failure: RecordingError {
            .writerFinishFailed(writer.error?.localizedDescription ?? "无法写入音视频数据")
        }

        func adjusted(_ pts: CMTime) throws -> CMTime? {
            guard finishTask == nil, pauseStartPTS == nil, pts.isNumeric else { return nil }
            guard writer.status == .writing else { throw failure }
            return pts - pausedAccumulatedDuration
        }

        mutating func writePCM(_ sample: CMSampleBuffer, to input: AVAssetWriterInput) throws -> Bool {
            guard lastAppendedAudioPTS.map({ sample.presentationTimeStamp > $0 }) ?? true,
                  input.isReadyForMoreMediaData else { return false }
            guard input.append(sample) else { throw failure }
            lastAppendedAudioPTS = sample.presentationTimeStamp
            audioEnd = sample.presentationTimeStamp + CMTime(value: Int64(sample.numSamples), timescale: 48_000)
            return true
        }
    }

    @discardableResult
    public func appendVideo(_ sampleBuffer: CMSampleBuffer) throws -> Bool {
        guard let image = sampleBuffer.imageBuffer else { return false }
        return try appendVideo(image, pts: sampleBuffer.presentationTimeStamp)
    }

    @discardableResult
    public func appendVideo(_ pixelBuffer: CVPixelBuffer, pts: CMTime) throws -> Bool {
        try state.withLockUnchecked { state in
            guard state.resumeFloor.map({ pts >= $0 }) ?? true,
                  let time = try state.adjusted(pts),
                  state.lastAppendedVideoPTS.map({ time > $0 }) ?? true,
                  state.video.isReadyForMoreMediaData else { return false }
            if state.sessionStartPTS == nil {
                state.writer.startSession(atSourceTime: time)
                state.sessionStartPTS = time
            }
            guard state.adaptor.append(pixelBuffer, withPresentationTime: time) else { throw state.failure }
            state.lastAppendedVideoPTS = time
            return true
        }
    }

    @discardableResult
    public func appendAudio(_ sampleBuffer: CMSampleBuffer) throws -> Bool {
        try state.withLockUnchecked { state in
            guard let input = state.audio, let start = state.sessionStartPTS,
                  let pts = try state.adjusted(sampleBuffer.presentationTimeStamp),
                  let format = sampleBuffer.formatDescription, sampleBuffer.numSamples > 0 else { return false }

            // AAC encodes consecutive PCM samples. Represent timeline discontinuities in
            // the samples themselves, measuring against the actual end of accepted data.
            let floor = state.resumeFloor.map { $0 - state.pausedAccumulatedDuration } ?? start
            let earliest = max(start, floor, state.audioEnd ?? start)
            let overlap = (earliest - pts).convertScale(48_000, method: .roundHalfAwayFromZero).value
            let count = sampleBuffer.numSamples
            guard overlap < Int64(count) else { return false }
            let trim = Int(max(0, overlap))
            let first = max(earliest, pts)
            var cursor = state.audioEnd ?? first
            let distance = (first - cursor).convertScale(48_000, method: .roundHalfAwayFromZero).value
            var gap = distance > 2 ? distance : 0
            while gap > 0 {
                let frames = min(4_096, gap)
                let silence = try AudioMixer.makeBuffer([Float](repeating: 0, count: Int(frames) * 2),
                                                        pts: cursor, format: format)
                // Partial progress remains in audioEnd if the encoder applies backpressure.
                guard try state.writePCM(silence, to: input) else { return false }
                cursor = cursor + CMTime(value: frames, timescale: 48_000)
                gap -= frames
            }

            let pcm = try trim == 0 ? sampleBuffer : CMSampleBuffer(copying: sampleBuffer, forRange: trim..<count)
            let timing = CMSampleTimingInfo(duration: CMTime(value: 1, timescale: 48_000),
                                            presentationTimeStamp: cursor, decodeTimeStamp: .invalid)
            let sample = try CMSampleBuffer(copying: pcm, withNewTiming: [timing])
            return try state.writePCM(sample, to: input)
        }
    }

    /// A flush can put the encoded audio tail slightly ahead of the pause button event.
    public func pause(at pts: CMTime = CMClockGetTime(CMClockGetHostTimeClock())) {
        state.withLock { state in
            guard state.finishTask == nil, state.pauseStartPTS == nil, pts.isNumeric else { return }
            let tail = [state.lastAppendedVideoPTS, state.audioEnd].compactMap { $0 }.max()
            state.pauseStartPTS = tail.map { max(pts, $0 + state.pausedAccumulatedDuration) } ?? pts
        }
    }

    /// Return the actual cut so the HUD clock follows the same clamped boundary as the MP4.
    @discardableResult
    public func resume(at pts: CMTime = CMClockGetTime(CMClockGetHostTimeClock())) -> CMTime {
        state.withLock { state in
            guard state.finishTask == nil, let paused = state.pauseStartPTS, pts.isNumeric else { return .zero }
            let duration = state.sessionStartPTS == nil ? CMTime.zero : max(.zero, pts - paused)
            state.pausedAccumulatedDuration = state.pausedAccumulatedDuration + duration
            state.resumeFloor = pts
            state.pauseStartPTS = nil
            return duration
        }
    }

    public func finish(at pts: CMTime? = nil) async throws -> URL {
        let task = state.withLock { state in
            if let task = state.finishTask { return task }
            let task = Task { try await self.finalize(at: pts) }
            state.finishTask = task
            return task
        }
        return try await task.value
    }

    private func finalize(at pts: CMTime?) async throws -> URL {
        // finishTask has closed admission to both inputs. Only this task can now touch
        // the AVAssetWriter, and no lock is held during the asynchronous encoder drain.
        let writer = try state.withLockUnchecked { state in
            guard let last = state.lastAppendedVideoPTS else {
                state.writer.cancelWriting()
                throw RecordingError.writerFinishFailed("没有可保存的视频帧")
            }
            guard state.writer.status == .writing else { throw state.failure }
            // A static display may send no new image between the first frame and stop.
            let end = (state.pauseStartPTS ?? pts).map { $0 - state.pausedAccumulatedDuration }
            let videoEnd = last + state.frameDuration
            let finalEnd = [videoEnd, end, state.audioEnd].compactMap { $0 }.max() ?? videoEnd
            state.writer.endSession(atSourceTime: finalEnd)
            state.video.markAsFinished()
            state.audio?.markAsFinished()
            return state.writer
        }
        await writer.finishWriting()
        guard writer.status == .completed else {
            throw RecordingError.writerFinishFailed(writer.error?.localizedDescription ?? "MP4 编码未完成")
        }
        let url = writer.outputURL
        guard FileManager.default.fileExists(atPath: url.path),
              let size = try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize, size > 0 else {
            throw RecordingError.writerFinishFailed("MP4 文件不存在或为空")
        }
        return url
    }
}
