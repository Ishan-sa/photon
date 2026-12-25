import CoreGraphics
import CoreImage
import Foundation

// How Auto-Align Layers finds where two pictures of the same thing meet, to a small part of a pixel:
//
// 1. On small pictures: Photo Merge's corners, descriptors and RANSAC (PhotoMergeFeatures.swift).
//    Its descriptors take a turn of about 15°; a picture nothing matches is tried again turned and
//    resized.
// 2. Then up a pyramid of larger ones: every corner is followed from one picture into the other by
//    Lucas and Kanade's method, a 21 px patch at a time. Each patch has its own brightness and
//    contrast, so bracketed exposures line up as well as equal ones, and the corners no longer have
//    to be whole pixels. What doesn't look alike there (something that moved, out of focus) is left out.

/// A layer's picture as the matching sees it: grey, at several sizes, and where it is on the canvas.
struct AlignPicture: Sendable {
    struct Level: Sendable {
        var g: MergeFeatures.Gray
        /// Where the picture is (nil: everywhere).
        var inside: [Bool]?
        /// Pixels per canvas px.
        var k: Double
    }
    /// Canvas px at the picture's top left corner.
    var origin: CGPoint
    /// What isn't transparent, canvas px.
    var box: CGRect
    /// Largest first.
    var levels: [Level]
    var features: MergeFeatures.Features

    /// A pixel's centre on the canvas, and back.
    func canvas(_ x: Double, _ y: Double, _ l: Int) -> (Double, Double) {
        (Double(origin.x) + (x + 0.5) / levels[l].k, Double(origin.y) + (y + 0.5) / levels[l].k)
    }
    func pixel(_ p: (Double, Double), _ l: Int) -> (Double, Double) {
        ((p.0 - Double(origin.x)) * levels[l].k - 0.5, (p.1 - Double(origin.y)) * levels[l].k - 0.5)
    }

    static let coarseEdge = 1100

    /// `image` is in linear light, its extent from (0, 0), `scale` pixels to a canvas px, with its top left corner at `origin`.
    /// nil when there is nothing in it.
    init?(_ image: CIImage, scale: Double, origin: CGPoint) {
        let px = MergePixels(image)
        let w = px.w, h = px.h, n = w * h
        var x0 = w, x1 = -1, y0 = h, y1 = -1, holes = false
        px.px.withUnsafeBufferPointer { b in
            for y in 0..<h {
                for x in 0..<w {
                    if b[(y * w + x) * 4 + 3] > 0.99 {
                        if x < x0 { x0 = x }; if x > x1 { x1 = x }
                        if y < y0 { y0 = y }; if y > y1 { y1 = y }
                    } else { holes = true }
                }
            }
        }
        guard x1 > x0, y1 > y0 else { return nil }
        self.origin = origin
        box = CGRect(x: Double(origin.x) + Double(x0) / scale, y: Double(origin.y) + Double(y0) / scale,
                     width: Double(x1 - x0 + 1) / scale, height: Double(y1 - y0 + 1) / scale)
        var inside = holes ? [Bool](repeating: false, count: n) : nil
        if holes { px.px.withUnsafeBufferPointer { b in inside!.withUnsafeMutableBufferPointer { o in for i in 0..<n { o[i] = b[i * 4 + 3] > 0.99 } } } }
        // the middle tone at 18%, so dark and bright pictures use the same range
        var lums: [Float] = []
        lums.reserveCapacity(n / 7 + 1)
        var i = 0
        while i < n { if inside?[i] ?? true { lums.append(px.lum(i)) }; i += 7 }
        let mid = HDRMerge.median(lums)
        // a little smoother than it is: bilinear reading between pixels is then as good at a half pixel as on one
        levels = [Level(g: MergeFeatures.blur(MergeFeatures.Gray(px, gain: mid > 1e-5 ? 0.18 / mid : 1), sigma: 0.7), inside: inside, k: scale)]
        while max(levels.last!.g.w, levels.last!.g.h) > Self.coarseEdge { levels.append(Self.halved(levels.last!)) }
        let c = levels.last!
        features = MergeFeatures.features(c.g, maxPoints: 2500, mask: Self.wellInside(c))
    }

