import AppKit
import PhotonCore

// Owner: pixels & colour agent. The Move tool with a selection moves the selected pixels, as in
// Photoshop: a drag inside the selection cuts them into a floating piece (transparency behind
// them, or the background colour on the Background), ⌥ duplicates them instead, the arrow keys
// nudge them (⇧ 10 px), and the selection outline travels with them. Each drag is one History
// step ("Move"; a burst of nudges is one "Nudge"). The work is DocumentPixelMove (PhotonCore).
//
// The piece stays floating between drags while nothing else touches the document or the
// selection, so dragging it again moves the same pixels instead of cutting what is under them
// now; any other edit drops it for good (Photoshop's floating selection).
//
// Free Transform (⌘T) with a selection on a pixel layer transforms only the selected pixels: they
// float on their own layer while the box is up, and Return drops them into the layer (the
// selection follows the transform).

@MainActor final class SelectedPixels {
    static let shared = SelectedPixels()

    /// The floating piece between gestures.
    struct Float {
        let docID: UUID
        var target: UUID
        var lift: DocumentPixelMove.Lift
        /// Where the piece sits now, from where it was lifted (canvas px).
        var offset: CGPoint
        /// The selection when the piece was lifted (it moves by `offset`).
        var startSelection: Mask
        /// The document and selection after the last drop: anything else and the piece is gone.
        var after: PhotonDocument
        var afterSelection: Mask?
    }
    private(set) var float: Float?

    /// A drag in progress.
    private struct Drag {
        var start: CGPoint
        var base: CGPoint
        var floatLayer: UUID
        /// The piece's box at mouse-down, and the layers, for snapping and Smart Guides.
        var box: CGRect
        var others: [CGRect]
    }
    private var drag: Drag?
    var isDragging: Bool { drag != nil }

    /// The harness answers alerts this way instead of showing them.
    static var quiet = false
    static var lastAlert: String?

    private func alert(_ s: String) {
        Self.lastAlert = s
        if Self.quiet || CommandLine.arguments.contains("--harness") { print("ps-pixels: alert:", s); return }
        let a = NSAlert()
        a.messageText = s
        a.addButton(withTitle: "OK")
        a.runModal()
    }

    /// The piece floating in `doc`, if it's still the document's state.
    func current(_ doc: DocumentModel) -> Float? {
        guard let f = float, f.docID == doc.id, f.after == doc.document, f.afterSelection == doc.selection,
              doc.document.layer(f.target) != nil else { return nil }
        return f
    }

    // MARK: Lifting (or picking the floating piece up again)

    /// Gets the piece ready to move: the floating one, or one lifted from the active layer now.
    /// `duplicate` (⌥) leaves the pixels where they are (a floating piece is stamped there).
    /// nil when there is nothing to move pixels of (the caller moves the layer), `.some(nil)`
    /// when Photoshop refuses (alerted).
    private func prepare(_ doc: DocumentModel, duplicate: Bool) -> Float?? {
        guard let sel = doc.selection, let active = doc.activeLayer else { return nil }
        if var f = current(doc), f.target == active.id {
            if duplicate {
                // stamp the piece where it is: that becomes the rest
                var d = doc.document
                guard let fid = DocumentPixelMove.place(f.lift, target: f.target, offset: f.offset, in: &d, package: doc.package),
                      (try? DocumentPixelMove.drop(fid, onto: f.target, in: &d, renderer: doc.renderer, package: doc.package)) != nil,
                      case .paint(let p)? = d.layer(f.target)?.content, let asset = p.bitmapAssetID,
                      let b = DocumentRenderer.bounds(of: d.layer(f.target)!, in: d) else { return .some(nil) }
                f.lift.restAsset = asset
                f.lift.restFrame = b.integral
            }
            return .some(f)
        }
        let bg = DocumentSession.shared.background
        let rest: DocumentPixelMove.Rest
        var target = active.id
        switch DocumentPixelMove.target(active) {
        case .wholeLayer: return nil
        case .refused(let why): alert(why); return .some(nil)
        case .pixels: rest = duplicate ? .keep : active.isBackground ? .cutTo(bg) : .cut
        case .newLayerAbove:
            rest = duplicate ? .empty : .holeOnly(bg)
            target = UUID()          // made when the gesture starts
        }
        do {
            let lift = try DocumentPixelMove.lift(active.id, selection: sel, rest: rest, in: doc.document,
                                                  renderer: doc.renderer, package: doc.package)
            return .some(Float(docID: doc.id, target: target, lift: lift, offset: .zero, startSelection: sel,
                               after: doc.document, afterSelection: sel))
        } catch {
            alert(error.localizedDescription)
            return .some(nil)
        }
    }

