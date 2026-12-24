import AppKit
import PhotonCore

// Owner: shapes agent. The path tools meeting shape layers: the Pen in Shape mode makes (or adds
// to) shape layers; Path Selection and Direct Selection edit the active shape layer's path
// (`PathTarget.shape`); an edit that would turn a live shape into a regular path asks once.

@MainActor enum ShapePen {
    /// Called by the Pen (and Freeform Pen) before it starts a new component. In Shape mode a
    /// new shape layer is made with the options bar's fill and stroke (⇧ adds the component to
    /// the active shape layer instead); a History gesture is then open and the caller's drag
    /// ends it. In Path mode a new component goes into the Work Path rather than the active
    /// shape's path. Returns true when a layer was made.
    static func beginComponent(_ doc: DocumentModel, shift: Bool) -> Bool {
        let o = ShapeOptions.shared
        guard o.penShape else {
            switch doc.pathTarget {
            case .shape(let id), .type(let id):
                doc.shapeState.pathDeselected = id
                doc.pathState.deselected = true
            default: break
            }
            return false
        }
        if case .shape = doc.pathTarget, shift { return false }
        doc.beginGesture(label: "New Shape Layer")
        let s = ShapeContent(path: VectorPath(), fill: o.fill.fill, stroke: o.stroke, transform: LayerTransform(x: 0.5, y: 0.5))
        doc.addShapeLayer(s, base: "Shape", live: true)
        doc.pathState.deselected = false
        return true
    }
}

extension DocumentModel {
    /// Before a one-step path edit: false when it would turn a live shape into a regular path
    /// and the user said no.
    func shapeEditAllowed(_ p: VectorPath, _ t: PathTarget) -> Bool {
        if case .type = t, !TextPath.usable(p) { NSSound.beep(); return false }       // type keeps something to stand on
        guard case .shape(let id) = t, case .shape(let s)? = document.layer(id)?.content, s.live != nil,
              !ShapeGeometry.keepsLive(p, on: s) else { return true }
        return Self.confirmLiveShapeToPath()
    }

    /// A path drag on a shape starts: remember the shape (the drag edits it live).
    func beginShapePathDrag() {
        if case .shape(let id) = pathTarget, case .shape(let s)? = document.layer(id)?.content {
            shapeState.dragStart = (id, s)
        } else {
            shapeState.dragStart = nil
        }
    }

    /// A path drag on a shape ends with `p`: false (and the shape put back) when it would turn
    /// a live shape into a regular path and the user said no.
    func finishShapePathDrag(_ p: VectorPath) -> Bool {
        defer { shapeState.dragStart = nil }
        guard let (id, s) = shapeState.dragStart, s.live != nil, !ShapeGeometry.keepsLive(p, on: s) else { return true }
        if Self.confirmLiveShapeToPath() { return true }
        live { d in ShapeGeometry.update(id, in: &d) { $0 = s } }
        pathState.preview = nil
        return false
    }
}
