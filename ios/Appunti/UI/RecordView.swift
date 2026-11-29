import SwiftUI

struct RecordView: View {
    @EnvironmentObject private var recorder: Recorder
    @State private var confirmStop = false
    @ScaledMetric(relativeTo: .title) private var stopSize: CGFloat = 140

    var body: some View {
        ScrollView {
            VStack(spacing: 28) {
                Spacer(minLength: 24)
                Label(LocalizedStringKey(recorder.state.paused ? "rec_paused" : "rec_live"),
                      systemImage: recorder.state.paused ? "pause.circle.fill" : "record.circle")
                    .font(.headline)
                    .foregroundStyle(recorder.state.paused ? Color.orange : Color.appRed)
                Text(formatDuration(recorder.state.elapsedMs))
                    .font(.system(.largeTitle, design: .monospaced).weight(.light))
                    .monospacedDigit()
                    .accessibilityLabel(Text(spokenDuration(recorder.state.elapsedMs)))
                // Microphone level: shows that sound is coming in
                GeometryReader { g in
                    Capsule().fill(Color.secondary.opacity(0.25))
                        .overlay(alignment: .leading) {
                            Capsule().fill(Color.appRed)
                                .frame(width: g.size.width * CGFloat(min(1, sqrt(recorder.state.level) * 1.5)))
                        }
                }
                .frame(height: 8)
                .padding(.horizontal, 48)
                .accessibilityHidden(true)

                Text(LocalizedStringKey(recorder.state.paused ? "rec_paused_hint" : "rec_hint"))
                    .multilineTextAlignment(.center).foregroundStyle(.secondary).padding(.horizontal, 32)

                Button { confirmStop = true } label: {
                    Text("rec_stop")
                        .font(.title3.bold())
                        .multilineTextAlignment(.center)
                        .minimumScaleFactor(0.6)
                        .foregroundStyle(.white)
                        .padding(12)
                        .frame(width: min(stopSize, 260), height: min(stopSize, 260))
                        .background(Circle().fill(Color.appRed))
                }
                .buttonStyle(.borderless)

                if recorder.state.paused {
                    Button { recorder.resume() } label: { Label("rec_resume", systemImage: "record.circle") }
                        .buttonStyle(.borderedProminent)
                        .controlSize(.large)
                } else {
                    Button { recorder.pause() } label: { Label("rec_pause", systemImage: "pause") }
                        .buttonStyle(.bordered)
                        .controlSize(.large)
                }
                Spacer(minLength: 24)
            }
            .frame(maxWidth: .infinity)
        }
        .confirmationDialog("rec_stop_title", isPresented: $confirmStop, titleVisibility: .visible) {
            Button("rec_stop_yes") { recorder.stop() }
            Button("rec_stop_no", role: .cancel) {}
        } message: { Text("rec_stop_text") }
        .interactiveDismissDisabled()
    }
}

/// "1 hour, 2 minutes, 3 seconds" for VoiceOver.
func spokenDuration(_ ms: Int64) -> String {
    let f = DateComponentsFormatter()
    f.unitsStyle = .full
    f.allowedUnits = [.hour, .minute, .second]
    return f.string(from: Double(ms) / 1000) ?? ""
}
