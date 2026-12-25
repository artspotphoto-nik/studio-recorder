// Studio Recorder. Created by Nikolas Smirnov.
// Copyright © 2026 Nikolas Smirnov.
// License: GNU GPL version 3 (LICENSE), with additional terms under section 7 (NOTICE.md). No warranty.

import AVFoundation
import CoreImage
import CoreImage.CIFilterBuiltins
import Vision

/// What is behind the person in the camera picture.
struct CameraBack: Equatable {
    enum Kind: String, Codable, CaseIterable { case none, blur, image }
    var kind = Kind.none
    var blur = 0.6          // 0...1
    var path: String?
    var mirror = false      // the camera picture is mirrored later; the background image must not be
}

/// Finds the person in a camera picture and replaces what is behind them. Everything runs on this Mac.
/// Used from one queue only.
final class Cutout {
    private let ctx = CIContext(options: [.cacheIntermediates: false])
    private let steady = Steady()
    private let seq = VNSequenceRequestHandler()
    // One request for all frames: it uses the earlier ones to keep the edges steady.
    private let find: VNGeneratePersonSegmentationRequest = {
        let r = VNGeneratePersonSegmentationRequest()
        r.qualityLevel = .balanced; r.outputPixelFormat = kCVPixelFormatType_OneComponent8
        return r
    }()
    // Coarse edges, but it does not take a chair or a coat for a part of the person as the other one does.
    private let rough: VNGeneratePersonSegmentationRequest = {
        let r = VNGeneratePersonSegmentationRequest()
        r.qualityLevel = .fast; r.outputPixelFormat = kCVPixelFormatType_OneComponent8
        return r
    }()
    private let hands: VNDetectHumanHandPoseRequest = { let r = VNDetectHumanHandPoseRequest(); r.maximumHandCount = 2; return r }()
    private let handSeq = VNSequenceRequestHandler()
    private var pool: CVPixelBufferPool?, poolSize = CGSize.zero
    private var picture: (path: String, mirror: Bool, size: CGSize, image: CIImage?)?

    private var ready = false
    /// The first search takes up to a second; done ahead of time, a scene with a background starts at once.
    func warm(_ pb: CVPixelBuffer) { if !ready { ready = true; search(pb) } }

    /// The person and the hands at the same time; one after the other would be too slow for 30 pictures a second.
    private func search(_ pb: CVPixelBuffer) {
        DispatchQueue.concurrentPerform(iterations: 2) { i in
            if i == 0 { try? seq.perform([find, rough], on: pb) } else { try? handSeq.perform([hands], on: pb) }
        }
    }
    /// The hands that were found clearly, in a picture of w * h that starts at the top.
    private func found(_ w: Int, _ h: Int) -> [Hand] {
        (hands.results ?? []).compactMap { o in
            guard let all = try? o.recognizedPoints(.all) else { return nil }
            func at(_ n: VNHumanHandPoseObservation.JointName) -> Hand.Spot? { all[n].flatMap { $0.confidence > 0.3 ? (Float($0.x) * Float(w), (1 - Float($0.y)) * Float(h)) : nil } }
            guard all.values.filter({ $0.confidence > 0.3 }).count >= 12, let wrist = at(.wrist), let middle = at(.middleMCP) else { return nil }
            let fingers: [[VNHumanHandPoseObservation.JointName]] = [[.thumbCMC, .thumbMP, .thumbIP, .thumbTip], [.indexMCP, .indexPIP, .indexDIP, .indexTip], [.middleMCP, .middlePIP, .middleDIP, .middleTip], [.ringMCP, .ringPIP, .ringDIP, .ringTip], [.littleMCP, .littlePIP, .littleDIP, .littleTip]]
            var bones: [(a: Hand.Spot, b: Hand.Spot, palm: Bool)] = [], longest: Float = 0
            for f in fingers {
                if let k = at(f[0]) { bones.append((wrist, k, true)) }
                for (a, b) in zip(f, f.dropFirst()) { if let p = at(a), let q = at(b) { bones.append((p, q, false)); longest = max(longest, hypotf(p.x - q.x, p.y - q.y)) } }
            }
            // Seen from the side or from the tips the palm looks short; the longest finger bone is about half of it.
            return Hand(bones: bones, middle: middle, size: max(hypotf(middle.x - wrist.x, middle.y - wrist.y), longest * 1.8))
        }
    }

    /// Without a person, or if finding one fails, the whole picture counts as background: the room is never shown by mistake.
    func apply(_ pb: CVPixelBuffer, _ back: CameraBack) -> CVPixelBuffer? {
        guard back.kind != .none else { return pb }
        search(pb)
        let src = CIImage(cvPixelBuffer: pb), e = src.extent
        var mask = CIImage(color: .black).cropped(to: e)
        if let m = find.results?.first?.pixelBuffer, let c = rough.results?.first?.pixelBuffer {
            let i = steadied(m, c, src)
            mask = i.clampedToExtent().transformed(by: CGAffineTransform(scaleX: e.width / i.extent.width, y: e.height / i.extent.height)).cropped(to: e)
        }
        let image = back.kind == .image ? background(back, e.size) : nil
        let behind = image ?? blurred(src, mask, back.kind == .image ? 1 : back.blur)
        // The edge sits a little inside the outline, so no sharp strip of the room is left around fingers and sleeves.
        let (lo, hi) = (0.5, 1.0)
        let k = 1 / (hi - lo)
        let edge = mask.applyingFilter("CIColorMatrix", parameters: ["inputRVector": CIVector(x: k, y: 0, z: 0, w: 0), "inputBiasVector": CIVector(x: -lo * k, y: 0, z: 0, w: 0)]).applyingFilter("CIColorClamp")
        let b = CIFilter.blendWithRedMask()
        b.inputImage = src; b.backgroundImage = behind; b.maskImage = edge
        guard let img = b.outputImage?.cropped(to: e), let out = buffer(e.size) else { return nil }
        CVBufferPropagateAttachments(pb, out)
        ctx.render(img, to: out, bounds: e, colorSpace: src.colorSpace ?? CGColorSpace(name: CGColorSpace.itur_709)!)
        return out
    }

