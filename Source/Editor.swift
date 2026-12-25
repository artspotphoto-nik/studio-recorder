// Studio Recorder. Created by Nikolas Smirnov.
// Copyright © 2026 Nikolas Smirnov.
// License: GNU GPL version 3 (LICENSE), with additional terms under section 7 (NOTICE.md). No warranty.

import AVFoundation
import SwiftUI
import UniformTypeIdentifiers

struct EditCue: Identifiable, Equatable { let id: Int; var start: Double, end: Double, text: String }

/// The caption editor: text list, video and timeline all work on the same captions.
@MainActor final class Editor: ObservableObject {
    static let shared = Editor()
    @Published var url: URL?
    @Published private(set) var version = ""     // "" is the original, "en" and "he" are translations
    @Published var cues: [EditCue] = [] { didSet { drawTimeline?(); refreshCurrent() } }
    @Published var selected: Int?          { didSet { drawTimeline?() } }
    @Published var current: Int?           // caption shown at this moment
    @Published var playing = false
    @Published var aspect = 16.0 / 9
    @Published var saved = true
    @Published var problem = ""
    @Published var style: CaptionStyle = Saved.one("captionStyle") ?? CaptionStyle() { didSet { UserDefaults.standard.set(try? JSONEncoder().encode(style), forKey: "captionStyle") } }
    let player = AVPlayer(), clock = PlayClock()
    var duration = 0.0, peaks: [Float] = []
    var drawTimeline: (() -> Void)?, follow: (() -> Void)?
    private var nextID = 1, backedUp = false, saver: Timer?, loading: Task<Void, Never>?, observers: [Any] = []
    private var past: [[EditCue]] = [], future: [[EditCue]] = [], lastEdit = (id: -1, at: 0.0)
    static let shortest = 0.2

    init() {
        observers.append(player.addPeriodicTimeObserver(forInterval: CMTime(value: 1, timescale: 30), queue: .main) { t in
            MainActor.assumeIsolated { let e = Editor.shared; e.clock.time = t.seconds; e.refreshCurrent(); e.follow?(); e.drawTimeline?() }
        })
        observers.append(player.observe(\.timeControlStatus) { p, _ in let on = p.timeControlStatus != .paused; DispatchQueue.main.async { MainActor.assumeIsolated { Editor.shared.playing = on } } })
    }

    var srt: URL? { url.map { Captions.srt($0, version) } }
    var versions: [String] { guard let url else { return [] }; return [""] + ["en", "he"].filter { FileManager.default.fileExists(atPath: Captions.srt(url, $0).path) } }
    func show(_ v: String) { save(); guard saved else { return }; version = v; load(url, again: true) }

    /// After new captions were made. What was typed into the ones they replace must not be saved over them.
    func reload(_ v: String) { if v == version { saver?.invalidate(); saved = true }; show(v) }

    func load(_ u: URL?, again: Bool = false) {
        guard u != url || again else { return }
        saveOrRescue(); player.pause()
        if u != url { version = "" }
        url = u; past = []; future = []; selected = nil; problem = ""; saved = true; backedUp = false
        let text = srt.flatMap { try? String(contentsOf: $0, encoding: .utf8) }
        if text == nil, let srt, FileManager.default.fileExists(atPath: srt.path) { problem = L("לא ניתן לקרוא את קובץ הכתוביות הקיים", "The existing captions file could not be read"); backedUp = false }
        cues = number(text.map(Captions.read) ?? [])
        guard !again else { return }
        peaks = []; duration = 0; clock.time = 0; loading?.cancel()
        guard let u else { player.replaceCurrentItem(with: nil); return }
        let asset = AVURLAsset(url: u)
        player.replaceCurrentItem(with: AVPlayerItem(asset: asset))
        loading = Task {
            if let d = try? await asset.load(.duration).seconds, url == u { duration = d }
            if let t = try? await asset.loadTracks(withMediaType: .video).first, let (s, m) = try? await t.load(.naturalSize, .preferredTransform), url == u {
                let r = CGRect(origin: .zero, size: s).applying(m); if r.height > 0 { aspect = r.width / r.height }
            }
            drawTimeline?()
            let p = await Task.detached { await Captions.peaks(u) }.value
            if url == u, !Task.isCancelled { peaks = p; drawTimeline?() }
        }
    }
    private func number(_ c: [Cue]) -> [EditCue] { c.sorted { $0.start < $1.start }.map { defer { nextID += 1 }; return EditCue(id: nextID, start: $0.start, end: $0.end, text: $0.text) } }

    // MARK: play

