import Foundation

// Save for Web's colour tables (GIF, PNG-8) and the dithers that map pixels onto them.
//
// Adobe describes the reduction algorithms but doesn't publish them, so these follow the
// descriptions:
//   Perceptual  — a custom table giving priority to colours the eye is more sensitive to: median
//                 cut in CIE Lab, the box with the most perceptual error (count-damped) split first.
//   Selective   — like Perceptual but favouring broad areas of colour and keeping web colours:
//                 median cut in Lab weighted by pixel count, then entries within a step of a web
//                 colour become it. Photoshop's default.
//   Adaptive    — sampled from the predominant spectrum: median cut in RGB, the most-used wide
//                 box split first.
//   Restrictive — the 216-colour web palette (the colours used).
//   Black - White, Grayscale (the Colors field's number of greys), Mac OS and Windows (the
//   system palettes).
// When the image has no more colours than the table holds, its own colours are the table.
// Dithers: Diffusion is Floyd–Steinberg error diffusion scaled by the amount, Pattern an 8×8
// ordered (Bayer) pattern, Noise a random pattern; transparency dithers the same way on alpha.

public struct PaletteColor: Equatable, Hashable, Sendable {
    public var r, g, b: UInt8
    public init(_ r: UInt8, _ g: UInt8, _ b: UInt8) { self.r = r; self.g = g; self.b = b }
    public var hex: String { String(format: "%02X%02X%02X", r, g, b) }
    var key: UInt32 { UInt32(r) << 16 | UInt32(g) << 8 | UInt32(b) }
}

/// Matted pixels ready for a colour table: rgb (3 bytes a pixel) and which pixels are opaque.
struct WebPixels {
    var width: Int, height: Int
    var rgb: [UInt8]
    var opaque: [Bool]
}

enum WebPalette {
    // MARK: Fixed palettes

    static let webLevels: [UInt8] = [0, 51, 102, 153, 204, 255]

    /// The 216 web-safe colours.
    static let web216: [PaletteColor] = webLevels.flatMap { r in webLevels.flatMap { g in webLevels.map { b in PaletteColor(r, g, b) } } }

    /// The Mac OS 8-bit system palette: the 6×6×6 cube from white down, then ten-step ramps of red,
    /// green, blue and grey, then black.
    static let macOS: [PaletteColor] = {
        let down = webLevels.reversed()
        var p: [PaletteColor] = down.flatMap { r in down.flatMap { g in down.map { b in PaletteColor(r, g, b) } } }
        p.removeLast()          // black goes at the end
        let ramp: [UInt8] = [0xEE, 0xDD, 0xBB, 0xAA, 0x88, 0x77, 0x55, 0x44, 0x22, 0x11]
        p += ramp.map { PaletteColor($0, 0, 0) } + ramp.map { PaletteColor(0, $0, 0) } + ramp.map { PaletteColor(0, 0, $0) } + ramp.map { PaletteColor($0, $0, $0) }
        p.append(PaletteColor(0, 0, 0))
        return p
    }()

    /// The Windows system palette: its 20 static colours and the 6×6×6 cube.
    static let windows: [PaletteColor] = {
        let first: [PaletteColor] = [(0, 0, 0), (128, 0, 0), (0, 128, 0), (128, 128, 0), (0, 0, 128), (128, 0, 128), (0, 128, 128),
                                     (192, 192, 192), (192, 220, 192), (166, 202, 240)].map { PaletteColor($0.0, $0.1, $0.2) }
        let last: [PaletteColor] = [(255, 251, 240), (160, 160, 164), (128, 128, 128), (255, 0, 0), (0, 255, 0), (255, 255, 0),
                                    (0, 0, 255), (255, 0, 255), (0, 255, 255), (255, 255, 255)].map { PaletteColor($0.0, $0.1, $0.2) }
        var seen = Set((first + last).map(\.key))
        let cube = web216.filter { seen.insert($0.key).inserted }
        return first + cube + last
    }()

