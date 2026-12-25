import Accelerate
import CoreGraphics
import CoreImage
import Foundation
import simd

// What a Perspective Warp does to every place of the picture.
//
// Inside a plane: the homography from its corners to its pins. Two planes that share a side agree about its ends,
// but their homographies needn't agree about what lies along it, which would tear the picture there. So each side
// gets one way of running from end to end (the mean of its planes' own), and a plane is drawn from its four sides:
// a place is where its row and its column cross, both straight from side to side. When the sides are the
// homography's own, that is the homography; when they aren't, the plane's rows and columns still are straight.
//
// Around the planes: a mesh of triangles that keeps shapes (each triangle turned and scaled, not skewed) and bends
// as little as it can, going on from the planes' sides the way the planes run into them. It is linear, so the
// system is factored once for a layout and only solved again while pins are dragged.

/// One plane worked out: closed forms both ways, the same as the kernel's.
struct PerspectiveWarpFace: Sendable {
    let s: [SIMD2<Double>], t: [SIMD2<Double>]
    /// The unit square onto the plane on the picture.
    let H: Matrix3, inverse: Matrix3
    /// The sides' ends, weighted: left (0 → 3), right (1 → 2), top (0 → 1), bottom (3 → 2).
    let left: SIMD2<Double>, right: SIMD2<Double>, top: SIMD2<Double>, bottom: SIMD2<Double>

    static func corners(_ H: Matrix3) -> [Double] { let g = H.m[6], h = H.m[7]; return [1, 1 + g, 1 + g + h, 1 + h] }

    /// How a homography runs along each side: the weight of its end over that of its start, sides 0 → 1, 1 → 2, 2 → 3, 3 → 0.
    static func runs(_ s: [CGPoint], _ t: [CGPoint]) -> [Double]? {
        guard let a = PerspectiveSet.square(to: s), let b = PerspectiveSet.square(to: t) else { return nil }
        let u = corners(a), v = corners(b), r = (0..<4).map { v[$0] / u[$0] }
        guard r.allSatisfy({ $0 > 1e-9 && $0.isFinite }) else { return nil }
        return (0..<4).map { r[($0 + 1) % 4] / r[$0] }
    }

    init?(_ s: [CGPoint], _ t: [CGPoint], runs k: [Double]) {
        guard let H = PerspectiveSet.square(to: s) else { return nil }
        self.s = s.map { SIMD2(Double($0.x), Double($0.y)) }; self.t = t.map { SIMD2(Double($0.x), Double($0.y)) }
        self.H = H; inverse = H.inverse()
        let w = Self.corners(H)
        guard w.allSatisfy({ $0 > 1e-9 }) else { return nil }
        left = SIMD2(w[0], w[3] / k[3]); right = SIMD2(w[1], w[2] * k[1])
        top = SIMD2(w[0], w[1] * k[0]); bottom = SIMD2(w[3], w[2] / k[2])
    }

    /// Where a place on the picture goes.
    func forward(_ p: SIMD2<Double>) -> SIMD2<Double> {
        let q = inverse.apply(p.x, p.y), u = q.x, v = q.y
        func h(_ a: Int, _ b: Int, _ w: SIMD2<Double>, _ x: Double) -> SIMD3<Double> {
            let c = (1 - x) * w.x, d = x * w.y
            return SIMD3(c * t[a].x + d * t[b].x, c * t[a].y + d * t[b].y, c + d)
        }
        let row = simd_cross(h(0, 3, left, v), h(1, 2, right, v)), column = simd_cross(h(0, 1, top, u), h(3, 2, bottom, u))
        let r = simd_cross(row, column)
        return SIMD2(r.x / r.z, r.y / r.z)
    }

    func contains(_ q: SIMD2<Double>) -> Bool { (0..<4).allSatisfy { let a = t[$0], b = t[($0 + 1) % 4]; return (b.x - a.x) * (q.y - a.y) - (b.y - a.y) * (q.x - a.x) >= 0 } }

