import Foundation

/// A straight edge found in a picture, in its pixels (top-left origin).
public struct LineSegment: Equatable, Sendable {
    public var x1, y1, x2, y2: Double
    public init(x1: Double, y1: Double, x2: Double, y2: Double) { self.x1 = x1; self.y1 = y1; self.x2 = x2; self.y2 = y2 }
    public var length: Double { hypot(x2 - x1, y2 - y1) }
    /// Degrees away from vertical, −90…90 (positive: the top leans right).
    var lean: Double {
        var dx = x2 - x1, dy = y2 - y1
        if dy > 0 { dx = -dx; dy = -dy }
        return atan2(dx, -dy) * 180 / .pi
    }
}

/// Finds straight edges: pixels whose gradients point the same way are grown into regions, and
/// each region that is long, thin and dense becomes a segment (the method of von Gioi's Line
/// Segment Detector, with plain length and density tests in place of its a-contrario one).
enum LineDetector {
    /// The edges at full size, and the faint ones that only show at half of it (the corner where two
    /// white walls meet: a step of a few grey levels, in noise), joined up.
    static func edges(grey: [Float], width w: Int, height h: Int) -> [LineSegment] {
        let least = Double(max(w, h)) * 0.03
        var all = segments(grey: grey, width: w, height: h, minLength: least)
        let hw = w / 2, hh = h / 2
        guard hw > 64, hh > 64, grey.count >= w * h else { return joined(all) }
        var half = [Float](repeating: 0, count: hw * hh)
        grey.withUnsafeBufferPointer { g in
            for y in 0..<hh {
                for x in 0..<hw {
                    let i = 2 * y * w + 2 * x
                    half[y * hw + x] = (g[i] + g[i + 1] + g[i + w] + g[i + w + 1]) / 4
                }
            }
        }
        // only long ones: at this size a short one is as likely noise
        let faint = segments(grey: half, width: hw, height: hh, minLength: least * 1.2, threshold: 0.9)
        for s in faint {
            let t = LineSegment(x1: s.x1 * 2, y1: s.y1 * 2, x2: s.x2 * 2, y2: s.y2 * 2)
            // the ones found already count once
            if !all.contains(where: { covers($0, t) }) { all.append(t) }
        }
        return joined(all)
    }

    /// Whether `t` runs along `s`, within it.
    private static func covers(_ s: LineSegment, _ t: LineSegment) -> Bool {
        let L = s.length, ux = (s.x2 - s.x1) / L, uy = (s.y2 - s.y1) / L
        var inside = 0.0
        for (x, y) in [(t.x1, t.y1), (t.x2, t.y2)] {
            let dx = x - s.x1, dy = y - s.y1
            guard abs(dy * ux - dx * uy) < 5 else { return false }
            inside += min(max(dx * ux + dy * uy, 0), L) * (inside == 0 ? 1 : -1)
        }
        return abs(inside) > 0.4 * t.length
    }

