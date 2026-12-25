// Studio Recorder. Created by Nikolas Smirnov.
// Copyright © 2026 Nikolas Smirnov.
// License: GNU GPL version 3 (LICENSE), with additional terms under section 7 (NOTICE.md). No warranty.

import AVFoundation
import Carbon.HIToolbox
import ScreenCaptureKit
import SwiftUI
import Translation

/// The key held together with a left click to zoom. `none` zooms on every left click.
enum ZoomKey: String, CaseIterable {
    case shift, control, option, command, none
    var label: String {
        switch self {
        case .shift: "Shift ⇧"; case .control: "Control ⌃"; case .option: "Option ⌥"; case .command: "Command ⌘"; case .none: L("ללא מקש, כל לחיצה", "No key, every click")
        }
    }
    /// Exactly the chosen key: Shift+Command does not count as Shift.
    func matches(_ flags: NSEvent.ModifierFlags) -> Bool {
        let held = flags.intersection([.shift, .control, .option, .command])
        switch self {
        case .shift: return held == .shift
        case .control: return held == .control
        case .option: return held == .option
        case .command: return held == .command
        case .none: return true
        }
    }
}

@MainActor final class Model: ObservableObject {
    static let shared = Model()
    nonisolated let engine = Engine()
    @Published var lang = Lang.now { didSet {
        guard oldValue != lang else { return }
        Lang.now = lang; UserDefaults.standard.set(lang.rawValue, forKey: "language")
        message = ""; folderNote = ""; if captionTask == nil, !translating { captionStatus = "" }; Editor.shared.problem = ""; Shortcuts.shared.note = ""
        scenes = scenes.renamed(from: oldValue, to: lang)
    } }
    @Published var displays: [DisplayInfo] = []
    @Published var cameras: [AVCaptureDevice] = []
    @Published var mics: [AVCaptureDevice] = []
    @Published var cameraID = saved("cameraID", "") { didSet {
        save(cameraID, "cameraID")
        if oldValue.isEmpty != cameraID.isEmpty { cameraFull = hasCamera && scene.camera == .full && handDisplay == nil }
    } }
    @Published var micID = saved("micID", "") { didSet { save(micID, "micID") } }
    @Published var systemAudio = saved("systemAudio", true) { didSet { save(systemAudio, "systemAudio") } }
    @Published var options = (Saved.one("options") ?? RecordingOptions()) { didSet { save(options, "options") } }
    @Published var scenes = (Saved.list("scenes") ?? SceneModel.starters) { didSet { save(scenes, "scenes"); if !switching, oldValue != scenes { edited(oldValue) } } }
    @Published var active = 0
    @Published var shownDisplay: CGDirectDisplayID = 0
    /// A display shown over a scene that has none of its own, such as "only me" or a title. It lasts until the next scene.
    @Published private var handDisplay: CGDirectDisplayID?
    /// The small camera, asked for in a scene that has none.
    @Published private var handCamera = false
    /// Where the camera was put by hand in each scene, so it is still there when coming back. Kept until the app closes.
    private var kept: [UUID: (full: Bool, small: Bool)] = [:]
    private var switching = false
    // Settings shared by all scenes.
    @Published var zoomLevel = saved("zoomLevel", 2.0) { didSet { save(zoomLevel, "zoomLevel"); push(fade: false) } }
    @Published var clickRings = saved("clickRings", true) { didSet { save(clickRings, "clickRings"); push(fade: false) } }
    @Published var highlight = saved("highlight", false) { didSet { save(highlight, "highlight"); push(fade: false) } }
    @Published var cameraMirror = saved("cameraMirror", true) { didSet { save(cameraMirror, "cameraMirror"); push(fade: false) } }
    @Published var zoomOn = false { didSet { let z = zoomOn; engine.q.async { self.engine.zoomOn = z } } }
    @Published var zoomOnClick = saved("zoomOnClick2", true) { didSet { save(zoomOnClick, "zoomOnClick2") } }
    @Published var zoomKey = ZoomKey(rawValue: UserDefaults.standard.string(forKey: "zoomKey") ?? "") ?? .shift { didSet { UserDefaults.standard.set(zoomKey.rawValue, forKey: "zoomKey") } }
    @Published var cameraFull = false
    /// Turns the camera device itself off, also during a recording.
    @Published var cameraOff = saved("cameraOff", false) { didSet {
        guard oldValue != cameraOff else { return }
        save(cameraOff, "cameraOff")
        cameraFull = !cameraOff && scene.camera == .full && handDisplay == nil
        if live { push(fade: true); engine.setCamera(cameraOff || cameraID.isEmpty ? nil : cameraID) }
    } }
    @Published var fill = saved("fill", false) { didSet { save(fill, "fill"); push(fade: false) } }
    @Published var askDelete: Int?
    @Published var micGain = 1.0 { didSet { gains() } }
    @Published var sysGain = 1.0 { didSet { gains() } }
    @Published var countdown = saved("countdown", 3) { didSet { save(countdown, "countdown") } }
    @Published var counting = 0
    @Published var live = false
    @Published var busy = false
    @Published var recording = false
    @Published var paused = false
    @Published var elapsed = 0.0
    @Published var levels: (Float, Float) = (0, 0)
    @Published var message = ""
    @Published var lastFile: URL?
    /// Where new recordings go. nil is the standard folder.
    @Published var folder = UserDefaults.standard.string(forKey: "folder").map({ URL(fileURLWithPath: $0) }) { didSet { UserDefaults.standard.set(folder?.path, forKey: "folder"); findLast() } }
    @Published var folderNote = ""
    /// The size of the video being made, for the line around it in the preview.
    @Published var frameSize = CGSize(width: 1920, height: 1080)
    @Published var captionFile: URL?
    @Published var captionResult: URL?
    @Published var captionsMade = 0
    @Published var madeVersion = ""      // which captions the last job made
    @Published var textTranslation: TranslationSession.Configuration?
    @Published var captionStatus = ""
    @Published var captionProgress = 0.0
    @Published var captionTask: Task<Void, Never>?
    /// Record as soon as the preview is up: the small bar has no separate button for the preview.
    @Published var wantRecord = false
    var clockText: String { let s = Int(elapsed); return String(format: "%02d:%02d:%02d", s / 3600, s / 60 % 60, s % 60) }
    private var clock: Timer?
    private var awake: NSObjectProtocol?
    private var monitors: [Any] = []

    static func saved<T: Decodable>(_ key: String, _ fallback: T) -> T {
        UserDefaults.standard.data(forKey: key).flatMap { try? JSONDecoder().decode(T.self, from: $0) } ?? fallback
    }
    private func save<T: Encodable>(_ v: T, _ key: String) { UserDefaults.standard.set(try? JSONEncoder().encode(v), forKey: key) }

