import CoreGraphics
import Foundation

/// Select ▸ Focus Area's settings, as in Photoshop's dialog.
public struct FocusAreaSettings: Codable, Equatable, Hashable, Sendable {
    /// In-Focus Range: how blurred a part may be and still be selected (the blur's sigma, in px of a
    /// picture `FocusArea.workEdge` px long). Higher selects more. Used when `autoRange` is off.
    public var range: Double = 2
    public var autoRange = true
    /// Image Noise Level: detail weaker than this (0…1 of the tonal range) is taken for grain.
    public var noise: Double = 0.01
    public var autoNoise = true
    /// Soften Edge: a natural edge instead of a hard one.
    public var softenEdge = true

    public static let ranges = 0.0...7.5
    public static let noises = 0.0...0.1

    public init(range: Double? = nil, noise: Double? = nil, softenEdge: Bool = true) {
        if let range { self.range = range; autoRange = false }
        if let noise { self.noise = noise; autoNoise = false }
        self.softenEdge = softenEdge
    }
}

/// A dab line of the Focus Area Add or Subtract tool, in canvas px.
public struct FocusAreaStroke: Equatable, Sendable {
    public var points: [CGPoint]
    public var radius: Double
    public var subtract: Bool
    public init(points: [CGPoint], radius: Double, subtract: Bool = false) {
        self.points = points; self.radius = radius; self.subtract = subtract
    }
}

/// Finds the sharp part of a picture. The blur is measured where it can be, at edges: an edge
/// blurred a little more loses much of its slope when it was sharp and hardly any when it was
/// already soft. The flat areas between take their answer from their surroundings, along
/// similar colours (weighted least squares on a small grid), and the outline then follows the
/// full-size picture's own edges.
public struct FocusArea: Sendable {
    /// Long edge the blur is measured at.
    public static let workEdge: CGFloat = 1600
    /// Long edge of the grid the answer is spread over.
    static let gridEdge = 480

    /// One edge pixel: its grid cell, its blur (sigma, px) and its slope.
    struct Edge: Sendable { var cell: Int32; var sigma: Float; var slope: Float; var coarse: Bool }

    /// How much more blurred the second measurement starts: grain is 1/6 as steep there, so it finds
    /// the blurred edges that grain hides from the first.
    static let coarse = 2.5

    let w: Int, h: Int                    // the grid
    let edges: [Edge]
    /// How alike a cell is to its right and lower neighbours (0…1).
    let right: [Float], down: [Float]
    /// Each cell's colour.
    let color: [SIMD3<Float>]
    /// The noise measured in the picture.
    public let noise: Double

    public init(_ src: RGBABitmap) {
        let W = src.width, H = src.height, n = W * H
        var r = Plane(w: W, h: H), g = r, b = r, l = r
        src.pixels.withUnsafeBufferPointer { p in
            for i in 0..<n {
                let a = Float(p[i * 4 + 3]) / 255 / 255                       // transparent reads as black
                r.v[i] = Float(p[i * 4]) * a; g.v[i] = Float(p[i * 4 + 1]) * a; b.v[i] = Float(p[i * 4 + 2]) * a
                l.v[i] = 0.3 * r.v[i] + 0.59 * g.v[i] + 0.11 * b.v[i]
            }
        }
        noise = Self.measureNoise(l)

        let f = max(1, Int((Double(max(W, H)) / Double(Self.gridEdge)).rounded(.up)))
        let gw = (W + f - 1) / f, gh = (H + f - 1) / f
        w = gw; h = gh
        edges = Self.edges(l, cell: f, gridWidth: gw, by: 1) + Self.edges(l, cell: f, gridWidth: gw, by: Self.coarse)

        // colour likeness between neighbouring cells
        let cr = r.downsampled(f), cg = g.downsampled(f), cb = b.downsampled(f)
        var right = [Float](repeating: 0, count: gw * gh), down = right
        func like(_ i: Int, _ j: Int) -> Float {
            let d = SIMD3(cr.v[i] - cr.v[j], cg.v[i] - cg.v[j], cb.v[i] - cb.v[j])
            return exp(-(d * d).sum() / (2 * 0.05 * 0.05)) + 0.002
        }
        for y in 0..<gh {
            for x in 0..<gw {
                let i = y * gw + x
                if x + 1 < gw { right[i] = like(i, i + 1) }
                if y + 1 < gh { down[i] = like(i, i + gw) }
            }
        }
        self.right = right; self.down = down
        color = (0..<(gw * gh)).map { SIMD3(cr.v[$0], cg.v[$0], cb.v[$0]) }
    }

