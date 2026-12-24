import AppKit
import PhotonCore
import SwiftUI

// Owner: masks agent. Phase 1: today's mask features on document layers — Brush/Eraser/Gradient
// on the targeted mask, AI selects (frozen into the package), luminance/colour range, overlay.
//
// Photoshop's rules, as they apply here:
// - Brush paints the foreground colour as grey (black hides, white reveals); Eraser paints the
//   background colour. Adjustment layers always paint their mask; other layers paint it when its
//   thumbnail is targeted, or (image layers, until phase 3's pixel painting) when there is no
//   other way to paint them. A layer without a mask gets a white one first.
// - Eraser on an image layer that isn't targeting its mask adds non-destructive erase strokes.
// - Gradient draws foreground → background along the drag; radial with ⌥ or the options bar.
// - Masks on placed layers are linked (in the layer's own space), so strokes are mapped through
//   the inverse of the layer's transform.

enum MaskGradientStyle: String, CaseIterable, Identifiable {
    case linear, radial
    var id: String { rawValue }
    var label: String { self == .linear ? "Linear" : "Radial" }
}

struct MaskToolState {
    /// Show the active mask as a red overlay (\).
    var showOverlay = false
    /// The Gradient tool's style (options bar); ⌥ when starting a drag makes it radial too.
    var gradientStyle: MaskGradientStyle = .linear
    /// The gradient being dragged (canvas px), for its guide line.
    var gradientStart: CGPoint?
    var gradientEnd: CGPoint?
    var gradientRadial = false
    /// Object Selection's box while dragging (canvas px).
    var objectBox: CGRect?
    /// Set while an AI mask is being computed (shown in the status bar / overlay).
    var busy: String?
    /// The next canvas click picks a colour range for the active layer's mask.
    var pickingColorRange = false
    /// Where the last brush stroke ended (⇧-click draws a straight line from there).
    var lastPoint: CGPoint?
    /// ⌥-click on a mask thumbnail: the canvas shows the active layer's mask alone, in grey.
    var viewMaskOnly = false
    /// Select ▸ Color Range… was opened from the mask's Properties: its OK writes to the active
    /// layer's mask (`applyColorRangeToMask` / `applySelectionToMask`) instead of the selection.
    var colorRangeForMask = false
}

enum AISelectKind: String, CaseIterable {
    case subject, sky, background, people

    var shape: MaskShape {
        switch self {
        case .subject: .subject
        case .sky: .sky
        case .background: .background
        case .people: .people(PeopleSelection())
        }
    }

    var label: String {
        switch self {
        case .subject: "Select Subject"
        case .sky: "Select Sky"
        case .background: "Select Background"
        case .people: "Select People"
        }
    }
}

// MARK: - Brush, Eraser, Gradient

final class MaskPaintToolHandler: CanvasToolHandler {
    static let shared = MaskPaintToolHandler()

    private enum Target { case mask(UUID), erase(UUID), paint(UUID, erase: Bool), filterMask(UUID) }
    private var target: Target?
    private var space: DocumentMaskSpace?
    private var points: [CGPoint] = []
    private var curve = StrokeCurve()
    private var lastFed: CGPoint = .zero
    private var label = ""
    private var startView: CGPoint = .zero
    private var gradientLayer: UUID?
    /// The gradient goes into the layer's filter mask (smart filters).
    private var gradientFilter = false

    func down(_ e: CanvasEvent, doc: DocumentModel, session: DocumentSession) {
        target = nil; gradientLayer = nil
        if doc.maskToolState.pickingColorRange {
            doc.maskToolState.pickingColorRange = false
            doc.addColorRange(at: e.point, subtract: e.modifiers.contains(.option))
            return
        }
        if doc.quickMask { QuickMaskPainter.shared.down(e, doc: doc, session: session); return }   // Quick Mask paints the selection
        guard let layer = doc.activeLayer else { session.alert = "Select a layer first."; return }
        guard !layer.locks.all else { session.alert = "“\(layer.name)” is locked."; return }
        if session.tool == .gradient {
            doc.maskToolState.gradientStart = e.point
            doc.maskToolState.gradientEnd = e.point
            doc.maskToolState.gradientRadial = doc.maskToolState.gradientStyle == .radial || e.modifiers.contains(.option)
            startView = e.viewPoint
            return
        }
        beginStroke(e, layer: layer, doc: doc, session: session)
    }