    func seek(_ t: Double) {
        let t = min(max(0, t), max(0, duration - 0.01))
        clock.time = t; player.seek(to: CMTime(seconds: t, preferredTimescale: 600), toleranceBefore: .zero, toleranceAfter: .zero)
        refreshCurrent(); drawTimeline?()
    }
    func toggle() {
        if playing { player.pause() } else { if duration > 0, clock.time > duration - 0.1 { seek(0) }; player.play() }
    }
    /// J, K and L as in a video editor: -1 plays backwards, 1 forwards, 0 stops. Pressing again doubles the speed, up to 8.
    func shuttle(_ way: Float) {
        guard way != 0 else { player.pause(); return }
        guard duration > 0, way > 0 ? clock.time < duration - 0.1 : clock.time > 0.01 else { return }
        player.rate = player.rate * way > 0 ? min(8, max(-8, player.rate * 2)) : way
    }
    /// Goes by the place of the key, so it also works with a Hebrew keyboard. False: the key is not ours.
    func key(_ code: UInt16, again: Bool = false) -> Bool {
        guard url != nil, [49, 38, 40, 37, 11].contains(code) else { return false }
        if !again { switch code { case 49: toggle(); case 38: shuttle(-1); case 40: shuttle(0); case 11: cut(); default: shuttle(1) } }
        return true
    }
    private func refreshCurrent() {
        let t = clock.time, c = cues.first { t >= $0.start - 0.001 && t < $0.end }?.id
        if c != current { current = c }
    }
    func pick(_ id: Int) { selected = id; if let c = cues.first(where: { $0.id == id }) { seek(c.start) } }
    func step(_ d: Int) {
        guard !cues.isEmpty else { return }
        let i = cues.firstIndex { $0.id == selected } ?? cues.firstIndex { $0.id == current } ?? (d > 0 ? -1 : cues.count)
        pick(cues[min(max(0, i + d), cues.count - 1)].id)
    }

    // MARK: edit

    /// Typing in one caption counts as one step for undo.
    private func remember(_ id: Int = -1) {
        let now = ProcessInfo.processInfo.systemUptime
        if id < 0 || id != lastEdit.id || now - lastEdit.at > 2 { past.append(cues); if past.count > 200 { past.removeFirst() } }
        lastEdit = (id, now); future = []
    }
    func begin() { remember() }            // before a drag on the timeline
    private func changed() {
        saved = false; problem = ""; saver?.invalidate()
        saver = Timer.scheduledTimer(withTimeInterval: 1, repeats: false) { _ in MainActor.assumeIsolated { Editor.shared.save() } }
    }
    var canUndo: Bool { !past.isEmpty }; var canRedo: Bool { !future.isEmpty }
    func undo() { if let p = past.popLast() { future.append(cues); cues = p; lastEdit.id = -1; changed() } }
    func redo() { if let f = future.popLast() { past.append(cues); cues = f; lastEdit.id = -1; changed() } }

    func setText(_ id: Int, _ t: String) {
        guard let i = cues.firstIndex(where: { $0.id == id }), cues[i].text != t else { return }
        remember(id); cues[i].text = t; changed()
    }
    /// Moves the edges, but never over a neighbour.
    func setTimes(_ id: Int, _ a: Double?, _ b: Double?, note: Bool = true) {
        guard let i = cues.firstIndex(where: { $0.id == id }) else { return }
        let low = i > 0 ? cues[i - 1].end : 0, high = i + 1 < cues.count ? cues[i + 1].start : max(duration, cues[i].end)
        var c = cues[i]
        if let a, let b {              // the whole caption
            let len = b - a, s = min(max(a, low), max(low, high - len)); c.start = s; c.end = min(s + len, high)
        } else if let a { c.start = min(max(a, low), c.end - Self.shortest) } else if let b { c.end = max(min(b, high), c.start + Self.shortest) }
        guard c != cues[i], c.end > c.start else { return }
        if note { remember() }
        cues[i] = c; changed()
    }
    func remove(_ id: Int) {
        guard let i = cues.firstIndex(where: { $0.id == id }) else { return }
        remember(); cues.remove(at: i); selected = cues.isEmpty ? nil : cues[min(i, cues.count - 1)].id; changed()
    }
    /// A new empty caption at the playhead, or in the next free place after it.
    func add() {
        guard duration > 0 else { return }
        var t = clock.time
        for c in cues where c.end > t { if c.start - t >= 0.5 { break }; t = c.end }
        let next = cues.first { $0.start >= t }?.start ?? duration
        guard next - t >= Self.shortest else { tell(L("אין כאן מקום לכתובית נוספת", "There is no room here for another caption")); return }
        remember(); problem = ""
        let c = EditCue(id: nextID, start: t, end: min(t + 2, next), text: ""); nextID += 1
        cues.insert(c, at: cues.firstIndex { $0.start >= t } ?? cues.count); selected = c.id; seek(t); changed()
    }
    /// The scissors: cuts the caption under the playhead exactly there, and the words are shared in the same proportion.
    func cut() {
        let t = clock.time
        guard let c = cues.first(where: { t >= $0.start && t < $0.end }) else { tell(L("אין כתובית במיקום הסמן", "There is no caption at the playhead")); return }
        guard c.text.split(whereSeparator: \.isWhitespace).count > 1 else { tell(L("אי אפשר לחתוך כתובית של מילה אחת", "A caption of one word cannot be cut")); return }
        guard t - c.start >= Self.shortest, c.end - t >= Self.shortest else { tell(L("הסמן קרוב מדי לקצה הכתובית", "The playhead is too close to the caption's edge")); return }
        split(c.id, at: t); selected = cues.first { $0.start == t }?.id
    }
    /// A note about the last action; it leaves by itself.
    private func tell(_ s: String) { problem = s; DispatchQueue.main.asyncAfter(deadline: .now() + 4) { MainActor.assumeIsolated { if Editor.shared.problem == s { Editor.shared.problem = "" } } } }
    /// Cuts the caption in two, at a given time or at the word nearest to the middle; the time is shared by length.
    func split(_ id: Int, at: Double? = nil) {
        guard let i = cues.firstIndex(where: { $0.id == id }) else { return }
        let w = cues[i].text.split(whereSeparator: \.isWhitespace).map(String.init), c = cues[i]
        guard w.count > 1, c.end - c.start >= 2 * Self.shortest else { return }
        let total = Double(w.reduce(0) { $0 + $1.count })
        let goal = total * (at.map { ($0 - c.start) / (c.end - c.start) } ?? 0.5)
        let k = (1..<w.count).min { a, b in abs(Double(w[..<a].reduce(0) { $0 + $1.count }) - goal) < abs(Double(w[..<b].reduce(0) { $0 + $1.count }) - goal) }!
        let share = Double(w[..<k].reduce(0) { $0 + $1.count }) / total
        let m = min(max(at ?? c.start + (c.end - c.start) * share, c.start + Self.shortest), c.end - Self.shortest)
        remember()
        cues[i].text = w[..<k].joined(separator: " "); cues[i].end = m
        cues.insert(EditCue(id: nextID, start: m, end: c.end, text: w[k...].joined(separator: " ")), at: i + 1); nextID += 1; changed()
    }
    func merge(_ id: Int) {
        guard let i = cues.firstIndex(where: { $0.id == id }), i + 1 < cues.count else { return }
        remember(); cues[i].text = [cues[i].text, cues[i + 1].text].filter { !$0.isEmpty }.joined(separator: " "); cues[i].end = cues[i + 1].end; cues.remove(at: i + 1); changed()
    }