    init() {
        if scenes.isEmpty { scenes = SceneModel.starters }
        scenes = scenes.placed
        engine.onLevels = { m, s in MainActor.assumeIsolated { Model.shared.levels = (m, s) } }
        engine.onProblem = { t in MainActor.assumeIsolated { Model.shared.message = t } }
        engine.onSize = { s in MainActor.assumeIsolated { Model.shared.frameSize = s } }
        engine.onDisplay = { d in MainActor.assumeIsolated { Model.shared.shownDisplay = d } }
        engine.onRecordingEnded = { url, err in MainActor.assumeIsolated { Model.shared.ended(url, err) } }
        // From 0.4 a video is 1080p, 16:9 unless chosen otherwise.
        if !UserDefaults.standard.bool(forKey: "wide04") { UserDefaults.standard.set(true, forKey: "wide04"); options.height = 1080; options.shape = .wide; save(options, "options") }
        refresh()
        if !cameras.contains(where: { $0.uniqueID == cameraID }) { cameraID = "" }
        if !mics.contains(where: { $0.uniqueID == micID }) { micID = "" }
        cameraFull = scene.camera == .full && hasCamera
        findLast()
    }

    func refresh() {
        displays = DisplayInfo.all()
        cameras = AVCaptureDevice.DiscoverySession(deviceTypes: [.builtInWideAngleCamera, .external, .continuityCamera],
                                                   mediaType: .video, position: .unspecified).devices
        mics = AVCaptureDevice.DiscoverySession(deviceTypes: [.microphone], mediaType: .audio, position: .unspecified).devices
    }

    /// A camera that is unplugged leaves the picture instead of freezing in it, and comes back when it is plugged in again.
    func cameraPlugged(_ id: String?, _ there: Bool) {
        refresh()
        guard live, !cameraOff, let id, id == cameraID else { return }
        engine.setCamera(there ? id : nil); message = there ? "" : L("המצלמה נותקה. כשתחובר שוב היא תחזור לתמונה.", "The camera was unplugged. It will return to the picture when you plug it back in.")
    }

    private func gains() { let m = Float(micGain), s = Float(sysGain); engine.q.async { self.engine.setGains(mic: m, system: s) } }

    // MARK: scenes

    var scene: SceneModel { scenes[min(active, scenes.count - 1)] }

    private func display(of s: SceneModel) -> CGDirectDisplayID {
        displays.first { $0.uuid == s.displayUUID }?.id ?? CGMainDisplayID()
    }

    var hasCamera: Bool { !cameraID.isEmpty && !cameraOff }

    func shot() -> Shot {
        let s = scene
        var k = Shot()
        k.look = Look(zoomLevel: zoomLevel, clickRings: clickRings, highlight: highlight, cameraOn: hasCamera, cameraSmall: s.camera != .none || handCamera,
                      cameraCircle: s.cameraCircle, cameraMirror: cameraMirror, cameraSize: s.cameraSize, cameraAspect: s.cameraAspect, cameraZoom: s.cameraZoom,
                      cameraX: s.cameraX, cameraY: s.cameraY, fullZoom: s.fullZoom, fullX: s.fullX, fullY: s.fullY, fill: fill, cameraCorner: s.cameraCorner)
        k.cameraFull = cameraFull; k.micOn = s.mic; k.systemOn = s.system
        if k.look.cameraSmall || cameraFull {
            switch s.cameraBack {
            case .none: break
            case .blur: k.back = CameraBack(kind: .blur, blur: s.cameraBlur)
            case .image: k.back = CameraBack(kind: .image, path: s.cameraBackPath, mirror: cameraMirror)
            }
        }
        if let h = handDisplay { k.displayID = h; return k }
        // "Only me" never shows the screen by surprise: not while the camera is off, and not while it is starting.
        if s.camera == .full, !cameraID.isEmpty, cameraFull || cameraOff { k.still = Self.blank; return k }
        switch s.source {
        case .display: k.displayID = display(of: s)
        case .image: k.still = s.imagePath.flatMap { CIImage(contentsOf: URL(fileURLWithPath: $0), options: [.applyOrientationProperty: true]) } ?? Self.blank
        case .title:
            k.still = Self.blank
            if let t = TextImage.make(s.title, fontSize: 110, maxWidth: 1700) {
                k.still = t.transformed(by: CGAffineTransform(translationX: 960 - t.extent.midX, y: 540 - t.extent.midY)).composited(over: Self.blank)
            }
        }
        return k
    }
    private static let blank = CIImage(color: CIColor(red: 0.08, green: 0.09, blue: 0.12)).cropped(to: CGRect(x: 0, y: 0, width: 1920, height: 1080))

    private func push(fade: Bool) { if live { engine.show(shot(), fade: fade) } }

    func select(_ i: Int) {
        guard scenes.indices.contains(i) else { return }
        // Pressing the scene that is already on brings back its own arrangement.
        if i == active { kept[scene.id] = nil } else if hasCamera, handDisplay == nil { kept[scene.id] = (cameraFull, handCamera) }
        let k = kept[scenes[i].id]
        active = i; handDisplay = nil; handCamera = k?.small ?? false; cameraFull = hasCamera && (k?.full ?? (scenes[i].camera == .full))
        push(fade: true)
    }

    private func edited(_ old: [SceneModel]) {
        guard old.count == scenes.count, old.indices.contains(active) else { return }
        let a = old[active], b = scenes[active]
        if a.camera != b.camera { handCamera = false; cameraFull = b.camera == .full && hasCamera }
        if a.source != b.source || a.displayUUID != b.displayUUID { handDisplay = nil }
        push(fade: a.source != b.source || a.displayUUID != b.displayUUID || a.camera != b.camera)
    }

    /// Structural changes, which must not be mistaken for an edit of the active scene.
    private func rearrange(_ f: () -> Void) { switching = true; f(); switching = false }

    func select(slot n: Int) { if let i = scenes.firstIndex(where: { $0.slot == n }) { select(i) } }

    func addScene(slot: Int, copy: Int? = nil) {
        guard scenes.count < SceneModel.limit, !scenes.contains(where: { $0.slot == slot }) else { return }
        var s = copy.map { scenes[$0] } ?? SceneModel()
        s.id = UUID(); s.slot = slot; s.name = copy == nil ? L("סצנה \(slot + 1)", "Scene \(slot + 1)") : s.name + " 2"
        let current = scene.id
        rearrange { scenes = (scenes + [s]).placed; active = scenes.firstIndex { $0.id == current } ?? 0 }
        select(slot: slot)
    }
    /// The place stays empty for a new scene; the others keep their numbers and shortcuts.
    func removeScene(_ i: Int) {
        guard scenes.count > 1, scenes.indices.contains(i) else { return }
        let was = active
        rearrange { scenes.remove(at: i); if i < active || active >= scenes.count { active -= 1 } }
        if i == was { select(active) }
    }
    func moveScene(_ i: Int, to n: Int) {
        let current = scene.id, old = scenes[i].slot
        rearrange {
            var s = scenes
            if let j = s.firstIndex(where: { $0.slot == n }) { s[j].slot = old }
            s[i].slot = n; scenes = s.placed; active = scenes.firstIndex { $0.id == current } ?? 0
        }
    }

