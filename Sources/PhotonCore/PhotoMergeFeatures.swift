import Accelerate
import Dispatch
import Foundation

/// Feature matching for Photo Merge: Harris corners spread over the picture, BRIEF binary
/// descriptors (256 tests on a smoothed 31 × 31 patch), mutual nearest neighbours under Lowe's
/// ratio test, and RANSAC homographies. Upright descriptors: panoramas and handheld brackets turn
/// only a few degrees between frames, which BRIEF tolerates, and upright tests are more
/// distinctive than steered ones.
public enum MergeFeatures {
    /// A grey picture, top row first.
    public struct Gray: Sendable {
        public let w: Int, h: Int
        public var v: [Float]
        public init(w: Int, h: Int, v: [Float]) { self.w = w; self.h = h; self.v = v }

        /// Perceptual grey (gamma 1/2.2 of luminance, times `gain`, clipped to 0…1).
        public init(_ p: MergePixels, gain: Float = 1) {
            w = p.w; h = p.h
            let n = p.w * p.h
            var out = [Float](repeating: 0, count: n)
            p.px.withUnsafeBufferPointer { pb in
                let s = pb.baseAddress!
                out.withUnsafeMutableBufferPointer { ob in
                    let o = ob.baseAddress!
                    for i in 0..<n {
                        let q = s + i * 4
                        o[i] = min(max((0.2126 * q[0] + 0.7152 * q[1] + 0.0722 * q[2]) * gain, 0), 1)
                    }
                    var count = Int32(n)
                    let exps = [Float](repeating: Float(1 / 2.2), count: n)
                    vvpowf(o, exps, o, &count)
                }
            }
            v = out
        }
        @inline(__always) func at(_ x: Int, _ y: Int) -> Float { v[min(max(y, 0), h - 1) * w + min(max(x, 0), w - 1)] }
    }

    public struct Keypoint: Sendable { public var x: Float, y: Float, score: Float }
    public struct Descriptor: Sendable, Equatable { var a: UInt64, b: UInt64, c: UInt64, d: UInt64 }
    public struct Features: Sendable {
        public var points: [Keypoint]
        public var descriptors: [Descriptor]
        public var count: Int { points.count }
    }
    public struct Match: Sendable { public var a: Int, b: Int, distance: Int }

    // MARK: Smoothing

    /// Separable Gaussian blur (radius 3σ). Pointer loops: these run on every analysis picture,
    /// and debug builds (the tests) check every array subscript.
    static func blur(_ g: Gray, sigma: Float) -> Gray {
        let r = max(1, Int((sigma * 3).rounded(.up)))
        var k = (0...(2 * r)).map { i -> Float in let x = Float(i - r); return exp(-x * x / (2 * sigma * sigma)) }
        let sum = k.reduce(0, +); k = k.map { $0 / sum }
        let w = g.w, h = g.h
        var src = g.v
        var tmp = [Float](repeating: 0, count: w * h), out = tmp
        src.withUnsafeMutableBufferPointer { sb in tmp.withUnsafeMutableBufferPointer { tb in out.withUnsafeMutableBufferPointer { ob in
            var s = vImage_Buffer(data: sb.baseAddress, height: vImagePixelCount(h), width: vImagePixelCount(w), rowBytes: w * 4)
            var t = vImage_Buffer(data: tb.baseAddress, height: vImagePixelCount(h), width: vImagePixelCount(w), rowBytes: w * 4)
            var o = vImage_Buffer(data: ob.baseAddress, height: vImagePixelCount(h), width: vImagePixelCount(w), rowBytes: w * 4)
            k.withUnsafeBufferPointer { kp in
                _ = vImageConvolve_PlanarF(&s, &t, nil, 0, 0, kp.baseAddress!, 1, UInt32(2 * r + 1), 0, vImage_Flags(kvImageEdgeExtend))
                _ = vImageConvolve_PlanarF(&t, &o, nil, 0, 0, kp.baseAddress!, UInt32(2 * r + 1), 1, 0, vImage_Flags(kvImageEdgeExtend))
            }
        } } }
        return Gray(w: w, h: h, v: out)
    }

    // MARK: Detection