    static func halved(_ l: Level) -> Level {
        let w = l.g.w, ow = max(1, l.g.w / 2), oh = max(1, l.g.h / 2)
        var v = [Float](repeating: 0, count: ow * oh)
        l.g.v.withUnsafeBufferPointer { s in v.withUnsafeMutableBufferPointer { o in
            for y in 0..<oh { for x in 0..<ow {
                let a = 2 * y * w + 2 * x
                o[y * ow + x] = (s[a] + s[a + 1] + s[a + w] + s[a + w + 1]) * 0.25
            } }
        } }
        var ins: [Bool]?
        if let f = l.inside {
            var m = [Bool](repeating: false, count: ow * oh)
            f.withUnsafeBufferPointer { s in m.withUnsafeMutableBufferPointer { o in
                for y in 0..<oh { for x in 0..<ow { let a = 2 * y * w + 2 * x; o[y * ow + x] = s[a] && s[a + 1] && s[a + w] && s[a + w + 1] } }
            } }
            ins = m
        }
        return Level(g: MergeFeatures.Gray(w: ow, h: oh, v: v), inside: ins, k: l.k / 2)
    }

    /// Far enough from the transparent parts that their edge isn't taken for detail.
    static func wellInside(_ l: Level) -> [Bool]? {
        l.inside.map { PanoMerge.insideDistance($0, w: l.g.w, h: l.g.h).map { $0 > 12 } }
    }
}

enum AlignMatcher {
    /// What two pictures have in common: the same points in both (canvas px, where the layers are now).
    struct Pair: Sendable {
        var i: Int, j: Int
        var p: [(Double, Double)], q: [(Double, Double)]
        /// i's canvas px → j's.
        var H: Matrix3
        /// How far the points are from it (root mean square, canvas px).
        var rms: Double
        /// The share of the smaller picture that is in both.
        var overlap: Double
    }

    static let fewest = 12

    static func pair(_ a: AlignPicture, _ b: AlignPicture, _ i: Int, _ j: Int, turned: Bool = false) -> Pair? {
        guard let H = turned ? turnedStart(a, b) : start(a, b) else { return nil }
        return refine(a, b, i, j, from: H)
    }

    // MARK: Roughly

    private static func rough(_ fa: [(Double, Double)], _ fb: [(Double, Double)], least: Double) -> (H: Matrix3, count: Int)? {
        guard fa.count >= fewest, let r = MergeFeatures.ransacHomography(fa, fb, threshold: 3, iterations: 3000),
              r.inliers.count >= fewest, Double(r.inliers.count) >= least * Double(fa.count) else { return nil }
        return (r.H, r.inliers.count)
    }

    /// Coarse pixels to coarse pixels, as canvas px to canvas px.
    private static func onCanvas(_ H: Matrix3, _ a: AlignPicture, _ b: AlignPicture) -> Matrix3 {
        func up(_ p: AlignPicture) -> Matrix3 {
            let k = p.levels.last!.k
            return Matrix3([1 / k, 0, Double(p.origin.x) + 0.5 / k, 0, 1 / k, Double(p.origin.y) + 0.5 / k, 0, 0, 1])
        }
        return up(b) * H * up(a).inverse()
    }

    private static func start(_ a: AlignPicture, _ b: AlignPicture) -> Matrix3? {
        let m = MergeFeatures.match(a.features, b.features)
        let p = m.map { (Double(a.features.points[$0.a].x), Double(a.features.points[$0.a].y)) }
        let q = m.map { (Double(b.features.points[$0.b].x), Double(b.features.points[$0.b].y)) }
        if let r = rough(p, q, least: 0.12) { return onCanvas(r.H, a, b) }
        // soft pictures have few corners: Vision looks at all of them
        let ga = a.levels.last!, gb = b.levels.last!
        guard ga.inside == nil, gb.inside == nil else { return nil }
        return HDRMerge.visionHomography(ga.g, gb.g).map { onCanvas($0, a, b) }
    }

    /// The same with `a` turned and resized: what a phone held on its side, or a longer lens, does to it.
    private static func turnedStart(_ a: AlignPicture, _ b: AlignPicture) -> Matrix3? {
        let c = a.levels.last!
        var best: (H: Matrix3, count: Int)?
        for scale in [1.0, 0.67, 1.5] {
            for step in 0..<12 {
                if scale == 1, step == 0 { continue }
                let t = Double(step) * .pi / 6
                let (g, m, back) = turned(c, by: t, scale: scale)
                let f = MergeFeatures.features(g, maxPoints: 2000, mask: m)
                let hits = MergeFeatures.match(f, b.features)
                let p = hits.map { h -> (Double, Double) in let q = back.apply(Double(f.points[h.a].x), Double(f.points[h.a].y)); return (q.x, q.y) }
                let q = hits.map { (Double(b.features.points[$0.b].x), Double(b.features.points[$0.b].y)) }
                if let r = rough(p, q, least: 0.12), r.count > best?.count ?? 0 { best = r }
                if let n = best?.count, n > 150 { return onCanvas(best!.H, a, b) }
            }
        }
        return best.map { onCanvas($0.H, a, b) }
    }

