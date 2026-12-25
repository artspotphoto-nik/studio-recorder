// Studio Recorder. Created by Nikolas Smirnov.
// Copyright © 2026 Nikolas Smirnov.
// License: GNU GPL version 3 (LICENSE), with additional terms under section 7 (NOTICE.md). No warranty.

import SwiftUI
import Translation

/// Translations are files of their own next to the video: clip.en.srt, clip.he.srt. The original clip.srt is only read.
/// Both ways of translating run on this Mac: Whisper turns Hebrew speech into English, Apple's translation turns text into text.
extension Captions {
    static func srt(_ video: URL, _ version: String) -> URL { video.deletingPathExtension().appendingPathExtension(version.isEmpty ? "srt" : version + ".srt") }
    static func name(_ version: String) -> String { version == "en" ? L("אנגלית", "English") : version == "he" ? L("עברית", "Hebrew") : L("מקור", "Original") }

    /// A file that is about to be replaced is kept under a dated name.
    static func keepOld(_ u: URL) throws {
        guard FileManager.default.fileExists(atPath: u.path) else { return }
        let f = DateFormatter(); f.locale = Locale(identifier: "en_US_POSIX"); f.dateFormat = "yyyy-MM-dd HH.mm.ss"
        try FileManager.default.moveItem(at: u, to: u.deletingPathExtension().appendingPathExtension(L("קודם \(f.string(from: Date())).srt", "previous \(f.string(from: Date())).srt")))
    }

    /// The original captions: those to translate, and those already in the wanted language, which stay as they are.
    static func source(_ video: URL, to lang: String) throws -> (work: [Cue], keep: [Cue]) {
        guard let s = try? String(contentsOf: srt(video, ""), encoding: .utf8) else { throw CaptionError(L("צריך קודם ליצור כתוביות, ואז לתרגם אותן", "Create captions first, and then translate them")) }
        let all = read(s).sorted { $0.start < $1.start }, work = all.filter { CaptionArt.isHebrew($0.text) == (lang == "en") && $0.text.contains(where: \.isLetter) }
        guard !work.isEmpty else { throw CaptionError(L("הכתוביות כבר ב\(name(lang)), אין מה לתרגם", "The captions are already in \(name(lang)), so there is nothing to translate")) }
        return (work, all.filter { !work.contains($0) })
    }

    static func write(_ made: [Cue], _ keep: [Cue], _ video: URL, _ lang: String) throws -> URL {
        guard !made.isEmpty else { throw CaptionError(L("התרגום יצא ריק", "The translation came out empty")) }
        var list = (made + keep).sorted { $0.start < $1.start }
        for i in list.indices.dropLast() where list[i].end > list[i + 1].start { list[i].end = max(list[i].start + 0.05, list[i + 1].start) }
        let u = srt(video, lang)
        try keepOld(u); try text(list).write(to: u, atomically: true, encoding: .utf8)
        return u
    }

    /// Hebrew speech to English captions with Whisper large-v3, listening to the recording again.
    static func translateSpeech(_ video: URL, progress: @escaping Progress) async throws -> URL {
        let t = try tools(), (work, keep) = try source(video, to: "en")
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("translate-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        progress(0.03, L("מחלץ סאונד", "Extracting audio"))
        let pcm = try await samples(video)
        // English captions in between end a part, so they are not heard twice.
        var parts: [Part] = []
        for c in work {
            if let l = parts.last, c.start - l.end < 4, c.end - l.start <= 28, !keep.contains(where: { $0.start >= l.end - 0.1 && $0.start < c.start }) { parts[parts.count - 1].end = c.end }
            else { parts.append(Part(start: c.start, end: c.end, lang: "he")) }
        }
        var words: [Word] = []
        for g in stride(from: 0, to: parts.count, by: 8) {
            let group = g..<min(g + 8, parts.count)
            progress(0.08 + 0.9 * Double(g) / Double(parts.count), L("מתרגם לאנגלית", "Translating to English"))
            var args = ["-m", t.en.path, "-l", "he", "-tr", "-ojf", "-np"]
            for i in group {
                let a = min(pcm.count, max(0, Int(parts[i].start * 16000))), b = min(pcm.count, max(a, Int(parts[i].end * 16000))), u = dir.appendingPathComponent("p\(i).wav")
                try writeWav(pcm[a..<b], to: u); args += ["-f", u.path, "-of", dir.appendingPathComponent("p\(i)").path]
            }
            _ = try await run(t.cli, args)
            for i in group {
                let end = parts[i].end - 0.2
                words += parse(try Data(contentsOf: dir.appendingPathComponent("p\(i).json"))).map { w in
                    let a = min(w.start + parts[i].start, end - 0.05); return Word(start: a, end: max(a + 0.05, min(w.end + parts[i].start, end)), text: w.text)
                }
            }
        }
        words.sort { $0.start < $1.start }
        let u = try write(cues(snap(words, to: work.map { ($0.start, $0.end) })), keep, video, "en")
        progress(1, L("התרגום מוכן", "The translation is ready")); return u
    }

    /// Captions that follow each other are translated together: half a sentence alone translates badly.
    static func groups(_ c: [Cue]) -> [Cue] {
        c.reduce(into: []) { out, x in
            if let l = out.last, x.start - l.end < 0.3, x.end - l.start <= 14, l.text.count + x.text.count < 180, let e = l.text.last, !".?!…".contains(e) {
                out[out.count - 1].end = x.end; out[out.count - 1].text += " " + x.text.replacingOccurrences(of: "\n", with: " ")
            } else { out.append(Cue(start: x.start, end: x.end, text: x.text.replacingOccurrences(of: "\n", with: " "))) }
        }
    }
    /// Puts translated text back on the time of its group, shared by the length of the words, and cuts it into captions.
    static func spread(_ groups: [Cue], _ texts: [String]) -> [Cue] {
        var words: [Word] = []
        for (g, t) in zip(groups, texts) {
            let w = t.split(whereSeparator: \.isWhitespace).map(String.init), n = Double(w.reduce(0) { $0 + $1.count + 1 })
            var at = g.start + 0.05; let k = max(0.1, g.end - 0.25 - at) / max(1, n)
            for x in w { let e = at + Double(x.count + 1) * k; words.append(Word(start: at, end: e, text: x)); at = e }
        }
        return cues(words)
    }
}

extension Model {
    /// `heard`: from the voice, with Whisper. Otherwise from the edited text, with Apple's translation, which needs its window (see `textTranslation`).
    func translate(to lang: String, heard: Bool) {
        guard let f = captionFile, !translating, captionTask == nil else { return }
        captionProgress = 0; captionResult = nil; captionStatus = L("מתחיל", "Starting")
        if !heard {
            do { _ = try Captions.source(f, to: lang) } catch { captionStatus = error.localizedDescription; return }
            captionStatus = L("מתרגם ל\(Captions.name(lang)). בפעם הראשונה macOS יבקש להפעיל Apple Intelligence או להוריד שפות.", "Translating to \(Captions.name(lang)). The first time, macOS will ask to turn on Apple Intelligence or download languages.")
            textTranslation = .init(source: .init(identifier: lang == "en" ? "he" : "en"), target: .init(identifier: lang)); return
        }
        let note: Captions.Progress = { p, s in Task { @MainActor in if Model.shared.captionTask != nil { Model.shared.captionProgress = p; Model.shared.captionStatus = s } } }
        captionTask = Task { await finish(lang) { try await Captions.translateSpeech(f, progress: note) } }
    }
    var translating: Bool { textTranslation != nil }