    private var text: String {
        Captions.text(cues.filter { !$0.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }.map { Cue(start: $0.start, end: $0.end, text: $0.text.trimmingCharacters(in: .whitespacesAndNewlines).replacingOccurrences(of: "\n\n", with: "\n")) })
    }
    var rescue = Store.standard
    /// Before the captions leave the screen: when their folder is gone, such as a disk that was unplugged, they go to the standard one.
    func saveOrRescue() {
        save()
        guard !saved, let srt else { return }
        let f = rescue.appendingPathComponent(srt.lastPathComponent)
        do {
            try FileManager.default.createDirectory(at: rescue, withIntermediateDirectories: true)
            try Captions.keepOld(f); try text.write(to: f, atomically: true, encoding: .utf8)
            Model.shared.message = L("התיקייה של הסרטון לא זמינה, ולכן הכתוביות נשמרו בתיקייה הרגילה: \(f.lastPathComponent)", "The video's folder is not available, so the captions were saved in the standard folder: \(f.lastPathComponent)")
        } catch { Model.shared.message = L("הכתוביות לא נשמרו: \(error.localizedDescription)", "The captions were not saved: \(error.localizedDescription)") }
    }
    /// The first save keeps a copy of the file as it was before editing.
    func save() {
        saver?.invalidate(); saver = nil
        guard !saved, let srt else { return }
        do {
            let fm = FileManager.default
            if !backedUp, fm.fileExists(atPath: srt.path) {
                let b = ["לפני עריכה.srt", "before editing.srt"].map { srt.deletingPathExtension().appendingPathExtension($0) }
                if !b.contains(where: { fm.fileExists(atPath: $0.path) }) { try fm.copyItem(at: srt, to: b[Lang.now == .he ? 0 : 1]) }
            }
            backedUp = true
            try text.write(to: srt, atomically: true, encoding: .utf8)
            saved = true
        } catch { problem = L("השמירה נכשלה: \(error.localizedDescription)", "Could not save: \(error.localizedDescription)") }
    }

    static func stamp(_ t: Double) -> String { let c = Int((max(0, t) * 100).rounded()); return String(format: "%d:%02d:%02d.%02d", c / 360_000, c / 6000 % 60, c / 100 % 60, c % 100) }
    static func seconds(_ s: String) -> Double? {
        let p = s.trimmingCharacters(in: .whitespaces).replacingOccurrences(of: ",", with: ".").split(separator: ":", omittingEmptySubsequences: false).map { Double($0) }
        guard !p.isEmpty, p.count < 4, !p.contains(where: { $0 == nil || $0! < 0 || !$0!.isFinite }) else { return nil }
        return p.reduce(0) { $0 * 60 + $1! }
    }
}
@MainActor final class PlayClock: ObservableObject { @Published var time = 0.0 }

// MARK: timeline

struct Timeline: NSViewRepresentable {
    func makeNSView(context: Context) -> TimelineView { TimelineView() }
    func updateNSView(_ v: TimelineView, context: Context) { v.needsDisplay = true }
}

