import Dispatch
import Foundation
import simd

/// The engine behind Content-Aware Fill, Patch, Content-Aware Move and the Remove tool's built-in
/// fill: multi-scale PatchMatch image completion (Barnes et al. 2009; Wexler et al. 2007), with
/// what makes it hold up on photographs (much as Newson et al. 2014 describe):
///
/// - Coarse to fine. At each level of a pyramid a nearest-neighbour field maps every patch that
///   overlaps the hole to a source patch (found by propagation and random search), then every hole
///   pixel becomes the weighted vote of what the overlapping patches' matches put there. The
///   field found at one level starts the next, finer one; the finest level is the picture itself.
/// - Patches compare colour *and texture*: a fourth channel holds the local gradient energy
///   measured on the full-resolution picture and averaged down the pyramid. At a coarse level a
///   blurred, out-of-focus area and sharp asphalt look alike in colour, but not in that channel, so
///   the sharp texture next to the hole wins over a smooth smear.
/// - The coarsest level starts from an onion peel: hole pixels are matched from the outside in,
///   each against what's already known, so roads, horizons and edges run into the hole instead of
///   a blurred average of everything around it.
/// - The vote is in the gradient domain (Image Melding, Darabi et al. 2012): the hole is rebuilt
///   from the voted colours *and* the voted differences between neighbours, a screened Poisson
///   equation with the pixels around the hole fixed. Copies from differently lit places join
///   without seams and the fill takes on the light around it; Color Adaptation sets how far it may
///   drift from the copied colours. A boundary pixel that clearly belongs to something else (the
///   rest of an object the selection didn't quite cover) only pulls a bounded amount.
/// - Sources: the sampling area less a band around the hole (what touches a selection is often
///   the rest of the object), and Auto sampling prefers nearby ones (a cost that grows with the
///   distance from the hole). Lone dark stalks standing below the hole's middle aren't sources at
///   the finer levels (`stalks`), so a road behind a removed car comes back as road.
/// - Rotation, scale and mirror: transformed copies of the sampling area are searched as well.
/// - A CMYK or Lab document's own numbers (`CAImage.ink`) follow along: matches are found on the look
///   and the same vote puts each ink where its patch had it.
/// - Multi-threaded (row strips searched in two interleaved phases) and deterministic for a seed.
enum CAPatchMatch {
    typealias Px = SIMD4<Float>

    struct Variant: Equatable, Sendable { var angle: Float; var scale: Float; var mirror: Bool }

    struct Params: Sendable {
        var radius = 3
        /// 0…1: how far the fill may drift from the copied colours to blend with its
        /// surroundings (0 = none; Default 0.45 blends over ~280 px, 1 over ~1800 px).
        var colorAdaptation: Float = 0
        /// Weight of the texture channel against colour.
        var texture: Float = 6
        /// Preference for nearby sources (0 = none).
        var locality: Float = 1
        var variants: [Variant] = []
        var seed: UInt64 = 0x5EED
    }

    /// Plain memory shared by worker threads (no copy-on-write, no exclusivity checks).
    final class Buf<T> {
        let p: UnsafeMutablePointer<T>
        let count: Int
        init(_ n: Int, _ v: T) {
            count = max(n, 1)
            p = .allocate(capacity: count)
            p.initialize(repeating: v, count: count)
        }
        deinit { p.deinitialize(count: count); p.deallocate() }
        subscript(i: Int) -> T {
            @inline(__always) get { p[i] }
            @inline(__always) set { p[i] = newValue }
        }
    }

    static func parallel(_ n: Int, _ body: (Int) -> Void) {
        if n <= 0 { return }
        if n == 1 { body(0); return }
        DispatchQueue.concurrentPerform(iterations: n, execute: body)
    }

    /// `0..<count` in about `chunks` pieces (the work per item doesn't depend on the split).
    static func parallelChunks(_ count: Int, chunks: Int = 48, minPer: Int = 256, _ body: (Range<Int>) -> Void) {
        let k = max(1, min(chunks, count / max(1, minPer)))
        parallel(k) { c in body(count * c / k ..< count * (c + 1) / k) }
    }

    // MARK: Levels

    final class Level {
        let w: Int, h: Int
        /// The target picture (colour + texture); hole pixels change as the fill goes.
        let px: Buf<Px>
        let hole: Buf<Bool>
        /// Distance to the hole, px at this level.
        let dh: Buf<Float>
        // the source side: the picture itself, or an atlas with transformed copies below it
        var sw = 0, sh = 0
        var spx: Buf<Px>!
        /// The document's numbers for the target and the source, when it has them (`CAImage.ink`).
        var ink: Buf<Px>?, sink: Buf<Px>?
        var allowed: Buf<Bool>!
        var isSource: Buf<Bool>!
        var sources: [Int32] = []
        init(w: Int, h: Int, px: Buf<Px>, hole: Buf<Bool>, dh: Buf<Float>) {
            self.w = w; self.h = h; self.px = px; self.hole = hole; self.dh = dh
        }
    }

