import CoreGraphics
import Foundation

// Path maths for the Pen tools, Path/Direct Selection and the Paths panel: Bézier segments,
// hit testing, inserting/deleting/converting anchors, moving anchors, handles and subpaths.
// Everything works in whatever units the path is in (canvas px, or view points for hit tests).

/// One anchor of a `VectorPath`.
public struct PathAnchorRef: Hashable, Sendable, Comparable {
    public var subpath: Int
    public var node: Int
    public init(_ subpath: Int, _ node: Int) { self.subpath = subpath; self.node = node }
    public static func < (a: PathAnchorRef, b: PathAnchorRef) -> Bool {
        a.subpath != b.subpath ? a.subpath < b.subpath : a.node < b.node
    }
}

/// What's under the pointer on a path.
public enum PathHit: Equatable, Sendable {
    case anchor(PathAnchorRef)
    /// A Bézier handle of an anchor (`out`: towards the next anchor).
    case handle(PathAnchorRef, out: Bool)
    /// Segment `index` joins node `index` to the next one (the closing segment of a closed subpath
    /// is the last); `t` is where on the curve.
    case segment(subpath: Int, index: Int, t: CGFloat)
    /// Inside a closed subpath.
    case fill(subpath: Int)

    public var subpath: Int {
        switch self {
        case .anchor(let r), .handle(let r, _): r.subpath
        case .segment(let s, _, _), .fill(let s): s
        }
    }
}

/// A cubic Bézier segment.
public struct Bezier: Equatable, Sendable {
    public var p0, p1, p2, p3: CGPoint
    public init(_ p0: CGPoint, _ p1: CGPoint, _ p2: CGPoint, _ p3: CGPoint) { self.p0 = p0; self.p1 = p1; self.p2 = p2; self.p3 = p3 }

    public var isStraight: Bool { p1 == p0 && p2 == p3 }

    public func point(at t: CGFloat) -> CGPoint {
        let u = 1 - t
        let a = u * u * u, b = 3 * u * u * t, c = 3 * u * t * t, d = t * t * t
        return CGPoint(x: a * p0.x + b * p1.x + c * p2.x + d * p3.x, y: a * p0.y + b * p1.y + c * p2.y + d * p3.y)
    }

    /// First derivative.
    public func tangent(at t: CGFloat) -> CGPoint {
        let u = 1 - t
        let a = 3 * u * u, b = 6 * u * t, c = 3 * t * t
        return CGPoint(x: a * (p1.x - p0.x) + b * (p2.x - p1.x) + c * (p3.x - p2.x),
                       y: a * (p1.y - p0.y) + b * (p2.y - p1.y) + c * (p3.y - p2.y))
    }

    /// de Casteljau: the two halves at `t`, which together trace exactly this curve.
    public func split(at t: CGFloat) -> (Bezier, Bezier) {
        func lerp(_ a: CGPoint, _ b: CGPoint) -> CGPoint { CGPoint(x: a.x + (b.x - a.x) * t, y: a.y + (b.y - a.y) * t) }
        let a = lerp(p0, p1), b = lerp(p1, p2), c = lerp(p2, p3)
        let d = lerp(a, b), e = lerp(b, c)
        let m = lerp(d, e)
        return (Bezier(p0, a, d, m), Bezier(m, e, c, p3))
    }

    /// The closest point on the curve: (t, distance). Coarse sampling, then refined.
    public func nearest(to p: CGPoint, samples: Int = 24) -> (t: CGFloat, distance: CGFloat) {
        var best: CGFloat = 0, bestD = CGFloat.infinity
        for i in 0...samples {
            let t = CGFloat(i) / CGFloat(samples)
            let d = point(at: t).distance(to: p)
            if d < bestD { bestD = d; best = t }
        }
        var step = 1 / CGFloat(samples)
        for _ in 0..<12 {
            step /= 2
            for t in [best - step, best + step] where t >= 0 && t <= 1 {
                let d = point(at: t).distance(to: p)
                if d < bestD { bestD = d; best = t }
            }
        }
        return (best, bestD)
    }

    /// Approximate arc length.
    public func length(samples: Int = 32) -> CGFloat {
        if isStraight { return p0.distance(to: p3) }
        var l: CGFloat = 0, prev = p0
        for i in 1...samples {
            let q = point(at: CGFloat(i) / CGFloat(samples))
            l += prev.distance(to: q); prev = q
        }
        return l
    }

