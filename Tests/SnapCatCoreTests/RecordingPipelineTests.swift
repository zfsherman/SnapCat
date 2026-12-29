import AVFoundation
import Testing
@testable import SnapCatCore

struct RecordingPipelineTests {
    private func tone(rate: Int, channels: Int, frequency: Double, frame: Int = 0) -> [Float] {
        let count = rate / 30
        return (0..<(count * channels)).map { i in
            let time = Double(frame * count + i / channels) / Double(rate)
            return 0.95 * Float(sin(2 * .pi * frequency * time))
        }
    }

    private func appendTones(_ mixer: AudioMixer, frame: Int, pts: CMTime) throws {
        try mixer.appendPCM(samples: tone(rate: 48_000, channels: 2, frequency: 440, frame: frame),
                            sampleRate: 48_000, channels: 2, pts: pts, source: .systemAudio)
        try mixer.appendPCM(samples: tone(rate: 44_100, channels: 1, frequency: 660, frame: frame),
                            sampleRate: 44_100, channels: 1, pts: pts, source: .microphone)
    }

    private func samples(_ buffers: [CMSampleBuffer]) throws -> [Float] {
        try buffers.flatMap { sample -> [Float] in
            let format = try #require(sample.formatDescription?.audioStreamBasicDescription)
            #expect(format.mSampleRate == 48_000 && format.mChannelsPerFrame == 2)
            #expect(format.mFormatID == kAudioFormatLinearPCM && format.mBitsPerChannel == 32)
            #expect(format.mFormatFlags & kAudioFormatFlagIsFloat != 0)
            #expect(format.mFormatFlags & kAudioFormatFlagIsNonInterleaved == 0)
            return try sample.withAudioBufferList { list, _ in
                let bytes = UnsafeRawBufferPointer(start: list[0].mData, count: Int(list[0].mDataByteSize))
                return Array(bytes.bindMemory(to: Float.self))
            }
        }
    }

    @Test func resamplingAlignmentAndLimiter() throws {
        let size = RecordingWriter.alignedEvenDimensions(width: 1919, height: 1079)
        #expect(size.width == 1918 && size.height == 1078)
        let small = RecordingWriter.alignedEvenDimensions(width: -1, height: 1)
        #expect(small.width == 2 && small.height == 2)
        let mixer = AudioMixer()
        try appendTones(mixer, frame: 0, pts: .zero)
        let buffers = try mixer.flushAll()
        let mixed = try samples(buffers)
        #expect(abs(mixed.count - 3200) <= 4)
        #expect(mixed.allSatisfy { abs($0) <= 1 })
        #expect(mixed.contains { abs($0) > 0.9 })
        var next = CMTime.zero
        for buffer in buffers {
            #expect(buffer.presentationTimeStamp == next)
            next = next + buffer.duration
        }
        let mono = AudioMixer(captureSystemAudio: false)
        try mono.appendPCM(samples: tone(rate: 44_100, channels: 1, frequency: 660),
                           sampleRate: 44_100, channels: 1, pts: .zero, source: .microphone)
        let stereo = try samples(mono.flushAll())
        #expect(abs(stereo.count - 3200) <= 4)
        #expect(stereo.contains { abs($0) > 0.5 })
        #expect(stride(from: 0, to: stereo.count, by: 2).allSatisfy { stereo[$0] == stereo[$0 + 1] })
    }

    @Test func muteClearsPendingSamplesAndMeters() throws {
        for system in [true, false] {
            let mixer = AudioMixer(captureSystemAudio: system, captureMicrophone: !system)
            try appendTones(mixer, frame: 0, pts: .zero)
            let levels = mixer.currentLevels()
            #expect((system ? levels.systemAudioNormalized : levels.microphoneNormalized) > 0)
            #expect((system ? levels.systemBars : levels.microphoneBars).count == 4)
            if system { mixer.isSystemAudioMuted = true } else { mixer.isMicrophoneMuted = true }
            #expect(mixer.currentLevels() == .silent)
            try appendTones(mixer, frame: 1, pts: CMTime(value: 1, timescale: 30))
            let muted = try samples(mixer.drainMixedBuffers())
            #expect(!muted.isEmpty && muted.allSatisfy { $0 == 0 })
            #expect(mixer.currentLevels() == .silent)
            mixer.isSystemAudioMuted = false
            mixer.isMicrophoneMuted = false
            try appendTones(mixer, frame: 2, pts: CMTime(value: 2, timescale: 30))
            #expect(try samples(mixer.flushAll()).contains { abs($0) > 0.5 })
        }
    }

