import CoreGraphics
import CoreImage
import Foundation

// The mask Sky Replacement works with: how much of every pixel is sky, at full size.
//
// Select Sky (AIMasks+Sky.swift) finds the sky on a 1024 px copy. That is right about where the sky
// is but far too coarse for what sits against it, so here the edge is worked out again on the
// picture itself:
//
//  - Near the edge each pixel is taken as a mix of the sky behind it and something in front:
//    C = t·B + (1 − t)·F. B is the sky's colour spread in from the clear sky around; F is tried as
//    the colour of what's nearby and as its darkest tone, and the one that explains the pixel
//    best is used. That gives leaves, twigs and window bars their partly-covered pixels.
//  - Where the two colours are too alike to tell apart (a white fascia on an overcast sky) the
//    colour says nothing, and the mask found on the small copy, fitted to the picture's own
//    edges, decides.
//  - Inside the clear sky, thin dark lines the small copy never saw (wires, antennas, a bird, bare
//    twigs) are found as what a closing (local maximum, then minimum) fills in.
//
// A pixel half covered by a twig still has the old sky's brightness in it. Laying the new sky
// over at half strength would leave a pale rim, so the matte also gives each of those pixels the
// colour of what's in front with the old sky taken out (F, solved from the mix above). They go
// on a layer of their own under the new sky.

public struct SkyMatte: Sendable {
    public var width: Int
    public var height: Int
    /// 255 = sky, rows top first.
    public var sky: [UInt8]
    /// The old sky's mean colour and brightness (sRGB numbers, 0…1), and the row (0…1 of the
    /// height) nearly all of the sky is above.
    public var color: SIMD3<Float>
    public var bottom: Double
    /// The share of the picture that is sky.
    public var coverage: Double

    /// The foreground colours along the edge: RGBA half floats, extended sRGB numbers,
    /// premultiplied (clear away from the edge); nil unless asked for.
    public var edges: [Float16]?

    public static let analysisEdge: CGFloat = 2048

    /// Works out the matte of `picture` (linear, extent at the origin) at its size, or with the
    /// long edge at most `maxEdge`. nil when there is no sky to be found.
    public static func find(in picture: CIImage, maxEdge: CGFloat = .infinity, edges wantsEdges: Bool = true,
                            progress: (@Sendable (Double) -> Void)? = nil) -> SkyMatte? {
        let ext = picture.extent
        guard ext.width >= 16, ext.height >= 16, !ext.isInfinite else { return nil }
        guard let guess = coarse(picture) else { return nil }
        progress?(0.25)
        let k = min(1, maxEdge / max(ext.width, ext.height))
        let W = max(1, Int((ext.width * k).rounded())), H = max(1, Int((ext.height * k).rounded()))
        // the picture's numbers at the size asked for
        var img = picture.transformed(by: CGAffineTransform(translationX: -ext.minX, y: -ext.minY))
        if k < 1 {
            img = img.clampedToExtent().applyingFilter("CILanczosScaleTransform", parameters: [kCIInputScaleKey: k, kCIInputAspectRatioKey: 1])
        }
        let field = Fields(picture, guess.sky, open: guess.open, room: guess.room, blue: guess.blue)
        progress?(0.4)
        var out = SkyMatte(width: W, height: H, sky: [UInt8](repeating: 0, count: W * H), color: field.mean, bottom: field.bottom, coverage: 0,
                           edges: wantsEdges ? [Float16](repeating: 0, count: W * H * 4) : nil)
        solve(img, field, into: &out, progress: progress)
        return out
    }

    // MARK: Where the sky is

    /// Select Sky's mask, or, in a room, the sky through its windows (`room`). `open`: the same with
    /// the subject still in it (Select Subject takes a tree whole, with the sky between its branches).
    static func coarse(_ picture: CIImage) -> (sky: MaskPlane, open: MaskPlane?, room: Bool, blue: Bool)? {
        let (w, h) = MaskRGB.size(for: picture.extent, edge: AIMasks.skyEdge)
        guard w >= 8, h >= 8, let img = MaskRGB(picture, w: w, h: h) else { return nil }
        let s = AIMasks.skyClassification(img.cg)
        var room = s.indoor >= 0.3 || (s.furniture >= 0.55 && s.outdoor < 0.7)
        var open: MaskPlane?
        let sky = room ? nil : AIMasks.skyMask(picture, key: "", gate: false) { open = $0 }
        if !room, let sky, s.blue >= 0.25, s.window >= 0.4, s.outdoor < 0.75 {
            // Vision sees blue sky and a window, and what was found isn't blue: a ceiling, in a room
            // it didn't recognise as one
            var c = SIMD3<Float>(), n: Float = 0
            for i in 0..<(w * h) where sky.v[i] > 0.5 { c += SIMD3(img.r[i], img.g[i], img.b[i]); n += 1 }
            c /= max(n, 1)
            room = c.z - c.x < 0.06 && n > Float(w * h) * 0.05
        }
        guard room else { return sky.map { ($0, open, false, s.blue >= 0.4) } }
        return windows(img).map { ($0, nil, true, false) }
    }

