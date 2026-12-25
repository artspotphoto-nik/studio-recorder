// Studio Recorder. Created by Nikolas Smirnov.
// Copyright © 2026 Nikolas Smirnov.
// License: GNU GPL version 3 (LICENSE), with additional terms under section 7 (NOTICE.md). No warranty.

import AVFoundation

/// Writes one MP4. All calls must come from the engine queue.
final class Recorder {
    let url: URL
    private let writer: AVAssetWriter
    private let video: AVAssetWriterInput
    private let audio: AVAssetWriterInput
    private let adaptor: AVAssetWriterInputPixelBufferAdaptor
    private let mixer = AudioMixer()
    private let audioFormat: CMAudioFormatDescription
    private let start: Double
    private var pausedTotal = 0.0
    private var pauseBegan: Double?
    private var resumedAt = -Double.infinity
    private var lastVideo = -1.0
    private(set) var dropped = 0
    var paused: Bool { pauseBegan != nil }
    var error: Error? { writer.status == .failed ? writer.error : nil }

    init(url: URL, width: Int, height: Int, options o: RecordingOptions, start: Double) throws {
        self.url = url; self.start = start
        writer = try AVAssetWriter(outputURL: url, fileType: o.mov ? .mov : .mp4)
        // Periodic fragments keep the file playable if the app or the Mac goes down mid-recording.
        writer.movieFragmentInterval = CMTime(seconds: 5, preferredTimescale: 600)
        var compression: [String: Any] = [
            AVVideoAverageBitRateKey: o.videoBitrate(w: width, h: height),
            AVVideoExpectedSourceFrameRateKey: o.fps, AVVideoMaxKeyFrameIntervalDurationKey: 2,
            // Reordered frames plus movie fragments make AVAssetWriter fail (-16341) when the Mac is busy and frames drop.
            AVVideoAllowFrameReorderingKey: false]
        if o.codec == .h264 { compression[AVVideoProfileLevelKey] = AVVideoProfileLevelH264HighAutoLevel }
        video = AVAssetWriterInput(mediaType: .video, outputSettings: [
            AVVideoCodecKey: o.codec == .hevc ? AVVideoCodecType.hevc : .h264, AVVideoWidthKey: width, AVVideoHeightKey: height,
            AVVideoColorPropertiesKey: [
                AVVideoColorPrimariesKey: AVVideoColorPrimaries_ITU_R_709_2,
                AVVideoTransferFunctionKey: AVVideoTransferFunction_ITU_R_709_2,
                AVVideoYCbCrMatrixKey: AVVideoYCbCrMatrix_ITU_R_709_2],
            AVVideoCompressionPropertiesKey: compression])
        audio = AVAssetWriterInput(mediaType: .audio, outputSettings: [
            AVFormatIDKey: kAudioFormatMPEG4AAC, AVSampleRateKey: AudioMixer.rate,
            AVNumberOfChannelsKey: 2, AVEncoderBitRateKey: o.audioKbps * 1000])
        video.expectsMediaDataInRealTime = true
        audio.expectsMediaDataInRealTime = true
        adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: video, sourcePixelBufferAttributes: nil)
        var d = AudioStreamBasicDescription(
            mSampleRate: AudioMixer.rate, mFormatID: kAudioFormatLinearPCM,
            mFormatFlags: kAudioFormatFlagIsFloat | kAudioFormatFlagIsPacked,
            mBytesPerPacket: 8, mFramesPerPacket: 1, mBytesPerFrame: 8,
            mChannelsPerFrame: 2, mBitsPerChannel: 32, mReserved: 0)
        var f: CMAudioFormatDescription?
        CMAudioFormatDescriptionCreate(allocator: nil, asbd: &d, layoutSize: 0, layout: nil,
                                       magicCookieSize: 0, magicCookie: nil, extensions: nil, formatDescriptionOut: &f)
        audioFormat = f!
        writer.add(video); writer.add(audio)
        guard writer.startWriting() else { throw writer.error ?? CocoaError(.fileWriteUnknown) }
        writer.startSession(atSourceTime: .zero)
    }

    /// Position on the recorded timeline, with pauses removed.
    func time(_ host: Double) -> Double { (pauseBegan ?? host) - start - pausedTotal }

    func pause(_ host: Double) { if pauseBegan == nil { pauseBegan = host } }
    func resume(_ host: Double) {
        guard let p = pauseBegan else { return }
        pausedTotal += host - p; pauseBegan = nil; resumedAt = host
        mixer.resync()
    }

    func addAudio(_ id: String, _ pcm: AVAudioPCMBuffer, host: Double, gain: Float) {
        if let p = pauseBegan, host >= p { return }
        if host < resumedAt || host < start { return }
        mixer.add(id, pcm, at: host - start - pausedTotal, gain: gain)
    }

    func addVideo(_ pb: CVPixelBuffer, host: Double) {
        guard !paused, writer.status == .writing else { return }
        let t = time(host)
        guard t >= 0, t > lastVideo else { return }
        if video.isReadyForMoreMediaData {
            if adaptor.append(pb, withPresentationTime: CMTime(seconds: t, preferredTimescale: 60_000)) { lastVideo = t }
        } else { dropped += 1 }
        // Stay a little behind, so late buffers from every source are in before the mix is written.
        flushAudio(to: t - 0.4)
    }

    private func flushAudio(to t: Double) {
        let end = Int(t * AudioMixer.rate)
        guard end - mixer.emitted >= 1024 || t == lastEnd, audio.isReadyForMoreMediaData,
              let (at, s) = mixer.drain(to: end) else { return }
        var block: CMBlockBuffer?
        let bytes = s.count * 4
        CMBlockBufferCreateWithMemoryBlock(allocator: nil, memoryBlock: nil, blockLength: bytes, blockAllocator: nil,
                                           customBlockSource: nil, offsetToData: 0, dataLength: bytes, flags: 0, blockBufferOut: &block)
        guard let block else { return }
        _ = s.withUnsafeBytes { CMBlockBufferReplaceDataBytes(with: $0.baseAddress!, blockBuffer: block, offsetIntoDestination: 0, dataLength: bytes) }
        var sb: CMSampleBuffer?
        CMAudioSampleBufferCreateReadyWithPacketDescriptions(
            allocator: nil, dataBuffer: block, formatDescription: audioFormat, sampleCount: s.count / 2,
            presentationTimeStamp: CMTime(value: CMTimeValue(at), timescale: 48_000), packetDescriptions: nil, sampleBufferOut: &sb)
        if let sb { audio.append(sb) }
    }

    private var lastEnd = -1.0
    func finish(_ host: Double, done: @escaping (Error?) -> Void) {
        let end = time(host)
        guard writer.status == .writing else { done(writer.error ?? CocoaError(.fileWriteUnknown)); return }
        for _ in 0..<200 where !audio.isReadyForMoreMediaData { usleep(5_000) }
        lastEnd = end
        flushAudio(to: end)
        writer.endSession(atSourceTime: CMTime(seconds: end, preferredTimescale: 60_000))
        video.markAsFinished(); audio.markAsFinished()
        writer.finishWriting { [writer] in done(writer.status == .completed ? nil : writer.error) }
    }
}
