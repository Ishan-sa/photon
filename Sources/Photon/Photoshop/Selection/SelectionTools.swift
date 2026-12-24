import AppKit
import PhotonCore
import SwiftUI

// Owner: selections agent. Rectangular / Elliptical Marquee (M), Lasso / Polygonal Lasso (L),
// Quick Mask painting, and the state they share (options bar, in-progress shapes).

enum MarqueeStyle: String, CaseIterable, Identifiable {
    case normal, fixedRatio, fixedSize
    var id: String { rawValue }
    var label: String {
        switch self {
        case .normal: "Normal"
        case .fixedRatio: "Fixed Ratio"
        case .fixedSize: "Fixed Size"
        }
    }
}

/// The selection tools' options bar settings (shared by Marquee and Lasso, as in Photoshop's
/// per-tool presets close enough).
struct SelectionToolOptions: Equatable {
    /// New / Add / Subtract / Intersect buttons.
    var mode: SelectionOp = .replace
    /// px at 100%.
    var feather: Double = 0
    var style: MarqueeStyle = .normal
    var ratioW: Double = 1
    var ratioH: Double = 1
    var fixedW: Double = 64
    var fixedH: Double = 64
}

/// What a selection tool is doing on one document (drawn by the tool overlay).
struct SelectionToolState: Equatable {
    /// The marquee being dragged (canvas px) and whether it's an ellipse.
    var marquee: CGRect?
    var ellipse = false
    /// The lasso's points so far (canvas px), and the pointer for the polygon's next segment.
    var lasso: [CGPoint] = []
    var rubber: CGPoint?
    var polygonal = false
    /// Dragging the selection outline: offset so far (canvas px).
    var moveOffset: CGSize?
}

/// Shared selection UI state: options, per-document tool state, the sheets.
@MainActor @Observable final class SelectionUI {
    static let shared = SelectionUI()
    var options = SelectionToolOptions()
    var states: [UUID: SelectionToolState] = [:]
    /// Edit ▸ Fill / Stroke, Select ▸ Save / Load Selection.
    var sheet: SelectionSheet?
}

enum SelectionSheet: String, Identifiable {
    /// `clearBackground`: Fill as Delete opens it on the Background, set to Content-Aware.
    case fill, clearBackground, stroke, save, load
    var id: String { rawValue }
}

extension DocumentModel {
    /// The selection tools' in-progress state for this document.
    var selectionTool: SelectionToolState {
        get { SelectionUI.shared.states[id] ?? SelectionToolState() }
        set { SelectionUI.shared.states[id] = newValue }
    }
}

extension PSTool {
    var isSelectionTool: Bool {
        [.rectMarquee, .ellipseMarquee, .singleRowMarquee, .singleColumnMarquee, .lasso, .polygonLasso, .magneticLasso,
         .magicWand, .quickSelection, .objectSelection].contains(self)
    }
}

// MARK: - Shared gesture bits

/// Moving the selection outline by dragging inside it (no modifiers, New mode).
@MainActor struct OutlineDrag {
    var start: CGPoint
    static func begins(_ e: CanvasEvent, doc: DocumentModel) -> Bool {
        let mods = e.modifiers.intersection([.shift, .option, .command])
        return mods.isEmpty && SelectionUI.shared.options.mode == .replace && doc.selectionContains(e.point)
    }
    func drag(_ e: CanvasEvent, doc: DocumentModel) {
        var dx = e.point.x - start.x, dy = e.point.y - start.y
        if e.modifiers.contains(.shift) { if abs(dx) > abs(dy) { dy = 0 } else { dx = 0 } }   // ⇧: straight
        doc.selectionTool.moveOffset = CGSize(width: dx, height: dy)
    }
    func end(doc: DocumentModel) {
        let o = doc.selectionTool.moveOffset ?? .zero
        doc.selectionTool.moveOffset = nil
        if abs(o.width) >= 0.5 || abs(o.height) >= 0.5 {
            doc.moveSelection(dx: Double(o.width.rounded()), dy: Double(o.height.rounded()))
        } else {
            doc.deselect()          // a click inside the selection drops it, as in Photoshop
        }
    }
}

