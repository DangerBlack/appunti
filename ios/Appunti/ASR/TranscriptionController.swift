import Foundation
import UIKit
import UserNotifications

/// Runs one transcription at a time on a background thread. Each transcribed block is appended
/// to segments.jsonl immediately: if the app is closed, transcription resumes where it left off.
///
/// iOS does not let apps use the CPU for long in the background: while transcribing, the screen
/// is kept on and the app asks for the short background time iOS grants when the user leaves it.
final class TranscriptionController: ObservableObject {
    static let shared = TranscriptionController()

    struct State: Equatable {
        var lectureId: String?
        var running = false
        var loadingModel = false
        var progress: Double = 0
        var remainingSec: Int64?
        /// Number of transcribed blocks: the UI uses it to reload the partial text.
        var segments = 0
    }

    @Published private(set) var state = State()
    private var cancelled = false
    private var bgTask: UIBackgroundTaskIdentifier = .invalid
    private let store = LectureStore.shared

    func start(_ id: String) {
        guard !state.running else { return }
        cancelled = false
        state = State(lectureId: id, running: true, loadingModel: true)
        UIApplication.shared.isIdleTimerDisabled = true
        bgTask = UIApplication.shared.beginBackgroundTask(withName: "transcription") { [weak self] in
            // Time is up: stop cleanly, the work done so far is saved and resumes next time.
            self?.cancelled = true
        }
        let t = Thread { self.work(id) }
        t.qualityOfService = .userInitiated
        t.stackSize = 8 << 20
        t.start()
    }

    func cancel() { cancelled = true }

    private func publish(_ f: @escaping (inout State) -> Void) {
        DispatchQueue.main.async { f(&self.state) }
    }

    private func work(_ id: String) {
        let models = ModelStore.shared
        guard models.isReady else { return finish(id, ok: false, error: NSLocalizedString("tr_model_wait_err", comment: "")) }
        guard let lecture = store.get(id), let audio = store.audioURL(lecture) else {
            return finish(id, ok: false, error: NSLocalizedString("tr_no_audio", comment: ""))
        }
        let dir = store.dir(id)
        let done = Transcript.readSegments(dir)
        let from = done.last?.e ?? 0
        // Rewrite the file without any line corrupted by an interruption
        Transcript.writeSegments(dir, done)
        let totalSamples = max(1, lecture.durationMs * Int64(SAMPLE_RATE) / 1000)
        store.update(id) { $0.status = .transcribing; $0.error = nil; $0.transcribedMs = from * 1000 / Int64(SAMPLE_RATE) }

        var count = done.count
        let cores = ProcessInfo.processInfo.activeProcessorCount
        let threads = cores >= 6 ? 4 : max(1, cores / 2)
        do {
            let tr = Transcriber(modelDir: models.dir, threads: threads)
            publish { $0.loadingModel = false; $0.progress = Double(from) / Double(totalSamples); $0.segments = count }
            let out = try FileHandle(forWritingTo: dir.appendingPathComponent(LectureStore.segmentsFile))
            defer { try? out.close() }
            try out.seekToEnd()
            let encoder = JSONEncoder()
            let t0 = Date()
            var lastSaved = Date()
            try tr.run(
                url: audio, fromSample: from,
                isCancelled: { cancelled },
                onSegment: { seg in
                    if let line = try? encoder.encode(seg) {
                        try? out.write(contentsOf: line + Data("\n".utf8))
                    }
                    count += 1
                    let c = count
                    publish { $0.segments = c }
                },
                onProgress: { pos in
                    let p = min(1, max(0, Double(pos) / Double(totalSamples)))
                    let elapsed = Date().timeIntervalSince(t0)
                    let doneNow = pos - from
                    let remaining: Int64? = doneNow > Int64(SAMPLE_RATE) * 30 && elapsed > 5
                        ? Int64(Double(max(0, totalSamples - pos)) * elapsed / Double(doneNow)) : nil
                    publish { $0.progress = p; $0.remainingSec = remaining }
                    if Date().timeIntervalSince(lastSaved) > 15 {
                        lastSaved = Date()
                        store.update(id) { $0.transcribedMs = pos * 1000 / Int64(SAMPLE_RATE) }
                    }
                }
            )
            finish(id, ok: !cancelled, error: nil)
        } catch {
            NSLog("transcription failed: \(error)")
            finish(id, ok: false, error: NSLocalizedString("tr_error", comment: ""))
        }
    }

    private func finish(_ id: String, ok: Bool, error: String?) {
        let segs = Transcript.readSegments(store.dir(id))
        let lecture = store.update(id) {
            $0.status = ok ? .transcribed : .recorded
            $0.transcribedMs = ok ? $0.durationMs : (segs.last?.endMs ?? 0)
            $0.error = error
        }
        if let lecture, !segs.isEmpty { store.rebuild(lecture, export: ok) }
        if ok, let lecture { Self.notifyDone(lecture.title) }
        DispatchQueue.main.async {
            self.state = State()
            UIApplication.shared.isIdleTimerDisabled = false
            if self.bgTask != .invalid {
                UIApplication.shared.endBackgroundTask(self.bgTask)
                self.bgTask = .invalid
            }
        }
    }

    private static func notifyDone(_ title: String) {
        let content = UNMutableNotificationContent()
        content.title = NSLocalizedString("tr_done", comment: "")
        content.body = title
        UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: UUID().uuidString, content: content, trigger: nil))
    }
}
