import CoreGraphics
import Foundation

/// Photoshop's Content-Aware Fill settings (Edit ▸ Content-Aware Fill… workspace).
public struct ContentAwareFillSettings: Codable, Equatable, Hashable, Sendable {
    /// Where the fill may copy from: Auto (similar surroundings), Rectangular (a box around the
    /// selection) or Custom (only what the Sampling Brush paints).
    public enum Sampling: String, Codable, CaseIterable, Sendable, Identifiable {
        case auto, rectangular, custom
        public var id: String { rawValue }
        public var label: String { self == .auto ? "Auto" : self == .rectangular ? "Rectangular" : "Custom" }
    }
    /// How far copied patches may change brightness and colour to fit (Photoshop's Color Adaptation).
    public enum ColorAdaptation: String, Codable, CaseIterable, Sendable, Identifiable {
        case none, `default`, high, veryHigh
        public var id: String { rawValue }
        public var label: String {
            switch self { case .none: "None"; case .default: "Default"; case .high: "High"; case .veryHigh: "Very High" }
        }
        /// Share of the local mean difference a patch takes on (0 = copied as it is).
        public var strength: Float {
            switch self { case .none: 0; case .default: 0.45; case .high: 0.75; case .veryHigh: 1 }
        }
    }
    /// How far copied patches may turn (Photoshop's Rotation Adaptation).
    public enum RotationAdaptation: String, Codable, CaseIterable, Sendable, Identifiable {
        case none, low, medium, high, full
        public var id: String { rawValue }
        public var label: String { rawValue.capitalized }
        /// The extra angles tried, degrees.
        public var angles: [Float] {
            switch self {
            case .none: []
            case .low: [-10, 10]
            case .medium: [-20, -10, 10, 20]
            case .high: [-45, -30, -15, 15, 30, 45]
            case .full: [-135, -90, -45, 45, 90, 135, 180]
            }
        }
    }
    /// Where the result goes.
    public enum Output: String, Codable, CaseIterable, Sendable, Identifiable {
        case newLayer, currentLayer, duplicateLayer
        public var id: String { rawValue }
        public var label: String { self == .newLayer ? "New Layer" : self == .currentLayer ? "Current Layer" : "Duplicate Layer" }
    }

    public var sampling = Sampling.auto
    public var colorAdaptation = ColorAdaptation.default
    public var rotation = RotationAdaptation.none
    /// Let patches grow or shrink (Photoshop's Scale).
    public var scale = false
    /// Let patches flip horizontally (Photoshop's Mirror).
    public var mirror = false
    public var output = Output.newLayer
    /// Inpaint engine id: "content-aware" (built in) or another from the Remove engines (LaMa…).
    public var engine = "content-aware"

    public init() {}
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        sampling = (try? c.decodeIfPresent(Sampling.self, forKey: .sampling)) ?? .auto
        colorAdaptation = (try? c.decodeIfPresent(ColorAdaptation.self, forKey: .colorAdaptation)) ?? .default
        rotation = (try? c.decodeIfPresent(RotationAdaptation.self, forKey: .rotation)) ?? .none
        scale = (try? c.decodeIfPresent(Bool.self, forKey: .scale)) ?? false
        mirror = (try? c.decodeIfPresent(Bool.self, forKey: .mirror)) ?? false
        output = (try? c.decodeIfPresent(Output.self, forKey: .output)) ?? .newLayer
        engine = (try? c.decodeIfPresent(String.self, forKey: .engine)) ?? "content-aware"
    }

    /// The synthesis options these settings mean.
    public var synthOptions: ContentAwareSynth.Options {
        var o = ContentAwareSynth.Options()
        o.colorAdaptation = colorAdaptation.strength
        o.angles = rotation.angles
        o.scales = scale ? [0.8, 1.25] : []
        o.mirror = mirror
        return o
    }
}

/// Patch-based synthesis for Content-Aware Fill, Patch and Content-Aware Move: multi-scale
/// PatchMatch (Barnes et al. 2009; Wexler et al. 2007) like `ContentAwareEngine`, plus what
/// Photoshop's workspace adds: a sampling area patches must come from, patches that may turn,
/// scale and mirror (an atlas of transformed copies of the sampling area searched with the
/// picture), and colour adaptation (patches matched and pasted with their mean brightness and
/// colour shifted towards the place they land).
public enum ContentAwareSynth {
    public struct Options: Sendable, Equatable {
        public var radius = 3                       // 7×7 patches
        /// 0…1: how much of the local mean difference a patch takes on.
        public var colorAdaptation: Float = 0.45
        /// Extra rotations (degrees) and scales tried; Mirror adds flipped copies.
        public var angles: [Float] = []
        public var scales: [Float] = []
        public var mirror = false
        public var seed: UInt64 = 0x5EED
        public init() {}
    }

