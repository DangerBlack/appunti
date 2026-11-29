import SwiftUI

/// About: version, privacy policy (App Review 5.1.1), source code, support and the notices of
/// the open-source components and models the app uses.
struct AboutView: View {
    @Environment(\.dismiss) private var dismiss

    static let privacyURL = URL(string: "https://github.com/DangerBlack/appunti/blob/main/docs/PRIVACY.md")!
    static let sourceURL = URL(string: "https://github.com/DangerBlack/appunti")!
    static let supportURL = URL(string: "https://github.com/DangerBlack/appunti/issues")!
    static let contactURL = URL(string: "mailto:staff@512b.it")!

    private var version: String {
        let v = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? ""
        let b = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? ""
        return "\(v) (\(b))"
    }

    private let licenses: [(name: String, detail: String, file: String)] = [
        ("Appunti", NSLocalizedString("lic_appunti", comment: ""), "appunti-LICENSE"),
        ("sherpa-onnx", NSLocalizedString("lic_sherpa", comment: ""), "sherpa-onnx-LICENSE"),
        (NSLocalizedString("lic_components_name", comment: ""), NSLocalizedString("lic_components", comment: ""), "sherpa-onnx-components"),
        ("ONNX Runtime", NSLocalizedString("lic_ort", comment: ""), "onnxruntime-LICENSE"),
        (NSLocalizedString("lic_ort_notices_name", comment: ""), NSLocalizedString("lic_ort_notices", comment: ""), "onnxruntime-ThirdPartyNotices"),
        ("Silero VAD", NSLocalizedString("lic_silero", comment: ""), "silero-vad-LICENSE"),
    ]

    var body: some View {
        NavigationStack {
            List {
                Section {
                    VStack(alignment: .leading, spacing: 6) {
                        Text("app_name").font(.title2.bold())
                        Text("about_text").foregroundStyle(.secondary)
                        Text(String(format: NSLocalizedString("version", comment: ""), version))
                            .font(.footnote).foregroundStyle(.secondary)
                    }
                    .accessibilityElement(children: .combine)
                }
                Section {
                    Link(destination: Self.privacyURL) { Label("privacy_policy", systemImage: "hand.raised") }
                    Link(destination: Self.sourceURL) { Label("source_code", systemImage: "chevron.left.forwardslash.chevron.right") }
                    Link(destination: Self.contactURL) { Label("contact", systemImage: "envelope") }
                    Link(destination: Self.supportURL) { Label("support", systemImage: "questionmark.bubble") }
                }
                Section {
                    VStack(alignment: .leading, spacing: 4) {
                        Text("Parakeet TDT 0.6B v3").font(.headline)
                        Text("model_attribution").font(.footnote).foregroundStyle(.secondary)
                    }
                    Link("huggingface.co/nvidia/parakeet-tdt-0.6b-v3",
                         destination: URL(string: "https://huggingface.co/nvidia/parakeet-tdt-0.6b-v3")!)
                    Link("CC BY 4.0", destination: URL(string: "https://creativecommons.org/licenses/by/4.0/")!)
                } header: { Text("about_model") }
                Section {
                    ForEach(licenses, id: \.file) { l in
                        NavigationLink {
                            LicenseView(title: l.name, file: l.file)
                        } label: {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(l.name)
                                Text(l.detail).font(.footnote).foregroundStyle(.secondary)
                            }
                        }
                    }
                } header: { Text("about_licenses") }
            }
            .navigationTitle("about")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) { Button("done") { dismiss() } }
            }
        }
    }
}

/// License text. UITextView: some notices are hundreds of KB, too long for a SwiftUI Text.
struct LicenseView: View {
    let title: String
    let file: String

    var body: some View {
        LicenseText(file: file)
            .ignoresSafeArea(edges: .bottom)
            .navigationTitle(title)
            .navigationBarTitleDisplayMode(.inline)
    }
}

private struct LicenseText: UIViewRepresentable {
    let file: String

    func makeUIView(context: Context) -> UITextView {
        let v = UITextView()
        v.isEditable = false
        v.adjustsFontForContentSizeCategory = true
        v.font = UIFont.preferredFont(forTextStyle: .footnote)
        v.textContainerInset = UIEdgeInsets(top: 16, left: 12, bottom: 16, right: 12)
        if let url = Bundle.main.url(forResource: file, withExtension: "txt") {
            v.text = (try? String(contentsOf: url, encoding: .utf8)) ?? ""
        }
        return v
    }

    func updateUIView(_ v: UITextView, context: Context) {}
}
