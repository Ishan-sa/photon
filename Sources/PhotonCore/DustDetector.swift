import Accelerate
import CoreGraphics
import CoreImage
import Foundation

/// A dust spot found on a photo: the soft, round shadow of a speck on the sensor's glass.
public struct DustSpot: Codable, Equatable, Hashable, Sendable {
    /// The middle, normalised in the photo before its crop (top-left origin), as strokes are.
    public var x: Double, y: Double
    /// How far the shadow reaches from the middle, in photo widths.
    public var radius: Double
    /// How much light it takes at its darkest, 0…1.
    public var depth: Double
    /// 0…1: how clearly it is dust.
    public var confidence: Double
    /// How many different pictures show it at the same place on the sensor (1 when looked at on its own).
    public var frames: Int

    public init(x: Double, y: Double, radius: Double, depth: Double, confidence: Double = 1, frames: Int = 1) {
        self.x = x; self.y = y; self.radius = radius; self.depth = depth; self.confidence = confidence; self.frames = frames
    }
}

/// Finds sensor dust: spots that are round, a little darker than what's round them by the same amount in
/// red, green and blue, soft at the edge, and on something smooth.
///
/// Physics does most of the sorting. Dust sits about a millimetre above the pixels, so its shadow is blurred
/// by that distance over the f-number: it can't be tiny and it can't have a hard edge. A switch, a socket's
/// holes, a ceiling light, a nail hole, a door knob or a bird that is in focus does, and is left alone.
/// Where it can't tell, it says nothing: a missed spot costs a click, a healed light switch a photo.
public enum DustDetector {
    /// The long side dust is looked for at.
    public static let workingEdge: CGFloat = 3600
    public static let defaultSensitivity = 50.0

    /// What one photo showed: the spots sure enough on their own, and the ones that need another picture to back them.
    public struct Look: Sendable {
        /// Clear on this photo alone.
        public var sure: [DustSpot] = []
        /// Too faint, or on something not smooth enough, to call without another picture showing the same.
        public var possible: [DustSpot] = []
        /// How much the picture varies from place to place (log light), on a coarse grid: where a spot would have been seen.
        var rough = Grid(w: 0, h: 0, v: [])
        /// A thumbnail, to tell another picture from another exposure of the same one.
        var view = Grid(w: 0, h: 0, v: [])
        public init() {}
        init(sure: [DustSpot], possible: [DustSpot], rough: Grid, view: Grid) { self.sure = sure; self.possible = possible; self.rough = rough; self.view = view }
    }

    struct Grid: Sendable {
        var w: Int, h: Int, v: [Float]
        /// The middling value of the cells round a normalised place: what the area is like, whatever sits in it.
        func round(_ x: Double, _ y: Double, cells n: Int = 3) -> Float {
            guard w > 0, h > 0 else { return .infinity }
            let cx = min(w - 1, max(0, Int(x * Double(w)))), cy = min(h - 1, max(0, Int(y * Double(h))))
            var near: [Float] = []
            for j in max(0, cy - n)...min(h - 1, cy + n) { for i in max(0, cx - n)...min(w - 1, cx + n) { near.append(v[j * w + i]) } }
            near.sort()
            return near[near.count / 2]
        }
        /// The value at a normalised place.
        func at(_ x: Double, _ y: Double) -> Float {
            guard w > 0, h > 0 else { return .infinity }
            return v[min(h - 1, max(0, Int(y * Double(h)))) * w + min(w - 1, max(0, Int(x * Double(w))))]
        }
    }

    /// The dust on one picture. `sensitivity` 0…100: higher finds fainter spots, and is wrong more often.
    public static func find(in img: CIImage, sensitivity: Double = defaultSensitivity, avoiding: [CGRect] = []) -> [DustSpot] {
        look(at: img, sensitivity: sensitivity, avoiding: avoiding).sure
    }

    /// The limits a sensitivity stands for.
    struct Limits {
        var depth: Double           // the faintest spot
        var signal: Double          // depth over the surroundings' own variation
        var rough: Double           // the most the surroundings may vary
        var lopsided: Double        // how far from round
        init(_ sensitivity: Double) {
            let s = min(100, max(0, sensitivity)) / 100
            func mix(_ low: Double, _ mid: Double, _ high: Double) -> Double { s < 0.5 ? low + (mid - low) * s * 2 : mid + (high - mid) * (s - 0.5) * 2 }
            depth = mix(0.07, 0.025, 0.01)
            signal = mix(9, 5, 3)
            rough = mix(0.012, 0.03, 0.05)
            lopsided = mix(0.09, 0.12, 0.18)
        }
    }

