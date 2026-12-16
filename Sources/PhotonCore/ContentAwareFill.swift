import CoreGraphics
import Foundation

/// Content-Aware Fill without a model: multi-scale PatchMatch inpainting (Barnes et al. 2009,
/// Wexler et al. 2007). Each hole pixel takes the average of the matching pixels of the best
/// source patches that overlap it; the match is refined from a coarse level to the full one.
public struct ContentAwareEngine: InpaintEngine {
    public let id = "content-aware"
    public let name = "Content-Aware (no AI)"
    public let acceptsPrompt = false
    public let needsExactSize = false
    public var workingSize: Int
    public var patchRadius = 3          // 7×7 patches

    public init(workingSize: Int = 1400) { self.workingSize = workingSize }

    public func inpaint(image: CGImage, mask: CGImage, prompt: String?) async throws -> CGImage {
        let w = image.width, h = image.height
        var rgb = Self.pixels(image, w: w, h: h)
        let m = Self.pixels(mask, w: w, h: h)
        var hole = [Bool](repeating: false, count: w * h)
        for i in 0..<(w * h) where m[i * 3] > 0.5 { hole[i] = true }
        guard hole.contains(true) else { return image }
        guard hole.contains(false) else { throw InpaintError.engine("The selection covers the whole area: there's nothing to copy from.") }
        var rng = SplitMix(seed: 0x5EED)
        rgb = PatchMatchFill.fill(rgb: rgb, hole: hole, w: w, h: h, radius: patchRadius, rng: &rng)
        return Self.image(rgb, w: w, h: h)
    }

    static func pixels(_ cg: CGImage, w: Int, h: Int) -> [Float] {
        var buf = [UInt8](repeating: 0, count: w * h * 4)
        let ctx = CGContext(data: &buf, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
                            space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
        ctx.draw(cg, in: CGRect(x: 0, y: 0, width: w, height: h))
        var out = [Float](repeating: 0, count: w * h * 3)
        for i in 0..<(w * h) { for c in 0..<3 { out[i * 3 + c] = Float(buf[i * 4 + c]) / 255 } }
        return out
    }

    static func image(_ rgb: [Float], w: Int, h: Int) -> CGImage {
        var buf = [UInt8](repeating: 255, count: w * h * 4)
        for i in 0..<(w * h) { for c in 0..<3 { buf[i * 4 + c] = UInt8(max(0, min(255, (rgb[i * 3 + c] * 255).rounded()))) } }
        let provider = CGDataProvider(data: Data(buf) as CFData)!
        return CGImage(width: w, height: h, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: w * 4,
                       space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipLast.rawValue),
                       provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent)!
    }
}

/// Small fast deterministic RNG (so fills are repeatable).
struct SplitMix {
    var state: UInt64
    init(seed: UInt64) { state = seed }
    mutating func next() -> UInt64 {
        state &+= 0x9E3779B97F4A7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58476D1CE4E5B9
        z = (z ^ (z >> 27)) &* 0x94D049BB133111EB
        return z ^ (z >> 31)
    }
    mutating func int(_ n: Int) -> Int { Int(next() % UInt64(max(n, 1))) }
}

enum PatchMatchFill {
    struct Level {
        var w: Int, h: Int
        var rgb: [Float]
        var hole: [Bool]
    }

    static func downsample(_ l: Level) -> Level {
        let w = max(1, l.w / 2), h = max(1, l.h / 2)
        var rgb = [Float](repeating: 0, count: w * h * 3)
        var hole = [Bool](repeating: false, count: w * h)
        for y in 0..<h { for x in 0..<w {
            var acc: (Float, Float, Float) = (0, 0, 0)
            var n: Float = 0
            var anyHole = false
            for dy in 0..<2 { for dx in 0..<2 {
                let sx = min(l.w - 1, x * 2 + dx), sy = min(l.h - 1, y * 2 + dy)
                let i = sy * l.w + sx
                if l.hole[i] { anyHole = true; continue }
                acc.0 += l.rgb[i * 3]; acc.1 += l.rgb[i * 3 + 1]; acc.2 += l.rgb[i * 3 + 2]; n += 1
            } }
            let o = y * w + x
            hole[o] = anyHole
            if n > 0 { rgb[o * 3] = acc.0 / n; rgb[o * 3 + 1] = acc.1 / n; rgb[o * 3 + 2] = acc.2 / n }
        } }
        return Level(w: w, h: h, rgb: rgb, hole: hole)
    }

