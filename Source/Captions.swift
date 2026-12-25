// Studio Recorder. Created by Nikolas Smirnov.
// Copyright © 2026 Nikolas Smirnov.
// License: GNU GPL version 3 (LICENSE), with additional terms under section 7 (NOTICE.md). No warranty.

import AVFoundation
import CoreImage

struct Word: Equatable { var start: Double, end: Double, text: String, aligned = false }
struct Cue: Equatable { var start: Double, end: Double, text: String }

struct CaptionError: LocalizedError { let errorDescription: String?; init(_ s: String) { errorDescription = s } }

/// Captions made on this Mac with whisper.cpp. Nothing is sent anywhere.
/// Speech is cut at pauses, each part gets its own language, Hebrew goes to the ivrit-ai model and English to Whisper large-v3.
enum Captions {
    enum Mode: String, CaseIterable { case auto, he, en }
    typealias Progress = @Sendable (Double, String) -> Void

    struct Tools { let cli: URL, vad: URL, vadModel: URL, he: URL, en: URL, align: Align?, ffmpeg: URL? }
    /// The aligner from the Hebrew subtitle workflow (wav2vec2, Apache-2.0). Without it captions keep Whisper's own times.
    struct Align { let python: URL, script: URL }
    static func tools() throws -> Tools {
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        func find(_ what: String, _ paths: [String]) throws -> URL {
            guard let p = paths.first(where: { FileManager.default.fileExists(atPath: $0) }) else { throw CaptionError(L("חסר רכיב לכתוביות: \(what)", "A part needed for captions is missing: \(what)")) }
            return URL(fileURLWithPath: p)
        }
        let bins = ["/opt/homebrew/bin/", "/usr/local/bin/"], m = home + "/models/whisper/"
        return Tools(cli: try find("whisper-cli", bins.map { $0 + "whisper-cli" }),
                     vad: try find("whisper-vad-speech-segments", bins.map { $0 + "whisper-vad-speech-segments" }),
                     vadModel: try find("ggml-silero-v6.2.0.bin", [m + "ggml-silero-v6.2.0.bin"]),
                     he: try find("ivrit-large-v3.bin", [m + "ivrit-large-v3.bin"]),
                     en: try find("ggml-large-v3.bin", [m + "ggml-large-v3.bin", home + "/.cache/hyperframes/whisper/models/ggml-large-v3.bin"]),
                     align: aligner(home + "/.claude/skills/hebrew-subtitles/scripts/"),
                     ffmpeg: try? find("ffmpeg", bins.map { $0 + "ffmpeg" }))
    }

    private static func aligner(_ d: String) -> Align? {
        let need = [d + ".venv/bin/python", d + "align_ctc.py", d + "models/wav2vec2-large-xlsr-53-hebrew/vocab.json"]
        return need.allSatisfy { FileManager.default.fileExists(atPath: $0) } ? Align(python: URL(fileURLWithPath: need[0]), script: URL(fileURLWithPath: need[1])) : nil
    }

    // MARK: speech to words

