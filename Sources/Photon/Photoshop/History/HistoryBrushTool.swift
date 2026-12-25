import AppKit
import PhotonCore
import SwiftUI

// Owner: history agent. The History Brush (Y): paints the History Brush source (a snapshot or a
// History state, set in the History panel's brush column; the opening snapshot by default) back
// into the active layer, non-destructively (DocHistoryBrush in PhotonCore):
// - a paint layer gets strokes that draw its pixels as they were in the source state, from a raster
//   frozen into the package when painting starts;
// - any other layer (the Background photo, adjustments, type…) gets a "History Brush" pixel layer at
//   the top, painted from the source state's composite.
// - with alpha channels or a layer mask selected, their own greys as they were (ChannelHistoryBrush).
// Brush size, hardness, opacity and flow are the shared brush settings; painting stays inside the
// selection.

final class HistoryBrushToolHandler: CanvasToolHandler {
    static let shared = HistoryBrushToolHandler()

    private var layerID: UUID?
    private var source: String?
    private var points: [CGPoint] = []
    private var pressures: [Double] = []
    private var clip: Mask?
    /// The stroke is on greys: the channels, the state it paints from, and small copies of them from it.
    private var channels: ColorChannels?
    private var greys: (from: PhotonDocument, small: [UUID: SelectionBitmap])?
    /// The last frozen raster, reused while the source, layer and its size stay the same.
    private var frozen: (key: String, source: DocumentModel.BrushSource?, asset: String)?

    // MARK: Events

    func down(_ e: CanvasEvent, doc: DocumentModel, session: DocumentSession) {
        layerID = nil
        doc.brushSpot.point = e.point
        if doc.quickMask { session.alert = "Could not use the history brush because Quick Mask is on."; return }
        let src = Self.sourceDocument(doc)
        if !doc.greyTargets.isEmpty { beginGreys(e, from: src, doc: doc, session: session); return }
        let target: DocHistoryBrush.Target
        do { target = try DocHistoryBrush.target(active: doc.activeLayerID, current: doc.document, source: src) } catch {
            session.alert = error.localizedDescription
            return
        }
        let painted: UUID? = { switch target { case .layer(let id), .composite(let id): return id; case .newLayer: return nil } }()
        if let id = painted, let l = doc.document.layer(id) {
            if !l.locks.canPaint { session.alert = "Could not use the history brush because the layer “\(l.name)” has its pixels locked."; return }
            if !l.visible { session.alert = "Could not use the history brush because the target layer is hidden."; return }
        }
        // the raster to paint from (frozen once per source, layer and size)
        let asset: String
        do { asset = try freeze(target, doc: doc, source: src) } catch {
            session.alert = error.localizedDescription
            return
        }
        doc.beginGesture(label: "History Brush")
        // on a layer the strokes keep to the selected colour channels; a new layer does itself
        let partial = doc.partialColors
        channels = if case .newLayer = target { nil } else { partial }
        var id: UUID?
        switch target {
        case .layer(let l), .composite(let l): id = l
        case .newLayer:
            doc.live { d in
                let made = DocHistoryBrush.insertLayer(in: &d)
                let now = d
                d.update(made) { $0 = now.holding($0, to: partial) }
                id = made
            }
            if let id { doc.selectedLayerIDs = [id]; doc.targetsMask = false }
        }
        guard let id, let layer = doc.document.layer(id) else { doc.endGesture(); return }
        layerID = id
        source = asset
        clip = doc.selection.flatMap { try? PaintOps.clip($0, for: layer, in: doc.document, package: doc.package) }
        if e.modifiers.contains(.shift), let lp = doc.maskToolState.lastPoint { points = [lp, e.point] } else { points = [e.point] }
        LiveBrush.shared.begin(e, points: points.count, doc: doc, session: session)
        pressures = points.map { _ in pressureOn ? e.pressure : 1 }
        if let s = stroke(doc: doc, session: session) { doc.live { d in PaintOps.append(.stroke(s), to: id, in: &d) } }
    }

    func drag(_ e: CanvasEvent, doc: DocumentModel, session: DocumentSession) {
        doc.brushSpot.point = e.point
        guard layerID != nil || greys != nil, let last = points.last, hypot(e.point.x - last.x, e.point.y - last.y) >= max(1, session.brushSize * 0.05) else { return }
        points.append(e.point)
        pressures.append(pressureOn ? e.pressure : 1)
        LiveBrush.shared.add(1, e)
        update(doc: doc, session: session)
    }

