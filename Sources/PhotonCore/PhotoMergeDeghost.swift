import Accelerate
import CoreImage
import Foundation

/// Deghosting for the HDR merge. The reference (the middle exposure) is the moment the merge shows.
/// Every other photo is asked whether it holds what the reference says it should, and is left out of
/// the blend only where it doesn't; the photos that agree still count there.
///
/// What a photo should hold is a range, not a value. It allows for:
/// - clipping: where the reference is burnt out it only says “at least this bright”, also where the
///   burnt out detail is finer than a pixel here;
/// - noise and rounding, which count for more the darker it is;
/// - edges: the darkest and brightest reference pixels within 2 px, so a frame that's a fraction of a
///   pixel off, or a busy texture, isn't movement;
/// - the camera's own tone curve: JPEGs of different exposures disagree a little at each brightness
///   everywhere, and what they disagree by typically isn't movement either.
///
/// Where the reference is burnt out, a photo is also held against the next one towards the reference,
/// so two darker frames that show different things there don't mix.
enum HDRDeghost {
    /// How far off (EV) counts as movement: Low, Medium, High.
    static func threshold(_ a: HDRMergeOptions.Deghost) -> Float { a == .low ? 0.7 : a == .medium ? 0.45 : 0.3 }

    /// The photos others are held against: all but the darkest and the brightest.
    static func bases(order: [Int], ref: Int) -> [Int] { order.filter { $0 == ref || ($0 != order.first && $0 != order.last) } }

    /// Per photo, where to leave it out (0…1), at the size of `px`. Photos that agree everywhere aren't
    /// listed. `burnt`: for each of the `bases`, how much of each pixel is burnt out at full size.
    static func masks(_ px: [MergePixels], burnt: [Int: [Float]], _ frames: [HDRMerge.Frame], order: [Int], ref: Int, amount: HDRMergeOptions.Deghost) -> [Int: [Float]] {
        let w = px[ref].w, h = px[ref].h, n = w * h, unit = Float(max(w, h)) / 1024
        let refRank = order.firstIndex(of: ref)!
        let photos = px.indices.map { Photo(px[$0], gain: Float(frames[$0].gain), raw: frames[$0].source.isRAW, clip: frames[$0].clip, burnt: burnt[$0]) }
        var out: [Int: [Float]] = [:]
        // outwards from the reference, so the neighbour's own ghosts are known
        for rank in order.indices.sorted(by: { abs($0 - refRank) < abs($1 - refRank) }) where rank != refRank {
            let i = order[rank], near = order[rank < refRank ? rank + 1 : rank - 1]
            var off = difference(photos[i], from: photos[ref], w, h)
            // where both say how bright it is, so agreeing means something
            let known = (0..<n).map { photos[ref].tells[$0] && photos[i].tells[$0] }
            if near != ref {
                let second = difference(photos[i], from: photos[near], w, h), gone = out[near]
                // only where the reference is burnt out or black, and the neighbour shows the reference's moment
                for k in 0..<n where !photos[ref].tells[k] && photos[near].tells[k] && (gone?[k] ?? 0) == 0 { off[k] = max(off[k], second[k]) }
            }
            if let m = region(off, known, w, h, threshold: threshold(amount), unit: unit, grow: (amount == .high ? 6 : amount == .medium ? 4 : 3) * unit) { out[i] = m }
        }
        return out
    }

    /// One photo's channels, lightly blurred, in its own units.
    private struct Photo {
        var c: [[Float]]
        let gain: Float
        /// Where each channel burns out.
        let clip: [Float]
        let covered: [Bool]
        /// Whether its value says how bright the scene is there (neither burnt out nor lost in noise).
        let tells: [Bool]
        /// The brightest channel against its clipping level; all of it where some of the pixel is burnt out.
        let peak: [Float]

        init(_ p: MergePixels, gain: Float, raw: Bool, clip: Float, burnt: [Float]?) {
            let n = p.w * p.h
            self.gain = gain
            covered = (0..<n).map { p.px[$0 * 4 + 3] > 0.99 }
            var c: [[Float]] = [], clips: [Float] = []
            for ch in 0..<3 {
                let v = (0..<n).map { max(0, p.px[$0 * 4 + ch]) }
                // a RAW's channels burn out at different levels once white-balanced
                if raw {
                    let s = stride(from: 0, to: n, by: 3).map { v[$0] }.sorted()
                    clips.append(min(clip, max(1e-4, s[Int(Double(s.count - 1) * 0.9995)])))
                } else { clips.append(clip) }
                c.append(CAMask.blur(v, width: p.w, height: p.h, radius: 1, passes: 1))
            }
            self.c = c
            self.clip = clips
            let peak = (0..<n).map { k in (burnt?[k] ?? 0) > 0.03 ? 1 : max(c[0][k] / clips[0], c[1][k] / clips[1], c[2][k] / clips[2]) }
            tells = peak.map { $0 < HDRDeghost.burnt && $0 > 0.01 }
            self.peak = peak
        }
    }