    func drag(_ e: CanvasEvent, doc: DocumentModel, session: DocumentSession) {
        doc.brushSpot.point = e.point
        if QuickMaskPainter.shared.painting { QuickMaskPainter.shared.drag(e, doc: doc, session: session); return }
        if session.tool == .gradient { dragGradient(e, doc: doc, session: session); return }
        guard target != nil else { return }
        // a new point once the pointer has moved a few canvas px
        guard hypot(e.point.x - lastFed.x, e.point.y - lastFed.y) >= max(1.5, session.brushSize * 0.04) else { return }
        lastFed = e.point
        let new = curve.add(e.point)
        points += new.map(\.0)
        LiveBrush.shared.add(new.count, e)
        moved = ProcessInfo.processInfo.systemUptime
        updateStroke(doc: doc, session: session)
    }

    func up(_ e: CanvasEvent, doc: DocumentModel, session: DocumentSession) {
        if QuickMaskPainter.shared.painting { QuickMaskPainter.shared.up(e, doc: doc, session: session); return }
        if session.tool == .gradient {
            if gradientLayer != nil { doc.endGesture(label: "Gradient Tool") }
            gradientLayer = nil
            doc.maskToolState.gradientStart = nil
            doc.maskToolState.gradientEnd = nil
            return
        }
        guard target != nil else { return }
        let rest = curve.finish()
        if !rest.isEmpty { points += rest.map(\.0); LiveBrush.shared.rest(rest.count); updateStroke(doc: doc, session: session) }
        LiveBrush.shared.end()
        doc.endGesture(label: label)
        doc.maskToolState.lastPoint = points.last
        target = nil; points = []
    }

    func hover(_ e: CanvasEvent?, doc: DocumentModel, session: DocumentSession) {
        doc.brushSpot.point = e?.point
    }

    func key(_ event: NSEvent, doc: DocumentModel, session: DocumentSession) -> Bool {
        BrushKeys.handle(event, doc: doc, session: session)
    }

    func overlay(doc: DocumentModel, session: DocumentSession, mapping: CanvasMapping) -> AnyView? {
        AnyView(MaskToolOverlay(doc: doc, session: session, mapping: mapping))
    }

    var cursor: NSCursor { .crosshair }

    /// Brush tip centre (Caps Lock: precise), ⌥ with Brush/Pencil the eyedropper; Color Range's
    /// pick: the eyedropper with + (⌥ −).
    func cursor(_ c: CanvasCursorContext, doc: DocumentModel, session: DocumentSession) -> NSCursor {
        if doc.maskToolState.pickingColorRange {
            return PSCursors.cursor(c.precise ? .precise : .eyedropper, badge: c.modifiers.contains(.option) ? .minus : .plus)
        }
        return c.standard(session.tool)
    }

    // MARK: Strokes

    private func beginStroke(_ e: CanvasEvent, layer: DocLayer, doc: DocumentModel, session: DocumentSession) {
        let erasing = session.tool == .eraser
        let t: Target
        switch layer.content {
        case .adjustment: t = .mask(layer.id)
        case _ where doc.targetsFilterMask: t = .filterMask(layer.id)      // smart filters: the targeted filter mask
        case _ where doc.targetsMask: t = .mask(layer.id)
        case .image where erasing: t = .erase(layer.id)
        case .paint: t = .paint(layer.id, erase: erasing)
        default: t = .mask(layer.id)
        }
        if case .mask = t {} else if case .filterMask = t {} else if !layer.locks.canPaint {
            session.alert = "“\(layer.name)” has its pixels locked."; return
        }
        target = t
        label = session.tool.label
        // ⇧-click: a straight line from where the last stroke ended
        if e.modifiers.contains(.shift), let lp = doc.maskToolState.lastPoint { points = [lp, e.point] } else { points = [e.point] }
        curve = StrokeCurve(tolerance: 0.25 / min(1, max(doc.viewScale, 0.01)))
        _ = curve.add(e.point)
        lastFed = e.point
        moved = ProcessInfo.processInfo.systemUptime
        LiveBrush.shared.begin(e, points: points.count, doc: doc, session: session) { [weak self, weak doc] in if let doc { self?.rest(doc: doc, session: session) } }
        doc.beginGesture(label: label)
        switch t {
        case .mask(let id):
            let colour = erasing ? session.background : session.foreground
            let (op, strength) = DocumentMasks.paint(colour)
            let snapshot = doc.document
            let pts = points
            doc.live { d in
                DocumentModel.makeMaskable(&d, id)
                d.update(id) { l in
                    if l.mask == nil { l.mask = LayerMask(Mask(base: 1)) }
                    let sp = DocumentMaskSpace(layer: l, in: snapshot)
                    l.mask!.mask.paint(op, .stroke(Self.stroke(pts, sp, session, strength: strength)))
                }
            }
            if let l = doc.document.layer(id) { space = DocumentMaskSpace(layer: l, in: doc.document) }
            doc.targetsMask = true
        case .filterMask(let id):
            // the filter mask paints like a layer mask, in its own space (linked or canvas)
            let colour = erasing ? session.background : session.foreground
            let (op, strength) = DocumentMasks.paint(colour)
            let snapshot = doc.document
            let pts = points
            doc.live { d in
                d.update(id) { l in
                    if l.filterMask == nil { l.filterMask = LayerMask(Mask(base: 1)) }
                    let sp = DocumentMaskSpace(layer: l, in: snapshot, linked: l.filterMask!.linked)
                    l.filterMask!.mask.paint(op, .stroke(Self.stroke(pts, sp, session, strength: strength)))
                }
            }
            if let l = doc.document.layer(id) { space = DocumentMaskSpace(layer: l, in: doc.document, linked: l.filterMask?.linked ?? true) }
        case .erase(let id):
            guard let l = doc.document.layer(id) else { return }
            let sp = DocumentMaskSpace(layer: l, in: doc.document, linked: true)
            space = sp
            doc.live { d in
                d.update(id) { l in
                    guard case .image(var ic) = l.content else { return }
                    ic.erase.append(Self.stroke(points, sp, session, strength: 1))
                    l.content = .image(ic)
                }
            }
        case .paint(let id, let erase):
            guard let l = doc.document.layer(id) else { return }
            let sp = DocumentMaskSpace(layer: l, in: doc.document, linked: true)
            space = sp
            let colour = session.foreground
            doc.live { d in
                d.update(id) { l in
                    guard case .paint(var p) = l.content else { return }
                    p.items.append(.stroke(PaintStroke(stroke: Self.stroke(points, sp, session, strength: 1), color: colour, erase: erase)))
                    l.content = .paint(p)
                }
            }
        }
    }

