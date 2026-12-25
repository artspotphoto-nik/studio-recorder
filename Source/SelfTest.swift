// Studio Recorder. Created by Nikolas Smirnov.
// Copyright © 2026 Nikolas Smirnov.
// License: GNU GPL version 3 (LICENSE), with additional terms under section 7 (NOTICE.md). No warranty.

import AppKit
import AVFoundation
import CoreImage

/// Runs the real compositor, mixer and writer on made-up sources, with a made-up clock.
/// 8 s of input with a 1 s pause must give 7.0 s. A white flash and a loud beep start together at input 7.0 = output 6.0.
enum SelfTest {
    static func run(_ path: String, _ mode: String = "full") -> Never {
        let all: [NSEvent.ModifierFlags] = [[], .shift, .control, .option, .command, [.shift, .command], [.shift, .capsLock]]
        for k in ZoomKey.allCases { print("key", k.rawValue, all.map { k.matches($0) ? 1 : 0 }) }
        let e = Engine(), t0 = 1000.0, fps = 60
        let url = URL(fileURLWithPath: path); try? FileManager.default.removeItem(at: url)
        var o = RecordingOptions(); o.fps = fps
        if mode == "4k" { o.height = 2160 }
        if mode == "scenes" { o.codec = .hevc; o.quality = .small; o.mov = path.hasSuffix("mov") }
        // noise-small, noise-high, noise-best, noise-hevc, noise-custom: hard moving pictures, to see that quality changes the size.
        let noise = mode.hasPrefix("noise-")
        if noise { let q = String(mode.dropFirst(6)); if q == "hevc" { o.codec = .hevc } else { o.quality = .init(rawValue: q)!; o.customMbps = 5 } }
        let length = noise ? 4 : mode == "short" ? 0.1 : mode == "pausedstop" ? 3.5 : mode == "switch" ? 6.0 : 8.0
        let ctx = CIContext()
        func make(_ w: Int, _ h: Int, _ img: CIImage) -> CVPixelBuffer {
            var p: CVPixelBuffer?
            CVPixelBufferCreate(nil, w, h, kCVPixelFormatType_32BGRA, [kCVPixelBufferIOSurfacePropertiesKey: [:]] as CFDictionary, &p)
            ctx.render(img, to: p!); return p!
        }
        // Four coloured quadrants, so zoom position and orientation can be checked by eye.
        var scr = CIImage(color: CIColor(red: 0.2, green: 0.2, blue: 0.25)).cropped(to: CGRect(x: 0, y: 0, width: 3840, height: 2160))
        for (c, x, y) in [(CIColor.red, 200, 1360), (.green, 3040, 1360), (.blue, 200, 200), (.yellow, 3040, 200)] {
            scr = CIImage(color: c).cropped(to: CGRect(x: x, y: y, width: 600, height: 600)).composited(over: scr)
        }
        let screen = make(3840, 2160, scr)
        let white = make(3840, 2160, CIImage(color: .white).cropped(to: CGRect(x: 0, y: 0, width: 3840, height: 2160)))
        let cam = make(1280, 720, CIImage(color: .magenta).cropped(to: CGRect(x: 0, y: 0, width: 640, height: 720))
            .composited(over: CIImage(color: .cyan).cropped(to: CGRect(x: 0, y: 0, width: 1280, height: 720))))
        let sys = AVAudioFormat(standardFormatWithSampleRate: 48_000, channels: 2)!
        let mic = AVAudioFormat(standardFormatWithSampleRate: 44_100, channels: 1)!
        func tone(_ f: AVAudioFormat, _ from: Int, _ n: Int, _ g: (Double) -> Float) -> AVAudioPCMBuffer {
            let b = AVAudioPCMBuffer(pcmFormat: f, frameCapacity: AVAudioFrameCount(n))!; b.frameLength = AVAudioFrameCount(n)
            for i in 0..<n { let v = g(Double(from + i) / f.sampleRate); for c in 0..<Int(f.channelCount) { b.floatChannelData![c][i] = v } }
            return b
        }
        var ended: Error??
        e.onRecordingEnded = { _, err in ended = .some(err) }
        let wall = Date()
        let one = DisplayFeed(id: 1, frame: CGRect(x: 0, y: 0, width: 1920, height: 1080)); one.picture = screen
        // A second display with another shape, as on a real desk.
        let two = DisplayFeed(id: 2, frame: CGRect(x: 1920, y: 0, width: 1920, height: 1200))
        two.picture = make(1920, 1200, CIImage(color: CIColor(red: 0, green: 0.5, blue: 0.5)).cropped(to: CGRect(x: 0, y: 0, width: 1920, height: 1200)))
        e.useTestDisplay(one, options: o)
        e.q.sync {
            var shot = Shot(); shot.look.cameraOn = true; shot.look.highlight = true; e.cameraPB = cam
            e.commit(shot, fade: false)
            try! e.startRecording(url, host: t0)
            for i in 0..<Int(length * Double(fps)) {
                let t = Double(i) / Double(fps), h = t0 + t
                if mode == "full" || mode == "4k" || mode == "pausedstop", i == 3 * fps { e.rec!.pause(h) }
                if mode == "full" || mode == "4k" || mode == "pausedstop", i == 4 * fps { e.rec!.resume(h) }
                e.zoomOn = mode == "full" && t >= 1 && t < 5
                if mode == "switch" {   // plain click 0.5, key+click 1.0, camera full 4.0-5.0
                    if i == fps / 2 { e.click(h, zoom: false) }
                    if i == fps { e.click(h, zoom: true) }
                    e.cameraFull = t >= 4 && t < 5
                }
                e.cursor = CGPoint(x: 0.13, y: 0.23)
                if i == 2 * fps || i == Int(5.9 * Double(fps)) { e.click(h, zoom: false) }
                one.picture = t >= 7 && t < 7.2 ? white : screen
                if noise {
                    let p = make(1920, 1080, CIFilter(name: "CIRandomGenerator")!.outputImage!.transformed(by: CGAffineTransform(translationX: -Double(i * 7), y: -Double(i * 3)))
                        .applyingFilter("CIColorControls", parameters: ["inputContrast": 0.3]).cropped(to: CGRect(x: 0, y: 0, width: 1920, height: 1080)))
                    one.picture = p
                }
                if mode == "scenes" {   // 1 s other display, 3 s title card with silent mic, 5 s full camera, 6 s back
                    if i == fps { e.swap(to: two, shot, fade: true, at: h) }
                    if i == 3 * fps { var k = shot; k.look.cameraSmall = false; k.micOn = false
                        k.still = TextImage.make("מתחילים עוד רגע Live", fontSize: 110, maxWidth: 1700).map { $0.transformed(by: CGAffineTransform(translationX: 960 - $0.extent.midX, y: 540 - $0.extent.midY)).composited(over: CIImage(color: .blue).cropped(to: CGRect(x: 0, y: 0, width: 1920, height: 1080))) }
                        e.commit(k, fade: true, at: h) }
                    if i == 5 * fps { var k = shot; k.cameraFull = true; e.commit(k, fade: true, at: h) }
                    if i == 6 * fps { e.swap(to: one, shot, fade: false, at: h) }
                }
                e.feedAudio("system", tone(sys, i * 800, 800) { t in
                    t >= 7 && t < 7.2 ? Float(0.8 * sin(2 * .pi * 1000 * t)) : t < 2 ? Float(0.1 * sin(2 * .pi * 440 * t)) : 0 }, host: h)
                e.feedAudio("mic", tone(mic, i * 735, 735) { t in t >= 4.5 && t < 6 ? Float(0.1 * sin(2 * .pi * 880 * t)) : 0 }, host: h)
                e.tick(h)
                // Real pace, as in a live recording.
                let ahead = t - Date().timeIntervalSince(wall); if ahead > 0 { usleep(UInt32(ahead * 1e6)) }
            }
            print("dropped", e.rec!.dropped, "render+encode s", String(format: "%.2f", Date().timeIntervalSince(wall)))
            e.stopRecording(t0 + length)
        }
        while ended == nil { RunLoop.main.run(until: Date().addingTimeInterval(0.02)) }
        if case .some(.some(let err)) = ended { print("FAILED", err); exit(1) }
        print("written"); exit(0)
    }

