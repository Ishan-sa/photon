import AppKit
import PhotonCore
import SwiftUI

/// Stops a run from outside it.
final class NeuralStop: @unchecked Sendable {
    private let lock = NSLock()
    private var on = false
    var isOn: Bool { lock.withLock { on } }
    func stop() { lock.withLock { on = true } }
}

/// What the Neural Filters window works on: the filters with their settings, and a preview of them on a copy.
/// Nothing in the document changes before OK.
@MainActor @Observable final class NeuralSession {
    let doc: DocumentModel
    let layerID: UUID
    /// The Smart Filter that was double-clicked: OK runs it again in its place.
    let editing: UUID?
    private(set) var filters: [NeuralKind: NeuralFilter] = [:]
    private(set) var on: Set<NeuralKind> = []
    var selected: NeuralKind = .skinSmoothing
    var output: NeuralOutput = .newLayer
    /// Off: the layer as it is.
    var preview = true { didSet { if preview != oldValue { refresh() } } }
    /// Off: at 100%, one pixel of the layer to one of the screen.
    var fit = true { didSet { if fit != oldValue { refresh() } } }
    /// The middle of what 100% shows, in parts of the layer.
    private(set) var center = CGPoint(x: 0.5, y: 0.5)
    /// The preview's size on the screen, in its pixels.
    var viewport = CGSize(width: 800, height: 600) { didSet { if viewport != oldValue, !fit { refresh() } } }

    private(set) var shown: CGImage?
    /// Under the picture: what isn't in it, or why it can't be.
    private(set) var note = ""
    private(set) var problem: String?
    private(set) var rendering = false
    private(set) var committing = false
    private(set) var progress = 0.0
    /// The layer's size, px.
    private(set) var size: CGSize = .zero

    @ObservationIgnored private let start: PhotonDocument
    @ObservationIgnored private var small: PixelAdjust.Pixels?
    @ObservationIgnored private var whole: PixelAdjust.Pixels?
    @ObservationIgnored private var stage: (filters: [NeuralFilter], pixels: PixelAdjust.Pixels, measure: NeuralMeasure)?
    @ObservationIgnored private var generation = 0
    @ObservationIgnored private var stop = NeuralStop()

    init(doc: DocumentModel, layer: UUID, editing: UUID?) {
        self.doc = doc; layerID = layer; self.editing = editing
        start = doc.document
        for k in NeuralKind.allCases { filters[k] = NeuralFilter(k) }
        if let u = filter?.neural {
            for f in u.filters { filters[f.kind] = f; on.insert(f.kind) }
            selected = u.filters.first?.kind ?? selected
            output = .smartFilter
        }
        if let l = layer_, NeuralFilters.blocker(output, l) != nil { output = .newLayer }
    }

    private var layer_: DocLayer? { start.layer(layerID) }
    private var filter: SmartFilter? { editing.flatMap { id in layer_?.filters.first { $0.id == id } } }
    /// The filters before the one being edited: it runs on what they make.
    private var before: [SmartFilter] {
        guard let l = layer_ else { return [] }
        return Array(l.filters.prefix { $0.id != editing })
    }
    var layerName: String { layer_?.name ?? "" }
    var isGray: Bool { start.canvas.colorSpace.isGray }

    /// The filters that are on, in the order they run.
    var active: [NeuralFilter] { NeuralFilter.ordered(on.compactMap { filters[$0] }) }

    // MARK: Changing

    subscript(_ k: NeuralKind) -> NeuralFilter { filters[k] ?? NeuralFilter(k) }

    func missing(_ k: NeuralKind) -> NeuralModel? { k.isWaiting ? NeuralModel.wanted(for: k) : NeuralModels.current.missing(for: self[k]) }

    /// Why `k` can't be turned on; nil = it can.
    func cannot(_ k: NeuralKind) -> String? {
        if k.isWaiting { return "\(k.label) needs a model that Photon doesn't have yet." }
        if missing(k) != nil { return "\(k.label) needs a model that isn't installed." }
        return isGray && k.needsColor ? "\(k.label) needs a document with colors." : nil
    }

    func setOn(_ k: NeuralKind, _ v: Bool) {
        selected = k
        guard !committing, v != on.contains(k) else { return }
        if v {
            guard cannot(k) == nil else { return }
            // Super Zoom changes what every pixel is, so it runs by itself
            if k == .superZoom { on = [] } else { on.remove(.superZoom) }
            on.insert(k)
        } else { on.remove(k) }
        refresh()
    }

    func set(_ k: NeuralKind, _ key: String, _ v: Double) {
        guard !committing, self[k][key] != v else { return }
        filters[k]?[key] = v
        if on.contains(k) { refresh() } else if cannot(k) == nil { setOn(k, true) }
    }

    func reset(_ k: NeuralKind) {
        filters[k] = NeuralFilter(k, reference: self[k].reference)
        if on.contains(k) { refresh() }
    }