    /// Fills the `hole` pixels of `img` from patches lying in `sample`. With `initial`, the hole
    /// starts as that picture (Patch's content-aware mode) instead of an onion peel.
    static func complete(_ img: CAImage, hole holeIn: [Bool], sample: [Bool], params P: Params, initial: CAImage? = nil) -> CAImage {
        let w = img.width, h = img.height, n = w * h
        let r = P.radius
        guard holeIn.contains(true), w > 2 * r + 1, h > 2 * r + 1 else { return img }

        // level 0: colour + texture
        let px0 = Buf<Px>(n, .zero)
        let hole0 = Buf<Bool>(n, false)
        for i in 0..<n where holeIn[i] { hole0[i] = true }
        img.rgb.withUnsafeBufferPointer { a in
            let ini = initial?.rgb
            parallelChunks(n) { range in
                for i in range {
                    if hole0[i], let ini {
                        px0[i] = Px(ini[i * 3], ini[i * 3 + 1], ini[i * 3 + 2], 0)
                    } else {
                        px0[i] = Px(a[i * 3], a[i * 3 + 1], a[i * 3 + 2], 0)
                    }
                }
            }
        }
        let ink0 = img.ink.map { k -> Buf<Px> in
            let b = Buf<Px>(n, .zero), start = initial?.ink
            for i in 0..<n { b[i] = hole0[i] ? start?[i] ?? k[i] : k[i] }
            return b
        }
        texture(px0, valid: initial == nil ? hole0 : nil, w: w, h: h, radius: r, scale: P.texture)
        // the fill stays within the picture's own range: 0…1, or wider for extended numbers
        // (a wide-gamut or HDR picture in extended sRGB)
        var lo = Px(0, 0, 0, 0), hi = Px(1, 1, 1, .greatestFiniteMagnitude)
        img.rgb.withUnsafeBufferPointer { a in
            for i in 0..<n { for c in 0..<3 where a[i * 3 + c].isFinite {
                lo[c] = min(lo[c], a[i * 3 + c]); hi[c] = max(hi[c], a[i * 3 + c])
            } }
        }

        // pyramid depth: until the hole is a couple of patches thick (but the picture stays big
        // enough to hold sources)
        let inside = CAMask.distance(to: holeIn.map { !$0 }, width: w, height: h)
        var depth: Float = 0
        for i in 0..<n where holeIn[i] { depth = max(depth, inside[i]) }
        var L = 0
        while L < 8, depth / Float(1 << L) > 4 * Float(r), min(w, h) >> (L + 1) >= 4 * (2 * r + 1) { L += 1 }
        let dist0 = CAMask.distance(to: holeIn, width: w, height: h)
        let dh0 = Buf<Float>(n, 0)
        for i in 0..<n { dh0[i] = dist0[i] }

        var levels = [Level(w: w, h: h, px: px0, hole: hole0, dh: dh0)]
        levels[0].ink = ink0
        for _ in 0..<L { levels.append(downsample(levels[levels.count - 1])) }

        // hole size
        var bx0 = w, by0 = h, bx1 = -1, by1 = -1
        for y in 0..<h { for x in 0..<w where holeIn[y * w + x] { bx0 = min(bx0, x); bx1 = max(bx1, x); by0 = min(by0, y); by1 = max(by1, y) } }
        let holeSize = Float(max(bx1 - bx0 + 1, by1 - by0 + 1))

        // sources: the sampling area (and the transformed copies), less a band around the hole
        // (what touches a selection is often the rest of the object being removed), as wide as
        // a good part of the hole is thick: nothing for a thin seam, up to 120 px for a car
        let gap = max(1, min(120, depth * 0.4))
        let allowed0 = Buf<Bool>(n, false)
        for i in 0..<n where sample[i] && !holeIn[i] && dist0[i] > gap { allowed0[i] = true }
        if P.variants.isEmpty {
            levels[0].sw = w; levels[0].sh = h; levels[0].spx = px0; levels[0].sink = ink0; levels[0].allowed = allowed0
        } else {
            buildAtlas(levels[0], allowed: allowed0, holeIn: holeIn, variants: P.variants, align: 1 << max(L, 1), gap: gap, r: r)
        }
        findSources(levels[0], r: r)
        if levels[0].sources.isEmpty {
            // too little left for whole patches: first without the band, then anywhere outside the hole
            for i in 0..<n { allowed0[i] = sample[i] && !holeIn[i] }
            levels[0].sw = w; levels[0].sh = h; levels[0].spx = px0; levels[0].sink = ink0; levels[0].allowed = allowed0
            findSources(levels[0], r: r)
            if levels[0].sources.isEmpty {
                for i in 0..<n { allowed0[i] = !holeIn[i] }
                findSources(levels[0], r: r)
            }
            guard !levels[0].sources.isEmpty else { return img }
        }
        let shared = levels[0].spx === levels[0].px
        for l in 1..<levels.count {
            downsampleSources(from: levels[l - 1], to: levels[l], shared: shared)
            findSources(levels[l], r: r)
        }
        // stalks aren't sources at the finer levels; the coarse ones still see the ground they
        // stand on (left out there, a single stalk would take a coarse patch's width of road with it)
        if initial == nil, P.variants.isEmpty {
            var st = stalks(px0, hole: holeIn, w: w, h: h)
            var sw = w, sh = h
            for l in 0..<min(levels.count, max(1, levels.count - 2)) {
                let lv = levels[l]
                if l > 0 {
                    var d = [Bool](repeating: false, count: lv.w * lv.h)
                    for y in 0..<lv.h { for x in 0..<lv.w {
                        for dy in 0..<2 { for dx in 0..<2 where 2 * x + dx < sw && 2 * y + dy < sh && st[(2 * y + dy) * sw + 2 * x + dx] {
                            d[y * lv.w + x] = true
                        } }
                    } }
                    st = d; sw = lv.w; sh = lv.h
                }
                guard st.contains(true) else { break }
                var cut: [Int] = []
                for i in 0..<(lv.w * lv.h) where st[i] && lv.allowed[i] { lv.allowed[i] = false; cut.append(i) }
                guard !cut.isEmpty else { continue }
                findSources(lv, r: r)
                if lv.sources.isEmpty {           // (never all of them)
                    for i in cut { lv.allowed[i] = true }
                    findSources(lv, r: r)
                }
            }
        }
        // a level without whole source patches can't start the fill: begin below it
        while levels.count > 1, levels[levels.count - 1].sources.isEmpty { levels.removeLast() }


        // coarse to fine
        var prev: (lv: Level, field: Field)? = nil
        for l in stride(from: levels.count - 1, through: 0, by: -1) {
            let lv = levels[l]
            var ctx = Ctx(lv, r: r, locality: P.locality, scale: (holeSize * 0.5 + 8) / Float(1 << l))
            ctx.lo = lo; ctx.hi = hi
            let f = Field(lv, r: r)
            var rng = SplitMix(seed: P.seed &+ UInt64(l) &* 0x9E3779B97F4A7C15)
            if let (plv, pf) = prev {
                // the coarser result starts this level: its colours in the hole, its field upsampled
                for y in 0..<lv.h { for x in 0..<lv.w where lv.hole[y * lv.w + x] {
                    // bilinear, so the coarse pixels don't show as blocks
                    let fx = max(0, min(Float(plv.w - 1), (Float(x) + 0.5) / 2 - 0.5))
                    let fy = max(0, min(Float(plv.h - 1), (Float(y) + 0.5) / 2 - 0.5))
                    let x0 = Int(fx), y0 = Int(fy), x1 = min(plv.w - 1, x0 + 1), y1 = min(plv.h - 1, y0 + 1)
                    let tx = fx - Float(x0), ty = fy - Float(y0)
                    let top = plv.px[y0 * plv.w + x0] * (1 - tx) + plv.px[y0 * plv.w + x1] * tx
                    let bot = plv.px[y1 * plv.w + x0] * (1 - tx) + plv.px[y1 * plv.w + x1] * tx
                    lv.px[y * lv.w + x] = top * (1 - ty) + bot * ty
                    if let a = plv.ink {
                        let top = a[y0 * plv.w + x0] * (1 - tx) + a[y0 * plv.w + x1] * tx
                        let bot = a[y1 * plv.w + x0] * (1 - tx) + a[y1 * plv.w + x1] * tx
                        lv.ink?[y * lv.w + x] = top * (1 - ty) + bot * ty
                    }
                } }
                f.upsample(from: pf, coarse: plv, lv, rng: &rng)
            } else if initial == nil {
                onionPeel(ctx, f, lv, rng: &rng)
            } else {
                f.randomize(lv, rng: &rng)
            }
            let coarsest = prev == nil, finest = l == 0
            // Color Adaptation: how loosely the fill is held to the copied colours
            let a = max(0, min(1, P.colorAdaptation))
            // (the distance, in full-size pixels, over which the fill blends into its surroundings:
            // the screening weight is its inverse square, at this level's scale)
            let blend = 60 * pow(30, a)
            let screen: Float = a <= 0 ? 2 : min(2, Float(1 << (2 * l)) / (blend * blend))
            let em = coarsest ? 8 : (finest ? 3 : 5)
            let passes = finest ? 1 : 2
            var pass = 0
            if !coarsest {
                // the upsampled field paints this level first: the coarse level's sources bring
                // their fine detail along (searching against the blurry upsampled picture would
                // swap them for smooth ones)
                f.evaluate(ctx)
                f.vote(ctx, percentile: 0.75, screen: screen, sweeps: 40)
            }
            for it in 0..<em {
                f.evaluate(ctx)
                for _ in 0..<passes {
                    f.search(ctx, reverse: pass % 2 == 1, seed: P.seed &+ UInt64(l * 1000 + pass) &* 0xD1B54A32D192ED03)
                    pass += 1
                }
                f.evaluate(ctx)
                f.vote(ctx, percentile: finest && it == em - 1 ? 0.25 : 0.75, screen: screen, sweeps: coarsest ? 120 : 40)
                if it == em - 1 { f.voteInk(ctx, screen: screen, sweeps: coarsest ? 120 : 40) }
            }
            prev = (lv, f)
        }

        var out = img
        let L0 = levels[0]
        for i in 0..<n where holeIn[i] {
            let v = L0.px[i]
            out.rgb[i * 3] = v[0]; out.rgb[i * 3 + 1] = v[1]; out.rgb[i * 3 + 2] = v[2]
        }
        if let k = L0.ink { for i in 0..<n where holeIn[i] { out.ink?[i] = k[i] } }
        return out
    }

