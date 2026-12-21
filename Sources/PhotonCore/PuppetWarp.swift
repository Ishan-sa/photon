import Accelerate
import CoreGraphics
import Foundation

// Edit ▸ Puppet Warp (owner: track 3).
//
// A triangle mesh over the layer's content, built from its opaque outline as Photoshop's is (grown by
// Expansion, holes kept; PuppetMeshBuild.swift), with pins.
// Moving pins deforms the mesh as-rigid-as-possible (Igarashi et al. 2005; the local/global
// solver of Sorkine & Alexa 2007 / Liu et al. 2008): each triangle wants to keep its shape up to a
// rotation (Rigid), a rotation and some of its scale change (Normal), or a rotation and any uniform
// scale (Distort); the pins hold their points. A pin with a Fixed rotation turns the triangles
// around it to that angle. Pin Depth decides which part draws on top where the mesh folds over itself.
//
// Units: "mesh px", the layer's bounds when Puppet Warp started (`width` × `height`, document
// px, y down), like Liquify's mesh; renders scale them with the layer's current bounds.

public enum PuppetMode: String, Codable, CaseIterable, Sendable {
    case rigid, normal, distort
    public var label: String { rawValue.capitalized }
}

public enum PuppetDensity: String, Codable, CaseIterable, Sendable {
    case fewer, normal, more
    public var label: String {
        switch self {
        case .fewer: "Fewer Points"
        case .normal: "Normal"
        case .more: "More Points"
        }
    }
    /// Mesh points along the content's longer side (the spacing is that side / this).
    var cells: Int {
        switch self {
        case .fewer: 14
        case .normal: 24
        case .more: 40
        }
    }
}

public struct PuppetPin: Codable, Equatable, Hashable, Sendable, Identifiable {
    public var id = UUID()
    /// Where the pin was put (mesh px, the undeformed content).
    public var rest: CGPoint
    /// Where it has been dragged (mesh px).
    public var at: CGPoint
    /// Pin Depth: higher draws on top where parts overlap.
    public var depth: Int = 0
    /// Rotate Fixed: the angle (degrees, clockwise on screen) the mesh around the pin turns to; nil = Auto.
    public var angle: Double?

    public init(at p: CGPoint, to q: CGPoint? = nil, depth: Int = 0, angle: Double? = nil) {
        rest = p; at = q ?? p; self.depth = depth; self.angle = angle
    }
}

/// The content's coverage at the mesh's resolution (which mesh cells the shape touches).
public struct PuppetShape: Equatable, Hashable, Sendable {
    public var cols: Int
    public var rows: Int
    /// 1 per covered sample, row by row from the top.
    public var bits: [UInt8]

    public init(cols: Int, rows: Int, bits: [UInt8]) {
        self.cols = max(cols, 1); self.rows = max(rows, 1)
        self.bits = bits.count == self.cols * self.rows ? bits : Array(repeating: 1, count: self.cols * self.rows)
    }

    /// Everything covered (an opaque photo).
    public static func full(cols: Int = 64, rows: Int = 64) -> PuppetShape { PuppetShape(cols: cols, rows: rows, bits: Array(repeating: 1, count: cols * rows)) }

    /// The covered samples' bounds in a `width` × `height` mesh rect (nil when nothing is covered).
    public func coveredBounds(width: Double, height: Double) -> CGRect? {
        var x0 = cols, x1 = -1, y0 = rows, y1 = -1
        for j in 0..<rows { for i in 0..<cols where bits[j * cols + i] != 0 { x0 = min(x0, i); x1 = max(x1, i); y0 = min(y0, j); y1 = max(y1, j) } }
        guard x1 >= 0 else { return nil }
        let sx = width / Double(cols), sy = height / Double(rows)
        return CGRect(x: Double(x0) * sx, y: Double(y0) * sy, width: Double(x1 - x0 + 1) * sx, height: Double(y1 - y0 + 1) * sy)
    }

    public func covered(_ i: Int, _ j: Int) -> Bool {
        guard i >= 0, j >= 0, i < cols, j < rows else { return false }
        return bits[j * cols + i] != 0
    }
}

