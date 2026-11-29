import CryptoKit
import Foundation
import Network

/// The transcription model (~650 MB) is not in the app: it is downloaded on first launch
/// (files, sizes and SHA-256 in shared/models.json) with a background URLSession, so the
/// download goes on while the app is closed. Wi-Fi only unless the user allows mobile data.
final class ModelStore: NSObject, ObservableObject, URLSessionDownloadDelegate {
    static let shared = ModelStore()

    struct ModelFile: Decodable { let path: String; let size: Int64; let sha256: String }
    private struct Manifest: Decodable { let baseUrl: String; let files: [ModelFile] }

    enum State: Equatable {
        case checking
        case downloading(done: Int64, total: Int64, waitingForWifi: Bool, noNetwork: Bool)
        case verifying
        case ready
        case failed(String)
    }

    @Published private(set) var state: State = .checking

    let files: [ModelFile]
    let baseUrl: String
    var total: Int64 { files.reduce(0) { $0 + $1.size } }
    let dir: URL

    private var received: [String: Int64] = [:]
    private var running = false
    private var mobileData = UserDefaults.standard.bool(forKey: "model.mobileData")
    private var path: NWPath?
    private let monitor = NWPathMonitor()
    private let queue = DispatchQueue(label: "model")
    /// Set by the app delegate when iOS relaunches the app for finished background downloads.
    var backgroundCompletion: (() -> Void)?

    private lazy var wifiSession = makeSession("org.appunti.model.wifi", cellular: false)
    private lazy var anySession = makeSession("org.appunti.model.any", cellular: true)

    private override init() {
        let url = Bundle.main.url(forResource: "models", withExtension: "json")!
        let m = try! JSONDecoder().decode(Manifest.self, from: Data(contentsOf: url))
        files = m.files
        baseUrl = m.baseUrl
        var d = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("models", isDirectory: true)
        try? FileManager.default.createDirectory(at: d, withIntermediateDirectories: true)
        var values = URLResourceValues()
        values.isExcludedFromBackup = true // re-downloadable, keep it out of iCloud backups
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

    /// Call at startup and when the app returns to the foreground: downloads if needed. Idempotent.
    func ensure() {
        if demo { return }
        queue.async { self.start() }
    }

    #if DEBUG
    /// Screenshots (DemoData): show a state without downloading anything.
    func demoState(_ s: State) { demo = true; state = s }
    #endif
    private var demo = false

    func useMobileData() {
        queue.async {
            self.mobileData = true
            UserDefaults.standard.set(true, forKey: "model.mobileData")
            self.wifiSession.invalidateAndCancel()
            self.running = false
            self.start()
        }
    }

    private func set(_ s: State) { DispatchQueue.main.async { self.state = s } }

    private func start() {
        if isReady { set(.ready); return }
        if running { return }
        running = true
        let session = mobileData ? anySession : wifiSession
        session.getAllTasks { tasks in
            self.queue.async {
                let busy = Set(tasks.compactMap { $0.taskDescription })
                var missing = false
                for f in self.files {
                    let url = self.file(f.path)
                    let size = (try? FileManager.default.attributesOfItem(atPath: url.path))?[.size] as? Int64
                    if size == f.size { self.received[f.path] = f.size; continue }
                    missing = true
                    if busy.contains(f.path) { continue }
                    let task = session.downloadTask(with: URL(string: self.baseUrl + "/" + f.path)!)
                    task.taskDescription = f.path
                    task.resume()
                }
                if missing { self.publishProgress() } else { self.verify() }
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
            noNetwork: p?.status != .satisfied
        ))
    }

    private func verify() {
        set(.verifying)
        for f in files {
            guard sha256(file(f.path)) == f.sha256 else {
                try? FileManager.default.removeItem(at: file(f.path))
                received[f.path] = 0
                running = false
                set(.failed(NSLocalizedString("model_corrupt", comment: "")))
                return
            }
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
        guard let p = downloadTask.taskDescription,
              let http = downloadTask.response as? HTTPURLResponse, http.statusCode == 200 else { return }
        let dest = file(p)
        try? FileManager.default.createDirectory(at: dest.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? FileManager.default.removeItem(at: dest)
        do { try FileManager.default.moveItem(at: location, to: dest) } catch { NSLog("model move: \(error)") }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        queue.async {
            if let error, (error as NSError).code != NSURLErrorCancelled {
                NSLog("model download \(task.taskDescription ?? ""): \(error)")
            }
            // Restart missing files (or verify once everything is there).
            session.getAllTasks { tasks in
                self.queue.async {
                    if tasks.contains(where: { $0.state == .running }) { return }
                    self.running = false
                    if error != nil && (error as NSError?)?.code != NSURLErrorCancelled {
                        // Retry a little later rather than spinning on a failing server
                        self.queue.asyncAfter(deadline: .now() + 30) { self.start() }
                    } else {
                        self.start()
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
