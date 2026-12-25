// Studio Recorder. Created by Nikolas Smirnov.
// Copyright © 2026 Nikolas Smirnov.
// License: GNU GPL version 3 (LICENSE), with additional terms under section 7 (NOTICE.md). No warranty.

import AppKit
import CoreImage

/// One saved arrangement of the picture and the sound.
struct SceneModel: Codable, Identifiable, Equatable {
    enum Source: String, Codable, CaseIterable { case display, image, title }
    enum Camera: String, Codable, CaseIterable { case none, small, full }
    var id = UUID()
    var name = L("סצנה", "Scene")
    var source = Source.display
    var displayUUID: String?         // nil = the main display
    var imagePath: String?
    var title = ""
    var camera = Camera.small
    var cameraCorner = 3
    var cameraSize = 0.28
    var cameraCircle = true
    var cameraAspect = 0.0           // width / height of the rectangle; 0 = as the camera
    var cameraZoom = 1.0
    var cameraBack = CameraBack.Kind.none
    var cameraBlur = 0.6
    var cameraBackPath: String?
    var cameraX = 0.0, cameraY = 0.0 // which part is kept, -1...1; positive is right / up
    var fullZoom = 1.0               // the same three for the camera over the whole picture
    var fullX = 0.0, fullY = 0.0
    var mic = true
    var system = true
    var slot = -1                    // its fixed place under the preview, 0...3; -1 = not placed yet

    static let limit = 4

    static var starters: [SceneModel] { [
        SceneModel(name: L("מסך ואני", "Screen + me")),
        SceneModel(name: L("מסך בלבד", "Screen only"), camera: .none),
        SceneModel(name: L("רק אני", "Only me"), camera: .full),
        SceneModel(name: L("פתיחה", "Opening"), source: .title, title: L("מתחילים עוד רגע", "Starting soon"), camera: .none, mic: false),
    ] }
}

extension [SceneModel] {
    /// The first empty place, or nil when all four are taken.
    var freeSlot: Int? { (0..<SceneModel.limit).first { n in !contains { $0.slot == n } } }
    /// Gives every scene a place of its own, keeping the ones it already has, and sorts by place.
    var placed: [SceneModel] {
        var used = Set<Int>(), r = self
        for i in r.indices where r[i].slot < 0 || !used.insert(r[i].slot).inserted { r[i].slot = -1 }
        var next = 0
        for i in r.indices where r[i].slot < 0 { while used.contains(next) { next += 1 }; r[i].slot = next; used.insert(next) }
        return r.sorted { $0.slot < $1.slot }
    }
}

/// Settings saved by an older version lack the newer fields; those take their default values.
protocol Defaulted: Codable { init() }
extension SceneModel: Defaulted {}
extension RecordingOptions: Defaulted {}
extension CaptionStyle: Defaulted {}
enum Saved {
    static func one<T: Defaulted>(_ key: String) -> T? {
        UserDefaults.standard.data(forKey: key).flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] }.flatMap { fill($0) }
    }
    static func list<T: Defaulted>(_ key: String) -> [T]? {
        UserDefaults.standard.data(forKey: key).flatMap { try? JSONSerialization.jsonObject(with: $0) as? [[String: Any]] }?.compactMap { fill($0) }
    }
    static func fill<T: Defaulted>(_ d: [String: Any]) -> T? {
        guard let e = try? JSONEncoder().encode(T()), var base = try? JSONSerialization.jsonObject(with: e) as? [String: Any] else { return nil }
        base.merge(d) { $1 }
        return (try? JSONSerialization.data(withJSONObject: base)).flatMap { try? JSONDecoder().decode(T.self, from: $0) }
    }
}

struct DisplayInfo: Identifiable, Equatable {
    let id: CGDirectDisplayID, uuid: String, name: String
    /// A name that fits a button: "MacBook" for a laptop's own screen, else the first word when no other display starts the same.
    func short(among all: [DisplayInfo]) -> String {
        if CGDisplayIsBuiltin(id) != 0, !name.contains("iMac") { return "MacBook" }
        func first(_ d: DisplayInfo) -> String { d.name.split(separator: " ").first.map(String.init) ?? d.name }
        return all.filter { first($0) == first(self) }.count == 1 ? first(self) : name
    }
    static func all() -> [DisplayInfo] {
        NSScreen.screens.compactMap { s in
            guard let id = s.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? CGDirectDisplayID,
                  let u = CGDisplayCreateUUIDFromDisplayID(id)?.takeRetainedValue() else { return nil }
            return DisplayInfo(id: id, uuid: CFUUIDCreateString(nil, u) as String, name: s.localizedName)
        }
    }
}

enum TextImage {
    /// Draws centred text on a clear picture. Works for Hebrew, English and both together.
    static func make(_ text: String, fontSize: Double, maxWidth: Double) -> CIImage? {
        let p = NSMutableParagraphStyle(); p.alignment = .center
        p.baseWritingDirection = CaptionArt.isHebrew(text) ? .rightToLeft : .leftToRight
        let s = NSAttributedString(string: text, attributes: [
            .font: NSFont.systemFont(ofSize: fontSize, weight: .semibold), .foregroundColor: NSColor.white, .paragraphStyle: p])
        let b = s.boundingRect(with: CGSize(width: maxWidth, height: 10_000), options: [.usesLineFragmentOrigin])
        let w = Int(ceil(b.width)), h = Int(ceil(b.height))
        guard w > 0, h > 0, let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: w, pixelsHigh: h, bitsPerSample: 8, samplesPerPixel: 4,
            hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0) else { return nil }
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
        s.draw(with: NSRect(x: 0, y: 0, width: w, height: h), options: [.usesLineFragmentOrigin])
        NSGraphicsContext.restoreGraphicsState()
        return rep.cgImage.map { CIImage(cgImage: $0) }
    }
}
