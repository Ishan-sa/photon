import Foundation

// The pixel work behind Magic Wand, Quick Selection and Select ▸ Color Range.

/// Magic Wand: pixels whose colour is within `tolerance` (0…255, per channel, like Photoshop) of
/// the clicked pixel; only those connected to it when `contiguous`.
public enum MagicWand {
    public static func select(_ img: RGBABitmap, x: Int, y: Int, tolerance: Int, contiguous: Bool) -> SelectionBitmap {
        let w = img.width, h = img.height
        var out = SelectionBitmap(width: w, height: h)
        guard x >= 0, y >= 0, x < w, y < h else { return out }
        let tol = Int32(max(0, min(255, tolerance)))
        img.pixels.withUnsafeBufferPointer { p in
            let s = (y * w + x) * 4
            let r0 = Int32(p[s]), g0 = Int32(p[s + 1]), b0 = Int32(p[s + 2]), a0 = Int32(p[s + 3])
            @inline(__always) func near(_ i: Int) -> Bool {
                let j = i * 4
                return abs(Int32(p[j]) - r0) <= tol && abs(Int32(p[j + 1]) - g0) <= tol
                    && abs(Int32(p[j + 2]) - b0) <= tol && abs(Int32(p[j + 3]) - a0) <= tol
            }
            out.values.withUnsafeMutableBufferPointer { o in
                if !contiguous {
                    for i in 0..<(w * h) where near(i) { o[i] = 1 }
                    return
                }
                // scanline flood fill (4-connected)
                var stack: [Int] = [y * w + x]
                stack.reserveCapacity(4096)
                while let seed = stack.popLast() {
                    if o[seed] != 0 { continue }
                    let row = seed / w * w, yy = seed / w
                    var l = seed, r = seed
                    while l > row, o[l - 1] == 0, near(l - 1) { l -= 1 }
                    while r < row + w - 1, o[r + 1] == 0, near(r + 1) { r += 1 }
                    for i in l...r { o[i] = 1 }
                    for ny in [yy - 1, yy + 1] where ny >= 0 && ny < h {
                        var inRun = false
                        let off = (ny - yy) * w
                        for i in l...r {
                            let j = i + off
                            if o[j] == 0 && near(j) {
                                if !inRun { stack.append(j); inRun = true }
                            } else {
                                inRun = false
                            }
                        }
                    }
                }
            }
        }
        return out
    }
}

/// Quick Selection: the selection grows out from the brushed pixels along the cheapest paths, where
/// a step costs its length, much more across an edge (a big Lab change between neighbours), and
/// more in colours unlike anything brushed. Everything within `reach` (a multiple of the brush
/// radius) is selected, so it fills to nearby edges and stops there, like Photoshop's.
///
/// While dragging, `grow()` is incremental (new dabs only lower distances); `finish()` recomputes
/// from scratch with everything learned in the stroke.
public final class QuickSelection: @unchecked Sendable {
    public let width: Int
    public let height: Int
    /// Lab, lightly blurred, interleaved.
    private let lab: [Float]

    /// ΔE per px at which crossing a step costs `edgeWeight` extra px of reach.
    public var edgeScale: Float = 5
    public var edgeWeight: Float = 40
    /// ΔE from the brushed colours at which each px costs `colorWeight` extra.
    public var colorScale: Float = 18
    public var colorWeight: Float = 4
    /// Colours further than this from every brushed colour are never selected.
    public var colorLimit: Float = 42
    /// Reach in brush radii.
    public var reachRadii: Float = 10

    private var seeded: [Bool]
    private var seeds: [Int32] = []
    private var model: [SIMD3<Float>] = []
    private var reach: Float = 0

    // Incremental state for the stroke
    private var dist: [Float]
    private var inside: [Float]
    private var modelDist: [Float]
    private var modelGen: [UInt16]
    private var gen: UInt16 = 1
    private var heapD: [Float] = []
    private var heapI: [Int32] = []

    public init(_ img: RGBABitmap) {
        width = img.width; height = img.height
        let raw = LabImage(img).lab
        let w = img.width, h = img.height
        // 3×3 blur per channel, so single noisy pixels don't count as edges
        var blurred = [Float](repeating: 0, count: raw.count)
        raw.withUnsafeBufferPointer { s in
            blurred.withUnsafeMutableBufferPointer { o in
                for y in 0..<h {
                    for x in 0..<w {
                        var a: Float = 0, b: Float = 0, c: Float = 0, n: Float = 0
                        for yy in max(0, y - 1)...min(h - 1, y + 1) {
                            for xx in max(0, x - 1)...min(w - 1, x + 1) {
                                let j = (yy * w + xx) * 3
                                a += s[j]; b += s[j + 1]; c += s[j + 2]; n += 1
                            }
                        }
                        let i = (y * w + x) * 3
                        o[i] = a / n; o[i + 1] = b / n; o[i + 2] = c / n
                    }
                }
            }
        }
        lab = blurred
        let n = w * h
        seeded = [Bool](repeating: false, count: n)
        dist = [Float](repeating: .infinity, count: n)
        inside = [Float](repeating: 0, count: n)
        modelDist = [Float](repeating: 0, count: n)
        modelGen = [UInt16](repeating: 0, count: n)
    }