    @Test(arguments: [true, false])
    func nativePCMFormats(interleaved: Bool) throws {
        for type in [AVAudioCommonFormat.pcmFormatInt16, .pcmFormatFloat32] {
            for channels: AVAudioChannelCount in [1, 2, 4] {
                let tag = channels == 4 ? kAudioChannelLayoutTag_Quadraphonic
                    : channels == 2 ? kAudioChannelLayoutTag_Stereo : kAudioChannelLayoutTag_Mono
                let layout = try #require(AVAudioChannelLayout(layoutTag: tag))
                let format = AVAudioFormat(commonFormat: type, sampleRate: 44_100,
                                           interleaved: interleaved, channelLayout: layout)
                let input = try #require(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 441))
                input.frameLength = 441
                for channel in 0..<Int(channels) {
                    for index in 0..<441 {
                        let pointer = interleaved ? 0 : channel
                        let offset = interleaved ? index * Int(channels) + channel : index
                        let value: Float = channel == 0 ? 0.5 : (channel == 1 ? -0.5 : 0)
                        input.int16ChannelData?[pointer][offset] = Int16(value * 32_767)
                        input.floatChannelData?[pointer][offset] = value
                    }
                }
                let timing = CMSampleTimingInfo(duration: CMTime(value: 1, timescale: 44_100),
                                                presentationTimeStamp: .zero, decodeTimeStamp: .invalid)
                let buffer = try CMSampleBuffer(dataBuffer: nil, dataReady: false, formatDescription: format.formatDescription,
                                                numSamples: 441, sampleTimings: [timing],
                                                sampleSizes: [Int(format.streamDescription.pointee.mBytesPerFrame)],
                                                makeDataReadyHandler: { _ in noErr })
                try buffer.setDataBuffer(fromAudioBufferList: input.audioBufferList)
                try #require(CMSampleBufferSetDataReady(buffer) == noErr)
                let mixer = AudioMixer(captureSystemAudio: false)
                try mixer.append(sampleBuffer: buffer, source: .microphone)
                let pcm = try samples(mixer.flushAll())
                try #require(abs(pcm.count - 960) <= 4)
                #expect(pcm[500] > 0.4)
                #expect(channels >= 2 ? pcm[501] < -0.4 : pcm[501] > 0.4)
            }
        }
    }