    /// --frames PNG: framing and camera shapes, twelve small pictures. --logic SRTFOLDER: settings upgrade and caption editing.
    static func frames(_ path: String) -> Never {
        let ctx = CIContext(), c = Compositor(), W = 640, H = 360
        func buf(_ w: Int, _ h: Int, _ i: CIImage?) -> CVPixelBuffer {
            var p: CVPixelBuffer?; CVPixelBufferCreate(nil, w, h, kCVPixelFormatType_32BGRA, [kCVPixelBufferIOSurfacePropertiesKey: [:]] as CFDictionary, &p)
            if let i { ctx.render(i, to: p!) }; return p!
        }
        func rect(_ c: CIColor, _ x: Int, _ y: Int, _ w: Int, _ h: Int) -> CIImage { CIImage(color: c).cropped(to: CGRect(x: x, y: y, width: w, height: h)) }
        // White edge line, then teal, so it is visible whether the edges are inside the picture.
        func screen(_ w: Int, _ h: Int) -> CVPixelBuffer { buf(w, h, rect(.red, 40, h - 240, 200, 200).composited(over: rect(CIColor(red: 0, green: 0.45, blue: 0.45), 20, 20, w - 40, h - 40)).composited(over: rect(.white, 0, 0, w, h))) }
        // A "head": yellow square right of the middle and high up.
        let cam = buf(1280, 720, rect(.yellow, 760, 420, 160, 160).composited(over: rect(.magenta, 640, 0, 640, 720)).composited(over: rect(.cyan, 0, 0, 1280, 720)))
        var base = Look(); base.cameraMirror = false; base.clickRings = false; base.cameraSize = 0.5
        func cl(_ f: (inout Look) -> Void) -> Look { var l = base; l.cameraOn = true; f(&l); return l }
        let tall = screen(1920, 1200), wide = screen(3440, 1440), z = ZoomState(level: 2, x: 0.25, y: 0.25)
        let shots: [(CVPixelBuffer, Look, ZoomState)] = [
            (tall, base, ZoomState()), (tall, { var l = base; l.fill = true; return l }(), ZoomState()), (wide, base, ZoomState()), (wide, { var l = base; l.fill = true; return l }(), ZoomState()),
            (tall, base, z), (tall, { var l = base; l.fill = true; return l }(), z), (tall, cl { _ in }, ZoomState()), (tall, cl { $0.cameraZoom = 2.5; $0.cameraX = 0.5; $0.cameraY = 0.65 }, ZoomState()),
            (tall, cl { $0.cameraCircle = false }, ZoomState()), (tall, cl { $0.cameraCircle = false; $0.cameraAspect = 1; $0.cameraZoom = 2.5; $0.cameraX = 0.5; $0.cameraY = 0.65 }, ZoomState()),
            (tall, cl { $0.cameraCircle = false; $0.cameraAspect = 9.0 / 16 }, ZoomState()), (tall, cl { $0.cameraCircle = false; $0.cameraAspect = 16.0 / 9; $0.cameraCorner = 0 }, ZoomState())]
        var all = CIImage(color: .gray).cropped(to: CGRect(x: 0, y: 0, width: 4 * (W + 10), height: 3 * (H + 10)))
        for (i, s) in shots.enumerated() {
            let o = buf(W, H, nil)
            c.render(screen: s.0, still: nil, fade: nil, camera: cam, look: s.1, zoom: s.2, cursor: CGPoint(x: 0.5, y: 0.5), clicks: [], into: o)
            all = CIImage(cvPixelBuffer: o).transformed(by: CGAffineTransform(translationX: Double(i % 4 * (W + 10)), y: Double((2 - i / 4) * (H + 10)))).composited(over: all)
        }
        try! ctx.writePNGRepresentation(of: all, to: URL(fileURLWithPath: path), format: .RGBA8, colorSpace: CGColorSpace(name: CGColorSpace.sRGB)!); exit(0)
    }
    @MainActor static func logic(_ dir: String) {
        func check(_ n: String, _ ok: Bool) { print(ok ? "ok  " : "BAD ", n) }
        let old: SceneModel? = Saved.fill(["name": "ישנה", "cameraSize": 0.4, "id": UUID().uuidString, "source": "display", "title": "", "camera": "small", "cameraCorner": 1, "cameraCircle": false, "mic": true, "system": false])
        fullCamera(check); outline(check)
        check("0.3 scene keeps its values", old?.name == "ישנה" && old?.cameraSize == 0.4 && old?.cameraZoom == 1 && old?.system == false && old?.cameraBack == CameraBack.Kind.none)
        check("time text", Editor.seconds("1:02:03.50") == 3723.5 && Editor.seconds("2:03,5") == 123.5 && Editor.seconds("x") == nil && Editor.stamp(3723.5) == "1:02:03.50")
        let u = URL(fileURLWithPath: dir).appendingPathComponent("clip.mp4"), srt = u.deletingPathExtension().appendingPathExtension("srt"), e = Editor.shared
        let first = "1\n00:00:01,000 --> 00:00:02,000\nאחת שתיים שלוש\n\n2\n00:00:02,500 --> 00:00:04,000\nHello there\n"
        try! first.write(to: srt, atomically: true, encoding: .utf8)
        try? FileManager.default.removeItem(at: srt.deletingPathExtension().appendingPathExtension(L("לפני עריכה.srt", "before editing.srt")))
        e.load(u); RunLoop.main.run(until: Date().addingTimeInterval(1.5))
        check("loaded", e.cues.count == 2 && e.duration > 5 && e.peaks.count > 100)
        let a = e.cues[0].id, b = e.cues[1].id
        e.setTimes(a, nil, 3.2); check("end stops at the next caption", e.cues[0].end == 2.5)
        e.setTimes(b, 1, 2.5); check("moving stops at the previous caption", e.cues[1].start == 2.5 && abs(e.cues[1].end - 4) < 1e-9)
        e.setTimes(a, 9, nil); check("start stays before the end", abs(e.cues[0].start - 2.3) < 1e-9)
        e.undo(); e.undo(); check("undo", e.cues[0].start == 1 && e.cues[0].end == 2); e.redo(); check("redo", e.cues[0].end == 2.5)
        e.split(a); check("split", e.cues.count == 3 && e.cues[0].end == e.cues[1].start && e.cues[0].text + " " + e.cues[1].text == "אחת שתיים שלוש")
        e.merge(a); check("merge", e.cues.count == 2 && e.cues[0].text == "אחת שתיים שלוש" && e.cues[0].end == 2.5)
        e.seek(5); e.add(); check("add at playhead", e.cues.count == 3 && e.cues[2].start == 5)
        e.setText(e.cues[2].id, "חדש"); e.seek(3); e.save()
        let now = Captions.read((try? String(contentsOf: srt, encoding: .utf8)) ?? "")
        check("saved file", now.count == 3 && now[2].text == "חדש" && now[0].end == 2.5)
        check("copy of the original", (try? String(contentsOf: srt.deletingPathExtension().appendingPathExtension(L("לפני עריכה.srt", "before editing.srt")), encoding: .utf8)) == first)
        check("current caption", e.current == e.cues[1].id)
        e.remove(e.cues[2].id); check("remove", e.cues.count == 2); e.save()
        // New captions replace the file while something typed a moment ago is still waiting to be saved.
        e.setText(b, "ישן"); try! first.write(to: srt, atomically: true, encoding: .utf8); e.reload("")
        check("typing does not run over new captions", e.cues.count == 2 && e.cues[1].text == "Hello there" && (try? String(contentsOf: srt, encoding: .utf8)) == first)
        // The folder disappears during editing.
        let away = URL(fileURLWithPath: dir).appendingPathComponent("away"), safe = URL(fileURLWithPath: dir).appendingPathComponent("safe"), lost = away.appendingPathComponent("a.mp4")
        try? FileManager.default.removeItem(at: safe); try? FileManager.default.createDirectory(at: away, withIntermediateDirectories: true)
        try! first.write(to: away.appendingPathComponent("a.srt"), atomically: true, encoding: .utf8)
        e.load(lost); e.setText(e.cues[0].id, "נערך"); try! FileManager.default.removeItem(at: away); e.rescue = safe; e.load(u)
        check("captions are kept when their folder is gone", (try? String(contentsOf: safe.appendingPathComponent("a.srt"), encoding: .utf8))?.contains("נערך") == true && e.url == u); e.rescue = Store.standard
        // An export that is cancelled leaves no half video.
        let half = u.deletingPathExtension().appendingPathExtension(L("כתוביות.mp4", "captions.mp4")), done = DispatchSemaphore(value: 0); try? FileManager.default.removeItem(at: half)
        nonisolated(unsafe) var stopped = false
        let job = Task.detached { do { _ = try await Captions.burn(u) { _, _ in } } catch { stopped = true }; done.signal() }
        while !FileManager.default.fileExists(atPath: half.path), done.wait(timeout: .now() + 0.005) == .timedOut {}
        job.cancel(); done.wait(); check("a cancelled export leaves no file", stopped && !FileManager.default.fileExists(atPath: half.path))
        let std = Set(Shortcuts.Action.allCases.map(\.standard.label)); check("11 different standard keys " + Shortcuts.Action.record.standard.label, std.count == 11 && Shortcuts.Action.allCases.count == 11)
        var four = SceneModel.starters.placed
        var mine = SceneModel.starters; mine[1].name = "שלי Mine"
        let other: Lang = Lang.now == .he ? .en : .he, there = mine.renamed(from: Lang.now, to: other)
        check("the app's own scene names follow the language, the user's stay", there[0].name == (other == .en ? "Screen + me" : "מסך ואני") && there[3].title != mine[3].title && there[1].name == "שלי Mine" && there.renamed(from: other, to: Lang.now) == mine)
        check("four scenes get places 1-4 in order", four.map(\.slot) == [0, 1, 2, 3] && four.map(\.name) == SceneModel.starters.map(\.name) && four.freeSlot == nil)
        four.remove(at: 1); check("a deleted place stays empty", four.placed.map(\.slot) == [0, 2, 3] && four.freeSlot == 1)
        check("a new scene takes the empty place", (four + [SceneModel(name: "חדשה", slot: 1)]).placed.map(\.name)[1] == "חדשה")
        check("no two scenes share a place", Set([SceneModel(slot: 2), SceneModel(slot: 2), SceneModel()].placed.map(\.slot)).count == 3)
        let room = CGSize(width: 740, height: 312)
        let edge = FrameEdge.rect(CGSize(width: 1920, height: 1080), in: room), flat = FrameEdge.rect(CGSize(width: 3840, height: 1080), in: room)
        check("frame line: video narrower than the preview", abs(edge.width - 556.67) < 0.1 && abs(edge.midX - 370) < 0.01 && edge.height == 312)
        check("frame line: video wider than the preview", flat.width == 740 && abs(flat.height - 210.125) < 0.1 && abs(flat.midY - 156) < 0.01)
        // Save folder and last recording.
        let fm = FileManager.default, base = URL(fileURLWithPath: dir).appendingPathComponent("store"), usual = base.appendingPathComponent("std"), own = base.appendingPathComponent("הקלטות שלי")
        try? fm.removeItem(at: base); try! fm.createDirectory(at: own, withIntermediateDirectories: true)
        check("no choice: the standard folder", Store.target(nil, standard: usual) == (usual, false))
        check("the chosen folder is used", Store.target(own, standard: usual) == (own, false))
        check("a missing folder falls back and is reported", Store.target(base.appendingPathComponent("gone"), standard: usual) == (usual, true))
        check("no recordings yet", Store.last(nil, in: own) == nil && Store.last(nil, in: usual) == nil)
        for n in ["2026-12-23 10.00.00.mp4", "2026-12-24 09.00.00.mov", "2026-12-24 09.00.00.srt", "2026-12-25 09.00.00.כתוביות.mp4", "zebra.mp4"] { fm.createFile(atPath: own.appendingPathComponent(n).path, contents: nil) }
        check("newest recording, not captions or other files", Store.last(nil, in: own)?.lastPathComponent == "2026-12-24 09.00.00.mov")
        let one = own.appendingPathComponent("2026-12-23 10.00.00.mp4")
        check("the remembered recording wins, also from another folder", Store.last(one, in: usual) == one)
        try! fm.removeItem(at: one); check("a deleted one is not shown", Store.last(one, in: own)?.lastPathComponent == "2026-12-24 09.00.00.mov")
        let v = CGRect(x: 100, y: 50, width: 1400, height: 900), bar = CGSize(width: 600, height: 64)
        check("the bar starts at the bottom middle", Compact.fit(nil, bar, v) == CGRect(x: 500, y: 74, width: 600, height: 64))
        check("the bar stays on the screen", v.contains(Compact.fit(CGPoint(x: 9999, y: 9999), bar, v)) && v.contains(Compact.fit(CGPoint(x: -9999, y: -9999), bar, v)))
        // Caption rules agreed for Hebrew subtitles.
        func say(_ s: String, _ gaps: [Int: Double] = [:], each: Double = 0.3) -> [Word] {
            var t = 1.0; return s.split(separator: " ").enumerated().map { i, w in t += gaps[i] ?? 0; defer { t += each }; return Word(start: t, end: t + each - 0.02, text: String(w), aligned: true) }
        }
        func texts(_ s: String, _ g: [Int: Double] = [:], each: Double = 0.3) -> [String] { Captions.cues(say(s, g, each: each)).map(\.text) }
        let long = texts("המחקר הזה בודק איך רובוטים חברתיים יכולים לעזור לילדים עם אוטיזם בזמן אמת, כמו למשל בלימוד של הבעות פנים. זה עובד.")
        check("one line, no lone words, no preposition at the end", long.count > 2 && long.allSatisfy { $0.count <= 42 && $0.split(separator: " ").count > 1 && !["של", "עם", "בזמן", "איך"].contains($0.split(separator: " ").last.map(String.init) ?? "") })
        check("a new sentence starts a new caption", long.last == "זה עובד." && texts("זה עובד טוב. עכשיו נמשיך הלאה") == ["זה עובד טוב", "עכשיו נמשיך הלאה"])
        check("period only where the speaker stops", texts("זה עובד טוב. עכשיו נמשיך הלאה", [3: 2.5]) == ["זה עובד טוב.", "עכשיו נמשיך הלאה"])
        check("an opening word may stand alone", texts("טוב, שלום לכולם ותודה שבאתם", [1: 1]).first == "טוב,")
        check("an English term stays whole", !texts("אנחנו מדברים היום בהרצאה הזאת על Socially Assistive Robots בבתי ספר ובגנים").contains { $0.hasSuffix("Socially") || $0.hasSuffix("Assistive") })
        check("no caption flashes by", Captions.cues(say("כן. זה נוח. אוקיי בוא נמשיך הלאה", each: 0.2)).allSatisfy { $0.end - $0.start >= 0.5 })
        let fr = Captions.cues(say("שלום לכולם. היום נלמד משהו חדש"), fps: 25)
        check("times are whole frames", fr.allSatisfy { abs($0.start * 25 - ($0.start * 25).rounded()) < 1e-6 && abs($0.end * 25 - ($0.end * 25).rounded()) < 1e-6 } && fr[0].start == 0.92)
        check("Resolve anchor is written and never shown", Captions.text(fr).hasPrefix("0\n00:00:00,000 --> 00:00:00,040\n") && Captions.read(Captions.text(fr)).map(\.text) == fr.map(\.text))
        let two = [Word(start: 1, end: 2, text: "שלום"), Word(start: 5, end: 6, text: "לך")]
        let al = Captions.merge(two, [[0, 1]], "0\t0\t1.400\t1.900\tשלום\tctc\n0\t1\t9.000\t9.500\tלך\tctc\n")
        check("aligned times are taken, far ones refused", al[0].start == 1.4 && al[0].aligned && al[1].start == 5 && !al[1].aligned)
        // Translation: files, grouping and time.
        let he = "1\n00:00:01,000 --> 00:00:02,950\nהיום אני מראה איך\n\n2\n00:00:03,000 --> 00:00:05,000\nמקליטים מסך במחשב\n\n3\n00:00:05,100 --> 00:00:06,000\nThis stays\n"
        try! he.write(to: srt, atomically: true, encoding: .utf8)
        let (work, keep) = try! Captions.source(u, to: "en"), g = Captions.groups(work)
        check("half sentences are translated together", work.count == 2 && keep.map(\.text) == ["This stays"] && g.count == 1 && g[0].end == 5)
        let sp = Captions.spread(g, ["Today I am going to show you how to record the screen of your computer in one simple click"])
        check("translation keeps its time", sp.count > 1 && abs(sp[0].start - 1) < 0.01 && sp.last!.end <= 5.01 && sp.allSatisfy { $0.text.count <= Captions.maxChars } && zip(sp, sp.dropFirst()).allSatisfy { $0.end <= $1.start })
        try? FileManager.default.removeItem(at: Captions.srt(u, "en"))
        let out = try! Captions.write(sp, keep, u, "en"), r = Captions.read((try? String(contentsOf: out, encoding: .utf8)) ?? "")
        check("saved as its own file", out.lastPathComponent == "clip.en.srt" && r.last?.text == "This stays" && (try? String(contentsOf: srt, encoding: .utf8)) == he)
        e.load(u, again: true); e.show("en"); check("editor shows the translation", e.versions == ["", "en"] && e.cues.count == r.count)
        e.setText(e.cues[0].id, "Edited"); e.show("")
        check("editing a translation leaves the original", e.cues.count == 3 && (try? String(contentsOf: srt, encoding: .utf8)) == he && (try? String(contentsOf: out, encoding: .utf8))?.contains("Edited") == true)
        check("nothing to translate is said", (try? Captions.source(out.deletingLastPathComponent().appendingPathComponent("none.mp4"), to: "en")) == nil)
        exit(0)
    }
    /// The full camera: its own zoom and place, and the zoom shortcut on top of them.
    static func fullCamera(_ check: (String, Bool) -> Void) {
        let ctx = CIContext(), comp = Compositor(); let r = CGRect(x: 0, y: 0, width: 640, height: 360)
        func make(_ i: CIImage) -> CVPixelBuffer { var p: CVPixelBuffer?; CVPixelBufferCreate(nil, 640, 360, kCVPixelFormatType_32BGRA, [kCVPixelBufferIOSurfacePropertiesKey: [:]] as CFDictionary, &p); ctx.render(i, to: p!); return p! }
        // Red with a green middle, 160 x 90; blue on the right edge, 160 wide.
        let cam = make(CIImage(color: .green).cropped(to: CGRect(x: 240, y: 135, width: 160, height: 90)).composited(over: CIImage(color: .blue).cropped(to: CGRect(x: 480, y: 0, width: 160, height: 360))).composited(over: CIImage(color: .red).cropped(to: r)))
        func colour(_ p: CVPixelBuffer, _ x: Int, _ y: Int) -> String {
            CVPixelBufferLockBaseAddress(p, .readOnly); defer { CVPixelBufferUnlockBaseAddress(p, .readOnly) }
            let q = CVPixelBufferGetBaseAddress(p)!.assumingMemoryBound(to: UInt8.self) + y * CVPixelBufferGetBytesPerRow(p) + x * 4
            return q[2] > 150 ? "red" : q[1] > 150 ? "green" : q[0] > 150 ? "blue" : "?"
        }
        func shown(_ z: Double, _ x: Double = 0) -> CVPixelBuffer {
            var l = Look(); l.cameraOn = true; l.cameraMirror = false; l.cameraZoom = 3; l.fullZoom = z; l.fullX = x; let o = make(CIImage(color: .black).cropped(to: r))
            comp.render(screen: nil, still: nil, fade: nil, camera: cam, look: l, zoom: ZoomState(), cursor: .zero, clicks: [], cameraFull: 1, into: o); return o
        }
        check("full camera, no zoom: whole picture", colour(shown(1), 100, 100) == "red" && colour(shown(1), 600, 180) == "blue" && colour(shown(1), 320, 180) == "green")
        check("full camera 4x: the middle fills it", colour(shown(4), 20, 20) == "green" && colour(shown(4), 620, 340) == "green")
        check("full camera moved to the right edge", colour(shown(4, 1), 20, 180) == "blue" && colour(shown(4, 1), 620, 180) == "blue")
        let e = Engine(); var s = Shot(); s.cameraFull = true; s.look.cameraOn = true; s.look.cameraMirror = false; s.look.zoomLevel = 4; s.still = CIImage(color: .black).cropped(to: r)
        e.useTestDisplay(DisplayFeed(id: 1, frame: CGRect(x: 0, y: 0, width: 640, height: 360)), options: RecordingOptions())
        e.q.sync {
            e.cameraPB = cam; e.commit(s, fade: false); var t = 0.0
            func run(_ on: Bool) -> String { e.zoomOn = on; for _ in 0..<120 { t += 1.0 / 60; e.tick(t) }; let p = e.lastPicture!; return colour(p, CVPixelBufferGetWidth(p) / 20, CVPixelBufferGetHeight(p) / 2) }
            check("zoom on brings the full camera closer, and off takes it back", run(false) == "red" && run(true) == "green" && run(false) == "red")
        }
    }
    /// Made-up outlines: a room patch that jumps in is refused, a new hand is kept, a hole in the body is closed.
    static func outline(_ check: (String, Bool) -> Void) {
        let w = 128, h = 96, s = Steady()
        func rect(_ x: Int, _ y: Int, _ a: Range<Int>, _ b: Range<Int>) -> Bool { a.contains(x) && b.contains(y) }
        func step(hand: Bool, wrong: Bool, chair: Int? = nil, holds: [Hand] = []) -> Plane<UInt8> {
            let r = Plane<Float>(w * h, 0), m = Plane<UInt8>(w * h, 0), p = Plane<UInt8>(w * h * 4, 0)
            for y in 0..<h { for x in 0..<w {
                let body = rect(x, y, 40..<90, 30..<96), shirt = rect(x, y, 55..<75, 50..<80), arm = hand && rect(x, y, 5..<30, 60..<85), coat = rect(x, y, 100..<125, 40..<80)
                let thing = !holds.isEmpty && (rect(x, y, 98..<112, 14..<34) || rect(x, y, 102..<108, 34..<52))
                let seat = chair.map { rect(x, y, 90..<(100 + $0), 40..<96) } ?? false
                m[y * w + x] = body || arm || wrong && coat ? 255 : seat ? 200 : 0; r[y * w + x] = body || arm || wrong && coat ? 1 : 0
                let v: UInt8 = body && !shirt ? 60 : arm ? 150 : thing ? 140 : seat ? 30 : coat ? 90 : 210
                for c in 0..<3 { p[(y * w + x) * 4 + c] = v }
            } }
            return s.apply(mask: m, rough: r, hands: holds, picture: p, w: w, h: h)
        }
        var o = step(hand: false, wrong: false)
        for _ in 0..<10 { o = step(hand: false, wrong: false) }
        check("the body is there, the room is not", o[60 * w + 45] > 250 && o[60 * w + 110] == 0)
        o = step(hand: true, wrong: true)
        check("a hand shows at once, a coat that jumps in does not", o[72 * w + 15] > 250 && o[60 * w + 110] == 0)
        check("a shirt in the wall's colour stays", o[65 * w + 65] > 250)
        for _ in 0..<60 { o = step(hand: true, wrong: true) }
        check("also after two seconds", o[72 * w + 15] > 250 && o[60 * w + 110] == 0)
        var seen = 0; for i in 0..<30 { o = step(hand: false, wrong: false, chair: i % 12); for y in 45..<90 { for x in 95..<112 { seen = max(seen, Int(o[y * w + x])) } } }
        check("a chair that moves with the person never shows", seen < 10)
        o = step(hand: false, wrong: false); check("the hand leaves at once", o[72 * w + 15] < 10)
        // A resting hand and a thing in it that both searches miss, close to the coat.
        let holds = [Hand(bones: [(a: (x: 105, y: 50), b: (x: 105, y: 42), palm: true), (a: (x: 105, y: 42), b: (x: 105, y: 34), palm: false)], middle: (x: 105, y: 42), size: 14)]
        for _ in 0..<30 { o = step(hand: false, wrong: false) }
        func good() -> Bool { o[36 * w + 105] > 250 && o[20 * w + 105] > 250 && o[25 * w + 120] == 0 && o[60 * w + 115] == 0 }
        for _ in 0..<4 { o = step(hand: false, wrong: false, holds: holds) }
        check("a hand and what it holds show, the wall and the coat beside them do not", good())
        for _ in 0..<90 { o = step(hand: false, wrong: false, holds: holds) }
        check("also after three seconds", good())
        for _ in 0..<5 { o = step(hand: false, wrong: false) }
        check("and nothing is left when they go", o[36 * w + 105] == 0 && o[20 * w + 105] == 0)
    }
    /// --cutlive VIDEO OUT IMAGE: a recording at 60 fps with the camera at 30, at real pace. Title 0-2 s, only me blurred 2-4, with an image 4-6, plain 6-8.
    static func cutLive(_ video: String, _ out: String, _ image: String) -> Never {
        let a = AVURLAsset(url: URL(fileURLWithPath: video)), e = Engine()
        var cams: [CVPixelBuffer] = [], got = false
        Task { do {
            let t = try await a.loadTracks(withMediaType: .video)[0], r = try AVAssetReader(asset: a)
            let o = AVAssetReaderTrackOutput(track: t, outputSettings: [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA, kCVPixelBufferIOSurfacePropertiesKey as String: [:]])
            o.alwaysCopiesSampleData = true; r.add(o); r.startReading()
            while cams.count < 60, let s = o.copyNextSampleBuffer() { if let pb = s.imageBuffer { cams.append(pb) } }
            got = true
        } catch { print(error); exit(1) } }
        while !got { RunLoop.main.run(until: Date().addingTimeInterval(0.05)) }
        guard cams.count == 60 else { print("BAD  the video needs 60 pictures"); exit(2) }
        try? FileManager.default.removeItem(atPath: out)
        var opt = RecordingOptions(); opt.fps = 60; opt.quality = .best
        let one = DisplayFeed(id: 1, frame: CGRect(x: 0, y: 0, width: 1920, height: 1080)); e.useTestDisplay(one, options: opt)
        var title = Shot(); title.look.cameraOn = true; title.look.cameraSmall = false; title.look.clickRings = false
        title.still = CIImage(color: CIColor(red: 0.08, green: 0.09, blue: 0.12)).cropped(to: CGRect(x: 0, y: 0, width: 1920, height: 1080))
        func me(_ b: CameraBack) -> Shot { var k = title; k.look.cameraSmall = true; k.cameraFull = true; k.back = b; return k }
        var ended = false; e.onRecordingEnded = { _, err in if let err { print("FAILED", err) }; ended = true }
        var busy = false, shown = 0, skipped = 0, slow = 0.0, camSlow = 0.0
        e.q.sync { e.commit(title, fade: false) }
        // As live: the preview has been on for a moment before recording.
        for i in 0..<30 { e.onCamera { e.takeCamera(cams[i]) } }
        e.onCamera {}; Thread.sleep(forTimeInterval: 1.5)
        let t0 = hostNow(); e.q.sync { try! e.startRecording(URL(fileURLWithPath: out), host: t0) }
        for i in 0..<480 {
            let h = t0 + Double(i) / 60
            if i % 2 == 0 {
                if e.q.sync(execute: { busy }) { skipped += 1 } else {
                    e.q.sync { busy = true }; let pb = cams[abs((i / 2) % 118 - 59)]
                    e.onCamera { let s = hostNow(); e.takeCamera(pb); let d = hostNow() - s; e.q.async { busy = false; shown += 1; camSlow = max(camSlow, d) } }
                }
            }
            e.q.sync {
                if i == 120 { e.commit(me(CameraBack(kind: .blur)), fade: true, at: h) }
                if i == 240 { e.commit(me(CameraBack(kind: .image, path: image, mirror: true)), fade: true, at: h) }
                if i == 180 { e.zoomOn = true }; if i == 300 { e.zoomOn = false }
                if i == 360 { e.commit(me(CameraBack()), fade: true, at: h) }
                let s = hostNow(); e.tick(h); slow = max(slow, hostNow() - s)
            }
            let ahead = h + 1.0 / 60 - hostNow(); if ahead > 0 { usleep(UInt32(ahead * 1e6)) }
        }
        e.q.sync { print("dropped", e.rec!.dropped, "camera shown", shown, "skipped", skipped, "slowest tick ms", Int(slow * 1000), "slowest camera ms", Int(camSlow * 1000), "length s", String(format: "%.2f", hostNow() - t0)); e.stopRecording(t0 + 8) }
        while !ended { RunLoop.main.run(until: Date().addingTimeInterval(0.02)) }
        exit(0)
    }
    /// --cut VIDEO FOLDER [IMAGE]: the camera background on real pictures, with times. Whole video counts as the camera.
    static func cut(_ video: String, _ dir: String, _ image: String?) -> Never {
        let a = AVURLAsset(url: URL(fileURLWithPath: video)), ctx = CIContext(), c = Cutout()
        let backs: [(String, CameraBack)] = [("raw", CameraBack()), ("weak", CameraBack(kind: .blur, blur: 0.2)), ("mid", CameraBack(kind: .blur)), ("max", CameraBack(kind: .blur, blur: 1)), ("image", CameraBack(kind: .image, path: image, mirror: false))]
        Task { do {
            let t = try await a.loadTracks(withMediaType: .video)[0], r = try AVAssetReader(asset: a)
            let o = AVAssetReaderTrackOutput(track: t, outputSettings: [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA, kCVPixelBufferIOSurfacePropertiesKey as String: [:]])
            r.add(o); r.startReading()
            var n = 0, times: [Double] = []
            while let s = o.copyNextSampleBuffer() {
                guard let pb = s.imageBuffer else { continue }
                let last = n % 45 == 44
                for (name, b) in backs where last || name == "mid" {
                    let t0 = Date(), out = c.apply(pb, b)!
                    if name == "mid" { times.append(Date().timeIntervalSince(t0) * 1000) }
                    if last { try ctx.writeJPEGRepresentation(of: CIImage(cvPixelBuffer: out), to: URL(fileURLWithPath: "\(dir)/\(n / 45)-\(name).jpg"), colorSpace: CGColorSpace(name: CGColorSpace.sRGB)!) }
                }
                n += 1; if n >= 180 { break }
            }
            let s = times.dropFirst(3).sorted()
            print(n, "frames; first ms", Int(times.first ?? 0), "median", String(format: "%.1f", s[s.count / 2]), "95%", String(format: "%.1f", s[s.count * 95 / 100])); exit(0)
        } catch { print(error); exit(1) } }
        RunLoop.main.run(); exit(1)
    }
    /// --scenetest: what was changed in a scene is still there when coming back. Writes settings, so it runs only in a copy with its own identifier.
    @MainActor static func sceneMemory() {
        guard Bundle.main.bundleIdentifier?.hasSuffix(".test") == true else { print("BAD  needs the test copy"); exit(2) }
        func check(_ n: String, _ ok: Bool) { print(ok ? "ok  " : "BAD ", n) }
        let m = Model.shared
        m.scenes = SceneModel.starters.placed; m.cameraID = "test"; m.cameraOff = false
        let ids: [CGDirectDisplayID] = [CGMainDisplayID(), 9_002, 9_003]
        m.displays = [DisplayInfo(id: ids[0], uuid: "A", name: "one"), DisplayInfo(id: ids[1], uuid: "B", name: "two"), DisplayInfo(id: ids[2], uuid: "C", name: "three")]
        m.select(1); m.select(0)
        check("starts on the main display", m.shot().displayID == ids[0])
        m.showDisplay(2); check("display 3 is shown", m.shot().displayID == ids[2] && m.pickedDisplay == ids[2])
        m.select(2); check("only me: no display", m.shot().displayID == nil && m.shot().still != nil && m.cameraFull)
        m.select(0); check("back: still display 3", m.shot().displayID == ids[2] && m.pickedDisplay == ids[2])
        m.select(1); check("the other scene kept its own display", m.shot().displayID == ids[0])
        m.showDisplay(1); m.select(0); check("each scene has its own", m.shot().displayID == ids[2]); m.select(1); check("and the second one too", m.shot().displayID == ids[1])
        let disk: [SceneModel] = Saved.list("scenes") ?? []
        check("saved for the next launch", disk.count == 4 && disk[0].displayUUID == "C" && disk[1].displayUUID == "B")
        m.select(0); m.select(0); check("pressing the same scene keeps the display", m.shot().displayID == ids[2])
        m.nextDisplay(); m.select(3); m.select(0); check("the next-display shortcut is kept", m.shot().displayID == ids[0])
        m.select(2); m.showDisplay(1); check("a display over only me", m.shot().displayID == ids[1] && !m.cameraFull)
        m.select(0); m.select(2); check("only me is me again", m.cameraFull && m.shot().still != nil && m.scene.camera == .full)
        m.select(3); m.showDisplay(1); check("a display over a title", m.shot().displayID == ids[1]); m.select(0); m.select(3)
        check("the title is back", m.shot().displayID == nil && m.shot().still != nil && m.scene.source == .title)
        m.select(1); m.placeCamera(.corner); m.select(0); m.select(1); check("the corner camera is kept", m.cameraPlace == .corner && m.shot().look.cameraSmall)
        m.select(1); check("pressing the scene again brings its own arrangement", m.cameraPlace == .hidden)
        m.select(0); m.placeCamera(.full); m.select(1); m.select(0); check("the full camera is kept", m.cameraPlace == .full)
        m.scenes[0].camera = .none; m.select(1); m.select(0); check("a change in the scene panel wins", m.cameraPlace == .hidden)
        m.select(2); m.scenes[2].cameraBack = .blur; m.scenes[2].cameraBlur = 0.9
        check("blur only in its scene", m.shot().back == CameraBack(kind: .blur, blur: 0.9)); m.select(0); m.placeCamera(.corner); check("the other scene stays plain", m.shot().back.kind == .none)
        m.select(2); m.scenes[2].cameraBack = .image; m.scenes[2].cameraBackPath = "/x.png"; check("an image, mirrored back", m.shot().back == CameraBack(kind: .image, path: "/x.png", mirror: m.cameraMirror))
        m.showDisplay(2); m.select(2); let kept: [SceneModel] = Saved.list("scenes") ?? []; check("the background is saved", kept[2].cameraBack == .image && kept[2].cameraBlur == 0.9 && kept[2].cameraBackPath == "/x.png")
        m.scenes[2].fullZoom = 1.8; m.scenes[2].fullX = 0.4; check("the full camera's zoom", m.shot().look.fullZoom == 1.8 && m.shot().look.fullX == 0.4); m.select(0); check("only in its scene", m.shot().look.fullZoom == 1); m.select(2); check("and kept", m.shot().look.fullZoom == 1.8 && (Saved.list("scenes") as [SceneModel]?)?[2].fullZoom == 1.8)
        m.live = true; m.countdown = 3; m.toggleRecord(); RunLoop.main.run(until: Date().addingTimeInterval(0.4)); m.toggleRecord(); m.toggleRecord()
        RunLoop.main.run(until: Date().addingTimeInterval(0.8)); check("a cancelled countdown does not speed up the next one", m.counting == 3); m.toggleRecord()
        m.message = ""; m.cameraPlugged("other", false); check("another camera is unplugged: nothing happens", m.message.isEmpty)
        m.cameraPlugged("test", false); check("the camera is unplugged: it says so", !m.message.isEmpty); m.cameraPlugged("test", true); check("and is back", m.message.isEmpty); m.live = false
        let film = m.captionFile; m.captionTask = Task {}; m.ended(URL(fileURLWithPath: "/new.mp4"), nil); check("a recording that ends leaves the captions in work alone", m.captionFile == film)
        m.captionTask = nil; m.ended(URL(fileURLWithPath: "/new.mp4"), nil); check("otherwise it is next for captions", m.captionFile?.path == "/new.mp4")
        m.displays.remove(at: 1); m.select(1); check("an unplugged display: the main one, choice kept", m.shot().displayID == ids[0] && m.scene.displayUUID == "B")
        exit(0)
    }
    /// --bartest: into the small bar and back, with the real windows.
    @MainActor static func bar() {
        func check(_ n: String, _ ok: Bool) { print(ok ? "ok  " : "BAD ", n) }
        func wait(_ s: Double = 0.5) { RunLoop.main.run(until: Date().addingTimeInterval(s)) }
        func seen() -> [String] { NSApp.windows.filter(\.isVisible).map(\.title).sorted() }
        let m = Model.shared, before = seen()
        m.live = true; m.recording = true; m.elapsed = 5
        Compact.shared.enter(); wait()
        let p = NSApp.windows.first { $0 is NSPanel && $0.isVisible }!
        check("only the bar is visible", seen() == [L("סרגל הקלטה", "Recording bar")])
        check("it floats over all apps and spaces", p.level == .floating && p.collectionBehavior.contains([.canJoinAllSpaces, .fullScreenAuxiliary]) && !p.hidesOnDeactivate)
        check("the app does not quit without its big window", !NSApp.delegate!.applicationShouldTerminateAfterLastWindowClosed!(NSApp))
        let all = m.displays, f = p.frame
        m.displays = Array(all.prefix(1)); wait()
        check("one display: narrower bar, same middle", all.count < 2 || (p.frame.width < f.width - 50 && abs(p.frame.midX - f.midX) < 1))
        m.displays = all; wait(); check("displays back: full width again", abs(p.frame.width - f.width) < 1)
        m.message = "הודעה"; wait(); check("a message makes room for itself", p.frame.height > f.height + 10); m.message = ""; wait()
        m.select(1); check("scenes switch", m.active == 1); m.select(0)
        check("on a screen", NSScreen.screens.contains { $0.frame.contains(p.frame) })
        Compact.shared.leave(); wait()
        check("all windows are back", seen() == before && !Compact.shared.shown); check("recording went on", m.recording)
        Compact.shared.enter(); wait(); let again = seen() == [L("סרגל הקלטה", "Recording bar")]
        _ = NSApp.delegate!.applicationShouldHandleReopen!(NSApp, hasVisibleWindows: true); wait()
        check("a click on the Dock icon opens the full window", again && seen() == before)
        let was = Lang.now; m.lang = was == .he ? .en : .he; Compact.shared.enter(); wait()
        check("the bar follows the language", seen() == [was == .he ? "Recording bar" : "סרגל הקלטה"] && UserDefaults.standard.string(forKey: "language") == m.lang.rawValue && m.recording)
        Compact.shared.leave(); m.lang = was; wait()
        m.recording = false; exit(0)
    }
    /// --keytest with --editor FILE: the play keys in the real captions window. FILE needs captions next to it.
    @MainActor static func keys() async {
        func check(_ n: String, _ ok: Bool) { print(ok ? "ok  " : "BAD ", n); fflush(stdout) }
        func wait(_ s: Double = 0.5) async { try? await Task.sleep(for: .seconds(s)) }
        let e = Editor.shared
        guard let w = NSApp.windows.first(where: { $0.isVisible && $0.title == L("כתוביות", "Captions") }), e.duration > 10, !e.cues.isEmpty else { print("BAD  no captions window", NSApp.windows.filter(\.isVisible).map(\.title), e.duration, e.cues.count); exit(2) }
        w.makeKeyAndOrderFront(nil)
        func press(_ code: UInt16, _ c: String, _ f: NSEvent.ModifierFlags = [], again: Bool = false) async {
            NSApp.postEvent(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: f, timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: w.windowNumber, context: nil, characters: c, charactersIgnoringModifiers: c, isARepeat: again, keyCode: code)!, atStart: false)
            await wait()
        }
        e.player.isMuted = true
        check("no text field is active when the window opens", !(w.firstResponder is NSText))
        await press(49, " "); check("space plays", e.playing && e.player.rate == 1)
        await press(49, " ", again: true); check("holding space does not stop it", e.playing)
        await press(49, " "); check("space stops", !e.playing)
        await press(37, "ך"); check("L plays, with a Hebrew keyboard too", e.player.rate == 1)
        await press(37, "l"); check("L again: twice as fast", e.player.rate == 2)
        await press(40, "k"); check("K stops", !e.playing)
        e.seek(8); await wait(); await press(38, "j"); let t = e.clock.time
        check("J plays backwards", e.player.rate == -1); await wait(); check("the time goes back", e.clock.time < t - 0.2 && t < 8)
        await press(38, "j"); check("J again: twice as fast", e.player.rate == -2)
        await press(37, "l"); check("L turns it around", e.player.rate == 1); await press(49, " ")
        e.seek(1); await wait(); await press(38, "j"); await wait(1.5); check("backwards stops at the start", !e.playing && e.clock.time < 0.1)
        await press(49, " "); check("and space plays from there", e.playing); await press(49, " ")
        await press(49, " ", .command); check("with command the key is not ours", !e.playing)
        let n = e.cues.count, long = e.cues.first { $0.end - $0.start > 1 && $0.text.split(separator: " ").count > 3 }!, at = long.start + (long.end - long.start) * 0.4
        e.seek(at); await wait(); await press(11, "נ")
        let i = e.cues.firstIndex { $0.id == long.id }!, two = e.cues[i + 1]
        check("B cuts at the playhead", e.cues.count == n + 1 && e.cues[i].end == e.clock.time && two.start == e.clock.time && two.end == long.end && abs(two.start - at) < 0.05 && e.selected == two.id)
        check("no word is lost in the cut", (e.cues[i].text + " " + two.text) == long.text && !e.cues[i].text.isEmpty && !two.text.isEmpty)
        await press(11, "b"); check("no second cut in the same place", e.cues.count == n + 1 && !e.problem.isEmpty)
        e.undo(); check("undo joins them again", e.cues.count == n && e.cues[i] == long); e.seek(0)
        func fields(_ v: NSView) -> [NSTextField] { (v as? NSTextField).map { $0.isEditable ? [$0] : [] } ?? v.subviews.flatMap(fields) }
        let all = fields(w.contentView!); check("text fields found", !all.isEmpty)
        if let f = all.first(where: { f in e.cues.contains { $0.text == f.stringValue } }) {
            NSApp.activate(ignoringOtherApps: true); w.makeKeyAndOrderFront(nil); await wait()     // a window in the background loses the field
            w.makeFirstResponder(f); await wait(); let was = f.stringValue
            guard w.isKeyWindow else { print("skip while typing: another app is in front"); exit(0) }     // then the field is lost at once
            await press(49, " "); check("while typing, space is a space", !e.playing && f.stringValue != was)
            await press(37, "l"); check("while typing, L is a letter", !e.playing && f.stringValue.contains("l"))
            w.makeFirstResponder(nil); await wait(); await press(49, " "); check("after leaving the text, space plays", e.playing)
        } else { check("a caption's text field", false) }
        exit(0)
    }
    /// --translate FILE: Hebrew speech to English captions.
    static func translate(_ f: String) -> Never {
        Task.detached { do { print(try String(contentsOf: try await Captions.translateSpeech(URL(fileURLWithPath: f)) { p, s in print(String(format: "%.2f", p), s) }, encoding: .utf8)); exit(0) } catch { print("FAILED", error.localizedDescription); exit(1) } }
        dispatchMain()
    }
    static func burn(_ f: String, _ preset: Int) -> Never {
        Task.detached { do { print(try await Captions.burn(URL(fileURLWithPath: f), style: CaptionStyle.presets[preset].1) { _, _ in }.path); exit(0) } catch { print("FAILED", error); exit(1) } }
        dispatchMain()
    }

    /// --captions FILE auto|he|en [burn]
    static func captions(_ a: [String]) -> Never {
        let url = URL(fileURLWithPath: a[0])
        Task.detached {
            do {
                let srt = try await Captions.make(url, mode: Captions.Mode(rawValue: a[1])!) { p, s in print(String(format: "%.2f", p), s) }
                print(try String(contentsOf: srt, encoding: .utf8))
                if a.count > 2 { print(try await Captions.burn(url) { _, _ in }.path) }
                exit(0)
            } catch { print("FAILED", error.localizedDescription); exit(1) }
        }
        dispatchMain()
    }
}
