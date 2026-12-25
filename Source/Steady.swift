// Studio Recorder. Created by Nikolas Smirnov.
// Copyright © 2026 Nikolas Smirnov.
// License: GNU GPL version 3 (LICENSE), with additional terms under section 7 (NOTICE.md). No warranty.

import CoreVideo

/// A fixed row of numbers without the cost of checking every access; this runs over 200,000 places in every picture.
struct Plane<T> {
    private final class Store { let p: UnsafeMutablePointer<T>, n: Int; init(_ n: Int) { p = .allocate(capacity: n); self.n = n }; deinit { p.deallocate() } }
    private let store: Store, p: UnsafeMutablePointer<T>
    let count: Int
    /// T is always a plain number or a Bool.
    init(_ n: Int, _ v: T) { store = Store(n); p = store.p; count = n; p.initialize(repeating: v, count: n) }
    subscript(i: Int) -> T { @inline(__always) get { p[i] } nonmutating set { p[i] = newValue } }
    var base: UnsafeMutablePointer<T> { p }
    @inline(__always) func map<U>(_ zero: U, _ f: (T) -> U) -> Plane<U> { let o = Plane<U>(count, zero); for i in 0..<count { o[i] = f(p[i]) }; return o }
}

/// A hand in the small picture: its bones, and the length from the wrist to the middle knuckle.
struct Hand {
    typealias Spot = (x: Float, y: Float)
    let bones: [(a: Spot, b: Spot, palm: Bool)], middle: Spot, size: Float
}

/// Keeps the person's outline steady. The search sometimes takes a coat, a shelf or a pile of papers for part of the person for a moment,
/// mostly when a hand passes near them. This remembers what the room looks like: a place that still looks like the room is not the person.
/// Works on a small copy of the picture, on the processor. Used from one queue only.
final class Steady {
    private(set) var w = 0, h = 0
    private var room = Plane<Float>(0, 0)        // B, G, R of the empty room
    private var known = Plane<Bool>(0, false)        // whether the room was seen there
    private var proof = Plane<Float>(0, 0)       // 1 = the picture there has changed since it was the room
    private var before = Plane<UInt8>(0, 0)      // the previous small picture
    private var last = Plane<Float>(0, 0)        // the previous outline
    private var motion = Plane<Float>(0, 0)      // how much the picture moved lately
    private var since = Plane<Int32>(0, 0)       // pictures since the person was there
    private var calmMe = Plane<Float>(0, 0)      // the outline of that moment
    private var calm = Plane<Float>(0, 0), noHand = 0        // B, G, R before a hand came near, with whatever was there; pictures since a hand was seen

