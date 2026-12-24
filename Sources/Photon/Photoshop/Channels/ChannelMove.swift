import AppKit
import PhotonCore

/// A layer mask by itself (`DocumentModel.movingMask`) goes the same way when there is a selection;
/// without one all of it is mapped (`DocumentMasks.transform`), so nothing is lost past the canvas.
///
/// The Move tool, the arrow keys and Free Transform on the selected alpha channels: the selected
/// part of each (all of it without a selection) is cut out, the hole takes the background colour's
/// grey, and the selection travels along. ⌥ copies instead. A drag shows through ChannelPreview and
/// is one History step.
///
/// The piece stays up between drags while nothing else changes the document or the selection, so
/// dragging it again doesn't cut what is under it now (as SelectedPixels does for layers).
@MainActor final class ChannelMove {
    static let shared = ChannelMove()

    private struct Float {
        let docID: UUID
        let ids: [UUID]
        /// The layer whose mask this is, not an alpha channel.
        var mask: UUID?
        var pieces: [UUID: ChannelPiece]
        /// From where it was lifted (canvas px).
        var offset: CGPoint = .zero
        let start: Mask?
        var after: PhotonDocument
        var afterSelection: Mask?
        /// All of a mask: mapped as it is, no piece is kept.
        var whole: Bool { mask != nil && start == nil }
    }
    private var float: Float?

    private struct Drag { var from: CGPoint; var base: CGPoint; var box: CGRect?; var small: [UUID: ChannelPiece] }
    private var drag: Drag?

    /// Free Transform under way, by document.
    private struct Transforming { var float: Float; var small: [UUID: ChannelPiece] }
    private var transforming: [UUID: Transforming] = [:]

    /// The size a drag is shown at.
    private static let previewEdge = 1600

    // MARK: The piece

    private func prepare(_ doc: DocumentModel, duplicate: Bool) -> Float? {
        GreysWork.shared.land()
        let mask = doc.movingMask, ids = mask.map { [$0] } ?? doc.channels.alphas
        if let mask, let l = doc.document.layer(mask), !l.locks.canMove {
            DocumentSession.shared.alert = "Could not move the mask because the layer “\(l.name)” is locked."
            return nil
        }
        do {
            if var f = float, !f.whole, f.docID == doc.id, f.ids == ids, f.mask == mask, f.after == doc.document, f.afterSelection == doc.selection {
                guard duplicate else { return f }
                // the piece is stamped where it is
                for id in ids {
                    guard let p = f.pieces[id] else { continue }
                    f.pieces[id] = p.stamped(ChannelPiece.unit(.translate(Double(f.offset.x), Double(f.offset.y)), canvas: doc.document.size))
                }
                return f
            }
            let bg = DocumentSession.shared.background
            var pieces: [UUID: ChannelPiece] = [:]
            if let mask {
                // all of it is only drawn to show it
                let c = doc.document.canvas
                let s = doc.selection == nil ? DocumentSelection.rasterSize(canvas: doc.document.size, maxEdge: CGFloat(Self.previewEdge)) : (width: c.width, height: c.height)
                pieces[mask] = try DocumentChannels.liftMask(of: mask, selection: doc.selection, background: bg, keep: duplicate, in: doc.document, width: s.width, height: s.height, renderer: doc.renderer)
            } else { for id in ids { pieces[id] = try DocumentChannels.lift(id, selection: doc.selection, background: bg, keep: duplicate, in: doc.document, package: doc.package) } }
            return Float(docID: doc.id, ids: ids, mask: mask, pieces: pieces, start: doc.selection, after: doc.document, afterSelection: doc.selection)
        } catch {
            DocumentSession.shared.alert = error.localizedDescription
            return nil
        }
    }

    private func show(_ small: [UUID: ChannelPiece], _ H: Matrix3, _ doc: DocumentModel) {
        ChannelPreview.shared.show(.pieces(small, ChannelPiece.unit(H, canvas: doc.document.size)), on: Array(small.keys), in: doc)
    }

    /// Puts the piece down through `H` (canvas px), inside a gesture.
    private func put(_ f: Float, _ H: Matrix3, _ doc: DocumentModel) {
        do {
            var d = doc.document
            let map = ChannelPiece.unit(H, canvas: d.size)
            if let mask = f.mask, f.whole { try DocumentMasks.transform(mask, by: H, in: &d, renderer: doc.renderer) }
            else if let mask = f.mask, let p = f.pieces[mask] { try DocumentChannels.setMask(of: mask, to: p.placed(map), in: &d, renderer: doc.renderer) }
            else { for (id, p) in f.pieces { try DocumentChannels.set(id, to: p.placed(map), in: &d, package: doc.package) } }
            let selection = try f.start.map { try DocumentPixelMove.transformedSelection($0, by: H, canvas: d.size, package: doc.package) }
            let result = d
            doc.live { $0 = result }
            doc.selection = selection
        } catch { DocumentSession.shared.alert = error.localizedDescription }
    }

    // MARK: Dragging

    func begin(_ p: CGPoint, duplicate: Bool, doc: DocumentModel) {
        drag = nil
        guard let f = prepare(doc, duplicate: duplicate) else { return }
        float = f
        doc.beginGesture(label: "Move")
        drag = Drag(from: p, base: f.offset, box: doc.selection == nil ? nil : doc.selectionBounds, small: f.pieces.mapValues { $0.scaled(maxEdge: Self.previewEdge) })
    }