    /// `grey`: rows top first, 0…255, gamma-encoded. Segments shorter than `minLength` are dropped
    /// (leaves, textiles, small objects). `threshold`: the weakest gradient that counts, in grey
    /// levels per pixel: low enough for the corner of two white walls.
    static func segments(grey: [Float], width w: Int, height h: Int, minLength: Double, threshold: Float = 1.6) -> [LineSegment] {
        guard w > 8, h > 8, grey.count >= w * h else { return [] }
        let g = blur(grey, w, h)
        let n = w * h
        var mag = [Float](repeating: 0, count: n), ang = [Float](repeating: 0, count: n)
        var strongest: Float = 0
        g.withUnsafeBufferPointer { g in
            mag.withUnsafeMutableBufferPointer { mag in
                ang.withUnsafeMutableBufferPointer { ang in
                    for y in 0..<(h - 1) {
                        for x in 0..<(w - 1) {
                            let i = y * w + x
                            let a = g[i], b = g[i + 1], c = g[i + w], d = g[i + w + 1]
                            let gx = (b + d - a - c) / 2, gy = (c + d - a - b) / 2
                            let m = (gx * gx + gy * gy).squareRoot()
                            guard m >= threshold else { continue }
                            mag[i] = m
                            ang[i] = atan2f(gx, -gy)            // along the edge, the brighter side on a fixed hand
                            if m > strongest { strongest = m }
                        }
                    }
                }
            }
        }
        guard strongest > 0 else { return [] }

        // seeds from the strongest gradient down (counting sort on its logarithm: faint edges matter too)
        let bins = 512
        let lo = log2f(threshold), span = max(1e-3, log2f(strongest) - lo)
        func bin(_ m: Float) -> Int { min(bins - 1, Int((log2f(m) - lo) / span * Float(bins - 1))) }
        var count = [Int](repeating: 0, count: bins + 1)
        for m in mag where m > 0 { count[bins - 1 - bin(m) + 1] += 1 }
        for i in 1...bins { count[i] += count[i - 1] }
        var order = [Int32](repeating: 0, count: count[bins])
        for i in 0..<n where mag[i] > 0 {
            let b = bins - 1 - bin(mag[i])
            order[count[b]] = Int32(i); count[b] += 1
        }

        var used = [Bool](repeating: false, count: n)
        var region: [Int32] = []
        var out: [LineSegment] = []
        let tolerance = Float.pi / 8
        mag.withUnsafeBufferPointer { mag in
            ang.withUnsafeBufferPointer { ang in
                used.withUnsafeMutableBufferPointer { used in
                    func apart(_ a: Float, _ b: Float) -> Float {
                        var d = abs(a - b)
                        if d > .pi { d = 2 * .pi - d }
                        return d
                    }
                    /// The pixels joined to `seed` whose edges run its way (within `tol`), taking the running mean.
                    func grow(_ seed: Int, _ tol: Float) {
                        region.removeAll(keepingCapacity: true)
                        region.append(Int32(seed)); used[seed] = true
                        var a = ang[seed], sx = cosf(a), sy = sinf(a), k = 0
                        while k < region.count {
                            let i = Int(region[k]); k += 1
                            let x = i % w, y = i / w
                            for yy in max(0, y - 1)...min(h - 1, y + 1) {
                                for xx in max(0, x - 1)...min(w - 1, x + 1) {
                                    let j = yy * w + xx
                                    guard !used[j], mag[j] > 0, apart(ang[j], a) <= tol else { continue }
                                    used[j] = true
                                    region.append(Int32(j))
                                    sx += cosf(ang[j]); sy += sinf(ang[j])
                                    a = atan2f(sy, sx)
                                }
                            }
                        }
                    }
                    for s in order {
                        let seed = Int(s)
                        guard !used[seed] else { continue }
                        grow(seed, tolerance)
                        guard Double(region.count) >= minLength * 0.8 else { continue }
                        if let (line, density) = fit(region, mag, w), line.length >= minLength {
                            if density >= 0.55 { out.append(line); continue }
                            // an edge joined to something that bends away: again, with a tighter tolerance
                            for i in region { used[Int(i)] = false }
                            grow(seed, tolerance / 2)
                            if let (line, density) = fit(region, mag, w), line.length >= minLength, density >= 0.55 { out.append(line) }
                        }
                    }
                }
            }
        }
        return out
    }

