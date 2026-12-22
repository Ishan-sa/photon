import AppKit
import PhotonCore
import SwiftUI

// Owner: paths agent. The path on the canvas, drawn in view points so it stays one pixel thin at
// any zoom: the outline, anchors (hollow; filled when selected), handles with round ends, the
// Pen's rubber band, the Freeform Pen's trail and the selection marquee.

struct PathOverlay: View {
    let doc: DocumentModel
    let session: DocumentSession
    let mapping: CanvasMapping

    static let blue = Color(red: 0.13, green: 0.52, blue: 1.0)
    static let anchorSize: CGFloat = 7

    var body: some View {
        let _ = doc.followLive()
        let st = doc.pathState
        let tool = session.tool
        let path = doc.displayedPath
        let hoverHit = st.hoverHit
        let hover = st.hover
        let drawing = st.drawing
        let freeform = st.freeform
        let marquee = st.marquee
        let selAnchors = st.selectedAnchors
        let selSubs = st.selectedSubpaths
        let rubber = PathOptions.shared.rubberBand
        Canvas { ctx, _ in
            let t = mapping.viewTransform
            guard let path else {
                drawFreeform(&ctx, freeform, t)
                drawMarquee(&ctx, marquee)
                return
            }
            let v = path.applying(t)
            // outline (open subpaths too), with a dark under-stroke so it reads on any photo
            let outline = Path(v.cgPath)
            ctx.stroke(outline, with: .color(.black.opacity(0.35)), lineWidth: 2)
            ctx.stroke(outline, with: .color(Self.blue), lineWidth: 1)
            // the hovered segment, thicker (Path/Direct Selection and the Pen's auto add)
            if case .segment(let s, let i, _)? = hoverHit, v.subpaths.indices.contains(s), i < PathEditing.segmentCount(v.subpaths[s]) {
                let b = PathEditing.segment(v.subpaths[s], i)
                var p = Path(); p.move(to: b.p0); p.addCurve(to: b.p3, control1: b.p1, control2: b.p2)
                ctx.stroke(p, with: .color(Self.blue), lineWidth: 2)
            }
            // rubber band: the Pen's next segment
            if tool == .pen, rubber, let d = drawing, v.subpaths.indices.contains(d), let last = v.subpaths[d].nodes.last, let h = hover {
                let hp = h.applying(t)
                var p = Path(); p.move(to: last.anchor); p.addCurve(to: hp, control1: last.outHandle, control2: hp)
                ctx.stroke(p, with: .color(Self.blue.opacity(0.8)), style: StrokeStyle(lineWidth: 1))
            }
            if tool == .pathSelection {
                // whole components: every anchor filled
                for s in selSubs where v.subpaths.indices.contains(s) {
                    for n in v.subpaths[s].nodes { anchor(&ctx, n.anchor, filled: true) }
                }
            } else {
                // anchors of the components being worked on, handles of the selected anchors and
                // the ones next to them (as Photoshop shows them)
                let active = Set(selAnchors.map(\.subpath)).union(selSubs).union(drawing.map { [$0] } ?? [])
                // (anchor, handle) pairs to draw
                var handles: [(CGPoint, CGPoint)] = []
                func add(_ r: PathAnchorRef, inH: Bool, outH: Bool) {
                    guard PathEditing.isValid(r, in: v) else { return }
                    let n = v.subpaths[r.subpath].nodes[r.node]
                    if inH, n.inHandle != n.anchor { handles.append((n.anchor, n.inHandle)) }
                    if outH, n.outHandle != n.anchor { handles.append((n.anchor, n.outHandle)) }
                }
                for r in selAnchors where PathEditing.isValid(r, in: v) {
                    let s = v.subpaths[r.subpath], n = s.nodes.count
                    add(r, inH: true, outH: true)
                    if r.node > 0 || s.closed { add(PathAnchorRef(r.subpath, (r.node - 1 + n) % n), inH: false, outH: true) }
                    if r.node < n - 1 || s.closed { add(PathAnchorRef(r.subpath, (r.node + 1) % n), inH: true, outH: false) }
                }
                if let d = drawing, v.subpaths.indices.contains(d), !v.subpaths[d].nodes.isEmpty {
                    add(PathAnchorRef(d, v.subpaths[d].nodes.count - 1), inH: true, outH: true)
                }
                for (a, h) in handles { handle(&ctx, a, h) }
                let showAll = tool != .pen || active.isEmpty
                for (si, s) in v.subpaths.enumerated() where showAll || active.contains(si) {
                    for (ni, n) in s.nodes.enumerated() {
                        anchor(&ctx, n.anchor, filled: selAnchors.contains(PathAnchorRef(si, ni)))
                    }
                }
                // the Pen over the first anchor: close hint ring
                if tool == .pen, let d = drawing, case .anchor(let r)? = hoverHit, r == PathAnchorRef(d, 0),
                   v.subpaths.indices.contains(d), let first = v.subpaths[d].nodes.first {
                    ctx.stroke(Path(ellipseIn: CGRect(x: first.anchor.x - 7, y: first.anchor.y - 7, width: 14, height: 14)),
                               with: .color(Self.blue), lineWidth: 1)
                }
            }
            drawFreeform(&ctx, freeform, t)
            drawMarquee(&ctx, marquee)
        }
        .allowsHitTesting(false)
    }

    private func anchor(_ ctx: inout GraphicsContext, _ p: CGPoint, filled: Bool) {
        let s = Self.anchorSize
        let r = CGRect(x: (p.x - s / 2).rounded() + 0.5, y: (p.y - s / 2).rounded() + 0.5, width: s - 1, height: s - 1)
        ctx.fill(Path(r), with: .color(filled ? Self.blue : .white))
        ctx.stroke(Path(r), with: .color(filled ? .white.opacity(0.9) : Self.blue), lineWidth: 1)
    }

    private func handle(_ ctx: inout GraphicsContext, _ a: CGPoint, _ h: CGPoint) {
        var line = Path(); line.move(to: a); line.addLine(to: h)
        ctx.stroke(line, with: .color(Self.blue), lineWidth: 1)
        let r = CGRect(x: h.x - 3, y: h.y - 3, width: 6, height: 6)
        ctx.fill(Path(ellipseIn: r), with: .color(Self.blue))
        ctx.stroke(Path(ellipseIn: r), with: .color(.white.opacity(0.9)), lineWidth: 0.75)
    }

    private func drawFreeform(_ ctx: inout GraphicsContext, _ pts: [CGPoint], _ t: CGAffineTransform) {
        guard pts.count > 1 else { return }
        var p = Path()
        p.addLines(pts.map { $0.applying(t) })
        ctx.stroke(p, with: .color(Self.blue), lineWidth: 1)
    }

    private func drawMarquee(_ ctx: inout GraphicsContext, _ r: CGRect?) {
        guard let r, r.width > 0 || r.height > 0 else { return }
        let box = Path(r.integral.insetBy(dx: 0.5, dy: 0.5))
        ctx.stroke(box, with: .color(.white), lineWidth: 1)
        ctx.stroke(box, with: .color(.black), style: StrokeStyle(lineWidth: 1, dash: [4, 4]))
    }
}