    /// From this share of the clipping level on, a pixel only says “at least”.
    static let burnt: Float = 0.8
    /// Noise and 8-bit rounding in the shadows, as a share of white.
    static let floor: Float = 0.004

    /// By how many EV each pixel of `a` is outside what `b` says it should be (0: inside).
    private static func difference(_ a: Photo, from b: Photo, _ w: Int, _ h: Int) -> [Float] {
        let n = w * h, s = b.gain / a.gain                       // b's units → a's
        var out = [Float](repeating: 0, count: n)
        // near a burnt out pixel the rest of the 5 × 5 is only “at least” too
        let peak = extreme(b.peak, w, h, radius: 2, greatest: true)
        for ch in 0..<3 {
            let va = a.c[ch], vb = b.c[ch], top = a.clip[ch]
            let lo = extreme(vb, w, h, radius: 2, greatest: false), hi = extreme(vb, w, h, radius: 2, greatest: true)
            let noise = floor * (1 + s) * (ch == 1 ? 1 : 1.5)
            let usual = curve(va, vb, s, noise, top: top) { a.covered[$0] && b.covered[$0] && peak[$0] < burnt }
            let clipB = b.clip[ch], darker = a.gain > b.gain
            // (pointers: this runs for every pixel, channel and pair of photos)
            va.withUnsafeBufferPointer { va in vb.withUnsafeBufferPointer { vb in lo.withUnsafeBufferPointer { lo in hi.withUnsafeBufferPointer { hi in
                peak.withUnsafeBufferPointer { peak in a.covered.withUnsafeBufferPointer { ca in b.covered.withUnsafeBufferPointer { cb in out.withUnsafeMutableBufferPointer { out in
                    for k in 0..<n where ca[k] && cb[k] {
                        let f = va[k] * exp2(-usual(log2(vb[k] * s + noise)))
                        // near white a JPEG's levels say little: burnt out is “at least 0.8”, whatever it reads
                        let low = min(min(lo[k], burnt * clipB) * s, burnt * top), high = peak[k] >= burnt ? Float.infinity : hi[k] * s
                        // a darker photo's shadows are rounding and noise, and hardly count in the blend
                        if darker, max(f, low) < 0.02 * top { continue }
                        let d: Float = f > high ? log2((f + noise) / (high + noise)) : f < low ? log2((low + noise) / (f + noise)) : 0
                        if d > out[k] { out[k] = d }
                    }
                } } } }
            } } } }
        }
        return out
    }

    /// The typical difference (EV) at each brightness, from the medians of 2/3-stop steps.
    private static func curve(_ a: [Float], _ b: [Float], _ s: Float, _ noise: Float, top: Float, _ use: (Int) -> Bool) -> (Float) -> Float {
        let start: Float = -10, step: Float = 2.0 / 3, bins = 18
        var d = [[Float]](repeating: [], count: bins)
        for k in stride(from: 0, to: a.count, by: 3) where use(k) && a[k] < burnt * top && b[k] * s < burnt * top {
            let x = log2(b[k] * s + noise), i = Int((x - start) / step)
            if i >= 0, i < bins { d[i].append(log2((a[k] + noise) / (b[k] * s + noise))) }
        }
        // a step with few pixels goes by its neighbours; none is trusted beyond half a stop
        var m: [Float?] = d.map { v in v.count < 150 ? nil : min(0.5, max(-0.5, v.sorted()[v.count / 2])) }
        guard m.contains(where: { $0 != nil }) else { return { _ in 0 } }
        for i in 0..<bins where m[i] == nil {
            m[i] = (1..<bins).lazy.compactMap { r in (i - r >= 0 && d[i - r].count >= 150 ? m[i - r] : nil) ?? (i + r < bins && d[i + r].count >= 150 ? m[i + r] : nil) }.first
        }
        let v = m.map { $0 ?? 0 }
        return { x in
            let t = min(Float(bins - 1), max(0, (x - start) / step - 0.5)), i = min(bins - 2, Int(t))
            return v[i] + (v[i + 1] - v[i]) * (t - Float(i))
        }
    }