    /// `mask` and `rough` (0 or 1): w*h, `picture`: w*h*4 BGRA. Returns the steadied mask.
    func apply(mask: Plane<UInt8>, rough: Plane<Float>, hands: [Hand] = [], picture p: Plane<UInt8>, w: Int, h: Int) -> Plane<UInt8> {
        let n = w * h
        let fresh = w != self.w || h != self.h
        if fresh {
            self.w = w; self.h = h
            room = Plane(n * 3, 0); known = Plane(n, false); proof = Plane(n, 1)
            before = p; last = Plane(n, 0); motion = Plane(n, 0)
            since = Plane(n, 1000); calmMe = Plane(n, 0); calm = Plane(n * 3, 0); for i in 0..<n { for c in 0..<3 { calm[i * 3 + c] = Float(p[i * 4 + c]) } }; noHand = 0
        }
        // How far each place is from the empty room, and from the previous picture.
        var far = Plane<Float>(n, 0), moved = Plane<Float>(n, 0)
        for i in 0..<n {
            var a: Float = 0, b: Float = 0
            for c in 0..<3 {
                let v = Float(p[i * 4 + c])
                a = max(a, abs(v - room[i * 3 + c])); b = max(b, abs(v - Float(before[i * 4 + c])))
            }
            far[i] = known[i] ? a : 255; moved[i] = b
        }
        far = Self.box(far, w, h, 1); moved = Self.box(moved, w, h, 1)
        for i in 0..<n where far[i] > 20 { proof[i] = 1 }
        // A few pixels around a real change count too, so soft edges such as hair are kept.
        let near = Self.spread(proof, w, h, 3)

        // Two searches: `mask` draws fine edges but takes a chair or a coat behind the person for a part of them; `rough` has coarse
        // edges but knows better what is a person. The rough one decides what belongs, the fine one draws the edge.
        let inside = Self.box(rough, w, h, 2), beside = Self.spread(rough, w, h, 3), level = Plane<Float>(n, 0)
        for i in 0..<n where beside[i] > 0.5 {
            let m = Float(mask[i]) / 255, lo = 0.75 - 0.45 * inside[i]
            level[i] = Self.ramp(m, lo, min(lo + 0.35, 1)) * Self.ramp(inside[i], 0.08, 0.3)
            // A quick hand is found by the rough search first. It counts when something new moves there.
            if inside[i] > 0.9, known[i], far[i] > 35, moved[i] > 8 || motion[i] > 8 || m > 0.1 { level[i] = 1 }
        }
        let out = Plane<Float>(n, 0), refused = Plane<Bool>(n, false)
        for i in 0..<n {
            if level[i] > 0, near[i] < 0.5 { refused[i] = true } else { out[i] = level[i] }
        }
        giveBack(out, refused, level)
        let held = hold(hands, far, p, out)
        for i in 0..<n { out[i] = max(out[i], held[i]) }
        for i in 0..<n {
            // Where nothing moves, the outline changes slowly; where something moves, at once.
            motion[i] = max(moved[i], motion[i] * 0.7)
            let k = fresh ? 1 : min(1, 0.3 + motion[i] / 10)
            out[i] = last[i] + (out[i] - last[i]) * k
        }
        dropSpecks(out)
        last = out
        // Learn the room, away from the person.
        // What either search takes for a person is not learned, or a resting hand would become a part of the room.
        let anyone = Plane<Float>(n, 0)
        for i in 0..<n { anyone[i] = mask[i] > 25 || rough[i] > 0.5 || held[i] > 0 ? 1 : 0 }
        // Nor is anything near a hand, or where the person was a second ago: a shirt that is lost for a moment behind a phone would
        // be taken for the room, and stay lost.
        let body = Self.spread(anyone, w, h, 4)
        for i in 0..<n { since[i] = out[i] > 0.5 ? 0 : since[i] + 1 }
        for i in 0..<n where body[i] < 0.5 && since[i] > 30 && !Self.close(i, w, hands, 2.4) {
            let k: Float = known[i] ? 0.08 : 1
            for c in 0..<3 { room[i * 3 + c] += (Float(p[i * 4 + c]) - room[i * 3 + c]) * k }
            known[i] = true; proof[i] = max(0, proof[i] - 0.15)
        }
        before = p
        return Self.box(out, w, h, 1).map(UInt8(0)) { UInt8(min(max($0, 0), 1) * 255) }
    }

