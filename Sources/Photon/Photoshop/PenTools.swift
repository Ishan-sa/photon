import AppKit
import PhotonCore
import SwiftUI

// Owner: paths agent. Pen (P), Freeform Pen, Add/Delete Anchor, Convert Point, Path Selection and
// Direct Selection (A), the Paths panel, vector masks (Layer ▸ Vector Mask), path → selection/fill/stroke.
// The rest lives in Photoshop/Paths/ (state, overlay, panel, actions, harness).

/// Hit testing the displayed path in view points (tolerances are screen distances).
@MainActor enum PathHits {
    static let tolerance: CGFloat = 5

    static func hit(_ doc: DocumentModel, _ viewPoint: CGPoint, handles: Bool, fill: Bool = false,
                    anchors: Bool = true, segments: Bool = true) -> PathHit? {
        guard let p = doc.displayedPath, !p.isEmpty else { return nil }
        let v = p.applying(doc.mapping.viewTransform)
        return PathEditing.hitTest(v, at: viewPoint, tolerance: tolerance, handlesOf: handles ? handleOwners(doc, p) : [],
                                   anchors: anchors, segments: segments, fill: fill)
    }

    /// Anchors whose handles are showing: the selected ones, their neighbours and the Pen's last one.
    static func handleOwners(_ doc: DocumentModel, _ p: VectorPath) -> Set<PathAnchorRef> {
        let st = doc.pathState
        var out = Set<PathAnchorRef>()
        for r in st.selectedAnchors where PathEditing.isValid(r, in: p) {
            let s = p.subpaths[r.subpath], n = s.nodes.count
            out.insert(r)
            if r.node > 0 || s.closed { out.insert(PathAnchorRef(r.subpath, (r.node - 1 + n) % n)) }
            if r.node < n - 1 || s.closed { out.insert(PathAnchorRef(r.subpath, (r.node + 1) % n)) }
        }
        if let d = st.drawing, p.subpaths.indices.contains(d), !p.subpaths[d].nodes.isEmpty {
            out.insert(PathAnchorRef(d, p.subpaths[d].nodes.count - 1))
        }
        return out
    }

    /// Canvas px per view point (for screen-sized tolerances in canvas space).
    static func canvasPerView(_ doc: DocumentModel) -> CGFloat { 1 / max(doc.mapping.scale, 1e-6) }
}

/// Pen, Freeform Pen, Add/Delete Anchor, Convert Point.
final class PenToolHandler: CanvasToolHandler {
    static let shared = PenToolHandler()

    private enum Drag {
        case none
        /// The anchor just placed: dragging pulls out its handles.
        case newAnchor(PathAnchorRef, at: CGPoint)
        /// Closed on the first anchor: dragging shapes the closing curve.
        case closing(PathAnchorRef, at: CGPoint)
        /// Pressed on the last anchor: dragging sets its out handle alone; a click pulls it in.
        case lastHandle(PathAnchorRef)
        /// Convert Point on an anchor: drag pulls new handles, a click toggles corner/smooth.
        case convert(PathAnchorRef, at: CGPoint)
        /// Convert Point on a handle: it moves alone.
        case convertHandle(PathAnchorRef, out: Bool)
        /// Add Anchor (or the Pen's auto add): the new anchor follows the pointer.
        case moveInserted(PathAnchorRef)
        case freeform
        /// ⌘: Direct Selection for as long as the button is down.
        case delegated
    }
    private var drag: Drag = .none
    private var label = ""
    private var downView: CGPoint = .zero
    private var downPoint: CGPoint = .zero
    private var dragged = false
    /// The path when the press began (drags work from it, so nothing accumulates).
    private var base = VectorPath()

    func down(_ e: CanvasEvent, doc: DocumentModel, session: DocumentSession) {
        let st = doc.pathState
        st.validate(doc.targetPath)
        downView = e.viewPoint; downPoint = e.point; dragged = false; drag = .none
        if e.modifiers.contains(.command) {
            drag = .delegated
            PathSelectionToolHandler.shared.press(e, doc: doc, session: session, direct: true)
            return
        }
        let hit = PathHits.hit(doc, e.viewPoint, handles: true)
        switch session.tool {
        case .freeformPen:
            st.freeform = [e.point]
            drag = .freeform
        case .addAnchor:
            if case .segment(let s, let i, let t)? = hit { insert(doc, s, i, t) }
        case .deleteAnchor:
            if case .anchor(let r)? = hit {
                doc.editTargetPath(label: "Delete Anchor Point") { PathEditing.deleteAnchor(&$0, r) }
                st.selectedAnchors = []
            }
        case .convertPoint:
            convertDown(doc, hit)
        default:
            penDown(e, doc: doc, hit: hit)
        }
    }

