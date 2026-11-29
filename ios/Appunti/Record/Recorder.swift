import AVFoundation
import AudioToolbox
import Foundation

/// Records the lecture with AVAudioEngine into an AAC file in ADTS format: each frame stands on
/// its own, so if the app is killed the audio recorded so far is still playable (as on Android).
/// Recording goes on in the background (UIBackgroundModes: audio) and resumes after a phone call.
final class Recorder: ObservableObject {
    static let shared = Recorder()

    struct State: Equatable {
        var active = false
        var lectureId: String?
        var elapsedMs: Int64 = 0
        var level: Float = 0
        /// Set when a recording ends: the UI opens that lecture.
        var finishedId: String?
        var error: String?
    }

    @Published private(set) var state = State()

    private let engine = AVAudioEngine()
    private var file: ExtAudioFileRef?
    /// Seconds of audio written so far.
    private var seconds: Double = 0
    private let store = LectureStore.shared
    private let writeQueue = DispatchQueue(label: "recorder")

    private init() {
        let nc = NotificationCenter.default
        nc.addObserver(forName: AVAudioSession.interruptionNotification, object: nil, queue: .main) { [weak self] n in
            self?.interruption(n)
        }
        nc.addObserver(forName: .AVAudioEngineConfigurationChange, object: engine, queue: .main) { [weak self] _ in
            // Route change (e.g. headset plugged in): the input format may change, reinstall the tap.
            guard let self, self.state.active else { return }
            self.restartEngine()
        }
    }

    func start() {
        guard !state.active else { return }
        let l = store.create()
        do {
            let session = AVAudioSession.sharedInstance()
            try session.setCategory(.playAndRecord, mode: .default, options: [.defaultToSpeaker, .allowBluetooth])
            try session.setActive(true)

            let url = store.dir(l.id).appendingPathComponent(LectureStore.recordingFile)
            store.update(l.id) { $0.audioFile = LectureStore.recordingFile }
            let input = engine.inputNode
            let format = input.outputFormat(forBus: 0)
            file = try Self.createFile(url, sampleRate: format.sampleRate, client: format)
            seconds = 0
            installTap()
            try engine.start()
            state = State(active: true, lectureId: l.id)
        } catch {
            NSLog("record start: \(error)")
            if let f = file { ExtAudioFileDispose(f); file = nil }
            store.delete(l.id)
            state = State(error: NSLocalizedString("rec_error", comment: ""))
        }
    }

    func stop() {
        guard state.active, let id = state.lectureId else { return }
        engine.inputNode.removeTap(onBus: 0)
        engine.stop()
        writeQueue.sync {
            if let f = file { ExtAudioFileDispose(f) }
            file = nil
        }
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
        Self.finalize(id, durationMs: Int64(seconds * 1000))
        state = State(finishedId: id)
    }

    #if DEBUG
    /// Screenshots (DemoData): a recording in progress, without using the microphone.
    func demoRecording(elapsedMs: Int64) { state = State(active: true, lectureId: nil, elapsedMs: elapsedMs, level: 0.2) }
    #endif

    func consumeFinished() { state.finishedId = nil; state.error = nil }

    /// Ends a recording: the audio goes to Documents and the lecture is ready to transcribe.
    static func finalize(_ id: String, durationMs: Int64) {
        let store = LectureStore.shared
        guard let l = store.get(id) else { return }
        var ms = durationMs
        if ms <= 0, let url = store.audioURL(l), let f = try? AVAudioFile(forReading: url) {
            ms = Int64(Double(f.length) / f.fileFormat.sampleRate * 1000)
        }
        store.update(id) { $0.status = .recorded; $0.durationMs = ms }
        store.moveAudioToDocuments(id)
    }

    // ---- internals ----

    private static func createFile(_ url: URL, sampleRate: Double, client: AVAudioFormat) throws -> ExtAudioFileRef {
        var out = AudioStreamBasicDescription()
        out.mSampleRate = sampleRate
        out.mFormatID = kAudioFormatMPEG4AAC
        out.mChannelsPerFrame = 1
        out.mFramesPerPacket = 1024
        var ref: ExtAudioFileRef?
        var status = ExtAudioFileCreateWithURL(url as CFURL, kAudioFileAAC_ADTSType, &out, nil,
                                               AudioFileFlags.eraseFile.rawValue, &ref)
        guard status == noErr, let ref else { throw NSError(domain: NSOSStatusErrorDomain, code: Int(status)) }
        var asbd = client.streamDescription.pointee
        status = ExtAudioFileSetProperty(ref, kExtAudioFileProperty_ClientDataFormat,
                                         UInt32(MemoryLayout<AudioStreamBasicDescription>.size), &asbd)
        guard status == noErr else { ExtAudioFileDispose(ref); throw NSError(domain: NSOSStatusErrorDomain, code: Int(status)) }
        // Speech: 64 kbit/s mono is plenty (~85 MB for 3 hours).
        var converter: AudioConverterRef?
        var size = UInt32(MemoryLayout<AudioConverterRef?>.size)
        if ExtAudioFileGetProperty(ref, kExtAudioFileProperty_AudioConverter, &size, &converter) == noErr, let converter {
            var bitrate: UInt32 = 64_000
            AudioConverterSetProperty(converter, kAudioConverterEncodeBitRate, UInt32(MemoryLayout<UInt32>.size), &bitrate)
            var config: CFArray? = nil
            ExtAudioFileSetProperty(ref, kExtAudioFileProperty_ConverterConfig, UInt32(MemoryLayout<CFArray?>.size), &config)
        }
        return ref
    }

    private func installTap() {
        let input = engine.inputNode
        let format = input.outputFormat(forBus: 0)
        input.installTap(onBus: 0, bufferSize: 4096, format: format) { [weak self] buffer, _ in
            guard let self else { return }
            let n = buffer.frameLength
            var peak: Float = 0
            if let d = buffer.floatChannelData?[0] {
                for i in stride(from: 0, to: Int(n), by: 16) { peak = max(peak, abs(d[i])) }
            }
            self.writeQueue.sync {
                guard let f = self.file else { return }
                if ExtAudioFileWrite(f, n, buffer.audioBufferList) == noErr { self.seconds += Double(n) / format.sampleRate }
            }
            let ms = Int64(self.seconds * 1000)
            DispatchQueue.main.async {
                self.state.elapsedMs = ms
                self.state.level = peak
            }
        }
    }

    private func restartEngine() {
        engine.inputNode.removeTap(onBus: 0)
        engine.stop()
        // The input format may have changed (other microphone): tell the encoder, which resamples.
        var asbd = engine.inputNode.outputFormat(forBus: 0).streamDescription.pointee
        writeQueue.sync {
            if let f = file {
                ExtAudioFileSetProperty(f, kExtAudioFileProperty_ClientDataFormat,
                                        UInt32(MemoryLayout<AudioStreamBasicDescription>.size), &asbd)
            }
        }
        installTap()
        try? engine.start()
    }

    private func interruption(_ n: Notification) {
        guard state.active,
              let raw = n.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt,
              let type = AVAudioSession.InterruptionType(rawValue: raw) else { return }
        if type == .ended {
            try? AVAudioSession.sharedInstance().setActive(true)
            restartEngine()
        }
    }
}
