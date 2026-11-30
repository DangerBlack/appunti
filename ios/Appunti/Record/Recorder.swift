import AVFoundation
import AudioToolbox
import Foundation

/// Records the lecture with AVAudioEngine into an AAC file in ADTS format: each frame stands on
/// its own, so if the app is killed the audio recorded so far is still playable (as on Android).
/// Recording goes on in the background (UIBackgroundModes: audio). An interruption (phone call,
/// alarm, Siri) pauses it; it resumes by itself when the interruption ends, or with Resume.
final class Recorder: ObservableObject {
    static let shared = Recorder()

    struct State: Equatable {
        var active = false
        var paused = false
        var lectureId: String?
        var elapsedMs: Int64 = 0
        var level: Float = 0
        /// Set when a recording ends: the UI opens that lecture.
        var finishedId: String?
        /// Key of Localizable.strings.
        var error: String?
    }

    @Published private(set) var state = State()

    private var engine = AVAudioEngine()
    private var file: ExtAudioFileRef?
    /// Seconds of audio written so far.
    private var seconds: Double = 0
    /// Format of the buffers the encoder expects (touched only on writeQueue).
    private var clientFormat: AVAudioFormat?
    private let store = LectureStore.shared
    private let writeQueue = DispatchQueue(label: "recorder")
    private var observers: [NSObjectProtocol] = []
    private var engineObserver: NSObjectProtocol?

    private init() {
        let nc = NotificationCenter.default
        observers.append(nc.addObserver(forName: AVAudioSession.interruptionNotification, object: nil, queue: .main) { [weak self] n in
            self?.interruption(n)
        })
        observers.append(nc.addObserver(forName: AVAudioSession.mediaServicesWereResetNotification, object: nil, queue: .main) { [weak self] _ in
            // The audio system restarted: the old engine is unusable. Build a new one and go on.
            guard let self, self.state.active else { return }
            self.engine = AVAudioEngine()
            self.observeEngine()
            self.restart()
        })
        observeEngine()
    }

    private func observeEngine() {
        if let o = engineObserver { NotificationCenter.default.removeObserver(o) }
        engineObserver = NotificationCenter.default.addObserver(
            forName: .AVAudioEngineConfigurationChange, object: engine, queue: .main
        ) { [weak self] _ in
            // Route change (e.g. headset plugged in): the input format may change, reinstall the tap.
            guard let self, self.state.active, !self.state.paused else { return }
            self.restart()
        }
    }

    // MARK: public

    func start() {
        guard !state.active else { return }
        let l = store.create()
        do {
            try activateSession()
            let format = engine.inputNode.outputFormat(forBus: 0)
            guard Self.isValid(format) else { throw NSError(domain: "Recorder", code: 1) }
            let url = store.dir(l.id).appendingPathComponent(LectureStore.recordingFile)
            store.update(l.id) { $0.audioFile = LectureStore.recordingFile }
            let f = try Self.createFile(url, client: format)
            writeQueue.sync { file = f; clientFormat = format }
            seconds = 0
            try installTap()
            try engine.start()
            state = State(active: true, lectureId: l.id)
        } catch {
            NSLog("record start: \(error)")
            engine.inputNode.removeTap(onBus: 0)
            writeQueue.sync { if let f = file { ExtAudioFileDispose(f) }; file = nil; clientFormat = nil }
            store.delete(l.id)
            try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
            state = State(error: "rec_error")
        }
    }

    func pause() {
        guard state.active, !state.paused else { return }
        engine.inputNode.removeTap(onBus: 0)
        engine.pause()
        state.paused = true
        state.level = 0
    }

    func resume() {
        guard state.active else { return }
        restart()
    }

    func stop() {
        guard state.active else { return }
        engine.inputNode.removeTap(onBus: 0)
        engine.stop()
        writeQueue.sync {
            if let f = file { ExtAudioFileDispose(f) }
            file = nil
            clientFormat = nil
        }
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
        let id = state.lectureId
        if let id { Self.finalize(id, durationMs: Int64(seconds * 1000)) }
        state = State(finishedId: id)
    }

    func consumeFinished() { state.finishedId = nil; state.error = nil }

    #if DEBUG
    /// Screenshots (DemoData): a recording in progress, without using the microphone.
    func demoRecording(elapsedMs: Int64) { state = State(active: true, lectureId: nil, elapsedMs: elapsedMs, level: 0.2) }
    #endif

