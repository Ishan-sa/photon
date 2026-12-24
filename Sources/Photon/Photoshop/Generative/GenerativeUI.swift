import AppKit
import PhotonCore
import SwiftUI

// Generative Fill, Generative Expand, Generate Image and a Generative Layer's "generate more": the
// engines there are, and the one generation that can be going on. An engine is only ever asked from
// `start`, which only the Generate buttons call.

@MainActor @Observable final class GenerativeUI {
    static let shared = GenerativeUI()
    /// The harness's stand-in engines.
    @ObservationIgnored static var stub: [InpaintEngine]?

    /// The engine picked last, kept between runs.
    var engineID: String = UserDefaults.standard.string(forKey: "ps.generative.engine") ?? "" {
        didSet { if Self.stub == nil { UserDefaults.standard.set(engineID, forKey: "ps.generative.engine") } }
    }
    var count = GenerativeEngines.usual

    /// What's being made ("Generating…"), and for which layer when it's a Properties panel's.
    private(set) var busy: String?
    private(set) var busyLayer: UUID?
    var error: String?
    /// Opens Photon's Settings (SettingsBridge).
    @ObservationIgnored var openSettings: (() -> Void)?
    @ObservationIgnored private var task: Task<Void, Never>?
    @ObservationIgnored private var run = 0

    var engines: [InpaintEngine] {
        if let s = Self.stub { return s }
        var list: [InpaintEngine] = [ContentAwareEngine()]
        // an automated run has nothing that sends
        for e in DocumentSession.shared.library?.engines ?? [] where !list.contains(where: { $0.id == e.id }) {
            if QuietRun.on, GenerativeEngines.destination(e) != nil { continue }
            list.append(e)
        }
        return list
    }

    /// The engine picked, or one that takes a prompt, or Content-Aware.
    var engine: InpaintEngine { let l = engines; return l.first { $0.id == engineID } ?? GenerativeEngines.prompted(l).first ?? l.first ?? ContentAwareEngine() }
    var drawing: [TextToImageEngine] { GenerativeEngines.drawing(from: engines) }
    var drawer: TextToImageEngine? { drawing.first { $0.id == engineID } ?? drawing.first }

    /// Asks an engine, off the main thread. `landed` gets what it made when it wasn't cancelled.
    func start<T: Sendable>(_ what: String, layer: UUID? = nil, _ work: @escaping @Sendable () async throws -> T, landed: @escaping (T) -> Void) {
        guard busy == nil else { return }
        busy = what; busyLayer = layer; error = nil
        run += 1
        let mine = run
        let job = Task.detached(priority: .userInitiated) { try await work() }
        task = Task {
            let r = await withTaskCancellationHandler { await job.result } onCancel: { job.cancel() }
            guard mine == run else { return }                    // cancelled, and perhaps another has begun
            busy = nil; busyLayer = nil; task = nil
            switch r {
            case .success(let x): landed(x)
            case .failure(is CancellationError): break
            case .failure(let e): error = e.localizedDescription
            }
        }
    }

    /// Stops waiting at once; the request is dropped, and whatever still comes back is ignored.
    func cancel() {
        guard busy != nil else { return }
        run += 1
        task?.cancel()
        task = nil; busy = nil; busyLayer = nil
    }
}

extension DocumentModel {
    /// What a generation made, as one History step. False when the document has changed too much to take it.
    @discardableResult
    func land(_ made: GenerativeDocument.Made, from old: PhotonDocument, label: String) -> Bool {
        guard let d = GenerativeDocument.landing(made, from: old, in: document) else {
            DocumentSession.shared.alert = "The document changed while the picture was being made, and it no longer fits. Nothing was added."
            return false
        }
        change(label: label) { $0 = d }
        activeLayerID = made.layer
        return true
    }

    /// Edit ▸ Generative Fill needs a selection, and a document whose colour mode it knows.
    var canGenerativeFill: Bool { selection != nil && editsWholePicture && GenerativeDocument.refusal(document.canvas) == nil }

    /// Generate, in the Generative Fill dialog: a Generative Layer masked by the selection.
    func generativeFill(prompt: String, done: @escaping () -> Void = {}) {
        guard let sel = selection else { GenerativeUI.shared.error = GenerativeError.noSelection.localizedDescription; return }
        let ui = GenerativeUI.shared, before = document, active = activeLayerID, renderer = renderer
        let q = GenerativeRequest(engine: ui.engine, prompt: prompt, count: ui.count)
        ui.start("Generating…") { try await GenerativeDocument.fill(sel, request: q, active: active, in: before, renderer: renderer) } landed: { [weak self] made in
            guard let self else { return }
            if land(made, from: before, label: "Generative Fill") { selection = nil }      // the step remembers it: undo brings it back
            done()
        }
    }

    /// Edit ▸ Generate Image with a document open: a new layer, as big as fits the canvas.
    func generateImage(_ prompt: String, size: CGSize, engine: TextToImageEngine, done: @escaping () -> Void = {}) {
        let ui = GenerativeUI.shared, before = document, active = activeLayerID, renderer = renderer, n = ui.count
        ui.start("Generating…") {
            try await GenerativeDocument.image(prompt, size: size, count: n, engine: engine, active: active, in: before, renderer: renderer)
        } landed: { [weak self] made in
            self?.land(made, from: before, label: "Generate Image")
            done()
        }
    }

    /// Generate (and Generate Similar) in a Generative Layer's Properties.
    func generateMore(_ id: UUID, prompt: String, similar: Bool = false) {
        let ui = GenerativeUI.shared, before = document, renderer = renderer, isImage = document.layer(id)?.generative?.kind == .image && !similar
        let engine = isImage ? ui.engines.first { $0.id == ui.drawer?.id } ?? ui.engine : ui.engine
        let q = GenerativeRequest(engine: engine, prompt: prompt, count: ui.count)
        ui.start(similar ? "Generating similar…" : "Generating…", layer: id) {
            try await GenerativeDocument.more(id, request: q, similar: similar, in: before, renderer: renderer)
        } landed: { [weak self] made in
            guard let self else { return }
            let active = activeLayerID
            land(made, from: before, label: similar ? "Generate Similar" : "Generate Variations")
            if let active { activeLayerID = active }              // the person may be on another layer by now
        }
    }

    func selectVariation(_ n: Int, of id: UUID) { change(label: "Select Variation") { try? GenerativeDocument.select(n, of: id, in: &$0) } }
    func deleteVariation(_ n: Int, of id: UUID) { change(label: "Delete Variation") { try? GenerativeDocument.delete(n, of: id, in: &$0) } }
}
