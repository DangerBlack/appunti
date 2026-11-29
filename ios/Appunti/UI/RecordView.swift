import SwiftUI

struct RecordView: View {
    @EnvironmentObject private var recorder: Recorder
    @State private var confirmStop = false

    var body: some View {
        VStack(spacing: 32) {
            Spacer()
            HStack(spacing: 8) {
                Circle().fill(Color.appRed).frame(width: 14, height: 14)
                Text("rec_live").font(.headline).foregroundStyle(Color.appRed)
            }
            Text(formatDuration(recorder.state.elapsedMs))
                .font(.system(size: 64, weight: .light, design: .monospaced))
            // Microphone level: shows that sound is coming in
            GeometryReader { g in
                Capsule().fill(Color.gray.opacity(0.3))
                    .overlay(alignment: .leading) {
                        Capsule().fill(Color.appRed)
                            .frame(width: g.size.width * CGFloat(min(1, sqrt(recorder.state.level) * 1.5)))
                    }
            }
            .frame(height: 8)
            .padding(.horizontal, 48)
            Text("rec_hint").multilineTextAlignment(.center).foregroundStyle(.secondary).padding(.horizontal, 32)
            Spacer()
            Button { confirmStop = true } label: {
                Text("rec_stop")
                    .font(.title2.bold())
                    .foregroundStyle(.white)
                    .frame(width: 160, height: 160)
                    .background(Circle().fill(Color.appRed))
            }
            .buttonStyle(.plain)
            Spacer()
        }
        .confirmationDialog("rec_stop_title", isPresented: $confirmStop, titleVisibility: .visible) {
            Button("rec_stop_yes", role: .destructive) { recorder.stop() }
            Button("cancel", role: .cancel) {}
        }
        .interactiveDismissDisabled()
    }
}
