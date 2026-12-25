// Studio Recorder. Created by Nikolas Smirnov.
// Copyright © 2026 Nikolas Smirnov.
// License: GNU GPL version 3 (LICENSE), with additional terms under section 7 (NOTICE.md). No warranty.

import AVFoundation

/// Everything behind the "recording options" button.
struct RecordingOptions: Codable, Equatable {
    enum Codec: String, Codable, CaseIterable { case h264, hevc }
    enum Quality: String, Codable, CaseIterable {
        case small, medium, high, best, custom
        /// Bits per pixel per frame for H.264.
        var bpp: Double { switch self { case .small: 0.035; case .medium: 0.07; case .high: 0.12; case .best: 0.2; case .custom: 0 } }
        var label: String { switch self { case .small: L("קובץ קטן", "Small file"); case .medium: L("בינונית", "Medium"); case .high: L("גבוהה", "High"); case .best: L("הגבוהה ביותר", "Highest"); case .custom: L("ידני", "Manual") } }
    }
    enum Shape: String, Codable, CaseIterable { case display, wide }
    var height = 1080
    var shape = Shape.wide
    var fps = 60
    var codec = Codec.h264
    var quality = Quality.high
    var customMbps = 15.0
    var audioKbps = 192
    var mov = false

    /// Even sizes, at most 3840 wide (the hardware H.264 encoder stops at 4096).
    func size(displayAspect a: Double) -> (w: Int, h: Int) {
        var h = Double(height), w = h * (shape == .wide ? 16.0 / 9 : a)
        if w > 3840 { h *= 3840 / w; w = 3840 }
        return (Int((w / 2).rounded()) * 2, Int((h / 2).rounded()) * 2)
    }
    func videoBitrate(w: Int, h: Int) -> Int {
        if quality == .custom { return Int(customMbps * 1_000_000) }
        // HEVC needs about 60% of the H.264 rate for the same picture.
        return Int(Double(w * h * fps) * quality.bpp * (codec == .hevc ? 0.6 : 1))
    }
    func megabytesPerMinute(displayAspect a: Double) -> Double {
        let s = size(displayAspect: a)
        return Double(videoBitrate(w: s.w, h: s.h) + audioKbps * 1000) * 60 / 8 / 1_000_000
    }
}