    static func grays(_ n: Int) -> [PaletteColor] {
        let n = max(2, min(256, n))
        return (0..<n).map { i in let v = UInt8((Double(i) * 255 / Double(n - 1)).rounded()); return PaletteColor(v, v, v) }
    }

    static func nearestWeb(_ v: UInt8) -> UInt8 { UInt8((Double(v) / 51).rounded() * 51) }

    // MARK: Building a table

    /// The table for `px` with at most `count` colours.
    static func build(_ px: WebPixels, reduction: WebReduction, count: Int) -> [PaletteColor] {
        let n = max(1, min(256, count))
        switch reduction {
        case .restrictive: return web216
        case .blackWhite: return [PaletteColor(0, 0, 0), PaletteColor(255, 255, 255)]
        case .grayscale: return grays(n)
        case .macOS: return macOS
        case .windows: return windows
        case .perceptual, .selective, .adaptive: break
        }
        // few enough colours: they're the table
        var exact: [UInt32: Int] = [:]
        var tooMany = false
        for i in 0..<(px.width * px.height) where px.opaque[i] {
            let k = UInt32(px.rgb[i * 3]) << 16 | UInt32(px.rgb[i * 3 + 1]) << 8 | UInt32(px.rgb[i * 3 + 2])
            exact[k, default: 0] += 1
            if exact.count > n { tooMany = true; break }
        }
        if !tooMany {
            return exact.sorted { $0.value > $1.value }.map { PaletteColor(UInt8($0.key >> 16), UInt8(($0.key >> 8) & 0xFF), UInt8($0.key & 0xFF)) }
        }
        var table = medianCut(px, reduction: reduction, count: n)
        if reduction == .selective {
            // keep web colours: an entry within a step of one becomes it
            table = table.map { c in
                let w = PaletteColor(nearestWeb(c.r), nearestWeb(c.g), nearestWeb(c.b))
                return max(abs(Int(w.r) - Int(c.r)), abs(Int(w.g) - Int(c.g)), abs(Int(w.b) - Int(c.b))) <= 6 ? w : c
            }
            var seen = Set<UInt32>()
            table = table.filter { seen.insert($0.key).inserted }
        }
        return table
    }

    /// Web Snap: entries within `percent` of half a web step of a web colour become it.
    static func webSnap(_ table: [PaletteColor], percent: Int) -> [PaletteColor] {
        guard percent > 0 else { return table }
        let tol = Double(percent) / 100 * 25.5
        var seen = Set<UInt32>()
        return table.map { c in
            let w = PaletteColor(nearestWeb(c.r), nearestWeb(c.g), nearestWeb(c.b))
            let d = max(abs(Double(w.r) - Double(c.r)), abs(Double(w.g) - Double(c.g)), abs(Double(w.b) - Double(c.b)))
            return d <= tol ? w : c
        }.filter { seen.insert($0.key).inserted }
    }

    // MARK: Median cut

    private struct Entry {
        var r, g, b: Float          // mean colour of the bucket, 0…255
        var w: Float                // pixels
        var p: (Float, Float, Float) // the coordinates the cut works in (RGB or Lab)
    }