    /// Harris corners, the strongest few in each cell of a grid so they cover the picture.
    /// `mask` (same size, true = usable) keeps corners off borders and invalid areas.
    public static func detect(_ g: Gray, maxPoints: Int = 2000, mask: [Bool]? = nil) -> [Keypoint] {
        let w = g.w, h = g.h
        guard w > 40, h > 40 else { return [] }
        let s = blur(g, sigma: 1)
        var ixx = [Float](repeating: 0, count: w * h), iyy = ixx, ixy = ixx
        s.v.withUnsafeBufferPointer { sb in
            let sp = sb.baseAddress!
            ixx.withUnsafeMutableBufferPointer { a in iyy.withUnsafeMutableBufferPointer { b in ixy.withUnsafeMutableBufferPointer { c in
                let ap = a.baseAddress!, bp = b.baseAddress!, cp = c.baseAddress!
                DispatchQueue.concurrentPerform(iterations: h - 2) { yy in
                    let y = yy + 1
                    for x in 1..<(w - 1) {
                        let i = y * w + x
                        let dx = (sp[i + 1] - sp[i - 1]) * 0.5, dy = (sp[i + w] - sp[i - w]) * 0.5
                        ap[i] = dx * dx; bp[i] = dy * dy; cp[i] = dx * dy
                    }
                }
            } } }
        }
        let a = blur(Gray(w: w, h: h, v: ixx), sigma: 1.5).v
        let b = blur(Gray(w: w, h: h, v: iyy), sigma: 1.5).v
        let c = blur(Gray(w: w, h: h, v: ixy), sigma: 1.5).v
        var R = [Float](repeating: 0, count: w * h)
        var maxR: Float = 0
        a.withUnsafeBufferPointer { ap in b.withUnsafeBufferPointer { bp in c.withUnsafeBufferPointer { cp in
            R.withUnsafeMutableBufferPointer { rp in
                for i in 0..<(w * h) {
                    let t = ap[i] + bp[i]
                    let r = ap[i] * bp[i] - cp[i] * cp[i] - 0.04 * t * t
                    rp[i] = r
                    if r > maxR { maxR = r }
                }
            }
        } } }
        let border = 18
        let cell = max(16, Int((Double(w * h) / Double(max(1, maxPoints / 4))).squareRoot()))
        let cx = (w + cell - 1) / cell, cy = (h + cell - 1) / cell
        let perCell = max(2, maxPoints / max(1, cx * cy))
        let floor = maxR * 1e-3
        var out: [Keypoint] = []
        R.withUnsafeBufferPointer { rb in
            let rp = rb.baseAddress!
            for gy in 0..<cy {
                for gx in 0..<cx {
                    var cand: [Keypoint] = []
                    let y0 = max(border, gy * cell), y1 = min(h - border, (gy + 1) * cell)
                    let x0 = max(border, gx * cell), x1 = min(w - border, (gx + 1) * cell)
                    guard y0 < y1, x0 < x1 else { continue }
                    for y in y0..<y1 {
                        for x in x0..<x1 {
                            let i = y * w + x
                            let r = rp[i]
                            guard r > floor, r >= rp[i - 1], r >= rp[i + 1], r >= rp[i - w], r >= rp[i + w] else { continue }
                            if let mask, !mask[i] { continue }
                            var peak = true
                            var dy = -2
                            while dy <= 2 && peak {
                                var dx = -2
                                while dx <= 2 {
                                    if (dx != 0 || dy != 0) && rp[i + dy * w + dx] >= r { peak = false; break }
                                    dx += 1
                                }
                                dy += 1
                            }
                            if peak { cand.append(Keypoint(x: Float(x), y: Float(y), score: r)) }
                        }
                    }
                    cand.sort { $0.score > $1.score }
                    out += cand.prefix(perCell)
                }
            }
        }
        return out
    }

    // MARK: Description

