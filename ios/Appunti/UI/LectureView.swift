import AVFoundation
import SwiftUI
import UIKit

struct LectureView: View {
    let id: String
    @EnvironmentObject private var store: LectureStore
    @EnvironmentObject private var tr: TranscriptionController
    @EnvironmentObject private var model: ModelStore
    @Environment(\.dismiss) private var dismiss
    @StateObject private var player = Player()
    @State private var paragraphs: [Paragraph] = []
    @State private var renaming = false
    @State private var newTitle = ""
    @State private var editing: Paragraph?
    @State private var fixing = false
    @State private var confirmRemove = false

    private var lecture: Lecture? { store.lectures.first { $0.id == id } }
    private var live: Bool { tr.state.lectureId == id }

    var body: some View {
        Group {
            if let l = lecture { content(l) } else { ContentUnavailableView("lecture_missing", systemImage: "doc.questionmark") }
        }
        .navigationBarTitleDisplayMode(.inline)
        .task(id: tr.state.segments) { reload() }
        .onAppear { reload() }
        .onDisappear { player.stop() }
    }

    @ViewBuilder private func content(_ l: Lecture) -> some View {
        List {
            Section {
                VStack(alignment: .leading, spacing: 6) {
                    Text(l.title).font(.title2.bold())
                    Text(l.createdDate, format: .dateTime.weekday(.wide).day().month(.wide).hour().minute())
                        .foregroundStyle(.secondary)
                }
                .accessibilityElement(children: .combine)
                if let e = l.errorText {
                    Label(e, systemImage: "exclamationmark.triangle").foregroundStyle(.orange)
                }
                if let url = store.audioURL(l) {
                    PlayerRow(player: player, url: url, durationMs: l.durationMs)
                        .onAppear { player.title = l.title }
                }
            }

            transcriptionSection(l)

            if !paragraphs.isEmpty {
                Section {
                    ForEach(paragraphs) { p in
                        VStack(alignment: .leading, spacing: 6) {
                            HStack {
                                Button { player.play(at: p.startMs) } label: {
                                    Label(clock(p.startMs), systemImage: "play.fill")
                                        .font(.footnote.monospacedDigit())
                                        .frame(minHeight: 44)
                                }
                                .buttonStyle(.borderless)
                                .accessibilityLabel(Text(String(format: NSLocalizedString("play_from", comment: ""), spokenDuration(p.startMs))))
                                Spacer()
                                Button { editing = p } label: {
                                    Image(systemName: "pencil").frame(minWidth: 44, minHeight: 44)
                                }
                                .buttonStyle(.borderless)
                                .accessibilityLabel(Text("fix_paragraph"))
                            }
                            Text(p.text).textSelection(.enabled)
                            if p.edited != nil {
                                Text("edited").font(.caption).foregroundStyle(.secondary)
                            }
                        }
                        .padding(.vertical, 2)
                    }
                } header: {
                    Text("transcript")
                } footer: {
                    Text("detail_hint")
                }
            }

            Section {
                if let url = store.audioURL(l) {
                    ShareLink(item: url) { Label("share_audio", systemImage: "waveform") }
                }
                Text(String(format: NSLocalizedString("files_location", comment: ""), UIDevice.current.model, store.folderName(l)))
                    .font(.footnote).foregroundStyle(.secondary)
                Button(role: .destructive) { player.stop(); confirmRemove = true } label: { Label("remove_lecture", systemImage: "trash") }
                    .disabled(live)
            }
        }
        .toolbar {
            ToolbarItemGroup(placement: .topBarTrailing) {
                if !paragraphs.isEmpty {
                    ShareLink(item: Transcript.plainText(title: l.title, paragraphs)) { Image(systemName: "square.and.arrow.up") }
                        .accessibilityLabel(Text("share_text"))
                }
                Menu {
                    Button { newTitle = l.title; renaming = true } label: { Label("rename", systemImage: "pencil") }
                    if !paragraphs.isEmpty {
                        Button { fixing = true } label: { Label("fix_word", systemImage: "character.cursor.ibeam") }
                        Button { UIPasteboard.general.string = Transcript.plainText(title: l.title, paragraphs) } label: {
                            Label("copy_text", systemImage: "doc.on.doc")
                        }
                    }
                } label: { Image(systemName: "ellipsis.circle") }
                .accessibilityLabel(Text("more"))
            }
        }
        .alert("rename", isPresented: $renaming) {
            TextField("lecture_name", text: $newTitle)
            Button("save") { let t = newTitle; DispatchQueue.global().async { store.rename(id, to: t) } }
            Button("cancel", role: .cancel) {}
        }
        .sheet(item: $editing) { p in EditParagraphView(lectureId: id, paragraph: p) { reload() } }
        .sheet(isPresented: $fixing) { FixWordView(lectureId: id, paragraphs: paragraphs) { reload() } }
        .confirmationDialog("remove_title", isPresented: $confirmRemove, titleVisibility: .visible) {
            Button("remove_keep_files") { store.delete(id); dismiss() }
            Button("delete_with_files", role: .destructive) { store.delete(id, files: true); dismiss() }
        } message: { Text("remove_text") }
    }