    /// Points along the curve about `spacing` apart (both ends included).
    public func flattened(spacing: CGFloat) -> [CGPoint] {
        let n = max(1, min(4000, Int((length() / max(spacing, 0.01)).rounded(.up))))
        return (0...n).map { point(at: CGFloat($0) / CGFloat(n)) }
    }
}

public enum PathEditing {

    // MARK: Segments

    public static func segmentCount(_ s: VectorPath.Subpath) -> Int {
        s.nodes.count < 2 ? 0 : (s.closed ? s.nodes.count : s.nodes.count - 1)
    }

    public static func segment(_ s: VectorPath.Subpath, _ i: Int) -> Bezier {
        let a = s.nodes[i], b = s.nodes[(i + 1) % s.nodes.count]
        return Bezier(a.anchor, a.outHandle, b.inHandle, b.anchor)
    }

    public static func segments(_ s: VectorPath.Subpath) -> [Bezier] {
        (0..<segmentCount(s)).map { segment(s, $0) }
    }

    /// Points along a subpath about `spacing` apart (closed subpaths end where they start).
    public static func flattened(_ s: VectorPath.Subpath, spacing: CGFloat) -> [CGPoint] {
        guard let first = s.nodes.first else { return [] }
        var out = [first.anchor]
        for b in segments(s) { out += b.flattened(spacing: spacing).dropFirst() }
        return out
    }

    public static func isValid(_ r: PathAnchorRef, in p: VectorPath) -> Bool {
        p.subpaths.indices.contains(r.subpath) && p.subpaths[r.subpath].nodes.indices.contains(r.node)
    }

    public static func node(_ r: PathAnchorRef, in p: VectorPath) -> PathNode? {
        isValid(r, in: p) ? p.subpaths[r.subpath].nodes[r.node] : nil
    }

    /// The anchors of one subpath.
    public static func anchors(of subpath: Int, in p: VectorPath) -> Set<PathAnchorRef> {
        guard p.subpaths.indices.contains(subpath) else { return [] }
        return Set(p.subpaths[subpath].nodes.indices.map { PathAnchorRef(subpath, $0) })
    }

    public static func allAnchors(_ p: VectorPath) -> Set<PathAnchorRef> {
        Set(p.subpaths.indices.flatMap { s in p.subpaths[s].nodes.indices.map { PathAnchorRef(s, $0) } })
    }

    /// True when the node's handles are pulled out.
    public static func hasHandles(_ n: PathNode) -> Bool { n.inHandle != n.anchor || n.outHandle != n.anchor }

    // MARK: Hit testing

    /// What's at `p` (same units as the path): handles of `handlesOf` first, then anchors, then
    /// segments, then (if `fill`) the inside of closed subpaths. Later subpaths win ties, as they
    /// draw on top.
    public static func hitTest(_ path: VectorPath, at p: CGPoint, tolerance: CGFloat,
                               handlesOf: Set<PathAnchorRef> = [], anchors: Bool = true,
                               segments: Bool = true, fill: Bool = false) -> PathHit? {
        var best: (PathHit, CGFloat)?
        func consider(_ h: PathHit, _ d: CGFloat) {
            if d <= tolerance, best == nil || d <= best!.1 { best = (h, d) }
        }
        for r in handlesOf.sorted() {
            guard let n = node(r, in: path) else { continue }
            if n.outHandle != n.anchor { consider(.handle(r, out: true), n.outHandle.distance(to: p)) }
            if n.inHandle != n.anchor { consider(.handle(r, out: false), n.inHandle.distance(to: p)) }
        }
        if let b = best { return b.0 }
        if anchors {
            for (si, s) in path.subpaths.enumerated() {
                for (ni, n) in s.nodes.enumerated() { consider(.anchor(PathAnchorRef(si, ni)), n.anchor.distance(to: p)) }
            }
            if let b = best { return b.0 }
        }
        if segments {
            for (si, s) in path.subpaths.enumerated() {
                for i in 0..<segmentCount(s) {
                    let seg = segment(s, i)
                    // quick reject on the control box
                    let xs = [seg.p0.x, seg.p1.x, seg.p2.x, seg.p3.x], ys = [seg.p0.y, seg.p1.y, seg.p2.y, seg.p3.y]
                    let box = CGRect(x: xs.min()!, y: ys.min()!, width: xs.max()! - xs.min()!, height: ys.max()! - ys.min()!)
                        .insetBy(dx: -tolerance, dy: -tolerance)
                    guard box.contains(p) else { continue }
                    let n = seg.nearest(to: p)
                    consider(.segment(subpath: si, index: i, t: n.t), n.distance)
                }
            }
            if let b = best { return b.0 }
        }
        if fill {
            for si in path.subpaths.indices.reversed() where contains(path.subpaths[si], p) { return .fill(subpath: si) }
        }
        return nil
    }