    /// Inside a gesture: makes the new layer above Photon's Background if the float needs one.
    private func ensureTarget(_ f: inout Float, doc: DocumentModel) {
        guard doc.document.layer(f.target) == nil, let bg = doc.activeLayer else { return }
        var l = DocumentLayerOps.makePixelLayer(in: doc.document)
        l.id = f.target
        doc.live { $0.insert(l, above: bg.id) }
        doc.selectedLayerIDs = [f.target]
        doc.targetsMask = false
    }

    // MARK: Dragging

    /// A Move drag at `p`: true when it moves selected pixels (or Photoshop refused it).
    func begin(_ p: CGPoint, duplicate: Bool, doc: DocumentModel) -> Bool {
        guard doc.selection != nil, doc.selectionContains(p) else { return false }
        guard let prepared = prepare(doc, duplicate: duplicate) else { return false }
        guard var f = prepared else { return true }
        doc.beginGesture(label: "Move")
        ensureTarget(&f, doc: doc)
        var fid: UUID?
        doc.live { d in fid = DocumentPixelMove.place(f.lift, target: f.target, offset: f.offset, in: &d, package: doc.package) }
        guard let fid else { doc.endGesture(); return true }
        float = f
        drag = Drag(start: p, base: f.offset, floatLayer: fid, box: f.lift.pieceRect.offsetBy(dx: f.offset.x, dy: f.offset.y),
                    others: doc.document.smartGuideBoxes(moving: [fid, f.target]))
        return true
    }

    func drag(to p: CGPoint, shift: Bool, doc: DocumentModel) {
        guard let g = drag, var f = float else { return }
        var d = CGPoint(x: p.x - g.start.x, y: p.y - g.start.y)
        if shift { d = constrainTo45(d) }
        d = PSSnap.delta(d, box: g.box, doc: doc, boxes: g.others, shift: shift)
        let o = CGPoint(x: (g.base.x + d.x).rounded(), y: (g.base.y + d.y).rounded())     // whole pixels, as Photoshop
        PSSnap.show(g.box.offsetBy(dx: o.x - g.base.x, dy: o.y - g.base.y), doc: doc, boxes: g.others)
        guard o != f.offset else { return }
        f.offset = o
        float = f
        let lift = f.lift
        doc.live { doc in
            doc.update(g.floatLayer) { $0.content.transform = LayerTransform(x: Double(lift.pieceRect.midX + o.x), y: Double(lift.pieceRect.midY + o.y)) }
        }
        // the outline travels along (paths at once; a frozen raster when the drag ends)
        if let m = DocumentSelection.translated(f.startSelection, dx: Double(o.x), dy: Double(o.y), canvas: doc.document.size) {
            doc.selection = m
        }
    }

    func end(doc: DocumentModel) {
        guard let g = drag, var f = float else { return }
        drag = nil
        do {
            var d = doc.document
            try DocumentPixelMove.drop(g.floatLayer, onto: f.target, in: &d, renderer: doc.renderer, package: doc.package)
            let result = d
            doc.live { $0 = result }
            doc.selection = try DocumentPixelMove.translatedSelection(f.startSelection, dx: Double(f.offset.x), dy: Double(f.offset.y),
                                                                     canvas: doc.document.size, package: doc.package)
        } catch {
            doc.live { $0.remove(g.floatLayer) }
            alert(error.localizedDescription)
        }
        doc.endGesture(label: "Move")
        f.after = doc.document
        f.afterSelection = doc.selection
        float = f
    }

    // MARK: Nudging