    // MARK: Measuring

    /// The grain's strength (standard deviation), read off the smoothest fifth of the picture: what
    /// unevenness is left there is grain. Second differences, so soft shading doesn't count as any.
    static func measureNoise(_ l: Plane) -> Double {
        let a = gaussian(l, 1), size = 24
        var blocks: [Float] = []
        for y0 in stride(from: 1, to: l.h - size - 1, by: size) {
            for x0 in stride(from: 1, to: l.w - size - 1, by: size) {
                var bumps: [Float] = [], light: Float = 0
                for y in stride(from: y0, to: y0 + size, by: 2) {
                    for x in stride(from: x0, to: x0 + size, by: 2) {
                        let i = y * l.w + x
                        let mid = 2 * a.v[i], dx = a.v[i + 1] + a.v[i - 1] - mid, dy = a.v[i + l.w] + a.v[i - l.w] - mid
                        bumps.append((dx * dx + dy * dy).squareRoot()); light += l.v[i]
                    }
                }
                light /= Float(bumps.count)
                guard light > 0.04, light < 0.96 else { continue }                 // clipped: its grain is gone
                bumps.sort()
                blocks.append(bumps[bumps.count / 2])
            }
        }
        guard !blocks.isEmpty else { return 0 }
        blocks.sort()
        // white noise n blurred by 1 px has second differences of 0.2 n each way; the median length is 1.15 times that
        return Double(blocks[blocks.count / 5]) / 0.231
    }

    /// Edge pixels (ridges of the slope) and their blur, from the slopes after two known blurs.
    static func edges(_ l: Plane, cell f: Int, gridWidth gw: Int, by k: Double) -> [Edge] {
        let s1 = k, s2 = 2 * k
        let a = gaussian(l, s1), b = gaussian(l, s2)
        let W = l.w, H = l.h
        guard W > 4, H > 4 else { return [] }
        var gx = [Float](repeating: 0, count: W * H), gy = gx, m = gx
        for y in 1..<(H - 1) {
            for x in 1..<(W - 1) {
                let i = y * W + x
                gx[i] = (a.v[i + 1] - a.v[i - 1]) / 2; gy[i] = (a.v[i + W] - a.v[i - W]) / 2
                m[i] = (gx[i] * gx[i] + gy[i] * gy[i]).squareRoot()
            }
        }
        var out: [Edge] = []
        for y in 2..<(H - 2) {
            for x in 2..<(W - 2) {
                let i = y * W + x, s = m[i]
                guard s > (k > 1 ? 0.001 : 0.002) else { continue }
                // the slope's ridge, across the edge
                let ax = abs(gx[i]), ay = abs(gy[i])
                let step = ax > 2 * ay ? 1 : ay > 2 * ax ? W : gx[i] * gy[i] > 0 ? W + 1 : W - 1
                guard s >= m[i - step], s > m[i + step] else { continue }
                let bx = (b.v[i + 1] - b.v[i - 1]) / 2, by = (b.v[i + W] - b.v[i - W]) / 2
                let t = (bx * bx + by * by).squareRoot()
                let R = Double(s / max(t, 1e-6)), R2 = R * R
                // slope ∝ 1/√(σ² + s²)  →  R² = (σ² + s2²)/(σ² + s1²)
                let v = R2 <= 1.02 ? 64 : max(0, (s2 * s2 - R2 * s1 * s1) / (R2 - 1))
                out.append(Edge(cell: Int32((y / f) * gw + x / f), sigma: Float(min(8, v.squareRoot())), slope: s, coarse: k > 1))
            }
        }
        return out
    }