    // MARK: displays

    /// The display in the picture, or the one that will be when the preview starts.
    var pickedDisplay: CGDirectDisplayID? { live && (handDisplay != nil || scene.source == .display) ? shownDisplay : handDisplay ?? (scene.source == .display ? display(of: scene) : nil) }

    func showDisplay(_ i: Int) {
        guard displays.indices.contains(i) else { return }
        let d = displays[i]
        // The choice belongs to the scene and is saved with it.
        if scene.source == .display, display(of: scene) != d.id || scene.displayUUID.map({ $0 != d.uuid }) ?? false { rearrange { scenes[min(active, scenes.count - 1)].displayUUID = d.uuid } }
        handDisplay = scene.source == .display && scene.camera != .full ? nil : d.id
        cameraFull = false
        push(fade: true)
    }
    func nextDisplay() {
        guard let i = displays.firstIndex(where: { $0.id == pickedDisplay }) else { showDisplay(0); return }
        showDisplay((i + 1) % displays.count)
    }

    enum CameraPlace { case off, corner, full, hidden }
    var cameraPlace: CameraPlace { !hasCamera ? .off : cameraFull ? .full : scene.camera == .none && !handCamera ? .hidden : .corner }

    func placeCamera(_ p: CameraPlace) {
        guard !cameraID.isEmpty else { return }
        if p == .off { cameraOff = true; return }
        if cameraOff { cameraOff = false }
        if p == .corner, scene.camera == .none, !handCamera { handCamera = true; push(fade: true) }
        if cameraFull != (p == .full) { if live { toggleCamera() } else { cameraFull = p == .full } }
    }

    func toggleCamera() {
        guard live, hasCamera else { return }
        cameraFull.toggle()
        if scene.camera == .full, handDisplay == nil { push(fade: true); return }   // the picture underneath changes too
        let c = cameraFull
        engine.q.async { self.engine.cameraFull = c }
    }

    // MARK: connect and record

    /// The choices that need the devices to be opened again.
    var wiring: String { "\(cameraID)|\(micID)|\(systemAudio)|\(options.fps)" }

    /// (Re)starts the preview with the chosen devices. Asks macOS for permission only here.
    func connect() {
        guard !recording, !busy, counting == 0 else { return }
        busy = true; message = ""
        let used = wiring
        Task {
            defer { busy = false; if wantRecord { wantRecord = false; if live, wiring == used { toggleRecord() } } }
            if !CGPreflightScreenCaptureAccess() && !CGRequestScreenCaptureAccess() {
                live = false
                message = L("צריך לאשר הקלטת מסך: הגדרות המערכת, פרטיות ואבטחה, הקלטת מסך. אחרי האישור צריך לפתוח את התוכנה מחדש.", "Screen recording needs your permission: System Settings, Privacy & Security, Screen Recording. After allowing it, open the app again.")
                return
            }
            if !cameraID.isEmpty, !(await AVCaptureDevice.requestAccess(for: .video)) { cameraID = ""; message = L("אין אישור למצלמה בהגדרות המערכת.", "The camera is not allowed in System Settings.") }
            if !micID.isEmpty, !(await AVCaptureDevice.requestAccess(for: .audio)) { micID = ""; message = L("אין אישור למיקרופון בהגדרות המערכת.", "The microphone is not allowed in System Settings.") }
            gains()
            var s = shot(); let still = s.still
            if s.displayID == nil { s.displayID = display(of: scene) }
            s.still = still
            do {
                try await engine.start(shot: s, options: options, cameraID: hasCamera ? cameraID : nil, micID: micID.isEmpty ? nil : micID, systemAudio: systemAudio)
                live = true; shownDisplay = s.displayID!; watchClicks()
                engine.setOptions(options); push(fade: false)
                if wiring != used { DispatchQueue.main.async { Model.shared.connect() } }   // changed while connecting
            } catch { await engine.stopCapture(); live = false; message = L("לא ניתן להתחיל: \(error.localizedDescription)", "Could not start: \(error.localizedDescription)") }
        }
    }

    private func watchClicks() {
        guard monitors.isEmpty else { return }
        if let m = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown], handler: { [engine] ev in
            guard let p = CGEvent(source: nil)?.location else { return }
            let t = hostNow(), left = ev.type == .leftMouseDown, flags = ev.modifierFlags
            let zoom = MainActor.assumeIsolated { left && Model.shared.zoomOnClick && Model.shared.zoomKey.matches(flags) }
            engine.q.async { engine.click(global: p, host: t, zoom: zoom) }
        }) { monitors.append(m) }
    }

    func recordNow() {
        if live || recording || counting > 0 { toggleRecord() } else { wantRecord.toggle(); if wantRecord { connect() } }
    }

    func toggleRecord() {
        if recording { stop(); return }
        if counting > 0 { counting = 0; return }
        guard live, !busy else { return }
        counting = countdown
        if countdown == 0 { begin() } else { countTick() }
    }
    private var nextCount: DispatchWorkItem?
    private func countTick() {
        nextCount?.cancel()     // one from a countdown that was cancelled a moment ago would count along
        let next = DispatchWorkItem { [self] in
            guard counting > 0 else { return }
            counting -= 1
            if counting == 0 { begin() } else { countTick() }
        }
        nextCount = next; DispatchQueue.main.asyncAfter(deadline: .now() + 1, execute: next)
    }

    private func begin() {
        guard live else { message = L("אין תצוגה פעילה.", "The preview is not running."); return }
        let (dir, missing) = Store.target(folder)
        let f = DateFormatter(); f.locale = Locale(identifier: "en_US_POSIX"); f.dateFormat = "yyyy-MM-dd HH.mm.ss"
        let url = dir.appendingPathComponent("\(f.string(from: Date())).\(options.mov ? "mov" : "mp4")")
        do {
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            try engine.q.sync { try engine.startRecording(url, host: hostNow()) }
            recording = true; paused = false; elapsed = 0
            awake = ProcessInfo.processInfo.beginActivity(options: [.userInitiated, .idleDisplaySleepDisabled], reason: "Recording")   // a sleeping display has no picture
            message = missing ? L("התיקייה שבחרת לא זמינה, ולכן ההקלטה נשמרת בתיקייה הרגילה.", "The folder you chose is not available, so this recording is saved in the standard folder.") : ""
            clock = Timer.scheduledTimer(withTimeInterval: 0.25, repeats: true) { _ in
                MainActor.assumeIsolated {
                    let m = Model.shared
                    m.elapsed = m.engine.q.sync { m.engine.rec?.time(hostNow()) ?? m.elapsed }
                }
            }
        } catch { message = L("ההקלטה לא התחילה: \(error.localizedDescription)", "The recording did not start: \(error.localizedDescription)") }
    }

    func togglePause() {
        guard recording else { return }
        paused.toggle(); let p = paused
        engine.q.async { p ? self.engine.rec?.pause(hostNow()) : self.engine.rec?.resume(hostNow()) }
    }

    func stop() { engine.q.async { self.engine.stopRecording() } }

    func ended(_ url: URL, _ err: Error?) {
        clock?.invalidate(); recording = false; paused = false
        if let awake { ProcessInfo.processInfo.endActivity(awake) }; awake = nil
        if let err { message = L("ההקלטה הסתיימה בשגיאה: \(err.localizedDescription)", "The recording ended with an error: \(err.localizedDescription)") }
        lastFile = url; UserDefaults.standard.set(url.path, forKey: "lastFile")
        if captionTask == nil, !translating { captionFile = url; captionStatus = "" }   // the captions window stays on the video it is working on
        engine.reshape()
    }

    // MARK: captions

    func captions(_ mode: Captions.Mode?) {
        guard let f = captionFile, captionTask == nil, !translating else { return }
        captionProgress = 0; captionStatus = L("מתחיל", "Starting"); captionResult = nil
        let style = Editor.shared.style, version = Editor.shared.version
        let note: Captions.Progress = { p, s in Task { @MainActor in if Model.shared.captionTask != nil { Model.shared.captionProgress = p; Model.shared.captionStatus = s } } }
        captionTask = Task {
            do {
                let out: URL
                if let mode { out = try await Captions.make(f, mode: mode, progress: note) } else { out = try await Captions.burn(f, version: version, style: style, progress: note) }
                captionResult = out; if mode != nil { madeVersion = ""; captionsMade += 1 }
                captionStatus = L("מוכן: \(out.lastPathComponent)", "Ready: \(out.lastPathComponent)"); captionProgress = 1
            } catch is CancellationError { captionStatus = L("בוטל", "Canceled") } catch { captionStatus = error.localizedDescription }
            captionTask = nil
        }
    }
}

