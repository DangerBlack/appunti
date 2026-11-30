import AVFoundation
import SherpaOnnxC

/// Parakeet TDT 0.6B v3 (multilingual, with punctuation) via sherpa-onnx, with the Silero VAD
/// splitting the audio at pauses: each speech block (max ~20 s) is transcribed and delivered
/// immediately, so completed work is never lost. Same settings as the Android app.
final class Transcriber {
    static let window = 512

    // sherpa-onnx C API handles (the Swift wrapper crashes with fatalError if loading fails;
    // here a failure becomes an error the user can read).
    private let recognizer: OpaquePointer
    private let vad: OpaquePointer

    enum Failure: Error { case cannotDecode, cannotLoadModel }

    init(modelDir: URL, threads: Int) throws {
        let encoder = modelDir.appendingPathComponent("parakeet/encoder.int8.onnx").path
        let decoder = modelDir.appendingPathComponent("parakeet/decoder.int8.onnx").path
        let joiner = modelDir.appendingPathComponent("parakeet/joiner.int8.onnx").path
        let tokens = modelDir.appendingPathComponent("parakeet/tokens.txt").path
        let vadModel = modelDir.appendingPathComponent("vad/silero_vad.onnx").path

        let transducer = sherpaOnnxOfflineTransducerModelConfig(encoder: encoder, decoder: decoder, joiner: joiner)
        let model = sherpaOnnxOfflineModelConfig(
            tokens: tokens, transducer: transducer, numThreads: threads, modelType: "nemo_transducer")
        var config = sherpaOnnxOfflineRecognizerConfig(
            featConfig: sherpaOnnxFeatureConfig(sampleRate: SAMPLE_RATE, featureDim: 80),
            modelConfig: model, decodingMethod: "greedy_search")
        guard let r = SherpaOnnxCreateOfflineRecognizer(&config) else { throw Failure.cannotLoadModel }

        let silero = sherpaOnnxSileroVadModelConfig(
            model: vadModel, threshold: 0.45, minSilenceDuration: 0.5, minSpeechDuration: 0.25,
            windowSize: Self.window, maxSpeechDuration: 20)
        var vadConfig = sherpaOnnxVadModelConfig(sileroVad: silero, sampleRate: Int32(SAMPLE_RATE), numThreads: 1)
        guard let v = SherpaOnnxCreateVoiceActivityDetector(&vadConfig, 60) else {
            SherpaOnnxDestroyOfflineRecognizer(r)
            throw Failure.cannotLoadModel
        }
        recognizer = r
        vad = v
    }

    deinit {
        SherpaOnnxDestroyVoiceActivityDetector(vad)
        SherpaOnnxDestroyOfflineRecognizer(recognizer)
    }

    /// - Parameters:
    ///   - fromSample: resume from here (16 kHz samples) after an interruption
    ///   - onSegment: called for each transcribed block
    ///   - onProgress: samples processed so far (from the start of the file)
    func run(
        url: URL,
        fromSample: Int64,
        isCancelled: () -> Bool,
        onSegment: (Segment) -> Void,
        onProgress: (Int64) -> Void
    ) throws {
        SherpaOnnxVoiceActivityDetectorReset(vad)
        let file = try AVAudioFile(forReading: url)
        let inFormat = file.processingFormat
        let outFormat = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: Double(SAMPLE_RATE), channels: 1, interleaved: false)!
        guard let converter = AVAudioConverter(from: inFormat, to: outFormat) else { throw Failure.cannotDecode }

        // Skip the part already transcribed
        var position: Int64 = 0
        if fromSample > 0 {
            let frame = AVAudioFramePosition(Double(fromSample) * inFormat.sampleRate / Double(SAMPLE_RATE))
            file.framePosition = min(frame, file.length)
            position = fromSample
        }
        let offset = position

        let inCapacity: AVAudioFrameCount = 16_384
        let inBuf = AVAudioPCMBuffer(pcmFormat: inFormat, frameCapacity: inCapacity)!
        let outBuf = AVAudioPCMBuffer(
            pcmFormat: outFormat,
            frameCapacity: AVAudioFrameCount(Double(inCapacity) * Double(SAMPLE_RATE) / inFormat.sampleRate) + 2048)!
        var window: [Float] = []
        window.reserveCapacity(Self.window)
        var lastReport: Int64 = 0
        var eof = false

        func drain() {
            while SherpaOnnxVoiceActivityDetectorEmpty(vad) == 0 {
                guard let seg = SherpaOnnxVoiceActivityDetectorFront(vad) else { break }
                let start = Int64(seg.pointee.start)
                let samples = Array(UnsafeBufferPointer(start: seg.pointee.samples, count: Int(seg.pointee.n)))
                SherpaOnnxDestroySpeechSegment(seg)
                SherpaOnnxVoiceActivityDetectorPop(vad)
                if let s = recognize(samples, start: offset + start) { onSegment(s) }
                if isCancelled() { return }
            }
        }

        while !eof {
            if isCancelled() { return }
            try autoreleasepool {
                outBuf.frameLength = 0
                var error: NSError?
                let status = converter.convert(to: outBuf, error: &error) { _, outStatus in
                    do { try file.read(into: inBuf, frameCount: inCapacity) } catch {
                        outStatus.pointee = .endOfStream
                        return nil
                    }
                    if inBuf.frameLength == 0 {
                        outStatus.pointee = .endOfStream
                        return nil
                    }
                    outStatus.pointee = .haveData
                    return inBuf
                }
                if status == .error { throw error ?? Failure.cannotDecode }
                if status == .endOfStream { eof = true }

                let n = Int(outBuf.frameLength)
                guard n > 0, let data = outBuf.floatChannelData?[0] else { return }
                for i in 0..<n {
                    window.append(data[i])
                    if window.count == Self.window {
                        SherpaOnnxVoiceActivityDetectorAcceptWaveform(vad, window, Int32(window.count))
                        window.removeAll(keepingCapacity: true)
                        drain()
                        if isCancelled() { return }
                    }
                }
                position += Int64(n)
                if position - lastReport > Int64(SAMPLE_RATE) {
                    lastReport = position
                    onProgress(position)
                }
            }
        }
        if isCancelled() { return }
        if !window.isEmpty { SherpaOnnxVoiceActivityDetectorAcceptWaveform(vad, window, Int32(window.count)) }
        SherpaOnnxVoiceActivityDetectorFlush(vad)
        drain()
        onProgress(position)
    }

    private func recognize(_ samples: [Float], start: Int64) -> Segment? {
        if samples.isEmpty { return nil }
        guard let stream = SherpaOnnxCreateOfflineStream(recognizer) else { return nil }
        defer { SherpaOnnxDestroyOfflineStream(stream) }
        SherpaOnnxAcceptWaveformOffline(stream, Int32(SAMPLE_RATE), samples, Int32(samples.count))
        SherpaOnnxDecodeOfflineStream(recognizer, stream)
        guard let result = SherpaOnnxGetOfflineStreamResult(stream) else { return nil }
        defer { SherpaOnnxDestroyOfflineRecognizerResult(result) }
        let text = result.pointee.text.map { String(cString: $0) } ?? ""
        return Segment(s: start, e: start + Int64(samples.count), t: text.trimmingCharacters(in: .whitespacesAndNewlines))
    }
}