    /// The sky through a room's windows: the brightest plain areas, or blue ones, that are cut off
    /// from the rest by a hard edge all round (a frame), as a white ceiling or wall isn't.
    static func windows(_ img: MaskRGB) -> MaskPlane? {
        let w = img.w, h = img.h, n = w * h
        let L = img.luma
        var on = [Bool](repeating: false, count: n)
        for i in 0..<n {
            let r = img.r[i], g = img.g[i], b = img.b[i], mx = max(r, g, b), mn = min(r, g, b)
            let sat = mx > 1e-4 ? (mx - mn) / mx : 0
            let blue = b >= g && g >= r - 0.02 && sat > 0.1 && L.v[i] > 0.45
            on[i] = blue || L.v[i] > 0.955
        }
        let grown = MaskPlane(w: w, h: h, v: on.map { $0 ? 1 : 0 })
        let comps = MaskPlane.components(on, w, h)
        let nc = comps.size.count
        // how hard the edge round each region is, and what is just outside it
        var rim = [Float](repeating: 0, count: nc), hard = rim, below = [Int](repeating: 0, count: nc), top = [Int](repeating: h, count: nc)
        for y in 2..<(h - 2) { for x in 2..<(w - 2) {
            let i = y * w + x
            guard comps.label[i] >= 0 else { continue }
            let c = Int(comps.label[i])
            top[c] = min(top[c], y); below[c] = max(below[c], y)
            guard grown.v[i - 1] == 0 || grown.v[i + 1] == 0 || grown.v[i - w] == 0 || grown.v[i + w] == 0 else { continue }
            rim[c] += 1
            let far = min(L.v[i - 2], L.v[i + 2], L.v[i - 2 * w], L.v[i + 2 * w])
            if L.v[i] - far > 0.12 { hard[c] += 1 }
        } }
        // each region's tint and brightness, its box, and how much of its rim runs in a few directions
        var tint = [Float](repeating: 0, count: nc), light = tint, x0 = [Int](repeating: w, count: nc), x1 = [Int](repeating: 0, count: nc), ways = [[Float]](repeating: [Float](repeating: 0, count: 12), count: nc)
        for y in 1..<(h - 1) { for x in 1..<(w - 1) {
            let i = y * w + x
            guard comps.label[i] >= 0 else { continue }
            let c = Int(comps.label[i])
            tint[c] += img.b[i] - img.r[i]; light[c] += L.v[i]; x0[c] = min(x0[c], x); x1[c] = max(x1[c], x)
            guard comps.label[i - 1] != comps.label[i] || comps.label[i + 1] != comps.label[i] || comps.label[i - w] != comps.label[i] || comps.label[i + w] != comps.label[i] else { continue }
            var a = atan2(L.v[i + w] - L.v[i - w], L.v[i + 1] - L.v[i - 1]) / .pi + 1.0 / 24
            a -= a.rounded(.down)
            ways[c][min(Int(a * 12), 11)] += 1
        } }
        var out = MaskPlane(w: w, h: h), found = 0, queue: [Int32] = [], box = [(Int, Int, Int, Int)]()
        var sky = [Bool](repeating: false, count: nc)
        for c in 0..<nc where top[c] < h * 6 / 10 && comps.size[c] < n * 45 / 100 {
            let size = comps.size[c], m = Float(size)
            // bright blue with a frame somewhere: a pane, though its clouds and haze have soft edges
            if tint[c] > m * 0.08, light[c] > m * 0.74, hard[c] > rim[c] * 0.15, size > n / 2500 { sky[c] = true; box.append((x0[c], top[c], x1[c], min(h - 1, 2 * below[c] - top[c]))); continue }
            // else plain white: a pane's worth, framed all round by straight edges (a lamp in the ceiling is round)
            let line = ways[c].sorted(by: >).prefix(4).reduce(0, +) / max(ways[c].reduce(0, +), 1)
            if size > n / 1200, hard[c] > rim[c] * 0.55, line > 0.7 { sky[c] = true }
        }
        for i in 0..<n where comps.label[i] >= 0 && sky[Int(comps.label[i])] { out.v[i] = 1; found += 1; queue.append(Int32(i)) }
        // the clouds in a blue pane, and the paler sky lower down in it
        var head = 0
        while head < queue.count {
            let i = Int(queue[head]), x = i % w, y = i / w; head += 1
            guard box.contains(where: { x >= $0.0 && x <= $0.2 && y >= $0.1 && y <= $0.3 }) else { continue }
            for j in [x > 0 ? i - 1 : -1, x < w - 1 ? i + 1 : -1, i - w, i + w] where j >= 0 && j < n && out.v[j] == 0 {
                guard L.v[j] > 0.7, img.b[j] >= img.r[j] - 0.01, abs(L.v[i] - L.v[j]) < 0.04, box.contains(where: { j % w >= $0.0 && j % w <= $0.2 && j / w >= $0.1 && j / w <= $0.3 }) else { continue }
                out.v[j] = 1; found += 1; queue.append(Int32(j))
            }
        }
        guard found > n / 1500 else { return nil }
        return out.guided(by: L, r: 3, eps: 0.0015).map { aiSmooth(0.1, 0.9, $0) }
    }

    // MARK: Colours either side

    /// Smooth maps over the picture (at most `analysisEdge` px): the sky's colour, the
    /// foreground's, the first guess fitted to the picture, and where the edge has to be solved.
    struct Fields {
        var w = 0, h = 0
        var guess: Plane, unknown: Plane
        /// 0 where nothing can be sky, however alike it looks.
        var allow: Plane
        /// How much like foliage it is round here.
        var leafy: Plane
        var sky: Planes, front: Planes, dark: Planes
        var mean = SIMD3<Float>(repeating: 0.8)
        var bottom = 0.5
        /// How far a pixel may be from the sky's local colour and still be plain sky: a blown-out
        /// overcast has next to no leeway (so a white window frame isn't sky), clouds have more.
        var alike: Float = 0.05
        /// How much a clear sky pixel's brightness wavers (grain).
        var grain: Float = 0.004