/// A thin line where the video ends, so its own black bars are not mistaken for the empty part of the preview. Never part of the recording.
struct FrameEdge: View {
    let size: CGSize
    /// Just outside the picture where there is room, otherwise on the edge of the preview.
    static func rect(_ size: CGSize, in room: CGSize) -> CGRect {
        let all = CGRect(origin: .zero, size: room)
        return AVMakeRect(aspectRatio: size, insideRect: all).insetBy(dx: -1, dy: -1).intersection(all)
    }
    var body: some View {
        GeometryReader { g in
            let r = Self.rect(size, in: g.size)
            Rectangle().strokeBorder(Color.white.opacity(0.42), lineWidth: 1).frame(width: r.width, height: r.height).position(x: r.midX, y: r.midY)
        }.allowsHitTesting(false).accessibilityHidden(true)
    }
}

struct Preview: NSViewRepresentable {
    func makeNSView(context: Context) -> NSView {
        let v = NSView(); let l = Model.shared.engine.layer
        l.videoGravity = .resizeAspect; l.backgroundColor = .black
        v.layer = l; v.wantsLayer = true
        return v
    }
    func updateNSView(_ v: NSView, context: Context) {}
}

struct Meter: View {
    let value: Float
    var body: some View {
        GeometryReader { g in
            ZStack(alignment: .leading) {
                Capsule().fill(.quaternary)
                Capsule().fill(value > 0.95 ? AnyShapeStyle(Ink.coral) : AnyShapeStyle(Ink.glow)).frame(width: g.size.width * CGFloat(min(1, value)))
            }
        }.frame(height: 5)
    }
}

struct OptionsSheet: View {
    @ObservedObject var m = Model.shared
    @Environment(\.dismiss) var dismiss
    var aspect: Double { m.displays.first { $0.id == m.shownDisplay }.map { let b = CGDisplayBounds($0.id); return b.width / b.height } ?? 16.0 / 9 }
    var body: some View {
        let s = m.options.size(displayAspect: aspect)
        VStack(spacing: 12) {
            Text(L("הגדרות", "Settings")).font(.system(size: 17, weight: .bold)).frame(maxWidth: .infinity, alignment: .leading)
            ScrollView {
                VStack(spacing: 10) {
                    // In both languages, so it can be found by someone who reads only one of them.
                    Fold(L("שפה · Language", "Language · שפה"), "globe", key: "opt.lang") {
                        Segment(items: [("עברית", nil, Lang.he), ("English", nil, .en)], value: m.lang) { m.lang = $0 }
                    }.disabled(locked)
                    Fold(L("מקום השמירה", "Save to"), "folder", key: "opt.folder") { FolderPicker() }.disabled(locked)
                    Fold(L("גודל התמונה", "Picture size"), "aspectratio", key: "opt.size") {
                        Group {
                            Choice(L("פיקסלים", "Pixels"), $m.options.height, [("720p", 720), ("1080p", 1080), ("1440p", 1440), ("4K", 2160)])
                            Choice(L("צורת הסרטון", "Video shape"), $m.options.shape, [("16:9", .wide), (L("כמו הצג", "Same as display"), .display)])
                            Choice(L("תמונות בשנייה", "Frames per second"), $m.options.fps, [24, 25, 30, 50, 60].map { ("\($0)", $0) })
                        }.disabled(locked)
                        Text(L("המסך בתוך התמונה", "The screen inside the picture")).font(.system(size: 12.5)).foregroundStyle(Ink.soft)
                        FitPicker()
                        Text(m.fill ? L("התמונה ממלאת את כל השטח, והקצוות העודפים נחתכים.", "The screen fills the whole picture, and the extra edges are cut off.") : L("כל המסך נראה. אם הצורה שונה, יש פסים שחורים.", "The whole screen is visible. If its shape is different, there are black bars.")).font(.system(size: 11.5)).foregroundStyle(Ink.soft)
                    }
                    Fold(L("דחיסה", "Compression"), "archivebox", key: "opt.quality") {
                        Choice(L("איכות", "Quality"), $m.options.quality, RecordingOptions.Quality.allCases.map { ($0.label, $0) })
                        if m.options.quality == .custom { Slide(L("קצב", "Bitrate"), $m.options.customMbps, 1...100) { "\(Int($0)) Mbps" } }
                        Choice(L("קידוד", "Encoding"), $m.options.codec, [(L("H.264, לכל מקום", "H.264, plays anywhere"), .h264), (L("HEVC, קובץ קטן", "HEVC, smaller file"), .hevc)])
                        Choice(L("איכות סאונד", "Audio quality"), $m.options.audioKbps, [96, 128, 192, 256, 320].map { ("\($0) kbps", $0) })
                        Choice(L("סוג קובץ", "File type"), $m.options.mov, [("MP4", false), ("MOV", true)])
                    }.disabled(locked)
                }
            }.scrollIndicators(.never)
            HStack { Text(verbatim: "\(s.w) × \(s.h)").environment(\.layoutDirection, .leftToRight); Spacer(); Text(L("עד כ-\(Int(m.options.megabytesPerMinute(displayAspect: aspect).rounded())) MB לדקה", "Up to about \(Int(m.options.megabytesPerMinute(displayAspect: aspect).rounded())) MB per minute")) }.font(.system(size: 12.5)).foregroundStyle(Ink.soft)
            Button(L("סיום", "Done")) { dismiss() }.keyboardShortcut(.defaultAction).buttonStyle(Pill(kind: .main, big: true))
        }.padding(18).frame(width: 440, height: 720).modifier(Dark())
    }
    var locked: Bool { m.recording || m.counting > 0 }
}