    /// 5-5-5 bucket histogram (means kept), then median cut.
    private static func medianCut(_ px: WebPixels, reduction: WebReduction, count n: Int) -> [PaletteColor] {
        let total = px.width * px.height
        let step = max(1, total / 4_000_000)
        var cnt = [Int](repeating: 0, count: 32768)
        var sr = [Int](repeating: 0, count: 32768), sg = sr, sb = sr
        var i = 0
        while i < total {
            if px.opaque[i] {
                let r = Int(px.rgb[i * 3]), g = Int(px.rgb[i * 3 + 1]), b = Int(px.rgb[i * 3 + 2])
                let k = (r >> 3) << 10 | (g >> 3) << 5 | (b >> 3)
                cnt[k] += 1; sr[k] += r; sg[k] += g; sb[k] += b
            }
            i += step
        }
        let lab = reduction != .adaptive
        var entries: [Entry] = []
        for k in 0..<32768 where cnt[k] > 0 {
            let c = Float(cnt[k])
            let r = Float(sr[k]) / c, g = Float(sg[k]) / c, b = Float(sb[k]) / c
            entries.append(Entry(r: r, g: g, b: b, w: c, p: lab ? Self.lab(r, g, b) : (r, g, b)))
        }
        guard !entries.isEmpty else { return [PaletteColor(0, 0, 0)] }

        struct Box { var lo: Int, hi: Int, priority: Float }
        func stats(_ lo: Int, _ hi: Int) -> (priority: Float, axis: Int) {
            var w: Float = 0, m = (Float(0), Float(0), Float(0))
            var mn = (Float.infinity, Float.infinity, Float.infinity), mx = (-Float.infinity, -Float.infinity, -Float.infinity)
            for e in entries[lo..<hi] {
                w += e.w; m.0 += e.p.0 * e.w; m.1 += e.p.1 * e.w; m.2 += e.p.2 * e.w
                mn = (min(mn.0, e.p.0), min(mn.1, e.p.1), min(mn.2, e.p.2)); mx = (max(mx.0, e.p.0), max(mx.1, e.p.1), max(mx.2, e.p.2))
            }
            m = (m.0 / w, m.1 / w, m.2 / w)
            var v = (Float(0), Float(0), Float(0))
            for e in entries[lo..<hi] {
                let ww: Float = reduction == .perceptual ? e.w.squareRoot() : e.w
                v.0 += ww * (e.p.0 - m.0) * (e.p.0 - m.0); v.1 += ww * (e.p.1 - m.1) * (e.p.1 - m.1); v.2 += ww * (e.p.2 - m.2) * (e.p.2 - m.2)
            }
            if reduction == .adaptive {
                let ranges = (mx.0 - mn.0, mx.1 - mn.1, mx.2 - mn.2)
                let axis = ranges.0 >= ranges.1 && ranges.0 >= ranges.2 ? 0 : (ranges.1 >= ranges.2 ? 1 : 2)
                return (max(ranges.0, ranges.1, ranges.2) * w, axis)
            }
            let axis = v.0 >= v.1 && v.0 >= v.2 ? 0 : (v.1 >= v.2 ? 1 : 2)
            return (v.0 + v.1 + v.2, axis)
        }
        var boxes = [Box(lo: 0, hi: entries.count, priority: stats(0, entries.count).priority)]
        while boxes.count < n {
            guard let bi = boxes.indices.filter({ boxes[$0].hi - boxes[$0].lo > 1 }).max(by: { boxes[$0].priority < boxes[$1].priority }),
                  boxes[bi].priority > 0 else { break }
            let b = boxes[bi]
            let axis = stats(b.lo, b.hi).axis
            entries[b.lo..<b.hi].sort { a, c in
                switch axis { case 0: a.p.0 < c.p.0; case 1: a.p.1 < c.p.1; default: a.p.2 < c.p.2 }
            }
            let half = entries[b.lo..<b.hi].reduce(Float(0)) { $0 + $1.w } / 2
            var acc: Float = 0, cut = b.lo + 1
            for j in b.lo..<(b.hi - 1) {
                acc += entries[j].w
                cut = j + 1
                if acc >= half { break }
            }
            boxes[bi] = Box(lo: b.lo, hi: cut, priority: stats(b.lo, cut).priority)
            boxes.append(Box(lo: cut, hi: b.hi, priority: stats(cut, b.hi).priority))
        }
        var out: [PaletteColor] = []
        var seen = Set<UInt32>()
        for b in boxes.sorted(by: { a, c in entries[a.lo..<a.hi].reduce(0) { $0 + $1.w } > entries[c.lo..<c.hi].reduce(0) { $0 + $1.w } }) {
            var w: Float = 0, r: Float = 0, g: Float = 0, bl: Float = 0
            for e in entries[b.lo..<b.hi] { w += e.w; r += e.r * e.w; g += e.g * e.w; bl += e.b * e.w }
            let c = PaletteColor(UInt8(min(255, max(0, (r / w).rounded()))), UInt8(min(255, max(0, (g / w).rounded()))),
                                 UInt8(min(255, max(0, (bl / w).rounded()))))
            if seen.insert(c.key).inserted { out.append(c) }
        }
        return out
    }