extension PuppetShape: Codable {
    private enum Keys: String, CodingKey { case cols, rows, bits }
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: Keys.self)
        let cs = (try? c.decode(Int.self, forKey: .cols)) ?? 1, rs = (try? c.decode(Int.self, forKey: .rows)) ?? 1
        var bits: [UInt8] = []
        let cols = min(max(cs, 1), 1024), rows = min(max(rs, 1), 1024)
        if let s = try? c.decode(String.self, forKey: .bits), let d = LiquifyMesh.unpack(s, count: cols * rows) { bits = [UInt8](d) }
        self.init(cols: cols, rows: rows, bits: bits)
    }
    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: Keys.self)
        try c.encode(cols, forKey: .cols); try c.encode(rows, forKey: .rows)
        try c.encode(LiquifyMesh.pack(Data(bits)), forKey: .bits)
    }
}

/// Puppet Warp's settings and pins: the smart filter's data, and what the workspace edits.
public struct PuppetWarp: Codable, Equatable, Hashable, Sendable {
    /// The mesh rect, mesh px (the layer's bounds when Puppet Warp started).
    public var width: Double
    public var height: Double
    public var shape: PuppetShape
    public var mode: PuppetMode = .normal
    public var density: PuppetDensity = .normal
    /// Expansion: how far the mesh reaches past the content's edge, px (Photoshop's default 2 px).
    public var expansion: Double = 2
    public var pins: [PuppetPin] = []

    public init(width: Double, height: Double, shape: PuppetShape, mode: PuppetMode = .normal, density: PuppetDensity = .normal,
                expansion: Double = 2, pins: [PuppetPin] = []) {
        self.width = max(width.isFinite ? width : 1, 1); self.height = max(height.isFinite ? height : 1, 1)
        self.shape = shape; self.mode = mode; self.density = density
        self.expansion = min(max(expansion.isFinite ? expansion : 2, -100), 500); self.pins = pins
    }

    enum CodingKeys: String, CodingKey { case width, height, shape, mode, density, expansion, pins }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.init(width: (try? c.decode(Double.self, forKey: .width)) ?? 1, height: (try? c.decode(Double.self, forKey: .height)) ?? 1,
                  shape: (try? c.decode(PuppetShape.self, forKey: .shape)) ?? .full(),
                  mode: (try? c.decode(PuppetMode.self, forKey: .mode)) ?? .normal,
                  density: (try? c.decode(PuppetDensity.self, forKey: .density)) ?? .normal,
                  expansion: (try? c.decode(Double.self, forKey: .expansion)) ?? 2,
                  pins: (try? c.decode(LossyArray<PuppetPin>.self, forKey: .pins))?.values ?? [])
    }

    /// No pin moved or turned: nothing changes.
    public var isIdentity: Bool {
        pins.allSatisfy { hypot($0.at.x - $0.rest.x, $0.at.y - $0.rest.y) < 1e-9 && ($0.angle ?? 0) == 0 }
    }

    /// "4 pins, Normal" for lists and the CLI.
    public var summary: String {
        "\(pins.count) pin\(pins.count == 1 ? "" : "s"), \(mode.label), \(density.label), expansion \(Int(expansion.rounded())) px"
    }

    // MARK: The mesh

    public var mesh: PuppetMesh { PuppetMesh.of(self) }

    /// The deformed mesh vertices (mesh px), cached.
    public func solved(iterations: Int = 24) -> [CGPoint] {
        PuppetSolveCache.shared.solve(self, iterations: iterations)
    }

    /// The rotation (degrees) the mesh has near a pin after solving: what Rotate Auto shows.
    public func autoAngle(of pinID: UUID) -> Double {
        guard let pin = pins.first(where: { $0.id == pinID }) else { return 0 }
        let m = mesh
        let x = solved()
        return m.rotation(near: pin.rest, deformed: x) * 180 / .pi
    }
}

/// The triangle mesh over a puppet's shape, as Photoshop's: built from the content's outline
/// (grown by Expansion, holes kept) with points about `spacing` apart (PuppetMeshBuild.swift).
public final class PuppetMesh: Sendable {
    /// The Density's point spacing, mesh px.
    public let spacing: Double
    public let vertices: [CGPoint]
    public let triangles: [(Int, Int, Int)]
    /// The outline the mesh follows (mesh px): each piece's edge and each hole's, as closed loops.
    public let outlines: [[CGPoint]]
    /// How many of `outlines` are holes.
    public let holes: Int
    /// The separate piece (connected part of the mesh) each vertex belongs to, and how many there are.
    public let piece: [Int]
    public let pieces: Int

