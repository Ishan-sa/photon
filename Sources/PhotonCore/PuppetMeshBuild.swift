import CoreGraphics
import Foundation

// Puppet Warp's mesh as Photoshop builds it (owner: track A): triangles over the layer's opaque
// outline. The content's coverage (alpha > 5 %) becomes a signed-distance field (mesh px); the
// region is everything within Expansion px of the content (a negative Expansion pulls it in).
// Its outline — outer edges and holes — is traced (marching squares, sub-sample precise),
// simplified and resampled at the Density's spacing; the inside gets a hexagonal lattice of
// points; all are triangulated (Delaunay), and only the triangles inside the region stay, so the
// mesh follows the outline, keeps holes open and leaves separate pieces separate.

enum PuppetMeshBuilder {
    struct Result {
        var vertices: [CGPoint]
        var triangles: [(Int, Int, Int)]
        var outlines: [[CGPoint]]
        var holes: Int
    }

    static func build(_ w: PuppetWarp, spacing s: Double) -> Result {
        let f = Field(w)
        let step = 0.75 * s
        // the outline: outer loops (area > 0) and holes (area < 0)
        var outlines: [[CGPoint]] = []
        var holes = 0
        var points: [CGPoint] = []
        for loop in f.contours() {
            let a = area(loop)
            if a < 0 && -a < 0.36 * s * s { continue }                    // a hole smaller than the mesh: filled
            let r = resample(loop, step: step, tolerance: 0.08 * s)
            guard r.count >= 3 else { continue }
            outlines.append(r)
            if a < 0 { holes += 1 }
            points += r
        }
        // the inside: a hexagonal lattice, kept half a spacing in from the outline
        let rowH = s * 3.0.squareRoot() / 2
        let b = f.regionBounds
        if !b.isNull {
            var j = Int((Double(b.minY) / rowH).rounded(.down))
            while Double(j) * rowH <= Double(b.maxY) {
                let y = Double(j) * rowH, off = j & 1 == 0 ? 0 : s / 2
                var i = Int(((Double(b.minX) - off) / s).rounded(.down))
                while Double(i) * s + off <= Double(b.maxX) {
                    let p = CGPoint(x: Double(i) * s + off, y: y)
                    if f.value(at: p) <= -0.5 * s { points.append(p) }
                    i += 1
                }
                j += 1
            }
        }
        points = dedupe(points, radius: 0.3 * s)
        guard points.count >= 3 else { return Result(vertices: [], triangles: [], outlines: outlines, holes: holes) }
        // Delaunay, then the triangles inside the region
        let tol = 0.12 * s + 0.5 * min(f.dx, f.dy)
        var used = [Int](repeating: -1, count: points.count)
        var verts: [CGPoint] = [], tris: [(Int, Int, Int)] = []
        for t in delaunay(points, jitter: 1e-5 * s) {
            let A = points[t.0], B = points[t.1], C = points[t.2]
            let ar = Double((B.x - A.x) * (C.y - A.y) - (B.y - A.y) * (C.x - A.x)) / 2
            guard abs(ar) > 1e-6 * s * s else { continue }
            let probes = [CGPoint(x: (A.x + B.x + C.x) / 3, y: (A.y + B.y + C.y) / 3),
                          CGPoint(x: (A.x + B.x) / 2, y: (A.y + B.y) / 2), CGPoint(x: (B.x + C.x) / 2, y: (B.y + C.y) / 2),
                          CGPoint(x: (C.x + A.x) / 2, y: (C.y + A.y) / 2)]
            guard probes.allSatisfy({ f.value(at: $0) <= tol }) else { continue }
            func v(_ k: Int) -> Int {
                if used[k] < 0 { used[k] = verts.count; verts.append(points[k]) }
                return used[k]
            }
            // clockwise on screen (y down), as the solver and the renderer don't mind either way
            tris.append(ar > 0 ? (v(t.0), v(t.1), v(t.2)) : (v(t.0), v(t.2), v(t.1)))
        }
        return Result(vertices: verts, triangles: tris, outlines: outlines, holes: holes)
    }

    // MARK: The distance field

    /// The region's signed distance (mesh px, ≤ 0 inside the content grown by Expansion) at the
    /// shape's samples, padded so the outline closes.
    struct Field {
        let cols: Int, rows: Int, pad: Int
        let dx: Double, dy: Double
        let v: [Double]