    /// Starts a new stroke (forgets the brushed pixels).
    public func reset() {
        let n = width * height
        seeded = [Bool](repeating: false, count: n)
        seeds = []; model = []; reach = 0
        clearDistances()
    }

    private func clearDistances() {
        let n = width * height
        dist = [Float](repeating: .infinity, count: n)
        inside = [Float](repeating: 0, count: n)
        heapD = []; heapI = []
    }

    public var hasSeeds: Bool { !seeds.isEmpty }

    /// Brushes a dab (bitmap px): its colours join what the selection grows into, and its
    /// pixels of those colours start the growth.
    public func addDab(x cx: Double, y cy: Double, radius: Double) {
        let r = max(0.5, radius)
        reach = max(reach, Float(r) * reachRadii)
        let x0 = max(0, Int((cx - r).rounded(.down))), x1 = min(width - 1, Int((cx + r).rounded(.up)))
        let y0 = max(0, Int((cy - r).rounded(.down))), y1 = min(height - 1, Int((cy + r).rounded(.up)))
        guard x0 <= x1, y0 <= y1 else { return }
        let inner = max(1, r * 0.5)
        var learned = false
        for y in y0...y1 {
            for x in x0...x1 {
                let dx = Double(x) + 0.5 - cx, dy = Double(y) + 0.5 - cy
                if (dx * dx + dy * dy).squareRoot() <= inner { learned = learn(y * width + x) || learned }
            }
        }
        if model.isEmpty {
            learned = learn(min(height - 1, max(0, Int(cy))) * width + min(width - 1, max(0, Int(cx)))) || learned
        }
        if learned { gen &+= 1; if gen == 0 { gen = 1; modelGen = [UInt16](repeating: 0, count: width * height) } }
        // seeds: the dab's pixels in the brushed colours (the edge of a dab over another object doesn't count)
        for y in y0...y1 {
            for x in x0...x1 {
                let dx = Double(x) + 0.5 - cx, dy = Double(y) + 0.5 - cy
                guard (dx * dx + dy * dy).squareRoot() <= r else { continue }
                let i = y * width + x
                guard !seeded[i], colorDistance(i) <= colorScale else { continue }
                seeded[i] = true
                seeds.append(Int32(i))
                if dist[i] > 0 { dist[i] = 0; push(0, i) }
            }
        }
    }

    /// Adds a pixel's colour to the model unless a close one is there already.
    @discardableResult private func learn(_ i: Int) -> Bool {
        let c = SIMD3(lab[i * 3], lab[i * 3 + 1], lab[i * 3 + 2])
        let close = colorScale * 0.3
        for m in model {
            let d = c - m
            if (d * d).sum() < close * close { return false }
        }
        guard model.count < 32 else { return false }
        model.append(c)
        return true
    }

    /// ΔE from the nearest brushed colour (cached per model version).
    @inline(__always) private func colorDistance(_ i: Int) -> Float {
        if modelGen[i] == gen { return modelDist[i] }
        let c = SIMD3(lab[i * 3], lab[i * 3 + 1], lab[i * 3 + 2])
        var best = Float.infinity
        for m in model {
            let d = c - m
            best = min(best, (d * d).sum())
        }
        let v = best.squareRoot()
        modelDist[i] = v; modelGen[i] = gen
        return v
    }

    // MARK: Heap (min by distance, lazy deletion)

    private func push(_ d: Float, _ i: Int) {
        heapD.append(d); heapI.append(Int32(i))
        var c = heapD.count - 1
        while c > 0 {
            let p = (c - 1) / 2
            guard heapD[p] > heapD[c] else { break }
            heapD.swapAt(p, c); heapI.swapAt(p, c)
            c = p
        }
    }

    private func pop() -> (Float, Int)? {
        guard let d0 = heapD.first else { return nil }
        let i0 = Int(heapI[0])
        let lastD = heapD.removeLast(), lastI = heapI.removeLast()
        if !heapD.isEmpty {
            heapD[0] = lastD; heapI[0] = lastI
            var p = 0
            let n = heapD.count
            while true {
                let l = 2 * p + 1, r = l + 1
                var m = p
                if l < n, heapD[l] < heapD[m] { m = l }
                if r < n, heapD[r] < heapD[m] { m = r }
                guard m != p else { break }
                heapD.swapAt(p, m); heapI.swapAt(p, m)
                p = m
            }
        }
        return (d0, i0)
    }