    private static let linear: [Float] = (0..<256).map { i in
        let c = Float(i) / 255
        return c <= 0.04045 ? c / 12.92 : powf((c + 0.055) / 1.055, 2.4)
    }

    /// sRGB (0…255) → CIE Lab (D65).
    static func lab(_ r: Float, _ g: Float, _ b: Float) -> (Float, Float, Float) {
        func lin(_ v: Float) -> Float { let i = Int(max(0, min(255, v.rounded()))); return linear[i] }
        let R = lin(r), G = lin(g), B = lin(b)
        let x = (0.4124 * R + 0.3576 * G + 0.1805 * B) / 0.95047
        let y = 0.2126 * R + 0.7152 * G + 0.0722 * B
        let z = (0.0193 * R + 0.1192 * G + 0.9505 * B) / 1.08883
        func f(_ t: Float) -> Float { t > 0.008856 ? cbrtf(t) : 7.787 * t + 16 / 116 }
        return (116 * f(y) - 16, 500 * (f(x) - f(y)), 200 * (f(y) - f(z)))
    }

    // MARK: Mapping

    /// The 8×8 ordered-dither matrix (0…63).
    static let bayer: [Int] = {
        var m = [0]
        var n = 1
        while n < 8 {
            var next = [Int](repeating: 0, count: 4 * n * n)
            for y in 0..<n { for x in 0..<n {
                let v = m[y * n + x] * 4
                next[y * 2 * n + x] = v; next[y * 2 * n + x + n] = v + 2
                next[(y + n) * 2 * n + x] = v + 3; next[(y + n) * 2 * n + x + n] = v + 1
            } }
            m = next; n *= 2
        }
        return m
    }()

    /// A repeatable pseudo-random number in [-0.5, 0.5) for a pixel and channel.
    static func noise(_ x: Int, _ y: Int, _ c: Int) -> Float {
        var h = UInt32(truncatingIfNeeded: x &* 73_856_093 ^ y &* 19_349_663 ^ c &* 83_492_791)
        h ^= h >> 13; h = h &* 0x5bd1e995; h ^= h >> 15
        return Float(h & 0xFFFF) / 65536 - 0.5
    }

    /// Finds the nearest table entry (weighted RGB distance), cached on 6 bits a channel.
    final class Nearest {
        let table: [PaletteColor]
        private var exact: [UInt32: UInt8] = [:]
        private var cache = [UInt16](repeating: 0xFFFF, count: 1 << 18)
        init(_ table: [PaletteColor]) {
            self.table = table
            for (i, c) in table.enumerated() where exact[c.key] == nil { exact[c.key] = UInt8(i) }
        }
        func callAsFunction(_ r: Int, _ g: Int, _ b: Int) -> UInt8 {
            if let e = exact[UInt32(r) << 16 | UInt32(g) << 8 | UInt32(b)] { return e }
            let k = (r >> 2) << 12 | (g >> 2) << 6 | (b >> 2)
            if cache[k] != 0xFFFF { return UInt8(cache[k]) }
            let v = search(r, g, b)
            cache[k] = UInt16(v)
            return v
        }
        func search(_ r: Int, _ g: Int, _ b: Int) -> UInt8 {
            var best = 0, bd = Int.max
            for (i, c) in table.enumerated() {
                let dr = Int(c.r) - r, dg = Int(c.g) - g, db = Int(c.b) - b
                let d = 3 * dr * dr + 4 * dg * dg + 2 * db * db
                if d < bd { bd = d; best = i; if d == 0 { break } }
            }
            return UInt8(best)
        }
    }