        init(_ w: PuppetWarp, maxPad: Int = 96) {
            let sh = w.shape
            dx = w.width / Double(sh.cols); dy = w.height / Double(sh.rows)
            let e = w.expansion
            pad = min(maxPad, Int((max(e, 0) / min(dx, dy)).rounded(.up)) + 3)
            cols = sh.cols + 2 * pad; rows = sh.rows + 2 * pad
            var inside = [Bool](repeating: false, count: cols * rows)
            for j in 0..<sh.rows { for i in 0..<sh.cols where sh.bits[j * sh.cols + i] != 0 { inside[(j + pad) * cols + i + pad] = true } }
            let toIn = PuppetMeshBuilder.edt(inside, cols: cols, rows: rows, dx: dx, dy: dy)
            let toOut = PuppetMeshBuilder.edt(inside.map { !$0 }, cols: cols, rows: rows, dx: dx, dy: dy)
            let h = (dx + dy) / 4                                        // the edge lies between samples
            var v = [Double](repeating: 0, count: cols * rows)
            for k in v.indices {
                let f = inside[k] ? -(toOut[k].squareRoot() - h) : toIn[k].squareRoot() - h
                v[k] = f - e
            }
            // the border is outside, so every contour closes
            for i in 0..<cols { v[i] = max(v[i], 1e-3); v[(rows - 1) * cols + i] = max(v[(rows - 1) * cols + i], 1e-3) }
            for j in 0..<rows { v[j * cols] = max(v[j * cols], 1e-3); v[j * cols + cols - 1] = max(v[j * cols + cols - 1], 1e-3) }
            self.v = v
        }

        func position(_ i: Int, _ j: Int) -> CGPoint {
            CGPoint(x: (Double(i - pad) + 0.5) * dx, y: (Double(j - pad) + 0.5) * dy)
        }

        /// Bilinear between samples; far outside off the grid.
        func value(at p: CGPoint) -> Double {
            let x = Double(p.x) / dx - 0.5 + Double(pad), y = Double(p.y) / dy - 0.5 + Double(pad)
            guard x >= 0, y >= 0, x <= Double(cols - 1), y <= Double(rows - 1) else { return 1e9 }
            let i = min(Int(x), cols - 2), j = min(Int(y), rows - 2)
            let tx = x - Double(i), ty = y - Double(j)
            let a = v[j * cols + i], b = v[j * cols + i + 1], c = v[(j + 1) * cols + i], d = v[(j + 1) * cols + i + 1]
            return (a * (1 - tx) + b * tx) * (1 - ty) + (c * (1 - tx) + d * tx) * ty
        }

        /// The bounds of the samples inside the region (mesh px).
        var regionBounds: CGRect {
            var b = CGRect.null
            for j in 0..<rows { for i in 0..<cols where v[j * cols + i] <= 0 { b = b.union(CGRect(origin: position(i, j), size: .zero)) } }
            return b.isNull ? b : b.insetBy(dx: -dx, dy: -dy)
        }