        init(_ picture: CIImage, _ g: MaskPlane, open: MaskPlane? = nil, room: Bool, blue: Bool) {
            let (w, h) = MaskRGB.size(for: picture.extent, edge: SkyMatte.analysisEdge)
            let rgb = MaskRGB(picture, w: w, h: h)!
            self.w = w; self.h = h
            let k = Double(max(w, h)) / 1024
            func plane(_ m: MaskPlane) -> Plane { var p = Plane(w: m.w, h: m.h); p.v = m.v; return p }
            // the first guess follows this larger copy's edges
            let big = g.resized(w, h)
            var fit = big.guided(by: rgb.luma, r: max(2, Int((3 * k).rounded())), eps: 0.0008).map { aiSmooth(0.12, 0.88, $0) }
            let col = Planes(r: plane(MaskPlane(w: w, h: h, v: rgb.r)), g: plane(MaskPlane(w: w, h: h, v: rgb.g)), b: plane(MaskPlane(w: w, h: h, v: rgb.b)))
            let reach = max(3, Int((4 * k).rounded()))
            let built = Self.straightness(col.luma, radius: max(4, Int(Float(max(w, h)) * 0.012)))
            // in a tree the sky between the branches counts, subject or not
            var claimed = [Bool](repeating: false, count: w * h)              // sky-coloured, but the subject's
            if let open {
                let o = open.resized(w, h)
                for i in 0..<(w * h) where o.v[i] > fit.v[i] {
                    claimed[i] = o.v[i] > 0.5 && fit.v[i] < 0.5
                    fit.v[i] += (o.v[i] - fit.v[i]) * (1 - aiSmooth(0.35, 0.5, built.line.v[i])) * aiSmooth(0.01, 0.03, built.amount.v[i])
                }
            }
            let judged = room ? (sky: fit, doubt: MaskPlane(w: w, h: h), allow: Plane(w: w, h: h, fill: 1), alike: Float(0.05), leafy: Plane(w: w, h: h), base: nil) : Self.settle(fit, col, built, claimed: claimed, reach: reach, blue: blue)
            fit = judged.sky
            guess = plane(fit)
            allow = judged.allow
            alike = judged.alike
            leafy = judged.leafy
            // the edge, and everything the first guess was unsure of, a few pixels wide
            var edge = judged.doubt
            for i in 0..<(w * h) where fit.v[i] > 0.03 && fit.v[i] < 0.97 { edge.v[i] = 1 }
            let on = fit.map { $0 >= 0.5 ? 1 : 0 }
            for y in 0..<h { for x in 0..<w where on[x, y] != on.at(x + 1, y) || on[x, y] != on.at(x, y + 1) { edge[x, y] = 1 } }
            let u = plane(edge).maxFilter(reach)
            unknown = u.boxed(max(1, reach / 2))
            // colours well inside either side
            var ks = Plane(w: w, h: h), kf = Plane(w: w, h: h)
            for i in 0..<(w * h) where u.v[i] < 0.5 { if fit.v[i] > 0.97 { ks.v[i] = 1 } else if fit.v[i] < 0.03 { kf.v[i] = 1 } }
            // a gap between branches is all edge, but its middle is as much the sky as any
            if let b = judged.base { for i in 0..<(w * h) where fit.v[i] > 0.97 && SkyMatte.away(col.rgb(i), b.rgb(i)) < alike * 1.3 { ks.v[i] = 1 } }
            if ks.v.reduce(0, +) < 50 { for i in 0..<(w * h) where fit.v[i] > 0.9 { ks.v[i] = 1 } }
            sky = Self.spread(col, ks, reach: Double(reach) * 3)
            front = RefineEdge.estimateColors(col, known: kf, reach: Double(reach) * 2).0
            // the darkest colour nearby that isn't sky (a branch among its leaves)
            let lum = col.luma
            func low(_ p: Plane) -> Plane {
                var q = p
                for i in q.v.indices { q.v[i] = 1 - (fit.v[i] > 0.9 && lum.v[i] > 0.5 ? 1 : p.v[i]) }
                q = q.maxFilter(reach).boxed(reach)
                for i in q.v.indices { q.v[i] = 1 - q.v[i] }
                return q
            }
            dark = Planes(r: low(col.r), g: low(col.g), b: low(col.b))
            // the old sky as a whole
            var sum = SIMD3<Float>(), count: Float = 0, rows = [Float](repeating: 0, count: h)
            for i in 0..<(w * h) where fit.v[i] > 0.9 { sum += col.rgb(i); count += 1; rows[i / w] += 1 }
            if count > 0 {
                mean = sum / count
                var acc: Float = 0
                for y in 0..<h { acc += rows[y]; if acc >= count * 0.997 { bottom = Double(y + 1) / Double(h); break } }
            }
            var diffs: [Float] = []
            for y in stride(from: 1, to: h - 1, by: 7) { for x in stride(from: 1, to: w - 1, by: 7) where ks.v[y * w + x] > 0 {
                diffs.append(abs(lum.v[y * w + x] - (lum.v[y * w + x - 1] + lum.v[y * w + x + 1]) / 2))
            } }
            if diffs.count > 20 { diffs.sort(); grain = max(0.002, diffs[diffs.count / 2] * 1.5) }
        }

        /// The colour of the `known` pixels spread over the picture. The estimate is made on a smaller
        /// copy, where a gap a pixel or two wide would be mixed with the branches round it: so
        /// everything else is given the sky's colour first, a rough one and then the spread one.
        static func spread(_ col: Planes, _ known: Plane, reach: Double) -> Planes {
            var sum = SIMD3<Float>(), n: Float = 0
            for i in known.v.indices where known.v[i] > 0 { sum += col.rgb(i); n += 1 }
            let mean = sum / max(n, 1)
            var filled = col, out: Planes?
            for _ in 0..<2 {
                for i in known.v.indices where known.v[i] == 0 { let c = out?.rgb(i) ?? mean; filled.r.v[i] = c.x; filled.g.v[i] = c.y; filled.b.v[i] = c.z }
                out = RefineEdge.estimateColors(filled, known: known, reach: reach).0
            }
            return out!
        }