    /// Rough first guess for the coarsest level: repeatedly average known neighbours inward.
    static func diffuse(_ l: inout Level) {
        var known = l.hole.map { !$0 }
        var remaining = known.filter { !$0 }.count
        while remaining > 0 {
            var next = known
            var changed = 0
            for y in 0..<l.h { for x in 0..<l.w where !known[y * l.w + x] {
                var acc: (Float, Float, Float) = (0, 0, 0); var n: Float = 0
                for (dx, dy) in [(-1, 0), (1, 0), (0, -1), (0, 1), (-1, -1), (1, 1), (-1, 1), (1, -1)] {
                    let nx = x + dx, ny = y + dy
                    guard nx >= 0, ny >= 0, nx < l.w, ny < l.h, known[ny * l.w + nx] else { continue }
                    let j = ny * l.w + nx
                    acc.0 += l.rgb[j * 3]; acc.1 += l.rgb[j * 3 + 1]; acc.2 += l.rgb[j * 3 + 2]; n += 1
                }
                if n > 0 {
                    let i = y * l.w + x
                    l.rgb[i * 3] = acc.0 / n; l.rgb[i * 3 + 1] = acc.1 / n; l.rgb[i * 3 + 2] = acc.2 / n
                    next[i] = true; changed += 1
                }
            } }
            known = next
            remaining -= changed
            if changed == 0 { break }
        }
    }

    static func fill(rgb: [Float], hole: [Bool], w: Int, h: Int, radius r: Int, rng: inout SplitMix) -> [Float] {
        // pyramid down to where the hole is only a few patches across
        var levels = [Level(w: w, h: h, rgb: rgb, hole: hole)]
        func holeSpan(_ l: Level) -> Int {
            var minX = l.w, maxX = -1, minY = l.h, maxY = -1
            for y in 0..<l.h { for x in 0..<l.w where l.hole[y * l.w + x] {
                minX = min(minX, x); maxX = max(maxX, x); minY = min(minY, y); maxY = max(maxY, y)
            } }
            return maxX < 0 ? 0 : max(maxX - minX, maxY - minY) + 1
        }
        while let last = levels.last, holeSpan(last) > 4 * r, min(last.w, last.h) / 2 >= 4 * (2 * r + 1) {
            levels.append(downsample(last))
        }
        diffuse(&levels[levels.count - 1])

        var nnf: [Int] = []          // source centre for each pixel (−1 = not a target)
        for li in stride(from: levels.count - 1, through: 0, by: -1) {
            var L = levels[li]
            let W = L.w, H = L.h
            // valid source centres: the whole patch is inside the image and outside the hole
            var holeNear = [Bool](repeating: false, count: W * H)
            for y in 0..<H { for x in 0..<W where L.hole[y * W + x] {
                for yy in max(0, y - r)...min(H - 1, y + r) { for xx in max(0, x - r)...min(W - 1, x + r) { holeNear[yy * W + xx] = true } }
            } }
            var sources: [Int] = []
            var isSource = [Bool](repeating: false, count: W * H)
            for y in r..<max(r, H - r) { for x in r..<max(r, W - r) where !holeNear[y * W + x] {
                sources.append(y * W + x); isSource[y * W + x] = true
            } }
            if sources.isEmpty {   // tiny image: allow any non-hole pixel
                for i in 0..<(W * H) where !L.hole[i] { sources.append(i); isSource[i] = true }
            }
            guard !sources.isEmpty else { return rgb }
            // targets: centres whose patch touches the hole
            let targets = (0..<(W * H)).filter { holeNear[$0] }

            // initial NNF: upsampled from the coarser level, or random
            var newNNF = [Int](repeating: -1, count: W * H)
            let coarse = li < levels.count - 1 ? levels[li + 1] : nil
            for t in targets {
                var q = -1
                if let c = coarse, !nnf.isEmpty {
                    let x = t % W, y = t / W
                    let cx = min(c.w - 1, x / 2), cy = min(c.h - 1, y / 2)
                    let cq = nnf[cy * c.w + cx]
                    if cq >= 0 {
                        let qx = min(W - 1, (cq % c.w) * 2 + x % 2), qy = min(H - 1, (cq / c.w) * 2 + y % 2)
                        if isSource[qy * W + qx] { q = qy * W + qx }
                    }
                }
                newNNF[t] = q >= 0 ? q : sources[rng.int(sources.count)]
            }
            nnf = newNNF

            if coarse != nil { vote(&L, nnf: nnf, targets: targets, r: r) }
            let iterations = li == levels.count - 1 ? 10 : (li == 0 ? 4 : 6)
            for it in 0..<iterations {
                let d = search(L, nnf: &nnf, targets: targets, isSource: isSource, sources: sources, r: r, reverse: it % 2 == 1, rng: &rng)
                vote(&L, nnf: nnf, targets: targets, r: r, dist: d)
            }
            levels[li] = L
        }
        // keep the known pixels exactly as they were
        var out = rgb
        let L0 = levels[0]
        for i in 0..<(w * h) where hole[i] { for c in 0..<3 { out[i * 3 + c] = L0.rgb[i * 3 + c] } }
        return out
    }