    /// Looks a picture over. `avoiding`: places (normalised) where spots belong to the picture, as on people's skin.
    public static func look(at img: CIImage, sensitivity: Double = defaultSensitivity, avoiding: [CGRect] = []) -> Look {
        guard let pic = Picture(img) else { return Look() }
        // bigger than this no speck throws a shadow (45 pixels each way on a 6000-pixel frame)
        let widest = 0.0075 * Float(max(pic.w, pic.h))
        var out = Look()
        out.view = pic.thumbnail()
        out.rough = pic.roughness()
        let limits = Limits(sensitivity), loose = Limits(min(100, sensitivity + 45))
        var sure: [Spot] = [], possible: [Spot] = []
        for c in pic.candidates(least: loose.depth) {
            guard let s = pic.measure(c), s.half <= widest else { continue }
            let x = Double(s.x) / Double(pic.w), y = Double(s.y) / Double(pic.h)
            if avoiding.contains(where: { $0.contains(CGPoint(x: x, y: y)) }) { continue }
            // carpet, brick and leaves have a round dark spot somewhere by chance: it has to stand out from the whole area
            let area = out.rough.round(x, y)
            if s.isDust(limits), s.depth > area * 9 { sure.append(s) } else if s.isDust(loose), s.depth > area * 5 { possible.append(s) }
        }
        let all = strongest(sure + possible)
        // the same spot over and over (a perforated ceiling, a dotted fabric, rivets) is what the picture is of
        let loners = all.filter { s in all.filter { $0.isLike(s) }.count < 4 }
        let sureSet = Set(sure.map(\.key))
        for s in loners {
            let d = DustSpot(x: Double(s.x) / Double(pic.w), y: Double(s.y) / Double(pic.h), radius: Double(s.reach) / Double(pic.w),
                             depth: 1 - exp(-Double(s.depth)), confidence: s.confidence(limits))
            if sureSet.contains(s.key) { out.sure.append(d) } else { out.possible.append(d) }
        }
        out.sure.sort { $0.confidence > $1.confidence }
        return out
    }

    /// One of each: the clearest where several sizes found the same.
    private static func strongest(_ list: [Spot]) -> [Spot] {
        var out: [Spot] = []
        for s in list.sorted(by: { $0.signal > $1.signal }) where !out.contains(where: { hypot($0.x - s.x, $0.y - s.y) < max($0.half, s.half) * 1.5 }) { out.append(s) }
        return out
    }

    // MARK: Measuring one

    struct Candidate { var x: Float, y: Float, r: Float, level: Int }

    /// A candidate measured, in working pixels; depths in natural log light.
    struct Spot {
        var x: Float, y: Float
        var half: Float             // where it's half as deep
        var reach: Float            // where it has all but gone
        var depth: Float
        var softness: Float         // from 80 % deep to 20 %, in pixels
        var noise: Float            // how much the surroundings vary
        var clutter: Float          // the share of the surroundings that is something else
        var lopsided: Float         // how much the edge varies round it
        var rebound: Float          // how far the middle isn't the deepest, over the depth
        var tint: Float             // how unevenly red, green and blue are darkened, over the depth
        var level: Float            // the surroundings' own light

        var key: Int { Int(x) * 100_003 + Int(y) }
        var signal: Float { depth / max(noise, 0.002) }

        func isDust(_ l: Limits) -> Bool {
            depth >= Float(l.depth) && depth < 0.5 && half >= 2.8
                && signal >= Float(l.signal) && noise <= Float(l.rough) && clutter < 0.08
                && lopsided < Float(l.lopsided) + 0.2 / signal
                && rebound < 0.2
                && softness >= 2.3 && softness >= half * 0.24
                && tint < 0.17 + 0.8 / signal
        }

        func confidence(_ l: Limits) -> Double {
            let a = min(1, Double(signal) / (l.signal * 3)), b = min(1, Double(depth) / (l.depth * 3)), c = 1 - min(1, Double(lopsided) / (l.lopsided * 2))
            return min(1, max(0.05, 0.4 * a + 0.3 * b + 0.3 * c))
        }

