// Studio Recorder. Created by Nikolas Smirnov.
// Copyright © 2026 Nikolas Smirnov.
// License: GNU GPL version 3 (LICENSE), with additional terms under section 7 (NOTICE.md). No warranty.

import AVFoundation
import AppKit
import ScreenCaptureKit

func hostNow() -> Double { CMClockGetTime(CMClockGetHostTimeClock()).seconds }

/// One display being captured. `stream` is nil only for made-up test displays.
final class DisplayFeed {
    let id: CGDirectDisplayID, frame: CGRect
    var stream: SCStream?
    var picture: CVPixelBuffer?
    init(id: CGDirectDisplayID, frame: CGRect, stream: SCStream? = nil) { self.id = id; self.frame = frame; self.stream = stream }
}

/// What a scene asks the engine to show.
struct Shot {
    var look = Look()
    var cameraFull = false
    var displayID: CGDirectDisplayID?   // nil keeps the current display
    var still: CIImage?                 // shown instead of a display
    var micOn = true, systemOn = true
    var back = CameraBack()
}

/// Captures, composes and records. Mutable state is touched only on `q`.
/// Sound has its own stream, so changing displays never interrupts it.
final class Engine: NSObject, SCStreamOutput, SCStreamDelegate, AVCaptureVideoDataOutputSampleBufferDelegate, @unchecked Sendable {
    let q = DispatchQueue(label: "studio.engine", qos: .userInteractive)
    let layer = AVSampleBufferDisplayLayer()
    var onLevels: ((Float, Float) -> Void)?
    var onProblem: ((String) -> Void)?          // called on the main thread
    var onRecordingEnded: ((URL, Error?) -> Void)?
    var onDisplay: ((CGDirectDisplayID) -> Void)?
    var onSize: ((CGSize) -> Void)?

    private let comp = Compositor()
    private var audioStream: SCStream?
    private var micID: String?, systemAudio = true
    private var current: DisplayFeed?
    private var pending: (feed: DisplayFeed, shot: Shot, fade: Bool)?
    private var request = 0
    private var camSession: AVCaptureSession?
    private var camOut: AVCaptureOutput?        // frames of an earlier camera are ignored
    private var timer: DispatchSourceTimer?
    private var pool: CVPixelBufferPool?
    private(set) var size = CGSize(width: 1920, height: 1080)
    private(set) var options = RecordingOptions()
    private(set) var shot = Shot()
    var cameraFull = false
    private var fullness = 0.0
    var zoomOn = false
    private var autoZoomUntil = 0.0
    private var zoom = ZoomState()
    private var near = 1.0              // how much closer the full camera is while zoom is on
    private var lastTick: Double?
    var cursor = CGPoint(x: 0.5, y: 0.5)
    private var clicks: [(pos: CGPoint, host: Double)] = []
    var cameraPB: CVPixelBuffer?
    /// The background the camera picture was made with, and since when a scene waits for another one.
    private(set) var cameraBack = CameraBack()
    private var heldSince = 0.0
    private let cutQ = DispatchQueue(label: "studio.cutout", qos: .userInteractive)
    private let cutout = Cutout()       // on cutQ
    private var lastOut: CVPixelBuffer?
    private var fadeFrom: CVPixelBuffer?, fadeStart = 0.0
    private(set) var rec: Recorder?
    private var micGain: Float = 1, sysGain: Float = 1
    private var peakMic: Float = 0, peakSys: Float = 0, levelAt = 0.0

    // MARK: start and stop

    func start(shot: Shot, options: RecordingOptions, cameraID: String?, micID: String?, systemAudio: Bool) async throws {
        await stopCapture()
        q.sync { self.options = options; self.micID = micID; self.systemAudio = systemAudio }
        let feed = try await openDisplay(shot.displayID ?? CGMainDisplayID())
        q.sync { current = feed; request += 1; commit(shot, fade: false) }
        reshape()
        if systemAudio || micID != nil { try await openAudio() }
        try camQ.sync { try startCamera(cameraID) }
        startTimer()
    }

    private func me(_ c: SCShareableContent) -> [SCRunningApplication] { c.applications.filter { $0.processID == getpid() } }