    private static func close(_ i: Int, _ w: Int, _ hands: [Hand], _ r: Float) -> Bool {
        for a in hands { let x = Float(i % w) - a.middle.x, y = Float(i / w) - a.middle.y; if x * x + y * y < a.size * a.size * r * r { return true } }
        return false
    }
    /// The fingers, drawn from the bones of the hand, and what the hand holds: something connected to the hand and close to it,
    /// that is neither the room nor what was seen there before the hand came, such as the chair or the person's own shoulder.
    private func hold(_ hands: [Hand], _ far: Plane<Float>, _ p: Plane<UInt8>, _ out: Plane<Float>) -> Plane<Float> {
        let held = Plane<Float>(w * h, 0)
        noHand = hands.isEmpty ? noHand + 1 : 0
        for hand in hands {
            let reach = hand.size * 2.4, m = hand.middle
            let x0 = max(0, Int(m.x - reach)), x1 = min(w - 1, Int(m.x + reach)), y0 = max(0, Int(m.y - reach)), y1 = min(h - 1, Int(m.y + reach))
            guard x0 < x1, y0 < y1 else { continue }
            let bw = x1 - x0 + 1, bh = y1 - y0 + 1, change = Plane<Float>(bw * bh, 0), new = Plane<Float>(bw * bh, 0), mine = Plane<Bool>(bw * bh, false)
            for y in y0...y1 { for x in x0...x1 {
                let i = y * w + x; var d: Float = 0
                for c in 0..<3 { d = max(d, abs(Float(p[i * 4 + c]) - calm[i * 3 + c])) }
                // Where the room was never seen there was always the person, so anything else is in front of them.
                change[(y - y0) * bw + x - x0] = known[i] ? min(far[i], d) : d
                // A thing in front of the person makes the search lose the shirt around it; what looks as it did a moment ago is still the person.
                if d < 20, calmMe[i] > 0.5 { held[i] = 1 }
            } }
            for y in y0...y1 { for x in x0...x1 where (Float(x) - m.x) * (Float(x) - m.x) + (Float(y) - m.y) * (Float(y) - m.y) < reach * reach {
                let j = (y - y0) * bw + x - x0; if change[j] > 28 { new[j] = 1 }
            } }
            // A finger is about a tenth of the hand's length to each side of its bone; a little more counts when it was not there before.
            var stack: [Int] = []
            for b in hand.bones {
                let thin = hand.size * (b.palm ? 0.12 : 0.08), wide = thin + hand.size * 0.07, vx = b.b.x - b.a.x, vy = b.b.y - b.a.y, long = max(vx * vx + vy * vy, 0.01)
                let ax = max(x0, Int(min(b.a.x, b.b.x) - wide)), bx = min(x1, Int(max(b.a.x, b.b.x) + wide) + 1), ay = max(y0, Int(min(b.a.y, b.b.y) - wide)), by = min(y1, Int(max(b.a.y, b.b.y) + wide) + 1)
                guard ax <= bx, ay <= by else { continue }
                for y in ay...by { for x in ax...bx {
                    let j = (y - y0) * bw + x - x0; if mine[j] { continue }
                    let t = min(max(((Float(x) - b.a.x) * vx + (Float(y) - b.a.y) * vy) / long, 0), 1), ex = Float(x) - b.a.x - t * vx, ey = Float(y) - b.a.y - t * vy, d = ex * ex + ey * ey
                    if d < thin * thin || d < wide * wide && change[j] > 28 { mine[j] = true; held[y * w + x] = 1; stack.append(j) }
                } }
            }
            // Thin lines are only edges that moved a little. Then small gaps are closed: a part of a thing can have the colour of the wall behind it.
            let thick = Self.spread(new.map(Float(0)) { 1 - $0 }, bw, bh, 2).map(Float(0)) { 1 - $0 }
            let solid = Self.spread(Self.spread(thick, bw, bh, 5).map(Float(0)) { 1 - $0 }, bw, bh, 3)
            while let j = stack.popLast() {
                let x = j % bw
                for (k, ok) in [(j - 1, x > 0), (j + 1, x < bw - 1), (j - bw, j >= bw), (j + bw, j < bw * bh - bw)] where ok && !mine[k] && solid[k] < 0.5 {
                    mine[k] = true; held[(k / bw + y0) * w + k % bw + x0] = 1; stack.append(k)
                }
            }
            // A closed gap inside the thing is a part of it, unless the room is really seen through it.
            let seen = Plane<Bool>(bw * bh, false)
            for s in 0..<bw * bh where !mine[s] && !seen[s] {
                var part: [Int] = [], open = false, sum: Float = 0
                seen[s] = true; stack.append(s)
                while let j = stack.popLast() {
                    part.append(j); sum += change[j]; let x = j % bw
                    if x == 0 || x == bw - 1 || j < bw || j >= bw * bh - bw { open = true; continue }
                    for k in [j - 1, j + 1, j - bw, j + bw] where !mine[k] && !seen[k] { seen[k] = true; stack.append(k) }
                }
                if !open, sum > 9 * Float(part.count) { for j in part { held[(j / bw + y0) * w + j % bw + x0] = 1 } }
            }
        }
        // A quick hand is lost for a few pictures; it must not be remembered as something that was there before.
        if !hands.isEmpty || noHand > 10 {
            for i in 0..<w * h where !Self.close(i, w, hands, 3) {
                for c in 0..<3 { calm[i * 3 + c] += (Float(p[i * 4 + c]) - calm[i * 3 + c]) * 0.2 }
                calmMe[i] += (out[i] - calmMe[i]) * 0.2
            }
        }
        return held
    }