    /// Runs the growth as far as `reach` and returns the region (hard-edged).
    public func grow() -> SelectionBitmap {
        let w = width, h = height
        let es2 = 1 / (edgeScale * edgeScale), cs2 = 1 / (colorScale * colorScale)
        let ew = edgeWeight, cw = colorWeight, limit = colorLimit, reach = self.reach
        let diag = Float(2).squareRoot()
        let steps: [(dx: Int, dy: Int, len: Float)] = [(1, 0, 1), (-1, 0, 1), (0, 1, 1), (0, -1, 1),
                                                       (1, 1, diag), (-1, 1, diag), (1, -1, diag), (-1, -1, diag)]
        while let (d, i) = pop() {
            guard d <= dist[i] else { continue }               // stale entry
            inside[i] = 1
            let x = i % w, y = i / w
            let j = i * 3
            for s in steps {
                let nx = x + s.dx, ny = y + s.dy
                guard nx >= 0, ny >= 0, nx < w, ny < h else { continue }
                let q = ny * w + nx
                let k = q * 3
                let d0 = lab[j] - lab[k], d1 = lab[j + 1] - lab[k + 1], d2 = lab[j + 2] - lab[k + 2]
                let e2 = (d0 * d0 + d1 * d1 + d2 * d2) / (s.len * s.len)
                let m = colorDistance(q)
                guard m <= limit else { continue }
                let cost = s.len * (1 + ew * e2 * es2 + cw * m * m * cs2)
                let nd = d + cost
                guard nd <= reach, nd < dist[q] else { continue }
                dist[q] = nd
                push(nd, q)
            }
        }
        return SelectionBitmap(width: w, height: h, values: inside)
    }

    /// The stroke's region, recomputed with everything it learned, as Photoshop leaves it:
    /// small holes closed, the edge anti-aliased.
    public func finish() -> SelectionBitmap {
        Self.cleanUp(regrow())
    }

    /// The region recomputed from scratch (the incremental one can lag behind colours learned late).
    public func regrow() -> SelectionBitmap {
        clearDistances()
        for s in seeds { dist[Int(s)] = 0; push(0, Int(s)) }
        return grow()
    }

    public static func cleanUp(_ s: SelectionBitmap) -> SelectionBitmap {
        let closed = SelectionMorphology.contract(SelectionMorphology.expand(s, by: 2), by: 2)
        // keep everything that was grown (closing never removes), then soften the edge a little
        var c = closed
        c.combine(s, .add)
        return c.antialiased()
    }
}

/// Select ▸ Color Range.
public enum ColorRangeSelect {
    public enum Mode: String, CaseIterable, Sendable {
        case sampled, highlights, midtones, shadows, skinTones
        public var label: String {
            switch self {
            case .sampled: "Sampled Colors"
            case .highlights: "Highlights"
            case .midtones: "Midtones"
            case .shadows: "Shadows"
            case .skinTones: "Skin Tones"
            }
        }
    }

    /// How much one pixel is selected. `add` / `subtract` are sampled Lab colours; `fuzziness`
    /// 0…200 like Photoshop (fully selected within a quarter of it, nothing beyond three quarters).
    @inline(__always)
    static func value(_ c: SIMD3<Float>, mode: Mode, add: [SIMD3<Float>], subtract: [SIMD3<Float>], fuzziness: Float) -> Float {
        func near(_ samples: [SIMD3<Float>]) -> Float {
            var best: Float = 0
            let full = fuzziness * 0.25, span = max(1, fuzziness * 0.5)
            for s in samples {
                let d = c - s
                let dist = (d * d).sum().squareRoot()
                let v = min(1, max(0, 1 - (dist - full) / span))
                if v > best { best = v; if best >= 1 { break } }
            }
            return best
        }
        func smooth(_ a: Float, _ b: Float, _ x: Float) -> Float {
            let t = min(1, max(0, (x - a) / (b - a)))
            return t * t * (3 - 2 * t)
        }
        let L = c.x
        switch mode {
        case .sampled:
            let v = near(add)
            return subtract.isEmpty || v == 0 ? v : v * (1 - near(subtract))
        case .highlights: return smooth(62, 82, L)
        case .shadows: return 1 - smooth(18, 38, L)
        case .midtones: return 1 - smooth(14, 32, abs(L - 50))
        case .skinTones:
            // skin sits in a narrow band of warm hues (about 20°–70° in Lab), moderately saturated
            let chroma = (c.y * c.y + c.z * c.z).squareRoot()
            let hue = atan2(c.z, c.y) * 180 / .pi
            let soft = max(4, fuzziness * 0.15)
            let hueV = smooth(18 - soft, 26, hue) * (1 - smooth(62, 70 + soft, hue))
            let chromaV = smooth(6, 12, chroma) * (1 - smooth(48, 56 + soft, chroma))
            let lumV = smooth(18, 28, L) * (1 - smooth(92, 98, L))
            return hueV * chromaV * lumV
        }
    }

    public static func select(_ img: LabImage, mode: Mode, add: [SIMD3<Float>], subtract: [SIMD3<Float>] = [],
                              fuzziness: Double, invert: Bool = false) -> SelectionBitmap {
        var out = SelectionBitmap(width: img.width, height: img.height)
        let f = Float(max(0, min(200, fuzziness)))
        img.lab.withUnsafeBufferPointer { l in
            out.values.withUnsafeMutableBufferPointer { o in
                for i in 0..<o.count {
                    let v = value(SIMD3(l[i * 3], l[i * 3 + 1], l[i * 3 + 2]), mode: mode, add: add, subtract: subtract, fuzziness: f)
                    o[i] = invert ? 1 - v : v
                }
            }
        }
        return out
    }
}
