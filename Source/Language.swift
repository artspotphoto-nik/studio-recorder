// Studio Recorder. Created by Nikolas Smirnov.
// Copyright © 2026 Nikolas Smirnov.
// License: GNU GPL version 3 (LICENSE), with additional terms under section 7 (NOTICE.md). No warranty.

import SwiftUI

/// The language of the app itself: Hebrew runs right to left, English left to right.
enum Lang: String, CaseIterable {
    case he, en
    nonisolated(unsafe) static var now: Lang = {
        let d = UserDefaults.standard
        if let l = d.string(forKey: "language").flatMap(Lang.init) { return l }
        // Whoever already used a version that was only in Hebrew stays with it ("wide04" is written by every version since 0.4).
        let l: Lang = d.bool(forKey: "wide04") || Locale.preferredLanguages.first?.hasPrefix("he") == true ? .he : .en
        d.set(l.rawValue, forKey: "language"); return l
    }()
    var direction: LayoutDirection { self == .he ? .rightToLeft : .leftToRight }
}

/// Both languages stand side by side in the code, so one cannot be changed without seeing the other.
func L(_ he: String, _ en: String) -> String { Lang.now == .he ? he : en }

extension [SceneModel] {
    /// The names the app gave by itself follow the language; anything the user wrote stays.
    func renamed(from old: Lang, to new: Lang) -> [SceneModel] {
        let pairs = [("מסך ואני", "Screen + me"), ("מסך בלבד", "Screen only"), ("רק אני", "Only me"), ("פתיחה", "Opening"), ("מתחילים עוד רגע", "Starting soon")]
            + (1...SceneModel.limit).map { ("סצנה \($0)", "Scene \($0)") }
        func change(_ t: String) -> String { pairs.first { (old == .he ? $0.0 : $0.1) == t }.map { new == .he ? $0.0 : $0.1 } ?? t }
        return map { var s = $0; s.name = change(s.name); s.title = change(s.title); return s }
    }
}