    // MARK: Stalks

    /// Lone dark upright thin structures (stalks, posts, a twig standing in a road) from the hole's
    /// middle down: things standing in front of the scene. As sources they made a removed car's
    /// road come back with stalks planted in it, copied whole from the verge beside it; the fine
    /// levels go without them (the coarse ones still see the ground they stand on). Found as runs
    /// down a column of pixels darker than both their sides, at least 4 widths long, on a plain
    /// background (not one blade among many), and only while they're rare (brick joints or window
    /// mullions are a pattern, material to fill with). Light uprights aren't counted: over water
    /// or a smooth surface they're mostly reflections and highlights, part of what's being filled.
    static func stalks(_ px: Buf<Px>, hole: [Bool], w: Int, h: Int) -> [Bool] {
        var out = [Bool](repeating: false, count: w * h)
        guard let hb = CAMask.bounds(hole.map { $0 ? 1 : 0 }, width: w, height: h) else { return out }
        let rt = max(2, min(12, Int((Float(min(w, h)) / 300).rounded())))
        let side = max(5, rt + 2), far = 2 * rt + 3
        let t: Float = 0.05
        let ys = max(0, Int(hb.midY))
        @inline(__always) func luma(_ i: Int) -> Float { let v = px[i]; return 0.299 * v[0] + 0.587 * v[1] + 0.114 * v[2] }
        // across each row: darker (-1) than both sides `side` px away
        let b = Buf<Int8>(w * h, 0)
        parallelChunks(h - ys, minPer: 8) { rows in
            for yy in rows {
                let y = ys + yy
                for x in side..<max(side, w - side) {
                    let i = y * w + x
                    // (and already a few px out: a sharp stalk, not a soft shadow)
                    let c = luma(i), l = luma(i - side), r = luma(i + side), l2 = luma(i - 4), r2 = luma(i + 4)
                    if min(l, r) - c > t, min(l2, r2) - c > t * 0.6 { b[i] = -1 }
                }
            }
        }
        let Lmin = 4 * rt
        for x in far..<max(far, w - far) {
            var y = ys
            while y < h {
                // a run down the column (a pixel either side allowed) of one kind
                let i = y * w + x
                let p = b[i]
                guard p != 0 else { y += 1; continue }
                var e = y, crowd = 0
                var cx = x
                while e < h {
                    var hit = -1
                    for dx in [0, -1, 1] where cx + dx >= 0 && cx + dx < w && b[e * w + cx + dx] == p { hit = cx + dx; break }
                    guard hit >= 0 else { break }
                    cx = hit
                    if cx - far >= 0, b[e * w + cx - far] == p { crowd += 1 }
                    if cx + far < w, b[e * w + cx + far] == p { crowd += 1 }
                    e += 1
                }
                let len = e - y
                if len >= Lmin, Float(crowd) <= 0.3 * Float(len) {
                    var mx = x
                    for yy in y..<e {
                        for dx in -1...1 where mx + dx >= 0 && mx + dx < w && b[yy * w + mx + dx] == p { mx += dx; break }
                        for xx in max(0, mx - rt)...min(w - 1, mx + rt) { out[yy * w + xx] = true }
                    }
                }
                y = e + 1
            }
        }
        // many of them make a pattern (brick joints, window mullions, a picket fence): material
        // to fill with after all
        let found = out[(ys * w)...].reduce(0) { $0 + ($1 ? 1 : 0) }
        if Float(found) > 0.06 * Float((h - ys) * w) { return [Bool](repeating: false, count: w * h) }
        return out
    }

    // MARK: Texture

    /// Puts the local gradient energy (luma, averaged over the patch size) × `scale` in channel 3.
    /// Gradients that touch an invalid pixel (the hole) don't count.
    static func texture(_ px: Buf<Px>, valid hole: Buf<Bool>?, w: Int, h: Int, radius tr: Int, scale: Float) {
        let n = w * h
        let g = Buf<Float>(n, 0), ok = Buf<Float>(n, 0)
        parallelChunks(h, minPer: 8) { rows in
            for y in rows {
                for x in 0..<w {
                    let i = y * w + x
                    guard x > 0, y > 0, x < w - 1, y < h - 1 else { continue }
                    if let hole, hole[i] || hole[i - 1] || hole[i + 1] || hole[i - w] || hole[i + w] { continue }
                    let k = Px(0.299, 0.587, 0.114, 0)
                    let gx = ((px[i + 1] - px[i - 1]) * k).sum() * 0.5
                    let gy = ((px[i + w] - px[i - w]) * k).sum() * 0.5
                    g[i] = (gx * gx + gy * gy).squareRoot()
                    ok[i] = 1
                }
            }
        }
        let gs = boxSum(g, w: w, h: h, r: tr), cs = boxSum(ok, w: w, h: h, r: tr)
        parallelChunks(n) { range in
            for i in range { px[i][3] = cs[i] > 0 ? scale * gs[i] / cs[i] : 0 }
        }
    }

    /// Sums over a (2r+1)² box (clipped at the edges).
    static func boxSum(_ a: Buf<Float>, w: Int, h: Int, r: Int) -> Buf<Float> {
        let t = Buf<Float>(w * h, 0), o = Buf<Float>(w * h, 0)
        parallelChunks(h, minPer: 8) { rows in
            for y in rows {
                let row = a.p + y * w, dst = t.p + y * w
                var acc: Float = 0
                for x in 0..<min(r, w) { acc += row[x] }
                for x in 0..<w {
                    if x + r < w { acc += row[x + r] }
                    if x - r - 1 >= 0 { acc -= row[x - r - 1] }
                    dst[x] = acc
                }
            }
        }
        parallelChunks(w, minPer: 8) { cols in
            for x in cols {
                var acc: Float = 0
                for y in 0..<min(r, h) { acc += t[y * w + x] }
                for y in 0..<h {
                    if y + r < h { acc += t[(y + r) * w + x] }
                    if y - r - 1 >= 0 { acc -= t[(y - r - 1) * w + x] }
                    o[y * w + x] = acc
                }
            }
        }
        return o
    }