    /// The 256 BRIEF tests: pairs of offsets in a 31 × 31 patch, Gaussian around its centre (fixed seed).
    static let pattern: [(Int, Int, Int, Int)] = {
        var state: UInt64 = 0x9E3779B97F4A7C15
        func rnd() -> Double { state = state &* 6364136223846793005 &+ 1442695040888963407; return Double(state >> 11) / Double(1 << 53) }
        func gauss() -> Int {
            let u = max(rnd(), 1e-12), v = rnd()
            let g = (-2 * log(u)).squareRoot() * cos(2 * .pi * v) * 31 / 5
            return min(max(Int(g.rounded()), -15), 15)
        }
        return (0..<256).map { _ in (gauss(), gauss(), gauss(), gauss()) }
    }()

    public static func describe(_ g: Gray, _ points: [Keypoint]) -> Features {
        let s = blur(g, sigma: 2)
        var kept: [Keypoint] = [], desc: [Descriptor] = []
        let pat = pattern
        s.v.withUnsafeBufferPointer { sb in
            let sp = sb.baseAddress!
            for p in points {
                let x = Int(p.x), y = Int(p.y)
                guard x >= 16, y >= 16, x < g.w - 16, y < g.h - 16 else { continue }
                var words: (UInt64, UInt64, UInt64, UInt64) = (0, 0, 0, 0)
                let c = sp + y * g.w + x
                for i in 0..<256 {
                    let t = pat[i]
                    if c[t.1 * g.w + t.0] < c[t.3 * g.w + t.2] {
                        let bit: UInt64 = 1 << UInt64(i & 63)
                        switch i >> 6 { case 0: words.0 |= bit; case 1: words.1 |= bit; case 2: words.2 |= bit; default: words.3 |= bit }
                    }
                }
                kept.append(p); desc.append(Descriptor(a: words.0, b: words.1, c: words.2, d: words.3))
            }
        }
        return Features(points: kept, descriptors: desc)
    }

    public static func features(_ g: Gray, maxPoints: Int = 2000, mask: [Bool]? = nil) -> Features {
        describe(g, detect(g, maxPoints: maxPoints, mask: mask))
    }

    // MARK: Matching

    @inline(__always) static func hamming(_ x: Descriptor, _ y: Descriptor) -> Int {
        (x.a ^ y.a).nonzeroBitCount + (x.b ^ y.b).nonzeroBitCount + (x.c ^ y.c).nonzeroBitCount + (x.d ^ y.d).nonzeroBitCount
    }

    /// Mutual nearest neighbours passing the ratio test.
    public static func match(_ A: Features, _ B: Features, ratio: Double = 0.8, maxDistance: Int = 80) -> [Match] {
        func best(_ from: [Descriptor], _ to: [Descriptor]) -> [(Int, Int, Int)] {
            var out = [(Int, Int, Int)](repeating: (-1, 999, 999), count: from.count)
            out.withUnsafeMutableBufferPointer { o in
                let op = o.baseAddress!
                from.withUnsafeBufferPointer { fb in to.withUnsafeBufferPointer { tb in
                    let fp = fb.baseAddress!, tp = tb.baseAddress!, n = tb.count
                    DispatchQueue.concurrentPerform(iterations: max(1, fb.count)) { i in
                        guard i < fb.count else { return }
                        let q = fp[i]
                        var b1 = 999, b2 = 999, bi = -1
                        for j in 0..<n {
                            let t = tp[j]
                            let d = (q.a ^ t.a).nonzeroBitCount + (q.b ^ t.b).nonzeroBitCount + (q.c ^ t.c).nonzeroBitCount + (q.d ^ t.d).nonzeroBitCount
                            if d < b1 { b2 = b1; b1 = d; bi = j } else if d < b2 { b2 = d }
                        }
                        op[i] = (bi, b1, b2)
                    }
                } }
            }
            return out
        }
        guard !A.descriptors.isEmpty, !B.descriptors.isEmpty else { return [] }
        let ab = best(A.descriptors, B.descriptors), ba = best(B.descriptors, A.descriptors)
        var out: [Match] = []
        for (i, m) in ab.enumerated() where m.0 >= 0 {
            guard m.1 <= maxDistance, Double(m.1) < ratio * Double(m.2), ba[m.0].0 == i else { continue }
            out.append(Match(a: i, b: m.0, distance: m.1))
        }
        return out
    }

    // MARK: Homographies

