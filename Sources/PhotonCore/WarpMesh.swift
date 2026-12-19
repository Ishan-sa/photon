import CoreGraphics
import Foundation

// Split Warp (owner: track 3): Photoshop 2020+'s warp grid. A warp is a grid of bicubic Bézier
// patches that share their edges: C columns × R rows of patches, (3C + 1) × (3R + 1) control points.
// Column c covers u ∈ [us[c], us[c + 1]] of the content box (rows likewise in v); the default warp
// is one patch (WarpPatch). Splitting a patch subdivides it exactly (de Casteljau), so a split never
// changes the shape until a point is moved; removing a split joins two patches back (exact for a
// split nothing has moved since).

public struct WarpMesh: Equatable, Hashable, Sendable {
    /// Patch boundaries along u and v, 0 … 1 (C + 1 and R + 1 values, increasing).
    public private(set) var us: [Double]
    public private(set) var vs: [Double]
    /// Control points, row by row from the top, (3C + 1) per row.
    public var p: [CGPoint]

    public var columns: Int { us.count - 1 }
    public var rows: Int { vs.count - 1 }
    /// Control points across and down.
    public var width: Int { 3 * columns + 1 }
    public var height: Int { 3 * rows + 1 }

    public init(_ patch: WarpPatch) {
        us = [0, 1]; vs = [0, 1]; p = patch.p
    }

    /// From stored splits and points (nil when they don't fit together).
    public init?(us: [Double], vs: [Double], points: [CGPoint]) {
        guard us.count >= 2, vs.count >= 2, us.first == 0, us.last == 1, vs.first == 0, vs.last == 1,
              zip(us, us.dropFirst()).allSatisfy({ $0 < $1 }), zip(vs, vs.dropFirst()).allSatisfy({ $0 < $1 }),
              points.count == (3 * (us.count - 1) + 1) * (3 * (vs.count - 1) + 1) else { return nil }
        self.us = us; self.vs = vs; p = points
    }

    /// The flat grid split at `columns` and `rows` (interior positions).
    public static func identity(columns cs: [Double] = [], rows rs: [Double] = []) -> WarpMesh {
        var m = WarpMesh(.identity)
        for c in cs.sorted() { m = m.splitting(u: c) }
        for r in rs.sorted() { m = m.splitting(v: r) }
        return m
    }

    /// Photoshop's Grid menu: `n` × `m` equal patches of the flat grid.
    public static func grid(columns n: Int, rows m: Int) -> WarpMesh {
        identity(columns: (1..<max(n, 1)).map { Double($0) / Double(n) }, rows: (1..<max(m, 1)).map { Double($0) / Double(m) })
    }

    public subscript(i: Int, j: Int) -> CGPoint {
        get { p[j * width + i] }
        set { p[j * width + i] = newValue }
    }

    public var isSplit: Bool { columns > 1 || rows > 1 }

    /// The patch in column `c`, row `r` (its own uv 0…1 over its part of the box).
    public func patch(_ c: Int, _ r: Int) -> WarpPatch {
        WarpPatch((0..<16).map { k in self[3 * c + k % 4, 3 * r + k / 4] })
    }

    public var single: WarpPatch? { isSplit ? nil : patch(0, 0) }

    /// Global uv → (column, row, local uv); outside the box the edge patch extends.
    public func locate(_ u: Double, _ v: Double) -> (c: Int, r: Int, lu: Double, lv: Double) {
        func find(_ x: Double, _ b: [Double]) -> Int {
            var i = 0
            while i < b.count - 2 && x >= b[i + 1] { i += 1 }
            return i
        }
        let c = find(u, us), r = find(v, vs)
        return (c, r, (u - us[c]) / (us[c + 1] - us[c]), (v - vs[r]) / (vs[r + 1] - vs[r]))
    }

    public func point(_ u: Double, _ v: Double) -> CGPoint {
        let l = locate(u, v)
        return patch(l.c, l.r).point(l.lu, l.lv)
    }

