import AVFoundation
import SwiftUI
import UniformTypeIdentifiers

/// A message for the user: short title, explanation, and optionally a button to open Settings.
struct AppAlert: Identifiable {
    let id = UUID()
    var title: String
    var message: String
    var openSettings = false
}

struct RootView: View {
    @EnvironmentObject private var recorder: Recorder
    @State private var path: [String] = []
    @State private var alert: AppAlert?

    var body: some View {
        NavigationStack(path: $path) {
            HomeView(path: $path, alert: $alert)
                .navigationDestination(for: String.self) { LectureView(id: $0) }
        }
        .fullScreenCover(isPresented: .constant(recorder.state.active)) { RecordView() }
        .onChange(of: recorder.state.finishedId) { _, id in
            if let id { path = [id]; recorder.consumeFinished() }
        }
        .onChange(of: recorder.state.error) { _, e in
            if let e {
                alert = AppAlert(title: NSLocalizedString("rec_error_title", comment: ""), message: NSLocalizedString(e, comment: ""))
                recorder.consumeFinished()
            }
        }
        .alert(item: $alert) { a in
            if a.openSettings {
                return Alert(
                    title: Text(a.title), message: Text(a.message),
                    primaryButton: .default(Text("open_settings")) {
                        if let url = URL(string: UIApplication.openSettingsURLString) { UIApplication.shared.open(url) }
                    },
                    secondaryButton: .cancel(Text("cancel")))
            }
            return Alert(title: Text(a.title), message: Text(a.message), dismissButton: .default(Text("ok")))
        }
    }
}

struct HomeView: View {
    @Binding var path: [String]
    @Binding var alert: AppAlert?
    @EnvironmentObject private var store: LectureStore
    @EnvironmentObject private var recorder: Recorder
    @EnvironmentObject private var tr: TranscriptionController
    @State private var importing = false
    @State private var busy = false
    @State private var showAbout = false
    @State private var renaming: Lecture?
    @State private var newTitle = ""
    @State private var removing: Lecture?
    @ScaledMetric(relativeTo: .title) private var bigButton: CGFloat = 160
    @ScaledMetric(relativeTo: .title) private var smallButton: CGFloat = 120

    var body: some View {
        List {
            Section {
                VStack(spacing: 16) {
                    Button(action: record) {
                        Text("record_button")
                            .font(.title2.bold())
                            .multilineTextAlignment(.center)
                            .minimumScaleFactor(0.6)
                            .foregroundStyle(.white)
                            .padding(12)
                            .frame(width: min(store.lectures.isEmpty ? bigButton : smallButton, 260),
                                   height: min(store.lectures.isEmpty ? bigButton : smallButton, 260))
                            .background(Circle().fill(Color.appRed))
                    }
                    .buttonStyle(.borderless)
                    .accessibilityHint(Text("record_hint_a11y"))
                    if store.lectures.isEmpty {
                        Text("home_hint").multilineTextAlignment(.center).foregroundStyle(.secondary)
                    }
                    if busy { ProgressView("importing") }
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, store.lectures.isEmpty ? 32 : 8)
                .listRowBackground(Color.clear)
            }
            ModelSection()
            if !store.lectures.isEmpty {
                Section {
                    ForEach(store.lectures) { l in
                        NavigationLink(value: l.id) { LectureRow(lecture: l, live: tr.state.lectureId == l.id ? tr.state : nil) }
                            .accessibilityIdentifier("lecture-\(l.id)")
                            .swipeActions {
                                Button(role: .destructive) { removing = l } label: { Label("remove", systemImage: "trash") }
                                    .disabled(tr.state.lectureId == l.id)
                            }
                            .contextMenu {
                                Button { newTitle = l.title; renaming = l } label: { Label("rename", systemImage: "pencil") }
                                if let url = store.audioURL(l) {
                                    ShareLink(item: url) { Label("share_audio", systemImage: "waveform") }
                                }
                                Button(role: .destructive) { removing = l } label: { Label("remove", systemImage: "trash") }
                                    .disabled(tr.state.lectureId == l.id)
                            }
                    }
                } header: {
                    Text("lectures")
                }
            }
        }
        .listStyle(.insetGrouped)
        .navigationTitle("app_name")
        .toolbar {
            ToolbarItem(placement: .topBarLeading) {
                Button { showAbout = true } label: { Image(systemName: "info.circle") }
                    .accessibilityLabel(Text("about"))
                    .accessibilityIdentifier("about")
            }
            ToolbarItem(placement: .topBarTrailing) {
                Button { importing = true } label: { Image(systemName: "square.and.arrow.down") }
                    .accessibilityLabel(Text("import_button"))
            }
        }
        .sheet(isPresented: $showAbout) { AboutView() }
        .fileImporter(isPresented: $importing, allowedContentTypes: [.audio]) { result in
            if case .success(let url) = result { importAudio(url) }
        }
        .alert("rename", isPresented: Binding(get: { renaming != nil }, set: { if !$0 { renaming = nil } })) {
            TextField("lecture_name", text: $newTitle)
            Button("save") {
                if let id = renaming?.id { let t = newTitle; DispatchQueue.global().async { store.rename(id, to: t) } }
            }
            Button("cancel", role: .cancel) {}
        }
        .confirmationDialog("remove_title", isPresented: Binding(get: { removing != nil }, set: { if !$0 { removing = nil } }),
                            titleVisibility: .visible, presenting: removing) { l in
            Button("remove_keep_files") { store.delete(l.id) }
            Button("delete_with_files", role: .destructive) { store.delete(l.id, files: true) }
        } message: { _ in Text("remove_text") }
    }