    /// Where a place in the result comes from (`q` in the warped plane).
    func back(_ q: SIMD2<Double>) -> SIMD2<Double> {
        let a = t.map { $0 - q }
        func c(_ i: Int, _ j: Int) -> Double { a[i].x * a[j].y - a[i].y * a[j].x }
        let v = Self.root(left.x * right.x * c(0, 1), left.x * right.y * c(0, 2) + left.y * right.x * c(3, 1), left.y * right.y * c(3, 2))
        let u = Self.root(-top.x * bottom.x * c(0, 3), -top.x * bottom.y * c(0, 2) - top.y * bottom.x * c(1, 3), -top.y * bottom.y * c(1, 2))
        let p = H.apply(u, v)
        return SIMD2(p.x, p.y)
    }

    /// Where (1 − x)² c + x (1 − x) b + x² a is 0 between 0 and 1, c being above 0 and a below.
    static func root(_ c: Double, _ b: Double, _ a: Double) -> Double {
        let c = max(c, 0), a = min(a, 0), d = (b * b - 4 * a * c).squareRoot()
        if b > 0 { return (b + d) / (b + d - 2 * a) }
        let e = 2 * c - b + d
        return e > 0 ? 2 * c / e : 0
    }
}

/// The triangles round a layout's planes, and the system that places them. Made once for a layout.
final class PerspectiveWarpMesh: @unchecked Sendable {
    let vertices: [SIMD2<Double>]
    let triangles: [SIMD3<Int32>]
    /// For a vertex on a plane, that plane; −1 for one that is free.
    let owner: [Int32]
    let spacing: Double
    private let free: [Int32], freeCount: Int
    // the equations, a row at a time: Σ value · unknown = constant. An unknown is 2 · vertex, plus 1 for its y.
    private var start: [Int32] = [0], cols: [Int32] = [], vals: [Double] = []
    private enum Right { case zero, stretch(Int, Double), plane(Int32, SIMD2<Double>, Int, Double) }
    private var rights: [Right] = []
    private var factor: SparseOpaqueFactorization_Double?

    deinit { if let factor { SparseCleanup(factor) } }

