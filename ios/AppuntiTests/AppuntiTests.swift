import AVFoundation
import XCTest
@testable import Appunti

final class TranscriptTests: XCTestCase {
    func testParagraphsSplitOnPausesAndRebuildSrt() {
        let ms: (Int64) -> Int64 = { $0 * Int64(SAMPLE_RATE) / 1000 }
        let segs = [
            Segment(s: ms(500), e: ms(3200), t: "Oggi parliamo di limiti."),
            Segment(s: ms(3400), e: ms(7000), t: "Un limite descrive una funzione."),
            Segment(s: ms(12_000), e: ms(14_000), t: "Passiamo agli esempi."),
        ]
        let ps = Transcript.paragraphs(segs)
        XCTAssertEqual(ps.count, 2) // 5 s pause > 4 s
        XCTAssertEqual(ps[0].text, "Oggi parliamo di limiti. Un limite descrive una funzione.")
        XCTAssertTrue(Transcript.toSrt(ps).contains("00:00:12,000 --> 00:00:14,000"))
        XCTAssertTrue(Transcript.toTxt(title: "T", ps).contains("[0:00:12] Passiamo agli esempi."))
    }

    func testReplaceWholeWordsOnly() {
        let ps = Transcript.paragraphs([Segment(s: 0, e: 16_000, t: "Arren e Warren")])
        var edits: [Int64: String] = [:]
        XCTAssertEqual(Transcript.replaceAll(ps, find: "Arren", with: "Aaron", edits: &edits), 1)
        XCTAssertEqual(edits[0], "Aaron e Warren")
    }
}

/// End-to-end: the real model on a short spoken sentence. Needs MODEL_DIR (the downloaded model)
/// and SPEECH_FILE (an audio file); CI passes them as TEST_RUNNER_MODEL_DIR / TEST_RUNNER_SPEECH_FILE.
final class TranscriberTests: XCTestCase {
    func testTranscribesSpeech() throws {
        let env = ProcessInfo.processInfo.environment
        guard let dir = env["MODEL_DIR"], let speech = env["SPEECH_FILE"], let expected = env["SPEECH_EXPECTED"] else {
            throw XCTSkip("MODEL_DIR / SPEECH_FILE / SPEECH_EXPECTED not set")
        }
        let tr = try Transcriber(modelDir: URL(fileURLWithPath: dir), threads: 2)
        var segments: [Segment] = []
        var last: Int64 = 0
        try tr.run(url: URL(fileURLWithPath: speech), fromSample: 0, isCancelled: { false },
                   onSegment: { segments.append($0) }, onProgress: { last = $0 })
        let text = segments.map(\.t).joined(separator: " ")
        print("TRANSCRIPT: \(text)")
        XCTAssertFalse(segments.isEmpty)
        XCTAssertGreaterThan(last, 0)
        for word in expected.split(separator: ",") {
            XCTAssertTrue(text.lowercased().contains(word.lowercased()), "missing \"\(word)\" in: \(text)")
        }
    }
}
