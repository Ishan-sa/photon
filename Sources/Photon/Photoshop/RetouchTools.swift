import AppKit
import PhotonCore
import SwiftUI

// Owner: masks agent. Spot Healing, Healing, Remove and Clone Stamp painting onto a Retouch layer
// ("sample all layers"), created above the active layer when needed.
//
// A document's Retouch layer is full-canvas: its strokes and fills are normalised to the canvas,
// and it samples everything below it. Heal and clone stay live recipes; Remove's fills are images
// stored in the package's assets/.

struct RetouchToolState {
    /// Clone/heal source (canvas px), set with ⌥-click.
    var source: CGPoint?
    var aligned = true
    /// Aligned: the offset (canvas px) from stroke to source, kept between strokes.
    var offset: CGPoint?
    /// Pointer over the canvas (canvas px), for the brush outline and the source preview.
    var hover: CGPoint?
    /// Remove: strokes painted so far (canvas-normalised), filled when the mouse comes up.
    var removeStrokes: [BrushStroke] = []
    /// Remove: a prompt for engines that take one.
    var removePrompt = ""
    /// Remove: an engine is filling.
    var removing = false
}

final class RetouchToolHandler: CanvasToolHandler {
    static let shared = RetouchToolHandler()

    private var painting = false
    private var points: [CGPoint] = []
    private var retouchLayer: UUID?

    func down(_ e: CanvasEvent, doc: DocumentModel, session: DocumentSession) {
        painting = false
        if e.modifiers.contains(.option), session.tool == .cloneStamp || session.tool == .healing {
            doc.retouchState.source = e.point
            doc.retouchState.offset = nil
            return
        }
        let canvas = doc.document.canvas
        let space = DocumentMaskSpace(canvas: canvas)
        if session.tool == .remove {
            guard !doc.retouchState.removing else { return }
            points = [e.point]
            doc.retouchState.removeStrokes.append(space.stroke(points, diameter: session.brushSize, hardness: 0.85))
            painting = true
            return
        }
        let heal = session.tool != .cloneStamp
        var offset: CGPoint
        if session.tool == .spotHealing {
            offset = .zero                       // chosen from the surroundings when the stroke ends
        } else if let o = doc.retouchState.offset, doc.retouchState.aligned {
            offset = o
        } else if let s = doc.retouchState.source {
            offset = CGPoint(x: s.x - e.point.x, y: s.y - e.point.y)
        } else {
            session.alert = "Option-click to define a source point first."
            return
        }
        if session.tool != .spotHealing { doc.retouchState.offset = offset }
        points = [e.point]
        painting = true
        doc.beginGesture(label: session.tool.label)
        let id = doc.retouchTarget()
        retouchLayer = id
        let rs = RetouchStroke(heal: heal, stroke: space.stroke(points, diameter: session.brushSize,
                                                                 hardness: session.brushHardness / 100, flow: 1,
                                                                 opacity: session.brushOpacity / 100),
                               dx: offset.x / CGFloat(canvas.width), dy: offset.y / CGFloat(canvas.height))
        doc.live { d in
            d.update(id) { l in
                guard case .adjustment(.retouch(var r)) = l.content else { return }
                r.strokes.append(rs)
                l.content = .adjustment(.retouch(r))
            }
        }
    }

    func drag(_ e: CanvasEvent, doc: DocumentModel, session: DocumentSession) {
        doc.retouchState.hover = e.point
        guard painting, let last = points.last,
              hypot(e.point.x - last.x, e.point.y - last.y) >= max(1.5, session.brushSize * 0.05) else { return }
        points.append(e.point)
        let space = DocumentMaskSpace(canvas: doc.document.canvas)
        let pts = space.stroke(points, diameter: 1, hardness: 1).points
        if session.tool == .remove {
            guard !doc.retouchState.removeStrokes.isEmpty else { return }
            doc.retouchState.removeStrokes[doc.retouchState.removeStrokes.count - 1].points = pts
            return
        }
        guard let id = retouchLayer else { return }
        doc.live { d in
            d.update(id) { l in
                guard case .adjustment(.retouch(var r)) = l.content, !r.strokes.isEmpty else { return }
                r.strokes[r.strokes.count - 1].stroke.points = pts
                l.content = .adjustment(.retouch(r))
            }
        }
    }

    func up(_ e: CanvasEvent, doc: DocumentModel, session: DocumentSession) {
        guard painting else { return }
        painting = false
        if session.tool == .remove {
            doc.applyRemove(session: session)        // Photoshop's Remove fills on release
            return
        }
        if session.tool == .spotHealing, let id = retouchLayer { doc.autoHealLastStroke(layer: id) }
        doc.endGesture(label: session.tool.label)
        retouchLayer = nil
        points = []
    }

    func hover(_ e: CanvasEvent?, doc: DocumentModel, session: DocumentSession) {
        doc.retouchState.hover = e?.point
    }