    @Test(arguments: [true, false])
    func layoutlessMultichannelPCM(interleaved: Bool) throws {
        let channels: UInt32 = 4
        let frames = 441
        let flags: AudioFormatFlags = kAudioFormatFlagIsFloat | kAudioFormatFlagIsPacked
            | (interleaved ? 0 : kAudioFormatFlagIsNonInterleaved)
        let bytesPerFrame: UInt32 = interleaved ? (4 * channels) : 4
        var asbd = AudioStreamBasicDescription(
            mSampleRate: 44_100,
            mFormatID: kAudioFormatLinearPCM,
            mFormatFlags: flags,
            mBytesPerPacket: bytesPerFrame,
            mFramesPerPacket: 1,
            mBytesPerFrame: bytesPerFrame,
            mChannelsPerFrame: channels,
            mBitsPerChannel: 32,
            mReserved: 0
        )
        var rawDescription: CMAudioFormatDescription?
        let status = CMAudioFormatDescriptionCreate(
            allocator: kCFAllocatorDefault,
            asbd: &asbd,
            layoutSize: 0,
            layout: nil,
            magicCookieSize: 0,
            magicCookie: nil,
            extensions: nil,
            formatDescriptionOut: &rawDescription
        )
        try #require(status == noErr)
        let description = try #require(rawDescription)
        #expect(CMAudioFormatDescriptionGetChannelLayout(description, sizeOut: nil) == nil)

        let discrete = try #require(AVAudioChannelLayout(layoutTag: kAudioChannelLayoutTag_DiscreteInOrder | channels))
        let format = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: 44_100,
                                   interleaved: interleaved, channelLayout: discrete)
        let input = try #require(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(frames)))
        input.frameLength = AVAudioFrameCount(frames)
        for ch in 0..<Int(channels) {
            for idx in 0..<frames {
                let ptr = interleaved ? 0 : ch
                let offset = interleaved ? idx * Int(channels) + ch : idx
                let value: Float = ch == 0 ? 0.5 : (ch == 1 ? -0.5 : 0.0)
                input.floatChannelData?[ptr][offset] = value
            }
        }
        let timing = CMSampleTimingInfo(duration: CMTime(value: 1, timescale: 44_100),
                                        presentationTimeStamp: .zero, decodeTimeStamp: .invalid)
        let buffer = try CMSampleBuffer(dataBuffer: nil, dataReady: false, formatDescription: description,
                                        numSamples: frames, sampleTimings: [timing],
                                        sampleSizes: [Int(bytesPerFrame)],
                                        makeDataReadyHandler: { _ in noErr })
        try buffer.setDataBuffer(fromAudioBufferList: input.audioBufferList)
        try #require(CMSampleBufferSetDataReady(buffer) == noErr)