        /// The same size and depth, and near: one of a pattern.
        func isLike(_ o: Spot) -> Bool {
            hypot(x - o.x, y - o.y) < 24 * max(half, 4) && half / o.half > 0.72 && half / o.half < 1.39 && depth / o.depth > 0.6 && depth / o.depth < 1.67
        }
    }

    /// The picture as light (natural log), at a few sizes.
    final class Picture {
        let w: Int, h: Int
        private var rgba: [Float]
        private var planes: [Plane] = []

        struct Plane { var w: Int, h: Int, v: [Float] }

        nonisolated(unsafe) private static let context = CIContext(options: [.cacheIntermediates: false])
        private static let floorLight: Float = 0.004

        init?(_ img: CIImage) {
            let e = img.extent
            guard !e.isInfinite, e.width >= 64, e.height >= 64 else { return nil }
            let k = min(1, workingEdge / max(e.width, e.height))
            let small = k < 1 ? img.applyingFilter("CILanczosScaleTransform", parameters: [kCIInputScaleKey: k, kCIInputAspectRatioKey: 1.0]) : img
            let W = Int((e.width * k).rounded(.down)), H = Int((e.height * k).rounded(.down))
            w = W; h = H
            rgba = [Float](repeating: 0, count: W * H * 4)
            Self.context.render(small, toBitmap: &rgba, rowBytes: W * 16,
                                bounds: CGRect(x: small.extent.minX.rounded(.up), y: small.extent.minY.rounded(.up), width: CGFloat(W), height: CGFloat(H)),
                                format: .RGBAf, colorSpace: CGColorSpace(name: CGColorSpace.extendedLinearSRGB))
            let n = vDSP_Length(W * H)
            var y = [Float](repeating: 0, count: W * H)
            rgba.withUnsafeBufferPointer { p in
                var a: Float = 0.2126, b: Float = 0.7152, c: Float = 0.0722, lo = Self.floorLight, hi: Float = 8
                vDSP_vsmul(p.baseAddress!, 4, &a, &y, 1, n)
                vDSP_vsma(p.baseAddress! + 1, 4, &b, y, 1, &y, 1, n)
                vDSP_vsma(p.baseAddress! + 2, 4, &c, y, 1, &y, 1, n)
                vDSP_vclip(y, 1, &lo, &hi, &y, 1, n)
            }
            var count = Int32(W * H)
            var l = [Float](repeating: 0, count: W * H)
            vvlogf(&l, y, &count)
            planes = [Plane(w: W, h: H, v: l)]
            while planes.count < 4, planes.last!.w >= 160, planes.last!.h >= 160 { planes.append(Self.halved(planes.last!)) }
        }

        /// The light at a pixel: the natural log of red, green and blue.
        func light(_ x: Int, _ y: Int) -> SIMD3<Float> {
            let i = (y * w + x) * 4
            return SIMD3(log(max(rgba[i], Self.floorLight)), log(max(rgba[i + 1], Self.floorLight)), log(max(rgba[i + 2], Self.floorLight)))
        }

        static func blurred(_ p: Plane, _ sigma: Float) -> Plane {
            let r = max(1, Int((sigma * 3).rounded(.up)))
            var k = (-r...r).map { exp(-Float($0 * $0) / (2 * sigma * sigma)) }
            let sum = k.reduce(0, +)
            k = k.map { $0 / sum }
            var out = Plane(w: p.w, h: p.h, v: [Float](repeating: 0, count: p.w * p.h))
            p.v.withUnsafeBufferPointer { s in
                out.v.withUnsafeMutableBufferPointer { d in
                    var src = vImage_Buffer(data: UnsafeMutableRawPointer(mutating: s.baseAddress!), height: vImagePixelCount(p.h), width: vImagePixelCount(p.w), rowBytes: p.w * 4)
                    var dst = vImage_Buffer(data: d.baseAddress!, height: vImagePixelCount(p.h), width: vImagePixelCount(p.w), rowBytes: p.w * 4)
                    _ = vImageSepConvolve_PlanarF(&src, &dst, nil, 0, 0, k, UInt32(k.count), k, UInt32(k.count), 0, 0, vImage_Flags(kvImageEdgeExtend))
                }
            }
            return out
        }