struct AdvancedSheet: View {
    @ObservedObject var k = Shortcuts.shared
    @ObservedObject var m = Model.shared
    @Environment(\.dismiss) var dismiss
    var body: some View {
        VStack(spacing: 12) {
            Text(L("קיצורים", "Shortcuts")).font(.system(size: 17, weight: .bold)).frame(maxWidth: .infinity, alignment: .leading)
            ScrollView {
                VStack(spacing: 10) {
                    Fold(L("קיצורי פעולות", "Action shortcuts"), "command", key: "adv.actions") { ForEach(Shortcuts.Action.allCases.prefix(7), id: \.self, content: row) }
                    Fold(L("קיצורי סצנות", "Scene shortcuts"), "square.stack", key: "adv.scenes") { ForEach(Shortcuts.Action.allCases.dropFirst(7), id: \.self, content: row) }
                    Fold(L("לחיצת זום", "Zoom click"), "cursorarrow.click", key: "adv.zoom") { Choice(L("לחיצה שמאלית יחד עם", "Left click together with"), $m.zoomKey, ZoomKey.allCases.map { ($0.label, $0) }) }
                }
            }.scrollIndicators(.never)
            Text(!k.note.isEmpty ? k.note : k.waiting != nil ? L("הקש את הצירוף החדש. Esc מבטל, ומקש המחיקה מסיר את הקיצור.", "Press the new keys. Esc cancels, and Delete removes the shortcut.") : L("לחץ על קיצור כדי לשנות אותו. הקיצורים עובדים מכל תוכנה.", "Click a shortcut to change it. Shortcuts work from every app."))
                .font(.system(size: 12)).foregroundStyle(k.note.isEmpty ? Ink.soft : Ink.coral)
            HStack {
                Button(L("חזרה לקיצורים המקוריים", "Restore original shortcuts")) { k.reset() }.buttonStyle(Pill()).disabled(!k.changed)
                Spacer()
                Button(L("סיום", "Done")) { dismiss() }.buttonStyle(Pill(kind: .main, big: true))
            }
        }.padding(18).frame(width: 440, height: 640).modifier(Dark()).onDisappear { k.finish() }
    }
    private func row(_ a: Shortcuts.Action) -> some View {
        Row(a.label) {
            Button { k.waiting == a ? k.finish() : k.listen(a) } label: { Text(k.waiting == a ? L("מקשיב…", "Listening…") : k.label(a)).frame(minWidth: 60) }
                .buttonStyle(Pill(kind: k.waiting == a ? .on : .plain)).accessibilityLabel("\(a.label): \(k.label(a))")
        }
    }
}

struct ScenePanel: View {
    @ObservedObject var m = Model.shared
    var body: some View {
        let s = Binding(get: { m.scene }, set: { m.scenes[min(m.active, m.scenes.count - 1)] = $0 }), v = s.wrappedValue
        Fold(L("הסצנה הנוכחית", "Current scene"), "square.stack.3d.up.fill", key: "scene") {
            Field(title: L("שם", "Name"), text: s.name)
            Choice(L("תמונה", "Picture"), s.source, [(L("צג", "Display"), .display), (L("קובץ תמונה", "Image file"), .image), (L("כותרת", "Title"), .title)])
            switch v.source {
            case .display:
                Choice(L("צג", "Display"), s.displayUUID, [(L("הצג הראשי", "Main display"), nil)] + m.displays.map { ($0.name, $0.uuid) } + (v.displayUUID.map { u in m.displays.contains { $0.uuid == u } ? [] : [(L("צג לא מחובר", "Display not connected"), u)] } ?? []))
            case .image:
                Row(v.imagePath.map { URL(fileURLWithPath: $0).lastPathComponent } ?? L("לא נבחרה תמונה", "No image chosen"), cut: true) {
                    Button(L("בחירה", "Choose")) { let p = NSOpenPanel(); p.allowedContentTypes = [.image]; if p.runModal() == .OK { s.wrappedValue.imagePath = p.url?.path } }.buttonStyle(Pill())
                }
            case .title: Field(title: L("טקסט", "Text"), text: s.title, many: true)
            }
            Switch(L("מיקרופון פועל", "Microphone on"), s.mic); Switch(L("סאונד מהמחשב פועל", "Computer audio on"), s.system)
        }
        Fold(L("המצלמה בסצנה", "Camera in this scene"), "person.crop.circle", key: "camera") {
            Choice(L("תצוגה", "Show as"), s.camera, [(L("ללא", "None"), .none), (L("חלונית קטנה", "Small window"), .small), (L("מסך מלא", "Full screen"), .full)])
            if v.camera != .none {
                Choice(L("רקע", "Background"), s.cameraBack, [(L("רגיל", "Normal"), .none), (L("מטושטש", "Blurred"), .blur), (L("תמונה", "Image"), .image)])
                if v.cameraBack == .blur { Slide(L("עוצמת הטשטוש", "Blur strength"), s.cameraBlur, 0...1) }
                if v.cameraBack == .image {
                    let there = v.cameraBackPath.map { FileManager.default.fileExists(atPath: $0) } ?? false
                    Row(v.cameraBackPath.map { URL(fileURLWithPath: $0).lastPathComponent } ?? L("לא נבחרה תמונה", "No image chosen"), cut: true) {
                        Button(L("בחירה", "Choose")) { let p = NSOpenPanel(); p.allowedContentTypes = [.image]; if p.runModal() == .OK, let u = p.url { s.wrappedValue.cameraBackPath = u.path } }.buttonStyle(Pill())
                    }
                    if !there { Text(v.cameraBackPath == nil ? L("עד שתיבחר תמונה, הרקע מטושטש.", "The background stays blurred until you choose an image.") : L("התמונה לא נמצאה, ולכן הרקע מטושטש.", "The image was not found, so the background is blurred.")).font(.system(size: 11.5)).foregroundStyle(Ink.soft) }
                }
            }
            if v.camera == .full || m.cameraFull {
                Slide(L("זום במסך מלא", "Full screen zoom"), s.fullZoom, 1...4) { String(format: "%.1f×", $0) }
                if v.fullZoom > 1.001 || m.zoomOn {
                    Slide(L("הזזה לצדדים", "Move sideways"), s.fullX, -1...1) { "\(Int(($0 * 100).rounded()))" }
                    Slide(L("הזזה למעלה ולמטה", "Move up or down"), s.fullY, -1...1) { "\(Int(($0 * 100).rounded()))" }
                }
                if v.fullZoom != 1 || v.fullX != 0 || v.fullY != 0 { Button(L("איפוס הזום", "Reset zoom")) { var k = v; k.fullZoom = 1; k.fullX = 0; k.fullY = 0; s.wrappedValue = k }.buttonStyle(Pill()) }
            }
            if v.camera == .small {
                Choice(L("מיקום", "Position"), s.cameraCorner, [(L("למעלה משמאל", "Top left"), 0), (L("למעלה מימין", "Top right"), 1), (L("למטה משמאל", "Bottom left"), 2), (L("למטה מימין", "Bottom right"), 3)])
                Slide(L("גודל החלונית", "Window size"), s.cameraSize, 0.12...0.6)
                Switch(L("צורת עיגול", "Round"), s.cameraCircle)
                if !v.cameraCircle {
                    Choice(L("צורת המלבן", "Rectangle shape"), s.cameraAspect, [(L("כמו המצלמה", "Same as camera"), 0), (L("רחב 16:9", "Wide 16:9"), 16.0 / 9), (L("רחב 4:3", "Wide 4:3"), 4.0 / 3), (L("ריבוע 1:1", "Square 1:1"), 1), (L("עומד 4:5", "Tall 4:5"), 0.8), (L("עומד 3:4", "Tall 3:4"), 0.75), (L("עומד 9:16", "Tall 9:16"), 9.0 / 16)])
                }
                Slide(L("הגדלה בתוך החלונית", "Zoom inside the window"), s.cameraZoom, 1...4) { String(format: "%.1f×", $0) }
                Slide(L("הזזה לצדדים", "Move sideways"), s.cameraX, -1...1) { "\(Int(($0 * 100).rounded()))" }
                Slide(L("הזזה למעלה ולמטה", "Move up or down"), s.cameraY, -1...1) { "\(Int(($0 * 100).rounded()))" }
                if v.cameraZoom != 1 || v.cameraX != 0 || v.cameraY != 0 { Button(L("איפוס הגדלה והזזה", "Reset zoom and position")) { var k = v; k.cameraZoom = 1; k.cameraX = 0; k.cameraY = 0; s.wrappedValue = k }.buttonStyle(Pill()) }
            }
        }
    }
}

