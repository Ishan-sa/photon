import CoreGraphics
import Foundation

/// From the points pictures share, where each one goes so that all of them meet. One picture, the
/// reference, stays; what the others may do depends on the projection:
///
/// - Reposition: move. Collage: move, turn and resize.
/// - Perspective: any flat map (a homography). When the pictures were taken by turning a camera,
///   Photo Merge's camera model (PhotoMergePanoSolve.swift) gives the maps instead: it has three
///   numbers per picture and not eight, so a picture that shares only its edge isn't bent by chance.
/// - Cylindrical and Spherical: that camera model, unrolled.
struct AlignSolver {
    enum Model: Sendable { case move, similar, flat, turned(cylinder: Bool) }

    var boxes: [CGRect]
    var pairs: [AlignMatcher.Pair]
    let n: Int

    init(boxes: [CGRect], pairs: [AlignMatcher.Pair]) {
        self.boxes = boxes; n = boxes.count
        // at most 150 points a pair, spread over it, so that no pair outweighs the rest
        self.pairs = pairs.map { p in
            var p = p
            let m = p.p.count
            guard m > 150 else { return p }
            let keep = (0..<150).map { $0 * m / 150 }
            p.p = keep.map { p.p[$0] }; p.q = keep.map { p.q[$0] }
            return p
        }
    }

    // MARK: Who meets whom

    /// The pictures joined to `i` through others.
    func group(of i: Int) -> Set<Int> {
        var seen: Set<Int> = [i], next = [i]
        while let k = next.popLast() {
            for p in pairs where p.i == k || p.j == k { let o = p.i == k ? p.j : p.i; if seen.insert(o).inserted { next.append(o) } }
        }
        return seen
    }

    /// The largest group's middle: the picture with the fewest steps to the farthest of the others, then the most in common.
    func bestReference() -> Int {
        var best = 0, score = (-1, 0, 0)
        for i in 0..<n {
            let g = group(of: i)
            var far = 0, seen: Set<Int> = [i], ring = [i]
            while seen.count < g.count {
                far += 1
                var next: [Int] = []
                for k in ring { for p in pairs where p.i == k || p.j == k { let o = p.i == k ? p.j : p.i; if seen.insert(o).inserted { next.append(o) } } }
                ring = next
            }
            let shared = pairs.reduce(0) { $0 + ($1.i == i || $1.j == i ? $1.p.count : 0) }
            if (g.count, -far, shared) > score { score = (g.count, -far, shared); best = i }
        }
        return best
    }

    // MARK: Flat maps

    /// Each picture's map onto the reference's canvas along the strongest pairs; nil for those that don't meet it.
    func chained(to ref: Int) -> [Matrix3?] {
        var out = [Matrix3?](repeating: nil, count: n)
        out[ref] = .identity
        var left = pairs.sorted { $0.p.count > $1.p.count }
        while let k = left.firstIndex(where: { (out[$0.i] != nil) != (out[$0.j] != nil) }) {
            let p = left.remove(at: k)
            if let h = out[p.j] { out[p.i] = h * p.H } else if let h = out[p.i] { out[p.j] = h * p.H.inverse() }
        }
        return out
    }

    /// Homographies: from the chain, each fitted again and again to where its neighbours put the shared points.
    func flat(to ref: Int) -> [Matrix3?] {
        var H = chained(to: ref)
        guard H.compactMap({ $0 }).count > 2 else { return H }
        for _ in 0..<40 {
            var moved = 0.0
            for k in 0..<n where k != ref {
                guard let old = H[k] else { continue }
                var from: [(Double, Double)] = [], to: [(Double, Double)] = []
                for p in pairs where p.i == k || p.j == k {
                    let (mine, theirs, o) = p.i == k ? (p.p, p.q, p.j) : (p.q, p.p, p.i)
                    guard let h = H[o] else { continue }
                    for (a, b) in zip(mine, theirs) { let c = h.apply(b.0, b.1); if c.w > 0 { from.append(a); to.append((c.x, c.y)) } }
                }
                guard let new = MergeFeatures.homography(from, to) else { continue }
                for c in Self.corners(boxes[k]) { let a = old.apply(c.0, c.1), b = new.apply(c.0, c.1); moved = max(moved, hypot(a.x - b.x, a.y - b.y)) }
                H[k] = new
            }
            if moved < 0.002 { break }
        }
        return H
    }