    /// Called by the window with a session that is valid only until this returns.
    func translateText(_ session: TranslationSession) async {
        guard let f = captionFile, let lang = textTranslation?.target?.languageCode?.identifier else { textTranslation = nil; return }
        let job = Task {
            await finish(lang) {
                let (work, keep) = try Captions.source(f, to: lang), g = Captions.groups(work)
                var out = [String](repeating: "", count: g.count), n = 0
                do { for try await r in session.translate(batch: g.enumerated().map { .init(sourceText: $1.text, clientIdentifier: "\($0)") }) {
                    try Task.checkCancellation()
                    if let i = r.clientIdentifier.flatMap(Int.init), out.indices.contains(i) { out[i] = r.targetText }
                    n += 1; captionProgress = Double(n) / Double(g.count); captionStatus = L("מתרגם ל\(Captions.name(lang))", "Translating to \(Captions.name(lang))")
                } } catch {
                    try Task.checkCancellation()
                    // Apple translates Hebrew only with Apple Intelligence on; its own error just says "cancelled".
                    let he = Locale.Language(identifier: "he"), en = Locale.Language(identifier: "en")
                    guard await LanguageAvailability().status(from: lang == "en" ? he : en, to: lang == "en" ? en : he) == .installed else {
                        throw CaptionError(L("תרגום מתוך טקסט צריך את Apple Intelligence, והוא עוד לא מוכן במק הזה. מפעילים אותו בהגדרות המערכת.", "Translating from text needs Apple Intelligence, which is not ready on this Mac yet. Turn it on in System Settings."))
                    }
                    throw error
                }
                try Task.checkCancellation()
                guard !out.contains("") else { throw CaptionError(L("חלק מהכתוביות לא תורגמו. אפשר לנסות שוב.", "Some captions were not translated. You can try again.")) }
                return try Captions.write(Captions.spread(g, out), keep, f, lang)
            }
        }
        captionTask = job; await job.value; textTranslation = nil
    }

    private func finish(_ lang: String, _ work: () async throws -> URL) async {
        do {
            let u = try await work()
            captionResult = u; captionStatus = L("מוכן: \(u.lastPathComponent)", "Ready: \(u.lastPathComponent)"); captionProgress = 1; madeVersion = lang; captionsMade += 1
        } catch is CancellationError { captionStatus = L("בוטל", "Canceled") } catch { captionStatus = L("התרגום לא הושלם: \(error.localizedDescription)", "The translation did not finish: \(error.localizedDescription)") }
        captionTask = nil
    }
}

struct TranslateMenu: View {
    @ObservedObject var m = Model.shared
    var body: some View {
        Menu(L("תרגום", "Translate")) {
            Section(L("לאנגלית", "To English")) {
                Button(L("מתוך הקול בהקלטה", "From the voice in the recording")) { go("en", true) }
                Button(L("מתוך הטקסט שערכת, עם Apple Intelligence", "From your edited text, with Apple Intelligence")) { go("en", false) }
            }
            Section(L("לעברית", "To Hebrew")) { Button(L("מתוך הטקסט באנגלית, עם Apple Intelligence", "From the English text, with Apple Intelligence")) { go("he", false) } }
        }.menuStyle(.button).buttonStyle(Pill()).fixedSize()
    }
    private func go(_ l: String, _ heard: Bool) { Editor.shared.save(); m.translate(to: l, heard: heard) }
}

/// Original and translations of the same video. Shown once there is a translation.
struct VersionPicker: View {
    @ObservedObject var e = Editor.shared
    var body: some View {
        if e.versions.count > 1 {
            HStack(spacing: 8) {
                Text(L("שפת הכתוביות", "Caption language")).font(.system(size: 12.5)).foregroundStyle(Ink.soft)
                ForEach(e.versions, id: \.self) { v in Button(Captions.name(v)) { e.show(v) }.buttonStyle(Pill(kind: v == e.version ? .on : .plain)) }
                Spacer()
            }
        }
    }
}