    /// A true Gaussian (the blur is measured from it, so not a box approximation).
    static func gaussian(_ p: Plane, _ sigma: Double) -> Plane {
        let r = Int((sigma * 3).rounded(.up))
        var k = (-r...r).map { Float(exp(-Double($0 * $0) / (2 * sigma * sigma))) }
        let sum = k.reduce(0, +); k = k.map { $0 / sum }
        let W = p.w, H = p.h
        var t = Plane(w: W, h: H), o = t
        p.v.withUnsafeBufferPointer { s in t.v.withUnsafeMutableBufferPointer { d in
            for y in 0..<H { for x in 0..<W {
                var acc: Float = 0
                for j in -r...r { acc += k[j + r] * s[y * W + min(W - 1, max(0, x + j))] }
                d[y * W + x] = acc
            } }
        } }
        t.v.withUnsafeBufferPointer { s in o.v.withUnsafeMutableBufferPointer { d in
            for j in -r...r { let kj = k[j + r]
                for y in 0..<H { let yy = min(H - 1, max(0, y + j)) * W
                    for x in 0..<W { d[y * W + x] += kj * s[yy + x] } }
            }
        } }
        return o
    }

    // MARK: Auto

    /// How much each edge counts: nothing for grain, then more the clearer it is. The coarse ones
    /// only count where the fine ones say little, and half: soft shading on a sharp thing looks blurred.
    func weights(noise: Double) -> [Float] {
        let fine = Float(max(0.004, noise * 1.1)), c = Float(Self.coarse), rough = Float(max(0.0016, noise * 1.1 / Double(c * c)))
        var out = [Float](repeating: 0, count: edges.count), said = Plane(w: w, h: h)
        for (n, e) in edges.enumerated() where !e.coarse {
            out[n] = min(1, max(0, (e.slope - fine) / 0.04))
            said.v[Int(e.cell)] += out[n]
        }
        said.box(2)
        for (n, e) in edges.enumerated() where e.coarse {
            out[n] = min(1, max(0, (e.slope - rough) * c / 0.04)) * max(0, 1 - said.v[Int(e.cell)] * 8) * 0.5
        }
        return out
    }

    /// The range that best parts the sharp edges from the blurred ones; a picture that's sharp all
    /// over gets one that takes in (almost) everything.
    public func autoRange(noise: Double) -> Double {
        let weights = weights(noise: noise)
        let n = 60, top = 8.0
        var bins = [Double](repeating: 0, count: n)
        func bin(_ s: Double) -> Int { min(n - 1, Int(log(1 + s) / log(1 + top) * Double(n))) }
        func value(_ i: Double) -> Double { exp(i / Double(n) * log(1 + top)) - 1 }
        for (e, k) in zip(edges, weights) where k > 0 { bins[bin(Double(e.sigma))] += Double(k) }
        let total = bins.reduce(0, +)
        guard total > 0 else { return 2 }
        let mean = bins.enumerated().reduce(0) { $0 + Double($1.offset) * $1.element } / total
        var best = (score: 0.0, i: 0), w0 = 0.0, s0 = 0.0
        for i in 0..<(n - 1) {
            w0 += bins[i]; s0 += Double(i) * bins[i]
            let w1 = total - w0
            guard w0 > 0, w1 > 0 else { continue }
            let d = s0 / w0 - (mean * total - s0) / w1
            let score = w0 * w1 / (total * total) * d * d
            if score > best.score { best = (score, i + 1) }
        }
        let t = value(Double(best.i))
        // hardly anything blurred: all of it is in focus, slightly soft edges too
        let blurred = bins[bin(2.2)...].reduce(0, +) / total
        if blurred < 0.05 { return 3 }
        return min(4, max(1, t * 1.4))
    }