/// Always runs left to right, as in every video editor.
final class TimelineView: NSView {
    private var from = 0.0, scale = 90.0      // first visible second, points per second
    private enum Grab { case head, move(Int, Double, Double), start(Int), end(Int) }
    private var grab: Grab?, moved = false, keys: Any?
    private var e: Editor { .shared }
    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { true }
    override init(frame: NSRect) {
        super.init(frame: frame)
        setAccessibilityElement(true); setAccessibilityRole(.group); setAccessibilityLabel(L("ציר זמן", "Timeline"))
        e.drawTimeline = { [weak self] in self?.needsDisplay = true }
        e.follow = { [weak self] in
            guard let self, e.playing, grab == nil else { return }
            let x = (e.clock.time - from) * scale
            if x < 0 || x > bounds.width * 0.85 { from = clamp(e.clock.time - bounds.width * 0.15 / scale) }
        }
    }
    required init?(coder: NSCoder) { nil }
    /// The play keys work in the whole window, except while typing in a field.
    override func viewDidMoveToWindow() {
        if let keys { NSEvent.removeMonitor(keys) }; keys = nil
        guard window != nil else { return }
        keys = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] ev in
            MainActor.assumeIsolated {
                guard let w = self?.window, ev.window === w, w.attachedSheet == nil, !(w.firstResponder is NSText), ev.modifierFlags.isDisjoint(with: [.command, .control, .option]) else { return false }
                return Editor.shared.key(ev.keyCode, again: ev.isARepeat)
            } ? nil : ev
        }
        DispatchQueue.main.async { [weak self] in if let self { window?.makeFirstResponder(self) } }   // not in the first text field
    }
    private func clamp(_ t: Double) -> Double { min(max(0, t), max(0, e.duration - bounds.width / scale * 0.9)) }
    func zoom(_ k: Double, at x: Double) {
        let t = from + x / scale
        scale = min(max(scale * k, min(20, bounds.width / max(e.duration, 1))), 500); from = clamp(t - x / scale); needsDisplay = true
    }
    private let ruler = 22.0
    private func box(_ c: EditCue) -> NSRect { NSRect(x: (c.start - from) * scale, y: bounds.height - 48, width: max(3, (c.end - c.start) * scale), height: 40) }

    override func draw(_ r: NSRect) {
        rgb("0D0B1A").setFill(); bounds.fill()
        let w = bounds.width, to = from + w / scale
        let step = [0.5, 1, 2, 5, 10, 30, 60, 300, 600].first { $0 * scale >= 80 } ?? 1800
        var t = (from / step).rounded(.down) * step
        while t <= to {
            let x = (t - from) * scale
            rgb("FFFFFF", 0.09).setFill(); NSRect(x: x, y: ruler, width: 1, height: bounds.height - ruler).fill()
            let s = Int(t), l = (s >= 3600 ? String(format: "%d:%02d:%02d", s / 3600, s / 60 % 60, s % 60) : String(format: "%d:%02d", s / 60, s % 60)) + (step < 1 && t != t.rounded() ? ".5" : "")
            NSAttributedString(string: l, attributes: [.font: NSFont.monospacedDigitSystemFont(ofSize: 10, weight: .regular), .foregroundColor: rgb("A8A6C6")]).draw(at: NSPoint(x: x + 4, y: 4))
            t += step
        }
        let mid = (ruler + bounds.height - 54) / 2, tall = max(4, (bounds.height - 54 - ruler) / 2 - 2)
        rgb("7D6BFF", 0.8).setFill()
        var x = 0.0
        while x < w {
            let a = Int((from + x / scale) * Captions.peakRate), b = max(a + 1, Int((from + (x + 2) / scale) * Captions.peakRate))
            if a >= e.peaks.count { break }
            let h = Double(e.peaks[a..<min(b, e.peaks.count)].max() ?? 0) * tall
            NSRect(x: x, y: mid - h, width: 1.4, height: max(1, h * 2)).fill(); x += 2
        }
        for c in e.cues where c.end > from && c.start < to {
            let b = box(c).insetBy(dx: 0.75, dy: 0), on = c.id == e.selected, p = NSBezierPath(roundedRect: b, xRadius: 7, yRadius: 7)
            rgb(on ? "1FBF9A" : "332C63").setFill(); p.fill()
            rgb(on ? "B9FFE9" : "7D6BFF", 0.9).setStroke(); p.lineWidth = on ? 1.5 : 1; p.stroke()
            if b.width > 24 {
                let ps = NSMutableParagraphStyle(); ps.lineBreakMode = .byTruncatingTail; ps.alignment = .center; ps.baseWritingDirection = CaptionArt.isHebrew(c.text) ? .rightToLeft : .leftToRight
                NSAttributedString(string: c.text.replacingOccurrences(of: "\n", with: " "), attributes: [.font: NSFont.systemFont(ofSize: 11.5, weight: .medium), .foregroundColor: on ? rgb("06231C") : NSColor.white, .paragraphStyle: ps])
                    .draw(in: NSRect(x: b.minX + 8, y: b.midY - 8, width: b.width - 16, height: 16))
            }
        }
        let px = (e.clock.time - from) * scale
        if px >= -6, px <= w + 6 {
            rgb("FF4561").setFill(); NSRect(x: px - 0.75, y: 0, width: 1.5, height: bounds.height).fill()
            let k = NSBezierPath(); k.move(to: NSPoint(x: px - 6, y: 0)); k.line(to: NSPoint(x: px + 6, y: 0)); k.line(to: NSPoint(x: px, y: 10)); k.close(); k.fill()
        }
    }

    private func hit(_ p: NSPoint) -> Grab {
        guard p.y >= bounds.height - 52 else { return .head }
        // The selected caption's edges win over a neighbour that touches them.
        for c in e.cues.sorted(by: { a, _ in a.id == e.selected }) {
            let b = box(c), g = min(7, b.width / 3)
            if abs(p.x - b.minX) <= g, p.x >= b.minX - 3 { return .start(c.id) }
            if abs(p.x - b.maxX) <= g, p.x <= b.maxX + 3 { return .end(c.id) }
            if p.x > b.minX, p.x < b.maxX { return .move(c.id, from + p.x / scale - c.start, c.end - c.start) }
        }
        return .head
    }
    override func mouseDown(with ev: NSEvent) {
        window?.makeFirstResponder(self)
        let p = convert(ev.locationInWindow, from: nil); grab = hit(p); moved = false
        switch grab! { case .head: e.seek(from + p.x / scale); case .move(let id, _, _), .start(let id), .end(let id): e.selected = id }
    }
    override func mouseDragged(with ev: NSEvent) {
        let p = convert(ev.locationInWindow, from: nil), t = from + p.x / scale
        guard let grab else { return }
        if case .head = grab { e.seek(t); return }
        if !moved { e.begin(); moved = true }
        switch grab {
        case .move(let id, let d, let len): e.setTimes(id, t - d, t - d + len, note: false)
        case .start(let id): e.setTimes(id, t, nil, note: false)
        case .end(let id): e.setTimes(id, nil, t, note: false)
        case .head: break
        }
    }
    override func mouseUp(with ev: NSEvent) {
        if !moved, case .move(let id, _, _) = grab { e.pick(id) }
        grab = nil
    }
    override func mouseMoved(with ev: NSEvent) {
        switch hit(convert(ev.locationInWindow, from: nil)) { case .start, .end: NSCursor.resizeLeftRight.set(); case .move: NSCursor.openHand.set(); case .head: NSCursor.arrow.set() }
    }
    override func updateTrackingAreas() {
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseMoved, .activeInKeyWindow, .inVisibleRect], owner: self))
    }
    override func scrollWheel(with ev: NSEvent) {
        if ev.modifierFlags.contains(.command) { zoom(exp(ev.scrollingDeltaY * 0.01), at: convert(ev.locationInWindow, from: nil).x); return }
        let d = abs(ev.scrollingDeltaX) > abs(ev.scrollingDeltaY) ? ev.scrollingDeltaX : ev.scrollingDeltaY
        from = clamp(from - d * (ev.hasPreciseScrollingDeltas ? 1 : 12) / scale); needsDisplay = true
    }
    override func magnify(with ev: NSEvent) { zoom(1 + ev.magnification, at: convert(ev.locationInWindow, from: nil).x) }
    override func keyDown(with ev: NSEvent) {
        switch ev.keyCode {
        case 123: e.seek(e.clock.time - 1)
        case 124: e.seek(e.clock.time + 1)
        case 51, 117: if let s = e.selected { e.remove(s) }
        default: super.keyDown(with: ev)
        }
    }
}