    /// The homography taking `src` points to `dst` points (least squares, Hartley-normalised DLT).
    public static func homography(_ src: [(Double, Double)], _ dst: [(Double, Double)]) -> Matrix3? {
        guard src.count >= 4, src.count == dst.count else { return nil }
        func norm(_ p: [(Double, Double)]) -> Matrix3 {
            let n = Double(p.count)
            let mx = p.reduce(0) { $0 + $1.0 } / n, my = p.reduce(0) { $0 + $1.1 } / n
            let d = p.reduce(0) { $0 + (($1.0 - mx) * ($1.0 - mx) + ($1.1 - my) * ($1.1 - my)).squareRoot() } / n
            let s = d > 0 ? 2.0.squareRoot() / d : 1
            return Matrix3([s, 0, -s * mx, 0, s, -s * my, 0, 0, 1])
        }
        let T1 = norm(src), T2 = norm(dst)
        var ata = [Double](repeating: 0, count: 81)
        for k in 0..<src.count {
            let a = T1.apply(src[k].0, src[k].1), b = T2.apply(dst[k].0, dst[k].1)
            let (x, y, u, v) = (a.x, a.y, b.x, b.y)
            let r1: [Double] = [-x, -y, -1, 0, 0, 0, u * x, u * y, u]
            let r2: [Double] = [0, 0, 0, -x, -y, -1, v * x, v * y, v]
            for i in 0..<9 { for j in 0..<9 { ata[i * 9 + j] += r1[i] * r1[j] + r2[i] * r2[j] } }
        }
        let (vals, vecs) = MergeMath.symmetricEigen(ata, n: 9)
        guard let minI = vals.indices.min(by: { vals[$0] < vals[$1] }) else { return nil }
        let h = (0..<9).map { vecs[$0 * 9 + minI] }
        let H = T2.inverse() * Matrix3(h) * T1
        guard abs(H.m[8]) > 1e-12 else { return nil }
        return Matrix3(H.m.map { $0 / H.m[8] })
    }

    /// The exact homography through four point pairs (h₃₃ = 1, an 8 × 8 solve): RANSAC's sample model.
    static func homography4(_ src: [(Double, Double)], _ dst: [(Double, Double)]) -> Matrix3? {
        var A = [Double](repeating: 0, count: 64), b = [Double](repeating: 0, count: 8)
        for k in 0..<4 {
            let (x, y) = src[k], (u, v) = dst[k]
            let r1 = 2 * k * 8, r2 = (2 * k + 1) * 8
            A[r1] = x; A[r1 + 1] = y; A[r1 + 2] = 1; A[r1 + 6] = -u * x; A[r1 + 7] = -u * y; b[2 * k] = u
            A[r2 + 3] = x; A[r2 + 4] = y; A[r2 + 5] = 1; A[r2 + 6] = -v * x; A[r2 + 7] = -v * y; b[2 * k + 1] = v
        }
        guard let h = MergeMath.solve(A, b, n: 8), h.allSatisfy({ $0.isFinite }) else { return nil }
        return Matrix3(h + [1])
    }

    public struct RansacResult: Sendable { public var H: Matrix3; public var inliers: [Int] }

