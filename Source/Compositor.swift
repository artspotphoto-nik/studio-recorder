// Studio Recorder. Created by Nikolas Smirnov.
// Copyright © 2026 Nikolas Smirnov.
// License: GNU GPL version 3 (LICENSE), with additional terms under section 7 (NOTICE.md). No warranty.

import CoreImage
import CoreImage.CIFilterBuiltins
import CoreVideo

struct Look {
    var zoomLevel = 2.0
    var clickRings = true
    var highlight = false
    var cameraOn = false       // a camera is connected
    var cameraSmall = true     // shown in the corner when not full
    var cameraCircle = true
    var cameraMirror = true
    var cameraSize = 0.28      // share of the output height
    var cameraAspect = 0.0     // width / height when not a circle; 0 = as the camera
    var cameraZoom = 1.0
    var cameraX = 0.0, cameraY = 0.0
    var fullZoom = 1.0, fullX = 0.0, fullY = 0.0   // the same for the camera over the whole picture
    var fill = false           // cut the edges instead of adding black bars
    var cameraCorner = 3       // 0 top-left, 1 top-right, 2 bottom-left, 3 bottom-right
}

/// Smooth zoom that follows the pointer. Coordinates are 0...1 from the top-left of the screen.
struct ZoomState {
    var level = 1.0, x = 0.5, y = 0.5
    mutating func step(target: Double, cursor: CGPoint, dt: Double) {
        let k = 1 - exp(-dt * 6)
        level += (target - level) * k
        if abs(level - target) < 0.0005 { level = target }
        let half = 0.5 / level
        // The view moves only when the pointer leaves the middle part of the frame.
        let dead = half * 0.35
        var tx = x, ty = y
        if abs(cursor.x - x) > dead { tx = cursor.x - (cursor.x > x ? dead : -dead) }
        if abs(cursor.y - y) > dead { ty = cursor.y - (cursor.y > y ? dead : -dead) }
        x += (tx - x) * k; y += (ty - y) * k
        x = min(max(x, half), 1 - half); y = min(max(y, half), 1 - half)
    }
}

final class Compositor {
    let ctx = CIContext(options: [.cacheIntermediates: false])
    private let space = CGColorSpace(name: CGColorSpace.itur_709)!

    func render(screen: CVPixelBuffer?, still: CIImage?, fade: (from: CVPixelBuffer, amount: Double)?, camera: CVPixelBuffer?, look: Look, zoom: ZoomState,
                cursor: CGPoint, clicks: [(pos: CGPoint, age: Double)], cameraFull: Double = 0, into out: CVPixelBuffer) {
        let W = Double(CVPixelBufferGetWidth(out)), H = Double(CVPixelBufferGetHeight(out))
        let frame = CGRect(x: 0, y: 0, width: W, height: H)
        var img = CIImage(color: .black).cropped(to: frame)
        // The screen keeps its own shape inside the video; a different shape gets black bars.
        var box = frame
        if let screen {
            let sw = Double(CVPixelBufferGetWidth(screen)), sh = Double(CVPixelBufferGetHeight(screen))
            let k = look.fill ? max(W / sw, H / sh) : min(W / sw, H / sh)
            // Under 1% difference is rounding, not a different shape.
            if abs(sw * k - W) > W * 0.01 || abs(sh * k - H) > H * 0.01 {
                let bw = (sw * k).rounded(), bh = (sh * k).rounded()
                box = CGRect(x: ((W - bw) / 2).rounded(), y: ((H - bh) / 2).rounded(), width: bw, height: bh)
            }
        }
        // Part of the screen that is visible, 0...1. When filling, the cut-off edges can still be reached while zoomed in.
        func centre(_ c: Double, _ view: Double) -> Double {
            let half = 0.5 / zoom.level
            guard view < 2 * half - 1e-6 else { return c }
            let u = zoom.level > 1.0001 ? (c - half) / (1 - 2 * half) : 0.5
            return view / 2 + (0.5 + (u - 0.5) * min(1, (zoom.level - 1) / 0.25)) * (1 - view)
        }
        let cx = centre(zoom.x, W / box.width / zoom.level), cy = centre(zoom.y, H / box.height / zoom.level)
        let left = cx - 0.5 / zoom.level, top = cy - 0.5 / zoom.level
        let seen = box.intersection(frame)
        func map(_ p: CGPoint) -> CGPoint {
            CGPoint(x: box.minX + (p.x - left) * zoom.level * box.width, y: box.maxY - (p.y - top) * zoom.level * box.height)
        }
        if let still {
            let kx = W / still.extent.width, ky = H / still.extent.height, k = look.fill ? max(kx, ky) : min(kx, ky)
            img = still.transformed(by: CGAffineTransform(translationX: -still.extent.midX, y: -still.extent.midY))
                .transformed(by: CGAffineTransform(scaleX: k, y: k), highQualityDownsample: true)
                .transformed(by: CGAffineTransform(translationX: W / 2, y: H / 2)).composited(over: img)
        } else if let screen {
            let s = CIImage(cvPixelBuffer: screen)
            let sx = box.width * zoom.level / s.extent.width, sy = box.height * zoom.level / s.extent.height
            let bottom = 1 - (cy + 0.5 / zoom.level)
            let t = CGAffineTransform(a: sx, b: 0, c: 0, d: sy,
                                      tx: box.minX - left * box.width * zoom.level, ty: box.minY - bottom * box.height * zoom.level)
            img = s.transformed(by: t, highQualityDownsample: true).cropped(to: seen).composited(over: img)
        }
        if look.highlight, still == nil {
            let p = map(cursor), r = H * 0.045
            img = disc(p, inner: r * 0.9, outer: r, color: CIColor(red: 1, green: 0.85, blue: 0, alpha: 0.35)).cropped(to: seen).composited(over: img)
        }
        if look.clickRings, still == nil {
            for c in clicks where c.age >= 0 && c.age < 0.5 {
                let f = c.age / 0.5, r = H * (0.012 + 0.035 * f), a = 1 - f
                let g = CIFilter.radialGradient()
                g.center = map(c.pos)
                g.radius0 = Float(r * 0.8); g.radius1 = Float(r)
                g.color0 = CIColor(red: 0.1, green: 0.5, blue: 1, alpha: 0.35 * a)
                g.color1 = .clear
                if let i = g.outputImage { img = i.cropped(to: seen).composited(over: img) }
            }
        }
        if look.cameraOn, look.cameraSmall || cameraFull > 0, let camera, let cam = cameraImage(camera, look, W, H, cameraFull) { img = cam.composited(over: img) }
        if let fade, fade.amount > 0 {
            let old = CIImage(cvPixelBuffer: fade.from).applyingFilter("CIColorMatrix", parameters: ["inputAVector": CIVector(x: 0, y: 0, z: 0, w: fade.amount)])
            img = old.composited(over: img)
        }
        ctx.render(img.cropped(to: frame), to: out, bounds: frame, colorSpace: space)
    }