// MARK: window

struct PlayerSurface: NSViewRepresentable {
    func makeNSView(context: Context) -> NSView { let v = NSView(), l = AVPlayerLayer(player: Editor.shared.player); l.videoGravity = .resizeAspect; v.layer = l; v.wantsLayer = true; return v }
    func updateNSView(_ v: NSView, context: Context) {}
}

struct CueRow: View {
    let cue: EditCue, number: Int, on: Bool, now: Bool, last: Bool
    @State var a = ""
    @State var b = ""
    @FocusState var focus: Int?
    var body: some View {
        let e = Editor.shared
        HStack(alignment: .top, spacing: 10) {
            VStack(spacing: 4) { stamp($a, 1); stamp($b, 2) }.environment(\.layoutDirection, .leftToRight)
            TextField(L("טקסט הכתובית", "Caption text"), text: Binding(get: { cue.text }, set: { e.setText(cue.id, $0) }), axis: .vertical)
                .textFieldStyle(.plain).font(.system(size: 14)).modifier(Natural(text: cue.text)).focused($focus, equals: 0).padding(8).frame(maxWidth: .infinity, minHeight: 46, alignment: .topLeading)
                .background(Color.black.opacity(0.28), in: RoundedRectangle(cornerRadius: 8))
            VStack(spacing: 8) {
                Button { e.remove(cue.id) } label: { Image(systemName: "trash") }.help(L("מחיקת הכתובית", "Delete caption"))
                Menu { Button(L("פיצול לשתי כתוביות", "Split into two captions")) { e.split(cue.id) }; Button(L("מיזוג עם הבאה", "Merge with next")) { e.merge(cue.id) }.disabled(last) } label: { Image(systemName: "ellipsis") }.menuStyle(.button).menuIndicator(.hidden).fixedSize()
            }.buttonStyle(.plain).foregroundStyle(Ink.soft)
        }
        .padding(10).background(on ? Ink.raised : Ink.card, in: RoundedRectangle(cornerRadius: 12))
        .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(on ? AnyShapeStyle(Ink.glow) : now ? AnyShapeStyle(Ink.coral.opacity(0.8)) : AnyShapeStyle(Ink.edge), lineWidth: on || now ? 1.5 : 1))
        .contentShape(Rectangle()).onTapGesture { NSApp.keyWindow?.makeFirstResponder(nil); e.pick(cue.id) }
        .onAppear(perform: fill).onChange(of: cue.start) { fill() }.onChange(of: cue.end) { fill() }
        .onChange(of: focus) { old, new in
            if let old, old > 0 { commit(old) }
            if new == 0, e.selected != cue.id { e.pick(cue.id) }
        }
    }
    private func fill() { a = Editor.stamp(cue.start); b = Editor.stamp(cue.end) }
    private func commit(_ which: Int) {
        if let t = Editor.seconds(which == 1 ? a : b), abs(t - (which == 1 ? cue.start : cue.end)) > 0.006 { which == 1 ? Editor.shared.setTimes(cue.id, t, nil) : Editor.shared.setTimes(cue.id, nil, t) }
        DispatchQueue.main.async { if let c = Editor.shared.cues.first(where: { $0.id == cue.id }) { a = Editor.stamp(c.start); b = Editor.stamp(c.end) } }
    }
    private func stamp(_ t: Binding<String>, _ n: Int) -> some View {
        TextField("", text: t).textFieldStyle(.plain).font(.system(size: 11.5).monospacedDigit()).multilineTextAlignment(.center).frame(width: 76).padding(.vertical, 4)
            .background(Color.black.opacity(0.28), in: RoundedRectangle(cornerRadius: 6)).focused($focus, equals: n).onSubmit { commit(n) }
            .accessibilityLabel(n == 1 ? L("התחלה", "Start") : L("סיום", "End"))
    }
}

