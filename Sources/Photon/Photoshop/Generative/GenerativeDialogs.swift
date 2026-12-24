import PhotonCore
import SwiftUI

/// Edit ▸ Generative Fill…, and the Crop tool's Generative Expand when it's committed: the prompt,
/// what makes it, and where the picture area goes.
struct GenerativeFillDialog: View {
    let doc: DocumentModel
    let kind: GenerativeLayer.Kind
    let close: () -> Void
    @State private var prompt = ""
    @Bindable private var ui = GenerativeUI.shared

    static func present(_ doc: DocumentModel?, prompt: String = "") {
        guard let doc, doc.canGenerativeFill else { return }
        GenerativeUI.shared.error = nil
        PSDialog.present { close in GenerativeFillDialog(doc: doc, kind: .fill, prompt: prompt, close: close) }
    }

    /// The crop box reaches past the picture and Fill is Generative Expand.
    static func presentExpand(_ doc: DocumentModel) {
        GenerativeUI.shared.error = nil
        PSDialog.present { close in GenerativeFillDialog(doc: doc, kind: .expand, close: close) }
    }

    init(doc: DocumentModel, kind: GenerativeLayer.Kind, prompt: String = "", close: @escaping () -> Void) {
        self.doc = doc; self.kind = kind; self.close = close
        _prompt = State(initialValue: prompt)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(kind == .expand ? "Generative Expand" : "Generative Fill").font(.headline)
            GenerativePromptField(prompt: $prompt, placeholder: kind == .expand ? "What to put there (optional)" : "What to make (optional)", enabled: ui.engine.acceptsPrompt)
            Text(kind == .expand ? "Leave it empty to carry the picture on past its edges." : "Leave it empty to remove what's selected, or fill to match what's around it.")
                .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            GenerativeEngineRows()
            GenerativeWhere(engine: ui.engine, what: kind == .expand ? "The picture next to the new area" : "The selected area and the picture around it")
            GenerativeStatus()
            HStack {
                Spacer()
                if ui.busy != nil { Button("Cancel") { ui.cancel() }.keyboardShortcut(.cancelAction) }
                else { PSCancelButton(cancel: { ui.error = nil; close() }, reset: { prompt = ""; ui.error = nil }) }
                Button("Generate") { generate() }.keyboardShortcut(.defaultAction).disabled(ui.busy != nil)
            }
        }
        .frame(width: 380)
    }

    private func generate() {
        let text = ui.engine.acceptsPrompt ? prompt : ""
        if kind == .expand { doc.generativeExpand(prompt: text, done: close) } else { doc.generativeFill(prompt: text, done: close) }
    }
}

/// Edit ▸ Generate Image…: a picture from words, on a new layer or in a new document.
struct GenerateImageDialog: View {
    let doc: DocumentModel?
    let close: () -> Void
    @State private var prompt: String
    /// Nil: the document's own shape.
    @State private var shape: GenerativeShape?
    @State private var long = 1536
    @Bindable private var ui = GenerativeUI.shared

    static func present(_ doc: DocumentModel?, prompt: String = "") {
        GenerativeUI.shared.error = nil
        PSDialog.present { close in GenerateImageDialog(doc: doc, prompt: prompt, close: close) }
    }

    init(doc: DocumentModel?, prompt: String = "", close: @escaping () -> Void) {
        self.doc = doc; self.close = close
        _prompt = State(initialValue: prompt)
        _shape = State(initialValue: doc == nil ? .square : nil)
    }

