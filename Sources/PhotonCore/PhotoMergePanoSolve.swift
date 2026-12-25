import Accelerate
import Foundation
import simd

/// The camera geometry of a panorama: every photo is the same camera turned about its centre
/// (a rotation and a shared focal length). Found from feature matches:
///
/// 1. Pairwise homographies (RANSAC) between every two photos that overlap.
/// 2. Focal length: EXIF's 35 mm equivalent when there is one, else the length that makes the
///    pairwise homographies most like pure rotations (K⁻¹HK orthogonal).
/// 3. Rotations chained along a maximum spanning tree of the match graph from the best-connected
///    photo, then a bundle adjustment (Levenberg–Marquardt, Huber loss) of all rotations and the
///    focal length on the symmetric transfer error of every inlier match.
/// 4. Straightening (Brown & Lowe's "wave correction"): the world's up is the direction most
///    perpendicular to every camera's x axis, so the horizon comes out level.
public enum PanoSolver {
    public struct Camera: Sendable {
        /// Camera → world.
        public var R: Matrix3
        public var cx: Double, cy: Double
    }

    public struct Solution: Sendable {
        public var cameras: [Camera]
        /// Focal length in analysis pixels.
        public var focal: Double
        /// Mean reprojection error (analysis pixels) after the bundle adjustment.
        public var rmsError: Double
        public var pairs: Int
        public var matches: Int
    }

    struct PairMatches { var i: Int, j: Int; var p: [(Double, Double)], q: [(Double, Double)]; var H: Matrix3 }

    /// `features[i]` at analysis size `sizes[i]`; `focal35` from EXIF (nil when unknown).
    public static func solve(_ features: [MergeFeatures.Features], sizes: [(Int, Int)], focal35: Double?) throws -> Solution {
        let n = features.count
        var pairs: [PairMatches] = []
        for i in 0..<n {
            for j in (i + 1)..<n {
                let m = MergeFeatures.match(features[i], features[j])
                guard m.count >= 16 else { continue }
                let p = m.map { (Double(features[i].points[$0.a].x), Double(features[i].points[$0.a].y)) }
                let q = m.map { (Double(features[j].points[$0.b].x), Double(features[j].points[$0.b].y)) }
                guard let r = MergeFeatures.ransacHomography(p, q, threshold: 3, iterations: 3000),
                      r.inliers.count >= 20, Double(r.inliers.count) >= 0.15 * Double(m.count) else { continue }
                // keep at most 150 inliers, spread evenly, per pair
                let stride = max(1, r.inliers.count / 150)
                let keep = Swift.stride(from: 0, to: r.inliers.count, by: stride).map { r.inliers[$0] }
                pairs.append(PairMatches(i: i, j: j, p: keep.map { p[$0] }, q: keep.map { q[$0] }, H: r.H))
            }
        }
        return try solve(pairs: pairs, sizes: sizes, focal35: focal35)
    }

    /// From matches already found (`p` in photo i's pixels, `q` in photo j's). `centres` are where the
    /// photos' optical axes meet them: their middles unless given.
    static func solve(pairs: [PairMatches], sizes: [(Int, Int)], centres given: [(Double, Double)]? = nil, focal35: Double?, straightened: Bool = true) throws -> Solution {
        let n = sizes.count
        // every photo must connect to the others
        var parent = Array(0..<n)
        func find(_ x: Int) -> Int { var x = x; while parent[x] != x { parent[x] = parent[parent[x]]; x = parent[x] }; return x }
        for p in pairs { parent[find(p.i)] = find(p.j) }
        let roots = Set((0..<n).map(find))
        guard roots.count == 1 else {
            throw PhotoMergeError.cantStitch("Some photos don't overlap the others enough to be matched (\(roots.count) separate groups).")
        }
        let centres = given ?? sizes.map { (Double($0.0) / 2, Double($0.1) / 2) }
        let longEdge = Double(sizes.map { max($0.0, $0.1) }.max() ?? 1000)

        // focal length
        var f = focal35.map { $0 / 36 * longEdge } ?? 0
        if f <= 0 { f = estimateFocal(pairs, centres: centres, longEdge: longEdge) }

        // rotations along a maximum spanning tree from the best-connected photo
        let degree = (0..<n).map { k in pairs.reduce(0) { $0 + (($1.i == k || $1.j == k) ? $1.p.count : 0) } }
        let root = degree.indices.max { degree[$0] < degree[$1] }!
        var R = [Matrix3?](repeating: nil, count: n)
        R[root] = .identity
        var remaining = pairs.sorted { $0.p.count > $1.p.count }
        while R.contains(where: { $0 == nil }) {
            guard let k = remaining.firstIndex(where: { (R[$0.i] != nil) != (R[$0.j] != nil) }) else { break }
            let pm = remaining.remove(at: k)
            let Ki = K(f, centres[pm.i]), Kj = K(f, centres[pm.j])
            // H_ij = Kj Rjᵀ Ri Ki⁻¹  →  Rjᵀ Ri = Kj⁻¹ H Ki
            let M = orthonormalize(Kj.inverse() * pm.H * Ki)
            if let Ri = R[pm.i] { R[pm.j] = Ri * transpose(M) } else if let Rj = R[pm.j] { R[pm.i] = Rj * M }
        }
        var rots = R.map { $0 ?? .identity }

        // bundle adjustment
        let (adjusted, fAdj, rms) = bundleAdjust(rots, focal: f, centres: centres, pairs: pairs, fixed: root, refineFocal: true)
        rots = adjusted
        f = fAdj

        if straightened { rots = straighten(rots) }
        return Solution(cameras: (0..<n).map { Camera(R: rots[$0], cx: centres[$0].0, cy: centres[$0].1) }, focal: f,
                        rmsError: rms, pairs: pairs.count, matches: pairs.reduce(0) { $0 + $1.p.count })
    }

