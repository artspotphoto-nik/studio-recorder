// Studio Recorder. Created by Nikolas Smirnov.
// Copyright © 2026 Nikolas Smirnov.
// License: GNU GPL version 3 (LICENSE), with additional terms under section 7 (NOTICE.md). No warranty.

import AppKit
import CoreImage
import CoreText

/// How captions look. The same drawing is used in the editor and in the finished video.
struct CaptionStyle: Codable, Equatable {
    enum Align: String, Codable, CaseIterable { case right, center, left }
    var font = ""                 // family name; empty = the system font
    var size = 0.045              // share of the picture height
    var bold = true
    var italic = false
    var color = "FFFFFF"
    var align = Align.center
    var width = 0.9               // widest line, share of the picture width
    var bottom = 0.06             // distance from the bottom edge, share of the height
    var lineGap = 1.0
    var outline = 0.0             // share of the letter size
    var outlineColor = "000000"
    var shadow = false
    var shadowColor = "000000"
    var shadowOpacity = 0.8
    var shadowBlur = 0.12
    var shadowDistance = 0.06
    var box = true
    var boxColor = "4A4A4F"
    var boxOpacity = 0.8
    var boxPadding = 0.35
    var boxRound = 0.2

    static var presets: [(String, CaptionStyle)] { [
        (L("ריבוע אפור", "Gray box"), CaptionStyle()),
        (L("ריבוע שחור", "Black box"), CaptionStyle(bold: false, boxColor: "000000", boxOpacity: 0.75, boxRound: 0)),
        (L("קו מתאר", "Outline"), CaptionStyle(outline: 0.1, shadow: true, shadowOpacity: 0.6, box: false)),
        (L("צל רך", "Soft shadow"), CaptionStyle(shadow: true, shadowOpacity: 0.95, shadowBlur: 0.3, shadowDistance: 0.05, box: false)),
        (L("צהוב בולט", "Bold yellow"), CaptionStyle(size: 0.055, color: "FFE03A", outline: 0.12, box: false)),
        (L("בהיר", "Light"), CaptionStyle(color: "15151A", boxColor: "FFFFFF", boxOpacity: 0.92, boxRound: 0.45)),
    ] }

    func nsFont(_ px: Double) -> NSFont {
        var f = NSFont.systemFont(ofSize: px, weight: bold ? .semibold : .regular)
        let fm = NSFontManager.shared
        if !font.isEmpty, let g = fm.font(withFamily: font, traits: bold ? .boldFontMask : [], weight: bold ? 9 : 5, size: px) ?? fm.font(withFamily: font, traits: [], weight: 5, size: px) { f = g }
        return italic ? fm.convert(f, toHaveTrait: .italicFontMask) : f
    }

    static let hebrewFonts: [String] = NSFontManager.shared.availableFontFamilies.filter { fam in
        !fam.hasPrefix(".") && NSFont(descriptor: NSFontDescriptor(fontAttributes: [.family: fam]), size: 12).map { CTFontCopyCharacterSet($0) as CharacterSet }.map { $0.contains("א") && $0.contains("ת") } == true
    }
}

func rgb(_ hex: String, _ a: Double = 1) -> NSColor {
    let v = UInt32(hex, radix: 16) ?? 0xFFFFFF
    return NSColor(srgbRed: Double(v >> 16 & 255) / 255, green: Double(v >> 8 & 255) / 255, blue: Double(v & 255) / 255, alpha: a)
}
func hex(_ c: NSColor) -> String {
    guard let s = c.usingColorSpace(.sRGB) else { return "FFFFFF" }
    func b(_ x: Double) -> Int { Int((min(max(x, 0), 1) * 255).rounded()) }
    return String(format: "%02X%02X%02X", b(s.redComponent), b(s.greenComponent), b(s.blueComponent))
}

enum CaptionArt {
    static func isHebrew(_ t: String) -> Bool { t.unicodeScalars.first { $0.properties.isAlphabetic }.map { (0x590...0x7FF).contains($0.value) } ?? false }

    /// One caption on a clear picture, and where its bottom-left corner goes in a frame of `frame` size.
    static func draw(_ text: String, _ s: CaptionStyle, frame: CGSize) -> (image: CGImage, origin: CGPoint)? {
        guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, frame.width > 20, frame.height > 20 else { return nil }
        let px = frame.height * s.size, p = NSMutableParagraphStyle()
        p.alignment = s.align == .center ? .center : s.align == .left ? .left : .right
        p.baseWritingDirection = isHebrew(text) ? .rightToLeft : .leftToRight
        p.lineHeightMultiple = s.lineGap
        let str = NSAttributedString(string: text, attributes: [.font: s.nsFont(px), .paragraphStyle: p,
            NSAttributedString.Key(kCTForegroundColorFromContextAttributeName as String): true])
        let setter = CTFramesetterCreateWithAttributedString(str)
        let limit = frame.width * s.width - (s.box ? 2 * px * s.boxPadding : 0)
        var size = CTFramesetterSuggestFrameSizeWithConstraints(setter, CFRange(), nil, CGSize(width: limit, height: 100_000), nil)
        size.width = ceil(size.width) + 2; size.height = ceil(size.height) + 2
        // Room for the outline, the shadow and the box.
        let padX = s.box ? px * s.boxPadding : 0, padY = padX * 0.5
        let extra = ceil(px * s.outline + (s.shadow ? px * (s.shadowBlur + s.shadowDistance) : 0)) + 2
        let w = ceil(size.width + 2 * padX + 2 * extra), h = ceil(size.height + 2 * padY + 2 * extra)
        guard let c = CGContext(data: nil, width: Int(w), height: Int(h), bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        if s.box {
            let r = CGRect(x: extra, y: extra, width: w - 2 * extra, height: h - 2 * extra), k = min(px * s.boxRound, r.width / 2, r.height / 2)
            c.setFillColor(rgb(s.boxColor, s.boxOpacity).cgColor)
            c.addPath(CGPath(roundedRect: r, cornerWidth: k, cornerHeight: k, transform: nil)); c.fillPath()
        }
        let f = CTFramesetterCreateFrame(setter, CFRange(), CGPath(rect: CGRect(x: extra + padX, y: extra + padY, width: size.width, height: size.height), transform: nil), nil)
        if s.shadow { c.setShadow(offset: CGSize(width: px * s.shadowDistance * 0.7, height: -px * s.shadowDistance), blur: px * s.shadowBlur, color: rgb(s.shadowColor, s.shadowOpacity).cgColor) }
        c.beginTransparencyLayer(auxiliaryInfo: nil)
        if s.outline > 0 {
            c.setTextDrawingMode(.stroke); c.setLineJoin(.round); c.setLineWidth(px * s.outline * 2); c.setStrokeColor(rgb(s.outlineColor).cgColor)
            c.setFillColor(rgb(s.outlineColor).cgColor); CTFrameDraw(f, c)
        }
        c.setTextDrawingMode(.fill); c.setFillColor(rgb(s.color).cgColor); CTFrameDraw(f, c)
        c.endTransparencyLayer()
        guard let img = c.makeImage() else { return nil }
        let side = frame.width * (1 - s.width) / 2
        let x = s.align == .center ? (frame.width - w) / 2 : s.align == .left ? side - extra : frame.width - side - w + extra
        return (img, CGPoint(x: x.rounded(), y: (min(frame.height * s.bottom, frame.height - h + extra) - extra).rounded()))
    }
}
