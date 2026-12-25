// Studio Recorder. Created by Nikolas Smirnov.
// Copyright © 2026 Nikolas Smirnov.
// License: GNU GPL version 3 (LICENSE), with additional terms under section 7 (NOTICE.md). No warranty.

import AppKit
import Carbon.HIToolbox
import SwiftUI

/// One key combination that works from every app.
struct Combo: Codable, Equatable {
    var key: Int, mods: Int       // virtual key code and Carbon modifiers
    var label: String {
        var s = ""
        if mods & controlKey != 0 { s += "⌃" }; if mods & optionKey != 0 { s += "⌥" }
        if mods & shiftKey != 0 { s += "⇧" }; if mods & cmdKey != 0 { s += "⌘" }
        return s + Self.name(key)
    }
    static let functionKeys: [Int: String] = [kVK_F1: "F1", kVK_F2: "F2", kVK_F3: "F3", kVK_F4: "F4", kVK_F5: "F5", kVK_F6: "F6", kVK_F7: "F7", kVK_F8: "F8", kVK_F9: "F9",
        kVK_F10: "F10", kVK_F11: "F11", kVK_F12: "F12", kVK_F13: "F13", kVK_F14: "F14", kVK_F15: "F15", kVK_F16: "F16", kVK_F17: "F17", kVK_F18: "F18", kVK_F19: "F19"]
    private static let special: [Int: String] = [kVK_Space: "Space", kVK_Return: "↩", kVK_Tab: "⇥", kVK_LeftArrow: "←", kVK_RightArrow: "→", kVK_UpArrow: "↑", kVK_DownArrow: "↓",
        kVK_Home: "↖", kVK_End: "↘", kVK_PageUp: "⇞", kVK_PageDown: "⇟", kVK_Delete: "⌫", kVK_ForwardDelete: "⌦"]
    /// The Latin letter on the key, also while the keyboard is in Hebrew.
    static func name(_ key: Int) -> String {
        if let s = functionKeys[key] ?? special[key] { return s }
        guard let src = TISCopyCurrentASCIICapableKeyboardLayoutInputSource()?.takeRetainedValue(),
              let raw = TISGetInputSourceProperty(src, kTISPropertyUnicodeKeyLayoutData) else { return "#\(key)" }
        let data = Unmanaged<CFData>.fromOpaque(raw).takeUnretainedValue() as Data
        var dead: UInt32 = 0, n = 0, ch = [UniChar](repeating: 0, count: 4)
        data.withUnsafeBytes { p in
            _ = UCKeyTranslate(p.baseAddress!.assumingMemoryBound(to: UCKeyboardLayout.self), UInt16(key), UInt16(kUCKeyActionDisplay), 0, UInt32(LMGetKbdType()),
                               OptionBits(kUCKeyTranslateNoDeadKeysMask), &dead, 4, &n, &ch)
        }
        return n > 0 ? String(utf16CodeUnits: ch, count: n).uppercased() : "#\(key)"
    }
    init(_ key: Int, _ mods: Int = controlKey | optionKey) { self.key = key; self.mods = mods }
    init(_ e: NSEvent) {
        key = Int(e.keyCode); mods = 0
        let f = e.modifierFlags
        if f.contains(.control) { mods |= controlKey }; if f.contains(.option) { mods |= optionKey }
        if f.contains(.shift) { mods |= shiftKey }; if f.contains(.command) { mods |= cmdKey }
    }
    /// A plain letter would be taken away from every other app.
    var allowed: Bool { mods & (controlKey | optionKey | cmdKey) != 0 || Self.functionKeys[key] != nil }
}

