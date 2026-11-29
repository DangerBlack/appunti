import CryptoKit
import Foundation
import Network

/// The transcription model (~670 MB) is not in the app: it is downloaded after the user agrees
/// (App Review 4.2.3: the size is shown and the user is asked first). Files, sizes and SHA-256
/// come from shared/models.json. A background URLSession keeps downloading while the app is
/// closed; Wi-Fi only unless the user allows mobile data.
final class ModelStore: NSObject, ObservableObject, URLSessionDownloadDelegate {
    static let shared = ModelStore()

    struct ModelFile: Decodable { let path: String; let size: Int64; let sha256: String }
    private struct Manifest: Decodable { let baseUrl: String; let files: [ModelFile] }

    enum State: Equatable {
        case checking
        /// Not downloaded yet and the user has not agreed to download it.
        case needsConsent
        /// Not enough free space: [needed] bytes more are required.
        case noSpace(needed: Int64)
        case downloading(done: Int64, total: Int64, waitingForWifi: Bool, noNetwork: Bool)
        case verifying
        case ready
        /// [message] is a key of Localizable.strings.
        case failed(message: String)
    }

    @Published private(set) var state: State = .checking

    let files: [ModelFile]
    let baseUrl: String
    var total: Int64 { files.reduce(0) { $0 + $1.size } }
    let dir: URL

    private let defaults = UserDefaults.standard
    private var received: [String: Int64] = [:]
    private var running = false
    private var failures = 0
    private var failedTask = false
    private var mobileData: Bool
    private var path: NWPath?
    private let monitor = NWPathMonitor()
    private let queue = DispatchQueue(label: "model")
    private var demo = false
    /// The session in use: callbacks from a session replaced by "Use Mobile Data" are ignored.
    private var current: URLSession?
    /// Set by the app delegate when iOS relaunches the app for finished background downloads.
    var backgroundCompletion: (() -> Void)?

    private lazy var wifiSession = makeSession("org.appunti.model.wifi", cellular: false)
    private lazy var anySession = makeSession("org.appunti.model.any", cellular: true)

    private override init() {
        let url = Bundle.main.url(forResource: "models", withExtension: "json")!
        let m = try! JSONDecoder().decode(Manifest.self, from: Data(contentsOf: url))
        files = m.files
        baseUrl = m.baseUrl
        mobileData = UserDefaults.standard.bool(forKey: "model.mobileData")
        var d = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("models", isDirectory: true)
        try? FileManager.default.createDirectory(at: d, withIntermediateDirectories: true)
        var values = URLResourceValues()
        values.isExcludedFromBackup = true // re-downloadable: keep it out of backups
        try? d.setResourceValues(values)
        dir = d
        super.init()
        monitor.pathUpdateHandler = { [weak self] p in
            self?.queue.async { self?.path = p; self?.publishProgress() }
        }
        monitor.start(queue: queue)
    }

    private func makeSession(_ id: String, cellular: Bool) -> URLSession {
        let c = URLSessionConfiguration.background(withIdentifier: id)
        c.allowsCellularAccess = cellular
        c.allowsExpensiveNetworkAccess = cellular
        c.allowsConstrainedNetworkAccess = cellular
        c.isDiscretionary = false
        c.sessionSendsLaunchEvents = true
        return URLSession(configuration: c, delegate: self, delegateQueue: nil)
    }

    func file(_ path: String) -> URL { dir.appendingPathComponent(path) }
    private var okMarker: URL { dir.appendingPathComponent("ok-v1") }
    var isReady: Bool { FileManager.default.fileExists(atPath: okMarker.path) }
    var consented: Bool { defaults.bool(forKey: "model.consent") }

    #if DEBUG
    /// Screenshots (DemoData): show a state without downloading anything.
    func demoState(_ s: State) { demo = true; state = s }
    #endif

    /// Call at startup and when the app returns to the foreground. Downloads only after consent. Idempotent.
    func ensure() {
        if demo { return }
        queue.async { self.start() }
    }

    /// The user agreed to download the model.
    func accept() {
        defaults.set(true, forKey: "model.consent")
        retry()
    }

    func retry() {
        queue.async {
            self.failures = 0
            self.start()
        }
    }

    func useMobileData() {
        queue.async {
            self.mobileData = true
            self.defaults.set(true, forKey: "model.mobileData")
            self.wifiSession.invalidateAndCancel()
            self.running = false
            self.start()
        }
    }

    private func set(_ s: State) { DispatchQueue.main.async { self.state = s } }

    private func sizeOnDisk(_ f: ModelFile) -> Int64 {
        ((try? FileManager.default.attributesOfItem(atPath: file(f.path).path))?[.size] as? Int64) ?? 0
    }

