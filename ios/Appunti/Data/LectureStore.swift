import Foundation

/// Lecture store, as on Android: one private folder per lecture (Application Support/lezioni/<id>/)
/// with meta.json, segments.jsonl (chunked transcript) and corrections.
///
/// The audio (the only copy) and copies of the texts live in Documents/<lecture title>/, which the
/// Files app shows under "On My iPhone › Appunti".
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
        let now = Date()
        let fmt = DateFormatter()
        fmt.locale = Locale(identifier: "en_US_POSIX")
        fmt.dateFormat = "yyyyMMdd-HHmmss"
        var id = fmt.string(from: now)
        var n = 1
        while fm.fileExists(atPath: dir(id).path) { id = fmt.string(from: now) + "-\(n)"; n += 1 }
        let l = Lecture(id: id, title: title ?? Self.defaultTitle(now), createdAt: Int64(now.timeIntervalSince1970 * 1000))
        save(l)
        return l
    }

    /// Removes the lecture from the app; its Documents folder (audio and texts) stays.
    func delete(_ id: String) {
        lock.lock(); defer { lock.unlock() }
        try? fm.removeItem(at: dir(id))
        refresh()
    }

    static func defaultTitle(_ date: Date) -> String {
        let f = DateFormatter()
        f.setLocalizedDateFormatFromTemplate("d MMMM HH:mm")
        return String(format: NSLocalizedString("default_title", comment: ""), f.string(from: date))
    }

    // ---- Documents/<title>/ ----

    func folderName(_ l: Lecture) -> String {
        let bad = CharacterSet(charactersIn: "\\/:*?\"<>|")
        let clean = l.title.components(separatedBy: bad).joined(separator: "-").trimmingCharacters(in: .whitespaces)
        return clean.isEmpty ? l.id : String(clean.prefix(80))
    }

    func folder(_ l: Lecture) -> URL { documents.appendingPathComponent(folderName(l), isDirectory: true) }

    func audioURL(_ l: Lecture) -> URL? {
        if !l.audioUri.isEmpty { return documents.appendingPathComponent(l.audioUri) }
        if !l.audioFile.isEmpty { return dir(l.id).appendingPathComponent(l.audioFile) }
        return nil
    }

    /// Moves the recorded audio out of the private folder into Documents/<title>/<title>.<ext>.
    func moveAudioToDocuments(_ id: String) {
        guard let l = get(id), !l.audioFile.isEmpty else { return }
        let src = dir(id).appendingPathComponent(l.audioFile)
        guard fm.fileExists(atPath: src.path) else { return }
        let dest = uniqueAudioURL(l, ext: src.pathExtension)
        do {
            try fm.createDirectory(at: dest.deletingLastPathComponent(), withIntermediateDirectories: true)
            try fm.moveItem(at: src, to: dest)
            update(id) { $0.audioFile = ""; $0.audioUri = self.relative(dest) }
        } catch {
            NSLog("move audio: \(error)")
        }
    }

    /// Copies an audio file chosen by the user into Documents/<title>/.
    func importAudio(_ l: Lecture, from src: URL) throws -> String {
        let dest = uniqueAudioURL(l, ext: src.pathExtension.isEmpty ? "m4a" : src.pathExtension.lowercased())
        try fm.createDirectory(at: dest.deletingLastPathComponent(), withIntermediateDirectories: true)
        try fm.copyItem(at: src, to: dest)
        return relative(dest)
    }

    private func uniqueAudioURL(_ l: Lecture, ext: String) -> URL {
        let name = folderName(l)
        var url = folder(l).appendingPathComponent("\(name).\(ext)")
        var n = 1
        while fm.fileExists(atPath: url.path) {
            url = folder(l).appendingPathComponent("\(name) (\(n)).\(ext)")
            n += 1
        }
        return url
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

    /// Renames the lecture and its Documents folder (audio and texts follow).
    func rename(_ id: String, to title: String) {
        let t = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !t.isEmpty, let old = get(id) else { return }
        var new = old
        new.title = t
        let oldFolder = folder(old), newFolder = folder(new)
        let oldName = folderName(old), newName = folderName(new)
        if oldFolder != newFolder, fm.fileExists(atPath: oldFolder.path), !fm.fileExists(atPath: newFolder.path) {
            do {
                try fm.moveItem(at: oldFolder, to: newFolder)
                // Files named after the lecture follow the new name
                for f in (try? fm.contentsOfDirectory(atPath: newFolder.path)) ?? [] where f.hasPrefix(oldName) {
                    try? fm.moveItem(at: newFolder.appendingPathComponent(f),
                                     to: newFolder.appendingPathComponent(newName + f.dropFirst(oldName.count)))
                }
                if !new.audioUri.isEmpty {
                    let file = (new.audioUri as NSString).lastPathComponent
                    let renamed = file.hasPrefix(oldName) ? newName + file.dropFirst(oldName.count) : file
                    new.audioUri = newName + "/" + renamed
                }
            } catch {
                NSLog("rename folder: \(error)")
                new = old
                new.title = t
            }
        }
        save(new)
        rebuild(new)
    }
}