        /// Select Sky fills holes and joins separate patches that look about right, which on a house
        /// takes in pale siding, wet paving or a window. Here the sky is what can be reached from
        /// the top of it without crossing an edge (clouds have soft ones), and any other patch has
        /// to be the colour the sky is there; one that isn't is dropped. `doubt`: single pixels to
        /// look at again at full size.
        static func settle(_ fit: MaskPlane, _ col: Planes, _ built: (line: Plane, amount: Plane), claimed: [Bool], reach: Int, blue: Bool) -> (sky: MaskPlane, doubt: MaskPlane, allow: Plane, alike: Float, leafy: Plane, base: Planes?) {
            let w = fit.w, h = fit.h, n = w * h
            let soft = Planes(r: col.r.boxed(1), g: col.g.boxed(1), b: col.b.boxed(1))
            let cand = fit.v.map { $0 > 0.5 }
            let comps = MaskPlane.components(cand, w, h)
            guard !comps.size.isEmpty else { return (fit, MaskPlane(w: w, h: h), Plane(w: w, h: h, fill: 1), 0.05, Plane(w: w, h: h), nil) }
            // the patch to start from: the biggest, preferring ones that reach the top and, when
            // Vision says the sky is blue, blue ones (a balcony's ceiling reaches the top too)
            var tint = [Float](repeating: 0, count: comps.size.count)
            for i in 0..<n where comps.label[i] >= 0 { tint[Int(comps.label[i])] += col.b.v[i] - col.r.v[i] }
            func worth(_ c: Int) -> Float { Float(comps.size[c]) * (comps.touchesTop[c] ? 3 : 1) * (blue && tint[c] / Float(comps.size[c]) > 0.08 ? 5 : 1) }
            let main = Int32(comps.size.indices.max { worth($0) < worth($1) }!)
            var reached = [Bool](repeating: false, count: n), queue: [Int32] = []
            for x in 0..<w where comps.label[x] == main { reached[x] = true; queue.append(Int32(x)) }
            if queue.isEmpty {
                // from its middle: the pixel furthest in along its rows
                var best = -1, run = 0, at = 0
                for i in 0..<n { if comps.label[i] == main { run += 1; if run > best { best = run; at = i - run / 2 } } else { run = 0 }; if i % w == w - 1 { run = 0 } }
                reached[at] = true; queue.append(Int32(at))
            }
            var head = 0
            while head < queue.count {
                let i = Int(queue[head]); head += 1
                let x = i % w, a = soft.rgb(i)
                for j in [x > 0 ? i - 1 : -1, x < w - 1 ? i + 1 : -1, i - w, i + w] where j >= 0 && j < n && cand[j] && !reached[j] {
                    let d = a - soft.rgb(j)
                    if max(abs(d.x), abs(d.y), abs(d.z)) < 0.03 { reached[j] = true; queue.append(Int32(j)) }
                }
            }
            var known = Plane(w: w, h: h)
            for i in 0..<n where reached[i] && fit.v[i] > 0.95 { known.v[i] = 1 }
            guard known.v.reduce(0, +) > 50 else { return (fit, MaskPlane(w: w, h: h), Plane(w: w, h: h, fill: 1), 0.05, Plane(w: w, h: h), nil) }
            var B = Self.spread(col, known, reach: Double(reach) * 12)
            let L = col.luma
            // sky cut off from that by a pole, a tower or a tree still runs out of the picture: plain
            // patches along the top or the upper sides, about the same colour, count too
            do {
                let more = MaskPlane.components(cand.indices.map { cand[$0] && !reached[$0] }, w, h), k = more.size.count
                var side = [Bool](repeating: false, count: k), off = [Float](repeating: 0, count: k), rough = off, inner = off
                for y in 0..<(h - 1) { for x in 0..<w {
                    let i = y * w + x
                    guard more.label[i] >= 0 else { continue }
                    let c = Int(more.label[i])
                    if (x < 3 || x > w - 4 || y < 3) && y < h / 2 { side[c] = true }
                    off[c] += SkyMatte.distance(col.rgb(i), B.rgb(i))
                    guard x > 0, y > 0, x < w - 1, fit.v[i - 1] > 0.9, fit.v[i + 1] > 0.9, fit.v[i - w] > 0.9, fit.v[i + w] > 0.9 else { continue }
                    rough[c] += abs(4 * L.v[i] - L.v[i - 1] - L.v[i + 1] - L.v[i - w] - L.v[i + w]); inner[c] += 1
                } }
                var added = false
                for i in 0..<n where more.label[i] >= 0 {
                    let c = Int(more.label[i]), m = Float(more.size[c])
                    guard side[c], m > Float(n) / 5000, off[c] / m < 0.1, inner[c] > m * 0.2, rough[c] / inner[c] < 0.035 else { continue }
                    reached[i] = true; added = true
                    if fit.v[i] > 0.95 { known.v[i] = 1 }
                }
                if added { B = Self.spread(col, known, reach: Double(reach) * 12) }
            }
            // how much the open sky strays from its own smooth average: what still counts as its colour
            var stray: [Float] = []
            for i in stride(from: 0, to: n, by: 13) where known.v[i] > 0 { stray.append(SkyMatte.distance(col.rgb(i), B.rgb(i))) }
            stray.sort()
            let alike = min(max(0.016 + 3 * (stray.isEmpty ? 0 : stray[stray.count / 2]), 0.022), 0.05)
            // Every other patch of the sky's colour. Between branches there are many, and they are
            // sky; on a building (a window, a frame, white siding) they aren't. What tells the two
            // apart is what's round them: a building's edges run in a couple of directions, and a
            // tree's in every one.
            let edge = Float(max(w, h))
            let near = known.maxFilter(Int(edge * 0.045)), far = known.maxFilter(Int(edge * 0.14)), wide = known.maxFilter(Int(edge * 0.35))
            var out = fit, doubt = MaskPlane(w: w, h: h)
            var on = [Bool](repeating: false, count: n)
            for i in 0..<n where !reached[i] && (wide.v[i] > 0 || cand[i]) {
                if cand[i] { out.v[i] = 0 }
                on[i] = SkyMatte.away(col.rgb(i), B.rgb(i)) < alike * 1.3
            }
            let c = MaskPlane.components(on, w, h), nc = c.size.count
            var straight = [Float](repeating: 0, count: nc), busy = straight, light = straight, rim = straight
            var close = [Bool](repeating: false, count: nc), inReach = close
            let r = max(3, Int(edge * 0.003))
            for y in 1..<(h - 1) { for x in 1..<(w - 1) {
                let i = y * w + x
                guard c.label[i] >= 0 else { continue }
                let k = Int(c.label[i])
                straight[k] += built.line.v[i]; busy[k] += built.amount.v[i]
                if near.v[i] > 0 { close[k] = true }
                if far.v[i] > 0 { inReach[k] = true }
                for (dx, dy) in [(2 * r, 0), (-2 * r, 0), (0, 2 * r), (0, -2 * r)] {
                    let xx = x + dx, yy = y + dy
                    guard xx >= 0, yy >= 0, xx < w, yy < h, c.label[yy * w + xx] != c.label[i], !reached[yy * w + xx] else { continue }
                    light[k] += L.v[yy * w + xx] / max(L.v[i], 0.05); rim[k] += 1
                }
            } }
            // the same along each patch's rim (the middle of a wide one is plain)
            var rimLine = [Float](repeating: 0, count: nc), rimCount = rimLine
            for y in 1..<(h - 1) { for x in 1..<(w - 1) {
                let i = y * w + x
                guard c.label[i] >= 0, c.label[i - 1] != c.label[i] || c.label[i + 1] != c.label[i] || c.label[i - w] != c.label[i] || c.label[i + w] != c.label[i] else { continue }
                rimLine[Int(c.label[i])] += built.line.v[i]; rimCount[Int(c.label[i])] += 1
            } }
            var take = [Bool](repeating: false, count: nc)
            for k in 0..<nc where c.size[k] >= 3 {
                let m = Float(c.size[k]), line = straight[k] / m, dense = busy[k] / m, around = light[k] / max(rim[k], 1)
                // (a strip of white wall seen beside a tree is wide, with its own straight edges)
                let branches = line < 0.40 && dense > 0.02 && c.size[k] < n / 30 && (c.size[k] < n / 12000 || rimLine[k] < rimCount[k] * 0.3)
                take[k] = branches && (close[k] || (inReach[k] && around < 0.6))
            }
            // in a tree a gap may have known sky on one side only; elsewhere a bit more of the way round
            let share = (0..<nc).map { rimLine[$0] < rimCount[$0] * 0.3 ? 7 : rimLine[$0] < rimCount[$0] * 0.4 ? 20 : 25 }
            var likely = [Bool](repeating: false, count: nc)                 // Select Sky thought so too
            do {
                var yes = [Int](repeating: 0, count: nc)
                for i in 0..<n where cand[i] && c.label[i] >= 0 { yes[Int(c.label[i])] += 1 }
                for k in 0..<nc { likely[k] = yes[k] * 2 > c.size[k] }
            }
            // What Select Subject took is only given back in a tree, and there only where known sky is
            // just across a branch: a blown-out porch, or a white wall behind a shrub, is that bright too.
            var theirs = [Bool](repeating: false, count: nc)
            do {
                var yes = [Int](repeating: 0, count: nc)
                for i in 0..<n where claimed[i] && c.label[i] >= 0 { yes[Int(c.label[i])] += 1 }
                for k in 0..<nc where yes[k] * 3 > c.size[k] { take[k] = false; theirs[k] = rimLine[k] >= rimCount[k] * 0.25 }
                // and nothing that starts below the open sky's lowest row is sky
                var first = [Int](repeating: h, count: nc), rows = [Int](repeating: 0, count: h), all = 0
                for i in 0..<n {
                    if reached[i] { rows[i / w] += 1; all += 1 }
                    guard c.label[i] >= 0 else { continue }
                    let k = Int(c.label[i])
                    first[k] = min(first[k], i / w)
                }
                var low = 0, sum = 0
                while low < h - 1, sum < all * 998 / 1000 { sum += rows[low]; low += 1 }
                for k in 0..<nc where first[k] > low { take[k] = false; theirs[k] = true }
            }
            let gaps = Self.across(c.label, c.size, L, known: reached, likely: likely, line: built.line, reach: max(4, Int(edge * 0.008)), share: share.indices.map { theirs[$0] ? 101 : share[$0] }, take: &take)
            for i in 0..<n where c.label[i] >= 0 && take[Int(c.label[i])] { out.v[i] = 1 }
            // such a gap may get brighter towards the sun than the sky it was compared with
            queue = []; head = 0
            for i in 0..<n where reached[i] || (c.label[i] >= 0 && gaps[Int(c.label[i])]) { queue.append(Int32(i)) }
            while head < queue.count {
                let i = Int(queue[head]); head += 1
                let x = i % w, a = soft.rgb(i)
                for j in [x > 0 ? i - 1 : -1, x < w - 1 ? i + 1 : -1, i - w, i + w] where j >= 0 && j < n && out.v[j] < 0.5 && c.label[j] < 0 && !claimed[j] {
                    let d = a - soft.rgb(j)
                    if reached[i], (col.rgb(j) - B.rgb(j)).sum() < 0 { continue }          // from the open sky, only a glow in it
                    if max(abs(d.x), abs(d.y), abs(d.z)) < 0.012, SkyMatte.distance(col.rgb(j), B.rgb(j)) < 0.12 { out.v[j] = 1; queue.append(Int32(j)) }
                }
            }
            // the soft fringe of a patch that was dropped goes with it
            var kept = Plane(w: w, h: h)
            for i in 0..<n where out.v[i] > 0.5 { kept.v[i] = 1 }
            // what lies between accepted gaps is worth another look at full size
            let round = kept.maxFilter(reach * 2)
            for i in 0..<n where cand[i] && !reached[i] && out.v[i] < 0.5 && round.v[i] > 0 && built.line.v[i] < 0.40
                && (c.label[i] < 0 || c.size[Int(c.label[i])] < 40) { doubt.v[i] = 1 }
            let beside = kept.maxFilter(reach), tight = kept.maxFilter(2).boxed(1)
            var allow = Plane(w: w, h: h, fill: 1), refused = Plane(w: w, h: h)
            for i in 0..<n {
                if beside.v[i] == 0 { out.v[i] = 0 }
                // on a building, only right beside the sky can anything be part sky
                let k = aiSmooth(0.38, 0.48, built.line.v[i])
                allow.v[i] = 1 - k * (1 - tight.v[i])
                // nor can a patch of the sky's colour that was looked at and refused
                if c.label[i] >= 0, out.v[i] < 0.5 {
                    let p = Int(c.label[i])
                    if !take[p], c.size[p] >= (straight[p] / Float(c.size[p]) < 0.4 ? 40 : 8) { refused.v[i] = 1 }
                }
            }
            refused = refused.maxFilter(2).boxed(1)
            for i in 0..<n { allow.v[i] = min(allow.v[i], max(1 - refused.v[i], tight.v[i])) }
            var leafy = built.line
            for i in 0..<n { leafy.v[i] = (1 - aiSmooth(0.25, 0.4, built.line.v[i])) * aiSmooth(0.01, 0.03, built.amount.v[i]) }
            return (out, doubt, allow, alike, leafy, B)
        }