    /// Build-up: the pointer rests, and the paint keeps coming.
    private func rest(doc: DocumentModel, session: DocumentSession) {
        guard target != nil, ProcessInfo.processInfo.systemUptime - moved >= 0.9 / LiveBrush.rate else { return }
        let end = curve.finish().map(\.0)
        points += end
        if let p = points.last { points.append(p) }
        LiveBrush.shared.rest(end.count + 1)
        updateStroke(doc: doc, session: session)
    }
    private var moved: TimeInterval = 0

    private func updateStroke(doc: DocumentModel, session: DocumentSession) {
        guard let target, let sp = space else { return }
        let now = Self.stroke(points, sp, session, strength: 1)
        doc.paintLive { d in
            switch target {
            case .mask(let id):
                d.update(id) { l in
                    guard var lm = l.mask, let i = lm.mask.items.indices.last, case .stroke(var s) = lm.mask.items[i].shape else { return }
                    s.points = now.points; s.pen = now.pen
                    lm.mask.items[i].shape = .stroke(s)
                    l.mask = lm
                }
            case .filterMask(let id):
                d.update(id) { l in
                    guard var fm = l.filterMask, let i = fm.mask.items.indices.last, case .stroke(var s) = fm.mask.items[i].shape else { return }
                    s.points = now.points; s.pen = now.pen
                    fm.mask.items[i].shape = .stroke(s)
                    l.filterMask = fm
                }
            case .erase(let id):
                d.update(id) { l in
                    guard case .image(var ic) = l.content, !ic.erase.isEmpty else { return }
                    ic.erase[ic.erase.count - 1].points = now.points
                    ic.erase[ic.erase.count - 1].pen = now.pen
                    l.content = .image(ic)
                }
            case .paint(let id, _):
                d.update(id) { l in
                    guard case .paint(var p) = l.content, let i = p.items.indices.last, case .stroke(var s) = p.items[i] else { return }
                    s.stroke.points = now.points; s.stroke.pen = now.pen
                    p.items[i] = .stroke(s)
                    l.content = .paint(p)
                }
            }
        }
    }

    static func stroke(_ pts: [CGPoint], _ sp: DocumentMaskSpace, _ s: DocumentSession, strength: Double) -> BrushStroke {
        var b = sp.stroke(pts, diameter: s.brushSize, hardness: s.brushHardness / 100, flow: s.brushFlow / 100,
                          opacity: s.brushOpacity / 100 * strength)
        LiveBrush.shared.dress(&b)
        return b
    }

    // MARK: Gradient