    /// The point and its partial derivatives in global uv.
    public func eval(_ u: Double, _ v: Double) -> (p: CGPoint, du: CGPoint, dv: CGPoint) {
        let l = locate(u, v)
        let e = patch(l.c, l.r).eval(l.lu, l.lv)
        let su = 1 / (us[l.c + 1] - us[l.c]), sv = 1 / (vs[l.r + 1] - vs[l.r])
        return (e.p, CGPoint(x: e.du.x * su, y: e.du.y * su), CGPoint(x: e.dv.x * sv, y: e.dv.y * sv))
    }

    /// The global (u, v) the mesh maps to `q`: the patch whose solution lies inside its own square
    /// (or nearest to it). nil where no patch reaches.
    public func inverse(_ q: CGPoint) -> CGPoint? {
        if let s = single { return s.inverse(q) }
        var best: (o: Double, uv: CGPoint)?
        for r in 0..<rows {
            for c in 0..<columns {
                let P = patch(c, r)
                let b = P.bounds(steps: 6)
                let pad = max(b.width, b.height) * 0.25 + 1e-6
                guard b.insetBy(dx: -pad, dy: -pad).contains(q), let uv = P.inverse(q) else { continue }
                let lu = Double(uv.x), lv = Double(uv.y)
                // outside its square only counts at the box's edges
                func out(_ x: Double, lowEdge: Bool, highEdge: Bool) -> Double {
                    (x < 0 && !lowEdge ? -x : 0) + (x > 1 && !highEdge ? x - 1 : 0) + (x < 0 && lowEdge ? -x * 0.001 : 0) + (x > 1 && highEdge ? (x - 1) * 0.001 : 0)
                }
                let o = out(lu, lowEdge: c == 0, highEdge: c == columns - 1) + out(lv, lowEdge: r == 0, highEdge: r == rows - 1)
                let g = CGPoint(x: us[c] + lu * (us[c + 1] - us[c]), y: vs[r] + lv * (vs[r + 1] - vs[r]))
                if o == 0 { return g }
                if best == nil || o < best!.o { best = (o, g) }
            }
        }
        return best.flatMap { $0.o < 0.05 ? $0.uv : nil }
    }

    public func bounds(steps: Int = 16) -> CGRect {
        var r = CGRect.null
        for j in 0..<rows { for i in 0..<columns { r = r.union(patch(i, j).bounds(steps: max(4, steps / max(columns, rows)))) } }
        return r
    }

    /// The outline (top, right, bottom, left, clockwise).
    public func outline(steps: Int = 24) -> [CGPoint] {
        if let s = single { return s.outline(steps: steps) }
        var out: [CGPoint] = []
        let n = max(steps, 4)
        let total = n * max(columns, rows)
        for i in 0..<total { out.append(point(Double(i) / Double(total), 0)) }
        for i in 0..<total { out.append(point(1, Double(i) / Double(total))) }
        for i in 0..<total { out.append(point(1 - Double(i) / Double(total), 1)) }
        for i in 0..<total { out.append(point(0, 1 - Double(i) / Double(total))) }
        return out
    }

    /// Largest stretch in normalised units per global uv unit.
    public func maxStretch() -> (u: Double, v: Double) {
        var su = 0.0, sv = 0.0
        for r in 0..<rows {
            for c in 0..<columns {
                let s = patch(c, r).maxStretch()
                su = max(su, s.u / (us[c + 1] - us[c])); sv = max(sv, s.v / (vs[r + 1] - vs[r]))
            }
        }
        return (su, sv)
    }

    public func scaled(to size: CGSize) -> WarpMesh {
        var m = self
        m.p = p.map { CGPoint(x: $0.x * size.width, y: $0.y * size.height) }
        return m
    }

    public func isIdentity(_ tol: Double) -> Bool {
        let id = WarpMesh.identityPoints(us: us, vs: vs)
        return zip(p, id).allSatisfy { abs($0.x - $1.x) <= tol && abs($0.y - $1.y) <= tol }
    }

    /// The flat grid's points for these splits.
    static func identityPoints(us: [Double], vs: [Double]) -> [CGPoint] {
        func line(_ b: [Double]) -> [Double] {
            var out: [Double] = []
            for k in 0..<(b.count - 1) {
                let a = b[k], d = b[k + 1] - b[k]
                out += [a, a + d / 3, a + 2 * d / 3]
            }
            return out + [1]
        }
        let xs = line(us), ys = line(vs)
        return ys.flatMap { y in xs.map { x in CGPoint(x: x, y: y) } }
    }