        /// The region's outline: closed loops, the region on their left (outer loops have a
        /// positive area, holes a negative one).
        func contours() -> [[CGPoint]] {
            var next: [Int: Int] = [:]
            var pos: [Int: CGPoint] = [:]
            func ins(_ i: Int, _ j: Int) -> Bool { v[j * cols + i] <= 0 }
            func cross(_ a: CGPoint, _ b: CGPoint, _ r: CGPoint) -> Double {
                Double((b.x - a.x) * (r.y - a.y) - (b.y - a.y) * (r.x - a.x))
            }
            for j in 0..<(rows - 1) {
                for i in 0..<(cols - 1) {
                    let c = [(i, j), (i + 1, j), (i + 1, j + 1), (i, j + 1)]
                    let inn = c.map { ins($0.0, $0.1) }
                    if inn.allSatisfy({ $0 }) || inn.allSatisfy({ !$0 }) { continue }
                    // edge k runs from corner k to corner k + 1
                    let keys = [(j * cols + i) * 2, (j * cols + i + 1) * 2 + 1, ((j + 1) * cols + i) * 2, (j * cols + i) * 2 + 1]
                    func point(_ k: Int) -> CGPoint {
                        if let p = pos[keys[k]] { return p }
                        let a = c[k], b = c[(k + 1) % 4]
                        let va = v[a.1 * cols + a.0], vb = v[b.1 * cols + b.0]
                        let t = min(max(va / (va - vb), 0), 1)
                        let pa = position(a.0, a.1), pb = position(b.0, b.1)
                        let p = CGPoint(x: pa.x + (pb.x - pa.x) * t, y: pa.y + (pb.y - pa.y) * t)
                        pos[keys[k]] = p
                        return p
                    }
                    func link(_ e1: Int, _ e2: Int, insideOnLeftOf ref: CGPoint, sign: Double) {
                        let a = point(e1), b = point(e2)
                        if cross(a, b, ref) * sign > 0 { next[keys[e1]] = keys[e2] } else { next[keys[e2]] = keys[e1] }
                    }
                    let crossing = (0..<4).filter { inn[$0] != inn[($0 + 1) % 4] }
                    if crossing.count == 2 {
                        let inCorners = (0..<4).filter { inn[$0] }.map { position(c[$0].0, c[$0].1) }
                        let ref = CGPoint(x: inCorners.map(\.x).reduce(0, +) / CGFloat(inCorners.count),
                                          y: inCorners.map(\.y).reduce(0, +) / CGFloat(inCorners.count))
                        link(crossing[0], crossing[1], insideOnLeftOf: ref, sign: 1)
                    } else {
                        // a saddle: the centre decides which corners join
                        let centreIn = c.map { v[$0.1 * cols + $0.0] }.reduce(0, +) / 4 <= 0
                        for k in 0..<4 where inn[k] != centreIn {
                            // cut off corner k (its edges k − 1 and k); the region is on its side only if it's inside
                            link((k + 3) % 4, k, insideOnLeftOf: position(c[k].0, c[k].1), sign: inn[k] ? 1 : -1)
                        }
                    }
                }
            }
            var loops: [[CGPoint]] = []
            var seen = Set<Int>()
            for start in next.keys.sorted() where !seen.contains(start) {
                var loop: [CGPoint] = []
                var k = start
                while !seen.contains(k), let p = pos[k] {
                    seen.insert(k); loop.append(p)
                    guard let n = next[k] else { break }
                    k = n
                }
                if loop.count >= 3 { loops.append(loop) }
            }
            return loops
        }
    }

    /// Squared Euclidean distance (px²) from each sample to the nearest `seed` sample
    /// (Felzenszwalb & Huttenlocher's exact transform, a pass down the columns then along the rows).
    static func edt(_ seed: [Bool], cols: Int, rows: Int, dx: Double, dy: Double) -> [Double] {
        let big = 1e12
        var g = seed.map { $0 ? 0 : big }
        let n = max(cols, rows)
        var f = [Double](repeating: 0, count: n), out = [Double](repeating: 0, count: n)
        var vv = [Int](repeating: 0, count: n), z = [Double](repeating: 0, count: n + 1)
        func pass(_ count: Int, _ d: Double) {
            var k = 0
            vv[0] = 0; z[0] = -.infinity; z[1] = .infinity
            for q in 1..<max(count, 1) {
                var s = 0.0
                repeat {
                    let p = vv[k]
                    s = ((f[q] + Double(q * q) * d * d) - (f[p] + Double(p * p) * d * d)) / (2 * d * Double(q - p))
                    if s <= z[k] { k -= 1 } else { break }
                } while k >= 0
                k += 1
                vv[k] = q; z[k] = s; z[k + 1] = .infinity
            }
            k = 0
            for q in 0..<count {
                let x = Double(q) * d
                while z[k + 1] < x { k += 1 }
                let dd = x - Double(vv[k]) * d
                out[q] = min(dd * dd + f[vv[k]], big)
            }
        }
        for i in 0..<cols {
            for j in 0..<rows { f[j] = g[j * cols + i] }
            pass(rows, dy)
            for j in 0..<rows { g[j * cols + i] = out[j] }
        }
        for j in 0..<rows {
            for i in 0..<cols { f[i] = g[j * cols + i] }
            pass(cols, dx)
            for i in 0..<cols { g[j * cols + i] = out[i] }
        }
        return g
    }

    // MARK: Outline points

    static func area(_ p: [CGPoint]) -> Double {
        var a = 0.0
        for i in p.indices { let q = p[(i + 1) % p.count]; a += Double(p[i].x * q.y - q.x * p[i].y) }
        return a / 2
    }