    private func dragGradient(_ e: CanvasEvent, doc: DocumentModel, session: DocumentSession) {
        guard let start = doc.maskToolState.gradientStart else { return }
        var end = e.point
        if e.modifiers.contains(.shift) {                      // ⇧: 45° steps
            let dx = end.x - start.x, dy = end.y - start.y
            let a = (atan2(dy, dx) / (.pi / 4)).rounded() * (.pi / 4), r = hypot(dx, dy)
            end = CGPoint(x: start.x + cos(a) * r, y: start.y + sin(a) * r)
        }
        doc.maskToolState.gradientEnd = end
        if gradientLayer == nil {
            guard hypot(e.viewPoint.x - startView.x, e.viewPoint.y - startView.y) > 3, let layer = doc.activeLayer else { return }
            gradientLayer = layer.id
            doc.beginGesture(label: "Gradient Tool")
            let fg = session.foreground, bg = session.background
            gradientFilter = doc.targetsFilterMask && layer.filterMask != nil
            if gradientFilter {                                    // smart filters: the targeted filter mask
                var fl = layer; fl.mask = layer.filterMask
                let shape = gradientShape(start, end, layer: fl, doc: doc)
                doc.live { d in
                    d.update(layer.id) { l in
                        var fm = l.filterMask ?? LayerMask(Mask(base: 1))
                        DocumentMasks.appendGradient(shape, foreground: fg, background: bg, to: &fm.mask)
                        l.filterMask = fm
                    }
                }
                return
            }
            let shape = gradientShape(start, end, layer: layer, doc: doc)
            doc.live { d in
                DocumentModel.makeMaskable(&d, layer.id)
                d.update(layer.id) { l in
                    var lm = l.mask ?? LayerMask(Mask(base: 1))
                    DocumentMasks.appendGradient(shape, foreground: fg, background: bg, to: &lm.mask)
                    l.mask = lm
                }
            }
            doc.targetsMask = true
            return
        }
        guard let id = gradientLayer, let layer = doc.document.layer(id) else { return }
        if gradientFilter {
            var fl = layer; fl.mask = layer.filterMask
            let shape = gradientShape(start, end, layer: fl, doc: doc)
            doc.live { d in
                d.update(id) { l in
                    guard var fm = l.filterMask, !fm.mask.items.isEmpty else { return }
                    fm.mask.items[fm.mask.items.count - 1].shape = shape
                    l.filterMask = fm
                }
            }
            return
        }
        let shape = gradientShape(start, end, layer: layer, doc: doc)
        doc.live { d in
            d.update(id) { l in
                guard var lm = l.mask, !lm.mask.items.isEmpty else { return }
                lm.mask.items[lm.mask.items.count - 1].shape = shape
                l.mask = lm
            }
        }
    }

    private func gradientShape(_ a: CGPoint, _ b: CGPoint, layer: DocLayer, doc: DocumentModel) -> MaskShape {
        var l = layer
        if l.mask == nil { l.mask = LayerMask() }
        let sp = DocumentMaskSpace(layer: l, in: doc.document)
        if doc.maskToolState.gradientRadial {
            return sp.radial(center: a, radius: max(1, hypot(b.x - a.x, b.y - a.y)), feather: 1)
        }
        return sp.linear(from: a, to: b)
    }
}

/// `[` / `]` brush size, ⇧`[` / ⇧`]` hardness (or the keys the user gave them), `\` mask overlay, as in Photoshop.
@MainActor enum BrushKeys {
    static func handle(_ event: NSEvent, doc: DocumentModel, session: DocumentSession) -> Bool {
        if event.charactersIgnoringModifiers == "\\" { doc.toggleMaskOverlay(); return true }
        switch PSShortcutActions.single(for: event)?.id {
        case "paint.smaller": session.stepBrushSize(up: false)
        case "paint.larger": session.stepBrushSize(up: true)
        case "paint.softer": session.brushHardness = max(0, session.brushHardness - 25)
        case "paint.harder": session.brushHardness = min(100, session.brushHardness + 25)
        default: return false
        }
        return true
    }
}

extension DocumentSession {
    /// Photoshop's `[` / `]` steps: finer for small brushes.
    func stepBrushSize(up: Bool) {
        func step(_ s: Double) -> Double { s < 10 ? 1 : s < 100 ? 10 : s < 200 ? 25 : s < 500 ? 50 : 100 }
        let s = brushSize
        brushSize = min(5000, max(1, up ? s + step(s) : s - step(s - 0.5)))
    }
}

// MARK: - Object Selection

/// Object Selection (W): drag a box, the object becomes the active layer's mask.
final class ObjectSelectToolHandler: CanvasToolHandler {
    static let shared = ObjectSelectToolHandler()
    private var start: CGPoint?