/// Makes the new shape (feathered per the options bar) and combines it into the selection.
@MainActor func commitSelectionShape(_ mask: Mask, op: SelectionOp, label: String, doc: DocumentModel) {
    var m = mask
    let f = SelectionUI.shared.options.feather
    if f > 0 {
        let size = doc.document.size
        let r = DocumentSelection.rasterSize(canvas: size)
        let img = DocumentSelection.image(m, width: r.width, height: r.height, rasters: nil)
        let feathered = DocumentSelection.feathered(img, radius: f * Double(r.width) / Double(size.width))
        do { m = try DocumentSelection.frozenSelection(feathered, into: doc.package) } catch {
            DocumentSession.shared.alert = error.localizedDescription; return
        }
    }
    doc.setSelection(m, op: op, label: label)
}

/// A click without a drag in New mode drops the selection, as in Photoshop.
@MainActor func clickDeselects(op: SelectionOp, doc: DocumentModel) {
    if op == .replace { doc.deselect() }
}

// MARK: - Marquee

/// Rectangular / Elliptical Marquee (M): drag a box; ⇧ square/circle, ⌥ from the centre, Space
/// moves it while dragging; ⇧/⌥/⇧⌥ at mouse-down add/subtract/intersect; dragging inside the
/// selection moves its outline.
final class MarqueeToolHandler: CanvasToolHandler {
    static let shared = MarqueeToolHandler()

    private var start: CGPoint = .zero
    private var startView: CGPoint = .zero
    private var op: SelectionOp = .replace
    private var drawing = false
    private var moving: OutlineDrag?
    private var dragged = false
    /// ⇧/⌥ used to pick the op don't constrain until they've been let go and pressed again.
    private var shiftArmed = true
    private var optionArmed = true
    /// Space: where the pointer was when Space went down (the box follows it).
    private var spaceFrom: CGPoint?
    private var docID: UUID?

    func down(_ e: CanvasEvent, doc: DocumentModel, session: DocumentSession) {
        docID = doc.id
        dragged = false
        moving = nil
        if OutlineDrag.begins(e, doc: doc) {
            moving = OutlineDrag(start: e.point)
            return
        }
        let shift = e.modifiers.contains(.shift), option = e.modifiers.contains(.option)
        let modOp = SelectionOp.from(shift: shift, option: option)
        op = modOp ?? SelectionUI.shared.options.mode
        shiftArmed = modOp == nil || !shift
        optionArmed = modOp == nil || !option
        start = PSSnap.point(e.point, doc: doc)           // View ▸ Snap (shortcuts agent)
        startView = e.viewPoint
        spaceFrom = nil
        drawing = true
        var st = doc.selectionTool
        st.ellipse = session.tool == .ellipseMarquee
        st.marquee = nil
        if SelectionUI.shared.options.style == .fixedSize {
            let o = SelectionUI.shared.options
            st.marquee = CGRect(x: e.point.x, y: e.point.y, width: o.fixedW, height: o.fixedH)
            dragged = true
        }
        doc.selectionTool = st
    }

    func drag(_ e: CanvasEvent, doc: DocumentModel, session: DocumentSession) {
        if let m = moving { m.drag(e, doc: doc); return }
        guard drawing else { return }
        let shift = e.modifiers.contains(.shift), option = e.modifiers.contains(.option)
        if !shift { shiftArmed = true }
        if !option { optionArmed = true }
        if !dragged, hypot(e.viewPoint.x - startView.x, e.viewPoint.y - startView.y) < 3 { return }
        dragged = true
        let o = SelectionUI.shared.options
        // Space: the whole marquee moves with the pointer
        if session.spaceHand {
            if let from = spaceFrom {
                start.x += e.point.x - from.x; start.y += e.point.y - from.y
                if o.style == .fixedSize { start = e.point }
                if var r = doc.selectionTool.marquee {
                    r.origin.x += e.point.x - from.x; r.origin.y += e.point.y - from.y
                    doc.selectionTool.marquee = r
                }
            }
            spaceFrom = e.point
            return
        }
        spaceFrom = nil
        if o.style == .fixedSize {
            doc.selectionTool.marquee = CGRect(x: e.point.x, y: e.point.y, width: o.fixedW, height: o.fixedH)
            return
        }
        let sp = PSSnap.point(e.point, doc: doc)
        var dx = sp.x - start.x, dy = sp.y - start.y
        if o.style == .fixedRatio, o.ratioW > 0, o.ratioH > 0 {
            let k = CGFloat(o.ratioH / o.ratioW)
            if abs(dy) < abs(dx) * k { dy = (dy < 0 ? -1 : 1) * abs(dx) * k } else { dx = (dx < 0 ? -1 : 1) * abs(dy) / k }
        } else if shift && shiftArmed {
            let s = max(abs(dx), abs(dy))
            dx = dx < 0 ? -s : s; dy = dy < 0 ? -s : s
        }
        let r: CGRect = option && optionArmed
            ? CGRect(x: start.x - abs(dx), y: start.y - abs(dy), width: 2 * abs(dx), height: 2 * abs(dy))
            : CGRect(x: min(start.x, start.x + dx), y: min(start.y, start.y + dy), width: abs(dx), height: abs(dy))
        doc.selectionTool.marquee = r
        PSSnap.show(r, doc: doc, boxes: PSSnap.boxes(doc), spacing: false)
    }

