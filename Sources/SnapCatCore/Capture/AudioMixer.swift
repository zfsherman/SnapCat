import AVFoundation
import os

/// Synchronous PCM operations run on the engine's media queue, never the SCStream callback queue.
/// The lock also protects standalone users and confines each stateful converter to one input.
public final class AudioMixer: Sendable {
    public enum Source: Sendable { case systemAudio, microphone }

    private let state: OSAllocatedUnfairLock<State>

    public init(captureSystemAudio: Bool = true, captureMicrophone: Bool = true) {
        state = OSAllocatedUnfairLock(uncheckedState: State(
            system: Input(enabled: captureSystemAudio), mic: Input(enabled: captureMicrophone)
        ))
    }

    public var isSystemAudioMuted: Bool {
        get { state.withLock { $0.system.muted } }
        set { state.withLock { $0.system.setMuted(newValue) } }
    }

    public var isMicrophoneMuted: Bool {
        get { state.withLock { $0.mic.muted } }
        set { state.withLock { $0.mic.setMuted(newValue) } }
    }

    public func currentLevels(at time: CMTime? = nil) -> RecordingAudioLevels {
        state.withLock {
            let system = $0.system.meter(at: time)
            let mic = $0.mic.meter(at: time)
            return RecordingAudioLevels(
                systemAudioNormalized: system.level, microphoneNormalized: mic.level,
                systemBars: system.bars, microphoneBars: mic.bars
            )
        }
    }

    public func append(sampleBuffer: CMSampleBuffer, source: Source) throws {
        guard sampleBuffer.numSamples > 0 else { return }
        guard let description = sampleBuffer.formatDescription,
              let asbd = description.audioStreamBasicDescription,
              asbd.mFormatID == kAudioFormatLinearPCM, asbd.mChannelsPerFrame >= 1,
              asbd.mSampleRate.isFinite, asbd.mSampleRate > 0,
              let audioFormat = Self.makeAudioFormat(from: description, asbd: asbd),
              let buffer = AVAudioPCMBuffer(pcmFormat: audioFormat,
                                             frameCapacity: AVAudioFrameCount(sampleBuffer.numSamples))
        else { throw RecordingError.streamFailed("不支持的 PCM 音频格式") }
        buffer.frameLength = buffer.frameCapacity
        try sampleBuffer.copyPCMData(fromRange: 0..<sampleBuffer.numSamples, into: buffer.mutableAudioBufferList)
        try append(buffer, pts: sampleBuffer.presentationTimeStamp, source: source)
    }

    private static func makeAudioFormat(
        from description: CMAudioFormatDescription,
        asbd: AudioStreamBasicDescription
    ) -> AVAudioFormat? {
        var streamDescription = asbd
        if let layoutPtr = CMAudioFormatDescriptionGetChannelLayout(description, sizeOut: nil) {
            let layout = AVAudioChannelLayout(layout: layoutPtr)
            if let format = AVAudioFormat(streamDescription: &streamDescription, channelLayout: layout),
               format.channelCount == asbd.mChannelsPerFrame {
                return format
            }
        }
        if asbd.mChannelsPerFrame <= 2 {
            return AVAudioFormat(streamDescription: &streamDescription)
        }
        guard asbd.mChannelsPerFrame <= 0xFFFF,
              let discreteLayout = AVAudioChannelLayout(
                  layoutTag: kAudioChannelLayoutTag_DiscreteInOrder | asbd.mChannelsPerFrame
              )
        else { return nil }
        return AVAudioFormat(streamDescription: &streamDescription, channelLayout: discreteLayout)
    }

