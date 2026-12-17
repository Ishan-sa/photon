import CoreGraphics
import Foundation

// Turning point lists into Bézier paths: Schneider's curve fitting (Freeform Pen, Make Work Path),
// Douglas–Peucker simplification, and marching-squares contours of a grey bitmap (a selection's
// outline).

/// Philip J. Schneider's "An Algorithm for Automatically Fitting Digitized Curves" (Graphics Gems, 1990).
public enum CurveFitting {

    /// Cubic segments through `points`, no point further than `error` from the curve (same units).
    public static func fit(_ points: [CGPoint], error: CGFloat) -> [Bezier] {
        let pts = dedupe(points)
        guard pts.count >= 2 else { return [] }
        let t1 = (pts[1] - pts[0]).normalised, t2 = (pts[pts.count - 2] - pts[pts.count - 1]).normalised
        var out: [Bezier] = []
        fitCubic(pts, 0, pts.count - 1, t1, t2, max(error, 0.01), &out)
        return out
    }

    /// Fits `points` and returns them as path nodes: corners at the ends, smooth where the fitted
    /// segments meet. `closed` joins the last segment back to the first anchor.
    public static func nodes(_ points: [CGPoint], error: CGFloat, closed: Bool) -> [PathNode] {
        var pts = dedupe(points)
        if closed, pts.count > 2, pts.first!.distance(to: pts.last!) > 1e-6 { pts.append(pts[0]) }
        let segs = fit(pts, error: error)
        guard let first = segs.first else { return pts.first.map { [PathNode($0)] } ?? [] }
        var nodes = [PathNode(first.p0, out: first.p1)]
        for i in 1..<segs.count {
            nodes.append(PathNode(segs[i].p0, in: segs[i - 1].p2, out: segs[i].p1, kind: .smooth))
        }
        let last = segs[segs.count - 1]
        if closed {
            nodes[0].inHandle = last.p2
        } else {
            nodes.append(PathNode(last.p3, in: last.p2))
        }
        return nodes
    }

    /// One cubic from `pts[0]` to `pts.last` leaving along `t1` and arriving along `t2` (unit
    /// vectors pointing into the curve), least-squares on chord-length parameters.
    public static func fitOne(_ pts: [CGPoint], _ t1: CGPoint, _ t2: CGPoint) -> Bezier {
        guard pts.count > 2 else {
            let a = pts.first ?? .zero, b = pts.last ?? .zero
            let d = a.distance(to: b) / 3
            return Bezier(a, a + t1 * d, b + t2 * d, b)
        }
        var u = chordParams(pts, 0, pts.count - 1)
        var b = generate(pts, 0, pts.count - 1, u, t1, t2)
        for _ in 0..<12 {
            u = reparameterize(pts, 0, pts.count - 1, u, b)
            b = generate(pts, 0, pts.count - 1, u, t1, t2)
        }
        return b
    }

    static func dedupe(_ p: [CGPoint]) -> [CGPoint] {
        var out: [CGPoint] = []
        for q in p where out.last.map({ $0.distance(to: q) > 1e-6 }) ?? true { out.append(q) }
        return out
    }

    private static func fitCubic(_ d: [CGPoint], _ first: Int, _ last: Int, _ t1: CGPoint, _ t2: CGPoint,
                                 _ error: CGFloat, _ out: inout [Bezier]) {
        let n = last - first + 1
        if n == 2 {
            let dist = d[first].distance(to: d[last]) / 3
            out.append(Bezier(d[first], d[first] + t1 * dist, d[last] + t2 * dist, d[last]))
            return
        }
        var u = chordParams(d, first, last)
        var bez = generate(d, first, last, u, t1, t2)
        var (maxErr, split) = maxError(d, first, last, bez, u)
        if maxErr < error { out.append(bez); return }
        if maxErr < error * 4 {
            for _ in 0..<20 {
                u = reparameterize(d, first, last, u, bez)
                bez = generate(d, first, last, u, t1, t2)
                (maxErr, split) = maxError(d, first, last, bez, u)
                if maxErr < error { out.append(bez); return }
            }
        }
        split = min(max(split, first + 1), last - 1)
        var tc = (d[split - 1] - d[split + 1]).normalised
        if tc.length < 1e-9 { tc = CGPoint(x: -(d[split] - d[split - 1]).normalised.y, y: (d[split] - d[split - 1]).normalised.x) }
        fitCubic(d, first, split, t1, tc, error, &out)
        fitCubic(d, split, last, tc * -1, t2, error, &out)
    }