        /// Accepts patches that are only cut off by something thin and darker (a wire, a pole, a
        /// bough): from most of their rim, known sky lies just across it. Goes on from patch to
        /// patch into a tree. `share`: how much of the rim, in percent;
        /// a little is enough across a mere line. A window's frame or a roof's edge has the wall on one side of it.
        static func across(_ label: [Int32], _ size: [Int], _ L: Plane, known: [Bool], likely: [Bool], line built: Plane, reach r: Int, share: [Int], take: inout [Bool]) -> [Bool] {
            let w = L.w, h = L.h
            var mine = [Bool](repeating: false, count: size.count)
            let line = max(3, r * 3 / 8 + 1)                                  // a wire's or a twig's width
            let ways = [(1, 0), (-1, 0), (0, -1), (-1, -1), (1, -1), (0, 1), (1, 1), (-1, 1)]
            var sky = known, rims = [[Int32]](repeating: [], count: size.count)
            for i in 0..<(w * h) where label[i] >= 0 {
                let k = Int(label[i]), x = i % w, y = i / w
                if take[k] { sky[i] = true; continue }
                guard size[k] >= 3, x > 0, y > 0, x < w - 1, y < h - 1 else { continue }
                if label[i - 1] != label[i] || label[i + 1] != label[i] || label[i - w] != label[i] || label[i + w] != label[i] { rims[k].append(Int32(i)) }
            }
            for _ in 0..<12 {
                var found: [Int] = []
                for k in size.indices where !take[k] && !rims[k].isEmpty && share[k] <= 100 {
                    var over = 0, all = 0, thin = 0
                    let roomy = size[k] > w * h / 8000                                  // open sky under a crown, not a spot on a wall
                    for p in rims[k] {
                        let i = Int(p), x = i % w, y = i / w, far = share[k] <= 20 || (roomy && built.v[i] < 0.4) ? r * 2 : r     // a trunk is wider than a wire
                        // (what lies under a wide one is the ground, sky or not)
                        for (dx, dy) in roomy ? ways.prefix(5) : ways[...] where label[(y + dy) * w + x + dx] != label[i] {
                            var low = L.v[i], hit = false, back = false, wide = 0
                            for d in 1...far {
                                let xx = x + dx * d, yy = y + dy * d
                                guard xx >= 0, yy >= 0, xx < w, yy < h else { back = true; break }      // the picture's edge says nothing
                                let j = yy * w + xx
                                if label[j] == label[i] { back = true; break }
                                if sky[j] { hit = low < L.v[i] - 0.06; wide = d; break }
                                low = min(low, L.v[j])
                            }
                            if !back { all += 1; if hit { over += 1; if wide <= line { thin += 1 } } }
                        }
                    }
                    if over * 100 > all * share[k] || (likely[k] && thin * 100 > all * 12) { found.append(k) }
                }
                guard !found.isEmpty else { break }
                for k in found { take[k] = true; mine[k] = true }
                for i in 0..<(w * h) where label[i] >= 0 && take[Int(label[i])] { sky[i] = true }
            }
            return mine
        }