    // MARK: Selecting

    /// The settings with Auto's values filled in.
    public func resolved(_ s: FocusAreaSettings) -> FocusAreaSettings {
        var o = s
        if s.autoNoise { o.noise = min(FocusAreaSettings.noises.upperBound, noise) }
        if s.autoRange { o.range = autoRange(noise: o.noise) }
        return o
    }

    /// How surely each grid cell is in focus (0…1). Strokes are in canvas px, `scale` grid cells each.
    func grid(_ settings: FocusAreaSettings, strokes: [FocusAreaStroke], scale: Double) -> Plane {
        let s = resolved(settings)
        var level = Level(w: w, h: h, right: right, down: down)
        let soft = Float(max(0.15, s.range * 0.15)), t = Float(s.range)
        for (e, k) in zip(edges, weights(noise: s.noise)) where k > 0 {
            let v = 1 / (1 + exp((e.sigma - t) / soft))
            level.weight[Int(e.cell)] += k; level.target[Int(e.cell)] += k * v
        }
        for i in level.weight.indices { level.weight[i] += 0.0005 }          // with nothing to go by: not in focus
        // an outline belongs to one side of it: what it says hardly spreads into the flat areas
        let known = level.weight.map { $0 > 0.3 }
        for y in 0..<h {
            for x in 0..<w {
                let i = y * w + x
                if x + 1 < w, known[i] != known[i + 1] { level.right[i] *= 0.03 }
                if y + 1 < h, known[i] != known[i + w] { level.down[i] *= 0.03 }
            }
        }
        let near = surround(&level)
        lean(&level, near: near)
        for st in strokes {
            Self.cover(st, scale: scale, width: w, height: h) { i in
                level.weight[i] = 1000; level.target[i] = st.subtract ? 0 : 1000
            }
        }
        return Plane(w: w, h: h, v: level.solve())
    }

    /// Flat cells inside something sharp have sharp edges all round; beside it they have them on one
    /// side only. Each looks out eight ways for the first edge; returns how many of those are sharp (0…1).
    func surround(_ level: inout Level) -> [Float] {
        var hits = [Float](repeating: 0, count: w * h), sharp = hits
        let known = zip(level.target, level.weight).map { t, k in k > 0.3 ? t / k : -1 }
        for (dx, dy) in [(1, 0), (-1, 0), (0, 1), (0, -1), (1, 1), (-1, -1), (1, -1), (-1, 1)] {
            var seen = [Float](repeating: -1, count: w * h)
            for yy in 0..<h {
                let y = dy < 0 ? h - 1 - yy : yy
                for xx in 0..<w {
                    let x = dx < 0 ? w - 1 - xx : xx, i = y * w + x, px = x - dx, py = y - dy
                    let before = px >= 0 && py >= 0 && px < w && py < h ? seen[py * w + px] : -1
                    if before >= 0 { hits[i] += 1; sharp[i] += before } else { hits[i] += 0.5 }
                    seen[i] = known[i] >= 0 ? known[i] : before
                }
            }
        }
        for i in 0..<(w * h) where hits[i] > 0 {
            let p = sharp[i] / hits[i], k = 0.1 * abs(2 * p - 1) * hits[i] / 8
            level.weight[i] += k; level.target[i] += k * p
        }
        return zip(sharp, hits).map { $1 > 0 ? $0 / $1 : 0 }
    }