    func down(_ e: CanvasEvent, doc: DocumentModel, session: DocumentSession) {
        start = e.point
        doc.maskToolState.objectBox = nil
    }

    func drag(_ e: CanvasEvent, doc: DocumentModel, session: DocumentSession) {
        guard let s = start else { return }
        doc.maskToolState.objectBox = CGRect(x: min(s.x, e.point.x), y: min(s.y, e.point.y),
                                             width: abs(e.point.x - s.x), height: abs(e.point.y - s.y))
    }

    func up(_ e: CanvasEvent, doc: DocumentModel, session: DocumentSession) {
        defer { start = nil; doc.maskToolState.objectBox = nil }
        guard let box = doc.maskToolState.objectBox, box.width >= 4, box.height >= 4 else { return }
        // smart-selection agent: with no mask targeted, Object Selection makes a selection
        if !doc.targetsMask {
            doc.selectObjectAsSelection(box, op: SmartSelectionState.op(e.modifiers, mode: SmartSelectionState.shared.objectMode))
            return
        }
        doc.selectObject(box, subtract: e.modifiers.contains(.option))
    }

    func overlay(doc: DocumentModel, session: DocumentSession, mapping: CanvasMapping) -> AnyView? {
        AnyView(MaskToolOverlay(doc: doc, session: session, mapping: mapping))
    }

    var cursor: NSCursor { PSCursors.cursor(.objectSelection) }

    /// Object Selection's pointer with the op's badge; on a mask only ⌥ (subtract) applies.
    func cursor(_ c: CanvasCursorContext, doc: DocumentModel, session: DocumentSession) -> NSCursor {
        if doc.targetsMask {
            return PSCursors.cursor(c.precise ? .precise : .objectSelection, badge: c.modifiers.contains(.option) ? .minus : nil)
        }
        return c.standard(.objectSelection, mode: SmartSelectionState.shared.objectMode)
    }
}

// MARK: - Mask commands

extension DocumentModel {
    /// Photoshop: a mask can't go on the Background, so adding one turns it into “Layer 0”.
    static func makeMaskable(_ d: inout PhotonDocument, _ id: UUID) {
        guard let l = d.layer(id), l.isBackground else { return }
        let name = d.uniqueName("Layer 0")
        d.update(id) { $0.isBackground = false; $0.name = name; $0.locks = LayerLocks() }
    }

    /// Layer ▸ Layer Mask ▸ Reveal All / Hide All.
    func addMask(revealAll: Bool) {
        guard let l = activeLayer else { return }
        if l.mask == nil {
            change(label: "Add Layer Mask") { d in
                Self.makeMaskable(&d, l.id)
                d.update(l.id) { $0.mask = LayerMask(Mask(base: revealAll ? 1 : 0)) }
            }
        }
        targetsMask = true
    }

    func deleteMask() {
        guard let l = activeLayer, l.mask != nil else { return }
        change(label: "Delete Layer Mask") { d in d.update(l.id) { $0.mask = nil } }
        targetsMask = false
    }

    func invertMask() {
        updateMask(label: "Invert") { $0.mask.invert.toggle() }
    }

    /// Changes the active layer's mask (Properties: density, feather, enable…); one History step.
    func updateMask(label: String, _ body: (inout LayerMask) -> Void) {
        guard let l = activeLayer, l.mask != nil else { return }
        change(label: label) { d in d.update(l.id) { x in if var m = x.mask { body(&m); x.mask = m } } }
    }

    /// Live mask edit inside a slider drag (`endGesture` makes it one step).
    func updateMaskLive(_ body: (inout LayerMask) -> Void) {
        guard let l = activeLayer, l.mask != nil else { return }
        live { d in d.update(l.id) { x in if var m = x.mask { body(&m); x.mask = m } } }
    }

    func toggleMaskOverlay() { maskToolState.showOverlay.toggle() }

    /// Select ▸ Subject / Sky / Background / People on the active layer's mask (frozen raster).
    func aiMask(_ kind: AISelectKind, subtract: Bool) {
        Task { await computeAIMask(kind.shape, label: kind.label, subtract: subtract) }
    }

    /// Object Selection: the object inside `box` (canvas px).
    func selectObject(_ box: CGRect, subtract: Bool) {
        guard var l = activeLayer else { return }
        if l.mask == nil { l.mask = LayerMask() }
        let r = DocumentMaskSpace(layer: l, in: document).box(box)
        guard r.width > 0, r.height > 0 else { return }
        Task { await computeAIMask(.object(x: r.minX, y: r.minY, w: r.width, h: r.height), label: "Object Selection", subtract: subtract) }
    }