        /// Round each pixel: how far its edges keep to a few directions (0: every way alike, as in
        /// foliage; towards 1: the two or three of a wall, a window or a gable), and how much edge
        /// there is.
        static func straightness(_ L: Plane, radius r: Int) -> (line: Plane, amount: Plane) {
            let w = L.w, h = L.h, n = w * h, bins = 12
            var all = Plane(w: w, h: h), by = [Plane](repeating: Plane(w: w, h: h), count: bins)
            for y in 1..<(h - 1) { for x in 1..<(w - 1) {
                let i = y * w + x
                let gx = (L.v[i + 1] - L.v[i - 1]) / 2, gy = (L.v[i + w] - L.v[i - w]) / 2, g2 = gx * gx + gy * gy
                guard g2 > 4e-4 else { continue }
                var a = atan2(gy, gx) / .pi + 0.5 / Float(bins)                       // half a turn is the same edge
                a -= a.rounded(.down)
                let g = min(g2.squareRoot(), 0.15)
                by[min(Int(a * Float(bins)), bins - 1)].v[i] = g; all.v[i] = g
            } }
            all.box(r)
            for k in 0..<bins { by[k].box(r) }
            var line = Plane(w: w, h: h, fill: 1)
            for i in 0..<n where all.v[i] > 1e-4 {
                var a: Float = 0, b: Float = 0, c: Float = 0                              // the three commonest directions
                for k in 0..<bins { let v = by[k].v[i]; if v > a { c = b; b = a; a = v } else if v > b { c = b; b = v } else if v > c { c = v } }
                line.v[i] = min(max(((a + b + c) / all.v[i] - 0.25) / 0.75, 0), 1)
            }
            return (line, all)
        }

        @inline(__always) static func at(_ p: Plane, _ x0: Int, _ y0: Int, _ x1: Int, _ y1: Int, _ tx: Float, _ ty: Float) -> Float {
            p.v.withUnsafeBufferPointer { v in
                let a = v[y0 * p.w + x0] * (1 - tx) + v[y0 * p.w + x1] * tx
                let b = v[y1 * p.w + x0] * (1 - tx) + v[y1 * p.w + x1] * tx
                return a * (1 - ty) + b * ty
            }
        }
    }

    // MARK: Solving the edge

    static let tile = 768

    static func solve(_ img: CIImage, _ f: Fields, into out: inout SkyMatte, progress: (@Sendable (Double) -> Void)?) {
        let W = out.width, H = out.height
        // half the widest wire looked for, px: about 0.1 % of the picture
        let r = max(2, Int((Double(max(W, H)) * 0.0011).rounded()))
        // how far a mixed pixel can be from clear sky, px (a lens's blur)
        let q = max(1, Int((Double(max(W, H)) * 0.00045).rounded()))
        let pad = max(2 * r, 6 * q) + 4
        let cols = (W + tile - 1) / tile, rows = (H + tile - 1) / tile
        let srgb = CGColorSpace(name: CGColorSpace.extendedSRGB)!
        let counter = NSLock()
        nonisolated(unsafe) var done = 0, total = 0.0
        out.sky.withUnsafeMutableBufferPointer { skyOut in
            nonisolated(unsafe) let skyOut = skyOut
            func run(_ edges: UnsafeMutablePointer<Float16>?) {
                nonisolated(unsafe) let edges = edges
                DispatchQueue.concurrentPerform(iterations: cols * rows) { n in
                    let x0 = (n % cols) * tile, y0 = (n / cols) * tile, x1 = min(W, x0 + tile), y1 = min(H, y0 + tile)
                    // a tile with nothing of the sky in it needs no work
                    var any = false
                    let gx0 = max(0, x0 * f.w / W - 2), gx1 = min(f.w - 1, x1 * f.w / W + 2), gy0 = max(0, y0 * f.h / H - 2), gy1 = min(f.h - 1, y1 * f.h / H + 2)
                    look: for y in gy0...gy1 { for x in gx0...gx1 where f.guess.v[y * f.w + x] > 0.004 || f.unknown.v[y * f.w + x] > 0.01 { any = true; break look } }
                    var sum = 0.0
                    if any {
                        autoreleasepool {
                            let px0 = max(0, x0 - pad), py0 = max(0, y0 - pad), px1 = min(W, x1 + pad), py1 = min(H, y1 + pad)
                            let w = px1 - px0, h = py1 - py0
                            var px = [Float](repeating: 0, count: w * h * 4)
                            AIMasks.ctx.render(img, toBitmap: &px, rowBytes: w * 16, bounds: CGRect(x: px0, y: H - py1, width: w, height: h), format: .RGBAf, colorSpace: srgb)
                            sum = solveTile(px, w, h, at: (px0, py0), core: (x0, y0, x1, y1), size: (W, H), wire: r, mix: q, f, sky: skyOut.baseAddress!, edges: edges)
                        }
                    }
                    counter.lock(); done += 1; total += sum; let p = Double(done) / Double(cols * rows); counter.unlock()
                    progress?(0.4 + 0.6 * p)
                }
            }
            if out.edges != nil { out.edges!.withUnsafeMutableBufferPointer { run($0.baseAddress!) } } else { run(nil) }
        }
        out.coverage = total / Double(W * H)
    }