    public init(_ w: PuppetWarp) {
        // the spacing comes from the content's extent (not the layer's, which may be mostly empty)
        let c = w.shape.coveredBounds(width: w.width, height: w.height) ?? CGRect(x: 0, y: 0, width: w.width, height: w.height)
        let long = max(Double(max(c.width, c.height)) + 2 * max(w.expansion, 0), 1)
        let s = max(long / Double(w.density.cells), 4)
        let r = PuppetMeshBuilder.build(w, spacing: s)
        spacing = s; vertices = r.vertices; triangles = r.triangles; outlines = r.outlines; holes = r.holes
        // pieces: union–find over the triangles
        var parent = Array(r.vertices.indices)
        func root(_ i: Int) -> Int { var i = i; while parent[i] != i { parent[i] = parent[parent[i]]; i = parent[i] }; return i }
        for t in r.triangles { let a = root(t.0); parent[root(t.1)] = a; parent[root(t.2)] = a }
        var ids: [Int: Int] = [:]
        piece = r.vertices.indices.map { i in let k = root(i); if let x = ids[k] { return x }; ids[k] = ids.count; return ids.count - 1 }
        pieces = ids.count
    }

    /// The mesh for a puppet's shape and settings (cached: renders, the solver and the overlay
    /// ask for the same one).
    public static func of(_ w: PuppetWarp) -> PuppetMesh { PuppetMeshCache.shared.mesh(w) }

    /// The triangle holding `p` (rest positions) and its barycentric weights.
    public func locate(_ p: CGPoint) -> (t: Int, w: (Double, Double, Double))? {
        var best: (Int, (Double, Double, Double), Double)?
        // a direct search is fine at these sizes
        for (k, t) in triangles.enumerated() {
            let b = Self.bary(p, vertices[t.0], vertices[t.1], vertices[t.2])
            let m = min(b.0, b.1, b.2)
            if m >= -1e-9 { return (k, b) }
            if best == nil || m > best!.2 { best = (k, b, m) }
        }
        // just outside the mesh: the nearest triangle, if close
        if let b = best, b.2 > -0.5 { return (b.0, b.1) }
        return nil
    }

    static func bary(_ p: CGPoint, _ a: CGPoint, _ b: CGPoint, _ c: CGPoint) -> (Double, Double, Double) {
        let d = Double((b.y - c.y) * (a.x - c.x) + (c.x - b.x) * (a.y - c.y))
        guard abs(d) > 1e-12 else { return (-1, -1, -1) }
        let l1 = Double((b.y - c.y) * (p.x - c.x) + (c.x - b.x) * (p.y - c.y)) / d
        let l2 = Double((c.y - a.y) * (p.x - c.x) + (a.x - c.x) * (p.y - c.y)) / d
        return (l1, l2, 1 - l1 - l2)
    }

    /// Where a rest point lands under `deformed` (through its triangle).
    public func map(_ p: CGPoint, deformed x: [CGPoint]) -> CGPoint? {
        guard let (t, w) = locate(p), x.count == vertices.count else { return nil }
        let (a, b, c) = triangles[t]
        return CGPoint(x: x[a].x * w.0 + x[b].x * w.1 + x[c].x * w.2, y: x[a].y * w.0 + x[b].y * w.1 + x[c].y * w.2)
    }

    /// The mean rotation (radians) of the triangles around a rest point.
    func rotation(near p: CGPoint, deformed x: [CGPoint]) -> Double {
        var sc = 0.0, ss = 0.0
        for t in triangles {
            let c = CGPoint(x: (vertices[t.0].x + vertices[t.1].x + vertices[t.2].x) / 3, y: (vertices[t.0].y + vertices[t.1].y + vertices[t.2].y) / 3)
            guard hypot(c.x - p.x, c.y - p.y) < spacing * 1.6 else { continue }
            let a = Self.bestRotation([t.0, t.1, t.2], rest: vertices, now: x)
            sc += cos(a.angle); ss += sin(a.angle)
        }
        return atan2(ss, sc)
    }

    /// The rotation (and similarity scale) taking a triangle's rest edges closest to its current ones.
    static func bestRotation(_ t: [Int], rest r: [CGPoint], now x: [CGPoint]) -> (angle: Double, scale: Double) {
        var m00 = 0.0, m01 = 0.0, m10 = 0.0, m11 = 0.0, n = 0.0
        for k in 0..<3 {
            let i = t[k], j = t[(k + 1) % 3]
            let ex = Double(r[i].x - r[j].x), ey = Double(r[i].y - r[j].y)
            let fx = Double(x[i].x - x[j].x), fy = Double(x[i].y - x[j].y)
            m00 += fx * ex; m01 += fx * ey; m10 += fy * ex; m11 += fy * ey
            n += ex * ex + ey * ey
        }
        let a = atan2(m10 - m01, m00 + m11)
        let sc = (cos(a) * (m00 + m11) + sin(a) * (m10 - m01)) / max(n, 1e-12)
        return (a, sc)
    }
}