        private static func halved(_ p: Plane) -> Plane {
            let b = blurred(p, 0.9), w = p.w / 2, h = p.h / 2
            var out = Plane(w: w, h: h, v: [Float](repeating: 0, count: w * h))
            var zero: Float = 0
            b.v.withUnsafeBufferPointer { s in
                out.v.withUnsafeMutableBufferPointer { d in
                    for y in 0..<h { vDSP_vsadd(s.baseAddress! + y * 2 * p.w, 2, &zero, d.baseAddress! + y * w, 1, vDSP_Length(w)) }
                }
            }
            return out
        }

        /// The coarsest plane, shrunk to a few hundred cells: the mean of each, or how much each varies.
        private func cells(_ gw: Int, _ gh: Int, varying: Bool) -> Grid {
            let p = planes[min(1, planes.count - 1)]
            // variation is measured against a blur, so a wall's shading doesn't count
            let q = varying ? Self.blurred(p, 6) : p
            var out = [Float](repeating: 0, count: gw * gh)
            p.v.withUnsafeBufferPointer { a in q.v.withUnsafeBufferPointer { b in
                for gy in 0..<gh { for gx in 0..<gw {
                    let x0 = gx * p.w / gw, x1 = max(x0 + 1, (gx + 1) * p.w / gw), y0 = gy * p.h / gh, y1 = max(y0 + 1, (gy + 1) * p.h / gh)
                    var s: Float = 0, n: Float = 0
                    let sy = max(1, (y1 - y0) / 12), sx = max(1, (x1 - x0) / 12)
                    for y in stride(from: y0, to: y1, by: sy) { for x in stride(from: x0, to: x1, by: sx) {
                        let v = a[y * p.w + x]
                        if varying { let d = v - b[y * p.w + x]; s += d * d } else { s += v }
                        n += 1
                    } }
                    out[gy * gw + gx] = varying ? (s / n).squareRoot() : s / n
                } }
            } }
            return Grid(w: gw, h: gh, v: out)
        }

        func thumbnail() -> Grid { cells(w >= h ? 24 : 16, w >= h ? 16 : 24, varying: false) }
        func roughness() -> Grid { let k = 120.0 / Double(max(w, h)); return cells(max(1, Int(Double(w) * k)), max(1, Int(Double(h) * k)), varying: true) }

        /// Dark blobs that stand out from what's round them, of every size dust comes in.
        func candidates(least depth: Double) -> [Candidate] {
            var out: [Candidate] = []
            for (level, p) in planes.enumerated() {
                for r in [Float(2.7), 3.8] {
                    let a = Self.blurred(p, r * 0.6), b = Self.blurred(p, r * 1.7)
                    var d = [Float](repeating: 0, count: p.w * p.h)
                    vDSP_vsub(a.v, 1, b.v, 1, &d, 1, vDSP_Length(p.w * p.h))        // darker inside: above zero
                    let block = 64
                    d.withUnsafeBufferPointer { d in
                        for by in stride(from: 0, to: p.h, by: block) { for bx in stride(from: 0, to: p.w, by: block) {
                            let y1 = min(p.h - 2, by + block), x1 = min(p.w - 2, bx + block)
                            var here: [Float] = []
                            here.reserveCapacity(256)
                            for y in stride(from: by, to: y1, by: 4) { for x in stride(from: bx, to: x1, by: 4) { here.append(abs(d[y * p.w + x])) } }
                            guard here.count > 8 else { continue }
                            here.sort()
                            let least = max(Float(depth) * 0.3, here[here.count / 2] * 1.48 * 3.2)
                            for y in max(2, by)..<max(2, y1, by) { for x in max(2, bx)..<max(2, x1, bx) {
                                let i = y * p.w + x, v = d[i]
                                guard v > least, v >= d[i - 1], v > d[i + 1], v >= d[i - p.w], v > d[i + p.w],
                                      v >= d[i - p.w - 1], v > d[i + p.w + 1], v >= d[i - p.w + 1], v > d[i + p.w - 1] else { continue }
                                out.append(Candidate(x: Float(x), y: Float(y), r: r, level: level))
                            } }
                        } }
                    }
                }
            }
            return out
        }