    struct Level {
        var w: Int, h: Int
        /// The target picture's rows/columns at this level (the atlas sits below it).
        var tw: Int, th: Int
        var rgb: [Float]
        var hole: [Bool]
        /// May be part of a source patch.
        var allowed: [Bool]
        /// Has a colour (gaps between atlas blocks don't).
        var colored: [Bool]
    }

    /// Fills the `hole` pixels of `img` from patches lying entirely in `sample` (both `img`-sized).
    /// `initial`, when given, is the starting guess inside the hole (Patch's content-aware mode
    /// starts from the source it was dragged to). Pixels outside the hole come back unchanged.
    public static func fill(_ img: CAImage, hole: [Bool], sample: [Bool], options o: Options = Options(),
                            initial: CAImage? = nil) -> CAImage {
        let w = img.width, h = img.height
        guard hole.contains(true) else { return img }
        var sampleOK = (0..<(w * h)).map { sample[$0] && !hole[$0] }
        if !sampleOK.contains(true) { sampleOK = hole.map { !$0 } }           // nothing painted: anything outside the hole
        guard sampleOK.contains(true) else { return img }

        let base = buildAtlas(img, hole: hole, sample: sampleOK, initial: initial, options: o)
        var rng = SplitMix(seed: o.seed)
        let r = o.radius
        // pyramid until the hole is a few patches across
        var levels = [base]
        func holeSpan(_ l: Level) -> Int {
            var minX = l.tw, maxX = -1, minY = l.th, maxY = -1
            for y in 0..<l.th { for x in 0..<l.tw where l.hole[y * l.w + x] {
                minX = min(minX, x); maxX = max(maxX, x); minY = min(minY, y); maxY = max(maxY, y)
            } }
            return maxX < 0 ? 0 : max(maxX - minX, maxY - minY) + 1
        }
        while levels.count < 6, let last = levels.last, holeSpan(last) > 4 * r, min(last.tw, last.th) / 2 >= 4 * (2 * r + 1) {
            levels.append(downsample(last))
        }
        if initial == nil { diffuse(&levels[levels.count - 1]) }

        var nnf: [Int] = []
        for li in stride(from: levels.count - 1, through: 0, by: -1) {
            var L = levels[li]
            let W = L.w, H = L.h
            // sources: centres whose whole patch is allowed
            var notAllowedNear = [Bool](repeating: false, count: W * H)
            for y in 0..<H { for x in 0..<W where !L.allowed[y * W + x] {
                for yy in max(0, y - r)...min(H - 1, y + r) { for xx in max(0, x - r)...min(W - 1, x + r) { notAllowedNear[yy * W + xx] = true } }
            } }
            var sources: [Int] = []
            var isSource = [Bool](repeating: false, count: W * H)
            for y in r..<max(r, H - r) { for x in r..<max(r, W - r) where !notAllowedNear[y * W + x] {
                sources.append(y * W + x); isSource[y * W + x] = true
            } }
            if sources.isEmpty { for i in 0..<(W * H) where L.allowed[i] { sources.append(i); isSource[i] = true } }
            guard !sources.isEmpty else { break }
            // targets: centres in the target picture whose patch touches the hole
            var holeNear = [Bool](repeating: false, count: W * H)
            for y in 0..<L.th { for x in 0..<L.tw where L.hole[y * W + x] {
                for yy in max(0, y - r)...min(L.th - 1, y + r) { for xx in max(0, x - r)...min(L.tw - 1, x + r) { holeNear[yy * W + xx] = true } }
            } }
            var targets: [Int] = []
            for y in 0..<L.th { for x in 0..<L.tw where holeNear[y * W + x] { targets.append(y * W + x) } }

            var newNNF = [Int](repeating: -1, count: W * H)
            let coarse = li < levels.count - 1 ? levels[li + 1] : nil
            // the hole starts as the coarser level's result (never what was there before)
            if let c = coarse {
                for y in 0..<L.th { for x in 0..<L.tw where L.hole[y * W + x] {
                    let cx = min(c.w - 1, x / 2), cy = min(c.h - 1, y / 2)
                    let s = (cy * c.w + cx) * 3, d = (y * W + x) * 3
                    L.rgb[d] = c.rgb[s]; L.rgb[d + 1] = c.rgb[s + 1]; L.rgb[d + 2] = c.rgb[s + 2]
                } }
            }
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
            let srcMeans = o.colorAdaptation > 0 ? means(L, r: r) : []
            if coarse != nil {
                let tm = o.colorAdaptation > 0 ? means(L, r: r) : []
                let d = targets.map { distance(L, $0, nnf[$0], r: r, cap: .infinity, alpha: o.colorAdaptation, tMeans: tm, sMeans: srcMeans) }
                vote(&L, nnf: nnf, targets: targets, dist: d, r: r, alpha: o.colorAdaptation, tMeans: tm, sMeans: srcMeans)
            }
            let iterations = li == levels.count - 1 ? 10 : (li == 0 ? 4 : 6)
            for it in 0..<iterations {
                let tm = o.colorAdaptation > 0 ? means(L, r: r) : []
                let d = search(L, nnf: &nnf, targets: targets, isSource: isSource, sources: sources, r: r,
                               reverse: it % 2 == 1, rng: &rng, alpha: o.colorAdaptation, tMeans: tm, sMeans: srcMeans)
                vote(&L, nnf: nnf, targets: targets, dist: d, r: r, alpha: o.colorAdaptation, tMeans: tm, sMeans: srcMeans)
            }
            levels[li] = L
        }
        var out = img
        let L0 = levels[0]
        for y in 0..<h { for x in 0..<w where hole[y * w + x] {
            let s = y * L0.w + x, d = y * w + x
            out.rgb[d * 3] = L0.rgb[s * 3]; out.rgb[d * 3 + 1] = L0.rgb[s * 3 + 1]; out.rgb[d * 3 + 2] = L0.rgb[s * 3 + 2]
        } }
        return out
    }