    /// The least or greatest value within `radius` pixels (a square).
    private static func extreme(_ v: [Float], _ w: Int, _ h: Int, radius r: Int, greatest: Bool) -> [Float] {
        var out = v
        v.withUnsafeBufferPointer { p in out.withUnsafeMutableBufferPointer { q in
            var src = vImage_Buffer(data: UnsafeMutableRawPointer(mutating: p.baseAddress!), height: vImagePixelCount(h), width: vImagePixelCount(w), rowBytes: w * 4)
            var dst = vImage_Buffer(data: q.baseAddress!, height: vImagePixelCount(h), width: vImagePixelCount(w), rowBytes: w * 4)
            let k = vImagePixelCount(2 * r + 1), f = vImage_Flags(kvImageNoFlags)
            _ = greatest ? vImageMax_PlanarF(&src, &dst, nil, 0, 0, k, k, f) : vImageMin_PlanarF(&src, &dst, nil, 0, 0, k, k, f)
        } }
        return out
    }

    /// The moving things' whole shapes from the pixels that are clearly off: out from those through
    /// everything half as far off that touches them (a soft or faint rim), gaps closed, then grown so
    /// that the soft edge of the mask lies where the photos agree. nil when nothing moved.
    private static func region(_ off: [Float], _ known: [Bool], _ w: Int, _ h: Int, threshold t: Float, unit: Float, grow: Float) -> [Float]? {
        // most of the 3 × 3 around it (noise and JPEG blocks don't)
        let votes = CAMask.blur(off.map { $0 > t ? 1 : 0 }, width: w, height: h, radius: 1, passes: 1)
        var seed = votes.map { $0 > 0.55 }
        // specks go: too few pixels together, among others that agree. (In something that's burnt out all
        // round, a few dark pixels are all there is to tell that it's another thing: they count when
        // they're well off.)
        let least = max(24, Int(Float(w * h) * 0.0001)), around = Int((5 * unit).rounded(.up))
        func alone(_ m: [Int]) -> Bool {
            let xs = m.map { $0 % w }, ys = m.map { $0 / w }
            var agree = 0, all = 0
            for y in max(0, ys.min()! - around)...min(h - 1, ys.max()! + around) {
                for x in max(0, xs.min()! - around)...min(w - 1, xs.max()! + around) { all += 1; if known[y * w + x] && off[y * w + x] < t / 2 { agree += 1 } }
            }
            return Double(agree) < 0.15 * Double(all)
        }
        var seen = [Bool](repeating: false, count: w * h)
        for s in seed.indices where seed[s] && !seen[s] {
            let m = flood([s], w, h, &seen) { seed[$0] }
            if m.count < least, m.count < 6 || m.reduce(0, { $0 + off[$1] }) < 1.5 * t * Float(m.count) || !alone(m) { for k in m { seed[k] = false } }
        }
        guard seed.contains(true) else { return nil }
        let reach = CAMask.dilate(seed, width: w, height: h, radius: 16 * unit)
        var mask = [Bool](repeating: false, count: w * h)
        _ = flood(seed.indices.filter { seed[$0] }, w, h, &mask) { reach[$0] && off[$0] > t / 2 }
        let feather = max(1, Int((2 * unit).rounded()))
        mask = CAMask.dilate(mask, width: w, height: h, radius: 6 * unit)
        mask = CAMask.erode(mask, width: w, height: h, radius: 6 * unit)
        // three passes of blur reach 3 × feather: that much more, so it's whole over the grown shape
        mask = CAMask.dilate(mask, width: w, height: h, radius: grow + Float(3 * feather))
        return CAMask.blur(mask.map { $0 ? 1 : 0 }, width: w, height: h, radius: feather).map { min(1, $0 * 1.02) }
    }

    /// Everything reached from `from` through pixels that `pass` (marked in `seen`).
    private static func flood(_ from: [Int], _ w: Int, _ h: Int, _ seen: inout [Bool], _ pass: (Int) -> Bool) -> [Int] {
        var stack = from.filter { !seen[$0] }, out: [Int] = []
        for s in stack { seen[s] = true }
        while let p = stack.popLast() {
            out.append(p)
            let x = p % w, y = p / w
            for dy in -1...1 { for dx in -1...1 where dx != 0 || dy != 0 {
                let X = x + dx, Y = y + dy
                guard X >= 0, Y >= 0, X < w, Y < h, !seen[Y * w + X], pass(Y * w + X) else { continue }
                seen[Y * w + X] = true
                stack.append(Y * w + X)
            } }
        }
        return out
    }
}