    func up(_ e: CanvasEvent, doc: DocumentModel, session: DocumentSession) {
        if let m = moving { moving = nil; m.end(doc: doc); return }
        guard drawing else { return }
        drawing = false
        let st = doc.selectionTool
        doc.selectionTool.marquee = nil
        guard dragged, let r = st.marquee, r.width >= 1, r.height >= 1 else { clickDeselects(op: op, doc: doc); return }
        let size = doc.document.size
        let mask = st.ellipse ? DocumentSelection.ellipse(r, canvas: size) : DocumentSelection.rect(r, canvas: size)
        commitSelectionShape(mask, op: op, label: st.ellipse ? "Elliptical Marquee" : "Rectangular Marquee", doc: doc)
    }

    func key(_ event: NSEvent, doc: DocumentModel, session: DocumentSession) -> Bool {
        if event.keyCode == 53, drawing {                       // Esc drops the box being dragged
            drawing = false
            doc.selectionTool.marquee = nil
            return true
        }
        return false
    }

    func overlay(doc: DocumentModel, session: DocumentSession, mapping: CanvasMapping) -> AnyView? {
        AnyView(SelectionToolOverlay(doc: doc, mapping: mapping))
    }

    var cursor: NSCursor { .crosshair }

    /// Thin crosshair with the op's badge (⇧ +, ⌥ −, ⇧⌥ ×); inside the selection in New mode,
    /// the move-selection arrow.
    func cursor(_ c: CanvasCursorContext, doc: DocumentModel, session: DocumentSession) -> NSCursor {
        c.standard(session.tool, mode: SelectionUI.shared.options.mode) { i in
            i.insideSelection = c.point.map(doc.selectionContains) ?? false
        }
    }
}

// MARK: - Lasso

/// Lasso / Polygonal Lasso (L). Lasso draws freehand; letting go with ⌥ held switches to straight
/// segments. Polygonal Lasso clicks points (⌥-drag draws freehand between them); double-click,
/// Return or clicking the start closes it; Delete removes the last point; Esc cancels.
final class LassoToolHandler: CanvasToolHandler {
    static let shared = LassoToolHandler()

    private var op: SelectionOp = .replace
    private var active = false
    private var freehand = false        // the button is down and drawing freehand
    private var moving: OutlineDrag?
    private var docID: UUID?
    private var tool: PSTool = .lasso

    func down(_ e: CanvasEvent, doc: DocumentModel, session: DocumentSession) {
        if docID != doc.id { reset(doc) }
        docID = doc.id
        moving = nil
        if active, doc.selectionTool.polygonal {
            // a polygon in progress: add a point, or close it
            let pts = doc.selectionTool.lasso
            if let first = pts.first, pts.count >= 3, e.clickCount >= 2 || viewDistance(first, e, doc) < 8 {
                if e.clickCount < 2, viewDistance(first, e, doc) >= 8 { doc.selectionTool.lasso.append(e.point) }
                commit(doc)
                return
            }
            if let last = pts.last, last == e.point { return }
            doc.selectionTool.lasso.append(e.point)
            freehand = e.modifiers.contains(.option)
            return
        }
        if OutlineDrag.begins(e, doc: doc) {
            moving = OutlineDrag(start: e.point)
            return
        }
        let modOp = SelectionOp.from(shift: e.modifiers.contains(.shift), option: e.modifiers.contains(.option))
        op = modOp ?? SelectionUI.shared.options.mode
        tool = session.tool
        active = true
        var st = doc.selectionTool
        st.lasso = [e.point]
        st.rubber = e.point
        st.polygonal = session.tool == .polygonLasso
        doc.selectionTool = st
        freehand = session.tool == .lasso
    }