    // MARK: The atlas

    /// The picture on top, then (in 64-row blocks, so every pyramid level keeps them apart) the
    /// sampling area turned, scaled and mirrored as the options ask.
    static func buildAtlas(_ img: CAImage, hole: [Bool], sample: [Bool], initial: CAImage?, options o: Options) -> Level {
        let w = img.width, h = img.height
        func up(_ v: Int) -> Int { (v + 63) / 64 * 64 }
        // sampling area's box and centre
        var minX = w, minY = h, maxX = -1, maxY = -1
        for y in 0..<h { for x in 0..<w where sample[y * w + x] { minX = min(minX, x); maxX = max(maxX, x); minY = min(minY, y); maxY = max(maxY, y) } }
        let cx = Float(minX + maxX) / 2, cy = Float(minY + maxY) / 2
        let sw = Float(maxX - minX + 1), sh = Float(maxY - minY + 1)

        struct Variant { var angle: Float; var scale: Float; var mirror: Bool }
        var variants: [Variant] = []
        for a in o.angles { variants.append(Variant(angle: a, scale: 1, mirror: false)) }
        for s in o.scales { variants.append(Variant(angle: 0, scale: s, mirror: false)) }
        if o.mirror {
            variants.append(Variant(angle: 0, scale: 1, mirror: true))
            for a in o.angles.prefix(2) { variants.append(Variant(angle: a, scale: 1, mirror: true)) }
        }
        // keep the atlas to about 4 × the picture's area
        let maxVariantArea = Float(w * h) * 4 / Float(max(1, variants.count))

        struct Block { var w: Int; var h: Int; var rgb: [Float]; var ok: [Bool] }
        var blocks: [Block] = []
        for v in variants {
            var k = v.scale
            let rad = v.angle * .pi / 180
            let c = cos(rad), s = sin(rad)
            // the transformed sampling box
            var bw = (abs(c) * sw + abs(s) * sh) * k, bh = (abs(s) * sw + abs(c) * sh) * k
            if bw * bh > maxVariantArea { let f = (maxVariantArea / (bw * bh)).squareRoot(); k *= f; bw *= f; bh *= f }
            let BW = max(1, Int(bw.rounded(.up)) + 2), BH = max(1, Int(bh.rounded(.up)) + 2)
            var rgb = [Float](repeating: 0, count: BW * BH * 3)
            var ok = [Bool](repeating: false, count: BW * BH)
            for y in 0..<BH { for x in 0..<BW {
                // block → picture: undo scale, rotation, mirror about the sampling area's centre
                let dx = (Float(x) - Float(BW) / 2) / k, dy = (Float(y) - Float(BH) / 2) / k
                var px = c * dx + s * dy, py = -s * dx + c * dy
                if v.mirror { px = -px }
                px += cx; py += cy
                let x0 = Int(px.rounded(.down)), y0 = Int(py.rounded(.down))
                guard x0 >= 0, y0 >= 0, x0 + 1 < w, y0 + 1 < h,
                      sample[y0 * w + x0], sample[y0 * w + x0 + 1], sample[(y0 + 1) * w + x0], sample[(y0 + 1) * w + x0 + 1] else { continue }
                let p = img.sample(px, py)
                let i = y * BW + x
                rgb[i * 3] = p.0; rgb[i * 3 + 1] = p.1; rgb[i * 3 + 2] = p.2
                ok[i] = true
            } }
            if ok.contains(true) { blocks.append(Block(w: BW, h: BH, rgb: rgb, ok: ok)) }
        }

        let TW = up(w), TH = up(h)
        let W = max(TW, blocks.map { up($0.w) }.max() ?? 0)
        var H = TH
        var rowsAt: [Int] = []
        for b in blocks { H += 64; rowsAt.append(H); H += up(b.h) }        // a 64-row gap, then the block
        var L = Level(w: W, h: H, tw: TW, th: TH,
                      rgb: [Float](repeating: 0, count: W * H * 3), hole: [Bool](repeating: false, count: W * H),
                      allowed: [Bool](repeating: false, count: W * H), colored: [Bool](repeating: false, count: W * H))
        for y in 0..<h { for x in 0..<w {
            let s = y * w + x, d = y * W + x
            if hole[s], let ini = initial {
                L.rgb[d * 3] = ini.rgb[s * 3]; L.rgb[d * 3 + 1] = ini.rgb[s * 3 + 1]; L.rgb[d * 3 + 2] = ini.rgb[s * 3 + 2]
            } else {
                L.rgb[d * 3] = img.rgb[s * 3]; L.rgb[d * 3 + 1] = img.rgb[s * 3 + 1]; L.rgb[d * 3 + 2] = img.rgb[s * 3 + 2]
            }
            L.hole[d] = hole[s]
            L.allowed[d] = sample[s]
            L.colored[d] = true
        } }
        for (b, row) in zip(blocks, rowsAt) {
            for y in 0..<b.h { for x in 0..<b.w where b.ok[y * b.w + x] {
                let s = y * b.w + x, d = (row + y) * W + x
                L.rgb[d * 3] = b.rgb[s * 3]; L.rgb[d * 3 + 1] = b.rgb[s * 3 + 1]; L.rgb[d * 3 + 2] = b.rgb[s * 3 + 2]
                L.allowed[d] = true
                L.colored[d] = true
            } }
        }
        return L
    }