    private func penDown(_ e: CanvasEvent, doc: DocumentModel, hit: PathHit?) {
        let st = doc.pathState
        // ⌥ over the path: Convert Point
        if e.modifiers.contains(.option), let hit, hit.isAnchorOrHandle { convertDown(doc, hit); return }
        let path = doc.targetPath
        if let d = st.drawing, path.subpaths.indices.contains(d), !path.subpaths[d].closed, let lastNode = path.subpaths[d].nodes.last {
            let sub = path.subpaths[d]
            let first = PathAnchorRef(d, 0), last = PathAnchorRef(d, sub.nodes.count - 1)
            if hit == .anchor(first), sub.nodes.count >= 2 {
                var p = path
                p.subpaths[d].closed = true
                base = p
                begin(doc, "Close Path", p)
                st.selectedAnchors = [first]
                drag = .closing(first, at: sub.nodes[0].anchor)
                return
            }
            if hit == .anchor(last) {
                base = path
                begin(doc, "Drag Handle", path)
                drag = .lastHandle(last)
                return
            }
            var pt = e.point
            if e.modifiers.contains(.shift) { pt = PathEditing.constrain45(from: lastNode.anchor, to: pt) }
            var p = path
            p.subpaths[d].nodes.append(PathNode(pt))
            base = p
            let r = PathAnchorRef(d, p.subpaths[d].nodes.count - 1)
            begin(doc, "Add Anchor Point", p)
            st.selectedAnchors = [r]
            drag = .newAnchor(r, at: pt)
            return
        }
        st.drawing = nil
        if PathOptions.shared.autoAddDelete, let hit {
            switch hit {
            case .anchor(let r):
                let s = path.subpaths[r.subpath]
                if !s.closed, s.nodes.count > 0, r.node == 0 || r.node == s.nodes.count - 1 {
                    // an open end: carry on drawing from it (the first anchor turns the subpath round)
                    if r.node == 0, s.nodes.count > 1 {
                        var p = path
                        p.subpaths[r.subpath] = PathEditing.reverse(s)
                        // same outline, so no History step of its own
                        var d = doc.document
                        DocumentModel.setPath(p, doc.pathTarget, in: &d)
                        doc.document = d
                    }
                    st.drawing = r.subpath
                    st.selectedAnchors = [PathAnchorRef(r.subpath, s.nodes.count - 1)]
                    st.selectedSubpaths = []
                } else {
                    doc.editTargetPath(label: "Delete Anchor Point") { PathEditing.deleteAnchor(&$0, r) }
                    st.selectedAnchors = []
                }
                return
            case .segment(let s, let i, let t):
                insert(doc, s, i, t)
                return
            default: break
            }
        }
        // a new component (a new Work Path once the old one was deselected; in Shape mode a new
        // shape layer, shapes agent)
        let created = ShapePen.beginComponent(doc, shift: e.modifiers.contains(.shift))
        let fresh = st.deselected && doc.pathTarget == .work
        var p = fresh ? VectorPath() : doc.targetPath
        let op: PathOperation = p.subpaths.isEmpty ? .combine : PathOptions.shared.operation
        p.subpaths.append(VectorPath.Subpath(nodes: [PathNode(e.point)], closed: false, operation: op))
        base = p
        let r = PathAnchorRef(p.subpaths.count - 1, 0)
        let isNew = doc.pathTarget == .work && (fresh || (doc.document.workPath?.isEmpty ?? true))
        begin(doc, created ? "New Shape Layer" : isNew ? "New Work Path" : "Add Anchor Point", p)
        st.drawing = r.subpath
        st.selectedAnchors = [r]
        st.selectedSubpaths = []
        drag = .newAnchor(r, at: e.point)
    }

    private func begin(_ doc: DocumentModel, _ label: String, _ p: VectorPath) {
        self.label = label
        doc.beginPathDrag(label: label)
        doc.updatePathDrag(p)
    }