    func up(_ e: CanvasEvent, doc: DocumentModel, session: DocumentSession) {
        defer { layerID = nil; source = nil; points = []; pressures = []; clip = nil; greys = nil; LiveBrush.shared.end() }
        guard layerID != nil || greys != nil else { return }
        if let last = points.last, hypot(e.point.x - last.x, e.point.y - last.y) >= 0.5 {
            points.append(e.point)
            pressures.append(pressures.last ?? 1)
            LiveBrush.shared.rest()
            update(doc: doc, session: session)
        }
        if let g = greys {
            if let s = stroke(doc: doc, session: session) {
                let r = doc.renderer
                GreysWork.shared.start("History Brush", doc) { try DocumentChannels.historyBrush(s, from: g.from, on: $0, in: &$1, renderer: r) }
            } else { ChannelPreview.shared.clear() }
            doc.maskToolState.lastPoint = points.last
            return
        }
        doc.endGesture(label: "History Brush")
        doc.maskToolState.lastPoint = points.last
    }

    func hover(_ e: CanvasEvent?, doc: DocumentModel, session: DocumentSession) {
        doc.brushSpot.point = e?.point
    }

    func key(_ event: NSEvent, doc: DocumentModel, session: DocumentSession) -> Bool {
        BrushKeys.handle(event, doc: doc, session: session)
    }

    func overlay(doc: DocumentModel, session: DocumentSession, mapping: CanvasMapping) -> AnyView? {
        AnyView(BrushRing(doc: doc, session: session, mapping: mapping))
    }

    var cursor: NSCursor { PSCursors.cursor(.brushCentre) }

    func cursor(_ c: CanvasCursorContext, doc: DocumentModel, session: DocumentSession) -> NSCursor {
        c.standard(.historyBrush)
    }

    // MARK: Painting

    /// A stroke on the selected alpha channels or the targeted layer mask.
    private func beginGreys(_ e: CanvasEvent, from src: PhotonDocument, doc: DocumentModel, session: DocumentSession) {
        if doc.maskIsLocked(for: .historyBrush) { return }
        GreysWork.shared.land()
        let c = doc.document.canvas, k = min(1, 1600 / Double(max(c.width, c.height, 1)))
        let w = max(1, Int((Double(c.width) * k).rounded())), h = max(1, Int((Double(c.height) * k).rounded()))
        do {
            var small: [UUID: SelectionBitmap] = [:]
            for id in doc.greyTargets { small[id] = try DocumentChannels.earlier(id, in: src, canvas: c, width: w, height: h, renderer: doc.renderer) }
            greys = (src, small)
        } catch { session.alert = error.localizedDescription; return }
        source = "earlier"
        clip = doc.selection
        if e.modifiers.contains(.shift), let lp = doc.maskToolState.lastPoint { points = [lp, e.point] } else { points = [e.point] }
        LiveBrush.shared.begin(e, points: points.count, doc: doc, session: session)
        pressures = points.map { _ in pressureOn ? e.pressure : 1 }
        update(doc: doc, session: session)
    }

    /// The state the brush paints from: the chosen source, else the opening snapshot.
    @MainActor static func sourceDocument(_ doc: DocumentModel) -> PhotonDocument {
        doc.historyBrushSource?.document ?? doc.snapshots.first?.document ?? doc.document
    }

    @MainActor static func sourceLabel(_ doc: DocumentModel) -> String {
        doc.historyBrushSource?.label ?? doc.title
    }

    private func freeze(_ target: DocHistoryBrush.Target, doc: DocumentModel, source: PhotonDocument) throws -> String {
        let size: String = {
            if case .layer(let id) = target, let l = doc.document.layer(id), case .paint(let p) = l.content { return "\(id)|\(p.width)x\(p.height)" }
            return "composite|\(doc.document.canvas.width)x\(doc.document.canvas.height)"
        }()
        let key = "\(doc.id)|\(doc.package.directory.path)|\(size)"
        if let f = frozen, f.key == key, f.source == doc.historyBrushSource,
           FileManager.default.fileExists(atPath: doc.package.assetURL(f.asset).path) {
            return f.asset
        }
        let asset = try DocHistoryBrush.freezeSource(for: target, current: doc.document, source: source, renderer: doc.renderer)
        frozen = (key, doc.historyBrushSource, asset)
        return asset
    }