    /// Interleaved Float32, including mono. Uses the same converter and timeline as live PCM.
    public func appendPCM(samples: [Float], sampleRate: Double, channels: Int, pts: CMTime, source: Source) throws {
        guard (1...2).contains(channels), !samples.isEmpty, samples.count.isMultiple(of: channels),
              sampleRate.isFinite, sampleRate > 0,
              let format = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: sampleRate,
                                         channels: AVAudioChannelCount(channels), interleaved: true),
              let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(samples.count / channels)),
              let data = buffer.floatChannelData else { throw RecordingError.streamFailed("无效的 PCM 数据") }
        buffer.frameLength = buffer.frameCapacity
        data[0].update(from: samples, count: samples.count)
        try append(buffer, pts: pts, source: source)
    }

    private func append(_ buffer: AVAudioPCMBuffer, pts: CMTime, source: Source) throws {
        guard pts.isNumeric, buffer.frameLength > 0 else { return }
        let frame = pts.convertScale(48_000, method: .roundHalfAwayFromZero).value
        try state.withLockUnchecked { state in
            if let end = state.emittedEnd {
                let duration = Int64(ceil(Double(buffer.frameLength) * 48_000 / buffer.format.sampleRate))
                guard frame + duration > end else { return }
            }
            switch source {
            case .systemAudio: try state.system.append(buffer, at: frame, format: state.format)
            case .microphone: try state.mic.append(buffer, at: frame, format: state.format)
            }
        }
    }

    public func drainMixedBuffers() throws -> [CMSampleBuffer] {
        try state.withLockUnchecked { try $0.drain(flush: false) }
    }

    /// Ends a contiguous segment. Never carry converter history across a pause.
    public func flushAll() throws -> [CMSampleBuffer] {
        try state.withLockUnchecked { state in
            let result = try state.drain(flush: true)
            state.system.reset()
            state.mic.reset()
            return result
        }
    }

    private struct Chunk {
        let start: Int64
        var samples: [Float]
        var end: Int64 { start + Int64(samples.count / 2) }
    }

    private struct Input {
        let enabled: Bool
        var muted = false
        var chunks: [Chunk] = []
        var latestEnd: Int64?
        var converter: AVAudioConverter?
        var level: Float = 0

        func meter(at time: CMTime?) -> (level: Float, bars: [Float]) {
            var value = level
            if let time, let latestEnd {
                // A disconnected or idle source may stop sending samples altogether.
                let idle = max(0, time.seconds - Double(latestEnd) / 48_000 - 0.05)
                value *= exp(-Float(idle) / 0.140)
            }
            return (value, (0..<4).map { min(1, max(0, value * 4 - Float($0))) })
        }

        mutating func reset() {
            level = 0
            converter = nil
            latestEnd = nil
            chunks.removeAll(keepingCapacity: true)
        }

        mutating func setMuted(_ value: Bool) {
            guard muted != value else { return }
            muted = value
            converter = nil
            level = 0
            if value {
                for i in chunks.indices {
                    chunks[i].samples = Array(repeating: 0, count: chunks[i].samples.count)
                }
            }
        }

        mutating func append(_ pcm: AVAudioPCMBuffer, at position: Int64, format: AVAudioFormat) throws {
            guard enabled else { return }
            let count = Double(pcm.frameLength) * format.sampleRate / pcm.format.sampleRate
            var samples: [Float]
            if muted {
                samples = Array(repeating: 0, count: Int(count.rounded()) * 2)
            } else {
                let output: AVAudioPCMBuffer
                if pcm.format == format {
                    output = pcm
                } else {
                    if converter?.inputFormat != pcm.format {
                        converter = AVAudioConverter(from: pcm.format, to: format)
                        converter?.primeMethod = .none
                        if pcm.format.channelCount == 1 { converter?.channelMap = [0, 0] }
                        if pcm.format.channelCount > 2 { converter?.channelMap = [0, 1] }
                    }
                    guard let converter,
                          let result = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(ceil(count)) + 64)
                    else { throw RecordingError.streamFailed("无法创建音频转换器") }
                    var supplied = false
                    var error: NSError?
                    let status = converter.convert(to: result, error: &error) { _, flag in
                        if supplied {
                            flag.pointee = .noDataNow
                            return nil
                        }
                        supplied = true
                        flag.pointee = .haveData
                        return pcm
                    }
                    guard status != .error else {
                        throw RecordingError.streamFailed(error?.localizedDescription ?? "音频重采样失败")
                    }
                    output = result
                }
                guard output.frameLength > 0, let data = output.floatChannelData else { return }
                samples = Array(UnsafeBufferPointer(start: data[0], count: Int(output.frameLength) * 2))
                let rms = sqrt(samples.reduce(Float.zero) { $0 + $1 * $1 } / Float(samples.count))
                let target = min(1, max(0, 1 + 20 * log10(max(rms, 0.000001)) / 48))
                let seconds = Float(output.frameLength) / 48_000
                level += (target - level) * (1 - exp(-seconds / (target > level ? 0.050 : 0.140)))
            }
            // Fractional resampling and host-clock rounding can differ by one frame.
            let start = latestEnd.flatMap { abs($0 - position) <= 1 ? $0 : nil } ?? position
            let chunk = Chunk(start: start, samples: samples)
            guard chunk.end > (latestEnd ?? .min) else { return }
            chunks.append(chunk)
            latestEnd = chunk.end
        }

        mutating func mix(into samples: inout [Float], start: Int64, end: Int64) {
            var cursor = start
            for chunk in chunks {
                if chunk.start >= end { break }
                let from = max(cursor, chunk.start)
                let to = min(end, chunk.end)
                guard from < to else { continue }
                let source = Int(from - chunk.start) * 2
                let offset = Int(from - start) * 2
                for i in 0..<Int(to - from) * 2 { samples[offset + i] += chunk.samples[source + i] }
                cursor = to
            }
            chunks.removeAll { $0.end <= end }
        }
    }

    private struct State {
        var system: Input
        var mic: Input
        var emittedEnd: Int64?
        let format = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: 48_000, channels: 2, interleaved: true)!

        mutating func drain(flush: Bool) throws -> [CMSampleBuffer] {
            guard let latest = [system.latestEnd, mic.latestEnd].compactMap({ $0 }).max() else { return [] }
            // Allow 100 ms skew, then render the available source even if the other device stalls.
            let wait = !flush && system.enabled && mic.enabled
            let common = min(system.latestEnd ?? .min, mic.latestEnd ?? .min)
            let limit = wait ? max(common, latest - 4_800) : latest
            var buffers: [CMSampleBuffer] = []
            while let first = [system.chunks.first?.start, mic.chunks.first?.start].compactMap({ $0 }).min() {
                let start = max(first, emittedEnd ?? first)
                guard start < limit else { break }
                let end = min(start + 1_024, limit)
                var samples = [Float](repeating: 0, count: Int(end - start) * 2)
                system.mix(into: &samples, start: start, end: end)
                mic.mix(into: &samples, start: start, end: end)
                for i in samples.indices { samples[i] = tanh(samples[i]) }
                buffers.append(try AudioMixer.makeBuffer(samples, pts: CMTime(value: start, timescale: 48_000),
                                                         format: format.formatDescription))
                emittedEnd = end
            }
            return buffers
        }
    }

    /// Shared 48 kHz stereo Float32 representation for both mixed PCM and writer gap filling.
    static func makeBuffer(_ samples: [Float], pts: CMTime, format: CMAudioFormatDescription) throws -> CMSampleBuffer {
        let timing = CMSampleTimingInfo(duration: CMTime(value: 1, timescale: 48_000),
                                        presentationTimeStamp: pts,
                                        decodeTimeStamp: .invalid)
        let buffer = try CMSampleBuffer(dataBuffer: nil, dataReady: false, formatDescription: format,
                                        numSamples: samples.count / 2, sampleTimings: [timing],
                                        sampleSizes: [8], makeDataReadyHandler: { _ in noErr })
        try samples.withUnsafeBytes { bytes in
            var list = AudioBufferList(mNumberBuffers: 1, mBuffers: AudioBuffer(
                mNumberChannels: 2, mDataByteSize: UInt32(bytes.count), mData: UnsafeMutableRawPointer(mutating: bytes.baseAddress)
            ))
            try buffer.setDataBuffer(fromAudioBufferList: &list)
        }
        guard CMSampleBufferSetDataReady(buffer) == noErr else { throw CMSampleBuffer.Error.bufferNotReady }
        return buffer
    }
}