    @ViewBuilder private func transcriptionSection(_ l: Lecture) -> some View {
        if live {
            Section {
                VStack(alignment: .leading, spacing: 8) {
                    Text(LocalizedStringKey(tr.state.loadingModel ? "tr_preparing" : "tr_running")).font(.headline)
                    ProgressView(value: tr.state.progress)
                        .accessibilityValue(Text("\(Int(tr.state.progress * 100))%"))
                    if let r = tr.state.remainingSec {
                        Text(String(format: NSLocalizedString("tr_remaining", comment: ""), minutes(r))).font(.footnote)
                    }
                    if #available(iOS 26.0, *) {
                        Text("tr_keep_open_bg").font(.footnote).foregroundStyle(.secondary)
                    } else {
                        Text("tr_keep_open").font(.footnote).foregroundStyle(.secondary)
                    }
                }
                Button("tr_stop", role: .destructive) { tr.cancel() }
            }
        } else if l.status != .transcribed && l.hasAudio {
            Section {
                VStack(alignment: .leading, spacing: 6) {
                    Text("tr_title").font(.headline)
                    Text("tr_info").font(.subheadline).foregroundStyle(.secondary)
                }
                Button {
                    tr.start(id)
                } label: {
                    Text(LocalizedStringKey(l.transcribedMs > 0 ? "tr_resume" : "tr_start")).bold().frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
                .disabled(model.state != .ready || tr.state.running)
                if model.state != .ready {
                    if model.state == .needsConsent {
                        Text(String(format: NSLocalizedString("model_consent_text", comment: ""),
                                    ByteCountFormatter.string(fromByteCount: model.total, countStyle: .file)))
                            .font(.footnote).foregroundStyle(.secondary)
                        Button(String(format: NSLocalizedString("model_download_size", comment: ""),
                                      ByteCountFormatter.string(fromByteCount: model.total, countStyle: .file))) { model.accept() }
                    } else {
                        Text("tr_model_wait").font(.footnote).foregroundStyle(.secondary)
                    }
                } else if tr.state.running {
                    Text("tr_other_running").font(.footnote).foregroundStyle(.secondary)
                }
            }
        }
    }

    private func reload() {
        let dir = store.dir(id)
        DispatchQueue.global(qos: .userInitiated).async {
            let ps = Transcript.paragraphs(Transcript.readSegments(dir), edits: Transcript.readEdits(dir))
            DispatchQueue.main.async { paragraphs = ps }
        }
    }
}

func minutes(_ sec: Int64) -> String {
    let f = DateComponentsFormatter()
    f.unitsStyle = .full
    f.allowedUnits = sec < 3600 ? [.minute] : [.hour, .minute]
    return f.string(from: Double(max(60, (sec + 30) / 60 * 60))) ?? ""
}

// ---- Audio player ----

final class Player: NSObject, ObservableObject, AVAudioPlayerDelegate {
    @Published var playing = false
    @Published var positionMs: Int64 = 0
    /// false when the audio file can't be played (missing or unreadable).
    @Published private(set) var available = false
    private var player: AVAudioPlayer?
    private var url: URL?
    private var timer: Timer?
    /// Shown on the Lock Screen while playing.
    var title = ""

    func load(_ url: URL) {
        guard self.url != url else { return }
        self.url = url
        player = try? AVAudioPlayer(contentsOf: url)
        player?.delegate = self
        available = player != nil
        NowPlaying.toggle = { [weak self] in self?.toggle() }
    }

    func toggle() {
        guard let p = player else { return }
        if p.isPlaying { pause() } else { resume() }
    }

    func play(at ms: Int64) {
        guard let p = player else { return }
        p.currentTime = Double(ms) / 1000
        resume()
    }