    static func downsample(_ l: Level) -> Level {
        let w = max(1, l.w / 2), h = max(1, l.h / 2)
        var o = Level(w: w, h: h, tw: max(1, l.tw / 2), th: max(1, l.th / 2),
                      rgb: [Float](repeating: 0, count: w * h * 3), hole: [Bool](repeating: false, count: w * h),
                      allowed: [Bool](repeating: false, count: w * h), colored: [Bool](repeating: false, count: w * h))
        for y in 0..<h { for x in 0..<w {
            var acc: (Float, Float, Float) = (0, 0, 0), n: Float = 0
            var anyHole = false, allAllowed = true, anyColor = false
            for dy in 0..<2 { for dx in 0..<2 {
                let i = min(l.h - 1, y * 2 + dy) * l.w + min(l.w - 1, x * 2 + dx)
                if l.hole[i] { anyHole = true }
                if !l.allowed[i] { allAllowed = false }
                guard l.colored[i] else { continue }
                anyColor = true
                if l.hole[i] { continue }
                acc.0 += l.rgb[i * 3]; acc.1 += l.rgb[i * 3 + 1]; acc.2 += l.rgb[i * 3 + 2]; n += 1
            } }
            let i = y * w + x
            o.hole[i] = anyHole
            o.allowed[i] = allAllowed && !anyHole
            o.colored[i] = anyColor
            if n > 0 { o.rgb[i * 3] = acc.0 / n; o.rgb[i * 3 + 1] = acc.1 / n; o.rgb[i * 3 + 2] = acc.2 / n }
            else if anyHole {
                // keep a starting guess (Patch's initial picture) through the pyramid
                var a: (Float, Float, Float) = (0, 0, 0), m: Float = 0
                for dy in 0..<2 { for dx in 0..<2 {
                    let j = min(l.h - 1, y * 2 + dy) * l.w + min(l.w - 1, x * 2 + dx)
                    guard l.colored[j] else { continue }
                    a.0 += l.rgb[j * 3]; a.1 += l.rgb[j * 3 + 1]; a.2 += l.rgb[j * 3 + 2]; m += 1
                } }
                if m > 0 { o.rgb[i * 3] = a.0 / m; o.rgb[i * 3 + 1] = a.1 / m; o.rgb[i * 3 + 2] = a.2 / m }
            }
        } }
        return o
    }