    init(_ w: PerspectiveWarp) {
        let quads = w.planes.map { w.corners($0, .layout) }
        let long = max(w.width, w.height), h = long / 40
        spacing = h
        var box = CGRect(x: 0, y: 0, width: w.width, height: w.height)
        for q in quads { for p in q { box = box.union(CGRect(origin: p, size: .zero)) } }
        box = box.insetBy(dx: -h, dy: -h)

        // points: the planes' sides, the frame round everything, and a lattice between them
        var pts: [CGPoint] = [], own: [Int32] = [], number: [UUID: Int] = [:], pieces: [(Int, Int, Int32)] = []
        for (k, p) in w.planes.enumerated() { for id in p.pins where number[id] == nil { number[id] = pts.count; pts.append(w.place(id, .layout)); own.append(Int32(k)) } }
        let sides = w.edges.map { e in (e, Int32(w.planes.firstIndex { $0.edges.contains(e) }!)) }
        for (e, k) in sides {
            let a = number[e.a]!, b = number[e.b]!, n = max(1, Int((Double(hypot(pts[b].x - pts[a].x, pts[b].y - pts[a].y)) / (0.25 * h)).rounded(.up)))
            var last = a
            for i in 1..<max(n, 1) where n > 1 {
                let t = CGFloat(i) / CGFloat(n)
                pts.append(CGPoint(x: pts[a].x + (pts[b].x - pts[a].x) * t, y: pts[a].y + (pts[b].y - pts[a].y) * t)); own.append(k)
                pieces.append((last, pts.count - 1, k)); last = pts.count - 1
            }
            pieces.append((last, b, k))
        }
        let nx = max(2, Int((Double(box.width) / h).rounded(.up))), ny = max(2, Int((Double(box.height) / h).rounded(.up)))
        for i in 0..<nx { let x = box.minX + box.width * CGFloat(i) / CGFloat(nx); pts.append(CGPoint(x: x, y: box.minY)); pts.append(CGPoint(x: x + box.width / CGFloat(nx), y: box.maxY)) }
        for j in 0..<ny { let y = box.minY + box.height * CGFloat(j) / CGFloat(ny); pts.append(CGPoint(x: box.minX, y: y + box.height / CGFloat(ny))); pts.append(CGPoint(x: box.maxX, y: y)) }
        func near(_ p: CGPoint) -> Double {
            quads.map { q in (0..<4).map { i in
                let a = q[i], b = q[(i + 1) % 4], dx = b.x - a.x, dy = b.y - a.y, t = min(max(((p.x - a.x) * dx + (p.y - a.y) * dy) / max(dx * dx + dy * dy, 1e-9), 0), 1)
                return Double(hypot(p.x - a.x - dx * t, p.y - a.y - dy * t))
            }.min()! }.min() ?? .infinity
        }
        func inside(_ p: CGPoint) -> Bool { quads.contains { q in (0..<4).allSatisfy { PerspectiveWarp.cross(q[$0], q[($0 + 1) % 4], p) >= 0 } } }
        let rowH = h * 3.0.squareRoot() / 2
        var y = Double(box.minY) + rowH, odd = false
        while y < Double(box.maxY) - rowH * 0.45 {
            var x = Double(box.minX) + (odd ? h : h / 2)
            while x < Double(box.maxX) - 0.3 * h {
                let p = CGPoint(x: x, y: y)
                if !inside(p), near(p) >= 0.5 * h { pts.append(p) }
                x += h
            }
            y += rowH; odd.toggle()
        }
        own += [Int32](repeating: -1, count: pts.count - own.count)

        // triangles; a piece of a side that isn't one of theirs is halved until it is
        var tris: [(Int, Int, Int)] = []
        func key(_ a: Int, _ b: Int) -> Int { min(a, b) * 1_000_003 + max(a, b) }
        for round in 0..<8 {
            tris = PuppetMeshBuilder.delaunay(pts, jitter: 1e-6 * h)
            var have = Set<Int>()
            for t in tris { have.insert(key(t.0, t.1)); have.insert(key(t.1, t.2)); have.insert(key(t.2, t.0)) }
            guard round < 7, pieces.contains(where: { !have.contains(key($0.0, $0.1)) }) else { break }
            pieces = pieces.flatMap { p -> [(Int, Int, Int32)] in
                if have.contains(key(p.0, p.1)) || hypot(pts[p.0].x - pts[p.1].x, pts[p.0].y - pts[p.1].y) < 0.02 * h { return [p] }
                pts.append(CGPoint(x: (pts[p.0].x + pts[p.1].x) / 2, y: (pts[p.0].y + pts[p.1].y) / 2)); own.append(p.2)
                return [(p.0, pts.count - 1, p.2), (pts.count - 1, p.1, p.2)]
            }
        }
        let v = pts.map { SIMD2(Double($0.x), Double($0.y)) }
        func cross(_ a: SIMD2<Double>, _ b: SIMD2<Double>) -> Double { a.x * b.y - a.y * b.x }
        var kept: [SIMD3<Int32>] = []
        for t in tris {
            let a = v[t.0], b = v[t.1], c = v[t.2], area = cross(b - a, c - a) / 2, m = (a + b + c) / 3
            guard abs(area) > 1e-7 * h * h, !inside(CGPoint(x: m.x, y: m.y)) else { continue }
            kept.append(area > 0 ? SIMD3(Int32(t.0), Int32(t.1), Int32(t.2)) : SIMD3(Int32(t.0), Int32(t.2), Int32(t.1)))
        }
        vertices = v; triangles = kept; owner = own
        var f = [Int32](repeating: -1, count: v.count), n = 0
        var used = [Bool](repeating: false, count: v.count)
        for t in kept { for i in 0..<3 { used[Int(t[i])] = true } }
        for i in v.indices where own[i] < 0 && used[i] { f[i] = Int32(n); n += 1 }
        free = f; freeCount = n
        guard n > 0 else { return }

        // the equations
        var grads: [(SIMD2<Double>, SIMD2<Double>, SIMD2<Double>, Double)] = []
        for t in kept {
            let a = v[Int(t.x)], b = v[Int(t.y)], c = v[Int(t.z)], area = cross(b - a, c - a) / 2
            func g(_ p: SIMD2<Double>, _ q: SIMD2<Double>) -> SIMD2<Double> { SIMD2(p.y - q.y, q.x - p.x) / (2 * area) }
            grads.append((g(b, c), g(c, a), g(a, b), area))
        }
        func row(_ terms: [(Int, Double)], _ r: Right) {
            for (c, x) in terms where x != 0 { cols.append(Int32(c)); vals.append(x) }
            start.append(Int32(cols.count)); rights.append(r)
        }
        /// d(component c)/d(axis) in triangle k.
        func slope(_ k: Int, _ c: Int, _ axis: Int, _ w: Double) -> [(Int, Double)] {
            let t = kept[k], g = grads[k]
            return [(2 * Int(t.x) + c, g.0[axis] * w), (2 * Int(t.y) + c, g.1[axis] * w), (2 * Int(t.z) + c, g.2[axis] * w)]
        }
        let hold = 0.12, bend = 0.10 * long
        for k in kept.indices {
            let w = grads[k].3.squareRoot()
            row(slope(k, 0, 0, w) + slope(k, 1, 1, -w), .zero)
            row(slope(k, 0, 1, w) + slope(k, 1, 0, w), .zero)
            for c in 0..<2 { for axis in 0..<2 { row(slope(k, c, axis, w * hold), .stretch(c * 2 + axis, w * hold)) } }
        }
        var beside: [Int: (Int, Int)] = [:]
        for (k, t) in kept.enumerated() { for i in 0..<3 {
            let a = Int(t[i]), b = Int(t[(i + 1) % 3]), e = key(a, b)
            if let o = beside[e] {
                // bending: how differently two triangles run
                let w = bend * simd_length(v[a] - v[b]) / (grads[k].3 + grads[o.0].3).squareRoot()
                for c in 0..<2 { for axis in 0..<2 { row(slope(k, c, axis, w) + slope(o.0, c, axis, -w), .zero) } }
                beside[e] = (o.0, k)
            } else { beside[e] = (k, -1) }
        } }
        for p in pieces {
            // at a plane's side the picture goes on the way the plane runs into it
            guard let o = beside[key(p.0, p.1)], o.1 < 0 else { continue }
            let m = (v[p.0] + v[p.1]) / 2, w = bend * simd_length(v[p.0] - v[p.1]) / (2 * grads[o.0].3).squareRoot()
            for c in 0..<2 { for axis in 0..<2 { row(slope(o.0, c, axis, w), .plane(p.2, m, c * 2 + axis, w)) } }
        }

        // the normal equations, lower triangle
        var ri: [Int32] = [], ci: [Int32] = [], x: [Double] = []
        for r in rights.indices {
            let span = Int(start[r])..<Int(start[r + 1])
            for i in span {
                let fi = f[Int(cols[i]) >> 1]
                guard fi >= 0 else { continue }
                let I = 2 * fi + (cols[i] & 1)
                for j in span {
                    let fj = f[Int(cols[j]) >> 1]
                    guard fj >= 0 else { continue }
                    let J = 2 * fj + (cols[j] & 1)
                    if I >= J { ri.append(I); ci.append(J); x.append(vals[i] * vals[j]) }
                }
            }
        }
        var attributes = SparseAttributes_t()
        attributes.triangle = SparseLowerTriangle
        attributes.kind = SparseSymmetric
        let A = SparseConvertFromCoordinate(Int32(2 * n), Int32(2 * n), x.count, 1, attributes, &ri, &ci, &x)
        defer { SparseCleanup(A) }
        let fac = SparseFactor(SparseFactorizationCholesky, A)
        if fac.status == SparseStatusOK { factor = fac } else { SparseCleanup(fac) }
    }

