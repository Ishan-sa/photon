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
    /// The stroke is on alpha channels (Channels/ChannelRetouch.swift).
    private var onChannel: ChannelRetouch?

    func down(_ e: CanvasEvent, doc: DocumentModel, session: DocumentSession) {
        painting = false
        if e.modifiers.contains(.option), session.tool == .cloneStamp || session.tool == .healing {
            CloneSources.shared.set(e.point, in: doc)
            return
        }
        let canvas = doc.document.canvas
        let space = DocumentMaskSpace(canvas: canvas)
        if session.tool == .remove {
            guard !doc.retouchState.removing, !doc.maskIsLocked(for: .remove) else { return }
            points = [e.point]
            doc.retouchState.removeStrokes.append(space.stroke(points, diameter: session.brushSize, hardness: 0.85))
            painting = true
            return
        }
        let heal = session.tool != .cloneStamp
        if doc.maskIsLocked(for: session.tool) { return }
        var copies = (dx: 0.0, dy: 0.0, from: CloneMap?.none)      // Spot Healing: chosen from the surroundings when the stroke ends
        if session.tool != .spotHealing {
            switch CloneSources.shared.start(at: e.point, in: doc) {
            case .ready(let dx, let dy, let from): copies = (dx, dy, from)
            case .noSource: session.alert = "Option-click to define a source point first."; return
            case .reading: return                                  // the overlay says so
            }
        }
        points = [e.point]
        painting = true
        LiveBrush.shared.begin(e, points: 1, doc: doc, session: session)
        var rs = RetouchStroke(heal: heal, stroke: space.stroke(points, diameter: session.brushSize,
                                                                 hardness: session.brushHardness / 100, flow: 1,
                                                                 opacity: session.brushOpacity / 100),
                               dx: copies.dx, dy: copies.dy)
        rs.from = copies.from
        CloneSources.shared.painting = true
        LiveBrush.shared.dress(&rs.stroke)
        if !doc.greyTargets.isEmpty {
            onChannel = ChannelRetouch(rs, spot: session.tool == .spotHealing, label: session.tool.label, doc: doc)
            return
        }
        doc.beginGesture(label: session.tool.label)
        let id = doc.retouchTarget()
        retouchLayer = id
        doc.live { d in
            d.update(id) { l in
                guard case .adjustment(.retouch(var r)) = l.content else { return }
                r.strokes.append(rs)
                l.content = .adjustment(.retouch(r))
            }
        }
    }

    func drag(_ e: CanvasEvent, doc: DocumentModel, session: DocumentSession) {
        doc.brushSpot.point = e.point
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
        LiveBrush.shared.add(1, e)
        let pen = LiveBrush.shared.track(pressure: true)
        if let onChannel { onChannel.move(pts, pen: pen); return }
        guard let id = retouchLayer else { return }
        doc.paintLive { d in
            d.update(id) { l in
                guard case .adjustment(.retouch(var r)) = l.content, !r.strokes.isEmpty else { return }
                r.strokes[r.strokes.count - 1].stroke.points = pts
                r.strokes[r.strokes.count - 1].stroke.pen = pen
                l.content = .adjustment(.retouch(r))
            }
        }
    }

    func up(_ e: CanvasEvent, doc: DocumentModel, session: DocumentSession) {
        guard painting else { return }
        painting = false
        CloneSources.shared.painting = false
        defer { LiveBrush.shared.end() }
        if session.tool == .remove {
            doc.applyRemove(session: session)        // Photoshop's Remove fills on release
            return
        }
        if let c = onChannel { onChannel = nil; points = []; c.end(); return }
        if session.tool == .spotHealing, let id = retouchLayer { doc.autoHealLastStroke(layer: id) }
        doc.endGesture(label: session.tool.label)
        retouchLayer = nil
        points = []
    }

    func hover(_ e: CanvasEvent?, doc: DocumentModel, session: DocumentSession) {
        doc.brushSpot.point = e?.point
        if e != nil, session.tool == .cloneStamp || session.tool == .healing { CloneSources.shared.prepare(for: doc) }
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
        let channels = partialColors
        if let id = document.retouchLayer(active: activeLayerID, channels: channels) { return id }
        let layer = document.holding(DocLayer(.adjustment(.retouch(Retouch())), name: document.uniqueName(name)), to: channels)
        let above = activeLayerID
        live { d in d.insert(layer, above: above) }
        activeLayerID = layer.id
        targetsMask = false
        return layer.id
    }

    /// Spot Healing: picks where the last heal stroke copies from, from the texture around it.
    func autoHealLastStroke(layer id: UUID) {
        guard let off = RetouchTools.spotHealOffset(layer: id, in: document, renderer: renderer) else { return }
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
        if !greyTargets.isEmpty { removeOnGreys(strokes, engine: Self.removeEngine(session)); return }
        let engine = Self.removeEngine(session)
        let prompt = retouchState.removePrompt.trimmingCharacters(in: .whitespaces).isEmpty ? nil : retouchState.removePrompt
        // the fill goes on the active Retouch layer, or a new one above the active layer
        let existing = document.retouchLayer(active: activeLayerID, channels: partialColors)
        let newLayer = document.holding(DocLayer(.adjustment(.retouch(Retouch())), name: document.uniqueName("Retouch")), to: partialColors)
        let targetID = existing ?? newLayer.id
        let above = activeLayerID
        let ids = RetouchTools.removeReads(active: above, in: document)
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

extension DocumentModel {
    /// Remove on the selected alpha channels or the targeted mask: each is filled from its own greys, in one step.
    /// A cloud engine isn't sent a mask: Content-Aware works it out here.
    func removeOnGreys(_ strokes: [BrushStroke], engine asked: InpaintEngine) {
        let engine: InpaintEngine = asked.id.hasPrefix("cloud-") ? ContentAwareEngine() : asked
        GreysWork.shared.land()
        let ids = greyTargets, mask = greyMask != nil, sel = selection, r = renderer, last = ChannelPreview.shared.lastTask
        retouchState.removing = true
        Task {
            await last?.value                                       // a stroke that is still going in is part of what's read
            let d = document
            let made: Result<[UUID: FillPatch], Error> = await Task.detached(priority: .userInitiated) {
                do {
                    var out: [UUID: FillPatch] = [:]
                    for id in ids { out[id] = try await DocumentChannels.removal(strokes, engine: engine, on: id, mask: mask, in: d, renderer: r) }
                    return .success(out)
                } catch { return .failure(error) }
            }.value
            retouchState.removing = false
            retouchState.removeStrokes = []
            switch made {
            case .failure(let e): DocumentSession.shared.alert = e.localizedDescription
            case .success(let patches):
                guard greyTargets == ids, (greyMask != nil) == mask else { return }       // something else was picked meanwhile
                runOnAlphas(PSTool.remove.label, quiet: true) { id, d, r in
                    if let p = patches[id] { try DocumentChannels.remove(p, on: id, selection: sel, in: &d, renderer: r) }
                }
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
        let _ = doc.followLive()
        ZStack {
            if session.tool == .remove {
                Canvas { ctx, _ in
                    let c = doc.document.canvas
                    for s in doc.retouchState.removeStrokes {
                        var path = Path()
                        let vs = s.points.map { mapping.toView(CGPoint(x: $0.x * Double(c.width), y: $0.y * Double(c.height))) }
                        path.addLines(vs)
                        if vs.count == 1, let v = vs.first { path.addLine(to: CGPoint(x: v.x + 0.1, y: v.y)) }
                        ctx.stroke(path, with: .color(Color(red: 1, green: 0.15, blue: 0.2).opacity(0.5)),
                                   style: StrokeStyle(lineWidth: s.size * Double(c.width) * mapping.scale, lineCap: .round, lineJoin: .round))
                    }
                }
            }
            if session.tool == .cloneStamp || session.tool == .healing { CloneOverlayView(doc: doc, session: session, mapping: mapping) }
            BrushRing(doc: doc, session: session, mapping: mapping, hardness: session.tool == .remove ? 85 : nil)
            if session.tool == .cloneStamp || session.tool == .healing { CloneSourceMark(doc: doc, session: session, mapping: mapping) }
            if doc.retouchState.removing { BusyBadge(text: "Removing…") }
            if CloneSources.shared.reading, session.tool == .cloneStamp || session.tool == .healing { BusyBadge(text: "Reading the source…") }
        }
        .allowsHitTesting(false)
    }
}

/// Where the stroke would copy from.
private struct CloneSourceMark: View {
    let doc: DocumentModel
    let session: DocumentSession
    let mapping: CanvasMapping

    var body: some View {
        let st = CloneSources.shared
        if let h = doc.brushSpot.point, let from = st.slot.point, st.slot.doc == doc.id {
            let at = h.applying(st.slot.turn.map(source: from, target: st.target(for: h)))
            // what the brush covers there
            let w = max(session.brushSize * mapping.scale / abs(st.slot.turn.scaleX), 1), t = max(session.brushSize * mapping.scale / abs(st.slot.turn.scaleY), 1)
            ZStack {
                Circle().stroke(.white.opacity(0.8), style: StrokeStyle(lineWidth: 1, dash: [4, 3])).frame(width: w, height: t)
                    .rotationEffect(.degrees(-st.slot.turn.angle))
                Path { p in
                    p.move(to: CGPoint(x: 0, y: 6)); p.addLine(to: CGPoint(x: 12, y: 6))
                    p.move(to: CGPoint(x: 6, y: 0)); p.addLine(to: CGPoint(x: 6, y: 12))
                }
                .stroke(.white, lineWidth: 1).frame(width: 12, height: 12)
            }
            .position(mapping.toView(at))
        }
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