    func key(_ event: NSEvent, doc: DocumentModel, session: DocumentSession) -> Bool {
        if event.keyCode == 53, !doc.retouchState.removeStrokes.isEmpty, !doc.retouchState.removing {   // Esc
            doc.retouchState.removeStrokes = []
            return true
        }
        return BrushKeys.handle(event, doc: doc, session: session)
    }

    func overlay(doc: DocumentModel, session: DocumentSession, mapping: CanvasMapping) -> AnyView? {
        AnyView(RetouchOverlay(doc: doc, session: session, mapping: mapping))
    }

    var cursor: NSCursor { PSCursors.cursor(.brushCentre) }

    /// Brush tip centre; ⌥ with Clone Stamp / Healing Brush: the source target; Caps Lock: precise.
    func cursor(_ c: CanvasCursorContext, doc: DocumentModel, session: DocumentSession) -> NSCursor {
        c.standard(session.tool)
    }
}

extension DocumentModel {
    /// The Retouch layer strokes go on: the active one, or a new “Retouch” layer right above the
    /// active layer (inside the current gesture, so it's part of the same History step).
    func retouchTarget(name: String = "Retouch") -> UUID {
        if let l = activeLayer, case .adjustment(.retouch) = l.content { return l.id }
        let layer = DocLayer(.adjustment(.retouch(Retouch())), name: document.uniqueName(name))
        let above = activeLayerID
        live { d in d.insert(layer, above: above) }
        activeLayerID = layer.id
        targetsMask = false
        return layer.id
    }

    /// Spot Healing: picks where the last heal stroke copies from, from the texture around it.
    func autoHealLastStroke(layer id: UUID) {
        guard let l = document.layer(id), case .adjustment(.retouch(let r)) = l.content,
              let s = r.strokes.last, s.heal, s.dx == 0, s.dy == 0 else { return }
        let c = document.canvas
        let k = min(1, 1024 / CGFloat(max(c.width, c.height)))
        let below = renderer.render(document, layers: DocMaskEngine.idsBelow(id, in: document), scale: k)
        // the strokes already on this layer are part of what this one samples
        let under = Retouch(strokes: Array(r.strokes.dropLast())).apply(to: below)
        let off = SpotHeal.bestOffset(for: s.stroke, in: under)
        live { d in
            d.update(id) { l in
                guard case .adjustment(.retouch(var r)) = l.content, !r.strokes.isEmpty else { return }
                r.strokes[r.strokes.count - 1].dx = off.x
                r.strokes[r.strokes.count - 1].dy = off.y
                l.content = .adjustment(.retouch(r))
            }
        }
    }

    /// The Remove engine the app is set to (Lightroom mode's choice), or Content-Aware Fill.
    @MainActor static func removeEngine(_ session: DocumentSession) -> InpaintEngine {
        session.library?.currentEngine ?? ContentAwareEngine()
    }

    /// Remove: fills the painted area with the chosen engine; the fill lands on a Retouch layer.
    func applyRemove(session: DocumentSession) {
        let strokes = retouchState.removeStrokes
        guard !strokes.isEmpty, !retouchState.removing else { return }
        let engine = Self.removeEngine(session)
        let prompt = retouchState.removePrompt.trimmingCharacters(in: .whitespaces).isEmpty ? nil : retouchState.removePrompt
        // the fill goes on the active Retouch layer, or a new one above the active layer
        let existing: UUID? = { if let l = activeLayer, case .adjustment(.retouch) = l.content { return l.id }; return nil }()
        let newLayer = DocLayer(.adjustment(.retouch(Retouch())), name: document.uniqueName("Retouch"))
        let targetID = existing ?? newLayer.id
        let above = activeLayerID
        var ids = existing.map { DocMaskEngine.idsBelow($0, in: document) } ?? Set(document.allLayers.map(\.id))
        if let e = existing { ids.insert(e) }
        if existing == nil, let a = above {
            // a new layer goes right above the active one: it sees what's up to there
            let all = document.allLayers
            if let i = all.firstIndex(where: { $0.id == a }) { ids = Set(all[...i].map(\.id)) }
        }
        let doc = document, renderer = renderer, package = package
        retouchState.removing = true
        Task {
            let result: Result<FillPatch, Error> = await Task.detached(priority: .userInitiated) {
                let composite = renderer.render(doc, layers: ids, scale: 1)
                do { return .success(try await package.removeFill(engine: engine, composite: composite, strokes: strokes, prompt: prompt,
                                                                    format: doc.canvas.pixelFormat)) }
                catch { return .failure(error) }
            }.value
            retouchState.removing = false
            retouchState.removeStrokes = []
            switch result {
            case .failure(let err): DocumentSession.shared.alert = err.localizedDescription
            case .success(let patch):
                change(label: "Remove Tool") { d in
                    if d.layer(targetID) == nil { d.insert(newLayer, above: above) }
                    d.update(targetID) { l in
                        guard case .adjustment(.retouch(var r)) = l.content else { return }
                        r.fills.append(patch)
                        l.content = .adjustment(.retouch(r))
                    }
                }
                activeLayerID = targetID
                targetsMask = false
            }
        }
    }
}

