import AppKit
import PhotonCore
import SwiftUI
import UniformTypeIdentifiers

/// Image ▸ Adjustments ▸ Match Color…, laid out as Photoshop's: Destination Image (with Ignore
/// Selection when Applying Adjustment), Image Options (Luminance, Color Intensity, Fade,
/// Neutralize) and Image Statistics (the selection switches, Source and Layer, Load / Save
/// Statistics).
@MainActor @Observable final class MatchColorModel {
    struct Source: Hashable { var doc: UUID; var layer: UUID? }

    let doc: DocumentModel
    let layerID: UUID
    let rasterize: Bool
    var settings = MatchColor() { didSet { if settings != oldValue { refresh() } } }
    /// nil = None.
    var source: UUID? { didSet { if source != oldValue { layer = nil; measure() } } }
    /// nil = Merged.
    var layer: UUID? { didSet { if layer != oldValue { measure() } } }
    var selectionInSource = true { didSet { measure() } }
    var preview = true { didSet { refresh() } }
    private(set) var thumbnail: CGImage?
    /// Statistics from a file, while no document is chosen.
    private(set) var loaded: String?

    @ObservationIgnored private var small: PixelAdjust.Pixels?
    @ObservationIgnored private var selection: [Float]?
    @ObservationIgnored private let start: PhotonDocument
    @ObservationIgnored private var generation = 0
    @ObservationIgnored private var measuring = 0

    init(doc: DocumentModel, layer: UUID, rasterize: Bool) {
        self.doc = doc; layerID = layer; self.rasterize = rasterize
        start = doc.document
    }

    var target: String { "\(doc.title) (\(start.layer(layerID)?.name ?? ""), \(start.canvas.modeLabel))" }
    var hasSelection: Bool { doc.selection != nil }
    var documents: [DocumentModel] { DocumentSession.shared.documents }
    var sourceDoc: DocumentModel? { source.flatMap { s in documents.first { $0.id == s } } }
    var sourceHasSelection: Bool { sourceDoc?.selection != nil }
    /// Layers with something to measure.
    var layers: [DocLayer] {
        sourceDoc?.document.allLayers.reversed().filter { l in if case .adjustment = l.content { return false }; return !l.isGroup } ?? []
    }

    func load() async {
        let d = start, r = doc.renderer, id = layerID, sel = doc.selection
        guard let l = d.layer(id) else { return }
        let (a, s) = await Task.detached(priority: .userInitiated) {
            // the statistics' own size, so the preview and the result agree
            let p = PixelAdjust.read(l, in: d, renderer: r, maxEdge: ColorStatistics.edge)
            return (p, PixelAdjust.selection(sel, over: p, in: d, package: r.package))
        }.value
        small = a; selection = s
        settings.target = ColorStatistics(a, selection: settings.selectionInTarget ? s : nil)
        refresh()
    }

    func remeasureTarget() {
        guard let a = small else { return }
        settings.target = ColorStatistics(a, selection: settings.selectionInTarget ? selection : nil)
    }

    /// The source's statistics and its thumbnail.
    func measure() {
        measuring += 1
        let n = measuring
        guard let s = sourceDoc else { if loaded == nil { settings.source = nil; thumbnail = nil }; return }
        loaded = nil
        // this document as it was: the preview mustn't feed itself
        let d = s.id == doc.id ? start : s.document, r = s.renderer, l = layer.flatMap { d.layer($0) }, sel = selectionInSource ? s.selection : nil
        Task {
            let (st, img) = await Task.detached(priority: .userInitiated) { () -> (ColorStatistics?, CGImage?) in
                let p = l.map { PixelAdjust.read($0, in: d, renderer: r, maxEdge: ColorStatistics.edge) } ?? PixelAdjust.readMerged(d, renderer: r, maxEdge: ColorStatistics.edge)
                return (ColorStatistics(p, selection: PixelAdjust.selection(sel, over: p, in: d, package: r.package)), PixelAdjustPreview.cgImage(p, canvas: d.canvas))
            }.value
            guard n == measuring else { return }
            thumbnail = img
            settings.source = st
        }
    }

    func refresh() {
        guard let a = small else { return }
        generation += 1
        let gen = generation, s = settings, sel = selection, d = start, r = doc.renderer, id = layerID, on = preview
        Task {
            try? await Task.sleep(for: .milliseconds(25))
            guard gen == generation else { return }
            guard on else { show(nil); return }
            let l = await Task.detached(priority: .userInitiated) { PixelAdjustPreview.layer(.matchColor(s), a, selection: sel, layer: id, in: d, renderer: r) }.value
            guard gen == generation else { return }
            show(l)
        }
    }

    private func show(_ l: DocLayer?) {
        let d = start, id = layerID
        doc.live { x in x = d; if let l { x.update(id) { $0 = l } } }
    }

    func finish(_ ok: Bool) {
        generation += 1; measuring += 1
        show(nil)
        doc.endGesture()
        if ok { PixelAdjustCommands.run(.matchColor(settings), doc, rasterize: rasterize) }
    }

    // MARK: Statistics files (Photon's own JSON; Photoshop's .sta isn't documented)

    static let type = UTType(filenameExtension: "json") ?? .json