    /// A picture turned by `t` and resized, where it is in it, and its pixels → the picture's own.
    static func turned(_ l: AlignPicture.Level, by t: Double, scale s: Double) -> (MergeFeatures.Gray, [Bool], Matrix3) {
        let w = l.g.w, h = l.g.h, c = cos(t) * s, d = sin(t) * s
        let ow = Int((abs(c) * Double(w) + abs(d) * Double(h)).rounded(.up)), oh = Int((abs(d) * Double(w) + abs(c) * Double(h)).rounded(.up))
        let there = Matrix3([c, -d, Double(ow) / 2 - (c * Double(w) - d * Double(h)) / 2, d, c, Double(oh) / 2 - (d * Double(w) + c * Double(h)) / 2, 0, 0, 1])
        let back = there.inverse(), m = back.m
        let src = s < 1 ? MergeFeatures.blur(l.g, sigma: 0.7).v : l.g.v
        var v = [Float](repeating: 0.5, count: ow * oh), inside = [Bool](repeating: false, count: ow * oh)
        src.withUnsafeBufferPointer { sb in v.withUnsafeMutableBufferPointer { o in inside.withUnsafeMutableBufferPointer { ib in
            for y in 0..<oh { for x in 0..<ow {
                let X = m[0] * Double(x) + m[1] * Double(y) + m[2], Y = m[3] * Double(x) + m[4] * Double(y) + m[5]
                guard X >= 0, Y >= 0, X < Double(w - 1), Y < Double(h - 1) else { continue }
                let xi = Int(X), yi = Int(Y), fx = Float(X - Double(xi)), fy = Float(Y - Double(yi)), i = yi * w + xi
                if let ins = l.inside, !ins[i] { continue }
                o[y * ow + x] = (sb[i] * (1 - fx) + sb[i + 1] * fx) * (1 - fy) + (sb[i + w] * (1 - fx) + sb[i + w + 1] * fx) * fy
                ib[y * ow + x] = true
            } }
        } } }
        return (MergeFeatures.Gray(w: ow, h: oh, v: v), PanoMerge.insideDistance(inside, w: ow, h: oh).map { $0 > 12 }, back)
    }

    // MARK: To part of a pixel

    static func refine(_ a: AlignPicture, _ b: AlignPicture, _ i: Int, _ j: Int, from H0: Matrix3) -> Pair? {
        var H = H0
        var found: (p: [(Double, Double)], q: [(Double, Double)], rms: Double)?
        let deep = min(a.levels.count, b.levels.count)
        // from the smallest picture to the largest; the smallest twice, as RANSAC's whole pixels are only roughly right
        let steps = [1, 1] + (deep > 1 ? Array(2...deep) : [])
        for (n, up) in steps.enumerated() {
            let la = a.levels.count - up, lb = b.levels.count - up
            guard let r = follow(a, la, b, lb, H, reach: n == 0 ? 5 : 3) else { if found == nil { return nil }; break }
            H = r.H; found = (r.p, r.q, r.rms)
        }
        guard let f = found else { return nil }
        return Pair(i: i, j: j, p: f.p, q: f.q, H: H, rms: f.rms, overlap: overlap(a.box, b.box, H))
    }

    static func overlap(_ a: CGRect, _ b: CGRect, _ H: Matrix3) -> Double {
        var n = 0
        for y in 0..<20 { for x in 0..<20 {
            let p = H.apply(Double(a.minX) + (Double(x) + 0.5) / 20 * Double(a.width), Double(a.minY) + (Double(y) + 0.5) / 20 * Double(a.height))
            if p.w > 0, b.contains(CGPoint(x: p.x, y: p.y)) { n += 1 }
        } }
        return min(1, Double(n) / 400 * Double(a.width * a.height) / max(1, Double(min(a.width * a.height, b.width * b.height))))
    }

