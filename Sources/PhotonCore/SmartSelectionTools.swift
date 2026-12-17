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

/// Quick Selection: grows a region from brushed pixels across soft colour changes, stopping at
/// edges (a step between neighbours above `edgeThreshold` in Lab) and at colours unlike anything
/// brushed (further than `colorThreshold` from every brushed colour).
public final class QuickSelection: @unchecked Sendable {
    public let width: Int
    public let height: Int
    /// Lab, lightly blurred, interleaved.
    private let lab: [Float]
    /// Edge strength between a pixel and its right / lower neighbour.
    private let edgeRight: [Float]
    private let edgeDown: [Float]
    public var edgeThreshold: Float = 9
    public var colorThreshold: Float = 26

    private var seeded: [Bool]
    private var seeds: [Int32] = []
    private var model: [SIMD3<Float>] = []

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
        var er = [Float](repeating: .infinity, count: w * h), ed = [Float](repeating: .infinity, count: w * h)
        blurred.withUnsafeBufferPointer { l in
            er.withUnsafeMutableBufferPointer { er in
                ed.withUnsafeMutableBufferPointer { ed in
                    for y in 0..<h {
                        for x in 0..<w {
                            let i = y * w + x, j = i * 3
                            if x + 1 < w {
                                let k = j + 3
                                let d0 = l[j] - l[k], d1 = l[j + 1] - l[k + 1], d2 = l[j + 2] - l[k + 2]
                                er[i] = (d0 * d0 + d1 * d1 + d2 * d2).squareRoot()
                            }
                            if y + 1 < h {
                                let k = j + w * 3
                                let d0 = l[j] - l[k], d1 = l[j + 1] - l[k + 1], d2 = l[j + 2] - l[k + 2]
                                ed[i] = (d0 * d0 + d1 * d1 + d2 * d2).squareRoot()
                            }
                        }
                    }
                }
            }
        }
        lab = blurred; edgeRight = er; edgeDown = ed
        seeded = [Bool](repeating: false, count: w * h)
    }

    /// Starts a new stroke (forgets the brushed pixels).
    public func reset() {
        seeded = [Bool](repeating: false, count: width * height)
        seeds = []; model = []
    }

    public var hasSeeds: Bool { !seeds.isEmpty }

    /// Brushes a dab: every pixel within `radius` is selected, and the colours near its centre
    /// join what the selection grows into.
    public func addDab(x cx: Double, y cy: Double, radius: Double) {
        let r = max(0.5, radius)
        let x0 = max(0, Int((cx - r).rounded(.down))), x1 = min(width - 1, Int((cx + r).rounded(.up)))
        let y0 = max(0, Int((cy - r).rounded(.down))), y1 = min(height - 1, Int((cy + r).rounded(.up)))
        guard x0 <= x1, y0 <= y1 else { return }
        let inner = max(1, r * 0.5)
        for y in y0...y1 {
            for x in x0...x1 {
                let dx = Double(x) + 0.5 - cx, dy = Double(y) + 0.5 - cy
                let d = (dx * dx + dy * dy).squareRoot()
                guard d <= r else { continue }
                let i = y * width + x
                if !seeded[i] { seeded[i] = true; seeds.append(Int32(i)) }
                if d <= inner { learn(i) }
            }
        }
        if model.isEmpty {
            learn(min(height - 1, max(0, Int(cy))) * width + min(width - 1, max(0, Int(cx))))
        }
    }

    /// Adds a pixel's colour to the model unless a close one is there already.
    private func learn(_ i: Int) {
        let c = SIMD3(lab[i * 3], lab[i * 3 + 1], lab[i * 3 + 2])
        let close = colorThreshold * 0.2
        for m in model {
            let d = c - m
            if (d * d).sum() < close * close { return }
        }
        if model.count < 64 { model.append(c) }
    }

    /// The grown region (hard-edged).
    public func grow() -> SelectionBitmap {
        let w = width, h = height
        var out = SelectionBitmap(width: w, height: h)
        guard !seeds.isEmpty else { return out }
        // 0 unknown, 1 inside, 2 rejected by colour
        var state = [UInt8](repeating: 0, count: w * h)
        let et = edgeThreshold, ct2 = colorThreshold * colorThreshold
        let model = self.model
        lab.withUnsafeBufferPointer { l in
            edgeRight.withUnsafeBufferPointer { er in
                edgeDown.withUnsafeBufferPointer { ed in
                    state.withUnsafeMutableBufferPointer { st in
                        out.values.withUnsafeMutableBufferPointer { o in
                            @inline(__always) func fits(_ i: Int) -> Bool {
                                let j = i * 3
                                let c = SIMD3(l[j], l[j + 1], l[j + 2])
                                for m in model {
                                    let d = c - m
                                    if (d * d).sum() <= ct2 { return true }
                                }
                                return false
                            }
                            var queue = [Int32]()
                            queue.reserveCapacity(seeds.count * 4)
                            for s in seeds { let i = Int(s); if st[i] != 1 { st[i] = 1; o[i] = 1; queue.append(s) } }
                            var head = 0
                            while head < queue.count {
                                let i = Int(queue[head]); head += 1
                                let x = i % w
                                @inline(__always) func visit(_ j: Int, _ e: Float) {
                                    guard st[j] == 0, e < et else { return }
                                    if fits(j) { st[j] = 1; o[j] = 1; queue.append(Int32(j)) } else { st[j] = 2 }
                                }
                                if x + 1 < w { visit(i + 1, er[i]) }
                                if x > 0 { visit(i - 1, er[i - 1]) }
                                if i + w < w * h { visit(i + w, ed[i]) }
                                if i >= w { visit(i - w, ed[i - w]) }
                            }
                        }
                    }
                }
            }
        }
        return out
    }

    /// The region as Photoshop leaves it after the stroke: small holes closed, edge anti-aliased.
    public func finish() -> SelectionBitmap {
        Self.cleanUp(grow())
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