    /// A closed loop simplified (Douglas–Peucker, keeping corners) and cut into steps of about `step`.
    static func resample(_ loop: [CGPoint], step: Double, tolerance: Double) -> [CGPoint] {
        var perimeter = 0.0
        for i in loop.indices { let q = loop[(i + 1) % loop.count]; perimeter += Double(hypot(q.x - loop[i].x, q.y - loop[i].y)) }
        if perimeter < 3 * step {
            // a speck: a triangle around it
            guard perimeter > 0 else { return [] }
            return (0..<3).compactMap { k in at(loop, arc: perimeter * Double(k) / 3) }
        }
        // split at the first point and the one farthest from it, simplify both halves
        let p0 = loop[0]
        let far = loop.indices.max { hypot(loop[$0].x - p0.x, loop[$0].y - p0.y) < hypot(loop[$1].x - p0.x, loop[$1].y - p0.y) } ?? 0
        let a = simplify(Array(loop[0...far]), tolerance), b = simplify(Array(loop[far...]) + [p0], tolerance)
        let corners = Array(a.dropLast()) + Array(b.dropLast())
        var out: [CGPoint] = []
        for i in corners.indices {
            let p = corners[i], q = corners[(i + 1) % corners.count]
            let n = max(1, Int((Double(hypot(q.x - p.x, q.y - p.y)) / step).rounded(.up)))
            for k in 0..<n { let t = CGFloat(k) / CGFloat(n); out.append(CGPoint(x: p.x + (q.x - p.x) * t, y: p.y + (q.y - p.y) * t)) }
        }
        // no two points closer than a third of a step
        var kept: [CGPoint] = []
        for p in out where kept.last.map({ hypot($0.x - p.x, $0.y - p.y) >= 0.35 * step }) ?? true { kept.append(p) }
        while kept.count > 3, let f = kept.first, let l = kept.last, hypot(f.x - l.x, f.y - l.y) < 0.35 * step { kept.removeLast() }
        return kept
    }

    private static func at(_ loop: [CGPoint], arc: Double) -> CGPoint? {
        var left = arc
        for i in loop.indices {
            let p = loop[i], q = loop[(i + 1) % loop.count]
            let l = Double(hypot(q.x - p.x, q.y - p.y))
            if left <= l, l > 0 { let t = CGFloat(left / l); return CGPoint(x: p.x + (q.x - p.x) * t, y: p.y + (q.y - p.y) * t) }
            left -= l
        }
        return loop.last
    }

    /// Douglas–Peucker on an open polyline (its ends stay).
    static func simplify(_ p: [CGPoint], _ tol: Double) -> [CGPoint] {
        guard p.count > 2 else { return p }
        var keep = [Bool](repeating: false, count: p.count)
        keep[0] = true; keep[p.count - 1] = true
        var stack = [(0, p.count - 1)]
        while let (a, b) = stack.popLast() {
            guard b > a + 1 else { continue }
            let A = p[a], B = p[b]
            let L = max(Double(hypot(B.x - A.x, B.y - A.y)), 1e-12)
            var best = -1.0, at = a
            for i in (a + 1)..<b {
                let d = abs(Double((B.x - A.x) * (A.y - p[i].y) - (A.x - p[i].x) * (B.y - A.y))) / L
                if d > best { best = d; at = i }
            }
            if best > tol { keep[at] = true; stack.append((a, at)); stack.append((at, b)) }
        }
        return p.indices.filter { keep[$0] }.map { p[$0] }
    }

    /// Points closer than `radius` to an earlier one dropped (the outline's come first, so they win).
    static func dedupe(_ pts: [CGPoint], radius r: Double) -> [CGPoint] {
        var grid: [Int: [Int]] = [:]
        var out: [CGPoint] = []
        func key(_ i: Int, _ j: Int) -> Int { (i &* 73_856_093) ^ (j &* 19_349_663) }
        for p in pts {
            let i = Int((Double(p.x) / r).rounded(.down)), j = Int((Double(p.y) / r).rounded(.down))
            var near = false
            outer: for a in (i - 1)...(i + 1) {
                for b in (j - 1)...(j + 1) {
                    for k in grid[key(a, b)] ?? [] where hypot(out[k].x - p.x, out[k].y - p.y) < r { near = true; break outer }
                }
            }
            if near { continue }
            grid[key(i, j), default: []].append(out.count)
            out.append(p)
        }
        return out
    }

