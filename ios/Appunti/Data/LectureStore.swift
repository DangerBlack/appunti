import Foundation

/// Lecture store, as on Android: one private folder per lecture (Application Support/lezioni/<id>/)
/// with meta.json, segments.jsonl (chunked transcript) and corrections.
///
/// The audio (the only copy) and copies of the texts live in Documents/<folder>/, which the
/// Files app shows under "On My iPhone › Appunti". Each lecture has its own folder (stored in
/// meta.json), so two lectures with the same title never share files.
final class LectureStore: ObservableObject {
    static let shared = LectureStore()

    static let metaFile = "meta.json"
    static let segmentsFile = "segments.jsonl"
    static let txtFile = "trascrizione.txt"
    static let srtFile = "trascrizione.srt"
    static let editsFile = "correzioni.json"
    static let recordingFile = "registrazione.aac"

    @Published private(set) var lectures: [Lecture] = []

    let root: URL
    let documents: URL
    private let lock = NSRecursiveLock()
    private let fm = FileManager.default

    private init() {
        let support = fm.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        root = support.appendingPathComponent("lezioni", isDirectory: true)
        documents = fm.urls(for: .documentDirectory, in: .userDomainMask)[0]
        try? fm.createDirectory(at: root, withIntermediateDirectories: true)
        refresh()
    }

    func dir(_ id: String) -> URL { root.appendingPathComponent(id, isDirectory: true) }

    func refresh() {
        lock.lock(); defer { lock.unlock() }
        let dirs = (try? fm.contentsOfDirectory(at: root, includingPropertiesForKeys: nil)) ?? []
        let all = dirs.compactMap { read($0.lastPathComponent) }.sorted { $0.createdAt > $1.createdAt }
        if Thread.isMainThread { lectures = all } else { DispatchQueue.main.async { self.lectures = all } }
    }

    private func read(_ id: String) -> Lecture? {
        guard let data = try? Data(contentsOf: dir(id).appendingPathComponent(Self.metaFile)) else { return nil }
        return try? JSONDecoder().decode(Lecture.self, from: data)
    }

    private func readAll() -> [Lecture] {
        ((try? fm.contentsOfDirectory(atPath: root.path)) ?? []).compactMap { read($0) }
    }

    func get(_ id: String) -> Lecture? {
        lock.lock(); defer { lock.unlock() }
        return read(id)
    }

    func save(_ l: Lecture) {
        lock.lock(); defer { lock.unlock() }
        let d = dir(l.id)
        try? fm.createDirectory(at: d, withIntermediateDirectories: true)
        if let data = try? JSONEncoder().encode(l) {
            try? data.write(to: d.appendingPathComponent(Self.metaFile), options: .atomic)
        }
        refresh()
    }

    @discardableResult
    func update(_ id: String, _ f: (inout Lecture) -> Void) -> Lecture? {
        lock.lock(); defer { lock.unlock() }
        guard var l = read(id) else { return nil }
        f(&l)
        save(l)
        return l
    }

    func create(title: String? = nil) -> Lecture {
        lock.lock(); defer { lock.unlock() }
        let now = Date()
        let fmt = DateFormatter()
        fmt.locale = Locale(identifier: "en_US_POSIX")
        fmt.dateFormat = "yyyyMMdd-HHmmss"
        var id = fmt.string(from: now)
        var n = 1
        while fm.fileExists(atPath: dir(id).path) { id = fmt.string(from: now) + "-\(n)"; n += 1 }
        let t = title.map(Self.cleanTitle).flatMap { $0.isEmpty ? nil : $0 } ?? Self.defaultTitle(now)
        var l = Lecture(id: id, title: t, createdAt: Int64(now.timeIntervalSince1970 * 1000))
        l.folder = uniqueFolder(for: t, excluding: id)
        save(l)
        return l
    }

    /// Removes the lecture from the app. With [files] its Documents folder (audio and texts) is
    /// deleted too; otherwise it stays in the Files app.
    func delete(_ id: String, files: Bool = false) {
        lock.lock(); defer { lock.unlock() }
        if files, let l = read(id) {
            let f = folder(l)
            if f.standardizedFileURL != documents.standardizedFileURL { try? fm.removeItem(at: f) }
        }
        try? fm.removeItem(at: dir(id))
        refresh()
    }

    static func defaultTitle(_ date: Date) -> String {
        let f = DateFormatter()
        f.setLocalizedDateFormatFromTemplate("d MMMM HH:mm")
        return String(format: NSLocalizedString("default_title", comment: ""), f.string(from: date))
    }

    static func cleanTitle(_ t: String) -> String {
        String(t.trimmingCharacters(in: .whitespacesAndNewlines).prefix(200))
    }

    // ---- Documents/<folder>/ ----

    /// A safe file name from a title: no path separators or reserved characters, no leading dots.
    static func safeName(_ title: String) -> String {
        let bad = CharacterSet(charactersIn: "\\/:*?\"<>|").union(.newlines).union(.controlCharacters)
        var s = title.components(separatedBy: bad).joined(separator: "-").trimmingCharacters(in: .whitespaces)
        while s.hasPrefix(".") { s.removeFirst() }
        return String(s.trimmingCharacters(in: .whitespaces).prefix(80))
    }