    static func K(_ f: Double, _ c: (Double, Double)) -> Matrix3 { Matrix3([f, 0, c.0, 0, f, c.1, 0, 0, 1]) }

    static func transpose(_ m: Matrix3) -> Matrix3 {
        let a = m.m
        return Matrix3([a[0], a[3], a[6], a[1], a[4], a[7], a[2], a[5], a[8]])
    }

    /// The rotation nearest M (up to scale): M (MᵀM)^-½.
    static func orthonormalize(_ M: Matrix3) -> Matrix3 {
        let MtM = transpose(M) * M
        let (vals, vecs) = MergeMath.symmetricEigen(MtM.m, n: 3)
        var inv = [Double](repeating: 0, count: 9)
        for r in 0..<3 { for c in 0..<3 { for k in 0..<3 { inv[r * 3 + c] += vecs[r * 3 + k] * vecs[c * 3 + k] / max(vals[k], 1e-12).squareRoot() } } }
        var R = M * Matrix3(inv)
        if det(R) < 0 { R = Matrix3(R.m.map { -$0 }) }
        return R
    }

    static func det(_ m: Matrix3) -> Double {
        let a = m.m
        return a[0] * (a[4] * a[8] - a[5] * a[7]) - a[1] * (a[3] * a[8] - a[5] * a[6]) + a[2] * (a[3] * a[7] - a[4] * a[6])
    }

    /// The focal length that makes the pairwise homographies most like rotations.
    static func estimateFocal(_ pairs: [PairMatches], centres: [(Double, Double)], longEdge: Double) -> Double {
        var best = longEdge, bestErr = Double.infinity
        var f = 0.3 * longEdge
        while f < 6 * longEdge {
            var errs: [Double] = []
            for p in pairs {
                let M = K(f, centres[p.j]).inverse() * p.H * K(f, centres[p.i])
                let s = pow(abs(det(M)), 1.0 / 3)
                guard s > 0 else { continue }
                let Mn = Matrix3(M.m.map { $0 / s })
                let E = transpose(Mn) * Mn
                errs.append(zip(E.m, Matrix3.identity.m).reduce(0) { $0 + ($1.0 - $1.1) * ($1.0 - $1.1) })
            }
            errs.sort()
            if let med = errs.isEmpty ? nil : errs[errs.count / 2], med < bestErr { bestErr = med; best = f }
            f *= 1.03
        }
        return best
    }

    // MARK: Rotations as vectors

    static func rodrigues(_ r: (Double, Double, Double)) -> Matrix3 {
        let th = (r.0 * r.0 + r.1 * r.1 + r.2 * r.2).squareRoot()
        guard th > 1e-12 else { return Matrix3([1, -r.2, r.1, r.2, 1, -r.0, -r.1, r.0, 1]) }
        let k = (r.0 / th, r.1 / th, r.2 / th)
        let c = cos(th), s = sin(th), v = 1 - c
        return Matrix3([
            c + k.0 * k.0 * v, k.0 * k.1 * v - k.2 * s, k.0 * k.2 * v + k.1 * s,
            k.1 * k.0 * v + k.2 * s, c + k.1 * k.1 * v, k.1 * k.2 * v - k.0 * s,
            k.2 * k.0 * v - k.1 * s, k.2 * k.1 * v + k.0 * s, c + k.2 * k.2 * v,
        ])
    }