    /// Sum of squared differences between the patches at p and q (pixels off the image skipped).
    @inline(__always)
    static func distance(_ L: Level, _ p: Int, _ q: Int, r: Int, cap: Float) -> Float {
        let W = L.w, H = L.h
        let px = p % W, py = p / W, qx = q % W, qy = q / W
        var d: Float = 0
        return L.rgb.withUnsafeBufferPointer { c in
            for dy in -r...r {
                let ay = py + dy, by = qy + dy
                if ay < 0 || ay >= H || by < 0 || by >= H { continue }
                for dx in -r...r {
                    let ax = px + dx, bx = qx + dx
                    if ax < 0 || ax >= W || bx < 0 || bx >= W { continue }
                    let a = (ay * W + ax) * 3, b = (by * W + bx) * 3
                    let e0 = c[a] - c[b], e1 = c[a + 1] - c[b + 1], e2 = c[a + 2] - c[b + 2]
                    d += e0 * e0 + e1 * e1 + e2 * e2
                }
                if d > cap { return d }
            }
            return d
        }
    }

    @discardableResult
    static func search(_ L: Level, nnf: inout [Int], targets: [Int], isSource: [Bool], sources: [Int], r: Int,
                       reverse: Bool, rng: inout SplitMix) -> [Float] {
        let W = L.w, H = L.h
        var dist = [Float](repeating: .infinity, count: W * H)
        for t in targets { dist[t] = distance(L, t, nnf[t], r: r, cap: .infinity) }
        let order = reverse ? targets.reversed() : targets
        let step = reverse ? 1 : -1
        for t in order {
            let x = t % W, y = t / W
            var best = nnf[t], bestD = dist[t]
            func tryQ(_ q: Int) {
                guard q >= 0, q < W * H, isSource[q], q != best else { return }
                let d = distance(L, t, q, r: r, cap: bestD)
                if d < bestD { bestD = d; best = q }
            }
            // propagation from the neighbours already visited this pass
            for (nx, ny) in [(x + step, y), (x, y + step)] where nx >= 0 && ny >= 0 && nx < W && ny < H {
                let n = ny * W + nx
                let nq = nnf[n]
                guard nq >= 0 else { continue }
                let qx = nq % W - (nx - x), qy = nq / W - (ny - y)
                if qx >= 0, qy >= 0, qx < W, qy < H { tryQ(qy * W + qx) }
            }
            // random search around the current best, shrinking the window
            var radius = max(W, H)
            while radius >= 1 {
                let bx = best % W, by = best / W
                let qx = bx + rng.int(2 * radius + 1) - radius, qy = by + rng.int(2 * radius + 1) - radius
                if qx >= 0, qy >= 0, qx < W, qy < H { tryQ(qy * W + qx) }
                radius /= 2
            }
            // an occasional fresh random source keeps it from getting stuck
            tryQ(sources[rng.int(sources.count)])
            nnf[t] = best; dist[t] = bestD
        }
        return dist
    }

    /// Each hole pixel = average of the pixels the overlapping patches' matches put there,
    /// weighted towards the closer matches (keeps edges sharp instead of smearing them).
    static func vote(_ L: inout Level, nnf: [Int], targets: [Int], r: Int, dist: [Float]? = nil) {
        let W = L.w, H = L.h
        var sigma2: Float = 1
        if let dist {
            var ds = targets.map { dist[$0] }.filter { $0.isFinite }
            if !ds.isEmpty { ds.sort(); sigma2 = max(ds[Int(Double(ds.count - 1) * 0.75)], 1e-4) }
        }
        var acc = [Float](repeating: 0, count: W * H * 3)
        var n = [Float](repeating: 0, count: W * H)
        for t in targets {
            let q = nnf[t]
            guard q >= 0 else { continue }
            let wt: Float = dist.map { d in d[t].isFinite ? exp(-d[t] / (2 * sigma2)) + 1e-3 : 1e-3 } ?? 1
            let tx = t % W, ty = t / W, qx = q % W, qy = q / W
            for dy in -r...r {
                let ay = ty + dy, by = qy + dy
                if ay < 0 || ay >= H || by < 0 || by >= H { continue }
                for dx in -r...r {
                    let ax = tx + dx, bx = qx + dx
                    if ax < 0 || ax >= W || bx < 0 || bx >= W { continue }
                    let a = ay * W + ax
                    guard L.hole[a] else { continue }
                    let b = (by * W + bx) * 3
                    acc[a * 3] += L.rgb[b] * wt; acc[a * 3 + 1] += L.rgb[b + 1] * wt; acc[a * 3 + 2] += L.rgb[b + 2] * wt
                    n[a] += wt
                }
            }
        }
        for i in 0..<(W * H) where L.hole[i] && n[i] > 0 {
            L.rgb[i * 3] = acc[i * 3] / n[i]; L.rgb[i * 3 + 1] = acc[i * 3 + 1] / n[i]; L.rgb[i * 3 + 2] = acc[i * 3 + 2] / n[i]
        }
    }
}