    func folderName(_ l: Lecture) -> String {
        if let f = l.folder, !f.isEmpty { return f }
        let s = Self.safeName(l.title)
        return s.isEmpty ? l.id : s
    }

    func folder(_ l: Lecture) -> URL { documents.appendingPathComponent(folderName(l), isDirectory: true) }

    /// A folder name for [title] that no other lecture uses and that does not exist yet.
    private func uniqueFolder(for title: String, excluding id: String) -> String {
        let base = Self.safeName(title).isEmpty ? id : Self.safeName(title)
        let used = Set(readAll().filter { $0.id != id }.map { folderName($0) })
        var name = base
        var n = 2
        while used.contains(name) || fm.fileExists(atPath: documents.appendingPathComponent(name).path) {
            name = "\(base) (\(n))"
            n += 1
        }
        return name
    }

    func audioURL(_ l: Lecture) -> URL? {
        if !l.audioUri.isEmpty { return documents.appendingPathComponent(l.audioUri) }
        if !l.audioFile.isEmpty { return dir(l.id).appendingPathComponent(l.audioFile) }
        return nil
    }

    /// Moves the recorded audio out of the private folder into Documents/<folder>/<folder>.<ext>.
    func moveAudioToDocuments(_ id: String) {
        guard let l = get(id), !l.audioFile.isEmpty else { return }
        let src = dir(id).appendingPathComponent(l.audioFile)
        guard fm.fileExists(atPath: src.path) else { return }
        let dest = folder(l).appendingPathComponent("\(folderName(l)).\(src.pathExtension)")
        do {
            try fm.createDirectory(at: dest.deletingLastPathComponent(), withIntermediateDirectories: true)
            try? fm.removeItem(at: dest)
            try fm.moveItem(at: src, to: dest)
            update(id) { $0.audioFile = ""; $0.audioUri = self.relative(dest) }
        } catch {
            NSLog("move audio: \(error)")
        }
    }

    /// Copies an audio file chosen by the user into Documents/<folder>/.
    func importAudio(_ l: Lecture, from src: URL) throws -> String {
        let ext = src.pathExtension.isEmpty ? "m4a" : src.pathExtension.lowercased()
        let dest = folder(l).appendingPathComponent("\(folderName(l)).\(ext)")
        try fm.createDirectory(at: dest.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? fm.removeItem(at: dest)
        try fm.copyItem(at: src, to: dest)
        return relative(dest)
    }

    private func relative(_ url: URL) -> String {
        String(url.standardizedFileURL.path.dropFirst(documents.standardizedFileURL.path.count + 1))
    }

    /// Rewrites trascrizione.txt/.srt from chunks + corrections and, if complete, copies them to Documents.
    func rebuild(_ l: Lecture, export: Bool? = nil) {
        let d = dir(l.id)
        let segs = Transcript.readSegments(d)
        if segs.isEmpty { return }
        let ps = Transcript.paragraphs(segs, edits: Transcript.readEdits(d))
        let txt = Transcript.toTxt(title: l.title, ps)
        let srt = Transcript.toSrt(ps)
        try? txt.write(to: d.appendingPathComponent(Self.txtFile), atomically: true, encoding: .utf8)
        try? srt.write(to: d.appendingPathComponent(Self.srtFile), atomically: true, encoding: .utf8)
        if export ?? (l.status == .transcribed) {
            let f = folder(l)
            try? fm.createDirectory(at: f, withIntermediateDirectories: true)
            try? txt.write(to: f.appendingPathComponent("\(folderName(l)).txt"), atomically: true, encoding: .utf8)
            try? srt.write(to: f.appendingPathComponent("\(folderName(l)).srt"), atomically: true, encoding: .utf8)
        }
    }

    /// Renames the lecture. Only this lecture's own files move to a folder named after the new title.
    func rename(_ id: String, to title: String) {
        lock.lock(); defer { lock.unlock() }
        let t = Self.cleanTitle(title)
        guard !t.isEmpty, let old = get(id), t != old.title else { return }
        var new = old
        new.title = t
        let oldFolder = folder(old)
        let oldName = folderName(old)
        let newName = uniqueFolder(for: t, excluding: id)
        if newName != oldName {
            new.folder = newName
            let newFolder = folder(new)
            do {
                try fm.createDirectory(at: newFolder, withIntermediateDirectories: true)
                if let audio = audioURL(old), !old.audioUri.isEmpty, fm.fileExists(atPath: audio.path) {
                    let dest = newFolder.appendingPathComponent("\(newName).\(audio.pathExtension)")
                    try fm.moveItem(at: audio, to: dest)
                    new.audioUri = relative(dest)
                }
                // The text copies are written again below under the new name
                for ext in ["txt", "srt"] { try? fm.removeItem(at: oldFolder.appendingPathComponent("\(oldName).\(ext)")) }
                if (try? fm.contentsOfDirectory(atPath: oldFolder.path))?.isEmpty == true { try? fm.removeItem(at: oldFolder) }
            } catch {
                NSLog("rename: \(error)")
                new.folder = old.folder ?? oldName
                new.audioUri = old.audioUri
            }
        }
        save(new)
        rebuild(new)
    }
}