    /// The outline as found, without the parts of the room that jump in and out of it.
    private func steadied(_ m: CVPixelBuffer, _ c: CVPixelBuffer, _ src: CIImage) -> CIImage {
        let w = CVPixelBufferGetWidth(m), h = CVPixelBufferGetHeight(m), fine = Plane<UInt8>(w * h, 0)
        CVPixelBufferLockBaseAddress(m, .readOnly)
        let row = CVPixelBufferGetBytesPerRow(m), from = CVPixelBufferGetBaseAddress(m)!.assumingMemoryBound(to: UInt8.self)
        for y in 0..<h { for x in 0..<w { fine[y * w + x] = from[y * row + x] } }
        CVPixelBufferUnlockBaseAddress(m, .readOnly)
        let coarse = Plane<Float>(w * h, 0), cw = CVPixelBufferGetWidth(c), ch = CVPixelBufferGetHeight(c)
        CVPixelBufferLockBaseAddress(c, .readOnly)
        let crow = CVPixelBufferGetBytesPerRow(c), cfrom = CVPixelBufferGetBaseAddress(c)!.assumingMemoryBound(to: UInt8.self)
        for y in 0..<h { for x in 0..<w where cfrom[y * ch / h * crow + x * cw / w] > 127 { coarse[y * w + x] = 1 } }
        CVPixelBufferUnlockBaseAddress(c, .readOnly)
        let small = src.transformed(by: CGAffineTransform(scaleX: Double(w) / src.extent.width, y: Double(h) / src.extent.height), highQualityDownsample: true)
        let picture = Plane<UInt8>(w * h * 4, 0)
        ctx.render(small, toBitmap: picture.base, rowBytes: w * 4, bounds: CGRect(x: 0, y: 0, width: w, height: h), format: .BGRA8, colorSpace: src.colorSpace ?? CGColorSpace(name: CGColorSpace.itur_709)!)
        let out = steady.apply(mask: fine, rough: coarse, hands: found(w, h), picture: picture, w: w, h: h)
        return CIImage(bitmapData: Data(bytes: out.base, count: w * h), bytesPerRow: w, size: CGSize(width: w, height: h), format: .R8, colorSpace: nil)
    }

    /// The person is taken out before blurring, so no glow of their colours stays around them.
    private func blurred(_ src: CIImage, _ mask: CIImage, _ amount: Double) -> CIImage {
        let e = src.extent, s = 270 / e.height, small = CGRect(x: 0, y: 0, width: (e.width * s).rounded(), height: 270)
        let t = CGAffineTransform(scaleX: small.width / e.width, y: s)
        let hole = CIFilter.blendWithRedMask()
        hole.inputImage = CIImage(color: .clear).cropped(to: small)
        hole.backgroundImage = src.transformed(by: t, highQualityDownsample: true).cropped(to: small)
        hole.maskImage = mask.transformed(by: t).clampedToExtent().applyingFilter("CIMorphologyMaximum", parameters: ["inputRadius": 5]).cropped(to: small)
        let a = min(max(amount, 0), 1)
        return hole.outputImage!.clampedToExtent().applyingGaussianBlur(sigma: 270 * (0.012 + 0.11 * a * a)).cropped(to: small)
            .unpremultiplyingAlpha().settingAlphaOne(in: small)
            .clampedToExtent().transformed(by: t.inverted()).cropped(to: e)
    }

    /// Fills the camera picture, without stretching. Kept ready between frames.
    private func background(_ b: CameraBack, _ size: CGSize) -> CIImage? {
        guard let path = b.path else { return nil }
        if let p = picture, p.path == path, p.mirror == b.mirror, p.size == size { return p.image }
        var ready: CIImage?
        if let i = CIImage(contentsOf: URL(fileURLWithPath: path), options: [.applyOrientationProperty: true]), i.extent.width > 0, i.extent.height > 0 {
            let k = max(size.width / i.extent.width, size.height / i.extent.height), r = CGRect(origin: .zero, size: size)
            let placed = i.transformed(by: CGAffineTransform(translationX: -i.extent.midX, y: -i.extent.midY))
                .transformed(by: CGAffineTransform(scaleX: b.mirror ? -k : k, y: k), highQualityDownsample: true)
                .transformed(by: CGAffineTransform(translationX: size.width / 2, y: size.height / 2))
                .composited(over: CIImage(color: .black)).cropped(to: r)
            ready = ctx.createCGImage(placed, from: r, format: .RGBA8, colorSpace: CGColorSpace(name: CGColorSpace.sRGB)!).map { CIImage(cgImage: $0) }
        }
        picture = (path, b.mirror, size, ready)
        return ready
    }

    private func buffer(_ s: CGSize) -> CVPixelBuffer? {
        if pool == nil || poolSize != s {
            pool = nil; poolSize = s
            CVPixelBufferPoolCreate(nil, nil, [kCVPixelBufferPixelFormatTypeKey: kCVPixelFormatType_32BGRA, kCVPixelBufferWidthKey: Int(s.width), kCVPixelBufferHeightKey: Int(s.height),
                kCVPixelBufferIOSurfacePropertiesKey: [:] as CFDictionary, kCVPixelBufferMetalCompatibilityKey: true] as CFDictionary, &pool)
        }
        var out: CVPixelBuffer?
        if let pool { CVPixelBufferPoolCreatePixelBuffer(nil, pool, &out) }
        return out
    }
}