struct Main: View {
    @ObservedObject var m = Model.shared
    @State var options = CommandLine.arguments.last == "options"
    @State var advanced = CommandLine.arguments.last == "advanced"
    @Environment(\.openWindow) var openWindow
    var locked: Bool { m.recording || m.busy || m.counting > 0 }
    var body: some View {
        HStack(alignment: .top, spacing: 16) {
            VStack(spacing: 12) {
                HStack(spacing: 10) {
                    Image(nsImage: NSApp.applicationIconImage).resizable().frame(width: 38, height: 38)
                    VStack(alignment: .leading, spacing: 1) {
                        Text("Studio Recorder").font(.system(size: 16, weight: .bold))
                        Button("Created by Nikolas Smirnov") { NSApp.activate(); NSApp.orderFrontStandardAboutPanel(nil) }
                            .buttonStyle(.plain).font(.system(size: 10.5)).foregroundStyle(.secondary).help(L("זכויות ורישיון", "Credits and license"))
                    }
                    Spacer()
                }
                ScrollView {
                    VStack(spacing: 10) {
                        ScenePanel()
                        Fold(L("התקנים", "Devices"), "cable.connector", key: "devices") {
                            Choice(L("מצלמה", "Camera"), $m.cameraID, [(L("ללא", "None"), "")] + m.cameras.map { ($0.localizedName, $0.uniqueID) })
                            Choice(L("מיקרופון", "Microphone"), $m.micID, [(L("ללא", "None"), "")] + m.mics.map { ($0.localizedName, $0.uniqueID) })
                            Switch(L("סאונד מהמחשב", "Computer audio"), $m.systemAudio); Switch(L("מצלמה כתמונת מראה", "Mirror the camera"), $m.cameraMirror)
                        }.disabled(locked)
                        Fold(L("עוצמה", "Volume"), "slider.horizontal.3", key: "volume") {
                            Slide(L("מיקרופון", "Microphone"), $m.micGain, 0...2); Meter(value: m.levels.0)
                            Slide(L("מחשב", "Computer"), $m.sysGain, 0...2); Meter(value: m.levels.1)
                        }
                        Fold(L("זום ועכבר", "Zoom and pointer"), "plus.magnifyingglass", key: "zoom") {
                            Switch(L("זום שעוקב אחרי העכבר", "Zoom that follows the pointer"), $m.zoomOn); Switch(L("זום בלחיצה שמאלית", "Zoom on left click"), $m.zoomOnClick)
                            if m.zoomOnClick { Choice(L("יחד עם המקש", "Together with"), $m.zoomKey, ZoomKey.allCases.map { ($0.label, $0) }) }
                            Slide(L("עוצמת זום", "Zoom strength"), $m.zoomLevel, 1.25...4) { String(format: "%.1f×", $0) }
                            Switch(L("עיגול בלחיצה", "Ring on click"), $m.clickRings); Switch(L("הדגשת העכבר", "Highlight the pointer"), $m.highlight)
                        }
                        Fold(L("התחלה", "Start"), "timer", key: "start") { Choice(L("ספירה לאחור", "Countdown"), $m.countdown, [(L("ללא", "None"), 0), (L("3 שניות", "3 seconds"), 3), (L("5 שניות", "5 seconds"), 5)]) }
                    }
                }.scrollIndicators(.never)
            }.frame(width: 320)
            VStack(spacing: 12) {
                // Things used before or after a recording, away from the controls used during one.
                HStack(spacing: 8) {
                    Button { m.revealLast() } label: { Label(m.lastFile == nil ? L("תיקיית ההקלטות", "Recordings folder") : L("ההקלטה האחרונה", "Last recording"), systemImage: "folder") }.help(m.lastFile?.lastPathComponent ?? L("פתיחת התיקייה שבה נשמרות ההקלטות", "Open the folder where recordings are saved"))
                    Spacer()
                    Button { Compact.shared.enter() } label: { Label(L("תצוגה קומפקטית", "Compact view"), systemImage: "arrow.down.right.and.arrow.up.left") }
                    Button { openWindow(id: "captions") } label: { Label(L("כתוביות", "Captions"), systemImage: "captions.bubble") }
                    Button { options = true } label: { Label(L("הגדרות", "Settings"), systemImage: "gearshape") }
                    Button { advanced = true } label: { Label(L("קיצורים", "Shortcuts"), systemImage: "keyboard") }
                }.buttonStyle(Pill())
                ZStack {
                    Preview().overlay { if m.live { FrameEdge(size: m.frameSize) } }.padding(10).clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
                    if !m.live {
                        VStack(spacing: 14) {
                            Image(systemName: "display").font(.system(size: 40)).foregroundStyle(Ink.glow)
                            Button { m.connect() } label: { Label(m.busy ? L("מתחבר…", "Connecting…") : L("הפעלת תצוגה", "Start preview"), systemImage: "power") }.buttonStyle(Pill(kind: .main, big: true)).disabled(m.busy)
                        }
                    }
                    if m.counting > 0 { Text("\(m.counting)").font(.system(size: 130, weight: .bold)).foregroundStyle(.white).shadow(radius: 12) }
                }
                .background(Color.black, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).strokeBorder(m.recording ? AnyShapeStyle(Ink.coral) : AnyShapeStyle(Ink.edge), lineWidth: m.recording ? 2 : 1))
                .shadow(color: m.recording ? Ink.coral.opacity(0.35) : Ink.violet.opacity(0.18), radius: 24)
                if !m.message.isEmpty { Text(m.message).foregroundStyle(Ink.coral).textSelection(.enabled) }
                Deck().id(m.lang)
            }.font(.system(size: 12.5))
        }
        .padding(16).frame(minWidth: 1240, minHeight: 740).modifier(Dark())
        .sheet(isPresented: $options) { OptionsSheet() }
        .sheet(isPresented: $advanced) { AdvancedSheet() }
        .alert(L("למחוק את הסצנה \"\(m.askDelete.flatMap { m.scenes.indices.contains($0) ? m.scenes[$0].name : nil } ?? "")\"?", "Delete the scene \"\(m.askDelete.flatMap { m.scenes.indices.contains($0) ? m.scenes[$0].name : nil } ?? "")\"?"), isPresented: Binding(get: { m.askDelete != nil }, set: { if !$0 { m.askDelete = nil } })) {
            Button(L("מחיקה", "Delete"), role: .destructive) { if let i = m.askDelete { m.askDelete = nil; m.removeScene(i) } }
            Button(L("ביטול", "Cancel"), role: .cancel) { m.askDelete = nil }
        } message: { Text(L("אי אפשר לשחזר סצנה שנמחקה.", "A deleted scene cannot be restored.")) }
        .onAppear { if CommandLine.arguments.contains("--editor") { openWindow(id: "captions") }; DispatchQueue.main.async { Delegate.guardMainWindow() } }
        .onChange(of: m.recording) { Delegate.guardMainWindow() }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in m.findLast() }
        .onChange(of: m.wiring) { if m.live { m.connect() } }
        .onChange(of: m.options) { if m.live { m.engine.setOptions(m.options) } }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didChangeScreenParametersNotification)) { _ in m.refresh() }
        .onReceive(NotificationCenter.default.publisher(for: AVCaptureDevice.wasConnectedNotification)) { n in m.cameraPlugged((n.object as? AVCaptureDevice)?.uniqueID, true) }
        .onReceive(NotificationCenter.default.publisher(for: AVCaptureDevice.wasDisconnectedNotification)) { n in m.cameraPlugged((n.object as? AVCaptureDevice)?.uniqueID, false) }
    }
}