@MainActor final class Shortcuts: ObservableObject {
    static let shared = Shortcuts()
    enum Action: String, CaseIterable {
        case record, pause, zoom, cameraFull, cameraOnOff, nextDisplay, fill, scene1, scene2, scene3, scene4
        var label: String {
            switch self {
            case .record: L("הקלטה ועצירה", "Record and stop"); case .pause: L("השהיה והמשך", "Pause and resume"); case .zoom: L("זום", "Zoom"); case .cameraFull: L("מצלמה מלאה", "Full screen camera"); case .cameraOnOff: L("כיבוי והדלקת מצלמה", "Camera on or off")
            case .nextDisplay: L("הצג הבא", "Next display"); case .fill: L("התאמה או מילוי", "Fit or fill"); default: L("סצנה \(rawValue.dropFirst(5))", "Scene \(rawValue.dropFirst(5))")
            }
        }
        var standard: Combo {
            switch self {
            case .record: Combo(kVK_ANSI_R); case .pause: Combo(kVK_ANSI_P); case .zoom: Combo(kVK_ANSI_Z); case .cameraFull: Combo(kVK_ANSI_C)
            case .cameraOnOff: Combo(kVK_ANSI_V); case .nextDisplay: Combo(kVK_ANSI_D); case .fill: Combo(kVK_ANSI_F)
            default: Combo([kVK_ANSI_1, kVK_ANSI_2, kVK_ANSI_3, kVK_ANSI_4][Int(rawValue.dropFirst(5))! - 1])
            }
        }
        @MainActor func run() {
            let m = Model.shared
            switch self {
            case .record: m.toggleRecord(); case .pause: m.togglePause(); case .zoom: m.zoomOn.toggle(); case .cameraFull: m.toggleCamera()
            case .cameraOnOff: m.cameraOff.toggle(); case .nextDisplay: m.nextDisplay(); case .fill: m.fill.toggle()
            default: m.select(slot: Int(rawValue.dropFirst(5))! - 1)
            }
        }
    }
    /// Only what the user changed; a missing entry is the standard key, an empty list is "no key".
    @Published private var custom: [String: [Combo]] = Model.saved("shortcuts", [:]) { didSet { UserDefaults.standard.set(try? JSONEncoder().encode(custom), forKey: "shortcuts") } }
    @Published var waiting: Action?
    @Published var note = ""
    private var refs: [EventHotKeyRef] = []
    private var monitor: Any?

    func combo(_ a: Action) -> Combo? { custom[a.rawValue].map(\.first) ?? a.standard }
    func label(_ a: Action) -> String { combo(a)?.label ?? L("ללא", "None") }
    var changed: Bool { !custom.isEmpty }

    func install() {
        var spec = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        InstallEventHandler(GetApplicationEventTarget(), { _, e, _ in
            var id = EventHotKeyID()
            GetEventParameter(e, EventParamName(kEventParamDirectObject), EventParamType(typeEventHotKeyID), nil, MemoryLayout<EventHotKeyID>.size, nil, &id)
            let n = Int(id.id)
            MainActor.assumeIsolated { if Action.allCases.indices.contains(n) { Action.allCases[n].run() } }
            return noErr
        }, 1, &spec, nil, nil)
        register()
    }
    private func register() {
        refs.forEach { UnregisterEventHotKey($0) }; refs = []
        guard waiting == nil else { return }
        for (i, a) in Action.allCases.enumerated() {
            guard let c = combo(a) else { continue }
            var ref: EventHotKeyRef?
            let st = RegisterEventHotKey(UInt32(c.key), UInt32(c.mods), EventHotKeyID(signature: 0x53545244, id: UInt32(i)), GetApplicationEventTarget(), 0, &ref)
            if st == noErr, let ref { refs.append(ref) } else { note = L("הקיצור \(c.label) תפוס על ידי תוכנה אחרת", "\(c.label) is taken by another app") }
        }
    }

    /// Waits for the next key press. Esc cancels, ⌫ alone removes the key.
    func listen(_ a: Action) {
        if waiting != nil { finish() }
        waiting = a; note = ""; register()
        monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { e in MainActor.assumeIsolated { Shortcuts.shared.take(e) }; return nil }
    }
    private func take(_ e: NSEvent) {
        guard let a = waiting else { return }
        let c = Combo(e)
        if c.key == kVK_Escape, c.mods == 0 { finish(); return }
        if c.key == kVK_Delete, c.mods == 0 { custom[a.rawValue] = []; finish(); return }
        guard c.allowed else { note = L("צריך לשלב עם ⌃ או ⌥ או ⌘, או לבחור מקש F", "Add ⌃, ⌥ or ⌘, or choose an F key"); return }
        if let other = Action.allCases.first(where: { $0 != a && combo($0) == c }) { note = L("הקיצור \(c.label) כבר משמש ל\(other.label)", "\(c.label) is already used for \(other.label)"); return }
        if c == a.standard { custom[a.rawValue] = nil } else { custom[a.rawValue] = [c] }
        note = ""; finish()
    }
    func finish() {
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil; waiting = nil; register()
    }
    func reset() { custom = [:]; note = ""; finish() }
}