    func drag(to p: CGPoint, shift: Bool, doc: DocumentModel) {
        guard let g = drag, var f = float else { return }
        var d = CGPoint(x: p.x - g.from.x, y: p.y - g.from.y)
        if shift { d = constrainTo45(d) }
        d = PSSnap.delta(d, box: g.box, doc: doc, boxes: [], shift: shift)
        let o = CGPoint(x: (g.base.x + d.x).rounded(), y: (g.base.y + d.y).rounded())
        PSSnap.show(g.box?.offsetBy(dx: o.x - g.base.x, dy: o.y - g.base.y), doc: doc, boxes: [])
        guard o != f.offset else { return }
        f.offset = o
        float = f
        show(g.small, .translate(Double(o.x), Double(o.y)), doc)
        // a path's outline follows at once, a frozen raster when the drag ends
        if let s = f.start, let m = DocumentSelection.translated(s, dx: Double(o.x), dy: Double(o.y), canvas: doc.document.size) { doc.selection = m }
    }

    func end(_ doc: DocumentModel) {
        guard let g = drag, let f = float else { return }
        drag = nil
        if f.offset != g.base { land(f, doc) }
        ChannelPreview.shared.clear()
        doc.endGesture(label: "Move")
        keep(doc)
    }

    private func land(_ f: Float, _ doc: DocumentModel) { put(f, .translate(Double(f.offset.x), Double(f.offset.y)), doc) }

    private func keep(_ doc: DocumentModel) {
        if float?.whole == true { float = nil; return }
        float?.after = doc.document
        float?.afterSelection = doc.selection
    }

    /// The arrow keys (⇧ = 10 px, ⌥ copies).
    func nudge(dx: Double, dy: Double, duplicate: Bool, doc: DocumentModel) {
        if let mask = doc.movingMask, doc.selection == nil, doc.document.layer(mask)?.locks.canMove == true {
            NudgeBurst.nudge(doc)
            var d = doc.document
            do { try DocumentMasks.transform(mask, by: .translate(dx, dy), in: &d, renderer: doc.renderer) } catch { DocumentSession.shared.alert = error.localizedDescription; return }
            let moved = d
            doc.live { $0 = moved }
            return
        }
        guard var f = prepare(doc, duplicate: duplicate) else { return }
        NudgeBurst.nudge(doc)
        f.offset = CGPoint(x: f.offset.x + dx, y: f.offset.y + dy)
        float = f
        land(f, doc)
        keep(doc)
    }

    // MARK: Free Transform

    /// What a transform acts on: the selection's box, what a mask holds, or the canvas.
    func box(_ doc: DocumentModel) -> CGRect? {
        guard doc.selection != nil else { return doc.movingMask.flatMap { DocumentChannels.maskBounds(of: $0, in: doc.document, renderer: doc.renderer) } ?? doc.document.canvasRect }
        return doc.selectionBounds.flatMap { $0.width > 0 && $0.height > 0 ? $0 : nil }
    }

    func beginTransform(_ doc: DocumentModel, mode: TransformMode) {
        guard mode != .warp else {
            DocumentSession.shared.alert = "Could not use Warp because \(doc.targetsAlpha ? "an alpha channel" : "a layer mask") is selected. Photon moves, scales, rotates and distorts alpha channels and masks."
            return
        }
        guard let b = box(doc) else { NSSound.beep(); return }
        guard let f = prepare(doc, duplicate: false) else { return }
        let base = Matrix3.translate(Double(f.offset.x), Double(f.offset.y))
        let box = TransformBox(rect: b)
        var s = FreeTransformSession(layerIDs: [], startTransforms: [:], startBox: box, box: box, before: doc.document)
        s.mode = mode
        transforming[doc.id] = Transforming(float: f, small: f.pieces.mapValues { $0.scaled(maxEdge: Self.previewEdge) })
        float = nil
        doc.transformState.session = s
        doc.beginGesture(label: mode == .free ? "Free Transform" : mode.title)
        if f.offset != .zero { show(transforming[doc.id]!.small, base, doc) }
    }

    private func map(_ t: Transforming, _ s: FreeTransformSession) -> Matrix3? {
        s.homography.map { $0 * Matrix3.translate(Double(t.float.offset.x), Double(t.float.offset.y)) }
    }

    /// The box moved.
    func follow(_ doc: DocumentModel) {
        guard let t = transforming[doc.id], let s = doc.transformState.session, let H = map(t, s) else { return }
        show(t.small, H, doc)
        if let start = t.float.start, DocumentSelection.isPathOnly(start),
           let m = try? DocumentPixelMove.transformedSelection(start, by: H, canvas: doc.document.size, package: doc.package) { doc.selection = m }
    }

    /// Return (inside the gesture, before it ends).
    func commit(_ doc: DocumentModel, session s: FreeTransformSession) {
        guard let t = transforming.removeValue(forKey: doc.id) else { return }
        if !s.isWhereItBegan, let H = map(t, s) { put(t.float, H, doc) }
        ChannelPreview.shared.clear()
    }

    /// Esc.
    func cancel(_ doc: DocumentModel) {
        guard let t = transforming.removeValue(forKey: doc.id) else { return }
        doc.selection = t.float.afterSelection
        ChannelPreview.shared.clear()
    }

    /// Flip, Rotate 90°, Transform Again: one step. `H` is worked out from the box's centre.
    func apply(_ label: String, _ doc: DocumentModel, _ H: (CGPoint) -> Matrix3?) {
        guard let b = box(doc), let H = H(CGPoint(x: b.midX, y: b.midY)), let f = prepare(doc, duplicate: false) else { NSSound.beep(); return }
        NudgeBurst.finish(doc)
        doc.beginGesture(label: label)
        put(f, H * Matrix3.translate(Double(f.offset.x), Double(f.offset.y)), doc)
        doc.endGesture(label: label)
        float = nil
    }
}