    // MARK: Splitting

    /// A vertical split line at global `u` (Split Vertically): the column holding it is
    /// subdivided exactly. Unchanged when `u` is on or too near an existing line.
    public func splitting(u: Double) -> WarpMesh {
        guard u > 1e-4, u < 1 - 1e-4, !us.contains(where: { abs($0 - u) < 1e-4 }) else { return self }
        let l = locate(u, 0)
        let t = l.lu
        var out = self
        out.us.insert(u, at: l.c + 1)
        var np: [CGPoint] = []
        for j in 0..<height {
            var row = (0..<width).map { self[$0, j] }
            let a = 3 * l.c
            let seg = Array(row[a...a + 3])
            let (left, right) = Self.split(seg, t)
            row.replaceSubrange(a...a + 3, with: left + right.dropFirst())
            np += row
        }
        out.p = np
        return out
    }

    /// A horizontal split line at global `v` (Split Horizontally).
    public func splitting(v: Double) -> WarpMesh {
        transposed().splitting(u: v).transposed()
    }

    /// Split Crosswise: both lines through (u, v).
    public func splitting(u: Double, v: Double) -> WarpMesh { splitting(u: u).splitting(v: v) }

    /// Remove Warp Split: the vertical line at index `k` of `us` (1 … C − 1) goes; its two columns
    /// become one (exact for an unmoved split: de Casteljau undone).
    public func removingColumnSplit(_ k: Int) -> WarpMesh {
        guard k > 0, k < us.count - 1 else { return self }
        let t = (us[k] - us[k - 1]) / (us[k + 1] - us[k - 1])
        var out = self
        out.us.remove(at: k)
        var np: [CGPoint] = []
        for j in 0..<height {
            var row = (0..<width).map { self[$0, j] }
            let a = 3 * (k - 1)
            let P = Array(row[a...a + 6])
            // the joined cubic: ends kept, inner handles from the halves' (exact for a subdivision)
            let q1 = CGPoint(x: P[0].x + (P[1].x - P[0].x) / t, y: P[0].y + (P[1].y - P[0].y) / t)
            let q2 = CGPoint(x: P[6].x + (P[5].x - P[6].x) / (1 - t), y: P[6].y + (P[5].y - P[6].y) / (1 - t))
            row.replaceSubrange(a...a + 6, with: [P[0], q1, q2, P[6]])
            np += row
        }
        out.p = np
        return out
    }

    public func removingRowSplit(_ k: Int) -> WarpMesh { transposed().removingColumnSplit(k).transposed() }

    /// Every split gone (Grid ▸ Default).
    public func removingSplits() -> WarpMesh {
        var m = self
        while m.us.count > 2 { m = m.removingColumnSplit(1) }
        while m.vs.count > 2 { m = m.removingRowSplit(1) }
        return m
    }

    /// The same surface on a new grid (Grid ▸ 3 x 3…): an unmoved split grid is split exactly; a
    /// bent one is fitted patch by patch (corners exact, the rest least squares).
    public func regridded(columns n: Int, rows m: Int) -> WarpMesh {
        let target = WarpMesh.grid(columns: n, rows: m)
        if isIdentity(1e-9) { return target }
        if n == columns && m == rows && us == target.us && vs == target.vs { return self }
        var out = target
        for r in 0..<out.rows {
            for c in 0..<out.columns {
                let u0 = out.us[c], u1 = out.us[c + 1], v0 = out.vs[r], v1 = out.vs[r + 1]
                let P = WarpPresets.fit { lu, lv in self.point(u0 + lu * (u1 - u0), v0 + lv * (v1 - v0)) }
                for k in 0..<16 {
                    let i = 3 * c + k % 4, j = 3 * r + k / 4
                    // a point shared with a patch already done keeps the average
                    let edge = (k % 4 == 0 && c > 0) || (k / 4 == 0 && r > 0)
                    out[i, j] = edge ? CGPoint(x: (out[i, j].x + P.p[k].x) / 2, y: (out[i, j].y + P.p[k].y) / 2) : P.p[k]
                }
            }
        }
        // anchors exactly on the surface
        for j in stride(from: 0, to: out.height, by: 3) { for i in stride(from: 0, to: out.width, by: 3) { out[i, j] = point(out.us[i / 3], out.vs[j / 3]) } }
        return out
    }