    private func insert(_ doc: DocumentModel, _ s: Int, _ i: Int, _ t: CGFloat) {
        var p = doc.targetPath
        guard let r = PathEditing.insertAnchor(&p, subpath: s, segment: i, t: t) else { return }
        base = p
        begin(doc, "Add Anchor Point", p)
        doc.pathState.selectedAnchors = [r]
        drag = .moveInserted(r)
    }

    private func convertDown(_ doc: DocumentModel, _ hit: PathHit?) {
        let st = doc.pathState
        let path = doc.targetPath
        base = path
        switch hit {
        case .handle(let r, let out)?:
            begin(doc, "Convert Point", path)
            drag = .convertHandle(r, out: out)
        case .anchor(let r)?:
            begin(doc, "Convert Point", path)
            st.selectedAnchors = [r]
            drag = .convert(r, at: path.subpaths[r.subpath].nodes[r.node].anchor)
        default: break
        }
    }

    func drag(_ e: CanvasEvent, doc: DocumentModel, session: DocumentSession) {
        if case .delegated = drag { PathSelectionToolHandler.shared.drag(e, doc: doc, session: session); return }
        let st = doc.pathState
        st.hover = e.point
        if !dragged, hypot(e.viewPoint.x - downView.x, e.viewPoint.y - downView.y) < 2.5 { return }
        dragged = true
        let shift = e.modifiers.contains(.shift), option = e.modifiers.contains(.option)
        var p = base
        func handlePoint(_ anchor: CGPoint) -> CGPoint { shift ? PathEditing.constrain45(from: anchor, to: e.point) : e.point }
        switch drag {
        case .newAnchor(let r, let a):
            let h = handlePoint(a)
            // ⌥ breaks the pair: only the out handle follows
            PathEditing.setHandle(&p, r, out: true, to: h, mode: option ? .independent : .symmetric)
            if option { p.subpaths[r.subpath].nodes[r.node].inHandle = base.subpaths[r.subpath].nodes[r.node].inHandle }
        case .closing(let r, let a):
            let h = handlePoint(a)
            let mirror = CGPoint(x: 2 * a.x - h.x, y: 2 * a.y - h.y)
            PathEditing.setHandle(&p, r, out: false, to: mirror, mode: option ? .independent : .symmetric)
        case .lastHandle(let r):
            PathEditing.setHandle(&p, r, out: true, to: handlePoint(p.subpaths[r.subpath].nodes[r.node].anchor), mode: .independent)
        case .convert(let r, let a):
            PathEditing.setHandle(&p, r, out: true, to: handlePoint(a), mode: .symmetric)
        case .convertHandle(let r, let out):
            PathEditing.setHandle(&p, r, out: out, to: handlePoint(p.subpaths[r.subpath].nodes[r.node].anchor), mode: .independent)
        case .moveInserted(let r):
            var d = CGPoint(x: e.point.x - downPoint.x, y: e.point.y - downPoint.y)
            if shift { d = PathEditing.constrain45(from: .zero, to: d) }
            PathEditing.moveAnchors(&p, [r], by: d)
        case .freeform:
            if let last = st.freeform.last, hypot(e.point.x - last.x, e.point.y - last.y) * doc.mapping.scale >= 1.5 {
                st.freeform.append(e.point)
            }
            return
        case .none, .delegated:
            return
        }
        doc.updatePathDrag(p)
    }

    func up(_ e: CanvasEvent, doc: DocumentModel, session: DocumentSession) {
        let st = doc.pathState
        switch drag {
        case .delegated:
            PathSelectionToolHandler.shared.up(e, doc: doc, session: session)
        case .closing:
            doc.endPathDrag(label: label)
            st.drawing = nil
        case .lastHandle(let r):
            if !dragged, var p = st.preview, PathEditing.isValid(r, in: p) {
                p.subpaths[r.subpath].nodes[r.node].outHandle = p.subpaths[r.subpath].nodes[r.node].anchor
                p.subpaths[r.subpath].nodes[r.node].kind = .corner
                doc.updatePathDrag(p)
            }
            doc.endPathDrag(label: label)
        case .convert(let r, _):
            if !dragged, var p = st.preview, let n = PathEditing.node(r, in: p) {
                if PathEditing.hasHandles(n) { PathEditing.makeCorner(&p, r) } else { PathEditing.makeSmooth(&p, r) }
                doc.updatePathDrag(p)
            }
            doc.endPathDrag(label: label)
        case .newAnchor, .convertHandle, .moveInserted:
            doc.endPathDrag(label: label)
        case .freeform:
            finishFreeform(doc)
        case .none:
            break
        }
        drag = .none
    }

