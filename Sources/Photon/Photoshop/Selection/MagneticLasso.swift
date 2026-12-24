import AppKit
import PhotonCore
import SwiftUI

// Photoshop's Magnetic Lasso (L group): click once, then move along an edge (button up or down)
// and the outline snaps to it; fastening points are laid down as you go (Frequency) or with a
// click. Delete removes the last fastening point, double-click or Return closes the outline along
// the edges (⌥-double-click: with a straight segment), clicking the start closes it, Esc cancels.
// ⌥-drag draws freehand, ⌥-click adds straight segments, as Photoshop's Lasso / Polygonal Lasso.
// [ and ] change the Width; Caps Lock shows the Width as the cursor. Edges are read from the
// composite (PhotonCore MagneticLasso).

/// The Magnetic Lasso's options and what it's tracing (observed by its overlay and options bar).
@MainActor @Observable final class MagneticLassoUI {
    static let shared = MagneticLassoUI()
    var options = MagneticLassoOptions()
    /// The outline being traced, per document.
    var traces: [UUID: MagneticLassoTrace] = [:]
}

final class MagneticLassoToolHandler: CanvasToolHandler {
    static let shared = MagneticLassoToolHandler()

    private var op: SelectionOp = .replace
    private var docID: UUID?
    private var moving: OutlineDrag?
    /// ⌥-drag: freehand points since the button went down.
    private var freehand = false
    /// The pointer, for rebuilding the live wire when the edge map arrives.
    private var pointer: CGPoint?
    /// The edge map and the document revision it was read at.
    private var edges: (doc: UUID, revision: Int, map: EdgeMap)?
    private var loading: (doc: UUID, revision: Int)?
    /// Long edge the edge map is read at (it runs while you trace).
    static let edgeMaxEdge: CGFloat = 3072
    /// The view scale while tracing (fastening spacing is in view px).
    private var viewScale: Double = 1

    private var ui: MagneticLassoUI { .shared }

    private func trace(_ doc: DocumentModel) -> MagneticLassoTrace? { ui.traces[doc.id] }

    var active: Bool { docID.map { ui.traces[$0] != nil } ?? false }

    // MARK: Events

    func down(_ e: CanvasEvent, doc: DocumentModel, session: DocumentSession) {
        if docID != doc.id { cancel(doc) }
        docID = doc.id
        viewScale = max(doc.viewScale, 1e-4)
        moving = nil
        let option = e.modifiers.contains(.option)
        if var t = trace(doc) {
            // closing: double-click, or a click on the start
            if e.clickCount >= 2 { close(doc, straight: option); return }
            if t.anchors.count > 1, viewDistance(t.start, e.point) < 8 { close(doc, straight: option); return }
            if option {
                // ⌥-click: a straight segment to here; ⌥-drag from here: freehand
                t.fasten([t.lastAnchor, e.point])
                freehand = true
            } else {
                // a click fastens where the live wire ends (snapped), or here
                updateLive(&t, to: e.point, pressure: e.pressure)
                t.fasten(t.live.count > 1 ? t.live : [t.lastAnchor, e.point])
            }
            ui.traces[doc.id] = t
            return
        }
        if OutlineDrag.begins(e, doc: doc) { moving = OutlineDrag(start: e.point); return }
        op = SelectionOp.from(shift: e.modifiers.contains(.shift), option: option) ?? SelectionUI.shared.options.mode
        loadEdges(doc)
        // the first fastening point snaps to an edge too
        let start = edges.flatMap { MagneticLasso.snap(e.point, map: $0.map, width: ui.options.width(pressure: e.pressure),
                                                       contrast: ui.options.contrast) } ?? e.point
        var t = MagneticLassoTrace(start: start)
        t.live = [start]
        ui.traces[doc.id] = t
        freehand = false
        pointer = e.point
    }

    func drag(_ e: CanvasEvent, doc: DocumentModel, session: DocumentSession) {
        if let m = moving { m.drag(e, doc: doc); return }
        guard doc.id == docID, var t = trace(doc) else { return }
        pointer = e.point
        if freehand || e.modifiers.contains(.option) {
            // freehand: each point is fixed as it's drawn
            if !freehand { freehand = true; t.live = [t.lastAnchor] }
            if viewDistance(t.lastAnchor, e.point) >= 1.5 { t.fasten([t.lastAnchor, e.point]) }
        } else {
            updateLive(&t, to: e.point, pressure: e.pressure)
        }
        ui.traces[doc.id] = t
    }

