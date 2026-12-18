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
// Brush size, hardness, opacity and flow are the shared brush settings; painting stays inside the
// selection.

final class HistoryBrushToolHandler: CanvasToolHandler {
    static let shared = HistoryBrushToolHandler()

    private var layerID: UUID?
    private var source: String?
    private var points: [CGPoint] = []
    private var pressures: [Double] = []
    private var clip: Mask?
    /// The last frozen raster, reused while the source, layer and its size stay the same.
    private var frozen: (key: String, source: DocumentModel.BrushSource?, asset: String)?

    // MARK: Events

    func down(_ e: CanvasEvent, doc: DocumentModel, session: DocumentSession) {
        layerID = nil
        doc.maskToolState.hover = e.point
        if doc.quickMask { session.alert = "Could not use the history brush because Quick Mask is on."; return }
        let src = Self.sourceDocument(doc)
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
        var id: UUID?
        switch target {
        case .layer(let l), .composite(let l): id = l
        case .newLayer:
            doc.live { d in id = DocHistoryBrush.insertLayer(in: &d) }
            if let id { doc.selectedLayerIDs = [id]; doc.targetsMask = false }
        }
        guard let id, let layer = doc.document.layer(id) else { doc.endGesture(); return }
        layerID = id
        source = asset
        clip = doc.selection.flatMap { try? PaintOps.clip($0, for: layer, in: doc.document, package: doc.package) }
        if e.modifiers.contains(.shift), let lp = doc.maskToolState.lastPoint { points = [lp, e.point] } else { points = [e.point] }
        pressures = points.map { _ in PaintSettings.shared.pressure.isEmpty ? 1 : e.pressure }
        if let s = stroke(doc: doc, session: session) { doc.live { d in PaintOps.append(.stroke(s), to: id, in: &d) } }
    }

    func drag(_ e: CanvasEvent, doc: DocumentModel, session: DocumentSession) {
        doc.maskToolState.hover = e.point
        guard layerID != nil, let last = points.last, hypot(e.point.x - last.x, e.point.y - last.y) >= max(1, session.brushSize * 0.05) else { return }
        points.append(e.point)
        pressures.append(PaintSettings.shared.pressure.isEmpty ? 1 : e.pressure)
        update(doc: doc, session: session)
    }

    func up(_ e: CanvasEvent, doc: DocumentModel, session: DocumentSession) {
        defer { layerID = nil; source = nil; points = []; pressures = []; clip = nil }
        guard layerID != nil else { return }
        if let last = points.last, hypot(e.point.x - last.x, e.point.y - last.y) >= 0.5 {
            points.append(e.point)
            pressures.append(pressures.last ?? 1)
            update(doc: doc, session: session)
        }
        doc.endGesture(label: "History Brush")
        doc.maskToolState.lastPoint = points.last
    }

    func hover(_ e: CanvasEvent?, doc: DocumentModel, session: DocumentSession) {
        doc.maskToolState.hover = e?.point
    }

    func key(_ event: NSEvent, doc: DocumentModel, session: DocumentSession) -> Bool {
        BrushKeys.handle(event, doc: doc, session: session)
    }

    func overlay(doc: DocumentModel, session: DocumentSession, mapping: CanvasMapping) -> AnyView? {
        AnyView(Canvas { ctx, _ in
            if let h = doc.maskToolState.hover {
                BrushOutline.draw(in: &ctx, at: mapping.toView(h), diameter: session.brushSize * mapping.scale, hardness: session.brushHardness)
            }
        }
        .allowsHitTesting(false))
    }

    var cursor: NSCursor { PSCursors.cursor(.brushCentre) }

    func cursor(_ c: CanvasCursorContext, doc: DocumentModel, session: DocumentSession) -> NSCursor {
        c.standard(.historyBrush)
    }

    // MARK: Painting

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
        guard let id = layerID, let l = doc.document.layer(id), let source else { return nil }
        // the Eraser's Erase to History (painting agent) paints with the Eraser's Mode: Pencil or Block tips
        let ps = PaintSettings.shared
        let em: PaintOps.EraserMode? = session.tool == .eraser ? ps.eraserMode : nil
        let block = em == .block, pencil = em == .pencil
        let usePressure = !block && !ps.pressure.isEmpty && pressures.contains { $0 < 0.999 }
        return DocHistoryBrush.stroke(points, pressures: usePressure ? pressures : nil, layer: l, in: doc.document, source: source,
                                      diameter: block ? PaintToolHandler.blockSize(doc) : session.brushSize,
                                      hardness: session.brushHardness / 100,
                                      opacity: session.brushOpacity / 100, flow: pencil ? 1 : session.brushFlow / 100,
                                      spacing: ps.spacing / 100, clip: clip, aliased: pencil, square: block, pressure: ps.pressure)
    }

    /// Replaces the stroke being painted (the last item) with the longer one.
    private func update(doc: DocumentModel, session: DocumentSession) {
        guard let id = layerID, let s = stroke(doc: doc, session: session) else { return }
        doc.live { d in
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
        PSValueField(title: "Size", value: $session.brushSize, range: 1...5000, unit: "px", help: "[ and ] change it")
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