    // MARK: Pyramid

    /// Half size: known pixels average their known children; a pixel with any hole child is hole.
    static func downsample(_ l: Level) -> Level {
        let w = max(1, l.w / 2), h = max(1, l.h / 2)
        let px = Buf<Px>(w * h, .zero), hole = Buf<Bool>(w * h, false), dh = Buf<Float>(w * h, 0)
        parallelChunks(h, minPer: 4) { rows in
            for y in rows {
                for x in 0..<w {
                    var known = Px.zero, all = Px.zero, nk: Float = 0, anyHole = false, d = Float.greatestFiniteMagnitude
                    for dy in 0..<2 { for dx in 0..<2 {
                        let i = min(l.h - 1, 2 * y + dy) * l.w + min(l.w - 1, 2 * x + dx)
                        all += l.px[i]
                        d = min(d, l.dh[i])
                        if l.hole[i] { anyHole = true } else { known += l.px[i]; nk += 1 }
                    } }
                    let o = y * w + x
                    px[o] = nk > 0 ? known / nk : all / 4
                    hole[o] = anyHole
                    dh[o] = d / 2
                }
            }
        }
        let out = Level(w: w, h: h, px: px, hole: hole, dh: dh)
        if let a = l.ink {
            let ink = Buf<Px>(w * h, .zero)
            for y in 0..<h { for x in 0..<w {
                var known = Px.zero, all = Px.zero, nk: Float = 0
                for dy in 0..<2 { for dx in 0..<2 {
                    let i = min(l.h - 1, 2 * y + dy) * l.w + min(l.w - 1, 2 * x + dx)
                    all += a[i]
                    if !l.hole[i] { known += a[i]; nk += 1 }
                } }
                ink[y * w + x] = nk > 0 ? known / nk : all / 4
            } }
            out.ink = ink
        }
        return out
    }

    static func downsampleSources(from a: Level, to b: Level, shared: Bool) {
        let w = max(1, a.sw / 2), h = max(1, a.sh / 2)
        b.sw = shared ? b.w : w
        b.sh = shared ? b.h : h
        let allowed = Buf<Bool>(b.sw * b.sh, false)
        let spx = shared ? b.px : Buf<Px>(b.sw * b.sh, .zero)
        let sw = b.sw
        parallelChunks(b.sh, minPer: 4) { rows in
            for y in rows {
                for x in 0..<sw {
                    var all = true, acc = Px.zero
                    for dy in 0..<2 { for dx in 0..<2 {
                        let xx = 2 * x + dx, yy = 2 * y + dy
                        guard xx < a.sw, yy < a.sh else { all = false; continue }
                        let i = yy * a.sw + xx
                        if !a.allowed[i] { all = false }
                        acc += a.spx[i]
                    } }
                    allowed[y * sw + x] = all
                    if !shared { spx[y * sw + x] = acc / 4 }
                }
            }
        }
        b.allowed = allowed
        b.spx = spx
        if shared { b.sink = b.ink } else if let from = a.sink {
            let sink = Buf<Px>(b.sw * b.sh, .zero)
            for y in 0..<b.sh { for x in 0..<sw {
                var acc = Px.zero
                for dy in 0..<2 { for dx in 0..<2 where 2 * x + dx < a.sw && 2 * y + dy < a.sh { acc += from[(2 * y + dy) * a.sw + 2 * x + dx] } }
                sink[y * sw + x] = acc / 4
            } }
            b.sink = sink
        }
    }

    /// Source centres: the whole patch inside the source picture and allowed.
    static func findSources(_ lv: Level, r: Int) {
        let sw = lv.sw, sh = lv.sh, n = sw * sh
        let bad = Buf<Float>(n, 0)
        for i in 0..<n where !lv.allowed[i] { bad[i] = 1 }
        let s = boxSum(bad, w: sw, h: sh, r: r)
        let isSource = Buf<Bool>(n, false)
        var list: [Int32] = []
        if sw > 2 * r, sh > 2 * r {
            for y in r..<(sh - r) { for x in r..<(sw - r) where s[y * sw + x] < 0.5 {
                isSource[y * sw + x] = true
                list.append(Int32(y * sw + x))
            } }
        }
        lv.isSource = isSource
        lv.sources = list
    }

    // MARK: Rotation, scale and mirror

