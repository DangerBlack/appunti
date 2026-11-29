import AVFoundation
import SwiftUI
import UniformTypeIdentifiers

struct RootView: View {
    @EnvironmentObject private var recorder: Recorder
    @State private var path: [String] = []
    @State private var message: String?

    var body: some View {
        NavigationStack(path: $path) {
            HomeView(path: $path, message: $message)
                .navigationDestination(for: String.self) { LectureView(id: $0) }
        }
        .fullScreenCover(isPresented: .constant(recorder.state.active)) { RecordView() }
        .onChange(of: recorder.state.finishedId) { _, id in
            if let id { path = [id]; recorder.consumeFinished() }
        }
        .onChange(of: recorder.state.error) { _, e in
            if let e { message = e; recorder.consumeFinished() }
        }
        .alert(message ?? "", isPresented: Binding(get: { message != nil }, set: { if !$0 { message = nil } })) {
            Button("OK", role: .cancel) {}
        }
    }
}

struct HomeView: View {
    @Binding var path: [String]
    @Binding var message: String?
    @EnvironmentObject private var store: LectureStore
    @EnvironmentObject private var recorder: Recorder
    @EnvironmentObject private var tr: TranscriptionController
    @State private var importing = false
    @State private var busy = false

    var body: some View {
        List {
            Section {
                VStack(spacing: 16) {
                    Button(action: record) {
                        Text("record_button")
                            .font(.system(size: store.lectures.isEmpty ? 24 : 20, weight: .bold))
                            .foregroundStyle(.white)
                            .frame(width: store.lectures.isEmpty ? 180 : 140, height: store.lectures.isEmpty ? 180 : 140)
                            .background(Circle().fill(Color.appRed))
                    }
                    .buttonStyle(.plain)
                    if store.lectures.isEmpty {
                        Text("home_hint").multilineTextAlignment(.center).foregroundStyle(.secondary)
                    }
                    Button("import_button") { importing = true }
                    if busy { ProgressView("importing") }
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, store.lectures.isEmpty ? 48 : 12)
                .listRowBackground(Color.clear)
                ModelBanner()
                    .listRowBackground(Color.clear)
            }
            if !store.lectures.isEmpty {
                Section {
                    ForEach(store.lectures) { l in
                        NavigationLink(value: l.id) { LectureRow(lecture: l, live: tr.state.lectureId == l.id ? tr.state : nil) }
                            .accessibilityIdentifier("lecture-\(l.id)")
                    }
                }
            }
        }
        .listStyle(.insetGrouped)
        .navigationTitle("app_name")
        .fileImporter(isPresented: $importing, allowedContentTypes: [.audio]) { result in
            if case .success(let url) = result { importAudio(url) }
        }
    }

    private func record() {
        AVAudioApplication.requestRecordPermission { ok in
            DispatchQueue.main.async {
                if ok { recorder.start() } else { message = NSLocalizedString("perm_mic", comment: "") }
            }
        }
    }

    /// Imports audio recorded with another app: copied into Documents/<title>/.
    private func importAudio(_ url: URL) {
        busy = true
        DispatchQueue.global(qos: .userInitiated).async {
            let access = url.startAccessingSecurityScopedResource()
            defer { if access { url.stopAccessingSecurityScopedResource() } }
            let l = store.create(title: url.deletingPathExtension().lastPathComponent)
            var id: String?
            if let rel = try? store.importAudio(l, from: url),
               let f = try? AVAudioFile(forReading: store.documents.appendingPathComponent(rel)), f.length > 0 {
                let ms = Int64(Double(f.length) / f.fileFormat.sampleRate * 1000)
                store.update(l.id) { $0.audioUri = rel; $0.durationMs = ms; $0.status = .recorded }
                id = l.id
            } else {
                store.delete(l.id)
            }
            DispatchQueue.main.async {
                busy = false
                if let id { path = [id] } else { message = NSLocalizedString("import_failed", comment: "") }
            }
        }
    }
}

struct LectureRow: View {
    let lecture: Lecture
    let live: TranscriptionController.State?

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(lecture.title).font(.headline).lineLimit(2)
            HStack {
                Text(lecture.createdDate, format: .dateTime.weekday().day().month().year())
                Text("· " + formatDuration(lecture.durationMs))
            }
            .font(.subheadline).foregroundStyle(.secondary)
            chip
        }
        .padding(.vertical, 4)
    }

    @ViewBuilder private var chip: some View {
        if let live {
            ProgressView(value: live.progress).tint(.appRed)
        } else {
            switch lecture.status {
            case .transcribed: Text("chip_done").font(.caption).foregroundStyle(.green)
            case .recording: Text("chip_recording").font(.caption).foregroundStyle(.red)
            default:
                if lecture.transcribedMs > 0 {
                    Text(String(format: NSLocalizedString("chip_partial", comment: ""), Int(lecture.progress * 100)))
                        .font(.caption).foregroundStyle(.orange)
                } else {
                    Text("chip_todo").font(.caption).foregroundStyle(.orange)
                }
            }
        }
    }
}

/// Model download status; hidden once the model is ready.
struct ModelBanner: View {
    @EnvironmentObject private var model: ModelStore

    var body: some View {
        switch model.state {
        case .ready, .checking:
            EmptyView()
        case .verifying:
            Label("model_verifying", systemImage: "checkmark.shield")
        case .failed(let msg):
            VStack(alignment: .leading, spacing: 8) {
                Text(msg)
                Button("retry") { model.ensure() }
            }
        case let .downloading(done, total, wifi, noNetwork):
            VStack(alignment: .leading, spacing: 8) {
                Text(String(format: NSLocalizedString("model_downloading", comment: ""), Int(Double(done) / Double(max(total, 1)) * 100)))
                    .font(.headline)
                ProgressView(value: Double(done), total: Double(max(total, 1)))
                Text(String(format: NSLocalizedString("model_downloaded", comment: ""),
                            ByteCountFormatter.string(fromByteCount: done, countStyle: .file),
                            ByteCountFormatter.string(fromByteCount: total, countStyle: .file)))
                    .font(.footnote).foregroundStyle(.secondary)
                if noNetwork {
                    Text("model_no_network").font(.footnote)
                } else if wifi {
                    Text("model_wait_wifi").font(.footnote)
                    Button(String(format: NSLocalizedString("model_use_data", comment: ""),
                                  ByteCountFormatter.string(fromByteCount: total - done, countStyle: .file))) {
                        model.useMobileData()
                    }
                }
                Text("model_can_record").font(.footnote).foregroundStyle(.secondary)
            }
        }
    }
}
