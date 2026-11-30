import BackgroundTasks
import Foundation
import os
import UIKit
import UserNotifications

/// Runs one transcription at a time on a background thread. Each transcribed block is appended
/// to segments.jsonl immediately: if the app is closed, transcription resumes where it left off.
///
/// iOS 26 and later: the work runs as a BGContinuedProcessingTask, so it goes on when the user
/// leaves the app, with progress shown by the system. Earlier versions get the short background
/// time iOS grants; when it runs out the work stops cleanly and resumes when the app is reopened.
final class TranscriptionController: ObservableObject {
    static let shared = TranscriptionController()
    static let taskPrefix = "org.appunti.app.transcribe"
    /// Memory the model needs while transcribing (measured ~1.3-1.6 GB on Android).
    static let memoryNeeded = 1_300_000_000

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
    /// Written on the main thread, read by the worker: protected by a lock.
    private let lock = NSLock()
    private var _cancelled = false
    private var cancelled: Bool {
        get { lock.lock(); defer { lock.unlock() }; return _cancelled }
        set { lock.lock(); _cancelled = newValue; lock.unlock() }
    }
    private var _systemTask: AnyObject?
    private var systemTask: AnyObject? {
        get { lock.lock(); defer { lock.unlock() }; return _systemTask }
        set { lock.lock(); _systemTask = newValue; lock.unlock() }
    }
    private var bgTask: UIBackgroundTaskIdentifier = .invalid
    /// Stopped because iOS ended the background time: resume when the app comes back.
    private var resumeId: String?
    private let store = LectureStore.shared

    // MARK: starting and stopping

    func start(_ id: String) {
        guard !state.running else { return }
        requestNotificationPermission()
        cancelled = false
        resumeId = nil
        state = State(lectureId: id, running: true, loadingModel: true)

        if #available(iOS 26.0, *), submitContinuedTask(id) { return }
        // Before iOS 26 the work only runs with the app open: keep the screen on meanwhile.
        UIApplication.shared.isIdleTimerDisabled = true
        bgTask = UIApplication.shared.beginBackgroundTask(withName: "transcription") { [weak self] in
            // Time is up. End the task now (iOS kills apps that don't), stop the work cleanly:
            // everything transcribed so far is saved and the rest resumes next time.
            guard let self else { return }
            self.cancelled = true
            self.resumeId = id
            self.endBackgroundTask()
        }
        runWork(id)
    }

    func cancel() { cancelled = true; resumeId = nil }

    /// Called when the app returns to the foreground.
    func resumeIfInterrupted() {
        guard let id = resumeId, !state.running else { return }
        resumeId = nil
        start(id)
    }

    private func runWork(_ id: String) {
        let t = Thread { self.work(id) }
        t.qualityOfService = .userInitiated
        t.stackSize = 8 << 20
        t.start()
    }

    private func endBackgroundTask() {
        if bgTask != .invalid {
            UIApplication.shared.endBackgroundTask(bgTask)
            bgTask = .invalid
        }
    }

    private func requestNotificationPermission() {
        // Asked when the user starts a transcription, which is when the notification is useful.
        UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound]) { _, _ in }
    }

    // MARK: iOS 26 continued processing

    @available(iOS 26.0, *)
    private func submitContinuedTask(_ id: String) -> Bool {
        // A new identifier each time: registering the same one twice raises an exception.
        let identifier = "\(Self.taskPrefix).\(UUID().uuidString)"
        let title = store.get(id)?.title ?? ""
        let registered = BGTaskScheduler.shared.register(forTaskWithIdentifier: identifier, using: nil) { [weak self] task in
            guard let self, let task = task as? BGContinuedProcessingTask else { return }
            self.systemTask = task
            task.progress.totalUnitCount = 1000
            task.progress.completedUnitCount = 1 // loading the model: show that work has started
            task.expirationHandler = { [weak self] in
                // Cancelled by the user from the system UI, or stopped by the system: stop cleanly.
                // No automatic restart: the user resumes it with the Resume button.
                self?.cancelled = true
            }
            self.runWork(id)
        }
        let request = BGContinuedProcessingTaskRequest(
            identifier: identifier, title: NSLocalizedString("tr_running", comment: ""), subtitle: title)
        request.strategy = .fail
        do {
            try BGTaskScheduler.shared.submit(request)
            return registered
        } catch {
            NSLog("continued processing not available: \(error)")
            return false
        }
    }

    private func reportSystemProgress(_ p: Double) {
        if #available(iOS 26.0, *), let task = systemTask as? BGContinuedProcessingTask {
            task.progress.completedUnitCount = Int64(p * 1000)
        }
    }

    private func finishSystemTask(success: Bool) {
        if #available(iOS 26.0, *), let task = systemTask as? BGContinuedProcessingTask {
            task.setTaskCompleted(success: success)
        }
        systemTask = nil
    }

    // MARK: the work

    private func publish(_ f: @escaping (inout State) -> Void) {
        DispatchQueue.main.async { f(&self.state) }
    }

    private func work(_ id: String) {
        let models = ModelStore.shared
        guard models.isReady else { return finish(id, ok: false, error: "tr_model_wait_err") }
        guard let lecture = store.get(id), let audio = store.audioURL(lecture),
              FileManager.default.fileExists(atPath: audio.path) else {
            return finish(id, ok: false, error: "tr_no_audio")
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
            #if !targetEnvironment(simulator)
            // Not enough memory for the model (older devices, or many apps open): say so instead of
            // being terminated by iOS while loading it.
            if os_proc_available_memory() < Self.memoryNeeded {
                return finish(id, ok: false, error: "tr_load_failed")
            }
            #endif
            let tr = try Transcriber(modelDir: models.dir, threads: threads)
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
                    reportSystemProgress(p)
                    if Date().timeIntervalSince(lastSaved) > 15 {
                        lastSaved = Date()
                        store.update(id) { $0.transcribedMs = pos * 1000 / Int64(SAMPLE_RATE) }
                    }
                }
            )
            finish(id, ok: !cancelled, error: nil)
        } catch Transcriber.Failure.cannotLoadModel {
            finish(id, ok: false, error: "tr_load_failed")
        } catch {
            NSLog("transcription failed: \(error)")
            finish(id, ok: false, error: "tr_error")
        }
    }

    private func finish(_ id: String, ok: Bool, error: String?) {
        let segs = Transcript.readSegments(store.dir(id))
        let lecture = store.update(id) {
            $0.status = ok ? .transcribed : .recorded
            $0.transcribedMs = ok ? $0.durationMs : (segs.last?.endMs ?? 0)
            $0.error = error
        }
        // Partial transcripts are exported too, so the files always match what the app shows.
        if let lecture, !segs.isEmpty { store.rebuild(lecture, export: true) }
        if ok, let lecture { Self.notifyDone(lecture.title) }
        DispatchQueue.main.async {
            self.finishSystemTask(success: ok)
            self.state = State()
            UIApplication.shared.isIdleTimerDisabled = false
            self.endBackgroundTask()
        }
    }

    private static func notifyDone(_ title: String) {
        let content = UNMutableNotificationContent()
        content.title = NSLocalizedString("tr_done", comment: "")
        content.body = title
        UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: UUID().uuidString, content: content, trigger: nil))
    }
}