        private static let angles = 24
        private static let rays: [(Float, Float)] = (0..<angles).map { (cos(Float($0) * 2 * .pi / Float(angles)), sin(Float($0) * 2 * .pi / Float(angles))) }

        /// Goes round a candidate and measures it; nil when it plainly isn't a spot.
        func measure(_ c: Candidate) -> Spot? {
            // on the finest plane where it isn't too many pixels
            let li = max(0, c.level - 2), up = Float(1 << (c.level - li)), p = planes[li]
            var x = (c.x + 0.5) * up - 0.5, y = (c.y + 0.5) * up - 0.5, r = c.r * up
            let n = Self.angles, steps = 16
            var s = [Float](repeating: 0, count: n * (steps + 1))
            return p.v.withUnsafeBufferPointer { v -> Spot? in
                func at(_ x: Float, _ y: Float) -> Float {
                    let ix = Int(x), iy = Int(y), fx = x - Float(ix), fy = y - Float(iy), i = iy * p.w + ix
                    return (v[i] * (1 - fx) + v[i + 1] * fx) * (1 - fy) + (v[i + p.w] * (1 - fx) + v[i + p.w + 1] * fx) * fy
                }
                var depth: Float = 0, noise: Float = 0, clutter: Float = 0, half: Float = 0, reach: Float = 0, soft: Float = 0, rebound: Float = 0, lopsided: Float = 0
                var level: Float = 0
                for pass in 0..<3 {
                    let far = r * 3.2
                    guard x - far > 1, y - far > 1, x + far < Float(p.w - 2), y + far < Float(p.h - 2) else { return nil }
                    // rays out to 3.2 radii
                    for j in 0...steps { for a in 0..<n {
                        let q = far * Float(j) / Float(steps)
                        s[j * n + a] = at(x + Self.rays[a].0 * q, y + Self.rays[a].1 * q)
                    } }
                    // the surroundings: a sloping plane through the outer rays, without what sticks out of it
                    let inner = 10                      // 2 radii
                    var keep = [Bool](repeating: true, count: n * (steps - inner + 1))
                    var m: (Float, Float, Float) = (0, 0, 0)
                    for round in 0..<3 {
                        var A = [Double](repeating: 0, count: 9), B = [Double](repeating: 0, count: 3), used = 0
                        for j in inner...steps { for a in 0..<n where keep[(j - inner) * n + a] {
                            let q = Double(j) / Double(steps), dx = Double(Self.rays[a].0) * q, dy = Double(Self.rays[a].1) * q, z = Double(s[j * n + a])
                            A[0] += 1; A[1] += dx; A[2] += dy; A[4] += dx * dx; A[5] += dx * dy; A[8] += dy * dy
                            B[0] += z; B[1] += dx * z; B[2] += dy * z; used += 1
                        } }
                        guard used > n * 3, let f = Self.solve(A, B) else { return nil }
                        m = f
                        var sum: Float = 0
                        for j in inner...steps { for a in 0..<n where keep[(j - inner) * n + a] { let e = s[j * n + a] - plane(m, a, j, steps); sum += e * e } }
                        noise = (sum / Float(used)).squareRoot()
                        guard round < 2 else { clutter = 1 - Float(used) / Float(keep.count); break }
                        for j in inner...steps { for a in 0..<n where abs(s[j * n + a] - plane(m, a, j, steps)) > max(3 * noise, 0.004) { keep[(j - inner) * n + a] = false } }
                    }
                    level = m.0
                    for j in 0...steps { for a in 0..<n { s[j * n + a] = plane(m, a, j, steps) - s[j * n + a] } }       // now: depth
                    var mean = [Float](repeating: 0, count: steps + 1)
                    for j in 0...steps { var t: Float = 0; for a in 0..<n { t += s[j * n + a] }; mean[j] = t / Float(n) }
                    depth = (mean[0] + 2 * mean[1] + 2 * mean[2]) / 5
                    guard depth > 0.006 else { return nil }
                    func falls(to share: Float) -> Float? {
                        let t = depth * share
                        for j in 1...steps where mean[j] < t {
                            let q = mean[j - 1] - mean[j]
                            return far / Float(steps) * (Float(j) - (q > 0 ? min(1, (t - mean[j]) / q) : 0))
                        }
                        return nil
                    }
                    guard let h50 = falls(to: 0.5), let h20 = falls(to: 0.2), let h80 = falls(to: 0.8), h50 > 1.2 else { return nil }
                    half = h50; soft = h20 - h80; reach = falls(to: 0.08) ?? h20 * 1.3
                    rebound = ((mean.prefix(4).max() ?? depth) - mean[0]) / depth
                    if pass < 2 {
                        // round its own middle, at its own size
                        var sx: Float = 0, sy: Float = 0, sw: Float = 0
                        for j in 1...steps where far * Float(j) / Float(steps) <= half * 1.8 { for a in 0..<n {
                            let q = far * Float(j) / Float(steps), wt = max(0, s[j * n + a] - depth * 0.1) * q
                            sx += Self.rays[a].0 * q * wt; sy += Self.rays[a].1 * q * wt; sw += wt
                        } }
                        guard sw > 0, hypot(sx / sw, sy / sw) < r else { return nil }
                        x += sx / sw; y += sy / sw
                        guard half < r * 2.2, half > r * 0.35 else { return nil }
                        r = half
                        continue
                    }
                    // how even its edge is, all the way round
                    var band = [Float](repeating: 0, count: n), count: Float = 0
                    for j in 1...steps { let q = far * Float(j) / Float(steps); if q > half * 0.6, q < half * 1.45 { for a in 0..<n { band[a] += s[j * n + a] }; count += 1 } }
                    guard count > 0 else { return nil }
                    var mu: Float = 0, sd: Float = 0
                    vDSP_normalize(band, 1, nil, 1, &mu, &sd, vDSP_Length(n))
                    lopsided = sd / count / depth
                }
                let k = Float(1 << li)
                let X = (x + 0.5) * k - 0.5, Y = (y + 0.5) * k - 0.5
                return Spot(x: X, y: Y, half: half * k, reach: reach * k, depth: depth, softness: soft * k, noise: noise, clutter: clutter,
                            lopsided: lopsided, rebound: rebound, tint: tint(X, Y, half * k, depth), level: level)
            }
        }

