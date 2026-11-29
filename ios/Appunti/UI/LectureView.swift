import AVFoundation
import SwiftUI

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
    @State private var confirmDelete = false

    private var lecture: Lecture? { store.lectures.first { $0.id == id } }
    private var live: Bool { tr.state.lectureId == id }

    var body: some View {
        Group {
            if let l = lecture { content(l) } else { Text("lecture_missing").foregroundStyle(.secondary) }
        }
        .navigationBarTitleDisplayMode(.inline)
        .task(id: tr.state.segments) { reload() }
        .onAppear { reload() }
        .onDisappear { player.stop() }
    }

    @ViewBuilder private func content(_ l: Lecture) -> some View {
        List {
            Section {
                HStack(alignment: .top) {
                    Text(l.title).font(.title2.bold())
                    Spacer()
                    Button { newTitle = l.title; renaming = true } label: { Image(systemName: "pencil") }
                        .accessibilityLabel("rename")
                }
                Text(l.createdDate, format: .dateTime.weekday(.wide).day().month(.wide).hour().minute())
                    .foregroundStyle(.secondary)
                if let e = l.error {
                    Text(e).foregroundStyle(.orange)
                }
                if let url = store.audioURL(l) {
                    PlayerRow(player: player, url: url, durationMs: l.durationMs)
                }
            }

            Section { transcriptionControls(l) }

            if !paragraphs.isEmpty {
                Section {
                    HStack {
                        ShareLink(item: Transcript.plainText(title: l.title, paragraphs)) { Label("send_text", systemImage: "square.and.arrow.up") }
                        Spacer()
                        Button { fixing = true } label: { Label("fix_word", systemImage: "character.cursor.ibeam") }
                    }
                    .buttonStyle(.borderless)
                    Text("detail_hint").font(.footnote).foregroundStyle(.secondary)
                }
                Section {
                    ForEach(paragraphs) { p in
                        VStack(alignment: .leading, spacing: 6) {
                            HStack {
                                Button(clock(p.startMs)) { player.play(at: p.startMs) }
                                    .font(.footnote.monospacedDigit()).buttonStyle(.borderless)
                                Spacer()
                                Button { editing = p } label: { Image(systemName: "pencil") }
                                    .buttonStyle(.borderless).accessibilityLabel("fix")
                            }
                            Text(p.text).textSelection(.enabled)
                        }
                        .padding(.vertical, 4)
                    }
                }
            }

            Section {
                if let url = store.audioURL(l) {
                    ShareLink(item: url) { Label("send_audio", systemImage: "waveform") }
                }
                Text(String(format: NSLocalizedString("files_location", comment: ""), store.folderName(l)))
                    .font(.footnote).foregroundStyle(.secondary)
                Button("delete_lecture", role: .destructive) { confirmDelete = true }
            }
        }
        .alert("rename", isPresented: $renaming) {
            TextField("lecture_name", text: $newTitle)
            Button("save") { let t = newTitle; DispatchQueue.global().async { store.rename(id, to: t) } }
            Button("cancel", role: .cancel) {}
        }
        .sheet(item: $editing) { p in EditParagraphView(lectureId: id, paragraph: p) { reload() } }
        .sheet(isPresented: $fixing) { FixWordView(lectureId: id, paragraphs: paragraphs) { reload() } }
        .confirmationDialog("delete_title", isPresented: $confirmDelete, titleVisibility: .visible) {
            Button("delete_yes", role: .destructive) { store.delete(id); dismiss() }
        } message: { Text("delete_text") }
    }

    @ViewBuilder private func transcriptionControls(_ l: Lecture) -> some View {
        if live {
            VStack(alignment: .leading, spacing: 8) {
                Text(LocalizedStringKey(tr.state.loadingModel ? "tr_preparing" : "tr_running")).font(.headline)
                ProgressView(value: tr.state.progress)
                if let r = tr.state.remainingSec {
                    Text(String(format: NSLocalizedString("tr_remaining", comment: ""), minutes(r))).font(.footnote)
                }
                Text("tr_keep_open").font(.footnote).foregroundStyle(.secondary)
                Button("tr_stop", role: .destructive) { tr.cancel() }
            }
        } else if l.status != .transcribed && l.hasAudio {
            VStack(alignment: .leading, spacing: 8) {
                Button {
                    tr.start(id)
                } label: {
                    Text(LocalizedStringKey(l.transcribedMs > 0 ? "tr_resume" : "tr_start")).frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
                .disabled(!model.isReady || tr.state.running)
                if !model.isReady { Text("tr_model_wait").font(.footnote).foregroundStyle(.secondary) }
                else if tr.state.running { Text("tr_other_running").font(.footnote).foregroundStyle(.secondary) }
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
    sec < 3600
        ? String(format: NSLocalizedString("minutes", comment: ""), max(1, Int((sec + 30) / 60)))
        : String(format: NSLocalizedString("hours_minutes", comment: ""), Int(sec / 3600), Int((sec % 3600 + 30) / 60))
}

// ---- Audio player ----

final class Player: NSObject, ObservableObject, AVAudioPlayerDelegate {
    @Published var playing = false
    @Published var positionMs: Int64 = 0
    private var player: AVAudioPlayer?
    private var url: URL?
    private var timer: Timer?

    func load(_ url: URL) {
        guard self.url != url else { return }
        self.url = url
        player = try? AVAudioPlayer(contentsOf: url)
        player?.delegate = self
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
    }

    func stop() {
        pause()
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
    }

    func audioPlayerDidFinishPlaying(_ player: AVAudioPlayer, successfully flag: Bool) {
        playing = false
        timer?.invalidate()
    }
}

struct PlayerRow: View {
    @ObservedObject var player: Player
    let url: URL
    let durationMs: Int64

    var body: some View {
        HStack {
            Button { player.toggle() } label: {
                Image(systemName: player.playing ? "pause.circle.fill" : "play.circle.fill").font(.largeTitle)
            }
            .buttonStyle(.borderless)
            .accessibilityLabel(LocalizedStringKey(player.playing ? "pause" : "listen"))
            Text("\(formatDuration(player.positionMs)) / \(formatDuration(durationMs))").monospacedDigit()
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
                .padding()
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
                TextField("fix_find", text: $find).autocorrectionDisabled()
                TextField("fix_replace", text: $replacement).autocorrectionDisabled()
                let n = Transcript.countMatches(paragraphs, find: find)
                if !find.isEmpty {
                    Text(String(format: NSLocalizedString("fix_count", comment: ""), n)).foregroundStyle(.secondary)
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