    /// Moves (and turns and sizes, when `similar`) by least squares over every pair at once.
    func rigid(to ref: Int, similar: Bool) -> [Matrix3?] {
        let g = group(of: ref), free = g.filter { $0 != ref }.sorted(), w = similar ? 4 : 2
        var out = [Matrix3?](repeating: nil, count: n)
        out[ref] = .identity
        guard !free.isEmpty else { return out }
        // round the reference's middle, in units of its size, so the equations are well behaved
        let mid = (Double(boxes[ref].midX), Double(boxes[ref].midY)), unit = Double(max(boxes[ref].width, boxes[ref].height, 1))
        let N = free.count * w
        var A = [Double](repeating: 0, count: N * N), b = [Double](repeating: 0, count: N)
        func at(_ k: Int) -> Int? { free.firstIndex(of: k).map { $0 * w } }
        // x' = a x − b y + tx, y' = b x + a y + ty; the rows' unknowns and what is known already
        func terms(_ k: Int, _ x: Double, _ y: Double, _ sign: Double, _ rx: inout [(Int, Double)], _ ry: inout [(Int, Double)], _ cx: inout Double, _ cy: inout Double) {
            guard let o = at(k) else { cx += sign * x; cy += sign * y; return }
            if similar {
                rx += [(o, sign * x), (o + 1, -sign * y), (o + 2, sign)]; ry += [(o, sign * y), (o + 1, sign * x), (o + 3, sign)]
            } else { rx.append((o, sign)); ry.append((o + 1, sign)); cx += sign * x; cy += sign * y }
        }
        for p in pairs where g.contains(p.i) {
            for (s, t) in zip(p.p, p.q) {
                var rx: [(Int, Double)] = [], ry: [(Int, Double)] = [], cx = 0.0, cy = 0.0
                terms(p.i, (s.0 - mid.0) / unit, (s.1 - mid.1) / unit, 1, &rx, &ry, &cx, &cy)
                terms(p.j, (t.0 - mid.0) / unit, (t.1 - mid.1) / unit, -1, &rx, &ry, &cx, &cy)
                for (r, c) in [(rx, cx), (ry, cy)] {
                    for (i, v) in r { b[i] -= v * c; for (j, u) in r { A[i * N + j] += v * u } }
                }
            }
        }
        guard let x = MergeMath.solve(A, b, n: N) else { return out }
        for (k, i) in free.enumerated() {
            let v = Array(x[(k * w)..<(k * w + w)])
            let (a, c, tx, ty) = similar ? (v[0], v[1], v[2] * unit, v[3] * unit) : (1, 0, v[0] * unit, v[1] * unit)
            out[i] = Matrix3([a, -c, tx + mid.0 - a * mid.0 + c * mid.1, c, a, ty + mid.1 - c * mid.0 - a * mid.1, 0, 0, 1])
        }
        return out
    }

    // MARK: A camera that turns

    struct Cameras {
        /// By picture; nil for those not joined to the reference.
        var cams: [PanoMerge.Cam?]
        var ref: Int
        /// Canvas px at each picture's own (0, 0).
        var at: [CGPoint]

        func ray(_ i: Int, _ p: CGPoint) -> (Double, Double, Double)? { cams[i].map { $0.ray(Double(p.x - at[i].x), Double(p.y - at[i].y)) } }

        /// The flat map onto the reference's own picture plane.
        func flat(_ i: Int) -> Matrix3? {
            guard let a = cams[i], let b = cams[ref] else { return nil }
            func K(_ c: PanoMerge.Cam, _ o: CGPoint) -> Matrix3 { PanoSolver.K(c.f, (c.cx + Double(o.x), c.cy + Double(o.y))) }
            let H = K(b, at[ref]) * PanoSolver.transpose(b.R) * a.R * K(a, at[i]).inverse()
            return H.normalized
        }

