import Foundation

/// Transcript files of a lecture: the same formats as the Android app.
enum Transcript {
    static func readSegments(_ dir: URL) -> [Segment] {
        guard let text = try? String(contentsOf: dir.appendingPathComponent(LectureStore.segmentsFile), encoding: .utf8) else { return [] }
        let decoder = JSONDecoder()
        // A truncated last line (crash while writing) is ignored.
        return text.split(separator: "\n").compactMap { try? decoder.decode(Segment.self, from: Data($0.utf8)) }
    }

    static func writeSegments(_ dir: URL, _ segments: [Segment]) {
        let encoder = JSONEncoder()
        let lines = segments.compactMap { try? encoder.encode($0) }.map { String(decoding: $0, as: UTF8.self) + "\n" }
        try? lines.joined().write(to: dir.appendingPathComponent(LectureStore.segmentsFile), atomically: true, encoding: .utf8)
    }

    // ---- User corrections: correzioni.json = { "<key>": "corrected text" } ----

    static func readEdits(_ dir: URL) -> [Int64: String] {
        guard let data = try? Data(contentsOf: dir.appendingPathComponent(LectureStore.editsFile)),
              let map = try? JSONDecoder().decode([String: String].self, from: data) else { return [:] }
        return Dictionary(uniqueKeysWithValues: map.compactMap { k, v in Int64(k).map { ($0, v) } })
    }

    static func writeEdits(_ dir: URL, _ edits: [Int64: String]) {
        let map = Dictionary(uniqueKeysWithValues: edits.map { (String($0.key), $0.value) })
        if let data = try? JSONEncoder().encode(map) {
            try? data.write(to: dir.appendingPathComponent(LectureStore.editsFile), options: .atomic)
        }
    }

    /// Groups chunks into paragraphs: a new paragraph starts after a long pause
    /// or when the paragraph exceeds about a minute and a half.
    static func paragraphs(_ segments: [Segment], edits: [Int64: String] = [:]) -> [Paragraph] {
        var out: [Paragraph] = []
        var group: [Segment] = []
        func close() {
            guard let first = group.first, let last = group.last else { return }
            out.append(Paragraph(
                key: first.s, startMs: first.startMs, endMs: last.endMs,
                original: group.map { $0.t.trimmingCharacters(in: .whitespaces) }.joined(separator: " "),
                segments: group, edited: edits[first.s]
            ))
            group = []
        }
        for s in segments where !s.t.trimmingCharacters(in: .whitespaces).isEmpty {
            if let first = group.first, let last = group.last,
               s.startMs - last.endMs > 4000 || s.startMs - first.startMs > 90_000 { close() }
            group.append(s)
        }
        close()
        return out
    }

    static func toTxt(title: String, _ ps: [Paragraph]) -> String {
        title + "\n\n" + ps.map { "[\(clock($0.startMs))] \($0.text)\n\n" }.joined()
    }

    /// Plain text without timestamps, handy for pasting into a note or document.
    static func plainText(title: String, _ ps: [Paragraph]) -> String {
        title + "\n\n" + ps.map(\.text).joined(separator: "\n\n")
    }

    /// One subtitle per chunk; a hand-edited paragraph becomes a single subtitle.
    static func toSrt(_ ps: [Paragraph]) -> String {
        var out = ""
        var i = 1
        func entry(_ a: Int64, _ b: Int64, _ t: String) {
            out += "\(i)\n\(srtTime(a)) --> \(srtTime(b))\n\(t.trimmingCharacters(in: .whitespacesAndNewlines))\n\n"
            i += 1
        }
        for p in ps {
            if let e = p.edited { entry(p.startMs, p.endMs, e) }
            else { for s in p.segments where !s.t.isEmpty { entry(s.startMs, s.endMs, s.t) } }
        }
        return out
    }

    private static func srtTime(_ ms: Int64) -> String {
        String(format: "%02d:%02d:%02d,%03d", ms / 3_600_000, ms / 60_000 % 60, ms / 1000 % 60, ms % 1000)
    }

    /// Replaces a whole word (or phrase) in all paragraphs. Returns the number of replacements.
    static func replaceAll(_ ps: [Paragraph], find: String, with replacement: String, edits: inout [Int64: String]) -> Int {
        guard let re = wordRegex(find) else { return 0 }
        var count = 0
        for p in ps {
            let range = NSRange(p.text.startIndex..., in: p.text)
            let n = re.numberOfMatches(in: p.text, range: range)
            if n == 0 { continue }
            count += n
            edits[p.key] = re.stringByReplacingMatches(
                in: p.text, range: range,
                withTemplate: NSRegularExpression.escapedTemplate(for: replacement.trimmingCharacters(in: .whitespaces)))
        }
        return count
    }

    static func countMatches(_ ps: [Paragraph], find: String) -> Int {
        guard let re = wordRegex(find) else { return 0 }
        return ps.reduce(0) { $0 + re.numberOfMatches(in: $1.text, range: NSRange($1.text.startIndex..., in: $1.text)) }
    }

    // Whole words only: "Arren" must not touch "Warren".
    private static func wordRegex(_ find: String) -> NSRegularExpression? {
        let f = find.trimmingCharacters(in: .whitespaces)
        if f.isEmpty { return nil }
        return try? NSRegularExpression(pattern: "(?<![\\p{L}\\p{N}])" + NSRegularExpression.escapedPattern(for: f) + "(?![\\p{L}\\p{N}])")
    }
}