    private var words: String { prompt.trimmingCharacters(in: .whitespacesAndNewlines) }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Generate Image").font(.headline)
            if let e = ui.drawer {
                GenerativePromptField(prompt: $prompt, placeholder: "Describe the picture", enabled: true)
                Grid(alignment: .leadingFirstTextBaseline, horizontalSpacing: 8, verticalSpacing: 8) {
                    GridRow {
                        Text("Shape:").gridColumnAlignment(.trailing)
                        Picker("", selection: $shape) {
                            if doc != nil { Text("The Document's").tag(GenerativeShape?.none); Divider() }
                            ForEach(GenerativeShape.allCases) { Text($0.label).tag(GenerativeShape?.some($0)) }
                        }
                        .labelsHidden().fixedSize()
                    }
                    if doc == nil {
                        GridRow {
                            Text("Size:")
                            Picker("", selection: $long) {
                                ForEach([1024, 1536, 2048, 3072], id: \.self) { n in
                                    let s = (shape ?? .square).size(long: n)
                                    Text("\(s.width) × \(s.height) px").tag(n)
                                }
                            }
                            .labelsHidden().fixedSize()
                        }
                    }
                    GridRow {
                        Text("Made by:")
                        Picker("", selection: Binding(get: { e.id }, set: { ui.engineID = $0 })) { ForEach(ui.drawing, id: \.id) { Text($0.name).tag($0.id) } }
                            .labelsHidden().fixedSize()
                    }
                    GridRow { Text("Variations:"); GenerativeCount(limit: (e as? InpaintEngine).map(GenerativeEngines.limit) ?? 1) }
                }
                Text(doc == nil ? "Opens as a new document." : "Goes on a new layer, as big as fits the canvas.").font(.caption).foregroundStyle(.secondary)
                Text(GenerativeEngines.destination(e).map { "Your words go to \($0) when you click Generate; no picture is sent. Each variation is charged by the service." } ?? "Made on this Mac: nothing is sent.")
                    .font(.caption).fixedSize(horizontal: false, vertical: true)
            } else {
                GenerativeNoEngine(text: "Nothing set up here makes pictures from words. Add a key for OpenAI, Google Gemini or fal.ai, or your own server, in Settings ▸ AI & Remove.")
            }
            GenerativeStatus()
            HStack {
                Spacer()
                if ui.busy != nil { Button("Cancel") { ui.cancel() }.keyboardShortcut(.cancelAction) }
                else { PSCancelButton(cancel: { ui.error = nil; close() }, reset: { prompt = ""; ui.error = nil }) }
                Button("Generate") { generate() }.keyboardShortcut(.defaultAction).disabled(ui.busy != nil || ui.drawer == nil || words.isEmpty)
            }
        }
        .frame(width: 380)
    }

    private func generate() {
        guard let e = ui.drawer, !words.isEmpty else { return }
        if let doc {
            let s = shape?.size(long: 1000)
            doc.generateImage(words, size: s.map { CGSize(width: $0.width, height: $0.height) } ?? doc.document.size, engine: e, done: close)
        } else {
            let s = (shape ?? .square).size(long: long)
            DocumentSession.shared.generateImageDocument(words, width: s.width, height: s.height, engine: e, done: close)
        }
    }
}

extension DocumentSession {
    /// Generate Image with nothing open: the document is only made once there's a picture for it.
    func generateImageDocument(_ prompt: String, width: Int, height: Int, engine: TextToImageEngine, done: @escaping () -> Void = {}) {
        let ui = GenerativeUI.shared, n = ui.count, blank = DocumentFactory.blank(width: width, height: height)
        ui.start("Generating…") { () async throws -> (GenerativeDocument.Made, DocumentPackage) in
            // drawn into a package of its own first, so a failure leaves no empty document behind
            let dir = FileManager.default.temporaryDirectory.appendingPathComponent("photon-generate-\(UUID().uuidString).photon", isDirectory: true)
            let pkg = DocumentPackage(directory: dir)
            do {
                return (try await GenerativeDocument.image(prompt, size: CGSize(width: width, height: height), count: n, engine: engine, active: blank.layers.last?.id,
                                                           in: blank, renderer: DocumentRenderer(package: pkg)), pkg)
            } catch { try? FileManager.default.removeItem(at: dir); throw error }
        } landed: { [weak self] made, pkg in
            defer { try? FileManager.default.removeItem(at: pkg.directory); done() }
            guard let self else { return }
            let had = activeID
            newDocument(width: width, height: height, ppi: blank.canvas.ppi, background: .white, color: RGB(1, 1, 1), colorSpace: blank.canvas.colorSpace)
            guard let m = active, m.id != had, let l = made.doc.layer(made.layer) else { return }
            do {
                for v in l.generative?.variations ?? [] {
                    let to = m.package.assetURL(v.assetID)
                    if !FileManager.default.fileExists(atPath: to.path) { try FileManager.default.copyItem(at: pkg.assetURL(v.assetID), to: to) }
                }
                m.change(label: "Generate Image") { d in _ = DocumentLayerOps.insertNew(l, active: d.layers.last?.id, in: &d) }
                m.activeLayerID = l.id
            } catch { alert = "Couldn't keep the picture: \(error.localizedDescription)" }
        }
    }
}