    /// One tile (with its margin) of the picture. Returns the sum of its sky.
    private static func solveTile(_ px: [Float], _ w: Int, _ h: Int, at o: (Int, Int), core: (Int, Int, Int, Int), size: (Int, Int), wire r: Int, mix q: Int, _ f: Fields,
                                  sky: UnsafeMutablePointer<UInt8>, edges: UnsafeMutablePointer<Float16>?) -> Double {
        let n = w * h
        func plane() -> Plane { Plane(w: w, h: h) }
        // the maps, at this tile's pixels
        var g = plane(), u = plane()
        var B = Planes(w: w, h: h), far = plane(), allow = plane(), leafy = plane()
        let sx = Float(f.w) / Float(size.0), sy = Float(f.h) / Float(size.1)
        for y in 0..<h {
            let fy = min(max((Float(y + o.1) + 0.5) * sy - 0.5, 0), Float(f.h - 1)), fy0 = Int(fy), fy1 = min(fy0 + 1, f.h - 1), ty = fy - Float(fy0)
            for x in 0..<w {
                let fx = min(max((Float(x + o.0) + 0.5) * sx - 0.5, 0), Float(f.w - 1)), fx0 = Int(fx), fx1 = min(fx0 + 1, f.w - 1), tx = fx - Float(fx0)
                func at(_ p: Plane) -> Float { Fields.at(p, fx0, fy0, fx1, fy1, tx, ty) }
                let i = y * w + x
                g.v[i] = at(f.guess); u.v[i] = min(at(f.unknown) * 1.5, 1)
                guard g.v[i] > 0.002 || u.v[i] > 0.01 else { continue }
                allow.v[i] = at(f.allow); leafy.v[i] = at(f.leafy)
                let b = SIMD3(at(f.sky.r), at(f.sky.g), at(f.sky.b))
                B.r.v[i] = b.x; B.g.v[i] = b.y; B.b.v[i] = b.z
                // how far from the sky what stands in front is hereabouts
                let F1 = SIMD3(at(f.front.r), at(f.front.g), at(f.front.b)), F2 = SIMD3(at(f.dark.r), at(f.dark.g), at(f.dark.b))
                far.v[i] = 0.5 * (distance(F1, b) + distance(F2, b))
            }
        }
        @inline(__always) func c(_ i: Int) -> SIMD3<Float> { SIMD3(px[i * 4], px[i * 4 + 1], px[i * 4 + 2]) }
        let floorNoise = 0.012 + 4 * f.grain, haze = max(floorNoise, f.alike * 0.8)

        // The sky's colour right here: the mean of the pixels close by that plainly are sky, where
        // there are any (clouds differ from the wide average).
        var pure = plane()
        for i in 0..<n where u.v[i] > 0.01 || g.v[i] > 0.5 {
            let d = distance(c(i), B.rgb(i))
            pure.v[i] = d < f.alike * 1.4 + 2 * f.grain && d < far.v[i] * 0.4 ? 1 : 0
        }
        do {
            let near = 4 * q + 2
            let k = pure.boxed(near)
            var R = plane(), G = plane(), Bl = plane()
            for i in 0..<n where pure.v[i] > 0 { R.v[i] = px[i * 4]; G.v[i] = px[i * 4 + 1]; Bl.v[i] = px[i * 4 + 2] }
            R.box(near); G.box(near); Bl.box(near)
            for i in 0..<n where k.v[i] > 0.02 {
                let t = min(k.v[i] / 0.12, 1), m = SIMD3(R.v[i], G.v[i], Bl.v[i]) / k.v[i], b = B.rgb(i)
                let v = b + (m - b) * t
                B.r.v[i] = v.x; B.g.v[i] = v.y; B.b.v[i] = v.z
            }
        }

        // D: how unlike the sky each pixel is. In clear sky, only thin dark lines count: what a
        // closing (local maximum, then minimum) of the brightness fills in.
        var D = plane()
        var L = plane()
        for i in 0..<n { L.v[i] = min(max(0.2126 * px[i * 4] + 0.7152 * px[i * 4 + 1] + 0.0722 * px[i * 4 + 2], 0), 1.2) }
        var closed = L.maxFilter(r)
        for i in 0..<n { closed.v[i] = -closed.v[i] }
        closed = closed.maxFilter(r)
        for i in 0..<n {
            let v = c(i)
            var d: Float = 0
            if u.v[i] > 0.01 {
                let b = B.rgb(i), e = v - b
                // brighter than the sky (a flare, the lit rim of a cloud) isn't something in front
                d = max(distance(v, b) * (e.sum() > 0 ? 0.35 : 1) - haze, 0) * u.v[i]
            }
            if g.v[i] > 0.35, u.v[i] < 1 { d = max(d, max(-closed.v[i] - L.v[i] - floorNoise, 0) * 1.25 * (1 - u.v[i])) }
            D.v[i] = d
        }
        // The farthest from the sky any pixel gets within reach of a lens's blur: what stands in
        // front at full strength. A twig thinner than a pixel or two never gets there itself, so
        // one that leaves no plateau is measured against the foreground around it instead.
        let top = D.maxFilter(q)
        var ero = D; for i in 0..<n { ero.v[i] = -D.v[i] }
        ero = ero.maxFilter(1); for i in 0..<n { ero.v[i] = -ero.v[i] }
        let solid = ero.maxFilter(q + 1)
        // mixed pixels are only found next to sky
        var clear = plane()
        for i in 0..<n where (u.v[i] > 0.01 || g.v[i] > 0.5) && D.v[i] < f.alike * 0.7 && allow.v[i] > 0.5 { clear.v[i] = 1 }
        let farther = clear.maxFilter(6 * q).boxed(q)
        clear = clear.maxFilter(q + 1).boxed(1)

        var ref = plane(), cover = plane()
        for i in 0..<n where u.v[i] > 0.01 || g.v[i] > 0.002 {
            guard top.v[i] > 0.004 else { continue }
            let firm = aiSmooth(0.45, 0.8, solid.v[i] / top.v[i])
            // in clear sky a wire is taken for nearly black
            let around = u.v[i] * min(far.v[i], 0.9) + (1 - u.v[i]) * max(L.v[i] - 0.18, 0.2)
            ref.v[i] = max(top.v[i], firm * top.v[i] + (1 - firm) * around)
            let k = min(D.v[i] / max(ref.v[i] * 0.94, 1e-3), 1)
            // away from any sky there is nothing to see through to
            cover.v[i] = 1 - (1 - k) * min(clear.v[i] * 1.5, 1)
        }

        // the colour of what's in front: the pixels nearby that are most plainly it
        var weight = plane(), fr = plane(), fg = plane(), fb = plane(), fd = plane()
        if edges != nil {
            for i in 0..<n where D.v[i] > 0 && top.v[i] > 0.004 {
                let k = D.v[i] / top.v[i], k2 = k * k, m = k2 * k2 * k2
                weight.v[i] = m; fr.v[i] = m * px[i * 4]; fg.v[i] = m * px[i * 4 + 1]; fb.v[i] = m * px[i * 4 + 2]; fd.v[i] = m * D.v[i]
            }
            for _ in 0..<2 { weight.box(q); fr.box(q); fg.box(q); fb.box(q); fd.box(q) }
        }

        var sum = 0.0
        for y in core.1..<core.3 {
            for x in core.0..<core.2 {
                let i = (y - o.1) * w + x - o.0
                guard g.v[i] > 0.002 || u.v[i] > 0.01 else { continue }
                let guess = g.v[i], un = u.v[i]
                var t = guess
                if ref.v[i] > 0 || un > 0.01 {
                    let solved = 1 - cover.v[i]
                    // where foreground and sky are nearly one colour, the first guess counts
                    let sure = un * aiSmooth(0.05, 0.16, max(far.v[i], top.v[i]))
                    t = guess + (solved - guess) * sure
                    if un < 1, guess > 0.35 { t = min(t, un * t + (1 - un) * guess * solved) }
                }
                t = min(max((t - 0.05) / 0.92, 0), 1) * allow.v[i]
                let j = y * size.0 + x
                sky[j] = UInt8(t * 255 + 0.5)
                sum += Double(t)

                guard let edges, un > 0.01 || t < 0.996 else { continue }
                let v = c(i)
                var out = v
                let kept = clear.v[i] <= 0 && t < 0.5 ? 1 : aiSmooth(0.82, 0.97, 1 - t)
                if kept < 1 {
                    if weight.v[i] > 0.004 {
                        // along the line from the sky's colour through it, out to full strength
                        let m = SIMD3(fr.v[i], fg.v[i], fb.v[i]) / weight.v[i], d = fd.v[i] / weight.v[i], b = B.rgb(i)
                        let k = min(max(ref.v[i] / max(d, 1e-3), 1), 2.5)
                        let q: SIMD3<Float> = b + (m - b) * k
                        out = q.clamped(lowerBound: m * 0.4, upperBound: m * 1.15)
                    } else if t > 0.5 {
                        // clear sky near an edge: only seen when the edge is shifted or faded
                        let fx = min(Int(Float(x) * sx), f.w - 1), fy = min(Int(Float(y) * sy), f.h - 1)
                        out = f.front.rgb(fy * f.w + fx)
                    }
                    out = out + (v - out) * kept
                }
                // A gap among needles or leaves too small to have a clear pixel in it stays, but not
                // as a white speck: it takes the colour of the leaves.
                if leafy.v[i] > 0, farther.v[i] > 0, weight.v[i] > 0.004 {
                    let m = SIMD3(fr.v[i], fg.v[i], fb.v[i]) / weight.v[i], paler = (v - m).sum() / 3
                    let speck = leafy.v[i] * farther.v[i] * kept * un * aiSmooth(0.12, 0.3, paler) * (1 - aiSmooth(0.25, 0.7, distance(v, B.rgb(i)) / max(far.v[i], 0.1)))
                    out = out + (m - out) * speck
                }
                edges[j * 4] = Float16(out.x); edges[j * 4 + 1] = Float16(out.y); edges[j * 4 + 2] = Float16(out.z); edges[j * 4 + 3] = 1
            }
        }
        return sum
    }