    /// RANSAC for a homography between matched points; `threshold` in pixels of `dst`.
    public static func ransacHomography(_ src: [(Double, Double)], _ dst: [(Double, Double)],
                                        threshold: Double = 3, iterations: Int = 2000, seed: UInt64 = 7) -> RansacResult? {
        let n = src.count
        guard n >= 4 else { return nil }
        var state = seed
        func rnd(_ k: Int) -> Int { state = state &* 6364136223846793005 &+ 1442695040888963407; return Int((state >> 33) % UInt64(k)) }
        var bestInliers: [Int] = []
        var iters = iterations, i = 0
        let t2 = threshold * threshold
        while i < iters {
            i += 1
            var idx: [Int] = []
            while idx.count < 4 { let r = rnd(n); if !idx.contains(r) { idx.append(r) } }
            guard let H = homography4(idx.map { src[$0] }, idx.map { dst[$0] }) else { continue }
            var inl: [Int] = []
            for k in 0..<n {
                let p = H.apply(src[k].0, src[k].1)
                guard p.w > 0 else { continue }
                let dx = p.x - dst[k].0, dy = p.y - dst[k].1
                if dx * dx + dy * dy < t2 { inl.append(k) }
            }
            if inl.count > bestInliers.count {
                bestInliers = inl
                let ratio = Double(inl.count) / Double(n)
                let need = log(0.001) / log(max(1e-9, 1 - pow(ratio, 4)))
                iters = min(iterations, max(50, Int(need.rounded(.up))))
            }
        }
        guard bestInliers.count >= 8, var H = homography(bestInliers.map { src[$0] }, bestInliers.map { dst[$0] }) else { return nil }
        // one more round with the refined model
        var inl: [Int] = []
        for k in 0..<n {
            let p = H.apply(src[k].0, src[k].1)
            let dx = p.x - dst[k].0, dy = p.y - dst[k].1
            if p.w > 0, dx * dx + dy * dy < t2 { inl.append(k) }
        }
        if inl.count >= bestInliers.count, let H2 = homography(inl.map { src[$0] }, inl.map { dst[$0] }) { H = H2; bestInliers = inl }
        return RansacResult(H: H, inliers: bestInliers)
    }
}

/// Small dense linear algebra for Photo Merge.
public enum MergeMath {
    /// Eigen-decomposition of a symmetric n × n matrix (row-major) by cyclic Jacobi rotations.
    /// Returns eigenvalues and the eigenvectors as the columns of a row-major n × n matrix.
    public static func symmetricEigen(_ m: [Double], n: Int) -> ([Double], [Double]) {
        var a = m
        var v = [Double](repeating: 0, count: n * n)
        for i in 0..<n { v[i * n + i] = 1 }
        for _ in 0..<60 {
            var off = 0.0
            for p in 0..<n { for q in (p + 1)..<n { off += a[p * n + q] * a[p * n + q] } }
            if off < 1e-22 { break }
            for p in 0..<n {
                for q in (p + 1)..<n {
                    let apq = a[p * n + q]
                    guard abs(apq) > 1e-300 else { continue }
                    let theta = (a[q * n + q] - a[p * n + p]) / (2 * apq)
                    let t = (theta >= 0 ? 1 : -1) / (abs(theta) + (theta * theta + 1).squareRoot())
                    let c = 1 / (t * t + 1).squareRoot(), s = t * c
                    for k in 0..<n {
                        let akp = a[k * n + p], akq = a[k * n + q]
                        a[k * n + p] = c * akp - s * akq; a[k * n + q] = s * akp + c * akq
                    }
                    for k in 0..<n {
                        let apk = a[p * n + k], aqk = a[q * n + k]
                        a[p * n + k] = c * apk - s * aqk; a[q * n + k] = s * apk + c * aqk
                    }
                    for k in 0..<n {
                        let vkp = v[k * n + p], vkq = v[k * n + q]
                        v[k * n + p] = c * vkp - s * vkq; v[k * n + q] = s * vkp + c * vkq
                    }
                }
            }
        }
        return ((0..<n).map { a[$0 * n + $0] }, v)
    }

    /// Solves A x = b (n × n, row-major) by Gaussian elimination with partial pivoting.
    public static func solve(_ A: [Double], _ b: [Double], n: Int) -> [Double]? {
        var a = A, x = b
        for c in 0..<n {
            var piv = c
            for r in (c + 1)..<n where abs(a[r * n + c]) > abs(a[piv * n + c]) { piv = r }
            guard abs(a[piv * n + c]) > 1e-15 else { return nil }
            if piv != c {
                for k in 0..<n { a.swapAt(c * n + k, piv * n + k) }
                x.swapAt(c, piv)
            }
            for r in (c + 1)..<n {
                let f = a[r * n + c] / a[c * n + c]
                if f == 0 { continue }
                for k in c..<n { a[r * n + k] -= f * a[c * n + k] }
                x[r] -= f * x[c]
            }
        }
        for c in stride(from: n - 1, through: 0, by: -1) {
            var s = x[c]
            for k in (c + 1)..<n { s -= a[c * n + k] * x[k] }
            x[c] = s / a[c * n + c]
        }
        return x
    }
}