@MainActor final class Delegate: NSObject, NSApplicationDelegate {
    func applicationDidFinishLaunching(_ n: Notification) {
        NSApp.appearance = NSAppearance(named: .darkAqua)
        Shortcuts.shared.install()
        if let i = CommandLine.arguments.firstIndex(of: "--editor"), CommandLine.arguments.count > i + 1 { Model.shared.captionFile = URL(fileURLWithPath: CommandLine.arguments[i + 1]) }
        if CommandLine.arguments.contains("--scenetest") { DispatchQueue.main.asyncAfter(deadline: .now() + 1) { SelfTest.sceneMemory() } }
        if CommandLine.arguments.contains("--bartest") { DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { SelfTest.bar() } }
        if CommandLine.arguments.contains("--keytest") { Task { try? await Task.sleep(for: .seconds(3)); await SelfTest.keys() } }
        if let how = UserDefaults.standard.string(forKey: "quittest") { quitTest(how) }
        if let i = CommandLine.arguments.firstIndex(of: "--uishot"), CommandLine.arguments.count > i + 1 { uiShot(CommandLine.arguments[i + 1]) }
    }
    /// -quittest close|quit|recquit|recclose [-png FILE]: leaves the way a person does, while made-up camera pictures get a new background.
    /// While recording, the message must come up, the recording and the window must stay, and leaving must work after a stop.
    private func quitTest(_ how: String) {
        guard Bundle.main.bundleIdentifier?.hasSuffix(".test") == true else { print("BAD  needs the test copy"); exit(2) }
        let m = Model.shared, e = m.engine
        e.useTestDisplay(DisplayFeed(id: 1, frame: CGRect(x: 0, y: 0, width: 1920, height: 1080)), options: RecordingOptions())
        var s = Shot(); s.cameraFull = true; s.look.cameraOn = true; s.back = CameraBack(kind: .blur); s.still = CIImage(color: .gray).cropped(to: CGRect(x: 0, y: 0, width: 1920, height: 1080))
        e.q.sync { e.commit(s, fade: false) }
        Thread.detachNewThread {
            var p: CVPixelBuffer?; CVPixelBufferCreate(nil, 1920, 1080, kCVPixelFormatType_32BGRA, [kCVPixelBufferIOSurfacePropertiesKey: [:]] as CFDictionary, &p)
            while true { e.onCamera { e.takeCamera(p!) }; e.q.async { e.tick(hostNow()) }; usleep(16_000) }
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 1) {
            if how.hasPrefix("rec") {
                let u = FileManager.default.temporaryDirectory.appendingPathComponent("quittest-\(how).mp4"); try? FileManager.default.removeItem(at: u)
                m.live = true; m.recording = true; e.q.sync { try! e.startRecording(u, host: hostNow()) }
            }
            func after(_ s: Double, _ f: @escaping @MainActor () -> Void) {   // like a click, and also while the message is up
                RunLoop.main.add(Timer(timeInterval: s, repeats: false) { _ in MainActor.assumeIsolated(f) }, forMode: .common)
            }
            @MainActor func main() -> NSWindow? { Compact.shared.main }
            @MainActor func leave() { if how.hasSuffix("close") { main()?.standardWindowButton(.closeButton)?.performClick(nil) } else { NSApp.terminate(nil) } }
            func check(_ n: String, _ ok: Bool) { print(ok ? "ok  " : "BAD ", n); fflush(stdout) }
            check("the main window is open", main()?.isVisible == true)
            guard how.hasPrefix("rec") else { after(1) { leave() }; return }
            after(1.5) { leave() }
            after(2.5) {
                let w = NSApp.modalWindow; check("the message is shown", w != nil)
                if let file = UserDefaults.standard.string(forKey: "png"), let v = w?.contentView, let r = v.bitmapImageRepForCachingDisplay(in: v.bounds) { v.cacheDisplay(in: v.bounds, to: r); try? r.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: file)) }
                NSApp.stopModal(); w?.orderOut(nil)
            }
            after(3.5) {
                check("the recording and the window stay", m.recording && main()?.isVisible == true && e.q.sync { (e.rec?.time(hostNow()) ?? 0) > 3 })
                m.stop()
            }
            after(5) { check("stopped", !m.recording); leave() }
            after(8) { check("left", false); exit(3) }
        }
    }
    /// Test aid: saves a picture of our own window, which needs no screen permission.
    private func uiShot(_ path: String) {
        if CommandLine.arguments.contains("recording") { let m = Model.shared; m.live = true; m.recording = true; m.elapsed = 767; m.shownDisplay = CGMainDisplayID() }
        if CommandLine.arguments.contains("--tall") { Model.shared.frameSize = CGSize(width: 1200, height: 1920) }
        if CommandLine.arguments.contains("--ultrawide") { Model.shared.frameSize = CGSize(width: 3840, height: 1080) }
        if let i = CommandLine.arguments.firstIndex(of: "--bar") {
            let m = Model.shared, a = CommandLine.arguments[(i + 1)...]
            DispatchQueue.main.asyncAfter(deadline: .now() + 1) {
                if a.contains("one") { m.displays = Array(m.displays.prefix(1)) }
                if a.contains("paused") { m.paused = true }; if a.contains("message") { m.message = L("צריך לאשר הקלטת מסך: הגדרות המערכת, פרטיות ואבטחה, הקלטת מסך. אחרי האישור צריך לפתוח את התוכנה מחדש.", "Screen recording needs your permission: System Settings, Privacy & Security, Screen Recording. After allowing it, open the app again.") }
                Compact.shared.enter()
            }
        }
        if CommandLine.arguments.contains("--switch") { DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) { Model.shared.lang = Lang.now == .he ? .en : .he } }
        DispatchQueue.main.asyncAfter(deadline: .now() + 2) {
            print(NSApp.windows.filter(\.isVisible).map(\.title))
            guard let v = NSApp.windows.first(where: { $0.isVisible && (!CommandLine.arguments.contains("--bar") || $0 is NSPanel) && (!CommandLine.arguments.contains("--editor") || $0.title == L("כתוביות", "Captions")) })?.contentView.map({ $0.window?.attachedSheet?.contentView ?? $0 }), let r = v.bitmapImageRepForCachingDisplay(in: v.bounds) else { exit(2) }
            v.cacheDisplay(in: v.bounds, to: r)
            try? r.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: path)); exit(0)
        }
    }
    func applicationShouldTerminateAfterLastWindowClosed(_ a: NSApplication) -> Bool { !Compact.shared.shown }
    /// A click on the Dock icon opens the full window.
    func applicationShouldHandleReopen(_ a: NSApplication, hasVisibleWindows: Bool) -> Bool { if Compact.shared.shown { Compact.shared.leave(); return false }; return true }
    /// The app never closes during a recording: it says so, and the recording goes on.
    func applicationShouldTerminate(_ a: NSApplication) -> NSApplication.TerminateReply {
        if Self.keepsRecording() { return .terminateCancel }
        Editor.shared.saveOrRescue()
        Model.shared.captionTask?.cancel()      // stops the tool it is running, which would go on without us
        return .terminateNow
    }
    private static var telling = false
    /// True while recording, after telling the user to stop it first.
    static func keepsRecording() -> Bool {
        guard Model.shared.recording else { return false }
        guard !telling else { return true }
        telling = true; defer { telling = false }
        let n = NSAlert(); n.alertStyle = .warning
        n.messageText = L("ההקלטה עדיין פועלת", "Still recording")
        n.informativeText = L("צריך קודם לעצור את ההקלטה, ורק אז לכבות את התוכנה. בינתיים ההקלטה ממשיכה.", "Stop the recording first, and then quit the app. For now, the recording continues.")
        n.addButton(withTitle: L("הבנתי", "OK"))
        NSApp.activate(); n.runModal()
        return true
    }
    private static var guarding: CloseGuard?     // a window does not keep its delegate
    /// The red button of the main window asks as well, before the window is gone.
    static func guardMainWindow() {
        guard let w = Compact.shared.main, !(w.delegate is CloseGuard) else { return }
        let g = CloseGuard(w.delegate); guarding = g; w.delegate = g
    }
}