struct PlayBar: View {
    @ObservedObject var e = Editor.shared
    @ObservedObject var clock = Editor.shared.clock
    var body: some View {
        HStack(spacing: 10) {
            Button { e.seek(clock.time - 1) } label: { Image(systemName: "backward.fill") }.help(L("שנייה אחורה", "Back one second"))
            Button { e.toggle() } label: { Image(systemName: e.playing ? "pause.fill" : "play.fill").frame(width: 16) }.keyboardShortcut(.return, modifiers: .command).accessibilityLabel(e.playing ? L("השהיה", "Pause") : L("ניגון", "Play"))
            Button { e.seek(clock.time + 1) } label: { Image(systemName: "forward.fill") }.help(L("שנייה קדימה", "Forward one second"))
            Button { e.cut() } label: { Label(L("חיתוך", "Cut"), systemImage: "scissors") }.help(L("חיתוך הכתובית במיקום הסמן (B)", "Cut the caption at the playhead (B)")).disabled(e.cues.isEmpty)
            Text("\(Editor.stamp(clock.time)) / \(Editor.stamp(e.duration))").monospacedDigit().font(.system(size: 12)).foregroundStyle(Ink.soft)
        }.buttonStyle(Pill()).environment(\.layoutDirection, .leftToRight)
    }
}

struct StylePanel: View {
    @ObservedObject var e = Editor.shared
    var body: some View {
        VStack(spacing: 10) {
            Fold(L("סגנון מוכן", "Presets"), "sparkles", key: "cap.presets") {
                LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible())], spacing: 8) {
                    ForEach(CaptionStyle.presets, id: \.0) { n, s in
                        Button { var k = s; k.font = e.style.font; e.style = k } label: {
                            VStack(spacing: 4) {
                                ZStack {
                                    LinearGradient(colors: [Color(red: 0.32, green: 0.42, blue: 0.5), Color(red: 0.55, green: 0.42, blue: 0.4)], startPoint: .topLeading, endPoint: .bottomTrailing)
                                    if let d = CaptionArt.draw(L("שלום Hello", "Hello"), { var k = s; k.size = 0.3; k.width = 1; return k }(), frame: CGSize(width: 280, height: 100)) { Image(decorative: d.image, scale: 2) }
                                }.frame(height: 44).clipShape(RoundedRectangle(cornerRadius: 8))
                                Text(n).font(.system(size: 11))
                            }.contentShape(Rectangle())
                        }.buttonStyle(.plain)
                    }
                }
            }
            Fold(L("גופן", "Font"), "textformat", key: "cap.font") {
                Choice(L("גופן", "Font"), $e.style.font, [(L("גופן המערכת", "System font"), "")] + CaptionStyle.hebrewFonts.map { ($0, $0) })
                Slide(L("גודל", "Size"), $e.style.size, 0.02...0.12) { String(format: "%.1f%%", $0 * 100) }
                Switch(L("מודגש", "Bold"), $e.style.bold); Switch(L("נטוי", "Italic"), $e.style.italic); Tint(L("צבע", "Color"), $e.style.color)
            }
            Fold(L("מבנה ומיקום", "Layout and position"), "text.aligncenter", key: "cap.layout") {
                Choice(L("יישור", "Alignment"), $e.style.align, [(L("ימין", "Right"), .right), (L("מרכז", "Center"), .center), (L("שמאל", "Left"), .left)])
                Slide(L("רוחב השורה", "Line width"), $e.style.width, 0.3...1); Slide(L("גובה מהתחתית", "Height from bottom"), $e.style.bottom, 0...0.9); Slide(L("מרווח שורות", "Line spacing"), $e.style.lineGap, 0.8...1.6)
            }
            Fold(L("ריבוע רקע", "Background box"), "rectangle.fill", key: "cap.box") {
                Switch(L("ריבוע מסביב לכתובית", "Box around the caption"), $e.style.box)
                if e.style.box { Tint(L("צבע", "Color"), $e.style.boxColor); Slide(L("אטימות", "Opacity"), $e.style.boxOpacity, 0.05...1); Slide(L("שוליים", "Padding"), $e.style.boxPadding, 0.1...1); Slide(L("עיגול פינות", "Rounded corners"), $e.style.boxRound, 0...0.8) }
            }
            Fold(L("הצללה", "Shadow"), "shadow", key: "cap.shadow") {
                Switch(L("צל", "Shadow"), $e.style.shadow)
                if e.style.shadow { Tint(L("צבע", "Color"), $e.style.shadowColor); Slide(L("עוצמה", "Strength"), $e.style.shadowOpacity, 0.05...1); Slide(L("רכות", "Softness"), $e.style.shadowBlur, 0...0.6); Slide(L("מרחק", "Distance"), $e.style.shadowDistance, 0...0.3) }
            }
            Fold(L("קו מתאר", "Outline"), "a.square", key: "cap.outline") {
                Slide(L("עובי", "Thickness"), $e.style.outline, 0...0.25)
                if e.style.outline > 0 { Tint(L("צבע", "Color"), $e.style.outlineColor) }
            }
        }
    }
}

