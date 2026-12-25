import AppKit
import PhotonCore
import SwiftUI
import UniformTypeIdentifiers

/// Photon ▸ Settings: where Select Subject and the Remove / Generative Fill engines are set up.
struct SettingsView: View {
    enum Tab: String { case general, externalEditing, engines }
    @State var tab: Tab = .general

    var body: some View {
        TabView(selection: $tab) {
            GeneralSettings().tabItem { Label("General", systemImage: "gearshape") }.tag(Tab.general)
            ExternalEditingSettings().tabItem { Label("External Editing", systemImage: "square.and.pencil") }.tag(Tab.externalEditing)
            EnginesSettings().tabItem { Label("AI & Remove", systemImage: "wand.and.rays") }.tag(Tab.engines)
        }
        .frame(width: 580, height: 720)
    }
}

/// Lightroom Classic's Preferences ▸ General: Import Options.
private struct GeneralSettings: View {
    @State private var separateJPEGs = LibraryPreferences.separateJPEGs

    var body: some View {
        Form {
            Section {
                Toggle("Treat JPEG files next to raw files as separate photos", isOn: $separateJPEGs).toggleStyle(.checkbox)
                    .onChange(of: separateJPEGs) { _, on in LibraryPreferences.separateJPEGs = on }
            } header: { Text("Import Options") } footer: {
                Text("Off: a JPEG with the same name as a raw file is that photo's sidecar, shown as one photo (“DSC09305.ARW + JPG”) and copied with it. On: the JPEG is a photo of its own. Applies to folders opened and photos imported from now on.")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
    }
}

/// Lightroom Classic's Preferences ▸ External Editing ▸ Edit in Adobe Photoshop, for Photos ▸
/// Edit in Compose (⌘E): the document's Color Space and Bit Depth.
private struct ExternalEditingSettings: View {
    @State private var editing = ComposeEditing.current

    var body: some View {
        Form {
            Section {
                Picker("Color Space", selection: Binding(get: { editing.colorSpace ?? .proPhotoRGB },
                                                         set: { editing.colorSpace = $0; ComposeEditing.current = editing })) {
                    ForEach(ComposeEditing.spaces, id: \.self) { Text($0.profileName).tag($0) }
                }
                Picker("Bit Depth", selection: Binding(get: { editing.bitDepth }, set: { editing.bitDepth = $0; ComposeEditing.current = editing })) {
                    Text("16 bits/component").tag(16)
                    Text("8 bits/component").tag(8)
                }
            } header: { Text("Edit in Compose") } footer: {
                Text("The document Photos ▸ Edit in Compose makes: the photo, developed with its edits, in this profile at this depth. ProPhoto RGB at 16 bits keeps every colour the camera caught; 8 bits/component documents are smaller. Lightroom's defaults are ProPhoto RGB and 16 bits/component.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            ExternalEditorsSettings()                                  // Lightroom/ExternalEditing/
        }
        .formStyle(.grouped)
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
            SubjectSettingsSection()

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

/// Select Subject: Cloud (Detailed results) or Device (Quicker results), as in Photoshop's
/// Preferences ▸ Image Processing, and which service or model runs under each.
private struct SubjectSettingsSection: View {
    @State private var processing = ""          // "" = automatic
    @State private var device = ""
    @State private var cloud = ""
    @State private var falModel = SubjectSettings.defaultFalModel
    @State private var replicateKey = ""
    @State private var leonardoKey = ""
    @State private var customURL = ""
    @State private var customKey = ""
    @State private var modelInstalled = SubjectModel.isInstalled
    @State private var downloading = false
    @State private var progress = 0.0
    @State private var problem: String?
    @State private var loaded = false
    @State private var tick = 0

    var body: some View {
        Section {
            Picker("Processing", selection: $processing) {
                Text("Automatic (Cloud when a service is set up)").tag("")
                ForEach(SubjectProcessing.allCases, id: \.self) { Text($0.label).tag($0.rawValue) }
            }
            .onChange(of: processing) { _, v in SubjectSettings.processing = SubjectProcessing(rawValue: v); tick += 1 }

            Picker("On this Mac", selection: $device) {
                Text("Automatic (the model when installed)").tag("")
                ForEach(SubjectDeviceEngine.allCases, id: \.self) { Text($0.label).tag($0.rawValue) }
            }
            .onChange(of: device) { _, v in SubjectSettings.device = SubjectDeviceEngine(rawValue: v); tick += 1 }

            modelRow

            Picker("Cloud service", selection: $cloud) {
                Text("Automatic (the first one set up)").tag("")
                ForEach(SubjectCloudService.allCases, id: \.self) { s in
                    Text(s.label + (s.isConfigured ? "" : " (not set up)")).tag(s.rawValue)
                }
            }
            .id(tick)
            .onChange(of: cloud) { _, v in SubjectSettings.cloud = SubjectCloudService(rawValue: v); tick += 1 }

            LabeledContent("fal.ai") {
                if SubjectCloudService.fal.isConfigured {
                    Picker("", selection: $falModel) { ForEach(SubjectSettings.falModels, id: \.self) { Text($0).tag($0) } }
                        .labelsHidden().fixedSize()
                        .onChange(of: falModel) { _, v in SubjectSettings.falModel = v }
                } else {
                    Text("Uses your fal key: turn on fal.ai under “Cloud & your own server” and paste it there.")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
            .id("fal\(tick)")
            SecureField("Replicate", text: $replicateKey, prompt: Text("API token (r8_…)"))
                .onChange(of: replicateKey) { _, v in if loaded { SubjectCloudService.replicate.key = v; tick += 1 } }
            SecureField("Leonardo.Ai (remove.bg)", text: $leonardoKey, prompt: Text("API key"))
                .onChange(of: leonardoKey) { _, v in if loaded { SubjectCloudService.leonardo.key = v; tick += 1 } }
            TextField("Your server", text: $customURL, prompt: Text("https://… (POST {image} → {mask})"))
                .onChange(of: customURL) { _, v in if loaded { SubjectSettings.customEndpoint = v; tick += 1 } }
            if !customURL.isEmpty {
                SecureField("Server token", text: $customKey, prompt: Text("Optional bearer token"))
                    .onChange(of: customKey) { _, v in if loaded { SubjectCloudService.custom.key = v } }
            }
            LabeledContent("Select Subject now uses") {
                let plan = SubjectEngines.plan()
                Text(plan.primary.name + (plan.primary.processing == .cloud ? " (cloud)" : " (on this Mac)"))
                    .foregroundStyle(.secondary)
            }
            .id("now\(tick)")
            if let problem { Text(problem).font(.caption).foregroundStyle(.red) }
        } header: { Text("Select Subject and Remove Background") } footer: {
            VStack(alignment: .leading, spacing: 6) {
                Text("Cloud gives more detailed edges (hair, fur, fine shapes); Device is quicker and private. Only the photo is sent, scaled down to the service's size, to the service you pick, with your own key. If it fails (offline, a bad key, no credit) Photon uses this Mac instead and says why.")
                Text("The downloadable model is BiRefNet_lite converted to Core ML (\(SubjectModel.defaultRepo), MIT licence, \(SubjectModel.downloadSize)). Any Core ML segmentation model with one image input and a one-channel mask output also works.")
            }
            .font(.caption).foregroundStyle(.secondary)
        }
        .onAppear {
            guard !loaded else { return }
            processing = SubjectSettings.processing?.rawValue ?? ""
            device = SubjectSettings.device?.rawValue ?? ""
            cloud = SubjectSettings.cloud?.rawValue ?? ""
            falModel = SubjectSettings.falModel
            replicateKey = SubjectCloudService.replicate.key ?? ""
            leonardoKey = SubjectCloudService.leonardo.key ?? ""
            customURL = SubjectSettings.customEndpoint
            customKey = SubjectCloudService.custom.key ?? ""
            DispatchQueue.main.async { loaded = true }
        }
        .onReceive(NotificationCenter.default.publisher(for: .photonEnginesChanged)) { _ in tick += 1 }
    }

    @ViewBuilder private var modelRow: some View {
        if modelInstalled {
            LabeledContent("BiRefNet model") {
                HStack {
                    Label("Installed", systemImage: "checkmark.circle.fill").foregroundStyle(.green)
                    Spacer()
                    Button("Remove Model") {
                        try? SubjectModel.uninstall(); modelInstalled = SubjectModel.isInstalled; tick += 1
                    }
                }
            }
        } else if downloading {
            ProgressView(value: progress) { Text("Downloading BiRefNet… \(Int(progress * 100))%").font(.caption) }
        } else {
            LabeledContent("BiRefNet model") {
                VStack(alignment: .trailing, spacing: 6) {
                    Button("Download (\(SubjectModel.downloadSize))") { download() }
                    Button("Use a Model File…") { chooseModel() }.buttonStyle(.link)
                }
            }
        }
    }

    private func download() {
        downloading = true; progress = 0; problem = nil
        Task {
            do { try await SubjectModel.download { p in Task { @MainActor in progress = p } } }
            catch { problem = error.localizedDescription }
            downloading = false
            modelInstalled = SubjectModel.isInstalled
            tick += 1
        }
    }

    private func chooseModel() {
        let p = NSOpenPanel()
        p.canChooseDirectories = true            // .mlpackage is a folder
        p.allowedContentTypes = [UTType(filenameExtension: "mlpackage") ?? .package, UTType(filenameExtension: "mlmodel") ?? .data]
        p.message = "Choose a Core ML segmentation model (.mlpackage or .mlmodel): one image in, a one-channel mask out"
        guard p.runModal() == .OK, let u = p.url else { return }
        Task {
            do { try await SubjectModel.install(package: u); problem = nil } catch { problem = error.localizedDescription }
            modelInstalled = SubjectModel.isInstalled
            tick += 1
        }
    }
}