    /// Inside a subpath (closed or not, as Photoshop fills open paths too), non-zero winding.
    public static func contains(_ s: VectorPath.Subpath, _ p: CGPoint) -> Bool {
        guard s.nodes.count > 2 else { return false }
        var c = s; c.closed = true
        return VectorPath(subpaths: [c]).cgPath.contains(p)
    }

    /// The subpaths with an anchor in `rect` or whose outline crosses it.
    public static func subpaths(in rect: CGRect, of path: VectorPath) -> Set<Int> {
        var out = Set<Int>()
        for (si, s) in path.subpaths.enumerated() {
            if s.nodes.contains(where: { rect.contains($0.anchor) }) { out.insert(si); continue }
            if flattened(s, spacing: max(1, min(rect.width, rect.height) / 4)).contains(where: rect.contains) { out.insert(si) }
        }
        return out
    }

    public static func anchors(in rect: CGRect, of path: VectorPath) -> Set<PathAnchorRef> {
        Set(allAnchors(path).filter { rect.contains(path.subpaths[$0.subpath].nodes[$0.node].anchor) })
    }

    // MARK: Adding and removing anchors

    /// Adds an anchor on segment `index` of `subpath` at `t`, splitting the curve with de Casteljau,
    /// so the outline doesn't change. Returns the new anchor.
    @discardableResult
    public static func insertAnchor(_ path: inout VectorPath, subpath si: Int, segment i: Int, t: CGFloat) -> PathAnchorRef? {
        guard path.subpaths.indices.contains(si) else { return nil }
        var s = path.subpaths[si]
        guard i >= 0, i < segmentCount(s) else { return nil }
        let t = min(max(t, 0.001), 0.999)
        let seg = segment(s, i)
        let j = (i + 1) % s.nodes.count
        var node: PathNode
        if seg.isStraight {
            node = PathNode(seg.point(at: t))
        } else {
            let (l, r) = seg.split(at: t)
            s.nodes[i].outHandle = l.p1
            s.nodes[j].inHandle = r.p2
            node = PathNode(l.p3, in: l.p2, out: r.p1, kind: .smooth)
        }
        let at = i + 1
        s.nodes.insert(node, at: at)
        path.subpaths[si] = s
        return PathAnchorRef(si, at)
    }

    /// Photoshop's Delete Anchor Point: the neighbours join with one segment that follows the old
    /// outline as closely as it can (their handle directions kept). An endpoint just goes; a
    /// subpath left with no anchors is removed.
    public static func deleteAnchor(_ path: inout VectorPath, _ r: PathAnchorRef) {
        guard isValid(r, in: path) else { return }
        var s = path.subpaths[r.subpath]
        let n = s.nodes.count
        if n <= 1 { path.subpaths.remove(at: r.subpath); return }
        let isEnd = !s.closed && (r.node == 0 || r.node == n - 1)
        if isEnd || n == 2 {
            s.nodes.remove(at: r.node)
            if s.nodes.count < 2 { s.closed = false }
            path.subpaths[r.subpath] = s
            return
        }
        let pi = (r.node - 1 + n) % n, ni = (r.node + 1) % n
        let a = s.nodes[pi], x = s.nodes[r.node], b = s.nodes[ni]
        let s1 = Bezier(a.anchor, a.outHandle, x.inHandle, x.anchor), s2 = Bezier(x.anchor, x.outHandle, b.inHandle, b.anchor)
        if s1.isStraight && s2.isStraight {
            // straight neighbours stay a straight line
        } else {
            let pts = s1.flattened(spacing: max(s1.length() / 24, 0.01)) + s2.flattened(spacing: max(s2.length() / 24, 0.01)).dropFirst()
            var t1 = a.outHandle - a.anchor, t2 = b.inHandle - b.anchor
            if t1.length < 1e-9 { t1 = (x.inHandle != a.anchor ? x.inHandle : x.anchor) - a.anchor }
            if t2.length < 1e-9 { t2 = (x.outHandle != b.anchor ? x.outHandle : x.anchor) - b.anchor }
            let fit = CurveFitting.fitOne(Array(pts), t1.normalised, t2.normalised)
            s.nodes[pi].outHandle = fit.p1
            s.nodes[ni].inHandle = fit.p2
        }
        s.nodes.remove(at: r.node)
        path.subpaths[r.subpath] = s
    }