    // MARK: Bundle adjustment

    /// LM over each camera's small rotation update (R = exp(δ) R₀) and log focal length.
    static func bundleAdjust(_ R0: [Matrix3], focal: Double, centres: [(Double, Double)], pairs: [PairMatches], fixed: Int,
                             refineFocal: Bool) -> ([Matrix3], Double, Double) {
        let n = R0.count
        let free = (0..<n).filter { $0 != fixed }
        let np = free.count * 3 + (refineFocal ? 1 : 0)
        var params = [Double](repeating: 0, count: np)
        func unpack(_ p: [Double]) -> ([Matrix3], Double) {
            var R = R0
            for (k, i) in free.enumerated() { R[i] = rodrigues((p[k * 3], p[k * 3 + 1], p[k * 3 + 2])) * R0[i] }
            return (R, refineFocal ? focal * exp(p[np - 1]) : focal)
        }
        let delta = 2.0
        func sm(_ m: Matrix3) -> simd_double3x3 {
            simd_double3x3(rows: [SIMD3(m.m[0], m.m[1], m.m[2]), SIMD3(m.m[3], m.m[4], m.m[5]), SIMD3(m.m[6], m.m[7], m.m[8])])
        }
        let total = pairs.reduce(0) { $0 + $1.p.count * 4 }
        func residuals(_ p: [Double]) -> [Double] {
            let (R, f) = unpack(p)
            let Rs = R.map(sm)
            var out = [Double](repeating: 0, count: total)
            var o = 0
            out.withUnsafeMutableBufferPointer { ob in
                for pm in pairs {
                    let ci = centres[pm.i], cj = centres[pm.j]
                    let Ki = simd_double3x3(rows: [SIMD3(f, 0, ci.0), SIMD3(0, f, ci.1), SIMD3(0, 0, 1)])
                    let Kj = simd_double3x3(rows: [SIMD3(f, 0, cj.0), SIMD3(0, f, cj.1), SIMD3(0, 0, 1)])
                    let Hij = Kj * Rs[pm.j].transpose * Rs[pm.i] * Ki.inverse
                    let Hji = Ki * Rs[pm.i].transpose * Rs[pm.j] * Kj.inverse
                    for k in pm.p.indices {
                        let a = Hij * SIMD3(pm.p[k].0, pm.p[k].1, 1), b = Hji * SIMD3(pm.q[k].0, pm.q[k].1, 1)
                        let ok = a.z > 0 && b.z > 0
                        let e0 = a.x / a.z - pm.q[k].0, e1 = a.y / a.z - pm.q[k].1, e2 = b.x / b.z - pm.p[k].0, e3 = b.y / b.z - pm.p[k].1
                        for e in [e0, e1, e2, e3] {
                            let v = ok ? e : 50
                            // Huber: r → sign·sqrt(2δ|r| − δ²) beyond δ
                            ob[o] = abs(v) <= delta ? v : (v < 0 ? -1 : 1) * (2 * delta * abs(v) - delta * delta).squareRoot()
                            o += 1
                        }
                    }
                }
            }
            return out
        }
        func cost(_ r: [Double]) -> Double { r.reduce(0) { $0 + $1 * $1 } }
        var r = residuals(params)
        var c = cost(r)
        var lambda = 1e-3
        for _ in 0..<40 {
            // numerical Jacobian
            var J = [[Double]](repeating: [], count: np)
            for k in 0..<np {
                var p2 = params
                let h = 1e-6
                p2[k] += h
                let r2 = residuals(p2)
                J[k] = zip(r2, r).map { ($0 - $1) / h }
            }
            var A = [Double](repeating: 0, count: np * np), g = [Double](repeating: 0, count: np)
            for a in 0..<np {
                for b in a..<np {
                    var s = 0.0
                    J[a].withUnsafeBufferPointer { x in J[b].withUnsafeBufferPointer { y in vDSP_dotprD(x.baseAddress!, 1, y.baseAddress!, 1, &s, vDSP_Length(r.count)) } }
                    A[a * np + b] = s; A[b * np + a] = s
                }
                var s = 0.0
                J[a].withUnsafeBufferPointer { x in r.withUnsafeBufferPointer { y in vDSP_dotprD(x.baseAddress!, 1, y.baseAddress!, 1, &s, vDSP_Length(r.count)) } }
                g[a] = -s
            }
            var improved = false
            for _ in 0..<8 {
                var Al = A
                for d in 0..<np { Al[d * np + d] += lambda * max(A[d * np + d], 1e-9) }
                guard let step = MergeMath.solve(Al, g, n: np) else { lambda *= 10; continue }
                let trial = zip(params, step).map(+)
                let rt = residuals(trial)
                let ct = cost(rt)
                if ct < c {
                    let rel = (c - ct) / max(c, 1e-12)
                    params = trial; r = rt; c = ct; lambda = max(lambda / 4, 1e-9); improved = true
                    if rel < 1e-7 { lambda = -1 }
                    break
                }
                lambda *= 8
            }
            if !improved || lambda < 0 { break }
        }
        let (R, f) = unpack(params)
        // RMS of the plain (not Huber) forward transfer error
        var sum = 0.0, cnt = 0
        for pm in pairs {
            let Hij = K(f, centres[pm.j]) * transpose(R[pm.j]) * R[pm.i] * K(f, centres[pm.i]).inverse()
            for k in pm.p.indices {
                let a = Hij.apply(pm.p[k].0, pm.p[k].1)
                sum += (a.x - pm.q[k].0) * (a.x - pm.q[k].0) + (a.y - pm.q[k].1) * (a.y - pm.q[k].1); cnt += 1
            }
        }
        return (R, f, cnt > 0 ? (sum / Double(cnt)).squareRoot() : 0)
    }