// MARK: - The solver

/// As-rigid-as-possible deformation with soft pin constraints: alternate a per-triangle best
/// rotation (scaled as the mode allows) with one sparse linear solve for all vertices.
public enum PuppetSolver {
    /// The deformed vertex positions for `w`'s pins, starting from `start` (the rest pose if nil).
    public static func solve(_ w: PuppetWarp, mesh m: PuppetMesh, iterations: Int = 24, start: [CGPoint]? = nil) -> [CGPoint] {
        let n = m.vertices.count
        let r = m.vertices
        guard n > 0, !w.pins.isEmpty else { return r }
        // the pins as barycentric constraints
        var cons: [(tri: (Int, Int, Int), w: (Double, Double, Double), target: CGPoint, pin: PuppetPin)] = []
        for p in w.pins {
            guard let (t, b) = m.locate(p.rest) else { continue }
            cons.append((m.triangles[t], b, p.at, p))
        }
        guard !cons.isEmpty else { return r }
        // each piece on its own: no pins, it stays; one pin, it moves (and turns, if the pin's angle
        // is fixed) with it; more, it's solved, starting from the similarity (a rotation and move,
        // and a scale unless Rigid) that best takes its pins where they go
        var pinsOf = [[Int]](repeating: [], count: m.pieces)
        for (k, c) in cons.enumerated() { pinsOf[m.piece[c.tri.0]].append(k) }
        var guess = r
        for i in 0..<n {
            let ps = pinsOf[m.piece[i]]
            if ps.count == 1 {
                let p = cons[ps[0]].pin, a = (p.angle ?? 0) * .pi / 180, q = r[i]
                let dx = q.x - p.rest.x, dy = q.y - p.rest.y
                guess[i] = CGPoint(x: p.at.x + dx * cos(a) - dy * sin(a), y: p.at.y + dx * sin(a) + dy * cos(a))
            }
        }
        for ps in pinsOf where ps.count >= 2 {
            guard let f = fit(ps.map { (cons[$0].pin.rest, cons[$0].target) }, scaled: w.mode != .rigid) else { continue }
            for i in 0..<n where m.piece[i] == m.piece[cons[ps[0]].tri.0] { guess[i] = f(r[i]) }
        }
        guard pinsOf.contains(where: { $0.count >= 2 }) else { return guess }
        // scale everything to the mesh spacing so the weights are well balanced
        let unit = m.spacing
        let pinWeight = 1e4, reg = 1e-6
        // fixed rotations: the triangles around a pin with Rotate Fixed
        var fixed: [Int: Double] = [:]
        for c in cons where c.pin.angle != nil {
            for (k, t) in m.triangles.enumerated() {
                let cx = (r[t.0].x + r[t.1].x + r[t.2].x) / 3, cy = (r[t.0].y + r[t.1].y + r[t.2].y) / 3
                if hypot(cx - c.pin.rest.x, cy - c.pin.rest.y) < unit * 1.6 { fixed[k] = c.pin.angle! * .pi / 180 }
            }
        }
        // the system matrix: the uniform Laplacian of the triangles' edges + the pins + a little
        // pull to where vertices are (keeps unpinned parts put and the matrix positive definite)
        var A: [Int: [Int: Double]] = [:]
        func add(_ i: Int, _ j: Int, _ v: Double) {
            let (a, b) = i >= j ? (i, j) : (j, i)       // lower triangle: row a ≥ column b
            A[b, default: [:]][a, default: 0] += v
        }
        for t in m.triangles {
            for (i, j) in [(t.0, t.1), (t.1, t.2), (t.2, t.0)] {
                add(i, i, 1); add(j, j, 1); add(i, j, -1)
            }
        }
        for c in cons {
            let ids = [c.tri.0, c.tri.1, c.tri.2], bw = [c.w.0, c.w.1, c.w.2]
            for a in 0..<3 { for b in 0...a { add(ids[a], ids[b], pinWeight * bw[a] * bw[b]) } }
        }
        for i in 0..<n { add(i, i, reg) }
        guard let solver = SparseSPD(n: n, columns: A) else { return start ?? r }

        let rs = r.map { CGPoint(x: $0.x / unit, y: $0.y / unit) }
        // (the similarity start is exact for rigid motions, and a good start for the rest)
        if let start, start.count == n { guess = start }
        var x = guess.map { CGPoint(x: $0.x / unit, y: $0.y / unit) }
        for _ in 0..<max(iterations, 1) {
            // local: each triangle's best rotation (scale by mode)
            var bx = [Double](repeating: 0, count: n), by = [Double](repeating: 0, count: n)
            for (k, t) in m.triangles.enumerated() {
                let ids = [t.0, t.1, t.2]
                var angle: Double, scale: Double
                if let f = fixed[k] { angle = f; scale = 1 } else {
                    let best = PuppetMesh.bestRotation(ids, rest: rs, now: x)
                    angle = best.angle
                    switch w.mode {
                    case .rigid: scale = 1
                    case .normal: scale = max(best.scale, 0.05).squareRoot()
                    case .distort: scale = max(best.scale, 0.05)
                    }
                }
                let c = cos(angle) * scale, s = sin(angle) * scale
                for e in 0..<3 {
                    let i = ids[e], j = ids[(e + 1) % 3]
                    let ex = Double(rs[i].x - rs[j].x), ey = Double(rs[i].y - rs[j].y)
                    let lx = c * ex - s * ey, ly = s * ex + c * ey
                    bx[i] += lx; by[i] += ly; bx[j] -= lx; by[j] -= ly
                }
            }
            for c in cons {
                let ids = [c.tri.0, c.tri.1, c.tri.2], bw = [c.w.0, c.w.1, c.w.2]
                for a in 0..<3 {
                    bx[ids[a]] += pinWeight * bw[a] * Double(c.target.x) / unit
                    by[ids[a]] += pinWeight * bw[a] * Double(c.target.y) / unit
                }
            }
            for i in 0..<n { bx[i] += reg * Double(x[i].x); by[i] += reg * Double(x[i].y) }
            solver.solve(&bx); solver.solve(&by)
            x = (0..<n).map { CGPoint(x: bx[$0], y: by[$0]) }
        }
        // pieces with one pin or none keep their exact pose
        return (0..<n).map { i in pinsOf[m.piece[i]].count >= 2 ? CGPoint(x: x[i].x * unit, y: x[i].y * unit) : guess[i] }
    }
}