    /// Each pixel's table index (transparent pixels get 0; the caller replaces them).
    static func map(_ px: WebPixels, table: [PaletteColor], dither: WebDither, amount: Int) -> [UInt8] {
        let w = px.width, h = px.height
        var out = [UInt8](repeating: 0, count: w * h)
        guard !table.isEmpty else { return out }
        let near = Nearest(table)
        let amt = Float(max(0, min(100, amount))) / 100
        let spread = max(16, min(96, 255 / Float(cbrt(Double(max(2, table.count))))))
        func clamp(_ v: Float) -> Int { Int(max(0, min(255, v.rounded()))) }
        switch dither {
        case .none:
            for i in 0..<(w * h) where px.opaque[i] { out[i] = near(Int(px.rgb[i * 3]), Int(px.rgb[i * 3 + 1]), Int(px.rgb[i * 3 + 2])) }
        case .pattern, .noise:
            for y in 0..<h { for x in 0..<w {
                let i = y * w + x
                guard px.opaque[i] else { continue }
                let k = spread * amt
                let o: (Float, Float, Float) = dither == .pattern
                    ? { let t = ((Float(bayer[(y & 7) * 8 + (x & 7)]) + 0.5) / 64 - 0.5) * k; return (t, t, t) }()
                    : (noise(x, y, 0) * k, noise(x, y, 1) * k, noise(x, y, 2) * k)
                out[i] = near(clamp(Float(px.rgb[i * 3]) + o.0), clamp(Float(px.rgb[i * 3 + 1]) + o.1), clamp(Float(px.rgb[i * 3 + 2]) + o.2))
            } }
        case .diffusion:
            var cur = [Float](repeating: 0, count: (w + 2) * 3), next = cur
            for y in 0..<h {
                for x in 0..<w {
                    let i = y * w + x
                    guard px.opaque[i] else { continue }
                    let e = (x + 1) * 3
                    let v = (Float(px.rgb[i * 3]) + cur[e], Float(px.rgb[i * 3 + 1]) + cur[e + 1], Float(px.rgb[i * 3 + 2]) + cur[e + 2])
                    let k = near(clamp(v.0), clamp(v.1), clamp(v.2))
                    out[i] = k
                    let c = table[Int(k)]
                    let err = ((v.0 - Float(c.r)) * amt, (v.1 - Float(c.g)) * amt, (v.2 - Float(c.b)) * amt)
                    for ch in 0..<3 {
                        let q = max(-128, min(128, ch == 0 ? err.0 : ch == 1 ? err.1 : err.2))
                        cur[e + 3 + ch] += q * 7 / 16
                        next[e - 3 + ch] += q * 3 / 16
                        next[e + ch] += q * 5 / 16
                        next[e + 3 + ch] += q / 16
                    }
                }
                cur = next
                next = [Float](repeating: 0, count: (w + 2) * 3)
            }
        }
        return out
    }

    /// Which pixels stay opaque, from alpha (0…255): over half opaque without a transparency
    /// dither, otherwise dithered by `amount`.
    static func opaque(alpha: [UInt8], width w: Int, height h: Int, dither: WebDither, amount: Int) -> [Bool] {
        var out = [Bool](repeating: false, count: w * h)
        let amt = Float(max(0, min(100, amount))) / 100
        switch dither {
        case .none:
            for i in 0..<(w * h) { out[i] = alpha[i] >= 128 }
        case .pattern, .noise:
            for y in 0..<h { for x in 0..<w {
                let i = y * w + x
                let t = dither == .pattern ? (Float(bayer[(y & 7) * 8 + (x & 7)]) + 0.5) / 64 - 0.5 : noise(x, y, 3)
                out[i] = Float(alpha[i]) >= 127.5 + t * 255 * amt
            } }
        case .diffusion:
            var cur = [Float](repeating: 0, count: w + 2), next = cur
            for y in 0..<h {
                for x in 0..<w {
                    let i = y * w + x
                    let v = Float(alpha[i]) + cur[x + 1]
                    let on = v >= 127.5
                    out[i] = on
                    let err = (v - (on ? 255 : 0)) * amt
                    cur[x + 2] += err * 7 / 16; next[x] += err * 3 / 16; next[x + 1] += err * 5 / 16; next[x + 2] += err / 16
                }
                cur = next
                next = [Float](repeating: 0, count: w + 2)
            }
        }
        return out
    }
}
