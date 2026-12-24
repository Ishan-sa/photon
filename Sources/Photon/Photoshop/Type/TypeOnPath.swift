import AppKit
import PhotonCore
import SwiftUI

// Type on a path, on the canvas: what a Type tool's click would do on the path that shows, and
// Path Selection / Direct Selection's drags of a type path's marks (start ×, end ○), of the text
// along the path, and across it to the other side. The model is PhotonCore's TypePath.swift.

@MainActor enum TypeOnPath {
    // MARK: Starting type on a path

    struct Target {
        /// One component, canvas px.
        var path: VectorPath
        var kind: TextPath.Kind
        /// Where on it the click was (segment + t).
        var param: Double
    }

    /// The path under the pointer that a click with a type tool uses: on its outline the text runs
    /// along it, inside a closed one it fills it. The text layer's own path isn't one.
    static func target(at v: CGPoint, doc: DocumentModel) -> Target? {
        if case .type = doc.pathTarget { return nil }
        guard let p = doc.displayedPath, !p.isEmpty else { return nil }
        let view = p.applying(doc.mapping.viewTransform)
        func component(_ i: Int) -> VectorPath {
            var s = p.subpaths[i]
            s.operation = .combine
            return VectorPath(subpaths: [s])
        }
        if case .segment(let s, let i, let t)? = PathEditing.hitTest(view, at: v, tolerance: PathHits.tolerance, anchors: false) {
            return Target(path: component(s), kind: .onPath, param: Double(i) + Double(t))
        }
        if let i = view.subpaths.indices.last(where: { view.subpaths[$0].closed && PathEditing.contains(view.subpaths[$0], v) }) {
            return Target(path: component(i), kind: .inside, param: 0)
        }
        return nil
    }

    // MARK: The marks

    /// What a path tool's press takes hold of.
    enum Grip { case start, end, text }

    /// The active layer when its text runs along a path.
    static func active(_ doc: DocumentModel) -> (id: UUID, text: TextContent, layout: TypeLayout)? {
        guard let l = doc.activeLayer, case .text(let t) = l.content, t.isOnPath else { return nil }
        return (l.id, t, TypeLayout.cached(t, ppi: doc.document.canvas.ppi))
    }

    static func grip(at v: CGPoint, doc: DocumentModel) -> Grip? {
        guard let (_, t, lay) = active(doc), let m = lay.pathMarks else { return nil }
        let A = t.transform.affine(content: lay.size), map = doc.mapping
        // a mark is taken on the path or on the line up from it, as tall as the letters
        let up = lay.lines.first?.ascent ?? 0
        func near(_ q: (CGPoint, CGFloat)) -> CGFloat {
            let a = map.toView(q.0.applying(A)), b = map.toView(CGPoint(x: q.0.x + sin(q.1) * up, y: q.0.y - cos(q.1) * up).applying(A))
            let d = CGPoint(x: b.x - a.x, y: b.y - a.y), l2 = d.x * d.x + d.y * d.y
            let f = l2 > 0 ? min(max(((v.x - a.x) * d.x + (v.y - a.y) * d.y) / l2, 0), 1) : 0
            return hypot(v.x - a.x - d.x * f, v.y - a.y - d.y * f)
        }
        let s = near(m.start), e = near(m.end)
        if min(s, e) <= 5 { return s <= e ? .start : .end }
        let c = v.applying(map.viewTransform.inverted()).applying(A.inverted())
        return lay.hit(c, slack: 1 / max(map.scale, 1e-6)) ? .text : nil
    }

    private struct Drag {
        var id: UUID
        var base: TextContent
        var size: CGSize
        var grip: Grip
        /// Both marks in one place (all the way round a closed path): the drag's direction picks one.
        var together: Bool
        var ruler: PathRuler
        /// The press: distance along the path, and how far to the letters' side of it.
        var from: CGFloat
        var side: CGFloat
        var began = false
        var flipped = false
    }
    private static var drag: Drag?

    /// Letters' side of the path at a content point, and the distance along it.
    private static func place(_ p: CGPoint, _ r: PathRuler, flipped: Bool) -> (along: CGFloat, side: CGFloat) {
        let d = r.nearest(to: p).distance, q = r.point(at: d)
        let up = (p.x - q.point.x) * sin(q.angle) - (p.y - q.point.y) * cos(q.angle)
        return (d, flipped ? -up : up)
    }

