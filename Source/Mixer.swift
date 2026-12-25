// Studio Recorder. Created by Nikolas Smirnov.
// Copyright © 2026 Nikolas Smirnov.
// License: GNU GPL version 3 (LICENSE), with additional terms under section 7 (NOTICE.md). No warranty.

import AVFoundation

/// Mixes several live sources onto one 48 kHz stereo timeline, indexed by sample number.
final class AudioMixer {
    static let rate = 48_000.0
    private final class Source {
        var converter: AVAudioConverter?
        var inFormat: AVAudioFormat?
        var next: Int?
    }
    private let outFormat = AVAudioFormat(standardFormatWithSampleRate: rate, channels: 2)!
    private var sources: [String: Source] = [:]
    private var left: [Float] = [], right: [Float] = []
    private(set) var emitted = 0

    /// Forget stream positions, so audio after a pause is placed by its own timestamp.
    func resync() { sources.values.forEach { $0.next = nil; $0.converter?.reset() } }

    func add(_ id: String, _ pcm: AVAudioPCMBuffer, at seconds: Double, gain: Float) {
        let s = sources[id] ?? Source(); sources[id] = s
        if s.inFormat != pcm.format {
            s.inFormat = pcm.format
            s.converter = AVAudioConverter(from: pcm.format, to: outFormat)
        }
        guard let conv = s.converter else { return }
        let cap = AVAudioFrameCount(Double(pcm.frameLength) * Self.rate / pcm.format.sampleRate) + 64
        guard let out = AVAudioPCMBuffer(pcmFormat: outFormat, frameCapacity: cap) else { return }
        var fed = false
        var err: NSError?
        conv.convert(to: out, error: &err) { _, status in
            if fed { status.pointee = .noDataNow; return nil }
            fed = true; status.pointee = .haveData; return pcm
        }
        let n = Int(out.frameLength)
        guard err == nil, n > 0, let ch = out.floatChannelData else { return }
        var pos = Int((seconds * Self.rate).rounded())
        // Consecutive buffers are joined exactly; only a real gap (over 10 ms) moves the position.
        if let nx = s.next, abs(nx - pos) < 480 { pos = nx }
        s.next = pos + n
        let skip = max(0, emitted - pos)
        guard skip < n else { return }
        let need = pos + n - emitted
        if need > left.count {
            let extra = [Float](repeating: 0, count: need - left.count)
            left += extra; right += extra
        }
        for i in skip..<n {
            let k = pos + i - emitted
            left[k] += ch[0][i] * gain
            right[k] += ch[1][i] * gain
        }
    }

    /// Interleaved samples from the last emitted position up to `end`. Missing audio is silence.
    func drain(to end: Int) -> (start: Int, samples: [Float])? {
        let n = end - emitted
        guard n > 0 else { return nil }
        var out = [Float](repeating: 0, count: n * 2)
        for i in 0..<min(n, left.count) {
            out[2 * i] = max(-1, min(1, left[i]))
            out[2 * i + 1] = max(-1, min(1, right[i]))
        }
        left.removeFirst(min(n, left.count)); right.removeFirst(min(n, right.count))
        let start = emitted
        emitted = end
        return (start, out)
    }
}