    /// Cancel with ⌥: as it was when it opened.
    func resetAll() {
        for k in NeuralKind.allCases { filters[k] = NeuralFilter(k) }
        on = []
        for f in filter?.neural?.filters ?? [] { filters[f.kind] = f; on.insert(f.kind) }
        refresh()
    }

    // MARK: Reference

    /// Layers with something to take colours from.
    var references: [DocLayer] {
        start.allLayers.reversed().filter { $0.id != layerID && NeuralFilters.canRead($0) }
    }

    func useReference(layer id: UUID) {
        guard let l = start.layer(id) else { return }
        let d = start, r = doc.renderer
        take { try NeuralFilters.reference(layer: l, in: d, renderer: r) }
    }
    func useReference(file u: URL) { take { try NeuralFilters.reference(file: u) } }

    private func take(_ read: @escaping @Sendable () throws -> NeuralReference) {
        let k = selected
        guard k.takesReference else { return }
        Task {
            switch await Task.detached(priority: .userInitiated, operation: { Result { try read() } }).value {
            case .success(let ref):
                filters[k]?.reference = ref
                if on.contains(k) { refresh() } else { setOn(k, true) }
            case .failure(let e): problem = e.localizedDescription
            }
        }
    }

    // MARK: Preview

    func load() async {
        guard let l = layer_ else { return }
        let d = start, r = doc.renderer, b = before
        rendering = true
        let p = await Task.detached(priority: .userInitiated) { Result { try NeuralFilters.read(l, filters: b, in: d, renderer: r, maxEdge: 1400) } }.value
        switch p {
        case .success(let p): small = p; size = p.frame.size; refresh()
        case .failure(let e): rendering = false; problem = e.localizedDescription
        }
    }

    /// The part 100% shows, in px from the layer's top left.
    var part: CGRect {
        let w = min(viewport.width, size.width), h = min(viewport.height, size.height)
        return CGRect(x: min(max(center.x * size.width - w / 2, 0), size.width - w), y: min(max(center.y * size.height - h / 2, 0), size.height - h), width: w, height: h).integral
            .intersection(CGRect(origin: .zero, size: size))
    }

    func look(at c: CGPoint) {
        let n = CGPoint(x: min(max(c.x, 0), 1), y: min(max(c.y, 0), 1))
        guard n != center else { return }
        center = n
        if !fit { refresh() }
    }

    func refresh() {
        guard let small, !committing else { return }
        generation += 1
        stop.stop()
        let gen = generation, st = NeuralStop(), f = active, space = start.canvas.colorSpace, canvas = start.canvas, on = preview && !f.isEmpty
        stop = st
        problem = nil
        note = on && fit ? Self.unseen(f) : ""
        rendering = true
        if fit {
            Task {
                try? await Task.sleep(for: .milliseconds(80))
                guard gen == generation else { return }
                let out = await Task.detached(priority: .userInitiated) { () -> (CGImage?, String?) in
                    do {
                        let p = on ? try NeuralEngine.fitPreview(f, on: small, space: space, cancelled: { st.isOn }) : small
                        return (PixelAdjustPreview.cgImage(p, canvas: canvas), nil)
                    } catch { return (PixelAdjustPreview.cgImage(small, canvas: canvas), error is CancellationError ? nil : error.localizedDescription) }
                }.value
                show(out, gen)
            }
        } else { refreshPart(gen, st, f, on) }
    }

    /// At 100%: the layer's own pixels, read the first time they're needed.
    private func refreshPart(_ gen: Int, _ st: NeuralStop, _ f: [NeuralFilter], _ on: Bool) {
        guard let l = layer_ else { return }
        let d = start, r = doc.renderer, b = before, rect = part, space = d.canvas.colorSpace, had = whole, wide = f.filter { !$0.kind.worksOnDetail }, kept = stage.flatMap { $0.filters == wide ? $0 : nil }
        progress = 0
        let step: NeuralEngine.Progress = { v in Task { @MainActor [weak self] in if let self, self.generation == gen { self.progress = v } } }
        Task {
            try? await Task.sleep(for: .milliseconds(120))
            guard gen == generation else { return }
            typealias Made = (image: CGImage?, whole: PixelAdjust.Pixels?, stage: (filters: [NeuralFilter], pixels: PixelAdjust.Pixels, measure: NeuralMeasure)?, problem: String?)
            let out = await Task.detached(priority: .userInitiated) { () -> Made in
                var w = had
                do {
                    let p = try w ?? NeuralFilters.read(l, filters: b, in: d, renderer: r)
                    w = p
                    let as_is = PixelAdjustPreview.cgImage(NeuralEngine.cropped(p, rect), canvas: d.canvas)
                    guard on else { return (as_is, w, kept, nil) }
                    do {
                        let s: (filters: [NeuralFilter], pixels: PixelAdjust.Pixels, measure: NeuralMeasure)
                        if let kept { s = kept } else {
                            let x = try NeuralEngine.stage(f, on: p, space: space, progress: step, cancelled: { st.isOn })
                            s = (wide, x, NeuralMeasure(x))
                        }
                        let q = try NeuralEngine.partPreview(f, stage: s.pixels, measure: s.measure, rect: rect, space: space, progress: step, cancelled: { st.isOn })
                        return (PixelAdjustPreview.cgImage(q, canvas: d.canvas), w, s, nil)
                    } catch { return (as_is, w, kept, error is CancellationError ? nil : error.localizedDescription) }
                } catch { return (nil, w, kept, error.localizedDescription) }
            }.value
            whole = out.whole ?? whole
            if let s = out.stage { stage = s }
            show((out.image, out.problem), gen)
        }
    }