    /// A refused patch that is surrounded by the person is a part of them that happens to have the room's colour, such as a white shirt before a white wall.
    private func giveBack(_ out: Plane<Float>, _ refused: Plane<Bool>, _ level: Plane<Float>) {
        let seen = Plane<Bool>(refused.count, false); var stack: [Int] = []
        for s in 0..<refused.count where refused[s] && !seen[s] {
            var part: [Int] = [], person = 0, outside = 0
            seen[s] = true; stack.append(s)
            while let i = stack.popLast() {
                part.append(i); let x = i % w
                for (j, ok) in [(i - 1, x > 0), (i + 1, x < w - 1), (i - w, i >= w), (i + w, i < refused.count - w)] where ok {
                    if refused[j] { if !seen[j] { seen[j] = true; stack.append(j) } } else if out[j] > 0.5 { person += 1 } else { outside += 1 }
                }
            }
            if person > outside * 3 { for i in part { out[i] = level[i] } }
        }
    }

    /// Small pieces that are not connected to anyone are removed. A hand at the edge of the picture is larger than this.
    private func dropSpecks(_ out: Plane<Float>) {
        let seen = Plane<Bool>(out.count, false); var stack: [Int] = []
        let least = out.count / 250
        for s in 0..<out.count where out[s] > 0.02 && !seen[s] {
            var part: [Int] = []; seen[s] = true; stack.append(s)
            while let i = stack.popLast() {
                part.append(i); let x = i % w
                if x > 0, out[i - 1] > 0.02, !seen[i - 1] { seen[i - 1] = true; stack.append(i - 1) }
                if x < w - 1, out[i + 1] > 0.02, !seen[i + 1] { seen[i + 1] = true; stack.append(i + 1) }
                if i >= w, out[i - w] > 0.02, !seen[i - w] { seen[i - w] = true; stack.append(i - w) }
                if i < out.count - w, out[i + w] > 0.02, !seen[i + w] { seen[i + w] = true; stack.append(i + w) }
            }
            if part.count < least { for i in part { out[i] = 0 } }
        }
    }

    @inline(__always) private static func ramp(_ v: Float, _ a: Float, _ b: Float) -> Float { min(max((v - a) / (b - a), 0), 1) }
    private static func box(_ a: Plane<Float>, _ w: Int, _ h: Int, _ r: Int) -> Plane<Float> {
        let k = 1 / Float((2 * r + 1) * (2 * r + 1))
        return pass(pass(a, w, h, r, 1) { $0 + $1 }, w, h, r, w) { $0 + $1 }.map(Float(0)) { $0 * k }
    }
    private static func spread(_ a: Plane<Float>, _ w: Int, _ h: Int, _ r: Int) -> Plane<Float> { pass(pass(a, w, h, r, 1) { $0 > $1 ? $0 : $1 }, w, h, r, w) { $0 > $1 ? $0 : $1 } }
    /// Joins every place with its neighbours up to `r` away, along the row (step 1) or the column (step w).
    @inline(__always) private static func pass(_ a: Plane<Float>, _ w: Int, _ h: Int, _ r: Int, _ step: Int, _ f: (Float, Float) -> Float) -> Plane<Float> {
        let o = Plane<Float>(a.count, 0)
        for y in 0..<h { for x in 0..<w {
            let i = y * w + x, at = step == 1 ? x : y, end = step == 1 ? w : h
            var v = a[i]
            if at >= r, at + r < end { for d in 1...r { v = f(f(v, a[i - d * step]), a[i + d * step]) } }
            else { for d in 1...r { v = f(f(v, a[at - d >= 0 ? i - d * step : i]), a[at + d < end ? i + d * step : i]) } }
            o[i] = v
        } }
        return o
    }
}