        let mixer = AudioMixer(captureSystemAudio: false)
        try mixer.append(sampleBuffer: buffer, source: .microphone)
        let pcm = try samples(mixer.flushAll())
        try #require(abs(pcm.count - 960) <= 4)
        #expect(pcm[500] > 0.4)
        #expect(pcm[501] < -0.4)
    }

    @Test func delayedMicrophoneDoesNotShiftTheSystemTrack() throws {
        let mixer = AudioMixer()
        let delay = CMTime(value: 480, timescale: 48_000)
        try mixer.appendPCM(samples: Array(repeating: 0.25, count: 1920), sampleRate: 48_000,
                            channels: 2, pts: .zero, source: .systemAudio)
        #expect(try mixer.drainMixedBuffers().isEmpty)
        try mixer.appendPCM(samples: Array(repeating: 0.5, count: 960), sampleRate: 48_000,
                            channels: 2, pts: delay, source: .microphone)
        let pcm = try samples(mixer.drainMixedBuffers())
        try #require(pcm.count == 1920)
        #expect(abs(pcm[959] - tanh(Float(0.25))) < 0.001)
        #expect(abs(pcm[960] - tanh(Float(0.75))) < 0.001)
    }

    @Test func staticScreenAndStopWhilePaused() async throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID()).mp4")
        defer { try? FileManager.default.removeItem(at: url) }
        let writer = try RecordingWriter(outputFileURL: url, width: 320, height: 180, fps: .fps60, includeAudio: false)
        let start = CMTime(value: 100, timescale: 1)
        try #require(try writer.appendVideo(pixel(0), pts: start))
        writer.pause(at: start + CMTime(value: 2, timescale: 1))
        _ = try await writer.finish(at: start + CMTime(value: 5, timescale: 1))
        let asset = AVURLAsset(url: url)
        let videos = try await asset.loadTracks(withMediaType: .video)
        try #require(videos.count == 1)
        #expect(try await asset.loadTracks(withMediaType: .audio).isEmpty)
        let seconds = try await videos[0].load(.timeRange).duration.seconds
        #expect(abs(seconds - 2) < 0.04)
    }

    private func pixel(_ index: Int) throws -> CVPixelBuffer {
        var image: CVPixelBuffer?
        let status = CVPixelBufferCreate(nil, 320, 180, kCVPixelFormatType_32BGRA, nil, &image)
        try #require(status == kCVReturnSuccess)
        let buffer = try #require(image)
        CVPixelBufferLockBaseAddress(buffer, [])
        defer { CVPixelBufferUnlockBaseAddress(buffer, []) }
        let base = try #require(CVPixelBufferGetBaseAddress(buffer))
        memset(base, Int32(4 * index), CVPixelBufferGetBytesPerRow(buffer) * 180)
        return buffer
    }

    @Test func finishWithoutVideoFailsConsistently() async throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID()).mp4")
        defer { try? FileManager.default.removeItem(at: url) }
        let writer = try RecordingWriter(outputFileURL: url, width: 320, height: 180, fps: .fps30, includeAudio: true)
        for _ in 0..<2 {
            await #expect(throws: RecordingError.self) { try await writer.finish() }
        }
    }

    private func checkFrameTimes(_ asset: AVURLAsset, video: AVAssetTrack) throws {
        let reader = try AVAssetReader(asset: asset)
        let output = AVAssetReaderTrackOutput(track: video, outputSettings: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA
        ])
        try #require(reader.canAdd(output))
        reader.add(output)
        try #require(reader.startReading())
        var times: [Double] = []
        while let sample = output.copyNextSampleBuffer() {
            if sample.imageBuffer != nil { times.append(sample.presentationTimeStamp.seconds) }
        }
        #expect(reader.status == .completed)
        #expect(times.count == 36)
        for (index, time) in times.enumerated() {
            #expect(abs(time - Double(index) / 30) < 0.002)
        }
    }

    private func decodedAudio(_ asset: AVURLAsset, audio: AVAssetTrack) throws -> [Float] {
        let reader = try AVAssetReader(asset: asset)
        let output = AVAssetReaderTrackOutput(track: audio, outputSettings: [
            AVFormatIDKey: kAudioFormatLinearPCM, AVLinearPCMIsFloatKey: true,
            AVLinearPCMBitDepthKey: 32, AVLinearPCMIsNonInterleaved: false
        ])
        try #require(reader.canAdd(output))
        reader.add(output)
        try #require(reader.startReading())
        var pcm: [Float] = []
        while let sample = output.copyNextSampleBuffer() {
            guard sample.numSamples > 0 else { continue }
            pcm += try samples([sample])
        }
        #expect(reader.status == .completed)
        return pcm
    }

    private func amplitude(_ pcm: [Float], at start: Int, frequency: Double, count: Int = 4_800) -> Double {
        var sine = 0.0, cosine = 0.0
        for i in 0..<count {
            let phase = 2 * Double.pi * frequency * Double(i) / 48_000
            let value = Double(pcm[(start + i) * 2])
            sine += sin(phase) * value
            cosine += cos(phase) * value
        }
        return hypot(sine, cosine) / Double(count)
    }

    @Test func emptyCapturePacketIsIgnored() throws {
        let empty = try CMSampleBuffer(dataBuffer: nil, formatDescription: nil, numSamples: 0,
                                       sampleTimings: [], sampleSizes: [])
        let mixer = AudioMixer()
        try mixer.append(sampleBuffer: empty, source: .microphone)
        #expect(try mixer.flushAll().isEmpty)
        #expect(mixer.currentLevels() == .silent)
    }

    private func time(_ frame: Int) -> CMTime {
        CMTime(value: 4_800_000 + Int64(frame), timescale: 48_000)
    }

    // Independent packets deliberately bypass the mixer's own overlap filtering.
    private func packet(at frame: Int, count: Int, frequency: Double) throws -> CMSampleBuffer {
        let format = try #require(AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: 48_000,
                                                channels: 2, interleaved: true))
        let signal = (0..<count).map { Float(sin(2 * Double.pi * frequency * Double($0) / 48_000)) }
        return try AudioMixer.makeBuffer(signal.flatMap { [$0, $0] }, pts: time(frame), format: format.formatDescription)
    }

    @MainActor @Test func disconnectedMicrophoneFailsBeforeScreenDiscovery() async throws {
        let engine = RecordingEngine()
        let directory = FileManager.default.temporaryDirectory
        let url = directory.appendingPathComponent("\(UUID()).mp4")
        let config = RecordingSessionConfig(target: .fullDisplay(displayID: 0, frame: .zero),
                                            captureMicrophone: true, microphoneDeviceID: UUID().uuidString,
                                            outputDirectory: directory)
        do {
            try await engine.startRecording(config: config, outputFileURL: url)
            Issue.record("Unexpected fallback to a default microphone")
        } catch RecordingError.streamFailed(let detail) {
            #expect(detail == "麦克风已断开。请选择其他设备。")
            #expect(engine.snapshot.state == .error(message: RecordingError.streamFailed(detail).localizedDescription))
        }
        #expect(!FileManager.default.fileExists(atPath: url.path))
    }

    @MainActor @Test func salvagedFilePreservesTheInterruption() throws {
        let engine = RecordingEngine()
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID()).mp4")
        let failure = RecordingError.targetUnavailable
        var delivered: RecordingSessionSnapshot?
        engine.onSnapshotChange = { delivered = $0 }
        do {
            _ = try engine.publishFinish(.success(url), failure: failure)
            Issue.record("An interrupted stream must not report a successful stop")
        } catch RecordingError.targetUnavailable {
            #expect(delivered?.lastSavedFileURL == url)
            #expect(delivered?.state == .error(message: failure.localizedDescription))
            #expect(delivered == engine.snapshot)
        }
    }

    @Test func audioGapOverlapAndTwoUnalignedPauses() async throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID()).mp4")
        defer { try? FileManager.default.removeItem(at: url) }
        let writer = try RecordingWriter(outputFileURL: url, width: 320, height: 180, fps: .fps30, includeAudio: true)
        var offset = 0
        for index in 0..<45 {
            let frame = index * 1_600 + offset
            try #require(try writer.appendVideo(pixel(index), pts: time(frame)))
            // No input from 0.2 to 0.6 s. PCM resumes at 1500 Hz, then switches at each pause.
            if !(6..<18).contains(index) {
                let hz = (index < 6 || (27..<36).contains(index)) ? 300.0 : 1_500.0
                for part in [0, 800] {
                    let position = frame + part
                    try #require(try writer.appendAudio(packet(at: position, count: 800, frequency: hz)))
                    if index == 19 && part == 0 {
                        #expect(try !writer.appendAudio(packet(at: position + 160, count: 320, frequency: 300)))
                    }
                }
                if (28..<35).contains(index) {
                    // Each following packet overlaps this tail by 640 samples.
                    try #require(try writer.appendAudio(packet(at: frame + 1_600, count: 640, frequency: hz)))
                }
            }
            if index == 26 || index == 35 {
                // A flush pushed the last block past the button event. The actual pause
                // begins at the written audio tail, and its duration isn't a video multiple.
                writer.pause(at: time(frame + 957))
                offset += index == 26 ? 12_317 : 17_231
                writer.resume(at: time((index + 1) * 1_600 + offset))
            }
            try await Task.sleep(for: .milliseconds(25))
        }
        _ = try await writer.finish()
        let asset = AVURLAsset(url: url)
        let audio = try #require(try await asset.loadTracks(withMediaType: .audio).first)
        let video = try #require(try await asset.loadTracks(withMediaType: .video).first)
        let videoDuration = try await video.load(.timeRange).duration.seconds
        let audioDuration = try await audio.load(.timeRange).duration.seconds
        #expect(abs(videoDuration - 1.5) < 0.005)
        #expect(abs(videoDuration - audioDuration) < 0.05)
        let pcm = try decodedAudio(asset, audio: audio)
        try #require(abs(Double(pcm.count) / 96_000 - 1.5) < 0.05)
        #expect(pcm[28_800..<48_000].allSatisfy { abs($0) < 0.01 })
        for (start, hz) in [(2_400, 300.0), (30_000, 1_500.0), (44_400, 300.0), (58_800, 1_500.0)] {
            #expect(amplitude(pcm, at: start, frequency: hz) > 0.2)
            #expect(amplitude(pcm, at: start, frequency: 1_800 - hz) < 0.03)
        }
    }

    @Test func earlierStopDoesNotTruncateWrittenAudio() async throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID()).mp4")
        defer { try? FileManager.default.removeItem(at: url) }
        let writer = try RecordingWriter(outputFileURL: url, width: 320, height: 180, fps: .fps30, includeAudio: true)
        try #require(try writer.appendVideo(pixel(0), pts: time(0)))
        for i in 0..<30 {
            try #require(try writer.appendAudio(packet(at: i * 800, count: 800, frequency: 600)))
            try await Task.sleep(for: .milliseconds(5))
        }
        _ = try await writer.finish(at: time(9_600))
        let asset = AVURLAsset(url: url)
        let audio = try #require(try await asset.loadTracks(withMediaType: .audio).first)
        let pcm = try decodedAudio(asset, audio: audio)
        try #require(abs(Double(pcm.count) / 96_000 - 0.5) < 0.03)
        #expect(amplitude(pcm, at: 17_280, frequency: 600) > 0.2)
    }

    @Test func realMP4WithPauseAndConcurrentFinish() async throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID()).mp4")
        defer { try? FileManager.default.removeItem(at: url) }
        let writer = try RecordingWriter(outputFileURL: url, width: 321, height: 181, fps: .fps30, includeAudio: true)
        let mixer = AudioMixer()
        // Nonzero host-like origin. Frames 18...32 are delivered but discarded while paused.
        for index in 0..<51 {
            let pts = CMTime(value: 30_000 + Int64(index), timescale: 30)
            if index == 18 { writer.pause(at: pts) }
            if index == 33 { writer.resume(at: pts) }
            let paused = (18..<33).contains(index)
            let image = try pixel(index)
            let videoAccepted = try writer.appendVideo(image, pts: pts)
            #expect(videoAccepted == !paused)
            try appendTones(mixer, frame: index, pts: pts)
            let audio = try [17, 32, 50].contains(index) ? mixer.flushAll() : mixer.drainMixedBuffers()
            for buffer in audio {
                let audioAccepted = try writer.appendAudio(buffer)
                #expect(audioAccepted == !paused)
            }
            if !paused { try await Task.sleep(for: .milliseconds(33)) }
        }
        async let a = writer.finish()
        async let b = writer.finish()
        let urls = try await [a, b, writer.finish()]
        #expect(urls == [url, url, url])
        #expect(try await writer.finish() == url)
        #expect(FileManager.default.fileExists(atPath: url.path))
        #expect(try url.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0 > 0)

        let asset = AVURLAsset(url: url)
        let videos = try await asset.loadTracks(withMediaType: .video)
        let audios = try await asset.loadTracks(withMediaType: .audio)
        try #require(videos.count == 1 && audios.count == 1)
        try checkFrameTimes(asset, video: videos[0])
        let pcm = try decodedAudio(asset, audio: audios[0])
        try #require(abs(Double(pcm.count) / 96_000 - 1.2) < 0.06)
        for start in [4_800, 33_600] {
            for frequency in [440.0, 660.0] {
                #expect(amplitude(pcm, at: start, frequency: frequency, count: 9_600) > 0.1)
            }
        }
        let videoFormats = try await videos[0].load(.formatDescriptions)
        let audioFormats = try await audios[0].load(.formatDescriptions)
        #expect(videoFormats.first?.mediaSubType.rawValue == kCMVideoCodecType_H264)
        let audio = try #require(audioFormats.first?.audioStreamBasicDescription)
        #expect(audio.mFormatID == kAudioFormatMPEG4AAC)
        #expect(audio.mSampleRate == 48_000 && audio.mChannelsPerFrame == 2)
        let videoSeconds = try await videos[0].load(.timeRange).duration.seconds
        let audioSeconds = try await audios[0].load(.timeRange).duration.seconds
        #expect((1.0...1.45).contains(videoSeconds))
        #expect(abs(audioSeconds - videoSeconds) < 0.06)
        #expect(abs(videoSeconds - 1.2) < 0.05)
    }
}