    func drag(_ e: CanvasEvent, doc: DocumentModel, session: DocumentSession) {
        if let m = moving { m.drag(e, doc: doc); return }
        guard active else { return }
        doc.selectionTool.rubber = e.point
        let polygon = doc.selectionTool.polygonal
        // freehand while drawing with the Lasso, or ⌥-dragging in a polygon
        guard !polygon || e.modifiers.contains(.option) || freehand else { return }
        if polygon && !freehand { freehand = true }
        if let last = doc.selectionTool.lasso.last, viewDistance(last, e, doc) < 1.5 { return }
        doc.selectionTool.lasso.append(e.point)
    }

    func up(_ e: CanvasEvent, doc: DocumentModel, session: DocumentSession) {
        if let m = moving { moving = nil; m.end(doc: doc); return }
        guard active else { return }
        if doc.selectionTool.polygonal {
            if freehand { freehand = false; doc.selectionTool.lasso.append(e.point) }
            return
        }
        // Lasso: ⌥ held on release carries on with straight segments
        if e.modifiers.contains(.option) {
            doc.selectionTool.polygonal = true
            doc.selectionTool.lasso.append(e.point)
            freehand = false
            return
        }
        commit(doc)
    }

    func hover(_ e: CanvasEvent?, doc: DocumentModel, session: DocumentSession) {
        guard active, doc.id == docID else { return }
        doc.selectionTool.rubber = e?.point
    }

    func key(_ event: NSEvent, doc: DocumentModel, session: DocumentSession) -> Bool {
        guard active, doc.id == docID else { return false }
        switch event.keyCode {
        case 36, 76: commit(doc); return true                                   // Return / Enter closes
        case 53: reset(doc); return true                                        // Esc cancels
        case 51, 117:                                                           // Delete: last point
            if doc.selectionTool.lasso.count > 1 { doc.selectionTool.lasso.removeLast() } else { reset(doc) }
            return true
        default: return false
        }
    }

    func overlay(doc: DocumentModel, session: DocumentSession, mapping: CanvasMapping) -> AnyView? {
        AnyView(SelectionToolOverlay(doc: doc, mapping: mapping))
    }

    var cursor: NSCursor { .crosshair }

    /// The lasso (or polygonal lasso) with the op's badge; Caps Lock: precise. A polygon being
    /// clicked out keeps the op it started with.
    func cursor(_ c: CanvasCursorContext, doc: DocumentModel, session: DocumentSession) -> NSCursor {
        if active, doc.id == docID {
            let polygon = doc.selectionTool.polygonal || c.modifiers.contains(.option)
            return PSCursors.cursor(c.precise ? .precise : polygon ? .polygonLasso : .lasso, badge: PSCursorBadge(op))
        }
        return c.standard(session.tool, mode: SelectionUI.shared.options.mode) { i in
            i.insideSelection = c.point.map(doc.selectionContains) ?? false
        }
    }

    private func viewDistance(_ a: CGPoint, _ e: CanvasEvent, _ doc: DocumentModel) -> CGFloat {
        hypot(a.x - e.point.x, a.y - e.point.y) * max(doc.viewScale, 1e-4)
    }

    private func reset(_ doc: DocumentModel) {
        active = false; freehand = false
        var st = doc.selectionTool
        st.lasso = []; st.rubber = nil; st.polygonal = false
        doc.selectionTool = st
    }

    private func commit(_ doc: DocumentModel) {
        let pts = doc.selectionTool.lasso
        let label = tool == .polygonLasso || doc.selectionTool.polygonal ? "Polygonal Lasso" : "Lasso"
        reset(doc)
        // a line or a dot selects nothing: like a click, it deselects in New mode
        guard pts.count >= 3, Self.area(pts) >= 1 else { clickDeselects(op: op, doc: doc); return }
        commitSelectionShape(DocumentSelection.polygon(pts, canvas: doc.document.size), op: op, label: label, doc: doc)
    }

    static func area(_ p: [CGPoint]) -> CGFloat {
        var a: CGFloat = 0
        for i in p.indices { let q = p[(i + 1) % p.count]; a += p[i].x * q.y - q.x * p[i].y }
        return abs(a) / 2
    }
}

// MARK: - Quick Mask painting

/// In Quick Mask (Q), Brush, Eraser and Gradient paint the selection: white (or the Eraser's
/// background white) selects, black masks. Called by `MaskPaintToolHandler` when `doc.quickMask`.
@MainActor final class QuickMaskPainter {
    static let shared = QuickMaskPainter()
    private var before: Mask?
    private var points: [CGPoint] = []
    private(set) var painting = false
    private var gradientStart: CGPoint?