/// Retouch tools' canvas overlay: the brush, where clone/heal copies from, Remove's painted area.
struct RetouchOverlay: View {
    let doc: DocumentModel
    let session: DocumentSession
    let mapping: CanvasMapping

    var body: some View {
        ZStack {
            Canvas { ctx, _ in
                let st = doc.retouchState
                let c = doc.document.canvas
                if session.tool == .remove {
                    for s in st.removeStrokes {
                        var path = Path()
                        let vs = s.points.map { mapping.toView(CGPoint(x: $0.x * Double(c.width), y: $0.y * Double(c.height))) }
                        path.addLines(vs)
                        if vs.count == 1, let v = vs.first { path.addLine(to: CGPoint(x: v.x + 0.1, y: v.y)) }
                        ctx.stroke(path, with: .color(Color(red: 1, green: 0.15, blue: 0.2).opacity(0.5)),
                                   style: StrokeStyle(lineWidth: s.size * Double(c.width) * mapping.scale, lineCap: .round, lineJoin: .round))
                    }
                }
                guard let h = st.hover else { return }
                let v = mapping.toView(h)
                BrushOutline.draw(in: &ctx, at: v, diameter: session.brushSize * mapping.scale,
                                  hardness: session.tool == .remove ? 85 : session.brushHardness)
                // where this stroke would copy from
                guard session.tool == .cloneStamp || session.tool == .healing else { return }
                let off = (st.aligned ? st.offset : nil) ?? st.source.map { CGPoint(x: $0.x - h.x, y: $0.y - h.y) }
                if let off {
                    let sp = mapping.toView(CGPoint(x: h.x + off.x, y: h.y + off.y))
                    let r = session.brushSize * mapping.scale / 2
                    ctx.stroke(Path(ellipseIn: CGRect(x: sp.x - r, y: sp.y - r, width: 2 * r, height: 2 * r)),
                               with: .color(.white.opacity(0.8)), style: StrokeStyle(lineWidth: 1, dash: [4, 3]))
                    var plus = Path()
                    plus.move(to: CGPoint(x: sp.x - 6, y: sp.y)); plus.addLine(to: CGPoint(x: sp.x + 6, y: sp.y))
                    plus.move(to: CGPoint(x: sp.x, y: sp.y - 6)); plus.addLine(to: CGPoint(x: sp.x, y: sp.y + 6))
                    ctx.stroke(plus, with: .color(.white), lineWidth: 1)
                }
            }
            if doc.retouchState.removing { BusyBadge(text: "Removing…") }
        }
        .allowsHitTesting(false)
    }
}

extension PSHarness {
    /// Retouch flags (called from `masks`): --ps-spot, --ps-clone, --ps-remove; canvas px.
    static func retouch(_ a: [String], doc: DocumentModel, session: DocumentSession) async {
        func drag(_ tool: PSTool, _ n: [CGFloat], source: CGPoint? = nil) {
            guard n.count >= 4 else { return }
            let saved = session.tool
            session.tool = tool
            let h = RetouchToolHandler.shared
            if let s = source { h.down(CanvasEvent(point: s, viewPoint: s, modifiers: [.option]), doc: doc, session: session) }
            let steps = 16
            for i in 0...steps {
                let t = CGFloat(i) / CGFloat(steps)
                let p = CGPoint(x: n[0] + (n[2] - n[0]) * t, y: n[1] + (n[3] - n[1]) * t)
                let e = CanvasEvent(point: p, viewPoint: p, modifiers: [])
                i == 0 ? h.down(e, doc: doc, session: session) : h.drag(e, doc: doc, session: session)
                if i == steps { h.up(e, doc: doc, session: session) }
            }
            session.tool = saved
        }
        for v in values(a, "--ps-spot") { if let n = numbers(v) { drag(.spotHealing, n) } }
        for v in values(a, "--ps-clone") {
            if let n = numbers(v), n.count >= 6 { drag(.cloneStamp, Array(n[2...]), source: CGPoint(x: n[0], y: n[1])) }
        }
        for v in values(a, "--ps-remove") {
            guard let n = numbers(v) else { continue }
            drag(.remove, n)
            while doc.retouchState.removing { try? await Task.sleep(for: .milliseconds(100)) }
        }
        if let l = doc.activeLayer, case .adjustment(.retouch(let r)) = l.content {
            print("ps-retouch:", l.name, "strokes:", r.strokes.map { "\($0.heal ? "heal" : "clone")(\(String(format: "%.3f,%.3f", $0.dx, $0.dy)))" },
                  "fills:", r.fills.map(\.file), "history:", doc.historyLabels.suffix(3))
        }
    }
}