    private static func chordParams(_ d: [CGPoint], _ first: Int, _ last: Int) -> [CGFloat] {
        var u: [CGFloat] = [0]
        for i in (first + 1)...last { u.append(u.last! + d[i].distance(to: d[i - 1])) }
        let total = u.last!
        return total > 0 ? u.map { $0 / total } : u.indices.map { CGFloat($0) / CGFloat(max(u.count - 1, 1)) }
    }

    private static func generate(_ d: [CGPoint], _ first: Int, _ last: Int, _ u: [CGFloat], _ t1: CGPoint, _ t2: CGPoint) -> Bezier {
        let p0 = d[first], p3 = d[last]
        var c00: CGFloat = 0, c01: CGFloat = 0, c11: CGFloat = 0, x0: CGFloat = 0, x1: CGFloat = 0
        for (i, t) in u.enumerated() {
            let s = 1 - t
            let b0 = s * s * s, b1 = 3 * t * s * s, b2 = 3 * t * t * s, b3 = t * t * t
            let a1 = t1 * b1, a2 = t2 * b2
            c00 += a1.dot(a1); c01 += a1.dot(a2); c11 += a2.dot(a2)
            let tmp = d[first + i] - (p0 * (b0 + b1) + p3 * (b2 + b3))
            x0 += a1.dot(tmp); x1 += a2.dot(tmp)
        }
        let det = c00 * c11 - c01 * c01
        var alpha1: CGFloat = 0, alpha2: CGFloat = 0
        if abs(det) > 1e-12 {
            alpha1 = (x0 * c11 - c01 * x1) / det
            alpha2 = (c00 * x1 - x0 * c01) / det
        }
        let segLen = p0.distance(to: p3), eps = 1e-6 * segLen
        if alpha1 < eps || alpha2 < eps {
            // Wu/Barsky heuristic when the least-squares answer is degenerate
            let dist = segLen / 3
            return Bezier(p0, p0 + t1 * dist, p3 + t2 * dist, p3)
        }
        return Bezier(p0, p0 + t1 * alpha1, p3 + t2 * alpha2, p3)
    }

    private static func reparameterize(_ d: [CGPoint], _ first: Int, _ last: Int, _ u: [CGFloat], _ b: Bezier) -> [CGFloat] {
        u.enumerated().map { i, t in
            // one Newton–Raphson step on |B(t) − P|²
            let p = d[first + i]
            let q = b.point(at: t) - p
            let q1 = b.tangent(at: t)
            let s = 1 - t
            let q2 = (b.p2 - b.p1 * 2 + b.p0) * (6 * s) + (b.p3 - b.p2 * 2 + b.p1) * (6 * t)
            let den = q1.dot(q1) + q.dot(q2)
            guard abs(den) > 1e-12 else { return t }
            return min(max(t - q.dot(q1) / den, 0), 1)
        }
    }

    private static func maxError(_ d: [CGPoint], _ first: Int, _ last: Int, _ b: Bezier, _ u: [CGFloat]) -> (CGFloat, Int) {
        var m: CGFloat = 0, at = (last - first + 1) / 2 + first
        for i in (first + 1)..<last {
            let e = b.point(at: u[i - first]).distance(to: d[i])
            if e > m { m = e; at = i }
        }
        return (m, at)
    }

    // MARK: Simplifying

    /// Ramer–Douglas–Peucker: drops points closer than `tolerance` to the line between kept ones.
    public static func simplify(_ p: [CGPoint], tolerance: CGFloat) -> [CGPoint] {
        guard p.count > 2 else { return p }
        var keep = [Bool](repeating: false, count: p.count)
        keep[0] = true; keep[p.count - 1] = true
        var stack = [(0, p.count - 1)]
        while let (a, b) = stack.popLast() {
            guard b > a + 1 else { continue }
            let ab = p[b] - p[a], l = ab.length
            var far: CGFloat = -1, at = a
            for i in (a + 1)..<b {
                let ap = p[i] - p[a]
                let dist = l > 1e-12 ? abs(ab.x * ap.y - ab.y * ap.x) / l : ap.length
                if dist > far { far = dist; at = i }
            }
            if far > tolerance { keep[at] = true; stack.append((a, at)); stack.append((at, b)) }
        }
        return p.indices.filter { keep[$0] }.map { p[$0] }
    }

