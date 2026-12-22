import CoreGraphics
import Foundation

// What tells a wall from the sky when both are the same colour. An overcast sky and a white house
// differ by a level or two, or by nothing at all once they're blown out, so colour can't decide.
// Edges can: where a wall meets the sky there is a line that is long, straight and sharp however
// faint it is, and clouds have none. `seams` finds those lines; sky doesn't pass through them.

extension SkyMatte.Fields {
    /// Long straight sharp steps, down to about 1.5 of 255 in brightness (a line's worth of pixels is
    /// averaged on either side, so grain doesn't hide them; JPEG's colour blocks are noisier, so a
    /// step in colour alone has to be larger), at half the size of `col`. A wire is no seam: it's the
    /// same sky on both sides of it. Only looked for near `wanted`.
    static func seams(_ col: Planes, wanted: [Bool]) -> (on: [Bool], eaves: [Bool], w: Int, h: Int) {
        let small = col.downsampled(2), w = small.w, h = small.h, W = col.w, H = col.h
        var ask = Plane(w: w, h: h)
        for y in 0..<h { for x in 0..<w where wanted[min(y * 2, H - 1) * W + min(x * 2, W - 1)] || wanted[min(y * 2 + 1, H - 1) * W + min(x * 2 + 1, W - 1)] { ask.v[y * w + x] = 1 } }
        ask = ask.maxFilter(3)
        let half = max(7, Int((Float(max(w, h)) * 0.0098).rounded())), m = half + 7, dirs = 16
        // (brightness, blue − red), with the border repeated outwards so lines are found right up to it
        let pw = w + 2 * m, ph = h + 2 * m
        var px = [SIMD2<Float>](repeating: .zero, count: pw * ph)
        for y in 0..<ph { let yy = min(max(y - m, 0), h - 1) * w; for x in 0..<pw {
            let i = yy + min(max(x - m, 0), w - 1)
            px[y * pw + x] = SIMD2(0.2126 * small.r.v[i] + 0.7152 * small.g.v[i] + 0.0722 * small.b.v[i], small.b.v[i] - small.r.v[i])
        } }
        // offsets of the samples: along the line, 1 px and 3 + 5 px to either side
        struct Way { var n1: [Int] = [], p1: [Int] = [], n3: [Int] = [], p3: [Int] = [], n5: [Int] = [], p5: [Int] = [] }
        let ways: [Way] = (0..<dirs).map { k in
            let a = Float(k) / Float(dirs) * .pi, ux = cos(a), uy = sin(a)
            var o = Way()
            for t in -half...half {
                func at(_ d: Float) -> Int { Int((Float(t) * uy + d * ux).rounded()) * pw + Int((Float(t) * ux - d * uy).rounded()) }
                o.n1.append(at(-1)); o.p1.append(at(1)); o.n3.append(at(-3)); o.p3.append(at(3)); o.n5.append(at(-5)); o.p5.append(at(5))
            }
            return o
        }
        let least = SIMD2<Float>(0.006, 0.02), N = Float(2 * half)
        var out = [Bool](repeating: false, count: w * h), strong = out, along = [UInt8](repeating: 0, count: w * h)
        out.withUnsafeMutableBufferPointer { o in strong.withUnsafeMutableBufferPointer { st in along.withUnsafeMutableBufferPointer { way in
            nonisolated(unsafe) let o = o, st = st, way = way
            px.withUnsafeBufferPointer { p in
                nonisolated(unsafe) let p = p
                DispatchQueue.concurrentPerform(iterations: h) { y in
                    for x in 0..<w where ask.v[y * w + x] > 0 {
                        let i = (y + m) * pw + x + m
                        for (dir, q) in ways.enumerated() {
                            // a quick look first
                            var s = SIMD2<Float>()
                            for t in stride(from: 0, through: 2 * half, by: 4) { s += p[i + q.p3[t]] - p[i + q.n3[t]] }
                            let few = Float(half / 2 + 1)
                            guard abs(s.x) > 0.004 * few || abs(s.y) > 0.013 * few else { continue }
                            var a = SIMD2<Float>(), b = a, near = a, sq = a
                            for t in 0...(2 * half) {
                                let d = (p[i + q.p3[t]] + p[i + q.p5[t]] - p[i + q.n3[t]] - p[i + q.n5[t]]) * 0.5
                                if t < half { a += d; sq += d * d } else if t > half { b += d; sq += d * d }
                                near += p[i + q.p1[t]] - p[i + q.n1[t]]
                            }
                            a /= Float(half); b /= Float(half); near /= Float(2 * half + 1)
                            let f = (a + b) / 2, sd = (sq / N - f * f)
                            for c in 0..<2 {
                                let far = abs(f[c]), f2 = far * far
                                // one step all along (either half has it too), nearly all of it within 2 px as a cloud's
                                // never is, and clear of the noise
                                if far > least[c], a[c] * f[c] > 0.5 * f2, b[c] * f[c] > 0.5 * f2, near[c] * f[c] > (far > least[c] * 5 ? 0.5 : 0.7) * f2, f2 * N > 110 * max(sd[c], 0) { o[y * w + x] = true; way[y * w + x] = UInt8(dir); if far > least[c] * 5 { st[y * w + x] = true }; break }
                            }
                            if o[y * w + x] { break }
                        }
                    }
                }
            }
        } } }
        // A building's lines go on; grain and the texture in clouds give bits no longer than the
        // stretch that was averaged.
        let parts = MaskPlane.components(out, w, h)
        var x0 = [Int](repeating: w, count: parts.size.count), x1 = [Int](repeating: 0, count: parts.size.count), y0 = x0, y1 = x1, hard = x1
        for i in 0..<(w * h) where parts.label[i] >= 0 { let k = Int(parts.label[i]); x0[k] = min(x0[k], i % w); x1[k] = max(x1[k], i % w); y0[k] = min(y0[k], i / w); y1[k] = max(y1[k], i / w); if strong[i] { hard[k] += 1 } }
        for i in 0..<(w * h) where parts.label[i] >= 0 { let k = Int(parts.label[i]); if max(x1[k] - x0[k], y1[k] - y0[k]) < (hard[k] * 2 > parts.size[k] ? 2 : 4) * half { out[i] = false } }
        // the long ones that aren't upright: a roof has them
        var eaves = [Bool](repeating: false, count: w * h)
        let roof = max(w, h) * 3 / 100
        for i in 0..<(w * h) where out[i] {
            let k = Int(parts.label[i]), across = x1[k] - x0[k]
            if across >= roof, y1[k] - y0[k] < across * 3 / 2 { eaves[i] = true }
        }
        // a line was only seen where it goes on both ways: draw it out to its ends, or the sky gets
        // into the wall at the corner under the eaves (upright ones: long flat lines are often cloud)
        let found = out
        for y in 0..<h { for x in 0..<w where found[y * w + x] {
            let a = Float(along[y * w + x]) / Float(dirs) * .pi, ux = cos(a), uy = sin(a)
            guard abs(uy) > 0.45 else { continue }
            for t in stride(from: -half - 2, through: half + 2, by: 1) {
                let xx = x + Int((Float(t) * ux).rounded()), yy = y + Int((Float(t) * uy).rounded())
                if xx >= 0, yy >= 0, xx < w, yy < h { out[yy * w + xx] = true }
            }
        } }
        return (out, eaves, w, h)
    }