    /// Runs an image-derived mask on what the active layer's mask sees, freezes it into the
    /// package and adds it to the mask. A fresh selection on a blank mask replaces it (hide all +
    /// the selection); otherwise it adds, or subtracts with `subtract`.
    func computeAIMask(_ shape: MaskShape, label: String, subtract: Bool) async {
        guard let layer = activeLayer else { DocumentSession.shared.alert = "Select a layer first."; return }
        guard !layer.locks.all else { DocumentSession.shared.alert = "“\(layer.name)” is locked."; return }
        guard maskToolState.busy == nil else { return }
        var probe = layer
        if probe.mask == nil { probe.mask = LayerMask() }
        let space = DocumentMaskSpace(layer: probe, in: document)
        let doc = document, renderer = renderer, package = package, p = probe
        maskToolState.busy = DocumentMasks.usesSubject(shape) ? SubjectEngineUI.busyLabel(label) : label
        let result: Result<(String, String?), Error> = await Task.detached(priority: .userInitiated) {
            let base = DocMaskEngine.base(for: p, space: space, doc: doc, renderer: renderer, maxEdge: DocumentMasks.frozenMaxEdge)
            do { return .success(try await DocumentMasks.freeze(shape, base: base, key: UUID().uuidString, into: package, subject: .auto)) }
            catch { return .failure(error) }
        }.value
        maskToolState.busy = nil
        switch result {
        case .failure(let err): DocumentSession.shared.alert = err.localizedDescription
        case .success(let (id, notice)):
            DocumentSession.shared.showNotice(notice)
            change(label: label) { d in
                Self.makeMaskable(&d, layer.id)
                d.update(layer.id) { l in
                    var lm = l.mask ?? LayerMask(Mask(base: subtract ? 1 : 0))
                    if !subtract && lm.mask.isTrivial { lm.mask = Mask(base: 0) }
                    lm.mask.paint(subtract ? .subtract : .add, .raster(id: id))
                    lm.recipes[id] = shape
                    l.mask = lm
                }
            }
            if activeLayerID == layer.id { targetsMask = true }
        }
    }

    /// Whether the active layer's mask has frozen items that can be recomputed.
    var canRecomputeMask: Bool {
        guard let lm = activeLayer?.mask else { return false }
        return lm.mask.items.contains { if case .raster(let id) = $0.shape { return lm.recipes[id] != nil }; return false }
    }

    /// Recompute: re-runs every frozen AI item of the active layer's mask on what it sees now.
    func recomputeMask() async {
        guard let layer = activeLayer, let lm = layer.mask, maskToolState.busy == nil else { return }
        let jobs: [(String, MaskShape)] = lm.mask.items.compactMap {
            if case .raster(let id) = $0.shape, let r = lm.recipes[id] { return (id, r) }
            return nil
        }
        guard !jobs.isEmpty else { return }
        let space = DocumentMaskSpace(layer: layer, in: document)
        let doc = document, renderer = renderer, package = package
        maskToolState.busy = jobs.contains { DocumentMasks.usesSubject($0.1) } ? SubjectEngineUI.busyLabel("Recompute") : "Recompute"
        let result: Result<([String: String], String?), Error> = await Task.detached(priority: .userInitiated) {
            let base = DocMaskEngine.base(for: layer, space: space, doc: doc, renderer: renderer, maxEdge: DocumentMasks.frozenMaxEdge)
            var map: [String: String] = [:]
            var notice: String?
            do {
                for (old, shape) in jobs {
                    let (id, n) = try await DocumentMasks.freeze(shape, base: base, key: UUID().uuidString, into: package, subject: .auto)
                    map[old] = id
                    notice = notice ?? n
                }
            } catch { return .failure(error) }
            return .success((map, notice))
        }.value
        maskToolState.busy = nil
        switch result {
        case .failure(let err): DocumentSession.shared.alert = err.localizedDescription
        case .success(let (map, notice)):
            DocumentSession.shared.showNotice(notice)
            change(label: "Recompute Mask") { d in
                d.update(layer.id) { l in
                    guard var m = l.mask else { return }
                    for i in m.mask.items.indices {
                        if case .raster(let id) = m.mask.items[i].shape, let new = map[id] {
                            m.mask.items[i].shape = .raster(id: new)
                            m.recipes[new] = m.recipes.removeValue(forKey: id)
                        }
                    }
                    l.mask = m
                }
            }
        }
    }