    func up(_ e: CanvasEvent, doc: DocumentModel, session: DocumentSession) {
        if let m = moving { moving = nil; m.end(doc: doc); return }
        freehand = false
    }

    func hover(_ e: CanvasEvent?, doc: DocumentModel, session: DocumentSession) {
        guard let e, doc.id == docID, var t = trace(doc) else { return }
        pointer = e.point
        viewScale = max(doc.viewScale, 1e-4)
        updateLive(&t, to: e.point, pressure: e.pressure)
        ui.traces[doc.id] = t
    }

    func key(_ event: NSEvent, doc: DocumentModel, session: DocumentSession) -> Bool {
        // the brush size keys, [ and ]: the Width, one px at a time (whether tracing or not)
        if event.modifierFlags.intersection([.command, .control, .option]).isEmpty,
           let id = PSShortcutActions.single(for: event)?.id, id == "paint.smaller" || id == "paint.larger" {
            ui.options.width = min(256, max(1, ui.options.width + (id == "paint.larger" ? 1 : -1)))
            return true
        }
        guard doc.id == docID, var t = trace(doc) else { return false }
        switch event.keyCode {
        case 36, 76: close(doc, straight: event.modifierFlags.contains(.option)); return true     // Return / Enter
        case 53: cancel(doc); return true                                                         // Esc
        case 51, 117:                                                                             // Delete
            if t.removeLastAnchor() {
                // the wire to the pointer again, without laying the deleted points straight back down
                if let p = pointer { updateLive(&t, to: p, pressure: 1, fasten: false) }
                ui.traces[doc.id] = t
            } else {
                cancel(doc)
            }
            return true
        default: return false
        }
    }

    func overlay(doc: DocumentModel, session: DocumentSession, mapping: CanvasMapping) -> AnyView? {
        AnyView(ZStack {
            SelectionToolOverlay(doc: doc, mapping: mapping)       // the outline being moved
            MagneticLassoOverlay(doc: doc, mapping: mapping)
        })
    }

    var cursor: NSCursor { PSCursors.cursor(.magneticLasso) }

    /// The magnetic lasso with the op's badge; Caps Lock: a circle the size of the Width (Photoshop).
    func cursor(_ c: CanvasCursorContext, doc: DocumentModel, session: DocumentSession) -> NSCursor {
        if c.precise {
            return BrushTipCursors.widthCircle(diameter: ui.options.width * 2 * c.mapping.scale)
        }
        if active, doc.id == docID {
            // a trace in progress keeps its op; ⌥ shows the lasso it would switch to
            let g: PSCursorGlyph = c.modifiers.contains(.option) ? .polygonLasso : .magneticLasso
            return PSCursors.cursor(g, badge: PSCursorBadge(op))
        }
        return c.standard(.magneticLasso, mode: SelectionUI.shared.options.mode) { i in
            i.insideSelection = c.point.map(doc.selectionContains) ?? false
        }
    }

    // MARK: Tracing

    /// The live wire from the last fastening point to the edge nearest `p`, and Frequency's
    /// automatic fastening points.
    private func updateLive(_ t: inout MagneticLassoTrace, to p: CGPoint, pressure: Double, fasten: Bool = true) {
        let o = ui.options
        guard let map = edges?.map else { t.live = [t.lastAnchor, p]; return }
        let w = o.width(pressure: pressure)
        let target = MagneticLasso.snap(p, map: map, width: w, contrast: o.contrast) ?? p
        t.live = MagneticLasso.path(from: t.lastAnchor, to: target, map: map, contrast: o.contrast, margin: w + 4)
        while fasten, t.autoFasten(spacing: o.fastenSpacing, k: viewScale) {}
    }

    /// Reads the composite's edges (once per document revision), off the main thread.
    private func loadEdges(_ doc: DocumentModel) {
        let rev = doc.revision
        if let e = edges, e.doc == doc.id, e.revision == rev { return }
        if let l = loading, l.doc == doc.id, l.revision == rev { return }
        loading = (doc.id, rev)
        let scale = Double(min(1, Self.edgeMaxEdge / CGFloat(max(doc.document.canvas.width, doc.document.canvas.height, 1))))
        Task { @MainActor in
            let bmp = await doc.selectionSource(sampleAll: true, maxEdge: Self.edgeMaxEdge)
            let map = await Task.detached(priority: .userInitiated) { EdgeMap(rgba: bmp, scale: scale) }.value
            self.loading = nil
            self.edges = (doc.id, rev, map)
            // the trace so far was straight lines: snap from here on
            if var t = self.trace(doc), let p = self.pointer {
                self.updateLive(&t, to: p, pressure: 1)
                self.ui.traces[doc.id] = t
            }
        }
    }