        private func plane(_ m: (Float, Float, Float), _ a: Int, _ j: Int, _ steps: Int) -> Float {
            let q = Float(j) / Float(steps)
            return m.0 + m.1 * Self.rays[a].0 * q + m.2 * Self.rays[a].1 * q
        }

        /// How differently red, green and blue are darkened. Dust takes the same share of each.
        private func tint(_ x: Float, _ y: Float, _ r: Float, _ depth: Float) -> Float {
            var inside: [Float] = [0, 0, 0], outside: [Float] = [0, 0, 0]
            func add(_ sum: inout [Float], _ q: Float) {
                for a in Self.rays {
                    let i = (min(h - 1, max(0, Int(y + a.1 * q + 0.5))) * w + min(w - 1, max(0, Int(x + a.0 * q + 0.5)))) * 4
                    for c in 0..<3 { sum[c] += max(rgba[i + c], Self.floorLight) }
                }
            }
            for q in stride(from: Float(0), through: 0.7, by: 0.07) { add(&inside, r * q) }
            for q in stride(from: Float(2.1), through: 3.1, by: 0.1) { add(&outside, r * q) }
            let d = (0..<3).map { log(outside[$0] / inside[$0]) }
            return (d.max()! - d.min()!) / max(depth, 0.001)
        }

        /// A symmetric 3×3 system (the upper half is given).
        private static func solve(_ A: [Double], _ B: [Double]) -> (Float, Float, Float)? {
            let a = A[0], b = A[1], c = A[2], d = A[4], e = A[5], f = A[8]
            let det = a * (d * f - e * e) - b * (b * f - e * c) + c * (b * e - d * c)
            guard abs(det) > 1e-9 else { return nil }
            let x = (B[0] * (d * f - e * e) - b * (B[1] * f - e * B[2]) + c * (B[1] * e - d * B[2])) / det
            let y = (a * (B[1] * f - B[2] * e) - B[0] * (b * f - e * c) + c * (b * B[2] - B[1] * c)) / det
            let z = (a * (d * B[2] - e * B[1]) - b * (b * B[2] - c * B[1]) + B[0] * (b * e - d * c)) / det
            return (Float(x), Float(y), Float(z))
        }
    }
}