    /// Which of Select Sky's guess is sky, looked at on the 2048 px copy.
    ///
    /// The open sky is what can be walked to from the top of it with some room to either side,
    /// without crossing an edge (clouds have soft ones) or a seam. Every other patch of its colour is
    /// a gap in something in front, or a wall. Small ones count when they look like gaps: among
    /// branches, or with known sky just across something thin. A large one has to be the same sky as
    /// the one across a wire, a pole or a bough, or clear blue at the edge of the picture; if not it
    /// stays as it is, and is counted in `leftOut` when it could have been sky. A wall painted over
    /// goes unnoticed; a piece of sky left as it was doesn't.
    ///
    /// `doubt`: single pixels to look at again at full size. `allow`: 0 where nothing can be sky.
    static func settle(_ fit: MaskPlane, _ col: Planes, _ built: (line: Plane, amount: Plane), claimed: [Bool], reach: Int, blue: Bool, room: Bool)
        -> (sky: MaskPlane, doubt: MaskPlane, allow: Plane, alike: Float, leafy: Plane, base: Planes?, leftOut: Int) {
        let w = fit.w, h = fit.h, n = w * h, edge = Float(max(w, h)), L = col.luma
        let soft = Planes(r: col.r.boxed(1), g: col.g.boxed(1), b: col.b.boxed(1))
        // (a dark frame has a dark sky)
        let tones = stride(from: 0, to: n, by: 97).map { L.v[$0] }.sorted(), dim = min(0.4, max(0.15, tones[tones.count / 2] * 1.5))
        /// Clear sky blue, at least by its colour.
        func isBlue(_ i: Int) -> Bool {
            let r = col.r.v[i], g = col.g.v[i], b = col.b.v[i], d = b - r
            return d > 0.12 && g > r + d * 0.25 && g < r + d * 0.85 && L.v[i] > dim
        }
        let azure = (0..<n).map(isBlue)
        // in a room there may be cloud in the windows too, and a ceiling as bright: only what is joined to the blue counts
        let cand = (0..<n).map { fit.v[$0] > 0.5 || azure[$0] || (room && L.v[$0] > 0.8) }
        let nothing = (fit, MaskPlane(w: w, h: h), Plane(w: w, h: h, fill: 1), Float(0.05), Plane(w: w, h: h), nil as Planes?, 0)
        let none = (MaskPlane(w: w, h: h), MaskPlane(w: w, h: h), Plane(w: w, h: h, fill: 1), Float(0.05), Plane(w: w, h: h), nil as Planes?, 0)
        guard cand.contains(true) else { return nothing }

        // 1. the open sky
        let seam = seams(col, wanted: cand)
        func cut(_ i: Int) -> Bool { seam.on[min(i / w / 2, seam.h - 1) * seam.w + min(i % w / 2, seam.w - 1)] }
        func step(_ i: Int, _ j: Int) -> Float { let d = soft.rgb(i) - soft.rgb(j); return max(abs(d.x), abs(d.y), abs(d.z)) }
        var open = cand
        for y in 0..<h { for x in 0..<w {
            let i = y * w + x
            guard cand[i] else { continue }
            if cut(i) || (x < w - 1 && step(i, i + 1) > 0.06) || (y < h - 1 && step(i, i + w) > 0.06) { open[i] = false }
        } }
        var space = room ? max(2, Int(edge * 0.002)) : max(3, Int(edge * 0.0045)), parts = MaskPlane.components(roomy(open, w: w, h: h, room: space), w, h)
        while parts.size.isEmpty, space > 1 { space /= 2; parts = MaskPlane.components(roomy(open, w: w, h: h, room: space), w, h) }
        // nowhere open: a street from above, a lawn
        guard !parts.size.isEmpty else { return none }
        // the piece to start from: the biggest, preferring ones that reach the top, high up and
        // bright, and when Vision says the sky is blue the bluest (a ceiling or a wall reaches the top too)
        var bright = [Float](repeating: 0, count: parts.size.count), row = bright, tint = [Float](repeating: 0, count: parts.size.count), high = [Bool](repeating: false, count: parts.size.count)
        for i in 0..<n where parts.label[i] >= 0 { let k = Int(parts.label[i]); tint[k] += col.b.v[i] - col.r.v[i]; bright[k] += L.v[i]; row[k] += Float(i / w); if i / w < 2 * space + 8 { high[k] = true } }
        // how many of its columns have none of the others above it (a pale wall mostly has the sky there)
        var columns = [Int](repeating: 0, count: parts.size.count), first = columns
        for x in 0..<w {
            var seen: Set<Int32> = []
            for y in 0..<h { let k = parts.label[y * w + x]; if k >= 0, !seen.contains(k) { columns[Int(k)] += 1; if seen.isEmpty { first[Int(k)] += 1 }; seen.insert(k) } }
        }
        func worth(_ c: Int) -> Float {
            let clear = Float(first[c]) / Float(max(columns[c], 1))
            let m = Float(parts.size[c]) * (0.05 + clear * clear), up = 1 - row[c] / Float(parts.size[c]) / Float(h), l = bright[c] / Float(parts.size[c])
            return m * (high[c] ? 3 : 1) * up * up * pow(l, 6) * (blue ? 1 + min(max(tint[c] / Float(parts.size[c]), 0), 0.3) / 0.05 : 1)
        }
        let main = Int32(parts.size.indices.max { worth($0) < worth($1) }!)
        if !room, parts.size[Int(main)] < n / 1000 { return none }
        // Clear blue elsewhere is the sky as well, behind whatever parts the two: a post, a tree, a
        // window's frame. Not when it's under more of the sky: then it's a blue wall, or a reflection.
        var blues = [Int](repeating: 0, count: parts.size.count), guessed = blues, sum3 = [SIMD3<Float>](repeating: .zero, count: parts.size.count)
        for i in 0..<n where parts.label[i] >= 0 { let k = Int(parts.label[i]); if azure[i] { blues[k] += 1; sum3[k] += col.rgb(i) }; if fit.v[i] > 0.5 { guessed[k] += 1 } }
        func hue(_ k: Int) -> (at: Float, light: Float, deep: Float) { let c = sum3[k] / Float(max(blues[k], 1)); return ((c.y - c.x) / max(c.z - c.x, 0.01), 0.2126 * c.x + 0.7152 * c.y + 0.0722 * c.z, c.z - c.x) }
        var edgewise = [Int](repeating: 0, count: parts.size.count)
        for y in 0..<h { for x in [2 * space, w - 1 - 2 * space] where parts.label[y * w + x] >= 0 { edgewise[Int(parts.label[y * w + x])] += 1 } }
        let sample = stride(from: 0, to: n, by: 97).map { L.v[$0] }.sorted(), middling = sample[sample.count / 2]
        let m = Int(main), mainBlue = blues[m] * 20 > parts.size[m] ? hue(m) : nil
        var keep = parts.size.indices.map { k -> Bool in
            if room {
                // the brightest blue there is, not low down (a chair, a rug) nor against the side (a door)
                let warm = tint[k] / Float(parts.size[k]) < -0.01 && bright[k] / Float(parts.size[k]) < 0.93
                return (guessed[k] * 2 > parts.size[k] && !(warm || (parts.size[k] > n / 8 && blues[k] * 4 < parts.size[k]))) || (blues[k] * 4 > parts.size[k] && parts.size[k] > n / 6000 && hue(k).light > max(0.42, middling * 1.1)
                    && row[k] / Float(parts.size[k]) < Float(h) * 0.5 && edgewise[k] < h / 5)
            }
            if k == m { return true }
            // pale sky beyond a bundle of wires: up there, nothing over it, the same tint and as light
            let size = Float(parts.size[k]), all = Float(parts.size[m])
            if parts.size[k] > n / 500, first[k] * 20 > columns[k] * 19, row[k] / size < Float(h) * 0.25, tint[k] / size > 0.025,
               abs(tint[k] / size - tint[m] / all) < 0.022, abs(bright[k] / size - bright[m] / all) < 0.045 { return true }
            guard blues[k] * 3 > parts.size[k], parts.size[k] > n / 12000, first[k] * 2 > columns[k], row[k] / Float(parts.size[k]) < Float(h) * 0.62 else { return false }
            let c = hue(k)
            guard let b = mainBlue else { return blue && c.deep > 0.2 }
            return abs(c.at - b.at) < 0.16 && c.light > b.light * 0.75 && c.deep < b.deep * 1.6 + 0.05
        }
        // and deep blue that only a wire or a strip of cloud parts from it (a painted wall is paler)
        if !room, let b = mainBlue ?? (blue ? (at: 0.45, light: 0.6, deep: 0.3) : nil) {
            for _ in 0..<6 {
                var thin = [Int](repeating: 0, count: parts.size.count)
                for x in 0..<w {
                    var last = -1
                    for y in 0..<h {
                        let k = Int(parts.label[y * w + x])
                        guard k >= 0 else { continue }
                        if keep[k] { last = y } else if last >= 0, y > 0, parts.label[(y - 1) * w + x] != Int32(k) { if y - last < Int(edge * 0.03) { thin[k] += 1 }; last = -1 }
                    }
                }
                var more = false
                for k in parts.size.indices where !keep[k] && blues[k] * 2 > parts.size[k] && thin[k] * 5 > columns[k] * 2 && row[k] / Float(parts.size[k]) < Float(h) * 0.55 {
                    let c = hue(k)
                    if c.deep > 0.2, abs(c.at - b.at) < 0.16, c.light > b.light * 0.9 { keep[k] = true; more = true }
                }
                guard more else { break }
            }
        }
        // A window with the sky in it: nothing in the first guess, and a straight edge right over it and down both sides.
        if !room {
            let near = 3 * space + 6
            for k in parts.size.indices where keep[k] && k != m && parts.size[k] > n / 12000 && guessed[k] * 10 < parts.size[k] {
                var x0 = w, x1 = 0, y0 = h, y1 = 0
                for i in 0..<n where parts.label[i] == Int32(k) { x0 = min(x0, i % w); x1 = max(x1, i % w); y0 = min(y0, i / w); y1 = max(y1, i / w) }
                func edged(_ along: ClosedRange<Int>, _ at: (Int, Int) -> (x: Int, y: Int)) -> Bool {
                    let hits = along.count { a in (0...near).contains { let q = at(a, $0); return q.x >= 0 && q.y >= 0 && q.x < w && q.y < h && cut(q.y * w + q.x) } }
                    return hits * 5 >= along.count * 4
                }
                if edged(x0...x1, { ($0, y0 - $1) }), edged(y0...y1, { (x0 - $1, $0) }), edged(y0...y1, { (x1 + $1, $0) }) { keep[k] = false }
            }
        }
        var reached = (0..<n).map { parts.label[$0] >= 0 && keep[Int(parts.label[$0])] }
        // back out to its edges
        var queue: [Int32] = [], next: [Int32] = []
        for i in 0..<n where reached[i] { queue.append(Int32(i)) }
        for _ in 0..<(5 * space + 20) where !queue.isEmpty {
            next = []
            for q in queue {
                let i = Int(q), x = i % w
                for j in [x > 0 ? i - 1 : -1, x < w - 1 ? i + 1 : -1, i - w, i + w] where j >= 0 && j < n && !reached[j] && cand[j] && !cut(j) && step(i, j) < 0.03 { reached[j] = true; next.append(Int32(j)) }
            }
            queue = next
        }
        // through what has the blue of the air in it, as far as it goes (in a window only what is clear blue)
        queue = (0..<n).compactMap { reached[$0] ? Int32($0) : nil }
        var turn = 0
        while turn < queue.count {
            let i = Int(queue[turn]), x = i % w; turn += 1
            for j in [x > 0 ? i - 1 : -1, x < w - 1 ? i + 1 : -1, i - w, i + w] where j >= 0 && j < n && !reached[j] && cand[j] && !cut(j) && step(i, j) < 0.025 && (room ? azure[i] && azure[j] : soft.b.v[j] - soft.r.v[j] > 0.1 && L.v[j] > dim) { reached[j] = true; queue.append(Int32(j)) }
        }
        // What lies wholly inside it belongs to it: a cloud's hard edge, a bird. So does a piece beside
        // it that has the blue of the air in it and is as light: a bank of cloud over the horizon (hills
        // are darker, and walls have no blue in them).
        for _ in 0..<2 {
            let piece = MaskPlane.components((0..<n).map { cand[$0] && !reached[$0] }, w, h), np = piece.size.count
            var rim = [Int](repeating: 0, count: np), other = rim, blueness = [Float](repeating: 0, count: np), light = blueness, beside = blueness, straight = blueness, depth = rim
            for i in 0..<n where piece.label[i] >= 0 {
                let k = Int(piece.label[i]), x = i % w
                blueness[k] += col.b.v[i] - col.r.v[i]; light[k] += L.v[i]; depth[k] += i / w; straight[k] += built.line.v[i]
                for j in [x > 0 ? i - 1 : -1, x < w - 1 ? i + 1 : -1, i - w, i + w] where j >= 0 && j < n && piece.label[j] != piece.label[i] {
                    if reached[j] { rim[k] += 1; beside[k] += L.v[j] } else { other[k] += 1 }
                }
            }
            let joins = (0..<np).map { k -> Bool in
                let m = Float(piece.size[k])
                if other[k] * 20 < rim[k], piece.size[k] < n / 200 { return true }
                let deep = tint[Int(main)] / Float(parts.size[Int(main)]), kin = blueness[k] > m * deep * 0.4, high = depth[k] / piece.size[k] < h / 5 && blueness[k] > m * deep * 0.7
                return !room && rim[k] * (high ? 7 : 5) > other[k] && (kin || straight[k] < m * 0.62) && blueness[k] / m > 0.035 && light[k] / m > beside[k] / Float(max(rim[k], 1)) - (blueness[k] / m > 0.05 ? 0.055 : 0.03) && depth[k] / piece.size[k] < h * 62 / 100
            }
            guard joins.contains(true) else { break }
            for i in 0..<n where piece.label[i] >= 0 && joins[Int(piece.label[i])] { reached[i] = true }
        }
        if room {
            guard reached.contains(true) else { return nothing }
            return (MaskPlane(w: w, h: h, v: reached.map { $0 ? 1 : 0 }), MaskPlane(w: w, h: h), Plane(w: w, h: h, fill: 1), 0.05, Plane(w: w, h: h), nil, 0)
        }
        var known = Plane(w: w, h: h)
        // (not a wire or a twig the first guess took along: they'd darken the sky's colour round them)
        let around = L.maxFilter(3)
        for i in 0..<n where reached[i] && (fit.v[i] > 0.95 || azure[i]) && L.v[i] > around.v[i] - 0.08 { known.v[i] = 1 }
        guard known.v.reduce(0, +) > 50 else { return nothing }
        let B = spread(col, known, reach: Double(reach) * 12)
        // how much the open sky strays from its own smooth average: what still counts as its colour
        var stray: [Float] = []
        for i in stride(from: 0, to: n, by: 13) where known.v[i] > 0 { stray.append(SkyMatte.distance(col.rgb(i), B.rgb(i))) }
        stray.sort()
        let alike = min(max(0.016 + 3 * (stray.isEmpty ? 0 : stray[stray.count / 2]), 0.022), 0.05)

        // 2. the other patches of its colour
        let near = known.maxFilter(Int(edge * 0.045)), far = known.maxFilter(Int(edge * 0.14)), wide = known.maxFilter(Int(edge * 0.35))
        var out = fit
        for i in 0..<n where reached[i] { out.v[i] = max(out.v[i], azure[i] ? 1 : 0) }
        var on = [Bool](repeating: false, count: n)
        for i in 0..<n where !reached[i] && (wide.v[i] > 0 || cand[i]) {
            if cand[i] { out.v[i] = 0 }
            on[i] = !cut(i) && SkyMatte.away(col.rgb(i), B.rgb(i)) < alike * 1.3
        }
        let c = MaskPlane.components(on, w, h), nc = c.size.count
        struct Patch {
            var line: Float = 0, busy: Float = 0, away: Float = 0, blue: Float = 0, wasBlue: Float = 0, taken = 0, guessed = 0
            var leaves = 0, cuts = 0, under = 0, roofed = false, close = false, inReach = false, top = 0, side = 0, first = Int.max
            var rim: [Int32] = [], rimLine: Float = 0, off = SIMD3<Float>(), light: Float = 0
        }
        var p = [Patch](repeating: Patch(), count: nc)
        for i in 0..<n where c.label[i] >= 0 {
            let k = Int(c.label[i]), x = i % w, y = i / w
            p[k].line += built.line.v[i]; p[k].busy += built.amount.v[i]; p[k].away += SkyMatte.away(col.rgb(i), B.rgb(i))
            p[k].blue += col.b.v[i] - col.r.v[i]; p[k].wasBlue += B.b.v[i] - B.r.v[i]
            p[k].off += col.rgb(i) - B.rgb(i); let v = col.rgb(i); p[k].light += max(v.x, v.y, v.z)
            if near.v[i] > 0 { p[k].close = true }
            if far.v[i] > 0 { p[k].inReach = true }
            if claimed[i] { p[k].taken += 1 }
            if fit.v[i] > 0.5 { p[k].guessed += 1 }
            if y < 3 { p[k].top += 1 }
            if x < 3 || x > w - 4 { p[k].side += 1 }
            p[k].first = min(p[k].first, y)
            guard x > 0, y > 0, x < w - 1, y < h - 1, c.label[i - 1] != c.label[i] || c.label[i + 1] != c.label[i] || c.label[i - w] != c.label[i] || c.label[i + w] != c.label[i] else { continue }
            p[k].rim.append(Int32(i)); p[k].rimLine += built.line.v[i]
            if built.line.v[i] < 0.45, built.amount.v[i] > 0.015 { p[k].leaves += 1 }
            if cut(i - 1) || cut(i + 1) || cut(i - w) || cut(i + w) { p[k].cuts += 1 }
        }
        for k in 0..<nc { let m = Float(c.size[k]); p[k].line /= m; p[k].busy /= m; p[k].away /= m; p[k].blue /= m; p[k].wasBlue /= m; p[k].rimLine /= Float(max(p[k].rim.count, 1)); p[k].off /= m; p[k].light /= m }
        // the lowest row of the open sky, but for a sliver
        func lowest(_ sky: [Bool]) -> Int {
            var rows = [Int](repeating: 0, count: h), all = 0, low = 0, sum = 0
            for i in 0..<n where sky[i] { rows[i / w] += 1; all += 1 }
            while low < h - 1, sum < all * 998 / 1000 { sum += rows[low]; low += 1 }
            return low + Int(edge * 0.015)
        }
        var low = lowest(reached)

        /// Of a patch's rim, how much has known sky just across something darker (`over`), across a
        /// mere line (`thin`), and the same sky at that: no step in colour from one to the other (`same`),
        /// with plenty more of it behind (`clear`). `up`: of what faces up (`above`), how much has the same sky over it.
        let r = max(4, Int(edge * 0.008)), hair = max(3, r * 3 / 8 + 1), deep = Int(edge * 0.05)
        let ways = [(1, 0), (-1, 0), (0, -1), (-1, -1), (1, -1), (0, 1), (1, 1), (-1, 1)]
        func across(_ k: Int, _ sky: [Bool]) -> (over: Int, thin: Int, same: Int, clear: Int, up: Int, above: Int, all: Int) {
            var o = (over: 0, thin: 0, same: 0, clear: 0, up: 0, above: 0, all: 0)
            let roomy = c.size[k] > n / 8000                                 // open sky under a crown, not a spot on a wall
            for q in p[k].rim {
                let i = Int(q), x = i % w, y = i / w, reach = p[k].rimLine < 0.4 || (roomy && built.line.v[i] < 0.4) ? r * 2 : r     // a trunk is wider than a wire
                // (what lies under a wide one is the ground, sky or not)
                for (dx, dy) in roomy ? ways.prefix(5) : ways[...] where c.label[(y + dy) * w + x + dx] != c.label[i] {
                    var dark = L.v[i], hit = 0, back = false
                    let was = o.same
                    for d in 1...reach {
                        let xx = x + dx * d, yy = y + dy * d
                        guard xx >= 0, yy >= 0, xx < w, yy < h else { back = true; break }      // the picture's edge says nothing
                        let j = yy * w + xx
                        if c.label[j] == c.label[i] { back = true; break }
                        if sky[j] {
                            if dark < L.v[i] - 0.06 {
                                hit = d
                                // compared a little way in on both sides, clear of the edges' blur
                                let a = min(max(y - dy * 3, 0), h - 1) * w + min(max(x - dx * 3, 0), w - 1), b = min(max(yy + dy * 3, 0), h - 1) * w + min(max(xx + dx * 3, 0), w - 1)
                                if SkyMatte.distance(soft.rgb(a), soft.rgb(b)) < 0.012 + alike * 0.3 {
                                    o.same += 1
                                    // under a wire there's nothing for a while; under a roof's edge there are windows
                                    var e = 3
                                    while e <= deep { let xx = x - dx * e, yy = y - dy * e; if xx < 0 || yy < 0 || xx >= w || yy >= h { e = deep + 1; break }; if !on[yy * w + xx] { break }; e += 3 }
                                    if e > deep { o.clear += 1 }
                                }
                            }
                            break
                        }
                        dark = min(dark, L.v[j])
                    }
                    if !back { o.all += 1; if dy < 0, dx == 0 { o.above += 1; if o.same > was { o.up += 1 } }; if hit > 0 { o.over += 1; if hit <= hair { o.thin += 1 } } }
                }
            }
            return o
        }

        // Under a roof: straight up from here is a long edge, and over that the open sky. (Sky behind a
        // tree has only leaves over it, and from inside a porch there's no sky over the edge.)
        var under = [Bool](repeating: false, count: n)
        /// A wire: thin and dark, with the same light right over it and right under it. An eave is wider.
        let thin = max(6, Int(edge * 0.005))
        func isWire(_ x: Int, _ y: Int) -> Bool {
            let d = (max(y - thin, 0)...min(y + thin, h - 1)).min { L.v[$0 * w + x] < L.v[$1 * w + x] }!
            let rows = max(d - thin, 0)...min(d + thin, h - 1)
            let over = (rows.lowerBound...d).map { L.v[$0 * w + x] }.max()!, under = (d...rows.upperBound).map { L.v[$0 * w + x] }.max()!
            return over - L.v[d * w + x] > 0.06 && abs(over - under) < 0.02 && rows.count { L.v[$0 * w + x] < over - 0.05 } <= thin
        }
        for x in 0..<w {
            var sky = false, below = false
            for y in 0..<h {
                let i = y * w + x
                if reached[i] { sky = true; below = false } else if sky, !below, seam.eaves[min(y / 2, seam.h - 1) * seam.w + min(x / 2, seam.w - 1)], !isWire(x, y) { below = true }
                under[i] = below
            }
        }
        // the edge goes on a little where a tree hides it
        let wider = Int(edge * 0.015)
        for y in 0..<h {
            let row = Array(under[(y * w)..<((y + 1) * w)])
            var since = Int.max / 2
            for x in 0..<w { since = row[x] ? 0 : since + 1; if since <= wider, !reached[y * w + x] { under[y * w + x] = true } }
            since = Int.max / 2
            for x in stride(from: w - 1, through: 0, by: -1) { since = row[x] ? 0 : since + 1; if since <= wider, !reached[y * w + x] { under[y * w + x] = true } }
        }
        // but at the end of the eaves there's an overhang's worth of sky under them, next to the wall
        // (at a real end, with open sky over what comes next, not where a tree hides the rest)
        let overhang = Int(edge * 0.04), past = Int(edge * 0.01)
        var skyAbove = [Bool](repeating: false, count: w)
        for i in 0..<n where reached[i] { skyAbove[i % w] = true }
        var inside = under
        for y in 0..<h {
            var run = 0
            for x in 0...w {
                if x < w, under[y * w + x] { run += 1; continue }
                guard run > 0 else { continue }
                for d in 0..<min(overhang, run) {
                    if x - run - past >= 0, skyAbove[x - run - past] { inside[y * w + x - run + d] = false }
                    if x + past < w, skyAbove[x + past] { inside[y * w + x - 1 - d] = false }
                }
                run = 0
            }
        }
        for i in 0..<n where c.label[i] >= 0 && inside[i] { p[Int(c.label[i])].under += 1 }
        /// Exactly the sky's colour, and not because both are burnt out: a wall never is.
        func exact(_ k: Int) -> Bool { p[k].light < 0.985 && max(abs(p[k].off.x), abs(p[k].off.y), abs(p[k].off.z)) < 0.003 && p[k].away < alike * 0.3 }
        for k in 0..<nc where p[k].under * 2 > c.size[k] && !exact(k) { p[k].roofed = true }
        var take = [Bool](repeating: false, count: nc), gap = take, sky = reached
        for k in 0..<nc where c.size[k] >= 3 && c.size[k] < n / 12000 {
            // among branches there are many small ones, close by
            take[k] = p[k].line < 0.40 && p[k].busy > 0.02 && (p[k].close || p[k].inReach) && (p[k].taken * 3 <= c.size[k] || exact(k)) && p[k].first <= low && !p[k].roofed
        }
        for i in 0..<n where c.label[i] >= 0 && take[Int(c.label[i])] { sky[i] = true }
        var reachable = [Bool](repeating: false, count: nc)
        for pass in 0..<16 {
            var found: [Int] = []
            for k in 0..<nc where !take[k] && c.size[k] >= 3 && !p[k].rim.isEmpty {
                guard p[k].first <= low else { continue }
                let big = c.size[k] > n / 6000, mine = p[k].taken * 3 > c.size[k] && !exact(k)      // (what Select Subject took)
                let o = across(k, sky)
                // (a wire is a long edge too: the same sky a hair's breadth over it, and plenty of it)
                if p[k].roofed, !(o.clear > Int(edge * 0.04) && o.clear * 10 > o.same * 6) { continue }
                let tree = p[k].rimLine < 0.3, some = p[k].rimLine < 0.4
                var yes = false
                if !big {
                    if !(mine && p[k].rimLine >= 0.25) { yes = o.over * 100 > o.all * (tree ? 7 : some ? 20 : 25) || (p[k].guessed * 2 > c.size[k] && o.thin * 100 > o.all * 12) }
                } else {
                    let mid = p[k].rim.count
                    yes = (o.same * 100 > o.all * (tree ? 10 : 25)
                        // between a tree's limbs
                        || (c.size[k] < n / 1000 && p[k].light < 0.985 && o.over * 4 > o.all && p[k].leaves * 7 > mid && p[k].away < alike * 0.6)
                        || (exact(k) && reachable[k])
                        // beside a tree, sky across a good part of it
                        || (c.size[k] < n / 300 && o.over * 4 > o.all && p[k].leaves * 2 > mid && p[k].away < alike * 0.6)
                        || (o.above > Int(edge * 0.015) && o.up * 2 > o.above)                                               // under a crown: a wall has its eaves over it
                        || (o.clear > Int(edge * 0.04) && o.clear * 10 > o.same * 7)                                      // the sky under a wire
                        || (p[k].top > w / 50 && p[k].leaves * 10 > mid * 4 && p[k].cuts * 10 < mid * 2 && p[k].away < alike * 0.7))   // beyond a tree
                        && !(mine && p[k].rimLine >= 0.25)
                        // beside clear blue, something large and pale is a cloud or a wall: left as it is
                        && !(p[k].wasBlue > 0.15 && p[k].blue < p[k].wasBlue * 0.35)
                }
                if yes { found.append(k) }
            }
            for k in found { take[k] = true; gap[k] = true }
            for i in 0..<n where c.label[i] >= 0 && take[Int(c.label[i])] { sky[i] = true }
            low = lowest(sky)
            // gaps between branches lead on to the ones behind them (not in a burnt-out picture, where
            // whatever is white looks the same)
            var have = Plane(w: w, h: h), next = false
            for i in 0..<n where sky[i] { have.v[i] = 1 }
            have = have.maxFilter(Int(edge * 0.02))
            reachable = [Bool](repeating: false, count: nc)
            for i in 0..<n where c.label[i] >= 0 && have.v[i] > 0 { reachable[Int(c.label[i])] = true }
            for k in 0..<nc where !take[k] && reachable[k] && !p[k].roofed && p[k].light < 0.985 && c.size[k] >= 3 && c.size[k] < n / 12000 && p[k].line < 0.40 && p[k].busy > 0.02 && (p[k].taken * 3 <= c.size[k] || exact(k)) && p[k].away < alike * 0.7 { take[k] = true; next = true }
            if next { for i in 0..<n where c.label[i] >= 0 && take[Int(c.label[i])] { sky[i] = true } }
            guard next || !found.isEmpty else { break }
        }
        for i in 0..<n where c.label[i] >= 0 && take[Int(c.label[i])] { out.v[i] = 1 }
        // a bit of sky cut off by a line that was drawn out too far has the sky close by all round
        var close = Plane(w: w, h: h)
        for i in 0..<n where sky[i] { close.v[i] = 1 }
        close = close.maxFilter(max(5, Int(edge * 0.004)))
        for k in 0..<nc where !take[k] && c.size[k] >= 3 && c.size[k] < n / 2500 && !p[k].rim.isEmpty && p[k].away < alike * 0.8 {
            if p[k].rim.reduce(0, { $0 + (close.v[Int($1)] > 0 ? 1 : 0) }) * 2 > p[k].rim.count { take[k] = true }
        }
        for i in 0..<n where c.label[i] >= 0 && take[Int(c.label[i])] { out.v[i] = 1 }
        // such a gap may get brighter towards the sun than the sky it was compared with, and the
        // open sky may have a glow in it
        queue = []; var head = 0, far0 = [Int16](repeating: 0, count: n)
        let reachFar = Int16(edge * 0.02)
        for i in 0..<n where reached[i] || (c.label[i] >= 0 && gap[Int(c.label[i])]) { queue.append(Int32(i)) }
        while head < queue.count {
            let i = Int(queue[head]); head += 1
            let x = i % w, a = soft.rgb(i)
            for j in [x > 0 ? i - 1 : -1, x < w - 1 ? i + 1 : -1, i - w, i + w] where j >= 0 && j < n && out.v[j] < 0.5 && c.label[j] < 0 && !claimed[j] && !cut(j) && !inside[j] {
                // a gap's glow stays by the gap: further on it's the wall next to it
                if !reached[i], far0[i] >= reachFar { continue }
                let d = a - soft.rgb(j)
                if reached[i], (col.rgb(j) - B.rgb(j)).sum() < 0 { continue }          // from the open sky, only a glow in it
                if max(abs(d.x), abs(d.y), abs(d.z)) < 0.012, SkyMatte.distance(col.rgb(j), B.rgb(j)) < 0.12 { out.v[j] = 1; far0[j] = far0[i] + 1; if reached[i] { reached[j] = true }; queue.append(Int32(j)) }
            }
        }

        // A seam is a few pixels wide: each of them goes to the side it looks more like, the sky's or
        // the other, by the nearest plain colour on either.
        do {
            var side = [Int8](repeating: 0, count: n), from = [SIMD3<Float>](repeating: .zero, count: n), other = from, seen = [UInt8](repeating: 0, count: n)
            var front: [Int32] = [], ahead: [Int32] = []
            for i in 0..<n where !cut(i) { side[i] = out.v[i] > 0.5 ? 1 : -1 }
            for (mark, want) in [(UInt8(1), Int8(1)), (UInt8(2), Int8(-1))] {
                front = []
                for i in 0..<n where side[i] == want { let x = i % w; if [x > 0 ? i - 1 : i, x < w - 1 ? i + 1 : i, max(i - w, i % w), min(i + w, n - w + x)].contains(where: { side[$0] == 0 }) { front.append(Int32(i)); if want > 0 { from[i] = soft.rgb(i) } else { other[i] = soft.rgb(i) } } }
                for _ in 0..<Int(max(6, edge * 0.006)) where !front.isEmpty {
                    ahead = []
                    for q in front {
                        let i = Int(q), x = i % w
                        for j in [x > 0 ? i - 1 : -1, x < w - 1 ? i + 1 : -1, i - w, i + w] where j >= 0 && j < n && side[j] == 0 && seen[j] & mark == 0 {
                            seen[j] |= mark
                            if want > 0 { from[j] = from[i] } else { other[j] = other[i] }
                            ahead.append(Int32(j))
                        }
                    }
                    front = ahead
                }
            }
            for i in 0..<n where side[i] == 0 && seen[i] & 1 != 0 {
                let c = soft.rgb(i), a = SkyMatte.distance(c, from[i])
                if a < alike * 1.3, seen[i] & 2 == 0 || a < SkyMatte.distance(c, other[i]) { out.v[i] = 1 }
            }
        }
        // what Select Sky had taken, or is the sky's colour, and was refused: worth a word when it's large
        // and either reaches the top, or a side well up, or has the sky just across something
        let refusedParts = MaskPlane.components((0..<n).map { out.v[$0] < 0.5 && (fit.v[$0] > 0.5 || c.label[$0] >= 0) }, w, h)
        var topmost = [Int](repeating: h, count: refusedParts.size.count), upper = [Int](repeating: 0, count: refusedParts.size.count), edgeRun = upper, like = upper
        for i in 0..<n where refusedParts.label[i] >= 0 {
            let k = Int(refusedParts.label[i]), y = i / w
            topmost[k] = min(topmost[k], y)
            if y < 3 { edgeRun[k] += 1 }
            if SkyMatte.away(col.rgb(i), B.rgb(i)) < alike * 1.3 || (azure[i] && blue) { like[k] += 1 }
            if y < low { upper[k] += 1 }
        }
        let leftOut = refusedParts.size.indices.filter { k in
            refusedParts.size[k] > n / 400 && like[k] * 2 > refusedParts.size[k] && upper[k] * 2 > refusedParts.size[k] && (edgeRun[k] > w / 100 || topmost[k] < low / 2)
        }.count

        // 3. where the full-size look may still find some
        var kept = Plane(w: w, h: h), doubt = MaskPlane(w: w, h: h)
        for i in 0..<n where out.v[i] > 0.5 { kept.v[i] = 1 }
        // what lies between accepted gaps is worth another look at full size
        let round = kept.maxFilter(reach * 2)
        for i in 0..<n where cand[i] && !reached[i] && out.v[i] < 0.5 && round.v[i] > 0 && built.line.v[i] < 0.40
            && (c.label[i] < 0 || c.size[Int(c.label[i])] < 40) { doubt.v[i] = 1 }
        let beside = kept.maxFilter(reach), tight = kept.maxFilter(2).boxed(1)
        var allow = Plane(w: w, h: h, fill: 1), refused = Plane(w: w, h: h)
        for i in 0..<n {
            if beside.v[i] == 0 { out.v[i] = 0 }                                   // the soft fringe of a patch that was dropped goes with it
            // on a building, only right beside the sky can anything be part sky
            allow.v[i] = 1 - aiSmooth(0.38, 0.48, built.line.v[i]) * (1 - tight.v[i])
            // nor can a patch of the sky's colour that was looked at and refused
            if c.label[i] >= 0, out.v[i] < 0.5 {
                let k = Int(c.label[i])
                if !take[k], c.size[k] >= (p[k].line < 0.4 ? 40 : 8) { refused.v[i] = 1 }
            }
        }
        refused = refused.maxFilter(2).boxed(1)
        for i in 0..<n { allow.v[i] = min(allow.v[i], max(1 - refused.v[i], tight.v[i])); if inside[i], beside.v[i] == 0 { allow.v[i] = min(allow.v[i], tight.v[i]) } }
        var leafy = built.line
        for i in 0..<n { leafy.v[i] = (1 - aiSmooth(0.25, 0.4, built.line.v[i])) * aiSmooth(0.01, 0.03, built.amount.v[i]) }
        return (out, doubt, allow, alike, leafy, B, leftOut)
    }

    /// Where `open` has this much room all round.
    static func roomy(_ open: [Bool], w: Int, h: Int, room c: Int) -> [Bool] {
        var shut = Plane(w: w, h: h)
        for i in 0..<(w * h) where !open[i] { shut.v[i] = 1 }
        let wide = shut.maxFilter(c)
        return wide.v.map { $0 == 0 }
    }
}