    private func stroke(doc: DocumentModel, session: DocumentSession) -> PaintStroke? {
        let c = doc.document.canvas
        let canvas = greys == nil ? nil : DocLayer(.paint(PaintContent(width: c.width, height: c.height, transform: .centred(in: c))))
        guard let l = canvas ?? layerID.flatMap({ doc.document.layer($0) }), let source else { return nil }
        // the Eraser's Erase to History (painting agent) paints with the Eraser's Mode: Pencil or Block tips
        let ps = PaintSettings.shared
        let em: PaintOps.EraserMode? = session.tool == .eraser ? ps.eraserMode : nil
        let block = em == .block, pencil = em == .pencil
        let usePressure = !block && pressureOn && pressures.contains { $0 < 0.999 }
        var s = DocHistoryBrush.stroke(points, pressures: usePressure ? pressures : nil, layer: l, in: doc.document, source: source,
                                      diameter: block ? PaintToolHandler.blockSize(doc) : session.brushSize,
                                      hardness: session.brushHardness / 100,
                                      opacity: session.brushOpacity / 100, flow: pencil ? 1 : session.brushFlow / 100,
                                      spacing: ps.spacing / 100, clip: clip, aliased: pencil, square: block, pressure: ps.pressure)
        if !block { LiveBrush.shared.dress(&s.stroke, pressure: false) }
        if greys == nil { s.channels = channels }
        return s
    }
    private var pressureOn: Bool { !PaintSettings.shared.pressure.isEmpty || LiveBrush.shared.mark != nil }

    /// Replaces the stroke being painted (the last item) with the longer one.
    private func update(doc: DocumentModel, session: DocumentSession) {
        if let greys {
            if let s = stroke(doc: doc, session: session) { ChannelPreview.shared.show(.earlier(s, greys.small), on: doc.greyTargets, in: doc) }
            return
        }
        guard let id = layerID, let s = stroke(doc: doc, session: session) else { return }
        doc.paintLive { d in
            d.update(id) { l in
                guard case .paint(var pc) = l.content, let i = pc.items.indices.last, case .stroke = pc.items[i] else { return }
                pc.items[i] = .stroke(s)
                l.content = .paint(pc)
            }
        }
    }

    // MARK: Options bar

    private static var installed = false
    /// Registers the History Brush's options bar (once).
    @MainActor static func installOptionsBar() {
        guard !installed else { return }
        installed = true
        PSOptionsBar.register(.historyBrush) { s, d in AnyView(HistoryBrushOptionsBar(session: s, doc: d)) }
    }
}

struct HistoryBrushOptionsBar: View {
    @Bindable var session: DocumentSession
    let doc: DocumentModel?

    var body: some View {
        PSValueField(title: "Size", value: $session.brushSize, range: 1...5000, unit: "px", help: psBrushSizeHelp())
        PSValueField(title: "Hardness", value: $session.brushHardness, range: 0...100, unit: "%", help: "⇧[ and ⇧] change it")
        Rectangle().fill(Color.white.opacity(0.1)).frame(width: 1, height: 18)
        PSValueField(title: "Opacity", value: $session.brushOpacity, range: 1...100, unit: "%", help: "1…0 set it")
        PSValueField(title: "Flow", value: $session.brushFlow, range: 1...100, unit: "%", help: "⇧1…⇧0 set it")
        Rectangle().fill(Color.white.opacity(0.1)).frame(width: 1, height: 18)
        if let doc {
            Menu {
                ForEach(doc.snapshots) { s in
                    Button(s.isOpening ? doc.title : s.name) {
                        doc.historyBrushSource = DocumentModel.BrushSource(label: s.isOpening ? doc.title : s.name, document: s.document, snapshotID: s.id)
                    }
                }
                Divider()
                ForEach(Array(doc.historyLabels.enumerated()).reversed(), id: \.offset) { i, label in
                    Button(i == 0 ? "Open" : label) {
                        if let d = doc.historyDocument(at: i) {
                            doc.historyBrushSource = DocumentModel.BrushSource(label: i == 0 ? "Open" : label, document: d, snapshotID: nil)
                        }
                    }
                }
            } label: {
                Text("Source: \(HistoryBrushToolHandler.sourceLabel(doc))").lineLimit(1)
            }
            .menuStyle(.borderlessButton).fixedSize()
            .help("The History state or snapshot it paints from (also the History panel's brush column)")
            Text(hint(doc)).foregroundStyle(.secondary).lineLimit(1)
        }
    }

    private func hint(_ doc: DocumentModel) -> String {
        let src = HistoryBrushToolHandler.sourceDocument(doc)
        if !doc.greyTargets.isEmpty { return "Painting \(doc.greyTargetName) back from the source" }
        do {
            switch try DocHistoryBrush.target(active: doc.activeLayerID, current: doc.document, source: src) {
            case .layer: return "Painting “\(doc.activeLayer?.name ?? "")” back from the source"
            case .composite: return "Painting the source's look onto “\(doc.activeLayer?.name ?? "")”"
            case .newLayer: return "Paints the source's look onto a new History Brush layer at the top"
            }
        } catch {
            return error.localizedDescription
        }
    }
}