    /// First guess at the coarsest level: average known neighbours inward.
    static func diffuse(_ l: inout Level) {
        var known = (0..<(l.w * l.h)).map { !l.hole[$0] && l.colored[$0] }
        var remaining = (0..<(l.w * l.h)).filter { l.hole[$0] }.count
        while remaining > 0 {
            var next = known, changed = 0
            for y in 0..<l.th { for x in 0..<l.tw where l.hole[y * l.w + x] && !known[y * l.w + x] {
                var acc: (Float, Float, Float) = (0, 0, 0), n: Float = 0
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

    // MARK: Matching

    /// Each pixel's patch mean (over the coloured pixels), 3 per pixel.
    static func means(_ L: Level, r: Int) -> [Float] {
        let W = L.w, H = L.h
        // summed-area tables of colour and count
        var sat = [Float](repeating: 0, count: (W + 1) * (H + 1) * 4)
        for y in 0..<H {
            var row: (Float, Float, Float, Float) = (0, 0, 0, 0)
            for x in 0..<W {
                let i = y * W + x
                if L.colored[i] { row.0 += L.rgb[i * 3]; row.1 += L.rgb[i * 3 + 1]; row.2 += L.rgb[i * 3 + 2]; row.3 += 1 }
                let o = ((y + 1) * (W + 1) + x + 1) * 4, u = (y * (W + 1) + x + 1) * 4
                sat[o] = sat[u] + row.0; sat[o + 1] = sat[u + 1] + row.1; sat[o + 2] = sat[u + 2] + row.2; sat[o + 3] = sat[u + 3] + row.3
            }
        }
        var out = [Float](repeating: 0, count: W * H * 3)
        for y in 0..<H {
            let y0 = max(0, y - r), y1 = min(H, y + r + 1)
            for x in 0..<W {
                let x0 = max(0, x - r), x1 = min(W, x + r + 1)
                func at(_ yy: Int, _ xx: Int, _ c: Int) -> Float { sat[(yy * (W + 1) + xx) * 4 + c] }
                let n = at(y1, x1, 3) - at(y0, x1, 3) - at(y1, x0, 3) + at(y0, x0, 3)
                guard n > 0 else { continue }
                for c in 0..<3 { out[(y * W + x) * 3 + c] = (at(y1, x1, c) - at(y0, x1, c) - at(y1, x0, c) + at(y0, x0, c)) / n }
            }
        }
        return out
    }

    /// Sum of squared differences between the target patch at p and the source patch at q, after
    /// shifting the source by `alpha` × the difference of their means (target pixels without a
    /// colour are skipped).
    @inline(__always)
    static func distance(_ L: Level, _ p: Int, _ q: Int, r: Int, cap: Float, alpha: Float, tMeans: [Float], sMeans: [Float]) -> Float {
        let W = L.w, H = L.h
        let px = p % W, py = p / W, qx = q % W, qy = q / W
        var b: (Float, Float, Float) = (0, 0, 0)
        if alpha > 0 {
            b = (alpha * (tMeans[p * 3] - sMeans[q * 3]), alpha * (tMeans[p * 3 + 1] - sMeans[q * 3 + 1]), alpha * (tMeans[p * 3 + 2] - sMeans[q * 3 + 2]))
        }
        var d: Float = 0
        return L.rgb.withUnsafeBufferPointer { c in
            L.colored.withUnsafeBufferPointer { col in
                for dy in -r...r {
                    let ay = py + dy, by = qy + dy
                    if ay < 0 || ay >= H || by < 0 || by >= H { continue }
                    for dx in -r...r {
                        let ax = px + dx, bx = qx + dx
                        if ax < 0 || ax >= W || bx < 0 || bx >= W { continue }
                        let ai = ay * W + ax
                        if !col[ai] { continue }
                        let a = ai * 3, bb = (by * W + bx) * 3
                        let e0 = c[a] - c[bb] - b.0, e1 = c[a + 1] - c[bb + 1] - b.1, e2 = c[a + 2] - c[bb + 2] - b.2
                        d += e0 * e0 + e1 * e1 + e2 * e2
                    }
                    if d > cap { return d }
                }
                return d
            }
        }
    }

    static func search(_ L: Level, nnf: inout [Int], targets: [Int], isSource: [Bool], sources: [Int], r: Int,
                       reverse: Bool, rng: inout SplitMix, alpha: Float, tMeans: [Float], sMeans: [Float]) -> [Float] {
        let W = L.w, H = L.h
        var dist = [Float](repeating: .infinity, count: W * H)
        for t in targets { dist[t] = distance(L, t, nnf[t], r: r, cap: .infinity, alpha: alpha, tMeans: tMeans, sMeans: sMeans) }
        let order = reverse ? Array(targets.reversed()) : targets
        let step = reverse ? 1 : -1
        for t in order {
            let x = t % W, y = t / W
            var best = nnf[t], bestD = dist[t]
            func tryQ(_ q: Int) {
                guard q >= 0, q < W * H, isSource[q], q != best else { return }
                let d = distance(L, t, q, r: r, cap: bestD, alpha: alpha, tMeans: tMeans, sMeans: sMeans)
                if d < bestD { bestD = d; best = q }
            }
            for (nx, ny) in [(x + step, y), (x, y + step)] where nx >= 0 && ny >= 0 && nx < W && ny < H {
                let nq = nnf[ny * W + nx]
                guard nq >= 0 else { continue }
                let qx = nq % W - (nx - x), qy = nq / W - (ny - y)
                if qx >= 0, qy >= 0, qx < W, qy < H { tryQ(qy * W + qx) }
            }
            var radius = max(W, H)
            while radius >= 1 {
                let bx = best % W, by = best / W
                let qx = bx + rng.int(2 * radius + 1) - radius, qy = by + rng.int(2 * radius + 1) - radius
                if qx >= 0, qy >= 0, qx < W, qy < H { tryQ(qy * W + qx) }
                radius /= 2
            }
            tryQ(sources[rng.int(sources.count)])
            nnf[t] = best; dist[t] = bestD
        }
        return dist
    }

    /// Each hole pixel = weighted average of what the overlapping patches' matches (shifted by
    /// their colour adaptation) put there; closer matches weigh more.
    static func vote(_ L: inout Level, nnf: [Int], targets: [Int], dist: [Float], r: Int, alpha: Float, tMeans: [Float], sMeans: [Float]) {
        let W = L.w, H = L.h
        var ds = dist.filter { $0.isFinite }
        var sigma2: Float = 1
        if !ds.isEmpty { ds.sort(); sigma2 = max(ds[Int(Double(ds.count - 1) * 0.75)], 1e-4) }
        let distOf: (Int, Int) -> Float = { i, t in dist.count == targets.count ? dist[i] : dist[t] }
        var acc = [Float](repeating: 0, count: W * H * 3)
        var n = [Float](repeating: 0, count: W * H)
        for (k, t) in targets.enumerated() {
            let q = nnf[t]
            guard q >= 0 else { continue }
            let dt = distOf(k, t)
            let wt: Float = dt.isFinite ? exp(-dt / (2 * sigma2)) + 1e-3 : 1e-3
            var b: (Float, Float, Float) = (0, 0, 0)
            if alpha > 0 {
                b = (alpha * (tMeans[t * 3] - sMeans[q * 3]), alpha * (tMeans[t * 3 + 1] - sMeans[q * 3 + 1]), alpha * (tMeans[t * 3 + 2] - sMeans[q * 3 + 2]))
            }
            let tx = t % W, ty = t / W, qx = q % W, qy = q / W
            for dy in -r...r {
                let ay = ty + dy, by = qy + dy
                if ay < 0 || ay >= H || by < 0 || by >= H { continue }
                for dx in -r...r {
                    let ax = tx + dx, bx = qx + dx
                    if ax < 0 || ax >= W || bx < 0 || bx >= W { continue }
                    let a = ay * W + ax
                    guard L.hole[a] else { continue }
                    let s = (by * W + bx) * 3
                    acc[a * 3] += (L.rgb[s] + b.0) * wt; acc[a * 3 + 1] += (L.rgb[s + 1] + b.1) * wt; acc[a * 3 + 2] += (L.rgb[s + 2] + b.2) * wt
                    n[a] += wt
                }
            }
        }
        for i in 0..<(W * H) where L.hole[i] && n[i] > 0 {
            L.rgb[i * 3] = max(0, min(1, acc[i * 3] / n[i]))
            L.rgb[i * 3 + 1] = max(0, min(1, acc[i * 3 + 1] / n[i]))
            L.rgb[i * 3 + 2] = max(0, min(1, acc[i * 3 + 2] / n[i]))
        }
    }

    // MARK: Sampling areas

    /// Photoshop's Auto sampling: the surroundings of the hole, a band about as wide as the hole
    /// (at least `minBand` px), inside the picture. Given the picture, parts of the band that look
    /// nothing like the hole's immediate surroundings (a car next to the tarmac being filled) are
    /// left out, as long as enough of the band stays.
    public static func autoSample(hole: [Bool], width w: Int, height h: Int, minBand: Float = 16, image: CAImage? = nil) -> [Bool] {
        guard let b = CAMask.bounds(hole.map { $0 ? 1 : 0 }, width: w, height: h) else { return [Bool](repeating: true, count: w * h) }
        let band = max(minBand, Float(max(b.width, b.height)) * 0.9)
        let dist = CAMask.distance(to: hole, width: w, height: h)
        let area = (0..<(w * h)).map { !hole[$0] && dist[$0] <= band }
        guard let img = image, img.width == w, img.height == h else { return area }
        // the colour right around the hole
        let ringWidth = max(3, band * 0.15)
        var mean: (Float, Float, Float) = (0, 0, 0), n: Float = 0
        for i in 0..<(w * h) where !hole[i] && dist[i] <= ringWidth {
            mean.0 += img.rgb[i * 3]; mean.1 += img.rgb[i * 3 + 1]; mean.2 += img.rgb[i * 3 + 2]; n += 1
        }
        guard n > 0 else { return area }
        mean = (mean.0 / n, mean.1 / n, mean.2 / n)
        var v: Float = 0
        for i in 0..<(w * h) where !hole[i] && dist[i] <= ringWidth {
            let d0 = img.rgb[i * 3] - mean.0, d1 = img.rgb[i * 3 + 1] - mean.1, d2 = img.rgb[i * 3 + 2] - mean.2
            v += d0 * d0 + d1 * d1 + d2 * d2
        }
        let sd = (v / n).squareRoot()
        let limit = max(0.12, 2.5 * sd)
        // judged on a smoothed picture, so texture inside a similar area doesn't punch holes in it
        let r = max(1, Int(band * 0.05))
        let ch = (0..<3).map { c in CAMask.blur((0..<(w * h)).map { img.rgb[$0 * 3 + c] }, width: w, height: h, radius: r, passes: 1) }
        var similar = area
        for i in 0..<(w * h) where area[i] && dist[i] > ringWidth {
            let d0 = ch[0][i] - mean.0, d1 = ch[1][i] - mean.1, d2 = ch[2][i] - mean.2
            if (d0 * d0 + d1 * d1 + d2 * d2).squareRoot() > limit { similar[i] = false }
        }
        let kept = similar.filter { $0 }.count, all = area.filter { $0 }.count
        return Float(kept) >= Float(all) * 0.3 ? similar : area
    }

    /// Rectangular sampling: a box around the hole, the hole's size again on every side.
    public static func rectangularSample(hole: [Bool], width w: Int, height h: Int, minBand: Float = 16) -> [Bool] {
        guard let b = CAMask.bounds(hole.map { $0 ? 1 : 0 }, width: w, height: h) else { return [Bool](repeating: true, count: w * h) }
        let pad = CGFloat(max(minBand, Float(max(b.width, b.height)) * 0.9))
        let r = b.insetBy(dx: -pad, dy: -pad)
        var out = [Bool](repeating: false, count: w * h)
        for y in max(0, Int(r.minY))..<min(h, Int(r.maxY)) { for x in max(0, Int(r.minX))..<min(w, Int(r.maxX)) where !hole[y * w + x] {
            out[y * w + x] = true
        } }
        return out
    }
}