    /// Luminance / colour range items on the active layer's mask.
    func addLuminanceRange() {
        guard let l = activeLayer else { return }
        change(label: "Luminance Range") { d in
            Self.makeMaskable(&d, l.id)
            d.update(l.id) { x in
                var lm = x.mask ?? LayerMask(Mask(base: 0))
                if lm.mask.isTrivial { lm.mask.base = 0 }
                lm.mask.paint(.add, .luminance(lo: 0.6, hi: 1, feather: 0.3))
                x.mask = lm
            }
        }
        targetsMask = true
    }

    /// Color Range: the next click on the canvas picks the colour.
    func beginColorRangePick() { maskToolState.pickingColorRange = true }

    /// Adds a colour range around the colour at `p` (canvas px) to the active layer's mask.
    func addColorRange(at p: CGPoint, subtract: Bool) {
        guard var layer = activeLayer else { return }
        if layer.mask == nil { layer.mask = LayerMask() }
        let space = DocumentMaskSpace(layer: layer, in: document)
        let n = space.normalised(p)
        guard (0...1).contains(n.x), (0...1).contains(n.y) else { return }
        let base = DocMaskEngine.base(for: layer, space: space, doc: document, renderer: renderer, maxEdge: 1024)
        let e = base.extent
        let c = DocumentMasks.sampleColor(base, at: CGPoint(x: e.minX + n.x * e.width, y: e.minY + (1 - n.y) * e.height))
        let id = layer.id
        change(label: "Color Range") { d in
            Self.makeMaskable(&d, id)
            d.update(id) { x in
                var lm = x.mask ?? LayerMask(Mask(base: subtract ? 1 : 0))
                if !subtract && lm.mask.isTrivial { lm.mask.base = 0 }
                lm.mask.paint(subtract ? .subtract : .add, .colorRange(color: c, range: 0.3))
                x.mask = lm
            }
        }
        targetsMask = true
    }
}

// MARK: - Harness

extension PSHarness {
    /// masks: --ps-mask reveal|hide  --ps-ai subject|sky|background|people  --ps-object x,y,w,h
    ///        --ps-stroke x1,y1,x2,y2 (canvas px, Brush through the handler; repeatable)
    ///        --ps-erase x1,y1,x2,y2  --ps-gradient x1,y1,x2,y2[,radial]  --ps-mask-overlay
    ///        --ps-mask-dump <file.png> (writes the active layer's mask on the canvas)
    ///        --ps-mask-png <out.png> (composite + red overlay + tool overlay)  --ps-mask-tool <tool>  --ps-mask-hover x,y
    ///        --ps-mask-layer <name>  --ps-mask-demo <photo> (a test document when none is open)
    ///        --ps-spot x1,y1,x2,y2  --ps-clone sx,sy,x1,y1,x2,y2  --ps-remove x1,y1,x2,y2 (Retouch tools)
    ///        and the Layers-panel gestures (`maskGestures`: --ps-mask-link, --ps-mask-move, --ps-apply-mask…)
    static func masks(_ a: [String], session: DocumentSession) async {
        if session.active == nil, let photo = value(a, "--ps-mask-demo") { maskDemo(photo, session: session) }
        guard let doc = session.active else { return }
        if let n = value(a, "--ps-mask-layer"), let l = doc.document.allLayers.last(where: { $0.name == n }) { doc.activeLayerID = l.id }
        if let v = value(a, "--ps-mask") { doc.addMask(revealAll: v != "hide") }
        for v in values(a, "--ps-ai") {
            let sub = v.hasPrefix("-")
            guard let kind = AISelectKind(rawValue: String(v.drop { $0 == "-" || $0 == "+" })) else { print("ps-ai: unknown \(v)"); continue }
            await doc.computeAIMask(kind.shape, label: kind.label, subtract: sub)
        }
        if let v = value(a, "--ps-object"), let r = numbers(v), r.count == 4 {
            var l = doc.activeLayer
            if l?.mask == nil { l?.mask = LayerMask() }
            if let l {
                let b = DocumentMaskSpace(layer: l, in: doc.document).box(CGRect(x: r[0], y: r[1], width: r[2], height: r[3]))
                await doc.computeAIMask(.object(x: b.minX, y: b.minY, w: b.width, h: b.height), label: "Object Selection", subtract: false)
            }
        }
        func drag(_ tool: PSTool, _ v: String, option: Bool = false) {
            guard let n = numbers(v), n.count >= 4 else { return }
            let saved = session.tool
            session.tool = tool
            let h = MaskPaintToolHandler.shared
            let mods: NSEvent.ModifierFlags = option ? [.option] : []
            let steps = 24
            for i in 0...steps {
                let t = CGFloat(i) / CGFloat(steps)
                let p = CGPoint(x: n[0] + (n[2] - n[0]) * t, y: n[1] + (n[3] - n[1]) * t)
                let e = CanvasEvent(point: p, viewPoint: CGPoint(x: p.x * 4, y: p.y * 4), modifiers: mods)
                i == 0 ? h.down(e, doc: doc, session: session) : h.drag(e, doc: doc, session: session)
                if i == steps { h.up(e, doc: doc, session: session) }
            }
            session.tool = saved
        }
        for v in values(a, "--ps-stroke") { drag(.brush, v) }
        for v in values(a, "--ps-erase") { drag(.eraser, v) }
        for v in values(a, "--ps-gradient") { drag(.gradient, v, option: v.hasSuffix("radial")) }
        await retouch(a, doc: doc, session: session)
        await maskGestures(a, doc: doc, session: session)
        if a.contains("--ps-mask-overlay") { doc.maskToolState.showOverlay = true }
        if let l = doc.activeLayer {
            if let lm = l.mask {
                print("ps-mask:", l.name, "base:", lm.mask.base, "items:", lm.mask.items.map { "\($0.op.rawValue):\(Self.shapeName($0.shape))" },
                      "frozen:", lm.recipes.count, "linked:", lm.linked, "overlay:", doc.maskToolState.showOverlay)
            }
            if case .image(let ic) = l.content, !ic.erase.isEmpty { print("ps-erase:", l.name, ic.erase.count, "strokes") }
        }
        if let t = value(a, "--ps-mask-tool").flatMap(PSTool.init(rawValue:)) { session.tool = t }
        if let v = value(a, "--ps-mask-hover"), let n = numbers(v), n.count == 2 {
            doc.brushSpot.point = CGPoint(x: n[0], y: n[1])
        }
        if let out = value(a, "--ps-mask-png") { MaskDebugRender.write(doc: doc, session: session, to: URL(fileURLWithPath: out)) }
        if let out = value(a, "--ps-mask-dump"), let id = doc.activeLayerID {
            let k = min(1, 1500 / CGFloat(max(doc.document.canvas.width, doc.document.canvas.height)))
            if let m = DocMaskEngine.maskOnCanvas(id, doc: doc.document, renderer: doc.renderer, scale: k),
               let cg = MaskRaster.cgImage(m) {
                try? DocumentPackage.writePNG(cg, to: URL(fileURLWithPath: out))
                print("ps-mask-dump:", out, cg.width, "x", cg.height)
            }
        }
    }