extension PuppetSolver {
    /// The least-squares similarity taking each `a` to its `b` (nil for fewer than two pairs).
    static func fit(_ pairs: [(CGPoint, CGPoint)], scaled: Bool) -> ((CGPoint) -> CGPoint)? {
        guard pairs.count >= 2 else { return nil }
        let n = Double(pairs.count)
        let ca = pairs.reduce(CGPoint.zero) { CGPoint(x: $0.x + $1.0.x / n, y: $0.y + $1.0.y / n) }
        let cb = pairs.reduce(CGPoint.zero) { CGPoint(x: $0.x + $1.1.x / n, y: $0.y + $1.1.y / n) }
        var sxx = 0.0, sxy = 0.0, aa = 0.0, bb = 0.0
        for (a, b) in pairs {
            let ax = Double(a.x - ca.x), ay = Double(a.y - ca.y), bx = Double(b.x - cb.x), by = Double(b.y - cb.y)
            sxx += ax * bx + ay * by; sxy += ax * by - ay * bx
            aa += ax * ax + ay * ay; bb += bx * bx + by * by
        }
        guard aa > 1e-12 else { return nil }
        let angle = atan2(sxy, sxx)
        let k = scaled ? (sxx * cos(angle) + sxy * sin(angle)) / aa : 1
        let c = cos(angle) * k, s = sin(angle) * k
        return { p in
            let dx = Double(p.x - ca.x), dy = Double(p.y - ca.y)
            return CGPoint(x: Double(cb.x) + c * dx - s * dy, y: Double(cb.y) + s * dx + c * dy)
        }
    }
}

/// A sparse symmetric positive definite system, factored once (Accelerate's Cholesky; conjugate
/// gradients if that fails).
final class SparseSPD {
    let n: Int
    private var factor: SparseOpaqueFactorization_Double?
    // CSC lower triangle, for the fallback
    private var starts: [Int] = [], rows: [Int32] = [], values: [Double] = []

