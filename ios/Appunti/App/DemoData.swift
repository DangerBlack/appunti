#if DEBUG
import AVFoundation
import Foundation

/// Debug builds only: sample lectures and states for the UI tests that take the screenshots
/// (ios/AppuntiUITests). Launch arguments:
///   -demo             sample lectures, model ready
///   -demoEmpty        first launch: no lectures, asks to download the model
///   -demoDownloading  no lectures, model downloading
///   -demoRecording    sample lectures and a recording in progress
enum DemoData {
    static var active: Bool { ["-demo", "-demoEmpty", "-demoDownloading", "-demoRecording"].contains { args.contains($0) } }
    private static var args: [String] { ProcessInfo.processInfo.arguments }

    static func install() {
        let store = LectureStore.shared
        let fm = FileManager.default
        for url in (try? fm.contentsOfDirectory(at: store.root, includingPropertiesForKeys: nil)) ?? [] { try? fm.removeItem(at: url) }
        for url in (try? fm.contentsOfDirectory(at: store.documents, includingPropertiesForKeys: nil)) ?? [] { try? fm.removeItem(at: url) }

        if args.contains("-demoEmpty") {
            store.refresh()
            ModelStore.shared.demoState(.needsConsent)
            return
        }
        if args.contains("-demoDownloading") {
            store.refresh()
            ModelStore.shared.demoState(.downloading(done: 231_000_000, total: ModelStore.shared.total, waitingForWifi: false, noNetwork: false))
            return
        }
        ModelStore.shared.demoState(.ready)
        let it = Locale.preferredLanguages.first?.hasPrefix("it") == true
        let day: Int64 = 86_400_000
        let now = Int64(Date().timeIntervalSince1970 * 1000)

        let transcribed = lecture(
            id: "20261124-091500", title: it ? "Analisi 1 – Limiti e continuità" : "Calculus 1 – Limits and continuity",
            createdAt: now - 3 * day, durationMs: 5_520_000, status: .transcribed)
        let paragraphs = it ? [
            "Buongiorno a tutti. Oggi riprendiamo il concetto di limite di una funzione, che avevamo introdotto la settimana scorsa, e vediamo come si collega alla continuità.",
            "Diciamo che f di x tende a L per x che tende a x zero se, per ogni epsilon positivo, esiste un delta tale che la distanza tra f di x e L è minore di epsilon.",
            "Attenzione: la funzione non deve per forza essere definita in x zero. Il limite riguarda il comportamento vicino al punto, non nel punto.",
            "Una funzione è continua in x zero quando il limite esiste ed è uguale al valore della funzione. Vediamo subito qualche esempio alla lavagna.",
        ] : [
            "Good morning everyone. Today we go back to the limit of a function, which we introduced last week, and see how it relates to continuity.",
            "We say that f of x tends to L as x tends to x zero if, for every positive epsilon, there is a delta such that the distance between f of x and L is less than epsilon.",
            "Careful: the function does not have to be defined at x zero. The limit is about the behaviour near the point, not at the point.",
            "A function is continuous at x zero when the limit exists and equals the value of the function. Let's look at a few examples on the board.",
        ]
        var segments: [Segment] = []
        var t: Int64 = 2_000
        for p in paragraphs {
            let s = t * Int64(SAMPLE_RATE) / 1000
            let e = (t + 25_000) * Int64(SAMPLE_RATE) / 1000
            segments.append(Segment(s: s, e: e, t: p))
            t += 70_000 // > 4 s pause: one paragraph each
        }
        Transcript.writeSegments(store.dir(transcribed.id), segments)
        store.rebuild(transcribed)

        lecture(id: "20261126-140000", title: it ? "Fisica generale – Dinamica" : "Physics – Dynamics",
                createdAt: now - day, durationMs: 7_380_000, status: .recorded)
        var partial = lecture(id: "20261127-103000", title: it ? "Chimica – Legami covalenti" : "Chemistry – Covalent bonds",
                              createdAt: now - day / 2, durationMs: 6_300_000, status: .recorded)
        partial.transcribedMs = 2_646_000
        store.save(partial)

        if args.contains("-demoRecording") { Recorder.shared.demoRecording(elapsedMs: 2_843_000) }
    }

    /// Creates a lecture with a short silent audio file in Documents, so the player shows up.
    @discardableResult
    private static func lecture(id: String, title: String, createdAt: Int64, durationMs: Int64, status: Status) -> Lecture {
        let store = LectureStore.shared
        var l = Lecture(id: id, title: title, createdAt: createdAt, durationMs: durationMs, status: status)
        l.transcribedMs = status == .transcribed ? durationMs : 0
        let folder = store.folder(l)
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let url = folder.appendingPathComponent("\(store.folderName(l)).caf")
        if let format = AVAudioFormat(standardFormatWithSampleRate: 16_000, channels: 1),
           let file = try? AVAudioFile(forWriting: url, settings: format.settings),
           let buf = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 16_000) {
            buf.frameLength = 16_000
            try? file.write(from: buf)
            l.audioUri = store.folderName(l) + "/" + url.lastPathComponent
        }
        store.save(l)
        return l
    }
}
#endif