    /// Every corner of `a` that `H` puts in `b`, followed there, and the map through those that agree.
    static func follow(_ a: AlignPicture, _ la: Int, _ b: AlignPicture, _ lb: Int, _ H: Matrix3, reach: Double)
        -> (H: Matrix3, p: [(Double, Double)], q: [(Double, Double)], rms: Double)? {
        let A = a.levels[la], B = b.levels[lb], coarse = a.levels.count - 1
        // canvas px between the two, as pixels between the two levels
        let U = Matrix3([1 / A.k, 0, Double(a.origin.x) + 0.5 / A.k, 0, 1 / A.k, Double(a.origin.y) + 0.5 / A.k, 0, 0, 1])
        let V = Matrix3([B.k, 0, -Double(b.origin.x) * B.k - 0.5, 0, B.k, -Double(b.origin.y) * B.k - 0.5, 0, 0, 1])
        let M = V * H * U
        let r = Self.radius
        var spots: [(x: Int, y: Int, q: (Double, Double))] = []
        for f in a.features.points {
            let c = a.pixel(a.canvas(Double(f.x), Double(f.y), coarse), la)
            let x = Int(c.0.rounded()), y = Int(c.1.rounded())
            guard x > r, y > r, x < A.g.w - r - 1, y < A.g.h - r - 1 else { continue }
            let q = M.apply(Double(x), Double(y))
            guard q.w > 0, q.x > Double(r) + 2, q.y > Double(r) + 2, q.x < Double(B.g.w - r) - 3, q.y < Double(B.g.h - r) - 3 else { continue }
            if let m = A.inside, !corners(m, A.g.w, A.g.h, Double(x), Double(y)) { continue }
            if let m = B.inside, !corners(m, B.g.w, B.g.h, q.x, q.y) { continue }
            spots.append((x, y, (q.x, q.y)))
        }
        // the features come in rows of cells, so every nth covers the picture
        let most = 600
        if spots.count > most { let s = Double(spots.count) / Double(most); spots = (0..<most).map { spots[Int(Double($0) * s)] } }
        guard spots.count >= fewest else { return nil }
        let there = spots
        var got = [(Double, Double)?](repeating: nil, count: there.count)
        A.g.v.withUnsafeBufferPointer { av in B.g.v.withUnsafeBufferPointer { bv in got.withUnsafeMutableBufferPointer { out in
            nonisolated(unsafe) let o = out.baseAddress!, ap = av.baseAddress!, bp = bv.baseAddress!
            DispatchQueue.concurrentPerform(iterations: there.count) { n in
                let s = there[n]
                let t = M.tangent(at: CGPoint(x: s.x, y: s.y))
                o[n] = track(ap, A.g.w, s.x, s.y, bp, B.g.w, B.g.h, s.q, (Double(t.a), Double(t.c), Double(t.b), Double(t.d)), reach: reach)
            }
        } } }
        var p: [(Double, Double)] = [], q: [(Double, Double)] = []
        for (n, g) in got.enumerated() { if let g { p.append(a.canvas(Double(there[n].x), Double(there[n].y), la)); q.append(b.canvas(g.0, g.1, lb)) } }
        guard p.count >= fewest else { return nil }
        // the map most of them agree on, then only those that agree as well as the typical one does
        let px = 1 / B.k
        guard let first = MergeFeatures.ransacHomography(p, q, threshold: 1.5 * px, iterations: 1500), first.inliers.count >= fewest,
              Double(first.inliers.count) >= 0.3 * Double(p.count) else { return nil }
        var fit = first.H, keep = first.inliers
        for _ in 0..<4 {
            let e = p.indices.map { n -> Double in let c = fit.apply(p[n].0, p[n].1); return c.w > 0 ? hypot(c.x - q[n].0, c.y - q[n].1) : .infinity }
            let mid = keep.map { e[$0] }.sorted()[keep.count / 2]
            let limit = min(1.5 * px, max(0.12 * px, 3 * mid))
            let now = p.indices.filter { e[$0] < limit }
            guard now.count >= fewest, let h = MergeFeatures.homography(now.map { p[$0] }, now.map { q[$0] }) else { break }
            fit = h
            if now == keep { break }
            keep = now
        }
        let kp = keep.map { p[$0] }, kq = keep.map { q[$0] }
        let sum = kp.indices.reduce(0.0) { let c = fit.apply(kp[$1].0, kp[$1].1); return $0 + (c.x - kq[$1].0) * (c.x - kq[$1].0) + (c.y - kq[$1].1) * (c.y - kq[$1].1) }
        return (fit, kp, kq, (sum / Double(kp.count)).squareRoot())
    }

    static let radius = 10

    private static func corners(_ m: [Bool], _ w: Int, _ h: Int, _ x: Double, _ y: Double) -> Bool {
        let r = radius + 2
        for dy in [-r, 0, r] { for dx in [-r, 0, r] {
            let X = Int(x.rounded()) + dx, Y = Int(y.rounded()) + dy
            guard X >= 0, Y >= 0, X < w, Y < h, m[Y * w + X] else { return false }
        } }
        return true
    }