    private func finishFreeform(_ doc: DocumentModel) {
        let st = doc.pathState
        let pts = st.freeform
        st.freeform = []
        guard pts.count > 1 else { return }
        let perView = PathHits.canvasPerView(doc)
        let closed = pts.count > 3 && hypot(pts[0].x - pts.last!.x, pts[0].y - pts.last!.y) <= 6 * perView
        let nodes = CurveFitting.nodes(pts, error: CGFloat(PathOptions.shared.curveFit) * perView, closed: closed)
        guard nodes.count > 1 else { return }
        let created = ShapePen.beginComponent(doc, shift: false)     // shapes agent: Shape mode
        let fresh = st.deselected && doc.pathTarget == .work
        var index = 0
        doc.editTargetPath(label: "Freeform Pen") { p in
            if fresh { p = VectorPath() }
            p.subpaths.append(VectorPath.Subpath(nodes: nodes, closed: closed, operation: p.subpaths.isEmpty ? .combine : PathOptions.shared.operation))
            index = p.subpaths.count - 1
        }
        if created { doc.endGesture(label: "New Shape Layer") }
        st.selectedSubpaths = []
        st.selectedAnchors = []
        st.drawing = closed ? nil : index
    }

    func hover(_ e: CanvasEvent?, doc: DocumentModel, session: DocumentSession) {
        let st = doc.pathState
        guard let e else { st.hover = nil; st.hoverHit = nil; return }
        st.hover = e.point
        if e.modifiers.contains(.command) {
            st.hoverHit = PathHits.hit(doc, e.viewPoint, handles: true)
            NSCursor.arrow.set()
            return
        }
        let hit = PathHits.hit(doc, e.viewPoint, handles: true)
        st.hoverHit = hit
        cursor(for: hit, e, doc: doc, session: session).set()
    }

    private func cursor(for hit: PathHit?, _ e: CanvasEvent, doc: DocumentModel, session: DocumentSession) -> NSCursor {
        let st = doc.pathState
        switch session.tool {
        case .freeformPen: return PenCursors.freeform
        case .addAnchor: if case .segment? = hit { return PenCursors.pen("+") }; return PenCursors.pen(nil)
        case .deleteAnchor: if case .anchor? = hit { return PenCursors.pen("−") }; return PenCursors.pen(nil)
        case .convertPoint: return PenCursors.convert
        default: break
        }
        if e.modifiers.contains(.option), hit?.isAnchorOrHandle == true { return PenCursors.convert }
        if let d = st.drawing, let hit {
            if hit == .anchor(PathAnchorRef(d, 0)) { return PenCursors.pen("o") }
            return PenCursors.pen(nil)
        }
        if st.drawing == nil, PathOptions.shared.autoAddDelete, let hit, let path = doc.displayedPath {
            switch hit {
            case .anchor(let r):
                let s = path.subpaths[r.subpath]
                if !s.closed, r.node == 0 || r.node == s.nodes.count - 1 { return PenCursors.pen("/") }
                return PenCursors.pen("−")
            case .segment: return PenCursors.pen("+")
            default: break
            }
        }
        return PenCursors.pen(st.drawing == nil ? "*" : nil)
    }

    func key(_ event: NSEvent, doc: DocumentModel, session: DocumentSession) -> Bool {
        let st = doc.pathState
        switch event.keyCode {
        case 53, 36, 76:                                     // Esc / Return: finish the open path
            guard st.drawing != nil else { return false }
            st.drawing = nil
            return true
        case 51, 117:                                        // Delete: the selected anchors
            return PathSelectionToolHandler.deleteSelection(doc, direct: true)
        default:
            return false
        }
    }

    func overlay(doc: DocumentModel, session: DocumentSession, mapping: CanvasMapping) -> AnyView? {
        AnyView(PathOverlay(doc: doc, session: session, mapping: mapping))
    }

    var cursor: NSCursor {
        switch DocumentSession.shared.tool {
        case .freeformPen: PenCursors.freeform
        case .convertPoint: PenCursors.convert
        default: PenCursors.pen(nil)
        }
    }
}