    private func record() {
        switch AVAudioApplication.shared.recordPermission {
        case .granted:
            recorder.start()
        case .denied:
            micDenied()
        default:
            AVAudioApplication.requestRecordPermission { ok in
                DispatchQueue.main.async { if ok { recorder.start() } else { micDenied() } }
            }
        }
    }

    private func micDenied() {
        alert = AppAlert(title: NSLocalizedString("perm_mic_title", comment: ""),
                         message: NSLocalizedString("perm_mic", comment: ""), openSettings: true)
    }

    /// Imports audio recorded with another app: copied into Documents/<folder>/.
    private func importAudio(_ url: URL) {
        busy = true
        DispatchQueue.global(qos: .userInitiated).async {
            let access = url.startAccessingSecurityScopedResource()
            defer { if access { url.stopAccessingSecurityScopedResource() } }
            let l = store.create(title: url.deletingPathExtension().lastPathComponent)
            var id: String?
            if let rel = try? store.importAudio(l, from: url),
               let f = try? AVAudioFile(forReading: store.documents.appendingPathComponent(rel)),
               f.length > 0, f.fileFormat.sampleRate > 0 {
                let ms = Int64(Double(f.length) / f.fileFormat.sampleRate * 1000)
                store.update(l.id) { $0.audioUri = rel; $0.durationMs = ms; $0.status = .recorded }
                id = l.id
            } else {
                try? FileManager.default.removeItem(at: store.folder(l))
                store.delete(l.id)
            }
            DispatchQueue.main.async {
                busy = false
                if let id { path = [id] } else {
                    alert = AppAlert(title: NSLocalizedString("import_failed_title", comment: ""),
                                     message: NSLocalizedString("import_failed", comment: ""))
                }
            }
        }
    }
}

struct LectureRow: View {
    let lecture: Lecture
    let live: TranscriptionController.State?

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(lecture.title).font(.headline).lineLimit(3)
            Text("\(lecture.createdDate.formatted(.dateTime.weekday().day().month().year())) · \(formatDuration(lecture.durationMs))")
                .font(.subheadline).foregroundStyle(.secondary)
            status
        }
        .padding(.vertical, 4)
        .accessibilityElement(children: .combine)
    }

    @ViewBuilder private var status: some View {
        if let live {
            ProgressView(value: live.progress) { Text("tr_running").font(.caption) }
                .tint(.appRed)
                .accessibilityValue(Text("\(Int(live.progress * 100))%"))
        } else {
            switch lecture.status {
            case .transcribed:
                Label("status_done", systemImage: "checkmark.circle.fill").font(.caption).foregroundStyle(.green)
            case .recording:
                Label("status_recording", systemImage: "record.circle").font(.caption).foregroundStyle(Color.appRed)
            default:
                if lecture.transcribedMs > 0 {
                    Label(String(format: NSLocalizedString("status_partial", comment: ""), Int(lecture.progress * 100) as CVarArg),
                          systemImage: "pause.circle").font(.caption).foregroundStyle(.orange)
                } else {
                    Label("status_todo", systemImage: "waveform").font(.caption).foregroundStyle(.orange)
                }
            }
        }
    }
}

/// The speech model: asks before downloading (size shown), then shows progress. Hidden when ready.
struct ModelSection: View {
    @EnvironmentObject private var model: ModelStore
    @State private var later = false

    var body: some View {
        switch model.state {
        case .ready, .checking:
            EmptyView()
        case .needsConsent:
            if later {
                Section {
                    Button(String(format: NSLocalizedString("model_download_size", comment: ""), size(model.total))) { model.accept() }
                }
            } else {
                Section {
                    VStack(alignment: .leading, spacing: 8) {
                        Text("model_consent_title").font(.headline)
                        Text(String(format: NSLocalizedString("model_consent_text", comment: ""), size(model.total)))
                            .font(.subheadline).foregroundStyle(.secondary)
                    }
                    Button(String(format: NSLocalizedString("model_download_size", comment: ""), size(model.total))) { model.accept() }
                    Button("not_now") { later = true }.foregroundStyle(.secondary)
                } footer: { Text("model_can_record") }
            }
        case .noSpace(let needed):
            Section {
                Text(String(format: NSLocalizedString("model_no_space", comment: ""), size(needed)))
                Button("retry") { model.retry() }
            }
        case .verifying:
            Section { Label("model_verifying", systemImage: "checkmark.shield") }
        case .failed(let msg):
            Section {
                Text(LocalizedStringKey(msg))
                Button("retry") { model.retry() }
            }
        case let .downloading(done, total, wifi, noNetwork):
            Section {
                VStack(alignment: .leading, spacing: 8) {
                    Text("model_downloading").font(.headline)
                    ProgressView(value: Double(done), total: Double(max(total, 1)))
                        .accessibilityValue(Text("\(Int(Double(done) / Double(max(total, 1)) * 100))%"))
                    Text(String(format: NSLocalizedString("model_downloaded", comment: ""), size(done), size(total)))
                        .font(.footnote).foregroundStyle(.secondary)
                    if noNetwork {
                        Text("model_no_network").font(.footnote)
                    } else if wifi {
                        Text("model_wait_wifi").font(.footnote)
                    }
                }
                if wifi && !noNetwork {
                    Button(String(format: NSLocalizedString("model_use_data", comment: ""), size(total - done))) {
                        model.useMobileData()
                    }
                }
            } footer: { Text("model_can_record") }
        }
    }

    private func size(_ b: Int64) -> String { ByteCountFormatter.string(fromByteCount: b, countStyle: .file) }
}