    // MARK: Delaunay

    /// Bowyer–Watson with a sweep in x (triangles whose circle is behind the sweep are done).
    /// A tiny deterministic jitter breaks ties between cocircular lattice points.
    static func delaunay(_ pts: [CGPoint], jitter: Double) -> [(Int, Int, Int)] {
        let n = pts.count
        guard n >= 3 else { return [] }
        var xs = [Double](repeating: 0, count: n + 3), ys = [Double](repeating: 0, count: n + 3)
        var minX = Double.infinity, minY = Double.infinity, maxX = -Double.infinity, maxY = -Double.infinity
        for (i, p) in pts.enumerated() {
            var h = UInt64(truncatingIfNeeded: i) &* 0x9E37_79B9_7F4A_7C15
            h ^= h >> 29
            let jx = Double(h & 0xFFFF) / 65535 - 0.5, jy = Double((h >> 16) & 0xFFFF) / 65535 - 0.5
            xs[i] = Double(p.x) + jx * jitter; ys[i] = Double(p.y) + jy * jitter
            minX = min(minX, xs[i]); maxX = max(maxX, xs[i]); minY = min(minY, ys[i]); maxY = max(maxY, ys[i])
        }
        let big = max(maxX - minX, maxY - minY, 1) * 64, mx = (minX + maxX) / 2, my = (minY + maxY) / 2
        xs[n] = mx - big; ys[n] = my - big
        xs[n + 1] = mx + big; ys[n + 1] = my - big
        xs[n + 2] = mx; ys[n + 2] = my + big
        struct T { var a, b, c: Int; var cx, cy, r2: Double }
        func make(_ a: Int, _ b: Int, _ c: Int) -> T {
            let ax = xs[a], ay = ys[a], bx = xs[b], by = ys[b], cx = xs[c], cy = ys[c]
            let d = 2 * (ax * (by - cy) + bx * (cy - ay) + cx * (ay - by))
            guard abs(d) > 1e-300 else { return T(a: a, b: b, c: c, cx: (ax + bx + cx) / 3, cy: (ay + by + cy) / 3, r2: .infinity) }
            let a2 = ax * ax + ay * ay, b2 = bx * bx + by * by, c2 = cx * cx + cy * cy
            let ux = (a2 * (by - cy) + b2 * (cy - ay) + c2 * (ay - by)) / d
            let uy = (a2 * (cx - bx) + b2 * (ax - cx) + c2 * (bx - ax)) / d
            return T(a: a, b: b, c: c, cx: ux, cy: uy, r2: (ax - ux) * (ax - ux) + (ay - uy) * (ay - uy))
        }
        var open = [make(n, n + 1, n + 2)], done: [T] = []
        let order = (0..<n).sorted { xs[$0] != xs[$1] ? xs[$0] < xs[$1] : ys[$0] < ys[$1] }
        var edges: [(Int, Int)] = []
        for p in order {
            let px = xs[p], py = ys[p]
            edges.removeAll(keepingCapacity: true)
            var k = 0
            while k < open.count {
                let t = open[k]
                let ddx = px - t.cx, ddy = py - t.cy
                if ddx > 0 && ddx * ddx > t.r2 {                         // behind the sweep: final
                    done.append(t); open.swapAt(k, open.count - 1); open.removeLast(); continue
                }
                if ddx * ddx + ddy * ddy < t.r2 {
                    edges.append((t.a, t.b)); edges.append((t.b, t.c)); edges.append((t.c, t.a))
                    open.swapAt(k, open.count - 1); open.removeLast(); continue
                }
                k += 1
            }
            // the cavity's boundary: edges of one bad triangle only
            for (i, e) in edges.enumerated() {
                var shared = false
                for (j, f) in edges.enumerated() where i != j && ((e.0 == f.0 && e.1 == f.1) || (e.0 == f.1 && e.1 == f.0)) { shared = true; break }
                if !shared { open.append(make(e.0, e.1, p)) }
            }
        }
        done += open
        return done.filter { $0.a < n && $0.b < n && $0.c < n }.map { ($0.a, $0.b, $0.c) }
    }
}