    private func resume() {
        try? AVAudioSession.sharedInstance().setCategory(.playback, mode: .spokenAudio)
        try? AVAudioSession.sharedInstance().setActive(true)
        player?.play()
        playing = true
        NowPlaying.update(title: title, player: player)
        timer?.invalidate()
        timer = Timer.scheduledTimer(withTimeInterval: 0.5, repeats: true) { [weak self] _ in
            guard let self, let p = self.player else { return }
            self.positionMs = Int64(p.currentTime * 1000)
        }
    }

    func pause() {
        player?.pause()
        playing = false
        timer?.invalidate()
        if let player { NowPlaying.update(title: title, player: player) }
    }

    func stop() {
        pause()
        NowPlaying.update(title: nil, player: nil)
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
    }

    func audioPlayerDidFinishPlaying(_ player: AVAudioPlayer, successfully flag: Bool) {
        DispatchQueue.main.async {
            self.playing = false
            self.timer?.invalidate()
            NowPlaying.update(title: nil, player: nil)
        }
    }
}

struct PlayerRow: View {
    @ObservedObject var player: Player
    let url: URL
    let durationMs: Int64

    var body: some View {
        HStack(spacing: 12) {
            Button { player.toggle() } label: {
                Image(systemName: player.playing ? "pause.circle.fill" : "play.circle.fill")
                    .font(.largeTitle)
                    .frame(minWidth: 44, minHeight: 44)
            }
            .buttonStyle(.borderless)
            .disabled(!player.available)
            .accessibilityLabel(Text(LocalizedStringKey(player.playing ? "pause" : "listen")))
            if player.available {
                Text("\(formatDuration(player.positionMs)) / \(formatDuration(durationMs))")
                .monospacedDigit()
                .accessibilityLabel(Text(String(format: NSLocalizedString("position_of", comment: ""),
                                                spokenDuration(player.positionMs), spokenDuration(durationMs))))
            } else {
                Text("audio_unavailable").font(.footnote).foregroundStyle(.secondary)
            }
        }
        .onAppear { player.load(url) }
    }
}

// ---- Corrections ----

struct EditParagraphView: View {
    let lectureId: String
    let paragraph: Paragraph
    let onSaved: () -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var text = ""

    var body: some View {
        NavigationStack {
            TextEditor(text: $text)
                .padding(.horizontal)
                .navigationTitle(clock(paragraph.startMs))
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) { Button("cancel") { dismiss() } }
                    ToolbarItem(placement: .confirmationAction) { Button("save") { save(); dismiss() } }
                    ToolbarItem(placement: .bottomBar) {
                        if paragraph.edited != nil { Button("restore_original") { text = paragraph.original } }
                    }
                }
        }
        .onAppear { text = paragraph.text }
    }

    /// Text equal to the original = no correction.
    private func save() {
        let store = LectureStore.shared
        let dir = store.dir(lectureId)
        var edits = Transcript.readEdits(dir)
        let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if t.isEmpty || t == paragraph.original.trimmingCharacters(in: .whitespacesAndNewlines) { edits[paragraph.key] = nil }
        else { edits[paragraph.key] = t }
        Transcript.writeEdits(dir, edits)
        if let l = store.get(lectureId) { store.rebuild(l) }
        onSaved()
    }
}

struct FixWordView: View {
    let lectureId: String
    let paragraphs: [Paragraph]
    let onSaved: () -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var find = ""
    @State private var replacement = ""

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("fix_find", text: $find).autocorrectionDisabled().textInputAutocapitalization(.never)
                    TextField("fix_replace", text: $replacement).autocorrectionDisabled().textInputAutocapitalization(.never)
                } footer: {
                    if !find.trimmingCharacters(in: .whitespaces).isEmpty {
                        Text(String.localizedStringWithFormat(NSLocalizedString("fix_count", comment: ""),
                                                              Transcript.countMatches(paragraphs, find: find)))
                    } else {
                        Text("fix_info")
                    }
                }
            }
            .navigationTitle("fix_word")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("fix_apply") { apply(); dismiss() }
                        .disabled(find.trimmingCharacters(in: .whitespaces).isEmpty || replacement.trimmingCharacters(in: .whitespaces).isEmpty)
                }
            }
        }
    }

    private func apply() {
        let store = LectureStore.shared
        let dir = store.dir(lectureId)
        var edits = Transcript.readEdits(dir)
        let ps = Transcript.paragraphs(Transcript.readSegments(dir), edits: edits)
        if Transcript.replaceAll(ps, find: find, with: replacement, edits: &edits) > 0 {
            Transcript.writeEdits(dir, edits)
            if let l = store.get(lectureId) { store.rebuild(l) }
        }
        onSaved()
    }
}