    // MARK: Contours

    /// The outlines where a grey bitmap (row 0 at the top, `w`×`h`, 0…255) crosses `level`, as
    /// closed loops in pixel units (pixel centres at +0.5). Outside the bitmap counts as 0.
    public static func contours(_ grey: [UInt8], w: Int, h: Int, level: UInt8 = 128) -> [[CGPoint]] {
        guard w > 0, h > 0, grey.count >= w * h else { return [] }
        // padded sample grid: sample (i, j) for i in 0...w+1 is pixel (i-1, j-1)
        let W = w + 2, H = h + 2
        func v(_ i: Int, _ j: Int) -> CGFloat {
            guard i >= 1, j >= 1, i <= w, j <= h else { return 0 }
            return CGFloat(grey[(j - 1) * w + (i - 1)])
        }
        let lv = CGFloat(level) - 0.5
        func inside(_ i: Int, _ j: Int) -> Bool { v(i, j) > lv }
        // Edge ids: horizontal edge between samples (i,j)-(i+1,j) = 2*(j*W+i); vertical (i,j)-(i,j+1) = 2*(j*W+i)+1
        func hEdge(_ i: Int, _ j: Int) -> Int { 2 * (j * W + i) }
        func vEdge(_ i: Int, _ j: Int) -> Int { 2 * (j * W + i) + 1 }
        func point(_ e: Int) -> CGPoint {
            let k = e / 2, i = k % W, j = k / W
            let (i2, j2) = e % 2 == 0 ? (i + 1, j) : (i, j + 1)
            let a = v(i, j), b = v(i2, j2)
            let t = abs(b - a) > 1e-9 ? min(max((lv - a) / (b - a), 0), 1) : 0.5
            // sample (i, j) sits at pixel centre (i - 1 + 0.5, j - 1 + 0.5)
            return CGPoint(x: CGFloat(i) - 0.5 + CGFloat(i2 - i) * t, y: CGFloat(j) - 0.5 + CGFloat(j2 - j) * t)
        }
        // Directed segments, inside on the left as we walk (so loops come out consistently wound).
        var next: [Int: Int] = [:]
        for j in 0..<(H - 1) {
            for i in 0..<(W - 1) {
                let tl = inside(i, j), tr = inside(i + 1, j), br = inside(i + 1, j + 1), bl = inside(i, j + 1)
                let c = (tl ? 8 : 0) | (tr ? 4 : 0) | (br ? 2 : 0) | (bl ? 1 : 0)
                if c == 0 || c == 15 { continue }
                let top = hEdge(i, j), right = vEdge(i + 1, j), bottom = hEdge(i, j + 1), left = vEdge(i, j)
                var segs: [(Int, Int)] = []
                switch c {
                case 1: segs = [(left, bottom)]
                case 2: segs = [(bottom, right)]
                case 3: segs = [(left, right)]
                case 4: segs = [(right, top)]
                case 6: segs = [(bottom, top)]
                case 7: segs = [(left, top)]
                case 8: segs = [(top, left)]
                case 9: segs = [(top, bottom)]
                case 11: segs = [(top, right)]
                case 12: segs = [(right, left)]
                case 13: segs = [(right, bottom)]
                case 14: segs = [(bottom, left)]
                case 5, 10:
                    let centre = (v(i, j) + v(i + 1, j) + v(i + 1, j + 1) + v(i, j + 1)) / 4 > lv
                    if c == 5 {   // tr and bl inside
                        segs = centre ? [(left, top), (right, bottom)] : [(left, bottom), (right, top)]
                    } else {      // tl and br inside
                        segs = centre ? [(bottom, left), (top, right)] : [(top, left), (bottom, right)]
                    }
                default: break
                }
                for (a, b) in segs { next[a] = b }
            }
        }
        var loops: [[CGPoint]] = []
        var visited = Set<Int>()
        for start in next.keys.sorted() where !visited.contains(start) {
            var loop: [CGPoint] = []
            var e = start
            while !visited.contains(e), let n = next[e] {
                visited.insert(e)
                loop.append(point(e))
                e = n
            }
            if loop.count > 2 { loops.append(loop) }
        }
        return loops
    }