    /// Where every vertex goes: `placed` for those on planes, `stretch` the turn and size the picture has as a whole.
    func solve(_ faces: [PerspectiveWarpFace], stretch: [Double], move: (SIMD2<Double>) -> SIMD2<Double>) -> [SIMD2<Double>] {
        var out = vertices.map(move)
        for i in vertices.indices where owner[i] >= 0 { out[i] = faces[Int(owner[i])].forward(vertices[i]) }
        guard freeCount > 0, let factor else { return out }
        var b = [Double](repeating: 0, count: 2 * freeCount)
        var slope: [Double] = []
        for r in rights.indices {
            var c: Double
            switch rights[r] {
            case .zero: c = 0
            case .stretch(let i, let w): c = stretch[i] * w
            case .plane(let k, let m, let i, let w):
                if i == 0 { slope = Self.slope(faces[Int(k)], m, spacing) }        // the four rows of one place follow each other
                c = slope[i] * w
            }
            let span = Int(start[r])..<Int(start[r + 1])
            for i in span where free[Int(cols[i]) >> 1] < 0 { c -= vals[i] * out[Int(cols[i]) >> 1][Int(cols[i] & 1)] }
            guard c != 0 else { continue }
            for i in span { let f = free[Int(cols[i]) >> 1]; if f >= 0 { b[2 * Int(f) + Int(cols[i] & 1)] += vals[i] * c } }
        }
        b.withUnsafeMutableBufferPointer { SparseSolve(factor, DenseVector_Double(count: Int32(2 * freeCount), data: $0.baseAddress!)) }
        guard b.allSatisfy(\.isFinite) else { return out }
        for i in vertices.indices { let f = free[i]; if f >= 0 { out[i] = SIMD2(b[2 * Int(f)], b[2 * Int(f) + 1]) } }
        return out
    }