    /// Ends a recording: the audio goes to Documents and the lecture is ready to transcribe.
    static func finalize(_ id: String, durationMs: Int64) {
        let store = LectureStore.shared
        guard let l = store.get(id) else { return }
        var ms = durationMs
        if ms <= 0, let url = store.audioURL(l), let f = try? AVAudioFile(forReading: url), f.fileFormat.sampleRate > 0 {
            ms = Int64(Double(f.length) / f.fileFormat.sampleRate * 1000)
        }
        store.update(id) { $0.status = .recorded; $0.durationMs = ms }
        store.moveAudioToDocuments(id)
    }

    // MARK: internals

    private static func isValid(_ f: AVAudioFormat) -> Bool { f.sampleRate > 0 && f.channelCount > 0 }

    private func activateSession() throws {
        let session = AVAudioSession.sharedInstance()
        #if compiler(>=6.2)
        try session.setCategory(.playAndRecord, mode: .default, options: [.defaultToSpeaker, .allowBluetoothHFP])
        #else
        try session.setCategory(.playAndRecord, mode: .default, options: [.defaultToSpeaker, .allowBluetooth])
        #endif
        try session.setActive(true)
    }

    private static func createFile(_ url: URL, client: AVAudioFormat) throws -> ExtAudioFileRef {
        var out = AudioStreamBasicDescription()
        out.mSampleRate = client.sampleRate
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

    /// Taps the microphone in the format it actually delivers (format: nil): forcing a format
    /// that differs from the hardware's makes AVAudioEngine raise an exception. If the format
    /// changes (other microphone, other sample rate) the encoder is told, and it resamples.
    private func installTap() throws {
        let input = engine.inputNode
        input.removeTap(onBus: 0)
        try ObjCTry.run {
            input.installTap(onBus: 0, bufferSize: 4096, format: nil) { [weak self] buffer, _ in
                guard let self else { return }
                let n = buffer.frameLength
                let format = buffer.format
                var peak: Float = 0
                if let d = buffer.floatChannelData?[0] {
                    for i in stride(from: 0, to: Int(n), by: 16) { peak = max(peak, abs(d[i])) }
                }
                self.writeQueue.sync {
                    guard let f = self.file, format.sampleRate > 0 else { return }
                    if self.clientFormat != format {
                        var asbd = format.streamDescription.pointee
                        guard ExtAudioFileSetProperty(f, kExtAudioFileProperty_ClientDataFormat,
                                                      UInt32(MemoryLayout<AudioStreamBasicDescription>.size), &asbd) == noErr
                        else { return }
                        self.clientFormat = format
                    }
                    if ExtAudioFileWrite(f, n, buffer.audioBufferList) == noErr { self.seconds += Double(n) / format.sampleRate }
                }
                let ms = Int64(self.seconds * 1000)
                DispatchQueue.main.async {
                    self.state.elapsedMs = ms
                    self.state.level = peak
                }
            }
        }
    }

    /// (Re)starts capturing into the same file. If the microphone is not available (yet),
    /// stays paused: the user can tap Resume.
    private func restart() {
        engine.inputNode.removeTap(onBus: 0)
        engine.stop()
        do {
            try activateSession()
            guard Self.isValid(engine.inputNode.outputFormat(forBus: 0)) else { throw NSError(domain: "Recorder", code: 1) }
            // The input format may have changed (other microphone): the tap tells the encoder.
            try installTap()
            try engine.start()
            state.paused = false
        } catch {
            NSLog("record restart: \(error)")
            engine.inputNode.removeTap(onBus: 0)
            state.paused = true
            state.level = 0
        }
    }

    private func interruption(_ n: Notification) {
        guard state.active,
              let raw = n.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt,
              let type = AVAudioSession.InterruptionType(rawValue: raw) else { return }
        switch type {
        case .began:
            // The system already stopped the engine (call, alarm…): show it as paused.
            engine.inputNode.removeTap(onBus: 0)
            state.paused = true
            state.level = 0
        case .ended:
            // A lecture must not lose minutes: try to resume even without .shouldResume;
            // if the microphone is still busy we stay paused and the user can tap Resume.
            restart()
        @unknown default:
            break
        }
    }
}