/// Path Selection / Direct Selection.
final class PathSelectionToolHandler: CanvasToolHandler {
    static let shared = PathSelectionToolHandler()

    private enum Drag {
        case none
        case subpaths(duplicate: Bool)
        case anchors
        case handle(PathAnchorRef, out: Bool)
        case segment(subpath: Int, index: Int, t: CGFloat)
        case marquee(additive: Bool)
    }
    private var drag: Drag = .none
    private var direct = false
    private var downView: CGPoint = .zero
    private var downPoint: CGPoint = .zero
    private var dragged = false
    private var began = false
    private var base = VectorPath()

    func down(_ e: CanvasEvent, doc: DocumentModel, session: DocumentSession) {
        press(e, doc: doc, session: session, direct: session.tool == .directSelection)
    }

    /// Shared with the Pen's ⌘ (Direct Selection while held).
    func press(_ e: CanvasEvent, doc: DocumentModel, session: DocumentSession, direct: Bool) {
        let st = doc.pathState
        st.validate(doc.targetPath)
        self.direct = direct
        downView = e.viewPoint; downPoint = e.point; dragged = false; began = false; drag = .none
        let shift = e.modifiers.contains(.shift), option = e.modifiers.contains(.option)
        let path = doc.displayedPath ?? VectorPath()
        let hit = PathHits.hit(doc, e.viewPoint, handles: direct, fill: !direct || option)
        if direct {
            if option, let hit {
                // ⌥ with Direct Selection: the whole component
                let all = PathEditing.anchors(of: hit.subpath, in: path)
                st.selectedAnchors = shift ? st.selectedAnchors.union(all) : all
                drag = .anchors
                return
            }
            switch hit {
            case .handle(let r, let out)?:
                drag = .handle(r, out: out)
            case .anchor(let r)?:
                if shift {
                    if st.selectedAnchors.contains(r) { st.selectedAnchors.remove(r) } else { st.selectedAnchors.insert(r) }
                } else if !st.selectedAnchors.contains(r) {
                    st.selectedAnchors = [r]
                }
                st.selectedSubpaths = []
                drag = st.selectedAnchors.contains(r) ? .anchors : .none
            case .segment(let s, let i, let t)?:
                let seg = PathEditing.segment(path.subpaths[s], i)
                if seg.isStraight {
                    let ends: Set<PathAnchorRef> = [PathAnchorRef(s, i), PathAnchorRef(s, (i + 1) % path.subpaths[s].nodes.count)]
                    st.selectedAnchors = shift ? st.selectedAnchors.union(ends) : ends
                    drag = .anchors
                } else {
                    if !shift { st.selectedAnchors = [] }
                    st.selectedSubpaths = [s]
                    drag = .segment(subpath: s, index: i, t: t)
                }
            default:
                if !shift { st.clearSelection() }
                drag = .marquee(additive: shift)
            }
        } else {
            if let hit {
                let s = hit.subpath
                if shift {
                    if st.selectedSubpaths.contains(s) { st.selectedSubpaths.remove(s) } else { st.selectedSubpaths.insert(s) }
                } else if !st.selectedSubpaths.contains(s) {
                    st.selectedSubpaths = [s]
                }
                st.selectedAnchors = []
                drag = st.selectedSubpaths.contains(s) ? .subpaths(duplicate: option) : .none
            } else {
                if !shift { st.clearSelection() }
                drag = .marquee(additive: shift)
            }
        }
    }