    func down(_ e: CanvasEvent, doc: DocumentModel, session: DocumentSession) {
        before = doc.selection
        painting = true
        var m = doc.selection ?? Mask(base: 0)
        let space = DocumentMaskSpace(canvas: doc.document.canvas)
        if session.tool == .gradient {
            gradientStart = e.point
            doc.maskToolState.gradientStart = e.point
            doc.maskToolState.gradientEnd = e.point
            doc.maskToolState.gradientRadial = doc.maskToolState.gradientStyle == .radial || e.modifiers.contains(.option)
            DocumentMasks.appendGradient(shape(e.point, e.point, doc: doc, space: space), foreground: session.foreground,
                                         background: session.background, to: &m)
            doc.selection = m
            return
        }
        gradientStart = nil
        points = [e.point]
        LiveBrush.shared.begin(e, points: 1, doc: doc, session: session)
        let colour = session.tool == .eraser ? session.background : session.foreground
        let (op, strength) = DocumentMasks.paint(colour)
        m.paint(op, .stroke(MaskPaintToolHandler.stroke(points, space, session, strength: strength)))
        doc.selection = m
    }

    func drag(_ e: CanvasEvent, doc: DocumentModel, session: DocumentSession) {
        guard painting, var m = doc.selection, let i = m.items.indices.last else { return }
        let space = DocumentMaskSpace(canvas: doc.document.canvas)
        if let a = gradientStart {
            doc.maskToolState.gradientEnd = e.point
            m.items[i].shape = shape(a, e.point, doc: doc, space: space)
            doc.selection = m
            return
        }
        guard let last = points.last, hypot(e.point.x - last.x, e.point.y - last.y) >= max(1.5, session.brushSize * 0.04),
              case .stroke(var s) = m.items[i].shape else { return }
        points.append(e.point)
        LiveBrush.shared.add(1, e)
        let now = MaskPaintToolHandler.stroke(points, space, session, strength: 1)
        s.points = now.points; s.pen = now.pen
        m.items[i].shape = .stroke(s)
        doc.selection = m
    }

    func up(_ e: CanvasEvent, doc: DocumentModel, session: DocumentSession) {
        guard painting else { return }
        painting = false
        LiveBrush.shared.end()
        doc.maskToolState.gradientStart = nil
        doc.maskToolState.gradientEnd = nil
        doc.maskToolState.lastPoint = points.last
        doc.recordSelectionStep(label: session.tool.label.replacingOccurrences(of: " Tool", with: ""), before: before)
        points = []; gradientStart = nil
    }

    private func shape(_ a: CGPoint, _ b: CGPoint, doc: DocumentModel, space: DocumentMaskSpace) -> MaskShape {
        doc.maskToolState.gradientRadial
            ? space.radial(center: a, radius: max(1, hypot(b.x - a.x, b.y - a.y)), feather: 1)
            : space.linear(from: a, to: b)
    }
}

// MARK: - Overlay while drawing

/// The marquee or lasso being drawn, in view coordinates.
struct SelectionToolOverlay: View {
    let doc: DocumentModel
    let mapping: CanvasMapping

    var body: some View {
        Canvas { ctx, _ in
            let st = doc.selectionTool
            var p = Path()
            if let r = st.marquee {
                let t = SelectionOutlines.viewTransform(mapping)
                p = st.ellipse ? Path(ellipseIn: r).applying(t) : Path(r).applying(t)
            }
            if !st.lasso.isEmpty {
                var pts = st.lasso.map(mapping.toView)
                if st.polygonal, let r = st.rubber { pts.append(mapping.toView(r)) }
                p.addLines(pts)
                if st.polygonal, let first = pts.first, pts.count > 1 {
                    // a faint closing segment back to the start
                    var close = Path(); close.move(to: pts.last!); close.addLine(to: first)
                    ctx.stroke(close, with: .color(.white.opacity(0.35)), style: StrokeStyle(lineWidth: 1, dash: [2, 3]))
                }
            }
            guard !p.isEmpty else { return }
            ctx.stroke(p, with: .color(.white), lineWidth: 1)
            ctx.stroke(p, with: .color(.black), style: StrokeStyle(lineWidth: 1, dash: [4, 4]))
        }
        .allowsHitTesting(false)
    }
}