    private func disc(_ p: CGPoint, inner: Double, outer: Double, color: CIColor) -> CIImage {
        let g = CIFilter.radialGradient()
        g.center = p; g.radius0 = Float(inner); g.radius1 = Float(outer); g.color0 = color; g.color1 = .clear
        return g.outputImage!.cropped(to: CGRect(x: p.x - outer, y: p.y - outer, width: 2 * outer, height: 2 * outer))
    }

    private func cameraImage(_ pb: CVPixelBuffer, _ look: Look, _ W: Double, _ H: Double, _ full: Double) -> CIImage? {
        var c = CIImage(cvPixelBuffer: pb)
        let e = c.extent
        if look.cameraMirror { c = c.transformed(by: CGAffineTransform(a: -1, b: 0, c: 0, d: 1, tx: e.width, ty: 0)) }
        // `full` runs from 0 (small picture) to 1 (whole frame); everything in between is the transition.
        func mix(_ a: Double, _ b: Double) -> Double { a + (b - a) * full }
        let small = (H * look.cameraSize).rounded(), m = (H * 0.03).rounded()
        let smallW = look.cameraCircle ? small : (small * (look.cameraAspect > 0 ? look.cameraAspect : e.width / e.height)).rounded()
        let w = mix(smallW, W).rounded(), h = mix(small, H).rounded()
        let x = mix(look.cameraCorner % 2 == 0 ? m : W - smallW - m, 0).rounded()
        let y = mix(look.cameraCorner < 2 ? H - small - m : m, 0).rounded()
        let r = CGRect(x: x, y: y, width: w, height: h)
        // Fill the target shape and keep the middle of the picture, without stretching.
        let k = max(w / e.width, h / e.height) * mix(max(1, look.cameraZoom), max(1, look.fullZoom))
        let px = mix(look.cameraX, look.fullX), py = mix(look.cameraY, look.fullY)
        c = c.transformed(by: CGAffineTransform(scaleX: k, y: k), highQualityDownsample: true)
            .transformed(by: CGAffineTransform(translationX: x - (e.width * k - w) / 2 * (1 + px), y: y - (e.height * k - h) / 2 * (1 + py)))
            .cropped(to: r)
        if full >= 1 { return c }
        let shape = CIFilter.roundedRectangleGenerator()
        shape.extent = r; shape.color = .white
        shape.radius = Float(mix(look.cameraCircle ? small / 2 : small * 0.08, 0))
        let blend = CIFilter.sourceInCompositing()
        blend.inputImage = c; blend.backgroundImage = shape.outputImage
        return blend.outputImage?.cropped(to: r)
    }
}