    /// Delete with Direct Selection: the anchors go with the segments that touch them, so paths
    /// break open where they were (pieces of one anchor are dropped).
    public static func removeAnchorsAndSegments(_ path: inout VectorPath, _ refs: Set<PathAnchorRef>) {
        var out: [VectorPath.Subpath] = []
        for (si, s) in path.subpaths.enumerated() {
            let gone = Set(refs.filter { $0.subpath == si }.map(\.node))
            if gone.isEmpty { out.append(s); continue }
            let n = s.nodes.count
            var order = Array(0..<n)
            if s.closed, let g = gone.min() { order = Array(order[(g + 1)...] + order[...g]) }   // start after a removed one
            var run: [PathNode] = []
            func flush() {
                if run.count > 1 {
                    var piece = VectorPath.Subpath(nodes: run, closed: false, operation: s.operation)
                    piece.nodes[0].inHandle = piece.nodes[0].anchor
                    piece.nodes[piece.nodes.count - 1].outHandle = piece.nodes[piece.nodes.count - 1].anchor
                    out.append(piece)
                }
                run = []
            }
            for i in order {
                if gone.contains(i) { flush() } else { run.append(s.nodes[i]) }
            }
            flush()
        }
        path.subpaths = out
    }

    // MARK: Converting anchors

    /// Convert Point on a smooth anchor: handles pulled in (a corner).
    public static func makeCorner(_ path: inout VectorPath, _ r: PathAnchorRef) {
        guard isValid(r, in: path) else { return }
        path.subpaths[r.subpath].nodes[r.node].inHandle = path.subpaths[r.subpath].nodes[r.node].anchor
        path.subpaths[r.subpath].nodes[r.node].outHandle = path.subpaths[r.subpath].nodes[r.node].anchor
        path.subpaths[r.subpath].nodes[r.node].kind = .corner
    }

    /// Convert Point on a corner: symmetric handles along the line between the neighbours, a third
    /// of the way to each (the curve runs smoothly through the anchor).
    public static func makeSmooth(_ path: inout VectorPath, _ r: PathAnchorRef) {
        guard isValid(r, in: path) else { return }
        let s = path.subpaths[r.subpath]
        let n = s.nodes.count, a = s.nodes[r.node].anchor
        let prev: CGPoint? = r.node > 0 ? s.nodes[r.node - 1].anchor : (s.closed && n > 1 ? s.nodes[n - 1].anchor : nil)
        let next: CGPoint? = r.node < n - 1 ? s.nodes[r.node + 1].anchor : (s.closed && n > 1 ? s.nodes[0].anchor : nil)
        var dir: CGPoint
        switch (prev, next) {
        case (let p?, let q?): dir = q - p
        case (let p?, nil): dir = a - p
        case (nil, let q?): dir = q - a
        default: return
        }
        if dir.length < 1e-9 { dir = CGPoint(x: 1, y: 0) }
        let u = dir.normalised
        let li = prev.map { a.distance(to: $0) / 3 } ?? 0, lo = next.map { a.distance(to: $0) / 3 } ?? 0
        var node = s.nodes[r.node]
        node.inHandle = a - u * (li > 0 ? li : lo)
        node.outHandle = a + u * (lo > 0 ? lo : li)
        node.kind = .smooth
        path.subpaths[r.subpath].nodes[r.node] = node
    }

    /// How a dragged handle treats the other one.
    public enum HandleMode: Sendable {
        /// Pen click-drag: the other handle mirrors this one exactly.
        case symmetric
        /// Smooth anchor: the other handle turns to stay in line, keeping its length.
        case keepAngle
        /// Corner / ⌥: only this handle moves.
        case independent
    }

    /// Moves one handle of an anchor to `p`.
    public static func setHandle(_ path: inout VectorPath, _ r: PathAnchorRef, out: Bool, to p: CGPoint, mode: HandleMode) {
        guard isValid(r, in: path) else { return }
        var n = path.subpaths[r.subpath].nodes[r.node]
        if out { n.outHandle = p } else { n.inHandle = p }
        let other = out ? n.inHandle : n.outHandle
        let v = p - n.anchor
        switch mode {
        case .symmetric:
            let q = n.anchor - v
            if out { n.inHandle = q } else { n.outHandle = q }
            n.kind = .smooth
        case .keepAngle:
            let len = other.distance(to: n.anchor)
            if v.length > 1e-9, len > 1e-9 {
                let q = n.anchor - v.normalised * len
                if out { n.inHandle = q } else { n.outHandle = q }
            }
        case .independent:
            n.kind = .corner
        }
        path.subpaths[r.subpath].nodes[r.node] = n
    }