    /// The sampling area turned, scaled and mirrored as `variants` ask, in blocks below the
    /// picture, shelf-packed with `align`-pixel gaps (so the pyramid keeps them apart and
    /// pixel-aligned). Only the sampling area near the hole is used: from `gap` (the band left
    /// out around it) out to a margin that keeps the atlas to a few million pixels.
    static func buildAtlas(_ lv: Level, allowed: Buf<Bool>, holeIn: [Bool], variants: [Variant], align: Int, gap: Float, r: Int) {
        let w = lv.w, h = lv.h
        var hx0 = w, hy0 = h, hx1 = -1, hy1 = -1
        for y in 0..<h { for x in 0..<w where holeIn[y * w + x] { hx0 = min(hx0, x); hx1 = max(hx1, x); hy0 = min(hy0, y); hy1 = max(hy1, y) } }
        let minMargin = gap + Float(6 * r + 16)
        var margin = gap + max(64, Float(max(hx1 - hx0, hy1 - hy0)) * 0.6)
        let budget: Float = 6_000_000
        func region(_ m: Float) -> (x0: Int, y0: Int, x1: Int, y1: Int) {
            var x0 = w, y0 = h, x1 = -1, y1 = -1
            let ax0 = max(0, hx0 - Int(m)), ax1 = min(w - 1, hx1 + Int(m)), ay0 = max(0, hy0 - Int(m)), ay1 = min(h - 1, hy1 + Int(m))
            if ax0 <= ax1, ay0 <= ay1 {
                for y in ay0...ay1 { for x in ax0...ax1 where allowed[y * w + x] { x0 = min(x0, x); x1 = max(x1, x); y0 = min(y0, y); y1 = max(y1, y) } }
            }
            return (x0, y0, x1, y1)
        }
        var box = region(margin)
        var area: Float = 0
        for _ in 0..<8 {
            let bw = Float(box.x1 - box.x0 + 1), bh = Float(box.y1 - box.y0 + 1)
            area = variants.reduce(Float(0)) { acc, v in
                let c = abs(cos(v.angle * .pi / 180)), s = abs(sin(v.angle * .pi / 180))
                return acc + (c * bw + s * bh) * (s * bw + c * bh) * v.scale * v.scale
            }
            if area <= budget || margin <= minMargin { break }
            margin = max(minMargin, margin * max(0.5, (budget / area).squareRoot()))
            box = region(margin)
        }
        // still too big (a large hole): the copies are made smaller, as well as turned
        let shrink = area > budget ? (budget / area).squareRoot() : 1
        // only what's within the margin of the hole
        let reach = Buf<Bool>(w * h, false)
        let ax0 = max(0, hx0 - Int(margin)), ax1 = min(w - 1, hx1 + Int(margin)), ay0 = max(0, hy0 - Int(margin)), ay1 = min(h - 1, hy1 + Int(margin))
        if ax0 <= ax1, ay0 <= ay1 { for y in ay0...ay1 { for x in ax0...ax1 where allowed[y * w + x] { reach[y * w + x] = true } } }
        guard box.x1 >= box.x0, box.y1 >= box.y0 else {
            lv.sw = w; lv.sh = h; lv.spx = lv.px; lv.sink = lv.ink; lv.allowed = allowed
            return
        }
        let cx = Float(box.x0 + box.x1) / 2, cy = Float(box.y0 + box.y1) / 2
        let sw0 = Float(box.x1 - box.x0 + 1), sh0 = Float(box.y1 - box.y0 + 1)

        struct Block { var w: Int; var h: Int; var px: [Px]; var ink: [Px]; var ok: [Bool] }
        var blocks: [Block] = []
        for v in variants {
            let k = v.scale * shrink
            let a = v.angle * .pi / 180, c = cos(a), s = sin(a)
            let BW = max(1, Int(((abs(c) * sw0 + abs(s) * sh0) * k).rounded(.up)) + 2)
            let BH = max(1, Int(((abs(s) * sw0 + abs(c) * sh0) * k).rounded(.up)) + 2)
            var bpx = [Px](repeating: .zero, count: BW * BH)
            var ok = [Bool](repeating: false, count: BW * BH)
            let bink = Buf<Px>(lv.ink == nil ? 0 : BW * BH, .zero)
            bpx.withUnsafeMutableBufferPointer { bp in
                ok.withUnsafeMutableBufferPointer { op in
                    let bpp = bp.baseAddress!, opp = op.baseAddress!
                    parallelChunks(BH, minPer: 8) { rows in
                        for y in rows { for x in 0..<BW {
                            // block → picture: undo scale, rotation, mirror about the area's centre
                            let dx = (Float(x) - Float(BW) / 2) / k, dy = (Float(y) - Float(BH) / 2) / k
                            var qx = c * dx + s * dy
                            let qy = -s * dx + c * dy + cy
                            if v.mirror { qx = -qx }
                            qx += cx
                            let x0 = Int(qx.rounded(.down)), y0 = Int(qy.rounded(.down))
                            guard x0 >= 0, y0 >= 0, x0 + 1 < w, y0 + 1 < h else { continue }
                            let i = y0 * w + x0
                            guard reach[i], reach[i + 1], reach[i + w], reach[i + w + 1] else { continue }
                            let tx = qx - Float(x0), ty = qy - Float(y0)
                            let top = lv.px[i] * (1 - tx) + lv.px[i + 1] * tx
                            let bot = lv.px[i + w] * (1 - tx) + lv.px[i + w + 1] * tx
                            bpp[y * BW + x] = top * (1 - ty) + bot * ty
                            if let a = lv.ink {
                                let top = a[i] * (1 - tx) + a[i + 1] * tx, bot = a[i + w] * (1 - tx) + a[i + w + 1] * tx
                                bink[y * BW + x] = top * (1 - ty) + bot * ty
                            }
                            opp[y * BW + x] = true
                        } }
                    }
                }
            }
            if ok.contains(true) { blocks.append(Block(w: BW, h: BH, px: bpx, ink: lv.ink == nil ? [] : (0..<(BW * BH)).map { bink[$0] }, ok: ok)) }
        }
        // shelf packing below the picture
        func up(_ v: Int) -> Int { (v + align - 1) / align * align }
        let SW = up(max(w, blocks.map(\.w).max() ?? 0))
        var at: [(x: Int, y: Int)] = []
        var sx = 0, sy = up(h) + align, shelf = 0
        for b in blocks {
            if sx > 0, sx + b.w > SW { sy = up(sy + shelf + align); sx = 0; shelf = 0 }
            at.append((sx, sy))
            sx = up(sx + b.w + align); shelf = max(shelf, b.h)
        }
        let SH = up(sy + shelf)
        let spx = Buf<Px>(SW * SH, .zero), sAllowed = Buf<Bool>(SW * SH, false)
        for y in 0..<h { for x in 0..<w { spx[y * SW + x] = lv.px[y * w + x]; sAllowed[y * SW + x] = allowed[y * w + x] } }
        for (b, o) in zip(blocks, at) {
            for y in 0..<b.h { for x in 0..<b.w where b.ok[y * b.w + x] {
                spx[(o.y + y) * SW + o.x + x] = b.px[y * b.w + x]
                sAllowed[(o.y + y) * SW + o.x + x] = true
            } }
        }
        if let a = lv.ink {
            let sink = Buf<Px>(SW * SH, .zero)
            for y in 0..<h { for x in 0..<w { sink[y * SW + x] = a[y * w + x] } }
            for (b, o) in zip(blocks, at) {
                for y in 0..<b.h { for x in 0..<b.w where b.ok[y * b.w + x] { sink[(o.y + y) * SW + o.x + x] = b.ink[y * b.w + x] } }
            }
            lv.sink = sink
        }
        lv.sw = SW; lv.sh = SH; lv.spx = spx; lv.allowed = sAllowed
    }

    // MARK: Matching

    /// What the inner loops read, as raw pointers.
    struct Ctx {
        let T: UnsafeMutablePointer<Px>, w: Int, h: Int
        let S: UnsafeMutablePointer<Px>, sw: Int, sh: Int
        /// The document's numbers, when it has them.
        let ink: UnsafeMutablePointer<Px>?, sink: UnsafeMutablePointer<Px>?
        let isSource: UnsafeMutablePointer<Bool>
        let dh: UnsafeMutablePointer<Float>
        let hole: UnsafeMutablePointer<Bool>
        let sources: [Int32]
        let r: Int
        let lambda: Float, invD2: Float, variantCost: Float
        let fullN: Float
        /// The range fill values are held to (the picture's own, at least 0…1).
        var lo = Px(0, 0, 0, 0), hi = Px(1, 1, 1, .greatestFiniteMagnitude)

        init(_ lv: Level, r: Int, locality: Float, scale: Float) {
            T = lv.px.p; w = lv.w; h = lv.h
            S = lv.spx.p; sw = lv.sw; sh = lv.sh
            ink = lv.ink?.p; sink = lv.sink?.p
            isSource = lv.isSource.p; dh = lv.dh.p; hole = lv.hole.p
            sources = lv.sources
            self.r = r
            fullN = Float((2 * r + 1) * (2 * r + 1))
            // a source as far from the hole as `scale` costs as much as patches that differ by
            // about 0.025 per pixel and channel
            lambda = locality * fullN * 0.0019
            invD2 = 1 / max(1, scale * scale)
            variantCost = lambda * 0.5 + fullN * 0.0003
        }

        /// The cost of copying from `q`: nearby sources are preferred, transformed ones a little less.
        @inline(__always) func pen(_ q: Int) -> Float {
            let qy = q / sw, qx = q - qy * sw
            if qx < w && qy < h {
                guard lambda > 0 else { return 0 }
                let d = dh[qy * w + qx]
                return lambda * d * d * invD2
            }
            return variantCost
        }

