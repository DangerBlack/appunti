import SwiftUI
import UserNotifications

@main
struct AppuntiApp: App {
    @UIApplicationDelegateAdaptor(AppDelegate.self) private var delegate
    @Environment(\.scenePhase) private var phase

    var body: some Scene {
        WindowGroup {
            RootView()
                .environmentObject(LectureStore.shared)
                .environmentObject(ModelStore.shared)
                .environmentObject(Recorder.shared)
                .environmentObject(TranscriptionController.shared)
                .tint(.appTint)
        }
        .onChange(of: phase) { _, p in
            // If a download failed, retry as soon as the app returns to the foreground
            if p == .active && ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] == nil {
                ModelStore.shared.ensure()
                TranscriptionController.shared.resumeIfInterrupted()
            }
        }
    }
}

final class AppDelegate: NSObject, UIApplicationDelegate {
    func application(_ application: UIApplication,
                     didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]? = nil) -> Bool {
        // Unit tests run inside the app: don't start the 650 MB download there.
        if ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] != nil { return true }
        #if DEBUG
        if DemoData.active { DemoData.install(); return true }
        #endif
        Recovery.run()
        ModelStore.shared.ensure()
        return true
    }

    /// iOS relaunched the app because the model download finished in the background.
    func application(_ application: UIApplication, handleEventsForBackgroundURLSession identifier: String,
                     completionHandler: @escaping () -> Void) {
        ModelStore.shared.backgroundCompletion = completionHandler
        ModelStore.shared.ensure()
    }
}

/// At launch no recording or transcription can really be in progress: if the store says
/// otherwise, the app was killed (battery, crash…). Keep the audio recorded so far and
/// mark the transcription as to be resumed.
enum Recovery {
    static func run() {
        let store = LectureStore.shared
        for l in store.lectures {
            switch l.status {
            case .recording:
                Recorder.finalize(l.id, durationMs: 0)
                store.update(l.id) { $0.error = "recovery_interrupted" }
            case .transcribing:
                // Most likely iOS ended the app while transcribing (e.g. memory): say so.
                store.update(l.id) { $0.status = .recorded; $0.error = "tr_interrupted" }
            default:
                break
            }
        }
    }
}

extension Color {
    /// The app's red (#D32F2F): fills behind white text (contrast 5:1).
    static let appRed = Color(red: 0xD3 / 255, green: 0x2F / 255, blue: 0x2F / 255)
    /// Tint for red text and icons: lighter in dark mode for contrast on black.
    static let appTint = Color(UIColor { t in
        t.userInterfaceStyle == .dark
            ? UIColor(red: 0xEF / 255, green: 0x53 / 255, blue: 0x50 / 255, alpha: 1)
            : UIColor(red: 0xD3 / 255, green: 0x2F / 255, blue: 0x2F / 255, alpha: 1)
    })
}