    /// Where the patch round (x, y) of `a` is in `b`, near `q`; `J` is how the pictures' pixels turn and stretch
    /// into each other there. Position, contrast and brightness are found together. nil if it isn't there.
    private static func track(_ a: UnsafePointer<Float>, _ aw: Int, _ x: Int, _ y: Int, _ b: UnsafePointer<Float>, _ bw: Int, _ bh: Int,
                              _ q: (Double, Double), _ J: (Double, Double, Double, Double), reach: Double) -> (Double, Double)? {
        let r = radius, n = (2 * r + 1) * (2 * r + 1)
        // the patch, less its mean
        var mt: Float = 0
        for dy in -r...r { let row = a + (y + dy) * aw + x; for dx in -r...r { mt += row[dx] } }
        mt /= Float(n)
        var vt: Float = 0
        for dy in -r...r { let row = a + (y + dy) * aw + x; for dx in -r...r { let v = row[dx] - mt; vt += v * v } }
        guard vt / Float(n) > 1e-5 else { return nil }                        // nothing to see
        var X = q.0, Y = q.1, alike = 0.0
        @inline(__always) func read(_ fx: Float, _ fy: Float) -> Float {
            let xi = Int(fx), yi = Int(fy), tx = fx - Float(xi), ty = fy - Float(yi)
            let s = b + yi * bw + xi
            return (s[0] * (1 - tx) + s[1] * tx) * (1 - ty) + (s[bw] * (1 - tx) + s[bw + 1] * tx) * ty
        }
        // how far the turned patch reaches
        let ex = (abs(J.0) + abs(J.1)) * Double(r) + 2, ey = (abs(J.2) + abs(J.3)) * Double(r) + 2
        for step in 0..<20 {
            guard X - ex >= 0, Y - ey >= 0, X + ex < Double(bw - 1), Y + ey < Double(bh - 1) else { return nil }
            // unknowns: the move, contrast, brightness (normal equations over the patch)
            var s = (xx: 0.0, xy: 0.0, xt: 0.0, x1: 0.0, yy: 0.0, yt: 0.0, y1: 0.0, bx: 0.0, by: 0.0, bt: 0.0, b1: 0.0, bb: 0.0)
            for dy in -r...r {
                let row = a + (y + dy) * aw + x
                let bx0 = X + J.1 * Double(dy), by0 = Y + J.3 * Double(dy)
                for dx in -r...r {
                    let fx = Float(bx0 + J.0 * Double(dx)), fy = Float(by0 + J.2 * Double(dx))
                    let v = Double(read(fx, fy)), t = Double(row[dx] - mt)
                    let gx = Double(read(fx + 0.5, fy) - read(fx - 0.5, fy)), gy = Double(read(fx, fy + 0.5) - read(fx, fy - 0.5))
                    s.xx += gx * gx; s.xy += gx * gy; s.xt += gx * t; s.x1 += gx
                    s.yy += gy * gy; s.yt += gy * t; s.y1 += gy
                    s.bx += gx * v; s.by += gy * v; s.bt += t * v; s.b1 += v; s.bb += v * v
                }
            }
            let N = Double(n), tt = Double(vt)
            alike = (s.bt) / max(1e-12, (tt * max(s.bb - s.b1 * s.b1 / N, 1e-12)).squareRoot())
            // contrast and brightness are worked out of the equations (t has no mean)
            let axx = s.xx - s.xt * s.xt / tt - s.x1 * s.x1 / N, axy = s.xy - s.xt * s.yt / tt - s.x1 * s.y1 / N
            let ayy = s.yy - s.yt * s.yt / tt - s.y1 * s.y1 / N
            let bx = -(s.bx - s.xt * s.bt / tt - s.x1 * s.b1 / N), by = -(s.by - s.yt * s.bt / tt - s.y1 * s.b1 / N)
            let det = axx * ayy - axy * axy, trace = axx + ayy
            guard det > 3e-3 * trace * trace, trace > 1e-9 else { return nil }      // an edge slides along itself
            let mx = (ayy * bx - axy * by) / det, my = (axx * by - axy * bx) / det
            X += min(max(mx, -2), 2); Y += min(max(my, -2), 2)
            guard hypot(X - q.0, Y - q.1) <= reach else { return nil }
            if abs(mx) + abs(my) < 0.003 || step == 19 { return alike > 0.8 && abs(mx) + abs(my) < 0.05 ? (X, Y) : nil }
        }
        return nil
    }
}