    /// Waits for the edge map (the harness traces right after the first click).
    func waitForEdges(_ doc: DocumentModel) async {
        loadEdges(doc)
        for _ in 0..<200 where !(edges?.doc == doc.id && edges?.revision == doc.revision) {
            try? await Task.sleep(for: .milliseconds(25))
        }
    }

    private func close(_ doc: DocumentModel, straight: Bool) {
        guard var t = trace(doc) else { return }
        // back to the start along the edges (or straight with ⌥)
        if !straight, let map = edges?.map, t.lastAnchor != t.start {
            t.fasten(MagneticLasso.path(from: t.lastAnchor, to: t.start, map: map, contrast: ui.options.contrast, margin: ui.options.width + 4))
        }
        let pts = MagneticLasso.simplify(t.points, tolerance: 0.35)
        cancel(doc)
        guard pts.count >= 3, LassoToolHandler.area(pts) >= 1 else { clickDeselects(op: op, doc: doc); return }
        commitSelectionShape(DocumentSelection.polygon(pts, canvas: doc.document.size), op: op, label: "Magnetic Lasso", doc: doc)
    }

    func cancel(_ doc: DocumentModel) {
        ui.traces[doc.id] = nil
        freehand = false
    }

    private func viewDistance(_ a: CGPoint, _ b: CGPoint) -> CGFloat {
        hypot(a.x - b.x, a.y - b.y) * viewScale
    }
}

/// The outline being traced and its fastening points (small squares, as Photoshop draws them).
struct MagneticLassoOverlay: View {
    let doc: DocumentModel
    let mapping: CanvasMapping
    private var ui = MagneticLassoUI.shared

    init(doc: DocumentModel, mapping: CanvasMapping) { self.doc = doc; self.mapping = mapping }

    var body: some View {
        Canvas { ctx, _ in
            guard let t = ui.traces[doc.id] else { return }
            let pts = t.outline.map(mapping.toView)
            guard let first = pts.first else { return }
            var p = Path()
            p.move(to: first)
            p.addLines(pts)
            ctx.stroke(p, with: .color(.white), lineWidth: 1)
            ctx.stroke(p, with: .color(.black), style: StrokeStyle(lineWidth: 1, dash: [4, 4]))
            for a in t.anchorPoints.map(mapping.toView) {
                let r = CGRect(x: a.x - 2.5, y: a.y - 2.5, width: 5, height: 5)
                ctx.fill(Path(r), with: .color(.white))
                ctx.stroke(Path(r), with: .color(.black), lineWidth: 1)
            }
        }
        .allowsHitTesting(false)
    }
}

/// The options bar: mode, Feather, Width, Contrast, Frequency, tablet pressure.
struct MagneticLassoOptionsBar: View {
    @Bindable private var sel = SelectionUI.shared
    @Bindable private var ui = MagneticLassoUI.shared

    var body: some View {
        HStack(spacing: 10) {
            SelectionModeButtons(mode: $sel.options.mode)
            divider
            PSValueField(title: "Feather", value: $sel.options.feather, range: 0...250, unit: "px", help: "Softens the edge of new selections")
            divider
            PSValueField(title: "Width", value: $ui.options.width, range: 1...256, unit: "px",
                         help: "Edges are looked for only this far from the pointer. " + psBrushSizeHelp("Caps Lock shows it."))
            PSValueField(title: "Contrast", value: $ui.options.contrast, range: 1...100, unit: "%",
                         help: "How strong an edge has to be: higher finds only sharply contrasting edges")
            PSValueField(title: "Frequency", value: $ui.options.frequency, range: 0...100, unit: "",
                         help: "How soon fastening points are laid down: higher anchors the outline more often")
            Toggle(isOn: $ui.options.tabletPressure) { Image(systemName: "hand.draw") }
                .toggleStyle(.button).controlSize(.small)
                .help("Use tablet pressure to change pen width: more pressure, narrower width")
            divider
            Text("Click, then trace an edge. Delete removes a point; double-click or Return closes. ⌥: freehand or straight.")
                .foregroundStyle(.secondary).lineLimit(1)
        }
    }

    private var divider: some View { Rectangle().fill(Color.white.opacity(0.1)).frame(width: 1, height: 18) }
}