    func drag(_ e: CanvasEvent, doc: DocumentModel, session: DocumentSession) {
        let st = doc.pathState
        if !dragged, hypot(e.viewPoint.x - downView.x, e.viewPoint.y - downView.y) < 2.5 { return }
        dragged = true
        if case .marquee = drag {
            st.marquee = CGRect(x: min(downView.x, e.viewPoint.x), y: min(downView.y, e.viewPoint.y),
                                width: abs(e.viewPoint.x - downView.x), height: abs(e.viewPoint.y - downView.y))
            return
        }
        if case .none = drag { return }
        if !began {
            began = true
            base = doc.targetPath
            if case .subpaths(true) = drag {
                // ⌥-drag: copies of the selected components, which are what move
                let copies = st.selectedSubpaths.sorted().map { base.subpaths[$0] }
                let first = base.subpaths.count
                base.subpaths += copies
                st.selectedSubpaths = Set(first..<(first + copies.count))
            }
            doc.beginPathDrag(label: label)
        }
        var d = CGPoint(x: e.point.x - downPoint.x, y: e.point.y - downPoint.y)
        if e.modifiers.contains(.shift) { d = PathEditing.constrain45(from: .zero, to: d) }
        var p = base
        switch drag {
        case .subpaths:
            PathEditing.moveSubpaths(&p, st.selectedSubpaths, by: d)
        case .anchors:
            PathEditing.moveAnchors(&p, st.selectedAnchors, by: d)
        case .handle(let r, let out):
            guard let n = PathEditing.node(r, in: base) else { return }
            var h = e.point
            if e.modifiers.contains(.shift) { h = PathEditing.constrain45(from: n.anchor, to: h) }
            let mode: PathEditing.HandleMode = e.modifiers.contains(.option) || n.kind == .corner ? .independent : .keepAngle
            PathEditing.setHandle(&p, r, out: out, to: h, mode: mode)
        case .segment(let s, let i, let t):
            PathEditing.dragSegment(&p, subpath: s, segment: i, t: t, by: d)
        case .none, .marquee:
            return
        }
        doc.updatePathDrag(p)
    }

    private var label: String {
        switch drag {
        case .subpaths(let dup): dup ? "Duplicate Path" : "Drag Path"
        case .anchors: "Drag Anchor"
        case .handle: "Drag Handle"
        case .segment: "Drag Segment"
        default: "Edit Path"
        }
    }

    func up(_ e: CanvasEvent, doc: DocumentModel, session: DocumentSession) {
        let st = doc.pathState
        if case .marquee(let additive) = drag {
            if let r = st.marquee, let path = doc.displayedPath {
                let v = path.applying(doc.mapping.viewTransform)
                if direct {
                    let hits = PathEditing.anchors(in: r, of: v)
                    st.selectedAnchors = additive ? st.selectedAnchors.union(hits) : hits
                } else {
                    let hits = PathEditing.subpaths(in: r, of: v)
                    st.selectedSubpaths = additive ? st.selectedSubpaths.union(hits) : hits
                }
            }
            st.marquee = nil
        } else if began {
            doc.endPathDrag(label: label)
        }
        drag = .none
        began = false
    }

    func hover(_ e: CanvasEvent?, doc: DocumentModel, session: DocumentSession) {
        let st = doc.pathState
        guard let e else { st.hover = nil; st.hoverHit = nil; return }
        st.hover = e.point
        st.hoverHit = PathHits.hit(doc, e.viewPoint, handles: session.tool == .directSelection, fill: false)
    }

    func key(_ event: NSEvent, doc: DocumentModel, session: DocumentSession) -> Bool {
        let st = doc.pathState
        switch event.keyCode {
        case 51, 117:
            return Self.deleteSelection(doc, direct: session.tool == .directSelection)
        case 53:
            guard !st.selectedAnchors.isEmpty || !st.selectedSubpaths.isEmpty else { return false }
            st.clearSelection()
            return true
        case 123, 124, 125, 126:                              // arrows nudge what's selected
            guard !st.selectedAnchors.isEmpty || !st.selectedSubpaths.isEmpty else { return false }
            let step: CGFloat = event.modifierFlags.contains(.shift) ? 10 : 1
            let d: CGPoint = switch event.keyCode {
            case 123: CGPoint(x: -step, y: 0)
            case 124: CGPoint(x: step, y: 0)
            case 125: CGPoint(x: 0, y: step)
            default: CGPoint(x: 0, y: -step)
            }
            let subs = st.selectedSubpaths, anchors = st.selectedAnchors
            doc.editTargetPath(label: "Nudge") { p in
                if !subs.isEmpty { PathEditing.moveSubpaths(&p, subs, by: d) } else { PathEditing.moveAnchors(&p, anchors, by: d) }
            }
            return true
        default:
            return false
        }
    }