    /// dx/dx, dx/dy, dy/dx, dy/dy of a plane at a place on its side.
    private static func slope(_ f: PerspectiveWarpFace, _ m: SIMD2<Double>, _ h: Double) -> [Double] {
        let c = (f.s[0] + f.s[1] + f.s[2] + f.s[3]) / 4, p = m + (c - m) * 0.01, e = min(simd_length(c - m) * 0.005, h * 0.05)
        let x = (f.forward(p + SIMD2(e, 0)) - f.forward(p - SIMD2(e, 0))) / (2 * e), y = (f.forward(p + SIMD2(0, e)) - f.forward(p - SIMD2(0, e))) / (2 * e)
        return [x.x, y.x, x.y, y.y]
    }
}

/// A Perspective Warp worked out: where places go, and where they come from.
public final class PerspectiveWarpSolution: @unchecked Sendable {
    let warp: PerspectiveWarp
    let faces: [PerspectiveWarpFace]
    let mesh: PerspectiveWarpMesh
    /// The mesh's vertices in the result.
    let placed: [SIMD2<Double>]
    let planeImage: CIImage
    private let once = NSLock()
    private var drawn: PerspectiveWarpMap?
    /// Made when it's first drawn.
    var map: PerspectiveWarpMap {
        once.lock(); defer { once.unlock() }
        if let drawn { return drawn }
        let m = PerspectiveWarpMap(self)
        drawn = m
        return m
    }

    private init(_ w: PerspectiveWarp, _ mesh: PerspectiveWarpMesh) {
        warp = w
        self.mesh = mesh
        // each side runs one way: the mean of its planes' own
        var sum: [PerspectiveWarp.Edge: (Double, Int)] = [:]
        let own = w.planes.map { PerspectiveWarpFace.runs(w.corners($0, .layout), w.corners($0, .warp)) ?? [1, 1, 1, 1] }
        for (p, k) in zip(w.planes, own) { for (i, e) in p.edges.enumerated() {
            let s = log(k[i]) * (p.pins[i] == e.a ? 1 : -1), o = sum[e] ?? (0, 0)
            sum[e] = (o.0 + s, o.1 + 1)
        } }
        faces = w.planes.compactMap { p in
            let k = p.edges.enumerated().map { i, e in exp(sum[e]!.0 / Double(sum[e]!.1) * (p.pins[i] == e.a ? 1 : -1)) }
            return PerspectiveWarpFace(w.corners(p, .layout), w.corners(p, .warp), runs: k)
        }
        planeImage = Self.image(of: faces)
        // the pins' own move as a turn, a size and a shift: what is far from every plane goes with it
        let n = Double(max(w.pins.count, 1))
        func v(_ p: CGPoint) -> SIMD2<Double> { SIMD2(Double(p.x), Double(p.y)) }
        let a = w.pins.reduce(SIMD2<Double>.zero) { $0 + v($1.at) } / n, b = w.pins.reduce(SIMD2<Double>.zero) { $0 + v($1.to) } / n
        var re = 0.0, im = 0.0, d = 0.0
        for p in w.pins { let x = v(p.at) - a, y = v(p.to) - b; re += simd_dot(x, y); im += x.x * y.y - x.y * y.x; d += simd_dot(x, x) }
        let (c, s) = d > 0 ? (re / d, im / d) : (1, 0)
        placed = faces.count == w.planes.count
            ? mesh.solve(faces, stretch: [c, -s, s, c]) { p in let q = p - a; return b + SIMD2(c * q.x - s * q.y, s * q.x + c * q.y) } : mesh.vertices
    }