        /// Onto the unrolled cylinder or sphere; the reference's middle stays where it is.
        func unrolled(_ i: Int, cylinder: Bool) -> ((CGPoint) -> CGPoint?)? {
            guard let a = cams[i], let b = cams[ref] else { return nil }
            let way: PanoMergeOptions.Projection = cylinder ? .cylindrical : .spherical
            guard let c0 = PanoMerge.project(b.ray(b.cx, b.cy), way), let mine = PanoMerge.project(a.ray(a.cx, a.cy), way) else { return nil }
            // the short way round from the reference
            let u = c0.0 + (mine.0 - c0.0).remainder(dividingBy: 2 * .pi), o = at[i], f = b.f
            let to = (Double(at[ref].x) + b.cx, Double(at[ref].y) + b.cy)
            return { p in
                guard let uv = PanoMerge.project(a.ray(Double(p.x - o.x), Double(p.y - o.y)), way) else { return nil }
                return CGPoint(x: to.0 + f * (u + (uv.0 - u).remainder(dividingBy: 2 * .pi) - c0.0), y: to.1 + f * (uv.1 - c0.1))
            }
        }
    }

    /// The turning camera that fits the reference's group.
    func cameras(ref: Int, focal35: Double? = nil, straightened: Bool) -> Cameras? {
        let g = group(of: ref).sorted()
        guard g.count > 1 else { return nil }
        let place = Dictionary(uniqueKeysWithValues: g.enumerated().map { ($1, $0) })
        let ps = pairs.compactMap { p -> PanoSolver.PairMatches? in
            guard let i = place[p.i], let j = place[p.j] else { return nil }
            func own(_ v: [(Double, Double)], _ k: Int) -> [(Double, Double)] { v.map { ($0.0 - Double(boxes[k].minX), $0.1 - Double(boxes[k].minY)) } }
            func T(_ k: Int, _ s: Double) -> Matrix3 { Matrix3.translate(s * Double(boxes[k].minX), s * Double(boxes[k].minY)) }
            return PanoSolver.PairMatches(i: i, j: j, p: own(p.p, p.i), q: own(p.q, p.j), H: T(p.j, -1) * p.H * T(p.i, 1))
        }
        let sizes = g.map { (Int(boxes[$0].width.rounded()), Int(boxes[$0].height.rounded())) }
        guard let s = try? PanoSolver.solve(pairs: ps, sizes: sizes, centres: g.map { (Double(boxes[$0].width) / 2, Double(boxes[$0].height) / 2) },
                                            focal35: focal35, straightened: straightened), s.focal.isFinite else { return nil }
        var cams = [PanoMerge.Cam?](repeating: nil, count: n)
        for (k, i) in g.enumerated() {
            cams[i] = PanoMerge.Cam(R: s.cameras[k].R, f: s.focal, cx: s.cameras[k].cx, cy: s.cameras[k].cy, w: Double(boxes[i].width), h: Double(boxes[i].height))
        }
        return Cameras(cams: cams, ref: ref, at: boxes.map(\.origin))
    }

    // MARK: How well

    /// How far apart the shared points still are (root mean square, canvas px).
    func apart(_ map: (Int, CGPoint) -> CGPoint?) -> Double {
        var sum = 0.0, c = 0
        for p in pairs {
            for (s, t) in zip(p.p, p.q) {
                guard let a = map(p.i, CGPoint(x: s.0, y: s.1)), let b = map(p.j, CGPoint(x: t.0, y: t.1)) else { continue }
                let d = Double(hypot(a.x - b.x, a.y - b.y))
                sum += d * d; c += 1
            }
        }
        return c > 0 ? (sum / Double(c)).squareRoot() : 0
    }

    static func corners(_ r: CGRect) -> [(Double, Double)] {
        [(Double(r.minX), Double(r.minY)), (Double(r.maxX), Double(r.minY)), (Double(r.maxX), Double(r.maxY)), (Double(r.minX), Double(r.maxY))]
    }
}