// MARK: - Shared rows

struct GenerativePromptField: View {
    @Binding var prompt: String
    let placeholder: String
    let enabled: Bool
    var body: some View {
        TextField(placeholder, text: enabled ? $prompt : .constant(""), axis: .vertical)
            .lineLimit(3, reservesSpace: true).textFieldStyle(.roundedBorder).disabled(!enabled)
    }
}

/// How many are made at a time.
struct GenerativeCount: View {
    let limit: Int
    @Bindable private var ui = GenerativeUI.shared
    var body: some View {
        Picker("", selection: Binding(get: { min(ui.count, limit) }, set: { ui.count = $0 })) { ForEach(1...max(1, limit), id: \.self) { Text("\($0)").tag($0) } }
            .labelsHidden().fixedSize().disabled(limit == 1)
            .help(limit == 1 ? "This one always gives the same answer" : "How many to choose from")
    }
}

struct GenerativeEngineRows: View {
    @Bindable private var ui = GenerativeUI.shared
    var body: some View {
        Grid(alignment: .leadingFirstTextBaseline, horizontalSpacing: 8, verticalSpacing: 8) {
            GridRow {
                Text("Made by:").gridColumnAlignment(.trailing)
                Picker("", selection: Binding(get: { ui.engine.id }, set: { ui.engineID = $0 })) { ForEach(ui.engines, id: \.id) { Text($0.name).tag($0.id) } }
                    .labelsHidden().fixedSize()
            }
            GridRow { Text("Variations:"); GenerativeCount(limit: GenerativeEngines.limit(ui.engine)) }
        }
        if GenerativeEngines.prompted(ui.engines).isEmpty {
            GenerativeNoEngine(text: "Nothing set up here takes a prompt. An empty one still works, on this Mac. For prompts, add a key for OpenAI, Google Gemini or fal.ai, or your own server, in Settings ▸ AI & Remove.")
        } else if !ui.engine.acceptsPrompt {
            Text("\(ui.engine.name) doesn't take a prompt.").font(.caption).foregroundStyle(.secondary)
        }
    }
}

/// Where the picture goes, said before anything is sent.
struct GenerativeWhere: View {
    let engine: InpaintEngine
    let what: String
    var body: some View {
        Text(GenerativeEngines.destination(engine).map { "\(what) will be sent to \($0) when you click Generate, with your prompt. Each variation is charged by the service." }
             ?? "Made on this Mac: nothing is sent.")
            .font(.caption).fixedSize(horizontal: false, vertical: true)
    }
}

struct GenerativeNoEngine: View {
    let text: String
    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(text).font(.caption).fixedSize(horizontal: false, vertical: true)
            Button("Open Settings…") { PSDialog.closeCurrent(); GenerativeUI.shared.openSettings?() }.controlSize(.small)
        }
    }
}

/// SwiftUI opens Settings only from a view of one of the app's own scenes, and a dialog isn't in one:
/// the workspace lends it the way.
struct SettingsBridge: View {
    @Environment(\.openSettings) private var openSettings
    var body: some View { Color.clear.onAppear { let open = openSettings; GenerativeUI.shared.openSettings = { open() } } }
}

/// The wait, and what went wrong.
struct GenerativeStatus: View {
    private var ui: GenerativeUI { .shared }
    var body: some View {
        if let b = ui.busy, ui.busyLayer == nil {
            HStack(spacing: 8) { ProgressView().controlSize(.small); Text(b).font(.callout) }
        } else if let e = ui.error {
            Label(e, systemImage: "exclamationmark.triangle").font(.caption).foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true)
        }
    }
}