struct CaptionWindow: View {
    @ObservedObject var m = Model.shared
    @ObservedObject var e = Editor.shared
    @AppStorage("captionTab") var tab = 0
    @State var mode = Captions.Mode.auto
    var body: some View {
        let running = m.captionTask != nil || m.translating
        VStack(spacing: 12) {
            HStack(spacing: 10) {
                Text(e.url?.lastPathComponent ?? L("לא נבחר סרטון", "No video chosen")).font(.system(size: 15, weight: .semibold)).lineLimit(1).truncationMode(.middle)
                if e.url != nil { Text(e.saved ? L("נשמר", "Saved") : L("שומר…", "Saving…")).font(.system(size: 11.5)).foregroundStyle(Ink.soft) }
                Spacer()
                Button(L("בחירת סרטון", "Choose video")) { let p = NSOpenPanel(); p.allowedContentTypes = [.movie]; if p.runModal() == .OK { m.captionFile = p.url; m.captionStatus = ""; e.load(p.url) } }.disabled(running)
                Picker(L("שפה", "Language"), selection: $mode) { Text(L("זיהוי שפה אוטומטי", "Detect language")).tag(Captions.Mode.auto); Text(L("עברית", "Hebrew")).tag(Captions.Mode.he); Text(L("אנגלית", "English")).tag(Captions.Mode.en) }.labelsHidden().fixedSize().disabled(running)
                Button(L("יצירת כתוביות", "Create captions")) { e.save(); m.captions(mode) }.buttonStyle(Pill(kind: e.cues.isEmpty ? .main : .plain)).disabled(running || e.url == nil || m.recording)
                TranslateMenu().disabled(running || e.url == nil || m.recording || (e.versions.count < 2 && e.cues.isEmpty))
                Button(L("ייצוא סרטון עם כתוביות", "Export with captions")) { e.save(); m.captions(nil) }.buttonStyle(Pill(kind: e.cues.isEmpty ? .plain : .main)).disabled(running || e.cues.isEmpty || m.recording)
                Button { if let f = m.captionResult ?? e.srt.flatMap({ FileManager.default.fileExists(atPath: $0.path) ? $0 : nil }) ?? e.url { NSWorkspace.shared.activateFileViewerSelecting([f]) } } label: { Image(systemName: "folder") }.help(L("הצגה בתיקייה", "Show in Finder")).disabled(e.url == nil)
            }.buttonStyle(Pill())
            if running || !m.captionStatus.isEmpty || !e.problem.isEmpty {
                HStack(spacing: 12) {
                    if !e.problem.isEmpty { Text(e.problem).foregroundStyle(Ink.coral) }
                    if !m.captionStatus.isEmpty { Text(m.captionStatus).textSelection(.enabled).lineLimit(2) }
                    if running { ProgressView(value: m.captionProgress).tint(Ink.mint); Button(L("ביטול", "Cancel")) { if let t = m.captionTask { t.cancel() } else { m.textTranslation = nil; m.captionStatus = L("בוטל", "Canceled") } }.buttonStyle(Pill(kind: .danger)) } else { Spacer() }
                }.font(.system(size: 12.5))
            }
            HStack(alignment: .top, spacing: 14) {
                VStack(spacing: 10) {
                    HStack(spacing: 8) {
                        Button { tab = 0 } label: { Label(L("טקסט ותזמון", "Text and timing"), systemImage: L("text.alignright", "text.alignleft")) }.buttonStyle(Pill(kind: tab == 0 ? .on : .plain))
                        Button { tab = 1 } label: { Label(L("עיצוב הכתוביות", "Caption style"), systemImage: "paintbrush.fill") }.buttonStyle(Pill(kind: tab == 1 ? .on : .plain))
                        Spacer()
                    }
                    VersionPicker().disabled(running)
                    if tab == 0 { list } else { ScrollView { StylePanel() }.scrollIndicators(.never) }
                }.frame(width: 430)
                VStack(spacing: 10) {
                    ZStack {
                        Color.black.opacity(0.5)
                        if e.url != nil { PlayerSurface().overlay { overlay }.aspectRatio(e.aspect, contentMode: .fit).onTapGesture { NSApp.keyWindow?.makeFirstResponder(nil) } } else { Text(L("בחר סרטון כדי להתחיל", "Choose a video to start")).foregroundStyle(Ink.soft) }
                    }.clipShape(RoundedRectangle(cornerRadius: 14)).overlay(RoundedRectangle(cornerRadius: 14).strokeBorder(Ink.edge))
                    PlayBar().disabled(e.url == nil)
                }
            }
            Timeline().frame(height: 132).clipShape(RoundedRectangle(cornerRadius: 12)).overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(Ink.edge))
            Text(L("גרירת קצוות משנה תזמון. גלילה מזיזה את הציר, ⌘ עם גלילה מגדילה. ⌘↑ ו-⌘↓ מעבר בין כתוביות.\nרווח מנגן ועוצר. L מנגן קדימה, J אחורה ו-K עוצר, ולחיצה נוספת מגבירה מהירות. B חותך את הכתובית במיקום הסמן. בזמן הקלדה: ⌘↩, או לחיצה על הסרטון כדי לצאת מהטקסט.", "Drag the edges to change timing. Scroll to move the timeline, ⌘ and scroll to zoom. ⌘↑ and ⌘↓ move between captions.\nSpace plays and stops. L plays forward, J backward and K stops; press again to go faster. B cuts the caption at the playhead. While typing: ⌘↩, or click the video to leave the text.")).font(.system(size: 11)).multilineTextAlignment(.center).foregroundStyle(Ink.soft)
        }
        .padding(16).frame(minWidth: 1080, minHeight: 700).id(m.lang).navigationTitle(L("כתוביות", "Captions")).modifier(Dark())
        .onAppear { e.load(m.captionFile) }
        .onDisappear { e.player.pause(); e.save() }
        .onChange(of: m.captionFile) { if !running { e.load(m.captionFile) } }
        .onChange(of: m.captionsMade) { if e.url == m.captionFile { e.reload(m.madeVersion) } }
        .translationTask(m.textTranslation) { s in await m.translateText(s) }
    }
    private var list: some View {
        VStack(spacing: 10) {
            HStack {
                Button { e.add() } label: { Label(L("כתובית", "Caption"), systemImage: "plus") }.disabled(e.url == nil)
                Button { e.undo() } label: { Image(systemName: "arrow.uturn.backward") }.keyboardShortcut("z", modifiers: .command).disabled(!e.canUndo).help(L("ביטול", "Undo"))
                Button { e.redo() } label: { Image(systemName: "arrow.uturn.forward") }.keyboardShortcut("z", modifiers: [.command, .shift]).disabled(!e.canRedo).help(L("ביצוע חוזר", "Redo"))
                Spacer()
                Button { e.step(-1) } label: { Image(systemName: "chevron.up") }.keyboardShortcut(.upArrow, modifiers: .command)
                Button { e.step(1) } label: { Image(systemName: "chevron.down") }.keyboardShortcut(.downArrow, modifiers: .command)
            }.buttonStyle(Pill())
            ScrollViewReader { p in
                ScrollView {
                    LazyVStack(spacing: 8) {
                        ForEach(Array(e.cues.enumerated()), id: \.element.id) { i, c in CueRow(cue: c, number: i + 1, on: c.id == e.selected, now: c.id == e.current, last: i == e.cues.count - 1).id(c.id) }
                    }.padding(1)
                }.scrollIndicators(.never)
                .onChange(of: e.current) { if e.playing, let c = e.current { withAnimation { p.scrollTo(c, anchor: .center) } } }
                .onChange(of: e.selected) { if let c = e.selected { withAnimation { p.scrollTo(c) } } }
            }
            if e.cues.isEmpty, e.url != nil { Text(L("אין עדיין כתוביות. לחץ על יצירת כתוביות, או הוסף אחת ידנית.", "No captions yet. Click Create captions, or add one yourself.")).foregroundStyle(Ink.soft).font(.system(size: 12.5)); Spacer() }
        }
    }
    @ViewBuilder private var overlay: some View {
        let c = e.cues.first { $0.id == e.current } ?? (tab == 1 && !e.playing ? EditCue(id: 0, start: 0, end: 0, text: L("כך ייראו הכתוביות Example", "This is how captions will look")) : nil)
        GeometryReader { g in
            let k = 2.0, size = CGSize(width: g.size.width * k, height: g.size.height * k)
            if let c, let d = CaptionArt.draw(c.text, e.style, frame: size) {
                Image(decorative: d.image, scale: k).position(x: (d.origin.x + Double(d.image.width) / 2) / k, y: g.size.height - (d.origin.y + Double(d.image.height) / 2) / k)
            }
        }.environment(\.layoutDirection, .leftToRight).allowsHitTesting(false)
    }
}