    /// The split line nearest the point `q` (normalised, warped), within `tolerance`: (vertical?, index).
    public func splitLine(near q: CGPoint, tolerance: Double) -> (vertical: Bool, index: Int)? {
        var best: (d: Double, vertical: Bool, index: Int)?
        for (vertical, b) in [(true, us), (false, vs)] {
            for k in 1..<(b.count - 1) {
                for s in 0...200 {
                    let t = Double(s) / 200
                    let pt = vertical ? point(b[k], t) : point(t, b[k])
                    let d = Double(hypot(pt.x - q.x, pt.y - q.y))
                    if d <= tolerance, best == nil || d < best!.d { best = (d, vertical, k) }
                }
            }
        }
        return best.map { ($0.vertical, $0.index) }
    }

    /// The mesh with u and v swapped.
    func transposed() -> WarpMesh {
        var m = self
        m.us = vs; m.vs = us
        var np = [CGPoint](repeating: .zero, count: p.count)
        for j in 0..<height { for i in 0..<width { np[i * height + j] = CGPoint(x: self[i, j].y, y: self[i, j].x) } }
        m.p = np
        return m.swappedXY()
    }

    /// Points with x and y swapped back (transposing swaps them to keep a mesh meaningful).
    private func swappedXY() -> WarpMesh {
        var m = self
        m.p = p.map { CGPoint(x: $0.y, y: $0.x) }
        return m
    }

    /// De Casteljau at t: the two halves (4 points each, sharing the middle).
    static func split(_ c: [CGPoint], _ t: Double) -> ([CGPoint], [CGPoint]) {
        func l(_ a: CGPoint, _ b: CGPoint) -> CGPoint { CGPoint(x: a.x + (b.x - a.x) * t, y: a.y + (b.y - a.y) * t) }
        let p01 = l(c[0], c[1]), p12 = l(c[1], c[2]), p23 = l(c[2], c[3])
        let p012 = l(p01, p12), p123 = l(p12, p23), m = l(p012, p123)
        return ([c[0], p01, p012, m], [m, p123, p23, c[3]])
    }

    // MARK: Editing

    public enum Role { case anchor, handle, inner }

    /// Grid points on both patch lines are anchors, on one line handles, else inner points.
    public func role(_ k: Int) -> Role {
        let i = k % width, j = k / width
        let a = i % 3 == 0, b = j % 3 == 0
        if a && b { return .anchor }
        if a || b { return .handle }
        return .inner
    }

    /// The handles that move with anchor `k` (its neighbours along the lines).
    public func handles(ofAnchor k: Int) -> [Int] {
        let i = k % width, j = k / width
        guard i % 3 == 0, j % 3 == 0 else { return [] }
        var out: [Int] = []
        if i > 0 { out.append(j * width + i - 1) }
        if i < width - 1 { out.append(j * width + i + 1) }
        if j > 0 { out.append((j - 1) * width + i) }
        if j < height - 1 { out.append((j + 1) * width + i) }
        return out
    }

    /// Point `k` moved by `d`; an anchor carries its handles.
    public func moving(point k: Int, by d: CGPoint) -> WarpMesh {
        var out = self
        guard p.indices.contains(k) else { return out }
        for x in [k] + handles(ofAnchor: k) { out.p[x] = CGPoint(x: p[x].x + d.x, y: p[x].y + d.y) }
        return out
    }

    /// The surface at global (u, v) dragged by `d` (the patch there bends; its shared edges move
    /// with it, so the neighbours follow).
    public func bending(at u: Double, _ v: Double, by d: CGPoint) -> WarpMesh {
        let l = locate(u, v)
        let P = patch(l.c, l.r), Q = P.bending(at: l.lu, l.lv, by: d)
        var out = self
        for k in 0..<16 { out[3 * l.c + k % 4, 3 * l.r + k / 4] = Q.p[k] }
        return out
    }

    /// Anchors first, then handles, then inner points (hit order).
    public var pickOrder: [Int] {
        let all = Array(p.indices)
        return all.filter { role($0) == .anchor } + all.filter { role($0) == .handle } + all.filter { role($0) == .inner }
    }
}
