// Studio Recorder. Created by Nikolas Smirnov.
// Copyright © 2026 Nikolas Smirnov.
// License: GNU GPL version 3 (LICENSE), with additional terms under section 7 (NOTICE.md). No warranty.

import AppKit
import SwiftUI

/// Where recordings are saved, and which one was the last.
enum Store {
    static let standard = FileManager.default.urls(for: .moviesDirectory, in: .userDomainMask)[0].appendingPathComponent("Studio Recorder")

    static func usable(_ u: URL) -> Bool {
        var dir: ObjCBool = false
        return FileManager.default.fileExists(atPath: u.path, isDirectory: &dir) && dir.boolValue && FileManager.default.isWritableFile(atPath: u.path)
    }
    /// The chosen folder. When it is gone, such as a disk that was unplugged, a recording is not lost: it goes to the standard folder.
    static func target(_ chosen: URL?, standard: URL = standard) -> (folder: URL, missing: Bool) {
        guard let chosen else { return (standard, false) }
        return usable(chosen) ? (chosen, false) : (standard, true)
    }
    /// The last recording if it still exists, otherwise the newest one in the folder. Videos with burned captions do not count.
    static func last(_ saved: URL?, in folder: URL) -> URL? {
        if let saved, FileManager.default.fileExists(atPath: saved.path) { return saved }
        let names = (try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []
        return names.filter { $0.wholeMatch(of: /\d{4}-\d\d-\d\d \d\d\.\d\d\.\d\d\.(mp4|mov)/) != nil }.max().map { folder.appendingPathComponent($0) }
    }
}

extension Model {
    func findLast() { let f = Store.last(UserDefaults.standard.string(forKey: "lastFile").map { URL(fileURLWithPath: $0) }, in: Store.target(folder).folder); if f != lastFile { lastFile = f } }

    /// Shows the last recording in Finder, or the folder when there is none.
    func revealLast() {
        findLast()
        if let f = lastFile { NSWorkspace.shared.activateFileViewerSelecting([f]); return }
        let d = Store.target(folder).folder
        try? FileManager.default.createDirectory(at: d, withIntermediateDirectories: true)
        NSWorkspace.shared.open(d)
    }
    func chooseFolder() {
        let p = NSOpenPanel()
        p.canChooseDirectories = true; p.canChooseFiles = false; p.canCreateDirectories = true
        p.prompt = L("בחירה", "Choose"); p.message = L("לאן לשמור את ההקלטות?", "Where should recordings be saved?"); p.directoryURL = Store.target(folder).folder
        guard p.runModal() == .OK, let u = p.url else { return }
        if Store.usable(u) { folder = u; folderNote = "" } else { folderNote = L("אי אפשר לשמור בתיקייה הזאת. התיקייה הקודמת נשארה.", "This folder cannot be saved to. The previous folder is still used.") }
    }
}

struct FolderPicker: View {
    @ObservedObject var m = Model.shared
    var body: some View {
        let shown = m.folder ?? Store.standard
        HStack(spacing: 8) {
            Image(systemName: "folder.fill").foregroundStyle(Ink.glow)
            Text(verbatim: (shown.path as NSString).abbreviatingWithTildeInPath).lineLimit(1).truncationMode(.middle).environment(\.layoutDirection, .leftToRight).help(shown.path)
            Spacer(minLength: 0)
        }.font(.system(size: 12.5)).padding(.horizontal, 11).frame(height: 34).background(Color.black.opacity(0.35), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        HStack(spacing: 8) {
            Button(L("בחירת תיקייה…", "Choose folder…")) { m.chooseFolder() }.buttonStyle(Pill())
            if m.folder != nil { Button(L("חזרה לתיקייה הרגילה", "Use standard folder")) { m.folder = nil; m.folderNote = "" }.buttonStyle(Pill()) }
        }
        let note = !m.folderNote.isEmpty ? m.folderNote : Store.target(m.folder).missing ? L("התיקייה לא זמינה כרגע. עד שתחזור, ההקלטות יישמרו בתיקייה הרגילה.", "The folder is not available right now. Until it is back, recordings are saved in the standard folder.") : ""
        if !note.isEmpty { Text(note).font(.system(size: 11.5)).foregroundStyle(Ink.coral) }
    }
}