        /// Sum of squared differences (colour and texture) between the target patch at (x, y) and
        /// the source patch at `q`; `.infinity` once it's past `cap`. A target patch that runs off
        /// the picture is compared over what's inside it, scaled up to a whole patch.
        @inline(__always) func dist(_ x: Int, _ y: Int, _ q: Int, cap: Float) -> Float {
            let n = 2 * r + 1
            var acc = Px.zero
            if x >= r && y >= r && x < w - r && y < h - r {
                var a = T + ((y - r) * w + x - r)
                var b = S + (q - r * sw - r)
                for _ in 0..<n {
                    for k in 0..<n { let d = a[k] - b[k]; acc += d * d }
                    if acc.sum() > cap { return .infinity }
                    a += w; b += sw
                }
                return acc.sum()
            }
            var count: Float = 0
            for dy in -r...r {
                let ay = y + dy
                if ay < 0 || ay >= h { continue }
                for dx in -r...r {
                    let ax = x + dx
                    if ax < 0 || ax >= w { continue }
                    let d = T[ay * w + ax] - S[q + dy * sw + dx]
                    acc += d * d; count += 1
                }
            }
            return count > 0 ? acc.sum() * fullN / count : .infinity
        }
    }

    /// The nearest-neighbour field over the patches that overlap the hole.
    final class Field {
        let w: Int, h: Int
        /// Target patch centres, rows top first, and where each row's start.
        var targets: [Int32] = []
        var rowStart: [Int]
        var y0 = 0, y1 = -1
        let index: Buf<Int32>
        var nnf: [Int32] = [], dst: [Float] = [], wgt: [Float] = []

        init(_ lv: Level, r: Int) {
            w = lv.w; h = lv.h
            index = Buf<Int32>(w * h, -1)
            rowStart = [Int](repeating: 0, count: h + 1)
            // centres within r (Chebyshev) of the hole
            let holeF = Buf<Float>(w * h, 0)
            for i in 0..<(w * h) where lv.hole[i] { holeF[i] = 1 }
            let near = CAPatchMatch.boxSum(holeF, w: w, h: h, r: r)
            for y in 0..<h {
                rowStart[y] = targets.count
                for x in 0..<w where near[y * w + x] > 0.5 {
                    index[y * w + x] = Int32(targets.count)
                    targets.append(Int32(y * w + x))
                }
            }
            rowStart[h] = targets.count
            if let f = targets.first, let l = targets.last { y0 = Int(f) / w; y1 = Int(l) / w }
            holeMask = lv.hole
            let m = targets.count
            nnf = [Int32](repeating: -1, count: m)
            dst = [Float](repeating: .infinity, count: m)
            wgt = [Float](repeating: 0, count: m)
        }

        func randomize(_ lv: Level, rng: inout SplitMix) {
            for k in 0..<targets.count where nnf[k] < 0 { nnf[k] = lv.sources[rng.int(lv.sources.count)] }
        }

        /// From the coarser level's field: each match doubled, plus the pixel's offset in its 2×2 block.
        func upsample(from c: Field, coarse: Level, _ lv: Level, rng: inout SplitMix) {
            let sw = lv.sw, sh = lv.sh
            for k in 0..<targets.count {
                let t = Int(targets[k]), x = t % w, y = t / w
                let cx = min(c.w - 1, x / 2), cy = min(c.h - 1, y / 2)
                let j = Int(c.index[cy * c.w + cx])
                guard j >= 0 else { continue }
                let cq = Int(c.nnf[j])
                let qx = 2 * (cq % coarse.sw) + (x & 1), qy = 2 * (cq / coarse.sw) + (y & 1)
                if qx < sw, qy < sh, lv.isSource[qy * sw + qx] { nnf[k] = Int32(qy * sw + qx); continue }
                let qx2 = 2 * (cq % coarse.sw), qy2 = 2 * (cq / coarse.sw)
                if qx2 < sw, qy2 < sh, lv.isSource[qy2 * sw + qx2] { nnf[k] = Int32(qy2 * sw + qx2) }
            }
            randomize(lv, rng: &rng)
        }

        /// Distances of the current matches (against the picture as it is now).
        func evaluate(_ c: Ctx) {
            targets.withUnsafeBufferPointer { tg in
                nnf.withUnsafeBufferPointer { nf in
                    dst.withUnsafeMutableBufferPointer { ds in
                        let tg = tg.baseAddress!, nf = nf.baseAddress!, ds = ds.baseAddress!
                        CAPatchMatch.parallelChunks(targets.count) { range in
                            for k in range {
                                let t = Int(tg[k]), q = Int(nf[k])
                                ds[k] = c.dist(t % c.w, t / c.w, q, cap: .infinity) + c.pen(q)
                            }
                        }
                    }
                }
            }
        }

        /// One PatchMatch pass: propagation from the neighbours already visited, then random
        /// search around the best match (and one fresh random source). Strips of rows run in
        /// parallel, even strips then odd ones, so a strip only reads settled neighbours.
        func search(_ c: Ctx, reverse: Bool, seed: UInt64) {
            guard y1 >= y0 else { return }
            let stripRows = 12
            let strips = (y1 - y0) / stripRows + 1
            let maxR = max(c.sw, c.sh)
            let dir = reverse ? -1 : 1
            let w = self.w, h = self.h, sw = c.sw, sh = c.sh
            let srcCount = c.sources.count
            targets.withUnsafeBufferPointer { tg in
                nnf.withUnsafeMutableBufferPointer { nf in
                    dst.withUnsafeMutableBufferPointer { ds in
                        c.sources.withUnsafeBufferPointer { src in
                            let tg = tg.baseAddress!, nf = nf.baseAddress!, ds = ds.baseAddress!, src = src.baseAddress!
                            let index = self.index.p, isSource = c.isSource
                            let rowStart = self.rowStart, y0 = self.y0, y1 = self.y1
                            for phase in 0..<2 {
                                CAPatchMatch.parallel((strips + 1 - phase) / 2) { half in
                                    let s = half * 2 + phase
                                    var rng = SplitMix(seed: seed ^ (UInt64(s) &* 0x9E3779B97F4A7C15))
                                    let ya = y0 + s * stripRows, yb = min(y1, ya + stripRows - 1)
                                    guard ya <= yb else { return }
                                    var y = reverse ? yb : ya
                                    while reverse ? y >= ya : y <= yb {
                                        let a = rowStart[y], b = rowStart[y + 1]
                                        var k = reverse ? b - 1 : a
                                        while reverse ? k >= a : k < b {
                                            let t = Int(tg[k]), x = t - y * w
                                            var best = Int(nf[k]), bestD = ds[k]
                                            @inline(__always) func tryQ(_ q: Int) {
                                                guard q != best, isSource[q] else { return }
                                                let p = c.pen(q)
                                                guard p < bestD else { return }
                                                let d = c.dist(x, y, q, cap: bestD - p) + p
                                                if d < bestD { bestD = d; best = q }
                                            }
                                            // propagation
                                            let nx = x - dir
                                            if nx >= 0 && nx < w {
                                                let j = Int(index[y * w + nx])
                                                if j >= 0 {
                                                    let nq = Int(nf[j]), qx = nq % sw + dir
                                                    if qx >= 0 && qx < sw { tryQ(nq + dir) }
                                                }
                                            }
                                            let ny = y - dir
                                            if ny >= 0 && ny < h {
                                                let j = Int(index[ny * w + x])
                                                if j >= 0 {
                                                    let nq = Int(nf[j]), qy = nq / sw + dir
                                                    if qy >= 0 && qy < sh { tryQ(nq + dir * sw) }
                                                }
                                            }
                                            // random search, the window halving
                                            var R = maxR
                                            while R >= 1 {
                                                let by = best / sw, bx = best - by * sw
                                                let qx = bx + rng.int(2 * R + 1) - R, qy = by + rng.int(2 * R + 1) - R
                                                if qx >= 0 && qy >= 0 && qx < sw && qy < sh { tryQ(qy * sw + qx) }
                                                R /= 2
                                            }
                                            tryQ(Int(src[rng.int(srcCount)]))
                                            nf[k] = Int32(best); ds[k] = bestD
                                            k += reverse ? -1 : 1
                                        }
                                        y += reverse ? -1 : 1
                                    }
                                }
                            }
                        }
                    }
                }
            }
        }