    /// Flat cells lean towards the kind of detail their colour is mostly found next to: the plain road
    /// beside a sharp car looks like the road among the blurred parts, so it isn't taken for the car.
    /// A sharp thing's colour counts only among sharp edges: the same colour elsewhere isn't it.
    func lean(_ level: inout Level, near: [Float]) {
        let reach = 3, n = 16
        let sharp = Plane(w: w, h: h, v: level.target).boxed(reach)
        let all = Plane(w: w, h: h, v: level.weight).boxed(reach)
        func bin(_ c: SIMD3<Float>) -> Int {
            func b(_ v: Float) -> Int { min(n - 1, max(0, Int(v.squareRoot() * Float(n)))) }     // finer in the shadows
            return (b(c.x) * n + b(c.y)) * n + b(c.z)
        }
        var inside = [Float](repeating: 0, count: n * n * n), outside = inside
        let bins = color.map(bin)
        for i in 0..<(w * h) {
            let t = min(1, all.v[i] * 10)
            guard t > 0.05 else { continue }
            let v = sharp.v[i] / all.v[i]
            inside[bins[i]] += t * v; outside[bins[i]] += t * (1 - v)
        }
        for i in 0..<(w * h) {
            let a = inside[bins[i]], b = outside[bins[i]]
            guard a + b > 2 else { continue }
            let p = a / (a + b), sure = abs(2 * p - 1)
            let k = 0.1 * sure * (p > 0.5 ? min(1, max(0, (near[i] - 0.3) / 0.15)) : 1)
            level.weight[i] += k; level.target[i] += k * p
        }
    }
    /// The selection on `picture` (the canvas at any scale).
    public func select(_ settings: FocusAreaSettings, picture: RGBABitmap, canvasWidth: Int, strokes: [FocusAreaStroke] = []) -> SelectionMatte {
        let W = picture.width, H = picture.height
        let g = grid(settings, strokes: strokes, scale: Double(w) / Double(max(1, canvasWidth)))
        let up = SelectionMatte(width: w, height: h, values: g.v).resized(width: W, height: H)
        // the outline follows the picture's own edges
        let luma = Planes(picture, x: 0, y: 0, w: W, h: H).luma
        let cell = max(1, Int((Double(max(W, H)) / Double(max(w, h))).rounded()))
        let q = RefineEdge.guidedFilter(guide: luma, input: Plane(w: W, h: H, v: up.values), radius: cell * 3, eps: 4e-4)
        var out = SelectionMatte(width: W, height: H)
        let half: Float = settings.softenEdge ? 0.16 : 0.02
        for i in 0..<(W * H) { out.values[i] = min(1, max(0, (q.v[i] - 0.5 + half) / (2 * half))) }
        // a stroke is always in (or out) itself
        for st in strokes {
            Self.cover(st, scale: Double(W) / Double(max(1, canvasWidth)), width: W, height: H) { out.values[$0] = st.subtract ? 0 : 1 }
        }
        return out
    }

    /// The pixels under a stroke of round dabs.
    static func cover(_ st: FocusAreaStroke, scale k: Double, width w: Int, height h: Int, _ body: (Int) -> Void) {
        let r = max(0.5, st.radius * k)
        for (n, p) in st.points.enumerated() {
            let a = n == 0 ? p : st.points[n - 1]
            let (ax, ay, bx, by) = (a.x * k, a.y * k, p.x * k, p.y * k)
            let x0 = max(0, Int(min(ax, bx) - r)), x1 = min(w - 1, Int(max(ax, bx) + r)), y0 = max(0, Int(min(ay, by) - r)), y1 = min(h - 1, Int(max(ay, by) + r))
            guard x0 <= x1, y0 <= y1 else { continue }
            let dx = bx - ax, dy = by - ay, len = dx * dx + dy * dy
            for y in y0...y1 {
                for x in x0...x1 {
                    let px = Double(x) + 0.5, py = Double(y) + 0.5
                    let t = len > 0 ? min(1, max(0, ((px - ax) * dx + (py - ay) * dy) / len)) : 0
                    if hypot(px - ax - t * dx, py - ay - t * dy) <= r { body(y * w + x) }
                }
            }
        }
    }

    // MARK: The solver