    private func openDisplay(_ id: CGDirectDisplayID) async throws -> DisplayFeed {
        let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: false)
        guard let d = content.displays.first(where: { $0.displayID == id }) else { throw CocoaError(.featureUnsupported) }
        let filter = SCContentFilter(display: d, excludingApplications: me(content), exceptingWindows: [])
        let scale = Double(filter.pointPixelScale)
        let c = SCStreamConfiguration()
        c.width = Int(Double(d.width) * scale); c.height = Int(Double(d.height) * scale)
        c.minimumFrameInterval = CMTime(value: 1, timescale: CMTimeScale(q.sync { options.fps }))
        c.pixelFormat = kCVPixelFormatType_32BGRA
        c.colorSpaceName = CGColorSpace.itur_709
        c.showsCursor = true; c.queueDepth = 6
        let st = SCStream(filter: filter, configuration: c, delegate: self)
        try st.addStreamOutput(self, type: .screen, sampleHandlerQueue: q)
        let feed = DisplayFeed(id: d.displayID, frame: d.frame, stream: st)
        q.sync { opening = feed }
        try await st.startCapture()
        return feed
    }
    private var opening: DisplayFeed?

    private func openAudio() async throws {
        let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: false)
        guard let d = content.displays.first(where: { $0.displayID == CGMainDisplayID() }) ?? content.displays.first else { throw CocoaError(.featureUnsupported) }
        let (mic, sys) = q.sync { (micID, systemAudio) }
        let c = SCStreamConfiguration()
        c.width = 16; c.height = 16; c.minimumFrameInterval = CMTime(value: 1, timescale: 1)
        c.capturesAudio = sys; c.excludesCurrentProcessAudio = true; c.sampleRate = 48_000; c.channelCount = 2
        if let mic { c.captureMicrophone = true; c.microphoneCaptureDeviceID = mic }
        let st = SCStream(filter: SCContentFilter(display: d, excludingApplications: me(content), exceptingWindows: []), configuration: c, delegate: self)
        try st.addStreamOutput(self, type: .screen, sampleHandlerQueue: q)
        if sys { try st.addStreamOutput(self, type: .audio, sampleHandlerQueue: q) }
        if mic != nil { try st.addStreamOutput(self, type: .microphone, sampleHandlerQueue: q) }
        q.sync { audioStream = st }
        try await st.startCapture()
    }

    private func startCamera(_ id: String?) throws {
        guard let id, let dev = AVCaptureDevice(uniqueID: id) else { return }
        let s = AVCaptureSession()
        s.beginConfiguration()
        s.sessionPreset = .high
        let input = try AVCaptureDeviceInput(device: dev)
        let out = AVCaptureVideoDataOutput()
        out.videoSettings = [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA]
        out.alwaysDiscardsLateVideoFrames = true
        out.setSampleBufferDelegate(self, queue: cutQ)
        guard s.canAddInput(input), s.canAddOutput(out) else { throw CocoaError(.featureUnsupported) }
        s.addInput(input); s.addOutput(out)
        s.commitConfiguration(); q.sync { camOut = out }; s.startRunning()
        camSession = s
    }

    /// Turns the camera itself on or off, light included, without touching the recording.
    func setCamera(_ id: String?) {
        camQ.async {
            self.camSession?.stopRunning(); self.camSession = nil
            self.q.sync { self.cameraPB = nil; self.camOut = nil }
            do { try self.startCamera(id) } catch { self.report(L("המצלמה לא נפתחה: \(error.localizedDescription)", "The camera did not open: \(error.localizedDescription)")) }
        }
    }
    private let camQ = DispatchQueue(label: "studio.camera")

    func stopCapture() async {
        timer?.cancel(); timer = nil
        camQ.sync { camSession?.stopRunning(); camSession = nil }
        let old = q.sync { () -> [SCStream] in
            let x = [current?.stream, pending?.feed.stream, audioStream].compactMap { $0 }
            current = nil; pending = nil; opening = nil; audioStream = nil; cameraPB = nil; lastTick = nil; lastOut = nil; fadeFrom = nil
            request += 1
            return x
        }
        for s in old { try? await s.stopCapture() }
    }

    /// Video size for the current display. Never changes while recording.
    func reshape() {
        q.sync {
            guard rec == nil, let f = current?.frame else { return }
            let s = options.size(displayAspect: f.width / f.height)
            let new = CGSize(width: s.w, height: s.h)
            if pool != nil && new == size { return }
            size = new; fadeFrom = nil; lastOut = nil; pool = nil
            DispatchQueue.main.async { self.onSize?(new) }
            let attrs: [CFString: Any] = [
                kCVPixelBufferPixelFormatTypeKey: kCVPixelFormatType_32BGRA, kCVPixelBufferWidthKey: s.w, kCVPixelBufferHeightKey: s.h,
                kCVPixelBufferIOSurfacePropertiesKey: [:] as CFDictionary, kCVPixelBufferMetalCompatibilityKey: true]
            CVPixelBufferPoolCreate(nil, nil, attrs as CFDictionary, &pool)
        }
    }

    /// Picture size and compression. The frame rate needs a reconnect as well.
    func setOptions(_ o: RecordingOptions) { q.sync { if rec == nil { options = o } }; reshape() }

    // MARK: scenes and displays

    /// Shows a shot. A new display is opened first; the old picture stays until the new one is ready.
    func show(_ s: Shot, fade: Bool) {
        let open: (CGDirectDisplayID, Int)? = q.sync {
            request += 1
            if let p = pending { pending = nil; let st = p.feed.stream; Task { try? await st?.stopCapture() } }
            guard s.still == nil, let id = s.displayID, id != current?.id else { commit(s, fade: fade); return nil }
            return (id, request)
        }
        guard let (id, n) = open else { return }
        Task {
            do {
                let feed = try await openDisplay(id)
                let wanted = q.sync { () -> Bool in
                    guard n == request else { return false }
                    if feed.picture != nil { swap(to: feed, s, fade: fade) } else { pending = (feed, s, fade) }
                    return true
                }
                if !wanted { try? await feed.stream?.stopCapture() }
            } catch {
                q.sync { if n == request { var k = s; k.displayID = nil; commit(k, fade: fade) } }
                report(L("לא ניתן לעבור לצג הזה: \(error.localizedDescription)", "Could not switch to this display: \(error.localizedDescription)"))
            }
        }
    }

    /// On q.
    func swap(to feed: DisplayFeed, _ s: Shot, fade: Bool, at now: Double = hostNow()) {
        let old = current?.stream
        current = feed; pending = nil
        zoom = ZoomState(); clicks = []; autoZoomUntil = 0
        commit(s, fade: fade, at: now)
        Task { try? await old?.stopCapture() }
        if rec == nil { DispatchQueue.global().async { self.reshape() } }
        DispatchQueue.main.async { self.onDisplay?(feed.id) }
    }

    /// On q.
    func commit(_ s: Shot, fade: Bool, at now: Double = hostNow()) {
        if fade, let l = lastOut { fadeFrom = l; fadeStart = now; heldSince = now; fullness = s.cameraFull ? 1 : 0 }
        shot = s; cameraFull = s.cameraFull
    }

    private func report(_ t: String) { DispatchQueue.main.async { self.onProblem?(t) } }

    func stream(_ s: SCStream, didStopWithError error: Error) {
        q.async {
            if s === self.audioStream {
                self.audioStream = nil
                Task { do { try await self.openAudio() } catch { self.report(L("הסאונד נעצר: \(error.localizedDescription)", "The audio stopped: \(error.localizedDescription)")) } }
            } else if s === self.current?.stream {
                // The recording goes on: move to the main display, for example when a monitor is unplugged.
                self.current?.stream = nil
                let main = CGMainDisplayID()
                self.report(L("הצג נותק. ההקלטה ממשיכה.", "The display was disconnected. The recording continues."))
                var k = self.shot; k.displayID = main
                if let c = self.current, c.id == main {   // same display, new stream; keep the last picture meanwhile
                    self.current = DisplayFeed(id: 0, frame: c.frame); self.current?.picture = c.picture
                }
                DispatchQueue.global().asyncAfter(deadline: .now() + 1) { self.show(k, fade: true) }
            }
        }
    }

    func stream(_ s: SCStream, didOutputSampleBuffer sb: CMSampleBuffer, of type: SCStreamOutputType) {
        guard sb.isValid else { return }
        switch type {
        case .screen:
            guard s !== audioStream, let pb = sb.imageBuffer else { return }   // idle frames carry no image
            if s === current?.stream { current?.picture = pb }
            else if let p = pending, s === p.feed.stream { p.feed.picture = pb; swap(to: p.feed, p.shot, fade: p.fade) }
            else if s === opening?.stream { opening?.picture = pb }
        case .audio: takeAudio("system", sb)
        case .microphone: takeAudio("mic", sb)
        @unknown default: break
        }
    }

    func captureOutput(_ o: AVCaptureOutput, didOutput sb: CMSampleBuffer, from c: AVCaptureConnection) {
        guard let pb = sb.imageBuffer else { return }
        takeCamera(pb) { o === self.camOut }
    }
    /// On cutQ, so that finding the person never delays the recording. Pictures that come while it is busy are skipped by the camera.
    func takeCamera(_ pb: CVPixelBuffer, wanted: @escaping () -> Bool = { true }) {
        guard let back = q.sync(execute: { wanted() ? shot.back : nil }) else { return }
        guard let done = autoreleasepool(invoking: { cutout.apply(pb, back) }) else { return }
        q.async { if wanted() { self.cameraPB = done; self.cameraBack = back } }
        cutout.warm(pb)
    }
    func onCamera(_ f: @escaping () -> Void) { cutQ.async(execute: f) }

    private func takeAudio(_ id: String, _ sb: CMSampleBuffer) {
        guard let fd = sb.formatDescription, sb.numSamples > 0 else { return }
        let f = AVAudioFormat(cmAudioFormatDescription: fd)
        guard let pcm = AVAudioPCMBuffer(pcmFormat: f, frameCapacity: AVAudioFrameCount(sb.numSamples)) else { return }
        pcm.frameLength = AVAudioFrameCount(sb.numSamples)
        guard CMSampleBufferCopyPCMDataIntoAudioBufferList(sb, at: 0, frameCount: Int32(sb.numSamples),
                                                           into: pcm.mutableAudioBufferList) == noErr else { return }
        feedAudio(id, pcm, host: sb.presentationTimeStamp.seconds)
    }

    func feedAudio(_ id: String, _ pcm: AVAudioPCMBuffer, host: Double) {
        let gain: Float = id == "mic" ? (shot.micOn ? micGain : 0) : (shot.systemOn ? sysGain : 0)
        if let ch = pcm.floatChannelData {
            var p: Float = 0
            for i in 0..<Int(pcm.frameLength) { p = max(p, abs(ch[0][i * pcm.stride])) }
            if id == "mic" { peakMic = max(peakMic, p * gain) } else { peakSys = max(peakSys, p * gain) }
        }
        rec?.addAudio(id, pcm, host: host, gain: gain)
    }

    func setGains(mic: Float, system: Float) { micGain = mic; sysGain = system }

    // MARK: frame loop

    private func startTimer() {
        let t = DispatchSource.makeTimerSource(flags: .strict, queue: q)
        t.schedule(deadline: .now(), repeating: 1.0 / Double(q.sync { options.fps }), leeway: .milliseconds(1))
        t.setEventHandler { [weak self] in
            guard let self else { return }
            if let p = CGEvent(source: nil)?.location { self.pointer(global: p) }
            self.tick(hostNow())
        }
        timer = t; t.resume()
    }

    private func pointer(global p: CGPoint) {
        guard let f = current?.frame, f.contains(p) else { return }
        cursor = CGPoint(x: (p.x - f.minX) / f.width, y: (p.y - f.minY) / f.height)
    }

    func click(global p: CGPoint, host: Double, zoom: Bool) {
        guard let f = current?.frame, f.contains(p) else { return }
        pointer(global: p); click(host, zoom: zoom)
    }
    func click(_ host: Double, zoom: Bool) {
        clicks.append((cursor, host))
        if zoom { autoZoomUntil = host + 2.5 }
    }

    func tick(_ now: Double) {
        let dt = min(max(now - (lastTick ?? now), 0), 0.1); lastTick = now
        zoom.step(target: zoomOn || now < autoZoomUntil ? shot.look.zoomLevel : 1, cursor: cursor, dt: dt)
        near += ((zoomOn && cameraFull ? shot.look.zoomLevel : 1) - near) * (1 - exp(-dt * 6))
        if abs(near - 1) < 0.0005 { near = 1 }
        // Without a camera picture the screen always stays visible.
        let goal = cameraFull && shot.look.cameraOn && cameraPB != nil ? 1.0 : 0.0
        fullness += max(-dt / 0.35, min(dt / 0.35, goal - fullness))
        clicks.removeAll { now - $0.host > 0.5 }
        guard let pool, shot.still != nil || current?.picture != nil else { return }
        var out: CVPixelBuffer?
        CVPixelBufferPoolCreatePixelBuffer(nil, pool, &out)
        guard let out else { return }
        var fade: (CVPixelBuffer, Double)?
        if let f = fadeFrom {
            // The old picture stays until the camera has its new background, so the room behind is not seen for a moment.
            if cameraPB != nil, cameraBack != shot.back, shot.look.cameraOn, shot.look.cameraSmall || shot.cameraFull, now - heldSince < 2 { fadeStart = now }
            let a = 1 - (now - fadeStart) / 0.3
            if a > 0 { fade = (f, min(1, a)) } else { fadeFrom = nil }
        }
        var look = shot.look; look.fullZoom = max(1, look.fullZoom) * near
        comp.render(screen: current?.picture, still: shot.still, fade: fade, camera: cameraPB, look: look, zoom: zoom, cursor: cursor,
                    clicks: clicks.map { ($0.pos, now - $0.host) }, cameraFull: fullness * fullness * (3 - 2 * fullness), into: out)
        lastOut = out
        rec?.addVideo(out, host: now)
        if let e = rec?.error { stopRecording(); report(L("הכתיבה לקובץ נכשלה: \(e.localizedDescription)", "Writing the file failed: \(e.localizedDescription)")) }
        preview(out)
        if now - levelAt > 0.08 {
            levelAt = now; let m = peakMic, s = peakSys; peakMic = 0; peakSys = 0
            if let f = onLevels { DispatchQueue.main.async { f(m, s) } }
        }
    }

    private func preview(_ pb: CVPixelBuffer) {
        let r = layer.sampleBufferRenderer
        if r.status == .failed { r.flush() }
        guard r.isReadyForMoreMediaData else { return }
        var fd: CMVideoFormatDescription?
        CMVideoFormatDescriptionCreateForImageBuffer(allocator: nil, imageBuffer: pb, formatDescriptionOut: &fd)
        guard let fd else { return }
        var ti = CMSampleTimingInfo(duration: .invalid, presentationTimeStamp: .zero, decodeTimeStamp: .invalid)
        var sb: CMSampleBuffer?
        CMSampleBufferCreateReadyWithImageBuffer(allocator: nil, imageBuffer: pb, formatDescription: fd, sampleTiming: &ti, sampleBufferOut: &sb)
        guard let sb else { return }
        if let a = CMSampleBufferGetSampleAttachmentsArray(sb, createIfNecessary: true) as? [NSMutableDictionary] {
            a.first?[kCMSampleAttachmentKey_DisplayImmediately] = true
        }
        r.enqueue(sb)
    }

    // MARK: recording (call on q)

    func startRecording(_ url: URL, host: Double) throws {
        guard rec == nil else { return }
        rec = try Recorder(url: url, width: Int(size.width), height: Int(size.height), options: options, start: host)
    }

    func stopRecording(_ host: Double = hostNow()) {
        guard let r = rec else { return }
        rec = nil
        r.finish(host) { err in DispatchQueue.main.async { self.onRecordingEnded?(r.url, err) } }
    }

    // MARK: test hooks

    var lastPicture: CVPixelBuffer? { lastOut }
    func useTestDisplay(_ f: DisplayFeed, options o: RecordingOptions) { q.sync { options = o; current = f }; reshape() }
}