    // MARK: Straightening

    /// Rotates the world so its up (y, down in pictures) is perpendicular to every camera's x
    /// axis and the panorama's centre looks along +z.
    static func straighten(_ R: [Matrix3]) -> [Matrix3] {
        let n = R.count
        // camera axes in world: columns of R
        func col(_ m: Matrix3, _ c: Int) -> (Double, Double, Double) { (m.m[c], m.m[3 + c], m.m[6 + c]) }
        var cov = [Double](repeating: 0, count: 9)
        var ySum = (0.0, 0.0, 0.0), zSum = (0.0, 0.0, 0.0)
        for m in R {
            let x = col(m, 0), y = col(m, 1), z = col(m, 2)
            let xs = [x.0, x.1, x.2]
            for a in 0..<3 { for b in 0..<3 { cov[a * 3 + b] += xs[a] * xs[b] } }
            ySum = (ySum.0 + y.0, ySum.1 + y.1, ySum.2 + y.2); zSum = (zSum.0 + z.0, zSum.1 + z.1, zSum.2 + z.2)
        }
        var up: (Double, Double, Double)
        let (vals, vecs) = MergeMath.symmetricEigen(cov, n: 3)
        let order = vals.indices.sorted { vals[$0] < vals[$1] }
        // only trust it when the x axes really spread (a turn of more than a few degrees)
        if n >= 2, vals[order[1]] > 0.01 * Double(n) {
            let k = order[0]
            up = (vecs[k], vecs[3 + k], vecs[6 + k])
            if up.0 * ySum.0 + up.1 * ySum.1 + up.2 * ySum.2 < 0 { up = (-up.0, -up.1, -up.2) }
        } else {
            up = ySum
        }
        func norm(_ v: (Double, Double, Double)) -> (Double, Double, Double) {
            let l = max((v.0 * v.0 + v.1 * v.1 + v.2 * v.2).squareRoot(), 1e-12); return (v.0 / l, v.1 / l, v.2 / l)
        }
        func cross(_ a: (Double, Double, Double), _ b: (Double, Double, Double)) -> (Double, Double, Double) {
            (a.1 * b.2 - a.2 * b.1, a.2 * b.0 - a.0 * b.2, a.0 * b.1 - a.1 * b.0)
        }
        let yW = norm(up)
        // forward: the mean viewing direction made perpendicular to up
        let d = zSum.0 * yW.0 + zSum.1 * yW.1 + zSum.2 * yW.2
        var zW = norm((zSum.0 - d * yW.0, zSum.1 - d * yW.1, zSum.2 - d * yW.2))
        if !(zW.0.isFinite) { zW = (0, 0, 1) }
        let xW = norm(cross(yW, zW))
        // W maps world → new world: rows are the new axes
        let W = Matrix3([xW.0, xW.1, xW.2, yW.0, yW.1, yW.2, zW.0, zW.1, zW.2])
        return R.map { W * $0 }
    }
}
