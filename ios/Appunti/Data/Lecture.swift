import Foundation

/// Same states and meta.json keys as the Android app.
enum Status: String, Codable {
    case recording = "RECORDING"
    case recorded = "RECORDED"
    case transcribing = "TRANSCRIBING"
    case transcribed = "TRANSCRIBED"
}

struct Lecture: Codable, Identifiable, Equatable {
    var id: String
    var title: String
    /// Milliseconds since 1970.
    var createdAt: Int64
    var durationMs: Int64 = 0
    /// Audio file inside the lecture's private folder: only while recording.
    var audioFile: String = ""
    /// The actual audio, relative to the app's Documents folder ("<folder>/<folder>.aac"). The only copy.
    var audioUri: String = ""
    var status: Status = .recording
    /// How far transcription has got (to resume after an interruption).
    var transcribedMs: Int64 = 0
    /// Last error to show the user: a key of Localizable.strings (so it follows the language),
    /// or plain text written by an older or Android version.
    var error: String?
    /// iOS only: the lecture's folder in Documents, unique among lectures (nil = derived from the title).
    var folder: String?

    var progress: Double {
        durationMs <= 0 ? 0 : min(1, max(0, Double(transcribedMs) / Double(durationMs)))
    }

    var errorText: String? { error.map { NSLocalizedString($0, comment: "") } }
    var createdDate: Date { Date(timeIntervalSince1970: Double(createdAt) / 1000) }
    var hasAudio: Bool { !audioUri.isEmpty || !audioFile.isEmpty }
}

let SAMPLE_RATE = 16_000

/// A transcribed chunk of speech. start/end are 16 kHz samples from the start of the audio.
struct Segment: Codable, Equatable {
    var s: Int64
    var e: Int64
    var t: String

    var startMs: Int64 { s * 1000 / Int64(SAMPLE_RATE) }
    var endMs: Int64 { e * 1000 / Int64(SAMPLE_RATE) }
}

/// Paragraph shown to the user. [key] = start (in samples) of its first chunk:
/// stable, so the user's corrections stay attached to the right paragraph.
struct Paragraph: Identifiable, Equatable {
    var key: Int64
    var startMs: Int64
    var endMs: Int64
    var original: String
    var segments: [Segment]
    var edited: String?

    var id: Int64 { key }
    var text: String { edited ?? original }
}

func formatDuration(_ ms: Int64) -> String {
    let t = ms / 1000
    return t >= 3600
        ? String(format: "%d:%02d:%02d", t / 3600, t / 60 % 60, t % 60)
        : String(format: "%d:%02d", t / 60, t % 60)
}

func clock(_ ms: Int64) -> String {
    let t = ms / 1000
    return String(format: "%d:%02d:%02d", t / 3600, t / 60 % 60, t % 60)
}