    /// The region's line (its principal axis, weighted by the gradient) from end to end, and how
    /// much of the box around it the region fills.
    private static func fit(_ region: [Int32], _ mag: UnsafeBufferPointer<Float>, _ w: Int) -> (LineSegment, Double)? {
        var sw = 0.0, sx = 0.0, sy = 0.0
        for i in region {
            let m = Double(mag[Int(i)])
            sw += m; sx += m * Double(Int(i) % w); sy += m * Double(Int(i) / w)
        }
        guard sw > 0 else { return nil }
        let cx = sx / sw, cy = sy / sw
        var xx = 0.0, yy = 0.0, xy = 0.0
        for i in region {
            let m = Double(mag[Int(i)]), dx = Double(Int(i) % w) - cx, dy = Double(Int(i) / w) - cy
            xx += m * dx * dx; yy += m * dy * dy; xy += m * dx * dy
        }
        let t = 0.5 * atan2(2 * xy, xx - yy)
        let ux = cos(t), uy = sin(t)
        var l0 = Double.infinity, l1 = -Double.infinity, w0 = Double.infinity, w1 = -Double.infinity
        for i in region {
            let dx = Double(Int(i) % w) - cx, dy = Double(Int(i) / w) - cy
            let l = dx * ux + dy * uy, p = dy * ux - dx * uy
            l0 = min(l0, l); l1 = max(l1, l); w0 = min(w0, p); w1 = max(w1, p)
        }
        let length = l1 - l0, across = max(1, w1 - w0 + 1)
        guard length > 0, across <= max(8, length / 6) else { return nil }
        // the gradient sits half a pixel right of and below its pixel's corner, the pixel's centre half more
        let ox = cx + 1, oy = cy + 1
        return (LineSegment(x1: ox + l0 * ux, y1: oy + l0 * uy, x2: ox + l1 * ux, y2: oy + l1 * uy), Double(region.count) / ((length + 1) * across))
    }

    /// A 5-tap binomial blur each way (σ = 1 px): pixel stair-steps and noise would pull the angles about.
    private static func blur(_ src: [Float], _ w: Int, _ h: Int) -> [Float] {
        var a = [Float](repeating: 0, count: w * h), b = a
        src.withUnsafeBufferPointer { s in
            a.withUnsafeMutableBufferPointer { a in
                for y in 0..<h {
                    let r = y * w
                    for x in 0..<w {
                        let l2 = s[r + max(0, x - 2)], l1 = s[r + max(0, x - 1)], r1 = s[r + min(w - 1, x + 1)], r2 = s[r + min(w - 1, x + 2)]
                        a[r + x] = (l2 + r2 + 4 * (l1 + r1) + 6 * s[r + x]) / 16
                    }
                }
            }
        }
        a.withUnsafeBufferPointer { a in
            b.withUnsafeMutableBufferPointer { b in
                for y in 0..<h {
                    let r = y * w, u2 = max(0, y - 2) * w, u1 = max(0, y - 1) * w, d1 = min(h - 1, y + 1) * w, d2 = min(h - 1, y + 2) * w
                    for x in 0..<w { b[r + x] = (a[u2 + x] + a[d2 + x] + 4 * (a[u1 + x] + a[d1 + x]) + 6 * a[r + x]) / 16 }
                }
            }
        }
        return b
    }

    /// Joins segments that are pieces of one edge (a door frame behind its handle, a wall corner
    /// behind a lamp): the same line within `off` pixels, and a gap no longer than the longer piece.
    static func joined(_ list: [LineSegment], off: Double = 1.5) -> [LineSegment] {
        var segs = list.sorted { $0.length > $1.length }
        var i = 0
        while i < segs.count {
            var s = segs[i], grew = false
            let L = s.length, ux = (s.x2 - s.x1) / L, uy = (s.y2 - s.y1) / L
            var j = i + 1
            while j < segs.count {
                let t = segs[j]
                func at(_ x: Double, _ y: Double) -> (along: Double, across: Double) {
                    let dx = x - s.x1, dy = y - s.y1
                    return (dx * ux + dy * uy, abs(dy * ux - dx * uy))
                }
                let a = at(t.x1, t.y1), b = at(t.x2, t.y2)
                let gap = max(0, min(a.along, b.along) - L, -max(a.along, b.along))
                // the far end may be off by what the longer piece's own direction can be
                let allowed = off + 0.004 * max(abs(a.along - L / 2), abs(b.along - L / 2))
                if a.across <= allowed, b.across <= allowed, gap <= L * 0.6 {
                    let ends = [(0, s.x1, s.y1), (L, s.x2, s.y2), (a.along, t.x1, t.y1), (b.along, t.x2, t.y2)].sorted { $0.0 < $1.0 }
                    s = LineSegment(x1: ends[0].1, y1: ends[0].2, x2: ends[3].1, y2: ends[3].2)
                    segs.remove(at: j); grew = true
                    break
                }
                j += 1
            }
            segs[i] = s
            if !grew { i += 1 }
        }
        return segs
    }
}