    // MARK: Moving

    /// Moves anchors (their handles with them).
    public static func moveAnchors(_ path: inout VectorPath, _ refs: Set<PathAnchorRef>, by d: CGPoint) {
        for r in refs where isValid(r, in: path) {
            var n = path.subpaths[r.subpath].nodes[r.node]
            n.anchor = n.anchor + d; n.inHandle = n.inHandle + d; n.outHandle = n.outHandle + d
            path.subpaths[r.subpath].nodes[r.node] = n
        }
    }

    public static func moveSubpaths(_ path: inout VectorPath, _ subpaths: Set<Int>, by d: CGPoint) {
        for si in subpaths where path.subpaths.indices.contains(si) {
            path.subpaths[si].nodes = path.subpaths[si].nodes.map { $0.applying(CGAffineTransform(translationX: d.x, y: d.y)) }
        }
    }

    /// Direct Selection dragging a curved segment: its two handles move so the point at `t` follows
    /// the pointer by `d` (smooth neighbours keep their other handle in line).
    public static func dragSegment(_ path: inout VectorPath, subpath si: Int, segment i: Int, t: CGFloat, by d: CGPoint) {
        guard path.subpaths.indices.contains(si), i < segmentCount(path.subpaths[si]) else { return }
        let s = path.subpaths[si]
        let j = (i + 1) % s.nodes.count
        let t = min(max(t, 0.1), 0.9)
        // B moves by 3(1-t)²t·a + 3(1-t)t²·b; split the move between the handles by their pull at t
        let wa = 3 * (1 - t) * (1 - t) * t, wb = 3 * (1 - t) * t * t
        let k = 1 / (wa * wa + wb * wb)
        let da = d * (wa * k), db = d * (wb * k)
        let a = PathAnchorRef(si, i), b = PathAnchorRef(si, j)
        let na = s.nodes[i], nb = s.nodes[j]
        setHandle(&path, a, out: true, to: na.outHandle + da, mode: na.kind == .smooth ? .keepAngle : .independent)
        setHandle(&path, b, out: false, to: nb.inHandle + db, mode: nb.kind == .smooth ? .keepAngle : .independent)
        if na.kind == .corner { path.subpaths[si].nodes[i].kind = .corner }
        if nb.kind == .corner { path.subpaths[si].nodes[j].kind = .corner }
    }

    /// Reverses a subpath's direction (to continue drawing from its first anchor).
    public static func reverse(_ s: VectorPath.Subpath) -> VectorPath.Subpath {
        var r = s
        r.nodes = s.nodes.reversed().map { n in
            var m = n; m.inHandle = n.outHandle; m.outHandle = n.inHandle; return m
        }
        return r
    }

    /// `to` snapped to the nearest 45° direction from `from` (⇧ with the Pen and handles).
    public static func constrain45(from: CGPoint, to: CGPoint) -> CGPoint {
        let d = to - from
        let a = (atan2(d.y, d.x) / (.pi / 4)).rounded() * (.pi / 4)
        let r = d.length * cos(atan2(d.y, d.x) - a)
        return CGPoint(x: from.x + cos(a) * r, y: from.y + sin(a) * r)
    }
}

// MARK: - Small vector helpers

extension CGPoint {
    static func + (a: CGPoint, b: CGPoint) -> CGPoint { CGPoint(x: a.x + b.x, y: a.y + b.y) }
    static func - (a: CGPoint, b: CGPoint) -> CGPoint { CGPoint(x: a.x - b.x, y: a.y - b.y) }
    static func * (a: CGPoint, k: CGFloat) -> CGPoint { CGPoint(x: a.x * k, y: a.y * k) }
    var length: CGFloat { (x * x + y * y).squareRoot() }
    var normalised: CGPoint { let l = length; return l > 1e-12 ? CGPoint(x: x / l, y: y / l) : .zero }
    func dot(_ o: CGPoint) -> CGFloat { x * o.x + y * o.y }
    func distance(to o: CGPoint) -> CGFloat { (self - o).length }
}