    // MARK: Kept

    private static let lock = NSLock()
    nonisolated(unsafe) private static var kept: [(PerspectiveWarp, PerspectiveWarpSolution)] = []
    nonisolated(unsafe) private static var meshes: [([[CGPoint]], CGSize, PerspectiveWarpMesh)] = []

    public static func of(_ w: PerspectiveWarp) -> PerspectiveWarpSolution {
        lock.lock()
        if let i = kept.firstIndex(where: { $0.0 == w }) { let k = kept.remove(at: i); kept.append(k); lock.unlock(); return k.1 }
        let quads = w.planes.map { w.corners($0, .layout) }, size = CGSize(width: w.width, height: w.height)
        let had = meshes.first { $0.0 == quads && $0.1 == size }?.2
        lock.unlock()
        let mesh = had ?? PerspectiveWarpMesh(w), s = PerspectiveWarpSolution(w, mesh)
        lock.lock()
        if had == nil { meshes.append((quads, size, mesh)); if meshes.count > 4 { meshes.removeFirst() } }
        kept.append((w, s)); if kept.count > 8 { kept.removeFirst() }
        lock.unlock()
        return s
    }

    // MARK: Places

    /// Where a place on the picture is in the result.
    public func forward(_ p: CGPoint) -> CGPoint {
        let q = SIMD2(Double(p.x), Double(p.y))
        for f in faces where (0..<4).allSatisfy({ let a = f.s[$0], b = f.s[($0 + 1) % 4]; return (b.x - a.x) * (q.y - a.y) - (b.y - a.y) * (q.x - a.x) >= 0 }) {
            let r = f.forward(q); return CGPoint(x: r.x, y: r.y)
        }
        let r = Self.across(mesh.triangles, mesh.vertices, placed, q)
        return CGPoint(x: r.x, y: r.y)
    }

    /// Where a place in the result comes from.
    public func back(_ p: CGPoint) -> CGPoint {
        let q = SIMD2(Double(p.x), Double(p.y))
        let r = faces.first { $0.contains(q) }?.back(q) ?? Self.across(mesh.triangles, placed, mesh.vertices, q)
        return CGPoint(x: r.x, y: r.y)
    }

    /// `q` through the triangle it's in (the nearest, for one outside them all).
    private static func across(_ t: [SIMD3<Int32>], _ from: [SIMD2<Double>], _ to: [SIMD2<Double>], _ q: SIMD2<Double>) -> SIMD2<Double> {
        var best = -Double.infinity, out = q
        for k in t {
            let (i, j, l) = (Int(k.x), Int(k.y), Int(k.z)), a = from[i] - q, b = from[j] - q, c = from[l] - q
            let x = b.x * c.y - b.y * c.x, y = c.x * a.y - c.y * a.x, z = a.x * b.y - a.y * b.x, s = x + y + z
            guard s > 1e-12 else { continue }
            let m = min(x, y, z) / s
            if m > best { best = m; out = (to[i] * x + to[j] * y + to[l] * z) / s; if m >= 0 { break } }
        }
        return out
    }

    /// How far a plane's inside is from its corners' own homography, px: 0 unless a plane it's joined to is seen another way.
    public func offHomography(_ plane: Int) -> Double {
        guard warp.planes.indices.contains(plane), faces.count == warp.planes.count else { return 0 }
        let f = faces[plane], p = warp.planes[plane]
        guard let k = PerspectiveWarpFace.runs(warp.corners(p, .layout), warp.corners(p, .warp)), let own = PerspectiveWarpFace(warp.corners(p, .layout), warp.corners(p, .warp), runs: k) else { return 0 }
        var most = 0.0
        for j in 0...8 { for i in 0...8 { let s = f.H.apply(Double(i) / 8, Double(j) / 8), q = SIMD2(s.x, s.y); most = max(most, simd_length(f.forward(q) - own.forward(q))) } }
        return most
    }

    /// Triangles round the planes turned over: where the picture would lie over itself.
    public var folded: Int {
        mesh.triangles.filter { t in let a = placed[Int(t.x)], b = placed[Int(t.y)] - a, c = placed[Int(t.z)] - a; return b.x * c.y - b.y * c.x <= 0 }.count
    }
}