    private func show(_ out: (CGImage?, String?), _ gen: Int) {
        guard gen == generation else { return }
        rendering = false
        if let i = out.0 { shown = i }
        problem = out.1
    }

    /// What a small copy can't show.
    private static func unseen(_ f: [NeuralFilter]) -> String {
        let d = f.filter(\.hasDetail).map(\.kind.label)
        if f.first?.kind == .superZoom { return "The frame is the part that fills the layer: drag it. 100% shows the result." }
        return d.isEmpty ? "" : "\(ListFormatter.localizedString(byJoining: d)): see 100% for what \(d.count == 1 ? "it does" : "they do") to fine detail."
    }

    /// The part of the layer Super Zoom fills it with, in parts of the layer; nil when it isn't on.
    var zoomFrame: CGRect? {
        guard on.contains(.superZoom), size.width > 0 else { return nil }
        let r = NeuralEngine.zoomPart(self[.superZoom], width: Int(size.width), height: Int(size.height))
        return CGRect(x: r.minX / size.width, y: r.minY / size.height, width: r.width / size.width, height: r.height / size.height)
    }
    func moveZoom(to c: CGPoint) {
        guard on.contains(.superZoom) else { return }
        filters[.superZoom]?["centerx"] = Double(c.x) * 100
        filters[.superZoom]?["centery"] = Double(c.y) * 100
    }

    // MARK: OK

    /// Why OK can't run; nil = it can.
    var cannotRun: String? {
        if active.isEmpty { return "Turn on a filter first." }
        if let e = NeuralEngine.refusal(active, in: start.canvas.colorSpace) { return e.localizedDescription }
        return layer_.flatMap { NeuralFilters.blocker(output, $0) }?.localizedDescription
    }
    func blocked(_ o: NeuralOutput) -> Bool {
        guard let l = layer_ else { return true }
        return editing != nil ? o != .smartFilter : NeuralFilters.blocker(o, l) != nil
    }

    func stopRunning() { stop.stop() }

    /// Runs the filters on the layer's own pixels and puts the result where Output says. True when it's done.
    func commit() async -> Bool {
        guard !committing else { return false }
        if let why = cannotRun { problem = why; return false }
        generation += 1
        stop.stop()
        let st = NeuralStop(), d = start, f = active, id = layerID, out = output, again = editing, sel = again == nil ? doc.selection : nil, r = doc.renderer
        stop = st
        committing = true; rendering = false; progress = 0; problem = nil
        defer { committing = false }
        let step: NeuralEngine.Progress = { v in Task { @MainActor [weak self] in self?.progress = v } }
        enum Done { case changed(PhotonDocument, UUID), made(PhotonDocument, DocumentPackage) }
        let done = await Task.detached(priority: .userInitiated) { () -> Result<Done, any Error> in
            Result {
                if out == .newDocument {
                    try FileManager.default.createDirectory(at: DocumentPackage.untitledDirectory, withIntermediateDirectories: true)
                    let u = DocumentPackage.untitledDirectory.appendingPathComponent("\(UUID().uuidString).\(DocumentPackage.pathExtension)", isDirectory: true)
                    let m = try NeuralFilters.newDocument(f, from: id, selection: sel, at: u, in: d, renderer: r, progress: step, cancelled: { st.isOn })
                    return .made(m.document, m.package)
                }
                var n = d
                let to = try NeuralFilters.apply(f, to: id, output: out, replacing: again, selection: sel, in: &n, renderer: r, progress: step, cancelled: { st.isOn })
                return .changed(n, to)
            }
        }.value
        switch done {
        case .failure(let e):
            if !(e is CancellationError) { problem = e.localizedDescription }
            return false
        case .success(.made(let n, let p)):
            DocumentSession.shared.open(n, in: p, named: DocumentSession.shared.copyName(of: doc))
            return true
        case .success(.changed(let n, let to)):
            guard doc.document == d else { problem = "The document has changed since this window opened, so nothing was added. Close it and open it again."; return false }
            doc.change(label: f.count == 1 ? f[0].kind.label : "Neural Filters") { $0 = n }
            if doc.selectedLayerIDs != [to] { doc.select([to]) }
            return true
        }
    }
}