    @inline(__always) static func distance(_ a: SIMD3<Float>, _ b: SIMD3<Float>) -> Float { let d = a - b; return (d * d).sum().squareRoot() * 0.57735 }

    /// How far `v` is from being the sky `b`: what stands in front of it is darker, while a spot that's
    /// brighter (towards the sun, or clipped) is mostly still sky.
    @inline(__always) static func away(_ v: SIMD3<Float>, _ b: SIMD3<Float>) -> Float { distance(v, b) * ((v - b).sum() > 0 ? 0.5 : 1) }

    // MARK: As images

    /// The sky as grey (Core Image's way up, extent (0, 0, width, height)), not colour managed.
    public var image: CIImage { SelectionBitmap(width: width, height: height, pixels: sky).ciImage }

    /// The edge colours as an image to store in a pixel layer; nil if they weren't asked for.
    public var edgeImage: CGImage? {
        guard let edges else { return nil }
        let data = edges.withUnsafeBufferPointer { Data(buffer: $0) }
        guard let p = CGDataProvider(data: data as CFData) else { return nil }
        return CGImage(width: width, height: height, bitsPerComponent: 16, bitsPerPixel: 64, bytesPerRow: width * 8,
                       space: CGColorSpace(name: CGColorSpace.extendedSRGB)!,
                       bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.floatComponents.rawValue
                                                    | CGBitmapInfo.byteOrder16Little.rawValue),
                       provider: p, decode: nil, shouldInterpolate: true, intent: .defaultIntent)
    }
}