        /// Hole pixels, rows top first.
        lazy var holes: [Int32] = {
            var out: [Int32] = []
            for y in max(0, y0)...max(0, min(h - 1, y1)) where y1 >= y0 {
                for x in 0..<w where holeMask[y * w + x] { out.append(Int32(y * w + x)) }
            }
            return out
        }()
        var holeMask: Buf<Bool>!

        /// The M step (Image Melding, Darabi et al. 2012): every hole pixel's colour, and its
        /// differences to its four neighbours, are the weighted means of what the overlapping
        /// patches' matches put there (closer matches weigh more: Wexler et al.'s weight, scaled
        /// by a percentile of all the distances). The hole is then rebuilt from those differences
        /// (a screened Poisson equation, the known pixels around it fixed), held to the colours by
        /// `screen`: seams between copies from differently lit places disappear and the fill takes
        /// on the brightness and colour around it. `screen` = nil keeps the voted colours as they are.
        /// How far (0…1 per channel) a boundary pixel may pull the fill away from what the matches predict.
        var boundaryClamp: Float = 0.03

        func vote(_ c: Ctx, percentile: Float, screen: Float?, sweeps: Int) {
            var sample: [Float] = []
            let m = dst.count
            let step = max(1, m / 32768)
            for k in stride(from: 0, to: m, by: step) where dst[k].isFinite { sample.append(dst[k]) }
            sample.sort()
            let sigma2 = sample.isEmpty ? 1 : max(sample[min(sample.count - 1, Int(Float(sample.count - 1) * percentile))], 1e-6)
            for k in 0..<m { wgt[k] = dst[k].isFinite ? exp(-dst[k] / (2 * sigma2)) + 1e-6 : 1e-6 }
            rebuild(c, T: c.T, S: c.S, lo: c.lo, hi: c.hi, screen: screen, sweeps: sweeps, texture: true)
        }

        /// The document's own numbers, by the weights the last `vote` gave the matches: every ink from
        /// where its patch had it, joined to the inks around the hole.
        func voteInk(_ c: Ctx, screen: Float?, sweeps: Int) {
            guard let T = c.ink, let S = c.sink else { return }
            rebuild(c, T: T, S: S, lo: .zero, hi: .one, screen: screen, sweeps: sweeps, texture: false)
        }

        /// The vote and the equation, on target `T` and source `S`. `texture`: the fourth number is the
        /// look's texture, which is voted and not joined.
        private func rebuild(_ c: Ctx, T: UnsafeMutablePointer<Px>, S: UnsafeMutablePointer<Px>, lo: Px, hi: Px, screen: Float?, sweeps: Int, texture: Bool) {
            let r = c.r, w = self.w, h = self.h, sw = c.sw
            let holes = self.holes, nh = holes.count
            guard nh > 0 else { return }
            let col = Buf<Px>(nh, .zero)
            // expected differences to the right, left, lower and upper neighbours
            let gR = Buf<Px>(nh, .zero), gL = Buf<Px>(nh, .zero), gD = Buf<Px>(nh, .zero), gU = Buf<Px>(nh, .zero)
            nnf.withUnsafeBufferPointer { nf in
                wgt.withUnsafeBufferPointer { wg in
                    do {
                        holes.withUnsafeBufferPointer { hl in
                            let nf = nf.baseAddress!, wg = wg.baseAddress!, hl = hl.baseAddress!, index = self.index.p
                            CAPatchMatch.parallelChunks(nh, minPer: 64) { range in
                                for hk in range {
                                    let p = Int(hl[hk]), y = p / w, x = p - y * w
                                    var acc = Px.zero, ws: Float = 0
                                    var aR = Px.zero, aL = Px.zero, aD = Px.zero, aU = Px.zero
                                    var wR: Float = 0, wL: Float = 0, wD: Float = 0, wU: Float = 0
                                    for dy in -r...r {
                                        let cy = y - dy
                                        if cy < 0 || cy >= h { continue }
                                        for dx in -r...r {
                                            let cx = x - dx
                                            if cx < 0 || cx >= w { continue }
                                            let j = Int(index[cy * w + cx])
                                            if j < 0 { continue }
                                            let s = Int(nf[j]) + dy * sw + dx
                                            let wt = wg[j]
                                            let v = S[s]
                                            acc += wt * v; ws += wt
                                            if dx < r { aR += wt * (v - S[s + 1]); wR += wt }
                                            if dx > -r { aL += wt * (v - S[s - 1]); wL += wt }
                                            if dy < r { aD += wt * (v - S[s + sw]); wD += wt }
                                            if dy > -r { aU += wt * (v - S[s - sw]); wU += wt }
                                        }
                                    }
                                    guard ws > 0 else { col[hk] = T[p]; continue }
                                    col[hk] = acc / ws
                                    gR[hk] = wR > 0 ? aR / wR : .zero
                                    gL[hk] = wL > 0 ? aL / wL : .zero
                                    gD[hk] = wD > 0 ? aD / wD : .zero
                                    gU[hk] = wU > 0 ? aU / wU : .zero
                                }
                            }
                        }
                    }
                }
            }
            guard let lambda = screen else {
                holes.withUnsafeBufferPointer { hl in
                    for hk in 0..<nh { T[Int(hl[hk])] = simd_clamp(col[hk], lo, hi) }
                }
                return
            }
            // The known pixels around the hole are the equation's boundary. Where one differs a
            // lot from what the matches predict there, it's most likely the rest of an object the
            // selection didn't quite cover (a car roof, a shadow): only a bounded part of that
            // difference is let in, so it stays an edge instead of bleeding into the fill.
            let ringVal = Buf<Px>(targets.count, .zero), seen = Buf<Bool>(targets.count, false)
            var ring: [Int] = []
            let index = self.index.p
            for hk in 0..<nh {
                let p = Int(holes[hk]), y = p / w, x = p - y * w
                for (q, ok) in [(p + 1, x + 1 < w), (p - 1, x > 0), (p + w, y + 1 < h), (p - w, y > 0)] where ok && !c.hole[q] {
                    let j = Int(index[q])
                    if j >= 0, !seen[j] { seen[j] = true; ring.append(q) }
                }
            }
            let tau = boundaryClamp
            nnf.withUnsafeBufferPointer { nf in
                wgt.withUnsafeBufferPointer { wg in
                    let nf = nf.baseAddress!, wg = wg.baseAddress!
                    CAPatchMatch.parallelChunks(ring.count, minPer: 64) { range in
                        for k in range {
                            let q = ring[k], y = q / w, x = q - y * w
                            var acc = Px.zero, ws: Float = 0
                            for dy in -r...r {
                                let cy = y - dy
                                if cy < 0 || cy >= h { continue }
                                for dx in -r...r {
                                    let cx = x - dx
                                    if cx < 0 || cx >= w { continue }
                                    let j = Int(index[cy * w + cx])
                                    if j < 0 { continue }
                                    acc += wg[j] * S[Int(nf[j]) + dy * sw + dx]; ws += wg[j]
                                }
                            }
                            let real = T[q]
                            guard ws > 0 else { ringVal[Int(index[q])] = real; continue }
                            let pred = acc / ws
                            ringVal[Int(index[q])] = pred + simd_clamp(real - pred, Px(repeating: -tau), Px(repeating: tau))
                        }
                    }
                }
            }
            @inline(__always) func at(_ q: Int) -> Px { c.hole[q] ? T[q] : ringVal[Int(index[q])] }
            // red-black over-relaxed Gauss–Seidel, starting from the current picture (its coarse
            // shape came from the coarser level, the slow part to converge)
            let omega: Float = 1.6
            holes.withUnsafeBufferPointer { hl in
                let hl = hl.baseAddress!
                for _ in 0..<sweeps {
                    for parity in 0..<2 {
                        CAPatchMatch.parallelChunks(nh, chunks: 24, minPer: 2048) { range in
                            for hk in range {
                                let p = Int(hl[hk]), y = p / w, x = p - y * w
                                if (x + y) & 1 != parity { continue }
                                var num = lambda * col[hk], den = lambda
                                if x + 1 < w { num += at(p + 1) + gR[hk]; den += 1 }
                                if x > 0 { num += at(p - 1) + gL[hk]; den += 1 }
                                if y + 1 < h { num += at(p + w) + gD[hk]; den += 1 }
                                if y > 0 { num += at(p - w) + gU[hk]; den += 1 }
                                let old = T[p]
                                var v = old + omega * (num / den - old)
                                if texture { v[3] = col[hk][3] }
                                T[p] = v
                            }
                        }
                    }
                }
                for hk in 0..<nh { let p = Int(hl[hk]); T[p] = simd_clamp(T[p], lo, hi) }
            }
        }
    }