    private func start() {
        if isReady { set(.ready); return }
        if !consented { set(.needsConsent); return }
        if running { return }

        // Enough free space? (remaining download + 200 MB margin for the system)
        let missing = files.reduce(Int64(0)) { $0 + ($1.size - min(sizeOnDisk($1), $1.size)) }
        let free = (try? dir.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey]))?
            .volumeAvailableCapacityForImportantUsage ?? .max
        let needed = missing + 200_000_000
        if free < needed { set(.noSpace(needed: needed - free)); return }

        running = true
        failedTask = false
        let session = mobileData ? anySession : wifiSession
        current = session
        session.getAllTasks { tasks in
            self.queue.async {
                let busy = Set(tasks.compactMap { $0.taskDescription })
                var pending = false
                for f in self.files {
                    if self.sizeOnDisk(f) == f.size { self.received[f.path] = f.size; continue }
                    pending = true
                    if busy.contains(f.path) { continue }
                    let task = session.downloadTask(with: URL(string: self.baseUrl + "/" + f.path)!)
                    task.taskDescription = f.path
                    task.resume()
                }
                if pending { self.publishProgress() } else { self.verify() }
            }
        }
    }

    private func publishProgress() {
        guard running, !isReady else { return }
        let done = files.reduce(Int64(0)) { $0 + min(received[$1.path] ?? 0, $1.size) }
        let p = path
        set(.downloading(
            done: done, total: total,
            waitingForWifi: !mobileData && p?.status == .satisfied && p?.isExpensive == true,
            noNetwork: p != nil && p?.status != .satisfied
        ))
    }

    private func verify() {
        set(.verifying)
        for f in files where sha256(file(f.path)) != f.sha256 {
            try? FileManager.default.removeItem(at: file(f.path))
            received[f.path] = 0
            running = false
            set(.failed(message: "model_corrupt"))
            return
        }
        FileManager.default.createFile(atPath: okMarker.path, contents: Data("1".utf8))
        running = false
        set(.ready)
    }

    private func sha256(_ url: URL) -> String? {
        guard let h = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? h.close() }
        var hasher = SHA256()
        while let chunk = try? h.read(upToCount: 4 << 20), !chunk.isEmpty {
            hasher.update(data: chunk)
        }
        return hasher.finalize().map { String(format: "%02x", $0) }.joined()
    }

    // ---- URLSessionDownloadDelegate ----

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didWriteData bytesWritten: Int64,
                    totalBytesWritten: Int64, totalBytesExpectedToWrite: Int64) {
        guard let p = downloadTask.taskDescription else { return }
        queue.async {
            self.received[p] = totalBytesWritten
            self.publishProgress()
        }
    }

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didFinishDownloadingTo location: URL) {
        // The temporary file is deleted when this method returns: move it now.
        guard let p = downloadTask.taskDescription else { return }
        guard let http = downloadTask.response as? HTTPURLResponse, http.statusCode == 200 else {
            NSLog("model download \(p): HTTP \((downloadTask.response as? HTTPURLResponse)?.statusCode ?? 0)")
            queue.sync { failedTask = true; received[p] = 0 }
            return
        }
        let dest = file(p)
        try? FileManager.default.createDirectory(at: dest.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? FileManager.default.removeItem(at: dest)
        do { try FileManager.default.moveItem(at: location, to: dest) } catch {
            NSLog("model move: \(error)")
            queue.sync { failedTask = true }
        }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        let cancelled = (error as NSError?)?.code == NSURLErrorCancelled
        queue.async {
            guard session === self.current else { return }
            if let error, !cancelled {
                NSLog("model download \(task.taskDescription ?? ""): \(error)")
                self.failedTask = true
            }
            session.getAllTasks { tasks in
                self.queue.async {
                    if tasks.contains(where: { $0.state == .running }) { return }
                    self.running = false
                    if cancelled { return }
                    if self.failedTask {
                        // Server or network error: wait longer each time, then tell the user.
                        self.failures += 1
                        if self.failures >= 4 {
                            self.set(.failed(message: "model_download_failed"))
                            return
                        }
                        self.queue.asyncAfter(deadline: .now() + 30 * pow(2, Double(self.failures - 1))) { self.start() }
                    } else {
                        self.failures = 0
                        self.start() // next missing file, or verify
                    }
                }
            }
        }
    }

    func urlSessionDidFinishEvents(forBackgroundURLSession session: URLSession) {
        DispatchQueue.main.async {
            self.backgroundCompletion?()
            self.backgroundCompletion = nil
        }
    }
}