    /// Arrow keys with the Move tool and a selection: true when they nudged selected pixels (or
    /// Photoshop refused).
    func nudge(dx: Double, dy: Double, duplicate: Bool, doc: DocumentModel) -> Bool {
        guard doc.selection != nil, !doc.transformState.isActive else { return false }
        guard let prepared = prepare(doc, duplicate: duplicate) else { return false }
        guard var f = prepared else { return true }
        NudgeBurst.nudge(doc)
        ensureTarget(&f, doc: doc)
        f.offset = CGPoint(x: f.offset.x + dx, y: f.offset.y + dy)
        do {
            var d = doc.document
            if let fid = DocumentPixelMove.place(f.lift, target: f.target, offset: f.offset, in: &d, package: doc.package) {
                try DocumentPixelMove.drop(fid, onto: f.target, in: &d, renderer: doc.renderer, package: doc.package)
            }
            let result = d
            doc.live { $0 = result }
            doc.selection = try DocumentPixelMove.translatedSelection(f.startSelection, dx: Double(f.offset.x), dy: Double(f.offset.y),
                                                                     canvas: doc.document.size, package: doc.package)
        } catch { alert(error.localizedDescription) }
        f.after = doc.document
        f.afterSelection = doc.selection
        float = f
        return true
    }

    // MARK: Free Transform with a selection

    /// The floating piece Free Transform is working on: its layer, the layer it drops into and the
    /// selection when it began.
    struct Transforming {
        var floatLayer: UUID
        var target: UUID
        var startSelection: Mask
        var selectedBefore: [UUID]
    }
    private(set) var transforming: [UUID: Transforming] = [:]

    /// ⌘T with a selection on a pixel layer (or Photon's Background): lifts the selected pixels
    /// onto their own layer and starts Free Transform on it. False when it doesn't apply (the
    /// layers transform as usual).
    func beginTransform(_ doc: DocumentModel, mode: TransformMode) -> Bool {
        guard doc.selection != nil, doc.selectedLayerIDs.count == 1, let active = doc.activeLayer else { return false }
        switch DocumentPixelMove.target(active) {
        case .pixels, .newLayerAbove: break
        case .refused, .wholeLayer: return false
        }
        guard let prepared = prepare(doc, duplicate: false), var f = prepared else { return false }
        let before = doc.document, selectedBefore = doc.selectedLayerIDs
        doc.beginGesture(label: mode == .free ? "Free Transform" : mode.title)
        ensureTarget(&f, doc: doc)
        var fid: UUID?
        doc.live { d in fid = DocumentPixelMove.place(f.lift, target: f.target, offset: f.offset, in: &d, package: doc.package) }
        guard let fid, let fl = doc.document.layer(fid), let t = fl.content.transform else { doc.live { $0 = before }; doc.endGesture(); return false }
        let size = DocumentRenderer.contentSize(of: fl, in: doc.document)
        let box = TransformBox(layer: t, content: size)
        var s = FreeTransformSession(layerIDs: [fid], startTransforms: [fid: t], startBox: box, box: box, before: before)
        s.mode = mode
        s.contentSizes[fid] = size
        doc.transformState.session = s
        transforming[doc.id] = Transforming(floatLayer: fid, target: f.target, startSelection: f.startSelection, selectedBefore: selectedBefore)
        float = nil
        return true
    }

    /// Return: drops the transformed pixels into their layer; the selection follows the transform.
    func commitTransform(_ doc: DocumentModel, session s: FreeTransformSession) {
        guard let t = transforming.removeValue(forKey: doc.id) else { return }
        do {
            var d = doc.document
            try DocumentPixelMove.drop(t.floatLayer, onto: t.target, in: &d, renderer: doc.renderer, package: doc.package)
            let result = d
            doc.live { $0 = result }
            if let H = s.homography {
                doc.selection = try DocumentPixelMove.transformedSelection(t.startSelection, by: H, canvas: doc.document.size, package: doc.package)
            }
        } catch {
            alert(error.localizedDescription)
        }
        doc.selectedLayerIDs = [t.target]
    }

    /// Esc: everything goes back (the caller restores the document).
    func cancelTransform(_ doc: DocumentModel) {
        guard let t = transforming.removeValue(forKey: doc.id) else { return }
        doc.selectedLayerIDs = t.selectedBefore
    }

    func isTransformingPixels(_ doc: DocumentModel) -> Bool { transforming[doc.id] != nil }
}
