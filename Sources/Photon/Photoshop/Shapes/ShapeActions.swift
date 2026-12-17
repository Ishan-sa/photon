import AppKit
import PhotonCore

// Owner: shapes agent. What the shape tools and Properties do to a document: new shape layers,
// components, live edits, Path and Pixels mode, Rasterize ▸ Shape. Geometry lives in PhotonCore's
// `ShapeGeometry`.

extension DocumentModel {

    // MARK: Editing a shape

    /// One History step changing a shape layer (its linked masks stay put).
    func updateShape(_ id: UUID, label: String, _ body: (inout ShapeContent) -> Void) {
        change(label: label) { d in ShapeGeometry.update(id, in: &d, body) }
    }

    /// A live edit inside a gesture (slider drags, the shape tools' drags).
    func liveShape(_ id: UUID, _ body: (inout ShapeContent) -> Void) {
        live { d in ShapeGeometry.update(id, in: &d, body) }
    }

    /// Sets a shape's live geometry keeping its centre (Properties and the options bar fields).
    func setLiveShape(_ id: UUID, _ live: LiveShape, label: String = "Live Shape Properties", inGesture: Bool = false) {
        if inGesture { liveShape(id) { ShapeGeometry.setLive(live, on: &$0) } } else {
            updateShape(id, label: label) { ShapeGeometry.setLive(live, on: &$0) }
        }
    }

    // MARK: New shapes

    /// A new shape layer above the active layer ("Rectangle 1"…), made the active layer.
    @discardableResult
    func addShapeLayer(_ s: ShapeContent, base: String, label: String = "New Shape Layer", live: Bool = false) -> UUID {
        var l = DocLayer(.shape(s))
        let body: (inout PhotonDocument) -> Void = { [activeLayerID] d in
            l.name = DocumentLayerOps.numberedName(base, in: d)
            DocumentLayerOps.insertNew(l, active: activeLayerID, in: &d)
        }
        if live { self.live(body) } else { change(label: label, body) }
        select([l.id])
        targetsMask = false
        shapeState.pathDeselected = nil
        return l.id
    }

    /// Adds `canvasPath`'s components to a shape layer with a path operation (Photoshop's
    /// ⇧-drag with a shape tool). The shape stops being live.
    func addShapeComponents(_ id: UUID, canvasPath: VectorPath, op: PathOperation, label: String = "Combine Shapes", inGesture: Bool = false) {
        let body: (inout ShapeContent) -> Void = { s in
            var p = ShapeGeometry.canvasPath(s)
            for var sub in canvasPath.subpaths where !sub.nodes.isEmpty {
                sub.operation = p.subpaths.isEmpty ? .combine : op
                p.subpaths.append(sub)
            }
            ShapeGeometry.setCanvasPath(p, on: &s)
            s.live = nil
            s.arrows = nil
        }
        if inGesture { liveShape(id, body) } else { updateShape(id, label: label, body) }
    }

    /// Path mode: the outline goes into the Work Path (a new one once it was deselected), with
    /// the path tools' operation.
    func addShapeToWorkPath(_ canvasPath: VectorPath, label: String) {
        switch pathTarget {
        case .work, .saved: break
        default: selectPath(.work)
        }
        let fresh = pathState.deselected && pathTarget == .work
        let op = PathOptions.shared.operation
        editTargetPath(label: label) { p in
            if fresh { p = VectorPath() }
            for var sub in canvasPath.subpaths {
                sub.operation = p.subpaths.isEmpty ? .combine : op
                p.subpaths.append(sub)
            }
        }
        pathState.clearSelection()
        pathState.drawing = nil
    }

    /// Pixels mode: fills the outline with `color` on the active pixel layer (a new one when the
    /// active layer can't take paint), as a Paint Bucket-style fill.
    func paintShapePixels(_ canvasPath: VectorPath, color: RGB, label: String) {
        var target: UUID?
        change(label: label) { d in
            let id: UUID
            if let l = activeLayer, case .paint = l.content, l.locks.canPaint {
                id = l.id
            } else {
                id = DocumentLayerOps.insertNew(DocumentLayerOps.makePixelLayer(in: d), active: activeLayerID, in: &d)
            }
            guard let l = d.layer(id) else { return }
            target = id
            let area = PathEditing.fillArea(PathEditing.closedForFill(canvasPath), layer: l, in: d)
            d.update(id) { x in
                guard case .paint(var p) = x.content else { return }
                p.items.append(.fill(PaintFill(color: color, area: area)))
                x.content = .paint(p)
            }
        }
        if let target, target != activeLayerID { select([target]); targetsMask = false }
    }

    /// The Pen bar's Make: Shape — the current path becomes a new shape layer with the options
    /// bar's fill and stroke.
    func shapeLayerFromCurrentPath() {
        guard let p = currentPath(), !p.isEmpty else { return }
        let o = ShapeOptions.shared
        var s = ShapeContent(path: VectorPath(), fill: o.fill.fill, stroke: o.stroke, transform: LayerTransform(x: 0.5, y: 0.5))
        ShapeGeometry.setCanvasPath(p, on: &s)
        addShapeLayer(s, base: "Shape")
    }

    // MARK: Rasterize

    var canRasterizeShape: Bool { activeShape != nil && activeLayer?.locks.all != true }

    /// Layer ▸ Rasterize ▸ Shape.
    func rasterizeShape() {
        guard let (id, _) = activeShape else { return }
        var failure: Error?
        change(label: "Rasterize Shape") { d in
            do { try ShapeGeometry.rasterize(id, in: &d, renderer: renderer) } catch { failure = error }
        }
        if let failure { DocumentSession.shared.alert = "Couldn't rasterize the shape: \(failure.localizedDescription)" }
        targetsMask = false
    }

    // MARK: Live shapes becoming paths

    /// Photoshop asks before an edit turns a live shape into a regular path; asked once, then
    /// remembered. True to go ahead.
    static func confirmLiveShapeToPath() -> Bool {
        let key = "PSShapeLiveToPathConfirmed"
        if UserDefaults.standard.bool(forKey: key) || CommandLine.arguments.contains("--harness") { return true }
        let a = NSAlert()
        a.messageText = "This operation will turn a live shape into a regular path. Continue?"
        a.informativeText = "Its Live Shape Properties (size, corner radii, sides) won't be editable any more."
        a.addButton(withTitle: "Yes")
        a.addButton(withTitle: "No")
        guard a.runModal() == .alertFirstButtonReturn else { return false }
        UserDefaults.standard.set(true, forKey: key)
        return true
    }
}