    /// Delete with a path tool: selected anchors (Direct Selection, with their segments) or whole
    /// components; false when nothing is selected (so Delete falls through to the layers).
    @discardableResult
    static func deleteSelection(_ doc: DocumentModel, direct: Bool) -> Bool {
        let st = doc.pathState
        st.validate(doc.targetPath)
        if direct, !st.selectedAnchors.isEmpty {
            let refs = st.selectedAnchors
            // every anchor of a component selected: the component goes
            doc.editTargetPath(label: "Delete Anchor Point") { PathEditing.removeAnchorsAndSegments(&$0, refs) }
            st.clearSelection(); st.drawing = nil
            return true
        }
        let subs = !st.selectedSubpaths.isEmpty ? st.selectedSubpaths : Set(st.selectedAnchors.map(\.subpath))
        guard !subs.isEmpty else { return false }
        doc.editTargetPath(label: "Delete Path") { p in
            for i in subs.sorted(by: >) where p.subpaths.indices.contains(i) { p.subpaths.remove(at: i) }
        }
        st.clearSelection(); st.drawing = nil
        return true
    }

    func overlay(doc: DocumentModel, session: DocumentSession, mapping: CanvasMapping) -> AnyView? {
        AnyView(PathOverlay(doc: doc, session: session, mapping: mapping))
    }

    var cursor: NSCursor { DocumentSession.shared.tool == .directSelection ? PenCursors.direct : .arrow }
}

private extension PathHit {
    var isAnchorOrHandle: Bool {
        switch self {
        case .anchor, .handle: true
        default: false
        }
    }
}

/// Photoshop's pen cursors: the nib with a little sign (+ add, − delete, o close, * new path,
/// / continue), the convert caret, the freeform nib and the hollow arrow.
@MainActor enum PenCursors {
    private static var cache: [String: NSCursor] = [:]

    static func pen(_ badge: String?) -> NSCursor { make("pen" + (badge ?? ""), symbol: "pencil.tip", badge: badge) }
    static var freeform: NSCursor { make("freeform", symbol: "scribble", badge: nil) }
    static var convert: NSCursor { make("convert", symbol: "chevron.up", badge: nil, hotspotCentre: true) }
    static var direct: NSCursor { make("direct", symbol: "cursorarrow", badge: nil, hollow: true, hotspotTopLeft: true) }

    private static func make(_ key: String, symbol: String, badge: String?, hotspotCentre: Bool = false,
                             hollow: Bool = false, hotspotTopLeft: Bool = false) -> NSCursor {
        if let c = cache[key] { return c }
        let size = NSSize(width: 24, height: 24)
        let cfg = NSImage.SymbolConfiguration(pointSize: 15, weight: .medium)
        guard let sym = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)?.withSymbolConfiguration(cfg) else { return .crosshair }
        let img = NSImage(size: size, flipped: true) { _ in
            let s = sym.size
            let r = NSRect(x: hotspotTopLeft ? 2 : (size.width - s.width) / 2 - (badge == nil ? 0 : 3), y: 2, width: s.width, height: s.height)
            // white halo then black, so it reads on dark and light photos
            for (dx, dy) in [(-1, 0), (1, 0), (0, -1), (0, 1)] as [(CGFloat, CGFloat)] {
                tinted(sym, .white).draw(in: r.offsetBy(dx: dx, dy: dy))
            }
            tinted(sym, hollow ? .white : .black).draw(in: r)
            if hollow { tinted(sym, .black).draw(in: r.insetBy(dx: 1.5, dy: 1.5)) }
            if let badge {
                let attrs: [NSAttributedString.Key: Any] = [.font: NSFont.systemFont(ofSize: 10, weight: .bold), .foregroundColor: NSColor.black,
                                                            .strokeColor: NSColor.white, .strokeWidth: -4]
                NSAttributedString(string: badge, attributes: attrs).draw(at: NSPoint(x: r.maxX - 1, y: r.maxY - 11))
            }
            return true
        }
        let s = sym.size
        let hot: NSPoint = hotspotCentre ? NSPoint(x: size.width / 2, y: size.height / 2)
            : hotspotTopLeft ? NSPoint(x: 3, y: 3)
            : NSPoint(x: (size.width - s.width) / 2 - (badge == nil ? 0 : 3) + s.width / 2, y: 2 + s.height)   // the nib's tip
        let c = NSCursor(image: img, hotSpot: hot)
        cache[key] = c
        return c
    }

    private static func tinted(_ img: NSImage, _ color: NSColor) -> NSImage {
        let out = NSImage(size: img.size, flipped: false) { r in
            img.draw(in: r)
            color.set()
            r.fill(using: .sourceAtop)
            return true
        }
        return out
    }
}