    /// Σ weight·(v − target/weight)² + Σ likeness·(v − neighbour)², smallest: solved from a coarse
    /// grid up, with conjugate gradients.
    struct Level {
        var w: Int, h: Int
        var weight: [Float], target: [Float]
        var right: [Float], down: [Float]

        init(w: Int, h: Int, right: [Float], down: [Float]) {
            self.w = w; self.h = h; self.right = right; self.down = down
            weight = [Float](repeating: 0, count: w * h); target = weight
        }

        /// Half the size: evidence adds up, likeness averages.
        func halved() -> Level {
            let W = (w + 1) / 2, H = (h + 1) / 2
            var o = Level(w: W, h: H, right: [Float](repeating: 0, count: W * H), down: [Float](repeating: 0, count: W * H))
            for y in 0..<h { for x in 0..<w {
                let i = y * w + x, j = (y / 2) * W + x / 2
                o.weight[j] += weight[i]; o.target[j] += target[i]
                if x % 2 == 1 { o.right[j] += right[i] / 2 }
                if y % 2 == 1 { o.down[j] += down[i] / 2 }
            } }
            return o
        }

        func solve() -> [Float] {
            var x: [Float]
            if max(w, h) > 48 {
                let c = halved(), v = c.solve()
                x = [Float](repeating: 0, count: w * h)
                for y in 0..<h { for xx in 0..<w { x[y * w + xx] = v[(y / 2) * c.w + xx / 2] } }
            } else {
                x = (0..<(w * h)).map { target[$0] / weight[$0] }
            }
            relax(&x, rounds: max(w, h) > 48 ? 60 : 200)
            return x
        }

        func relax(_ x: inout [Float], rounds: Int) {
            let n = w * h, w = self.w, h = self.h, smooth: Float = 4
            var diag = weight
            for y in 0..<h { for xx in 0..<w {
                let i = y * w + xx
                if xx + 1 < w { diag[i] += smooth * right[i]; diag[i + 1] += smooth * right[i] }
                if y + 1 < h { diag[i] += smooth * down[i]; diag[i + w] += smooth * down[i] }
            } }
            func apply(_ v: [Float], _ o: inout [Float]) {
                v.withUnsafeBufferPointer { v in o.withUnsafeMutableBufferPointer { o in
                right.withUnsafeBufferPointer { right in down.withUnsafeBufferPointer { down in diag.withUnsafeBufferPointer { diag in
                    for y in 0..<h { for xx in 0..<w {
                        let i = y * w + xx
                        var a = diag[i] * v[i]
                        if xx > 0 { a -= smooth * right[i - 1] * v[i - 1] }
                        if xx + 1 < w { a -= smooth * right[i] * v[i + 1] }
                        if y > 0 { a -= smooth * down[i - w] * v[i - w] }
                        if y + 1 < h { a -= smooth * down[i] * v[i + w] }
                        o[i] = a
                    } }
                } } } } }
            }
            var ax = [Float](repeating: 0, count: n)
            apply(x, &ax)
            var r = (0..<n).map { target[$0] - ax[$0] }
            var z = (0..<n).map { r[$0] / diag[$0] }
            var p = z
            var rz = zip(r, z).reduce(0.0) { $0 + Double($1.0 * $1.1) }
            let start = rz
            for _ in 0..<rounds where rz > 1e-9 * max(1, start) {
                apply(p, &ax)
                let pa = zip(p, ax).reduce(0.0) { $0 + Double($1.0 * $1.1) }
                guard pa > 0 else { break }
                let a = Float(rz / pa)
                for i in 0..<n { x[i] += a * p[i]; r[i] -= a * ax[i]; z[i] = r[i] / diag[i] }
                let next = zip(r, z).reduce(0.0) { $0 + Double($1.0 * $1.1) }
                let b = Float(next / rz); rz = next
                for i in 0..<n { p[i] = z[i] + b * p[i] }
            }
        }
    }
}