    /// Path Selection / Direct Selection pressed: true when it took a mark or the text.
    static func press(_ e: CanvasEvent, doc: DocumentModel) -> Bool {
        drag = nil
        guard let g = grip(at: e.viewPoint, doc: doc), let (id, t, lay) = active(doc), let tp = t.path, let line = tp.line, let m = lay.pathMarks else { return false }
        let ruler = PathRuler(line)
        let c = e.point.applying(t.transform.affine(content: lay.size).inverted())
        let p = place(c, ruler, flipped: tp.flipped)
        drag = Drag(id: id, base: t, size: lay.size, grip: g, together: line.closed && hypot(m.start.0.x - m.end.0.x, m.start.0.y - m.end.0.y) < 0.5,
                    ruler: ruler, from: p.along, side: p.side)
        return true
    }

    static func move(_ e: CanvasEvent, doc: DocumentModel) {
        guard var d = drag, let tp = d.base.path else { return }
        if !d.began { d.began = true; doc.beginGesture(label: "Move Type on Path") }
        let c = e.point.applying(d.base.transform.affine(content: d.size).inverted())
        let p = place(c, d.ruler, flipped: tp.flipped)
        var by = p.along - d.from
        let L = d.ruler.length
        if d.ruler.closed, L > 0 { by -= (by / L).rounded() * L }
        var t = d.base
        switch d.grip {
        case .text: t.slidePath(by: by)
        case .start, .end:
            let first = d.together ? by >= 0 : (d.grip == .start) != tp.flipped
            t.movePathMark(start: first, to: d.ruler.param(at: p.along))
        }
        // across the path: the text goes to that side
        let clear = 10 / max(doc.mapping.scale * CGFloat(max(abs(t.transform.scaleX), 1e-6)), 1e-6)
        d.flipped = p.side < min(d.side, 0) - clear
        if d.flipped { t.path?.flipped.toggle() }
        drag = d
        doc.live { x in x.update(d.id) { $0.content = .text(t) } }
    }

    static func release(_ doc: DocumentModel) {
        if let d = drag, d.began { doc.endGesture(label: d.flipped ? "Flip Type on Path" : "Move Type on Path") }
        drag = nil
    }
}

/// A type path on the canvas: its outline (the Type tools), the start mark (×) and the end mark
/// (○, with a + in it when the text doesn't fit).
struct TypePathMarks: View {
    let doc: DocumentModel
    let mapping: CanvasMapping
    /// The outline too: the path tools draw their own.
    var outline = false

    var body: some View {
        let _ = doc.followLive()
        let _ = doc.revision
        let path = outline ? doc.displayedPath : nil
        let on = TypeOnPath.active(doc)
        Canvas { ctx, _ in
            if let path {
                let p = Path(path.applying(mapping.viewTransform).cgPath)
                ctx.stroke(p, with: .color(.black.opacity(0.35)), lineWidth: 2)
                ctx.stroke(p, with: .color(PathOverlay.blue), lineWidth: 1)
            }
            guard let (_, t, lay) = on, let m = lay.pathMarks else { return }
            let A = t.transform.affine(content: lay.size)
            let s = mapping.toView(m.start.0.applying(A)), e = mapping.toView(m.end.0.applying(A)), r: CGFloat = 4
            var x = Path()
            x.move(to: CGPoint(x: s.x - r, y: s.y - r)); x.addLine(to: CGPoint(x: s.x + r, y: s.y + r))
            x.move(to: CGPoint(x: s.x - r, y: s.y + r)); x.addLine(to: CGPoint(x: s.x + r, y: s.y - r))
            ctx.stroke(x, with: .color(.white), lineWidth: 3.5)
            ctx.stroke(x, with: .color(.black), lineWidth: 1.5)
            let o = Path(ellipseIn: CGRect(x: e.x - r, y: e.y - r, width: 2 * r, height: 2 * r))
            ctx.stroke(o, with: .color(.white), lineWidth: 3.5)
            if lay.overflows { ctx.fill(o, with: .color(.white)) }
            ctx.stroke(o, with: .color(.black), lineWidth: 1.5)
            if lay.overflows {
                var plus = Path()
                plus.move(to: CGPoint(x: e.x - 2.5, y: e.y)); plus.addLine(to: CGPoint(x: e.x + 2.5, y: e.y))
                plus.move(to: CGPoint(x: e.x, y: e.y - 2.5)); plus.addLine(to: CGPoint(x: e.x, y: e.y + 2.5))
                ctx.stroke(plus, with: .color(.red), lineWidth: 1.2)
            }
        }
        .allowsHitTesting(false)
    }
}