    // MARK: Onion peel

    /// The coarsest level's start: hole pixels from the outside in, each matched (over the
    /// pixels of its patch that are known by then) against every source (or a fixed sample of
    /// them) and its already-filled neighbours' matches, then given its match's centre pixel.
    static func onionPeel(_ c: Ctx, _ f: Field, _ lv: Level, rng: inout SplitMix) {
        let w = lv.w, h = lv.h, r = c.r, sw = c.sw
        let known = Buf<Bool>(w * h, false)
        var holeCount = 0
        for i in 0..<(w * h) { if lv.hole[i] { holeCount += 1 } else { known[i] = true } }
        let match = Buf<Int32>(w * h, -1)
        // candidates: every source, or an even sample when that would be slow
        let budget = 80_000_000 / max(1, holeCount * (2 * r + 1) * (2 * r + 1))
        let maxCand = max(128, min(6_000, budget))
        let all = lv.sources
        var cand: [Int32] = []
        if all.count <= maxCand { cand = all } else {
            let step = Double(all.count) / Double(maxCand)
            for k in 0..<maxCand { cand.append(all[min(all.count - 1, Int(Double(k) * step + Double(rng.int(max(1, Int(step))))))]) }
        }
        var remaining = holeCount
        while remaining > 0 {
            var front: [Int] = []
            for y in 0..<h { for x in 0..<w {
                let i = y * w + x
                guard lv.hole[i], !known[i] else { continue }
                var touches = false
                for dy in -1...1 { for dx in -1...1 where !(dx == 0 && dy == 0) {
                    let xx = x + dx, yy = y + dy
                    if xx >= 0, yy >= 0, xx < w, yy < h, known[yy * w + xx] { touches = true }
                } }
                if touches { front.append(i) }
            } }
            if front.isEmpty { break }
            var picked = [Int32](repeating: -1, count: front.count)
            picked.withUnsafeMutableBufferPointer { pk in
                let pk = pk.baseAddress!
                cand.withUnsafeBufferPointer { cd in
                    let cd = cd.baseAddress!, cn = cand.count
                    parallelChunks(front.count, chunks: 64, minPer: 4) { range in
                        for fi in range {
                            let p = front[fi], x = p % w, y = p / w
                            var best = -1, bestD = Float.infinity
                            @inline(__always) func tryQ(_ q: Int) {
                                guard q >= 0, q < c.sw * c.sh, c.isSource[q] else { return }
                                var acc = Px.zero, cnt: Float = 0
                                for dy in -r...r {
                                    let ay = y + dy
                                    if ay < 0 || ay >= h { continue }
                                    for dx in -r...r {
                                        let ax = x + dx
                                        if ax < 0 || ax >= w || !known[ay * w + ax] { continue }
                                        let d = c.T[ay * w + ax] - c.S[q + dy * sw + dx]
                                        acc += d * d; cnt += 1
                                    }
                                }
                                guard cnt > 0 else { return }
                                let d = acc.sum() * c.fullN / cnt + c.pen(q)
                                if d < bestD { bestD = d; best = q }
                            }
                            // coherence: the neighbours' matches, shifted
                            for dy in -1...1 { for dx in -1...1 where !(dx == 0 && dy == 0) {
                                let xx = x + dx, yy = y + dy
                                guard xx >= 0, yy >= 0, xx < w, yy < h else { continue }
                                let nq = Int(match[yy * w + xx])
                                guard nq >= 0 else { continue }
                                let qx = nq % sw - dx, qy = nq / sw - dy
                                if qx >= 0, qy >= 0, qx < sw, qy < c.sh { tryQ(qy * sw + qx) }
                            } }
                            for k in 0..<cn { tryQ(Int(cd[k])) }
                            pk[fi] = Int32(best)
                        }
                    }
                }
            }
            for (fi, p) in front.enumerated() {
                let q = Int(picked[fi])
                if q >= 0 { c.T[p] = c.S[q]; match[p] = Int32(q); if let a = c.ink, let b = c.sink { a[p] = b[q] } }
                known[p] = true
            }
            remaining -= front.count
        }
        for k in 0..<f.targets.count {
            let q = match[Int(f.targets[k])]
            if q >= 0 { f.nnf[k] = q }
        }
        f.randomize(lv, rng: &rng)
    }
}