    /// --ps-mask-demo <photo>: a test document without the files feature — the photo as an image
    /// layer (scaled 80%, turned 10°) under an Invert adjustment; the image layer is active.
    static func maskDemo(_ path: String, session: DocumentSession) {
        let url = URL(fileURLWithPath: path)
        guard let pkg = try? DocumentPackage.newUntitled(), let asset = try? pkg.addAsset(copying: url),
              let src = CGImageSourceCreateWithURL(url as CFURL, nil),
              let props = CGImageSourceCopyPropertiesAtIndex(src, 0, nil) as? [CFString: Any],
              let w = props[kCGImagePropertyPixelWidth] as? Int, let h = props[kCGImagePropertyPixelHeight] as? Int else {
            print("ps-mask-demo: can't read \(path)"); return
        }
        let canvas = DocCanvas(width: w, height: h)
        let image = DocLayer(.image(ImageContent(assetID: asset, originalName: url.lastPathComponent, pixelWidth: w, pixelHeight: h,
                                                 transform: LayerTransform(x: Double(w) / 2, y: Double(h) / 2, scaleX: 0.8, scaleY: 0.8, rotation: 10))),
                             name: "Photo")
        let doc = DocumentModel(document: PhotonDocument(canvas: canvas, layers: [image, DocLayer(.adjustment(.invert), name: "Invert")]),
                                package: pkg, fileURL: nil)
        doc.activeLayerID = image.id
        session.add(doc)
    }

    static func numbers(_ v: String) -> [CGFloat]? {
        let n = v.split(separator: ",").compactMap { Double($0) }.map { CGFloat($0) }
        return n.isEmpty ? nil : n
    }

    static func shapeName(_ s: MaskShape) -> String {
        switch s {
        case .stroke(let b): "stroke(\(b.points.count))"
        case .linear: "linear"
        case .radial: "radial"
        case .subject: "subject"
        case .luminance: "luminance"
        case .colorRange: "colorRange"
        case .sky: "sky"
        case .background: "background"
        case .people: "people"
        case .object: "object"
        case .path: "path"
        case .raster(let id): "raster(\(id.prefix(8)))"
        }
    }
}