    /// Signed area (positive = clockwise in y-down coordinates).
    public static func area(_ loop: [CGPoint]) -> CGFloat {
        guard loop.count > 2 else { return 0 }
        var a: CGFloat = 0
        for i in loop.indices {
            let p = loop[i], q = loop[(i + 1) % loop.count]
            a += p.x * q.y - q.x * p.y
        }
        return a / 2
    }

    /// Point in polygon (even–odd).
    public static func polygonContains(_ poly: [CGPoint], _ p: CGPoint) -> Bool {
        var c = false
        var j = poly.count - 1
        for i in poly.indices {
            let a = poly[i], b = poly[j]
            if (a.y > p.y) != (b.y > p.y), p.x < (b.x - a.x) * (p.y - a.y) / (b.y - a.y) + a.x { c.toggle() }
            j = i
        }
        return c
    }

    /// A closed outline as nodes: corners (turns sharper than `cornerAngle`) stay corners and the
    /// runs between them are fitted with smooth curves.
    public static func closedNodes(_ pts: [CGPoint], error: CGFloat, cornerAngle: CGFloat = .pi / 3) -> [PathNode] {
        let n = pts.count
        guard n > 2 else { return pts.map { PathNode($0) } }
        func turn(_ i: Int) -> CGFloat {
            let a = (pts[i] - pts[(i - 1 + n) % n]).normalised, b = (pts[(i + 1) % n] - pts[i]).normalised
            return acos(min(1, max(-1, a.dot(b))))
        }
        let corners = (0..<n).filter { turn($0) > cornerAngle }
        guard let c0 = corners.first else { return nodes(pts, error: error, closed: true) }
        var out: [PathNode] = []
        var lastIn: CGPoint?
        for (k, c) in corners.enumerated() {
            let next = k + 1 < corners.count ? corners[k + 1] : c0 + n
            let piece = (c...next).map { pts[$0 % n] }
            let segs = fit(piece, error: error)
            guard let first = segs.first else { continue }
            var corner = PathNode(first.p0, out: first.p1)
            if let lastIn { corner.inHandle = lastIn }
            out.append(corner)
            for j in 1..<max(1, segs.count) where j < segs.count {
                out.append(PathNode(segs[j].p0, in: segs[j - 1].p2, out: segs[j].p1, kind: .smooth))
            }
            lastIn = segs[segs.count - 1].p2
        }
        if let lastIn, !out.isEmpty { out[0].inHandle = lastIn }
        // straight runs: no handles
        for i in out.indices {
            let j = (i + 1) % out.count
            let b = Bezier(out[i].anchor, out[i].outHandle, out[j].inHandle, out[j].anchor)
            let line = out[j].anchor - out[i].anchor
            func off(_ p: CGPoint) -> CGFloat { let v = p - out[i].anchor; return line.length > 0 ? abs(line.x * v.y - line.y * v.x) / line.length : v.length }
            if off(b.p1) < 0.05, off(b.p2) < 0.05, out[i].kind == .corner || out[i].outHandle == out[i].anchor {
                out[i].outHandle = out[i].anchor; out[j].inHandle = out[j].anchor
            }
        }
        return out
    }

    /// Loops as path components that rebuild the area: outlines add, holes subtract, islands in
    /// holes add again (ordered by nesting depth, so drawing in order gives the same pixels).
    /// `fit` turns each loop into Béziers within that error; 0 keeps them as polygons.
    public static func path(fromLoops loops: [[CGPoint]], fit error: CGFloat, simplify tol: CGFloat, minArea: CGFloat = 2) -> VectorPath {
        let kept = loops.filter { abs(area($0)) >= minArea }
        let depth = kept.map { loop in
            kept.filter { $0 != loop && polygonContains($0, loop[0]) }.count
        }
        var subs: [(Int, VectorPath.Subpath)] = []
        for (i, loop) in kept.enumerated() {
            var pts = simplify(loop + [loop[0]], tolerance: tol)
            if pts.count > 1, pts.first! == pts.last! { pts.removeLast() }
            guard pts.count > 2 else { continue }
            let nodes = error > 0 ? closedNodes(pts, error: error) : pts.map { PathNode($0) }
            guard nodes.count > 1 else { continue }
            subs.append((depth[i], VectorPath.Subpath(nodes: nodes, closed: true, operation: depth[i] % 2 == 0 ? .combine : .subtract)))
        }
        return VectorPath(subpaths: subs.sorted { $0.0 < $1.0 }.map(\.1))
    }
}