    func save() {
        guard let st = settings.source else { return }
        let p = NSSavePanel()
        p.allowedContentTypes = [Self.type]
        p.nameFieldStringValue = "Match Color Statistics.json"
        guard p.runModal() == .OK, let u = p.url else { return }
        do { try JSONEncoder().encode(st).write(to: u, options: .atomic) } catch { DocumentSession.shared.alert = "Couldn't save the statistics: \(error.localizedDescription)" }
    }

    func open() {
        let p = NSOpenPanel()
        p.allowedContentTypes = [Self.type]
        guard p.runModal() == .OK, let u = p.url else { return }
        use(u)
    }

    func use(_ u: URL) {
        do {
            let st = try JSONDecoder().decode(ColorStatistics.self, from: Data(contentsOf: u))
            loaded = u.lastPathComponent
            source = nil
            thumbnail = nil
            settings.source = st
        } catch { DocumentSession.shared.alert = "“\(u.lastPathComponent)” isn't a Match Color statistics file." }
    }
}

@MainActor enum MatchColorDialog {
    private(set) static var current: MatchColorModel?

    static func present(_ doc: DocumentModel, rasterize: Bool) {
        guard let id = doc.activeLayerID else { return }
        let m = MatchColorModel(doc: doc, layer: id, rasterize: rasterize)
        doc.beginGesture(label: "Match Color")
        let shown = AdjustPanel.present("Match Color", cancel: { finish(false) }) { MatchColorView(model: m, finish: { finish($0) }) }
        guard shown else { doc.endGesture(); return }
        current = m
        Task { await m.load() }
    }

    static func finish(_ ok: Bool) {
        guard let m = current else { return }
        current = nil
        AdjustPanel.close()
        m.finish(ok)
    }
}

struct MatchColorView: View {
    @Bindable var model: MatchColorModel
    let finish: (Bool) -> Void

    var body: some View {
        HStack(alignment: .top, spacing: 16) {
            VStack(alignment: .leading, spacing: 10) {
                GroupBox("Destination Image") {
                    VStack(alignment: .leading, spacing: 8) {
                        HStack { Text("Target:"); Text(model.target).lineLimit(1).truncationMode(.middle) }
                        Toggle("Ignore Selection when Applying Adjustment", isOn: $model.settings.ignoreSelection).toggleStyle(.checkbox).disabled(!model.hasSelection)
                        Text("Image Options").font(.system(size: 11, weight: .semibold)).foregroundStyle(.secondary)
                        AdjustRow(title: "Luminance", value: $model.settings.luminance, range: 1...200, reset: 100, labelWidth: 100)
                        AdjustRow(title: "Color Intensity", value: $model.settings.intensity, range: 1...200, reset: 100, labelWidth: 100)
                        AdjustRow(title: "Fade", value: $model.settings.fade, range: 0...100, labelWidth: 100)
                        Toggle("Neutralize", isOn: $model.settings.neutralize).toggleStyle(.checkbox)
                    }
                    .padding(6)
                }
                GroupBox("Image Statistics") {
                    HStack(alignment: .top, spacing: 12) {
                        VStack(alignment: .leading, spacing: 8) {
                            Toggle("Use Selection in Source to Calculate Colors", isOn: $model.selectionInSource).toggleStyle(.checkbox).disabled(!model.sourceHasSelection)
                            Toggle("Use Selection in Target to Calculate Colors", isOn: Binding(get: { model.settings.selectionInTarget }, set: { model.settings.selectionInTarget = $0; model.remeasureTarget() }))
                                .toggleStyle(.checkbox).disabled(!model.hasSelection)
                            HStack {
                                Text("Source:").frame(width: 50, alignment: .trailing)
                                Picker("", selection: $model.source) {
                                    Text(model.loaded ?? "None").tag(UUID?.none)
                                    ForEach(model.documents) { Text($0.title).tag(UUID?.some($0.id)) }
                                }
                                .labelsHidden().frame(width: 190, alignment: .leading)
                            }
                            HStack {
                                Text("Layer:").frame(width: 50, alignment: .trailing)
                                Picker("", selection: $model.layer) {
                                    Text("Merged").tag(UUID?.none)
                                    ForEach(model.layers) { Text($0.name).tag(UUID?.some($0.id)) }
                                }
                                .labelsHidden().frame(width: 190, alignment: .leading).disabled(model.source == nil)
                            }
                            HStack {
                                Button("Load Statistics…") { model.open() }
                                Button("Save Statistics…") { model.save() }.disabled(model.settings.source == nil)
                            }
                            .controlSize(.small)
                        }
                        ZStack {
                            Rectangle().fill(Color.black.opacity(0.4))
                            if let t = model.thumbnail { Image(decorative: t, scale: 1).resizable().aspectRatio(contentMode: .fit) }
                        }
                        .frame(width: 110, height: 90)
                    }
                    .padding(6)
                }
            }
            .frame(width: 440)
            VStack(alignment: .leading, spacing: 8) {
                Button("OK") { finish(true) }.keyboardShortcut(.defaultAction).frame(width: 90)
                PSCancelButton(cancel: { finish(false) }, reset: { let t = model.settings.target; var s = MatchColor(); s.target = t; model.source = nil; model.settings = s }).frame(width: 90)
                Toggle("Preview", isOn: $model.preview).toggleStyle(.checkbox).padding(.top, 4)
            }
        }
    }
}