/// Stands before a window's own delegate and answers only the question whether it may close.
@MainActor final class CloseGuard: NSObject, NSWindowDelegate {
    nonisolated(unsafe) private let own: NSWindowDelegate?
    init(_ own: NSWindowDelegate?) { self.own = own }
    func windowShouldClose(_ w: NSWindow) -> Bool { !Delegate.keepsRecording() && own?.windowShouldClose?(w) ?? true }
    nonisolated override func responds(to s: Selector!) -> Bool { super.responds(to: s) || own?.responds(to: s) ?? false }
    nonisolated override func forwardingTarget(for s: Selector!) -> Any? { own }
}

@main enum Entry {
    static func main() {
        if let i = CommandLine.arguments.firstIndex(of: "--selftest") { let a = CommandLine.arguments; SelfTest.run(a[i + 1], a.count > i + 2 ? a[i + 2] : "full") }
        if let i = CommandLine.arguments.firstIndex(of: "--captions") { SelfTest.captions(Array(CommandLine.arguments[(i + 1)...])) }
        let v = CommandLine.arguments
        if v.count > 2 { switch v[1] {
        case "--frames": SelfTest.frames(v[2])
        case "--cutlive": SelfTest.cutLive(v[2], v[3], v[4])
        case "--cut": SelfTest.cut(v[2], v[3], v.count > 4 ? v[4] : nil)
        case "--logic": MainActor.assumeIsolated { SelfTest.logic(v[2]) }
        case "--translate": SelfTest.translate(v[2])
        case "--burn": SelfTest.burn(v[2], Int(v[3])!)
        default: break
        } }
        StudioApp.main()
    }
}

struct StudioApp: App {
    @NSApplicationDelegateAdaptor(Delegate.self) var delegate
    @AppStorage("language") private var lang = ""      // the name in the Window menu follows it
    var body: some Scene {
        let _ = lang
        Window("Studio Recorder", id: "main") { Main() }.windowStyle(.hiddenTitleBar).defaultSize(width: 1320, height: 840)
        Window(L("כתוביות", "Captions"), id: "captions") { CaptionWindow() }.windowStyle(.hiddenTitleBar).defaultSize(width: 1240, height: 800).defaultLaunchBehavior(.suppressed)
    }
}