    init?(n: Int, columns A: [Int: [Int: Double]]) {
        guard n > 0 else { return nil }
        self.n = n
        starts.reserveCapacity(n + 1)
        for c in 0..<n {
            starts.append(rows.count)
            for (r, v) in (A[c] ?? [:]).sorted(by: { $0.key < $1.key }) { rows.append(Int32(r)); values.append(v) }
        }
        starts.append(rows.count)
        var attrs = SparseAttributes_t()
        attrs.triangle = SparseLowerTriangle
        attrs.kind = SparseSymmetric
        let f: SparseOpaqueFactorization_Double = starts.withUnsafeMutableBufferPointer { cs in
            rows.withUnsafeMutableBufferPointer { rs in
                values.withUnsafeMutableBufferPointer { vs in
                    let st = SparseMatrixStructure(rowCount: Int32(n), columnCount: Int32(n), columnStarts: cs.baseAddress!,
                                                   rowIndices: rs.baseAddress!, attributes: attrs, blockSize: 1)
                    return SparseFactor(SparseFactorizationCholesky, SparseMatrix_Double(structure: st, data: vs.baseAddress!))
                }
            }
        }
        if f.status == SparseStatusOK { factor = f } else { SparseCleanup(f) }
    }

    deinit { if let factor { SparseCleanup(factor) } }

    func solve(_ b: inout [Double]) {
        if let factor {
            b.withUnsafeMutableBufferPointer { p in
                SparseSolve(factor, DenseVector_Double(count: Int32(n), data: p.baseAddress!))
            }
            return
        }
        b = cg(b)
    }

    /// y = A x (A symmetric, lower triangle stored).
    private func mul(_ x: [Double]) -> [Double] {
        var y = [Double](repeating: 0, count: n)
        for c in 0..<n {
            for k in starts[c]..<starts[c + 1] {
                let r = Int(rows[k]), v = values[k]
                y[r] += v * x[c]
                if r != c { y[c] += v * x[r] }
            }
        }
        return y
    }

    private func cg(_ b: [Double]) -> [Double] {
        var x = [Double](repeating: 0, count: n)
        var r = b, p = b
        var rr = zip(r, r).reduce(0) { $0 + $1.0 * $1.1 }
        let stop = max(rr, 1e-300) * 1e-20
        for _ in 0..<(4 * n) where rr > stop {
            let ap = mul(p)
            let a = rr / max(zip(p, ap).reduce(0) { $0 + $1.0 * $1.1 }, 1e-300)
            for i in 0..<n { x[i] += a * p[i]; r[i] -= a * ap[i] }
            let nr = zip(r, r).reduce(0) { $0 + $1.0 * $1.1 }
            for i in 0..<n { p[i] = r[i] + nr / rr * p[i] }
            rr = nr
        }
        return x
    }
}

/// Meshes by the puppet's shape and mesh settings (pins and mode don't change the mesh).
final class PuppetMeshCache: @unchecked Sendable {
    static let shared = PuppetMeshCache()
    private struct Key: Hashable { var width, height: Double; var shape: PuppetShape; var density: PuppetDensity; var expansion: Double }
    private let lock = NSLock()
    private var cache: [Key: PuppetMesh] = [:]
    private var order: [Key] = []

    func mesh(_ w: PuppetWarp) -> PuppetMesh {
        let key = Key(width: w.width, height: w.height, shape: w.shape, density: w.density, expansion: w.expansion)
        lock.lock()
        if let hit = cache[key] { lock.unlock(); return hit }
        lock.unlock()
        let m = PuppetMesh(w)
        lock.lock()
        cache[key] = m; order.append(key)
        if order.count > 16 { cache[order.removeFirst()] = nil }
        lock.unlock()
        return m
    }
}

/// Solved meshes by their puppet (renders and the workspace's overlay ask for the same ones).
final class PuppetSolveCache: @unchecked Sendable {
    static let shared = PuppetSolveCache()
    private let lock = NSLock()
    private var cache: [Int: [CGPoint]] = [:]
    private var order: [Int] = []

    func solve(_ w: PuppetWarp, iterations: Int) -> [CGPoint] {
        var h = Hasher(); h.combine(w); h.combine(iterations)
        let key = h.finalize()
        lock.lock()
        if let hit = cache[key] { lock.unlock(); return hit }
        lock.unlock()
        let x = PuppetSolver.solve(w, mesh: w.mesh, iterations: iterations)
        lock.lock()
        cache[key] = x; order.append(key)
        if order.count > 24 { cache[order.removeFirst()] = nil }
        lock.unlock()
        return x
    }
}
