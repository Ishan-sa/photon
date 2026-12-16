import AppKit
import PhotonCore
import SwiftUI
import UniformTypeIdentifiers

/// Photon ▸ Settings: where Remove / Generative Fill engines are set up.
struct SettingsView: View {
    var body: some View {
        TabView {
            EnginesSettings().tabItem { Label("AI & Remove", systemImage: "wand.and.rays") }
        }
        .frame(width: 560, height: 620)
    }
}

private struct EnginesSettings: View {
    @State private var lamaInstalled = LaMaModel.isInstalled
    @State private var downloading = false
    @State private var progress = 0.0
    @State private var problem: String?
    @State private var refresh = 0

    var body: some View {
        Form {
            Section {
                LabeledContent("Content-Aware") {
                    Text("Built in. No AI, no download, works offline.").foregroundStyle(.secondary)
                }
            } header: { Text("Engines") } footer: {
                Text("Pick the engine in the Remove tool's options bar (Q).").font(.caption).foregroundStyle(.secondary)
            }

            Section {
                if lamaInstalled {
                    LabeledContent("LaMa") {
                        HStack {
                            Label("Installed", systemImage: "checkmark.circle.fill").foregroundStyle(.green)
                            Spacer()
                            Button("Remove Model") {
                                try? LaMaModel.uninstall(); lamaInstalled = LaMaModel.isInstalled
                                NotificationCenter.default.post(name: .photonEnginesChanged, object: nil)
                            }
                        }
                    }
                } else if downloading {
                    ProgressView(value: progress) { Text("Downloading LaMa… \(Int(progress * 100))%").font(.caption) }
                } else {
                    LabeledContent("LaMa") {
                        VStack(alignment: .trailing, spacing: 6) {
                            Button("Download (about 220 MB)") { download() }
                            Button("Use a Model File…") { chooseModel() }.buttonStyle(.link)
                        }
                    }
                }
                if let problem { Text(problem).font(.caption).foregroundStyle(.red) }
            } header: { Text("On this Mac") } footer: {
                Text("LaMa is an open-source (Apache 2.0) removal model that runs on your Mac: free, private and offline. It's downloaded from Hugging Face (\(LaMaModel.defaultRepo)). Any LaMa-style Core ML model with an image and a mask input also works.")
                    .font(.caption).foregroundStyle(.secondary)
            }

            Section {
                ForEach(CloudProvider.allCases, id: \.self) { p in ProviderRow(provider: p) }
            } header: { Text("Cloud & your own server") } footer: {
                Text("Cloud engines take a text prompt (\"add a plant\") as well as removing. Only the area around your selection is sent, to the provider you choose, with your own key. Keys are stored in your Mac's Keychain.")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
    }

    private func download() {
        downloading = true; progress = 0; problem = nil
        Task {
            do {
                try await LaMaModel.download { p in Task { @MainActor in progress = p } }
            } catch {
                problem = error.localizedDescription
            }
            downloading = false
            lamaInstalled = LaMaModel.isInstalled
            NotificationCenter.default.post(name: .photonEnginesChanged, object: nil)
        }
    }

    private func chooseModel() {
        let p = NSOpenPanel()
        p.canChooseDirectories = true            // .mlpackage is a folder
        p.allowedContentTypes = [UTType(filenameExtension: "mlpackage") ?? .package, UTType(filenameExtension: "mlmodel") ?? .data]
        p.message = "Choose a LaMa-style Core ML model (.mlpackage or .mlmodel)"
        guard p.runModal() == .OK, let u = p.url else { return }
        Task {
            do { try await LaMaModel.install(package: u); problem = nil } catch { problem = error.localizedDescription }
            lamaInstalled = LaMaModel.isInstalled
            NotificationCenter.default.post(name: .photonEnginesChanged, object: nil)
        }
    }
}

private struct ProviderRow: View {
    let provider: CloudProvider
    @State private var enabled = false
    @State private var key = ""
    @State private var model = ""
    @State private var endpoint = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Toggle(provider.label, isOn: $enabled)
                .onChange(of: enabled) { _, v in provider.enabled = v }
            if enabled {
                if provider == .custom {
                    TextField("Server URL (POST, JSON image + mask)", text: $endpoint)
                        .onSubmit { provider.endpoint = endpoint }
                        .onChange(of: endpoint) { _, v in provider.endpoint = v }
                }
                SecureField(provider.keyHint, text: $key)
                    .onChange(of: key) { _, v in provider.key = v }
                if provider != .custom {
                    TextField("Model (blank = default: \(provider.defaultModel.isEmpty ? "provider's choice" : provider.defaultModel))", text: $model)
                        .onChange(of: model) { _, v in provider.model = v }
                }
            }
        }
        .onChange(of: [enabled ? "1" : "0", key, model, endpoint]) { _, _ in
            NotificationCenter.default.post(name: .photonEnginesChanged, object: nil)
        }
        .onAppear {
            enabled = provider.enabled
            key = provider.key ?? ""
            let stored = UserDefaults.standard.string(forKey: "cloud.\(provider.rawValue).model") ?? ""
            model = stored
            endpoint = provider.endpoint
        }
    }
}