    /// Writes an SRT next to the video and returns it. An existing SRT is kept under a dated name.
    static func make(_ video: URL, mode: Mode, progress: @escaping Progress) async throws -> URL {
        let t = try tools()
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("captions-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        progress(0.02, L("מחלץ סאונד", "Extracting audio"))
        let pcm = try await samples(video)
        let wav = dir.appendingPathComponent("all.wav")
        try writeWav(pcm[...], to: wav)
        progress(0.05, L("מאתר דיבור", "Finding speech"))
        let speech = parseSpeech(try await run(t.vad, ["-vm", t.vadModel.path, "-f", wav.path])).filter { a, b in
            // Whisper invents words such as "תודה רבה" in complete silence.
            pcm[min(pcm.count, Int(a * 16000))..<min(pcm.count, Int(b * 16000))].contains { abs(Int($0)) > 40 }
        }
        guard !speech.isEmpty else { throw CaptionError(L("לא נמצא דיבור בהקלטה", "No speech was found in the recording")) }

        var parts = join(speech.map { (a, b) in Part(start: a, end: b, lang: mode == .en ? "en" : "he") }, gap: 0.45)
        func cut(_ p: Part, _ name: String) throws -> URL {
            let a = max(0, Int((p.start - 0.1) * 16000)), b = min(pcm.count, Int((p.end + 0.2) * 16000))
            let u = dir.appendingPathComponent(name); try writeWav(pcm[min(a, b)..<b], to: u); return u
        }
        if mode == .auto {
            progress(0.1, L("מזהה שפה", "Detecting the language"))
            var found: [(String, Double)] = []
            for chunk in stride(from: 0, to: parts.count, by: 100) {
                let files = try (chunk..<min(chunk + 100, parts.count)).map { try cut(parts[$0], "d\($0).wav") }
                let out = try await run(t.cli, ["-m", t.en.path, "-l", "auto", "-dl"] + files.flatMap { ["-f", $0.path] })
                for m in out.matches(of: /auto-detected language: (\w+) \(p = ([0-9.]+)\)/) { found.append((String(m.1), Double(m.2) ?? 0)) }
            }
            guard found.count == parts.count else { throw CaptionError(L("זיהוי השפה נכשל. אפשר לבחור שפה ידנית.", "Could not detect the language. You can choose it yourself.")) }
            // A short or unclear part takes the language spoken around it.
            var last = found.first { ($0.0 == "he" || $0.0 == "en") && $0.1 > 0.6 }?.0 ?? "he"
            for i in parts.indices {
                let (l, p) = found[i]
                if (l == "he" || l == "en") && p > (parts[i].end - parts[i].start < 4 ? 0.9 : 0.6) { last = l }
                parts[i].lang = last
            }
            // A few quiet Hebrew words are easily taken for English. A short English part is heard in both languages.
            // Measured: about 0.5 for Hebrew taken for English, 0.78 and up for real English. The Hebrew model is sure of itself on both.
            let doubt = parts.indices.filter { parts[$0].lang == "en" && parts[$0].end - parts[$0].start < 6 }
            if !doubt.isEmpty {
                progress(0.13, L("בודק קטעים קצרים בשתי השפות", "Checking short parts in both languages"))
                let files = try doubt.map { try cut(parts[$0], "q\($0).wav").path }
                var sure: [String: [Double]] = [:]
                for (lang, model) in [("he", t.he), ("en", t.en)] {
                    for g in stride(from: 0, to: doubt.count, by: 50) {
                        let n = g..<min(g + 50, doubt.count)
                        _ = try await run(t.cli, ["-m", model.path, "-l", lang, "-ojf", "-np"] + n.flatMap { ["-f", files[$0], "-of", dir.appendingPathComponent("q\(lang)\($0)").path] })
                    }
                    sure[lang] = try doubt.indices.map { certainty(try Data(contentsOf: dir.appendingPathComponent("q\(lang)\($0).json"))) }
                }
                for (k, i) in doubt.enumerated() where sure["en"]![k] < 0.65 && sure["he"]![k] > sure["en"]![k] { parts[i].lang = "he" }
            }
        }
        // Longer parts give the model more context and run faster.
        parts = join(parts, gap: 4, longest: 28)
        var words: [Word] = []
        for lang in ["he", "en"] {
            let mine = parts.indices.filter { parts[$0].lang == lang }
            for g in stride(from: 0, to: mine.count, by: 8) {
                let group = mine[g..<min(g + 8, mine.count)]
                progress(0.15 + 0.8 * Double(words.isEmpty ? 0 : group.first!) / Double(parts.count), L("מתמלל \(lang == "he" ? "עברית" : "אנגלית")", "Transcribing \(lang == "he" ? "Hebrew" : "English")"))
                var args = ["-m", (lang == "he" ? t.he : t.en).path, "-l", lang, "-ojf", "-np"]
                for i in group { args += ["-f", try cut(parts[i], "p\(i).wav").path, "-of", dir.appendingPathComponent("p\(i)").path] }
                _ = try await run(t.cli, args)
                for i in group {
                    let json = try Data(contentsOf: dir.appendingPathComponent("p\(i).json"))
                    let off = max(0, parts[i].start - 0.1)
                    words += parse(json).map { Word(start: $0.start + off, end: min($0.end + off, parts[i].end + 0.2), text: $0.text) }
                }
            }
        }
        words.sort { $0.start < $1.start }
        words = snap(words, to: speech)
        if let al = t.align, words.contains(where: { CaptionArt.isHebrew($0.text) }) {
            progress(0.96, L("מיישר את הזמנים לקול", "Aligning the times to the voice"))
            do { words = try await align(words, wav: wav, dir: dir, al) } catch { try Task.checkCancellation(); progress(0.97, L("היישור לקול נכשל, הזמנים מהתמלול", "Could not align to the voice; using the transcription times")) }
        }
        let list = cues(words, fps: await frameRate(video))
        guard !list.isEmpty else { throw CaptionError(L("לא זוהו מילים בהקלטה", "No words were recognized in the recording")) }
        let srt = video.deletingPathExtension().appendingPathExtension("srt")
        try keepOld(srt)
        try text(list).write(to: srt, atomically: true, encoding: .utf8)
        progress(1, L("הכתוביות מוכנות", "The captions are ready"))
        return srt
    }

    /// Hebrew words get the time at which they are really said. English words and anything that lands far away keep Whisper's time.
    static func align(_ w: [Word], wav: URL, dir: URL, _ a: Align) async throws -> [Word] {
        // The aligner reads sentences as "first-last<TAB>text"; a jump in the numbers tells it that other speech lies between.
        var lines: [[Int]] = [], at = 0
        for s in sentences(w) {
            let ids = Array(at..<(at + s.count)); at += s.count
            if ids.contains(where: { CaptionArt.isHebrew(w[$0].text) }) { lines.append(ids) }
        }
        let tsv = dir.appendingPathComponent("words.tsv"), txt = dir.appendingPathComponent("fixed.txt"), out = dir.appendingPathComponent("aligned.tsv")
        try w.enumerated().map { "\($0)\t\($1.start)\t\($1.end)\t\($1.text)" }.joined(separator: "\n").write(to: tsv, atomically: true, encoding: .utf8)
        try lines.map { l in "\(l[0])-\(l.last!)\t" + l.map { w[$0].text == "|" ? "-" : w[$0].text }.joined(separator: " ") }.joined(separator: "\n").write(to: txt, atomically: true, encoding: .utf8)
        _ = try await run(a.python, [a.script.path, wav.path, tsv.path, txt.path, out.path])
        return merge(w, lines, try String(contentsOf: out, encoding: .utf8))
    }
    static func merge(_ w: [Word], _ lines: [[Int]], _ tsv: String) -> [Word] {
        var o = w
        for row in tsv.split(separator: "\n") {
            let c = row.split(separator: "\t", omittingEmptySubsequences: false)
            guard c.count == 6, c[5] == "ctc" || c[5] == "prefix", let l = Int(c[0]), let m = Int(c[1]), lines.indices.contains(l), lines[l].indices.contains(m),
                  let s = Double(c[2]), let e = Double(c[3]) else { continue }
            let i = lines[l][m]
            if abs(s - w[i].start) < 2.5, e > s { o[i].start = s; o[i].end = e; o[i].aligned = true }
        }
        for i in o.indices.dropFirst() where o[i].start < o[i - 1].start { o[i].start = o[i - 1].start; o[i].end = max(o[i].end, o[i].start + 0.05) }
        return o
    }
    private static func frameRate(_ v: URL) async -> Double? {
        guard let t = try? await AVURLAsset(url: v).loadTracks(withMediaType: .video).first, let f = try? await t.load(.nominalFrameRate), f > 1 else { return nil }
        return [24, 25, 30, 50, 60].min { abs($0 - Double(f)) < abs($1 - Double(f)) }.flatMap { abs($0 - Double(f)) < 0.02 * $0 ? $0 : nil } ?? Double(f)
    }

    struct Part { var start: Double, end: Double, lang: String }
    static func join(_ p: [Part], gap: Double, longest: Double = .infinity) -> [Part] {
        p.reduce(into: []) { out, x in
            if let l = out.last, l.lang == x.lang, x.start - l.end < gap, x.end - l.start <= longest { out[out.count - 1].end = x.end } else { out.append(x) }
        }
    }

    static func parseSpeech(_ s: String) -> [(Double, Double)] {
        s.matches(of: /start = ([0-9.]+), end = ([0-9.]+)/).compactMap { m in   // hundredths of a second
            guard let a = Double(m.1), let b = Double(m.2), b > a else { return nil }; return (a / 100, b / 100)
        }
    }

    /// How sure Whisper was, on average over its tokens.
    static func certainty(_ json: Data) -> Double {
        guard let d = try? JSONSerialization.jsonObject(with: Data(String(decoding: json, as: UTF8.self).utf8)) as? [String: Any], let s = d["transcription"] as? [[String: Any]] else { return 0 }
        let p = s.flatMap { $0["tokens"] as? [[String: Any]] ?? [] }.filter { !(($0["text"] as? String)?.hasPrefix("[_") ?? true) }.compactMap { $0["p"] as? Double }
        return p.isEmpty ? 0 : p.reduce(0, +) / Double(p.count)
    }

    static func parse(_ json: Data) -> [Word] {
        // One letter can be split between two tokens, so the file may hold broken UTF-8; words are taken from the whole segment.
        guard let d = try? JSONSerialization.jsonObject(with: Data(String(decoding: json, as: UTF8.self).utf8)) as? [String: Any],
              let segs = d["transcription"] as? [[String: Any]] else { return [] }
        var out: [Word] = []
        for s in segs {
            let marks = CharacterSet(charactersIn: "\u{200E}\u{200F}\u{202A}\u{202B}\u{202C}\u{FEFF}")
            let line = String(String.UnicodeScalarView((s["text"] as? String ?? "").unicodeScalars.filter { !marks.contains($0) }))
            let ws = line.split(whereSeparator: \.isWhitespace).map(String.init)
            guard !ws.isEmpty, let o = s["offsets"] as? [String: Double] else { continue }
            if line.contains("[") || line.trimmingCharacters(in: .whitespaces).hasPrefix("(") { continue }   // sound notes such as [Music]
            let a = (o["from"] ?? 0) / 1000, b = (o["to"] ?? 0) / 1000
            var times: [(Double, Double)] = []
            for t in s["tokens"] as? [[String: Any]] ?? [] {
                guard let x = t["text"] as? String, !x.hasPrefix("[_"), let to = t["offsets"] as? [String: Double] else { continue }
                let f = (to["from"] ?? 0) / 1000, e = (to["to"] ?? 0) / 1000
                if x.hasPrefix(" ") || times.isEmpty { times.append((f, e)) } else { times[times.count - 1].1 = max(times[times.count - 1].1, e) }
            }
            if times.count != ws.count {   // share the time by length
                let n = Double(ws.reduce(0) { $0 + $1.count + 1 }); var at = a
                times = ws.map { w in let e = at + (b - a) * Double(w.count + 1) / n; defer { at = e }; return (at, e) }
            }
            for (w, t) in zip(ws, times) { out.append(Word(start: t.0, end: max(t.1, t.0 + 0.05), text: w)) }
        }
        return out
    }

    /// Whisper sometimes starts a word inside the silence before it. Speech detection knows better.
    static func snap(_ w: [Word], to speech: [(Double, Double)]) -> [Word] {
        w.map { x in
            guard !speech.contains(where: { (a, b) in x.start >= a - 0.05 && x.start < b }), let n = speech.first(where: { (a, _) in a > x.start }), n.0 < x.end + 0.6 else { return x }
            return Word(start: n.0, end: max(x.end, n.0 + 0.1), text: x.text)
        }
    }

    // MARK: words to captions

    // The rules agreed for Hebrew subtitles: one line of up to 42 letters, every sentence starts a new caption, no lone words,
    // fixed phrases and English terms stay whole, nothing hangs after a comma, no final period except where the speaker stops.
    static let maxChars = 42
    private static func set(_ s: String) -> Set<String> { Set(s.split(separator: " ").map(String.init)) }
    private static let before = set("כמו אבל ואז כי אז ולכן כדי שזה אלא ואני ואנחנו וגם או כש אם ש and but because so or when if which that")
    private static let clause = set("כמו אבל כי ולכן אלא but because")
    private static let notFirst = set("הזה הזאת האלה האלו שלנו שלי שלה שלו לנו לי כך כזה כזאת אותם אותו איתם עליהם עליו עליה בהם בו בה להם לו לה אותה")
    private static let notLast = set("את של על עם בין עד כדי לא זה או אם כמו לכל בכל כל איזה איזשהו ה מה אני הם אנחנו אז גם יותר שלא כש למשל דרך לכם לנו שהם שהן שהוא שהיא שאני שאנחנו שאתם the a an of to in on for with is and my your this")
    private static let together: Set<String> = ["עד כדי", "כדי כך", "כל מיני", "בכל מיני", "בזמן אמת", "לידי ביטוי", "בני אדם", "דרגות החופש", "בדרגות חופש", "הבעות הפנים", "הבעות פנים", "בינה מלאכותית", "טון דיבור", "בריאות הנפש", "מדעי המוח", "למדעי המחשב", "במדעי המוח"]

    private static func bare(_ w: Word) -> String { w.text.trimmingCharacters(in: CharacterSet(charactersIn: ",.?!")).lowercased() }
    private static func latin(_ w: Word) -> Bool { w.text.contains { $0.isASCII && $0.isLetter } }
    /// Two words of an English term inside Hebrew speech.
    private static func term(_ a: Word, _ b: Word, _ hebrew: Bool) -> Bool { hebrew && latin(a) && latin(b) }

    static func sentences(_ words: [Word]) -> [[Word]] {
        var out: [[Word]] = [], cur: [Word] = []
        for (i, w) in words.enumerated() {
            cur.append(w)
            let gap = i + 1 < words.count ? words[i + 1].start - w.end : 99, ended = w.text.last.map { ".?!…".contains($0) } ?? false
            // A pause inside a sentence starts a new caption, but not when it would leave one word alone.
            let lone = cur.count == 1 && !w.text.hasSuffix(",") && gap < 3
            if ended || (gap > 1.2 && !lone) { out.append(cur); cur = [] }
        }
        if !cur.isEmpty { out.append(cur) }
        return out
    }

    static func cues(_ words: [Word], fps: Double? = nil) -> [Cue] {
        var groups: [(w: [Word], last: Bool)] = []
        for s in sentences(words) {
            var pieces = [s]
            // "טוב, | שלום לכולם": an opening word with a comma and a pause may stand alone.
            if s.count > 1, s[0].text.hasSuffix(","), s[1].start - s[0].end >= 0.8 { pieces = [[s[0]], Array(s.dropFirst())] }
            var c = pieces.flatMap(split)
            if c.count > 1 { c = c.flatMap(refine) }
            groups += c.enumerated().map { ($1, $0 == c.count - 1) }
        }
        // A caption shown for less than half a second cannot be read, so it shares the line of its neighbour.
        func shown(_ i: Int) -> Double { min(i + 1 < groups.count ? groups[i + 1].w[0].start : .infinity, max(groups[i].w.last!.end + 0.25, groups[i].w[0].start + 0.9)) - groups[i].w[0].start }
        func fits(_ i: Int) -> Bool { i >= 0 && i + 1 < groups.count && groups[i + 1].w[0].start - groups[i].w.last!.end < 0.5 && len((groups[i].w + groups[i + 1].w)[...]) <= maxChars }
        var i = 0
        while i < groups.count {
            guard shown(i) < 0.5, let k = [i, i - 1].first(where: fits) else { i += 1; continue }
            groups[k] = (groups[k].w + groups[k + 1].w, groups[k + 1].last); groups.remove(at: k + 1); i = k
        }
        var out: [Cue] = groups.enumerated().map { i, g in
            var s = g.w.map(\.text).joined(separator: " ")
            let next = i + 1 < groups.count ? groups[i + 1].w[0].start : .infinity
            let stops = g.last && next - g.w.last!.end >= 2
            if s.hasSuffix("."), !s.hasSuffix("..."), !stops { s.removeLast() }
            if g.last { while s.hasSuffix(",") { s.removeLast() } }
            return Cue(start: max(0, g.w[0].start - (g.w[0].aligned ? 0.1 : 0.05)), end: max(g.w.last!.end + 0.25, g.w[0].start + 0.9), text: s)
        }.filter { !$0.text.isEmpty }
        func frame(_ t: Double) -> Double { fps.map { (t * $0 + 0.01).rounded() / $0 } ?? t }
        for i in out.indices { out[i].start = frame(out[i].start); out[i].end = frame(out[i].end) }
        for i in out.indices.dropLast() { out[i].end = min(out[i].end, out[i + 1].start) }
        return out.filter { $0.end > $0.start }
    }

    private static func len(_ w: ArraySlice<Word>) -> Int { w.reduce(-1) { $0 + $1.text.count + 1 } }
    private static func split(_ w: [Word]) -> [[Word]] {
        if w.count < 4 || (len(w[...]) <= maxChars && w.last!.end - w[0].start <= 8) { return [w] }
        let hebrew = w.contains { CaptionArt.isHebrew($0.text) }
        var best = 2, top = -Double.infinity
        for k in 2...(w.count - 2) {
            let l = len(w[..<k]), r = len(w[k...]), a = w[k - 1], b = w[k], comma = a.text.hasSuffix(",")
            var s = -Double(abs(l - r)) / 10 + min(b.start - a.end, 1) * 8
            if comma { s += 6 }
            if before.contains(b.text.lowercased()) { s += 3 }
            if together.contains(bare(a) + " " + bare(b)) { s -= 12 }
            if term(a, b, hebrew) { s -= 15 }
            if notFirst.contains(bare(b)) { s -= 10 }
            if notLast.contains(bare(a)), !comma { s -= 12 }
            if max(l, r) > maxChars { s -= 2 }
            if min(k, w.count - k) <= 2 { s -= 9 }
            if w[k - 2].text.hasSuffix(",") { s -= 8 }   // one word left hanging after a comma
            if Double(max(l, r)) > Double(maxChars) * 1.3 { s -= 5 }
            if s > top { top = s; best = k }
        }
        return split(Array(w[..<best])) + split(Array(w[best...]))
    }

    /// In a sentence of several captions: a comma before a new clause, or a clear pause without a comma, also starts a new one.
    private static func refine(_ c: [Word]) -> [[Word]] {
        guard c.count > 3 else { return [c] }
        let hebrew = c.contains { CaptionArt.isHebrew($0.text) }
        var best: Int?, top = 0.0
        for k in 2...(c.count - 2) {
            let a = c[k - 1], b = c[k], comma = a.text.hasSuffix(","), gap = b.start - a.end
            if comma, clause.contains(b.text.lowercased()) { return [Array(c[..<k])] + refine(Array(c[k...])) }
            if k >= 3, gap >= 0.7, gap > top, a.end - c[0].start >= 0.7, c.last!.end - b.start >= 0.7, !comma, !notLast.contains(bare(a)), !notFirst.contains(bare(b)), bare(b) != "או",
               !together.contains(bare(a) + " " + bare(b)), !term(a, b, hebrew) { best = k; top = gap }
        }
        guard let k = best else { return [c] }
        return [Array(c[..<k])] + refine(Array(c[k...]))
    }

    /// An invisible first caption of one frame: DaVinci Resolve then places the file exactly at the start of the timeline.
    static let anchor = "\u{200B}"
    static func text(_ c: [Cue]) -> String {
        func t(_ s: Double) -> String { let m = Int((s * 1000).rounded()); return String(format: "%02d:%02d:%02d,%03d", m / 3_600_000, m / 60_000 % 60, m / 1000 % 60, m % 1000) }
        let first = (c.first?.start ?? 0) > 0.04 ? "0\n00:00:00,000 --> 00:00:00,040\n\(anchor)\n\n" : ""
        return first + c.enumerated().map { "\($0 + 1)\n\(t($1.start)) --> \(t($1.end))\n\($1.text)\n" }.joined(separator: "\n")
    }
    static func read(_ srt: String) -> [Cue] {
        srt.replacingOccurrences(of: "\r\n", with: "\n").components(separatedBy: "\n\n").compactMap { b in
            let l = b.split(separator: "\n").map(String.init)
            guard let i = l.firstIndex(where: { $0.contains("-->") }), let m = l[i].firstMatch(of: /(\d+):(\d+):(\d+)[,.](\d+) --> (\d+):(\d+):(\d+)[,.](\d+)/) else { return nil }
            func n(_ h: Substring, _ mm: Substring, _ s: Substring, _ ms: Substring) -> Double { Double(h)! * 3600 + Double(mm)! * 60 + Double(s)! + Double(ms)! / 1000 }
            let s = l[(i + 1)...].joined(separator: "\n")
            guard s.replacingOccurrences(of: anchor, with: "").contains(where: { !$0.isWhitespace }) else { return nil }
            return Cue(start: n(m.1, m.2, m.3, m.4), end: n(m.5, m.6, m.7, m.8), text: s)
        }
    }

    // MARK: burn in

    /// Makes a copy of the video with the SRT's captions drawn into the picture. The original is not changed.
    static func burn(_ video: URL, version: String = "", style: CaptionStyle = CaptionStyle(), progress: @escaping Progress) async throws -> URL {
        guard let s = try? String(contentsOf: srt(video, version), encoding: .utf8) else { throw CaptionError(L("אין עדיין קובץ כתוביות להקלטה הזו", "This recording has no captions file yet")) }
        let list = read(s), asset = AVURLAsset(url: video)
        nonisolated(unsafe) let cache = NSCache<NSString, CIImage>()   // placed for this frame size
        let comp = try await AVMutableVideoComposition.videoComposition(with: asset) { req in
            let now = req.compositionTime.seconds, size = req.renderSize
            guard let c = list.first(where: { now >= $0.start && now < $0.end }) else { req.finish(with: req.sourceImage, context: nil); return }
            var img = cache.object(forKey: c.text as NSString)
            if img == nil, let d = CaptionArt.draw(c.text, style, frame: size) {
                img = CIImage(cgImage: d.image).transformed(by: CGAffineTransform(translationX: d.origin.x, y: d.origin.y)); cache.setObject(img!, forKey: c.text as NSString)
            }
            req.finish(with: img?.composited(over: req.sourceImage).cropped(to: req.sourceImage.extent) ?? req.sourceImage, context: nil)
        }
        let label = version.isEmpty ? L("כתוביות", "captions") : L("כתוביות ב\(name(version))", "captions in \(name(version))")
        var out = video.deletingPathExtension().appendingPathExtension("\(label).mp4"), n = 2
        while FileManager.default.fileExists(atPath: out.path) { out = video.deletingPathExtension().appendingPathExtension("\(label) \(n).mp4"); n += 1 }
        guard let ex = AVAssetExportSession(asset: asset, presetName: AVAssetExportPresetHighestQuality) else { throw CaptionError(L("לא ניתן לייצא את הסרטון", "The video could not be exported")) }
        ex.videoComposition = comp
        let watch = Task { for await st in ex.states(updateInterval: 0.5) { if case .exporting(let p) = st { progress(p.fractionCompleted, L("צורב כתוביות", "Adding captions to the video")) } } }
        defer { watch.cancel() }
        do { try await ex.export(to: out, as: .mp4) } catch { try? FileManager.default.removeItem(at: out); throw error }   // no half video is left
        progress(1, L("הסרטון עם הכתוביות מוכן", "The video with captions is ready"))
        return out
    }

    // MARK: helpers

    /// Loudness for the timeline, 50 values a second, 0...1. Reads piece by piece, so long videos are fine.
    static let peakRate = 50.0
    static func peaks(_ url: URL) async -> [Float] {
        let asset = AVURLAsset(url: url)
        guard let track = try? await asset.loadTracks(withMediaType: .audio).first, let r = try? AVAssetReader(asset: asset) else { return [] }
        let o = AVAssetReaderTrackOutput(track: track, outputSettings: [AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: 8_000, AVNumberOfChannelsKey: 1,
            AVLinearPCMBitDepthKey: 16, AVLinearPCMIsFloatKey: false, AVLinearPCMIsBigEndianKey: false, AVLinearPCMIsNonInterleaved: false])
        r.add(o); r.startReading()
        var out: [Float] = [], top: Float = 0, n = 0
        while let sb = o.copyNextSampleBuffer() {
            if Task.isCancelled { r.cancelReading(); return [] }
            guard let b = sb.dataBuffer else { continue }
            var part = [Int16](repeating: 0, count: b.dataLength / 2)
            guard (try? part.withUnsafeMutableBytes { try b.copyDataBytes(to: $0) }) != nil else { continue }
            for v in part { top = max(top, abs(Float(v)) / 32768); n += 1; if n == 160 { out.append(top); top = 0; n = 0 } }
        }
        let m = max(out.max() ?? 1, 0.05)
        return out.map { ($0 / m).squareRoot() }
    }

    static func samples(_ url: URL) async throws -> [Int16] {
        let asset = AVURLAsset(url: url)
        guard let track = try await asset.loadTracks(withMediaType: .audio).first else { throw CaptionError(L("אין סאונד בקובץ", "The file has no audio")) }
        let r = try AVAssetReader(asset: asset)
        let o = AVAssetReaderTrackOutput(track: track, outputSettings: [AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: 16_000, AVNumberOfChannelsKey: 1,
            AVLinearPCMBitDepthKey: 16, AVLinearPCMIsFloatKey: false, AVLinearPCMIsBigEndianKey: false, AVLinearPCMIsNonInterleaved: false])
        r.add(o); r.startReading()
        var out: [Int16] = []
        while let sb = o.copyNextSampleBuffer() {
            guard let b = sb.dataBuffer else { continue }
            var part = [Int16](repeating: 0, count: b.dataLength / 2)
            try part.withUnsafeMutableBytes { try b.copyDataBytes(to: $0) }
            out += part
        }
        if r.status == .failed { throw r.error ?? CaptionError(L("קריאת הסאונד נכשלה", "The audio could not be read")) }
        return out
    }

    static func writeWav(_ s: ArraySlice<Int16>, to url: URL) throws {
        var d = Data()
        func u32(_ v: Int) { withUnsafeBytes(of: UInt32(v).littleEndian) { d.append(contentsOf: $0) } }
        func u16(_ v: Int) { withUnsafeBytes(of: UInt16(v).littleEndian) { d.append(contentsOf: $0) } }
        let n = s.count * 2
        d.append(contentsOf: "RIFF".utf8); u32(36 + n); d.append(contentsOf: "WAVEfmt ".utf8)
        u32(16); u16(1); u16(1); u32(16_000); u32(32_000); u16(2); u16(16)
        d.append(contentsOf: "data".utf8); u32(n)
        s.withUnsafeBytes { d.append(contentsOf: $0) }
        try d.write(to: url)
    }

    /// Runs a tool and returns everything it printed. Cancelling the task stops the tool.
    static func run(_ tool: URL, _ args: [String]) async throws -> String {
        let p = Process(), pipe = Pipe()
        p.executableURL = tool; p.arguments = args; p.standardOutput = pipe; p.standardError = pipe; p.standardInput = FileHandle.nullDevice
        p.environment = ProcessInfo.processInfo.environment.merging(["HF_HUB_OFFLINE": "1", "PYTHONDONTWRITEBYTECODE": "1"]) { $1 }   // local models only
        // Not waitUntilExit: called on another thread than run, it sometimes waited forever for a tool that had already ended.
        let ended = DispatchSemaphore(value: 0); p.terminationHandler = { _ in ended.signal() }
        return try await withTaskCancellationHandler {
            try Task.checkCancellation()
            try p.run()
            let data = await withCheckedContinuation { c in DispatchQueue.global().async { let d = pipe.fileHandleForReading.readDataToEndOfFile(); ended.wait(); c.resume(returning: d) } }
            try Task.checkCancellation()
            let s = String(decoding: data, as: UTF8.self)
            guard p.terminationStatus == 0 else { throw CaptionError(L("\(tool.lastPathComponent) נכשל: \(s.suffix(200))", "\(tool.lastPathComponent) failed: \(s.suffix(200))")) }
            return s
        } onCancel: { if p.isRunning { p.terminate() } }
    }
}
