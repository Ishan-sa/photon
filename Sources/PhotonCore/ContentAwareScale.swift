import CoreGraphics
import Foundation

/// Edit ▸ Content-Aware Scale: seam carving (Avidan & Shamir 2007). Narrowing removes the
/// connected paths of least detail one by one; widening repeats them. Seams are found at a work
/// size and the result is drawn at full size by resampling each row through the seam map, so
/// big pictures stay quick. A protect mask (a saved selection, or skin tones) keeps areas whole.
public enum ContentAwareScale {
    /// For each row, the source column of every output column (`targetWidth` of them).
    /// `protect` (0…1 per pixel) makes those pixels very expensive to remove.
    public static func seamMap(luma: [Float], width w: Int, height h: Int, targetWidth tw: Int, protect: [Float]? = nil) -> [[Int]] {
        guard tw != w, w > 1, h > 0 else { return Array(repeating: Array(0..<w), count: h) }
        if tw < w { return shrink(luma: luma, width: w, height: h, remove: w - tw, protect: protect) }
        // widening: duplicate the seams that narrowing would remove first, a half width at a time
        var map: [[Int]] = Array(repeating: Array(0..<w), count: h)
        var cur = luma, curProtect = protect, cw = w
        var remaining = tw - w
        while remaining > 0 {
            let k = min(remaining, max(1, cw / 2))
            let removed = seams(luma: cur, width: cw, height: h, count: k, protect: curProtect)
            var round: [[Int]] = []
            for y in 0..<h {
                var reps = [Int](repeating: 1, count: cw)
                for x in removed[y] { reps[x] += 1 }
                var row: [Int] = []
                row.reserveCapacity(cw + k)
                for x in 0..<cw { for _ in 0..<reps[x] { row.append(x) } }
                round.append(row)
            }
            // compose with what's already there; carry the picture along for the next round
            map = (0..<h).map { y in round[y].map { map[y][$0] } }
            cur = (0..<h).flatMap { y in round[y].map { cur[y * cw + $0] } }
            curProtect = curProtect.map { p in (0..<h).flatMap { y in round[y].map { p[y * cw + $0] } } }
            cw += k
            remaining -= k
        }
        return map
    }

    static func shrink(luma: [Float], width w: Int, height h: Int, remove: Int, protect: [Float]?) -> [[Int]] {
        let removed = seams(luma: luma, width: w, height: h, count: remove, protect: protect)
        return (0..<h).map { y in
            var gone = [Bool](repeating: false, count: w)
            for x in removed[y] { gone[x] = true }
            return (0..<w).filter { !gone[$0] }
        }
    }

    /// The `count` cheapest seams, removed one after another; per row, the original columns they took.
    static func seams(luma: [Float], width w: Int, height h: Int, count: Int, protect: [Float]?) -> [[Int]] {
        var cur = luma
        var prot = protect ?? []
        var cols: [[Int]] = (0..<h).map { _ in Array(0..<w) }
        var removed: [[Int]] = Array(repeating: [], count: h)
        var cw = w
        var cost = [Float](repeating: 0, count: w * h)
        var e = [Float](repeating: 0, count: w * h)
        for _ in 0..<min(count, w - 1) {
            energy(cur, cw, h, prot, into: &e)
            // cumulative minimum, top to bottom
            for x in 0..<cw { cost[x] = e[x] }
            for y in 1..<max(1, h) {
                let row = y * cw, up = (y - 1) * cw
                for x in 0..<cw {
                    var m = cost[up + x]
                    if x > 0 { m = min(m, cost[up + x - 1]) }
                    if x < cw - 1 { m = min(m, cost[up + x + 1]) }
                    cost[row + x] = e[row + x] + m
                }
            }
            // back-track from the cheapest bottom pixel (ties: the leftmost)
            var x = 0
            let last = (h - 1) * cw
            for i in 1..<cw where cost[last + i] < cost[last + x] { x = i }
            var seam = [Int](repeating: 0, count: h)
            seam[h - 1] = x
            for y in stride(from: h - 2, through: 0, by: -1) {
                let up = y * cw
                var bx = x
                if x > 0, cost[up + x - 1] < cost[up + bx] { bx = x - 1 }
                if x < cw - 1, cost[up + x + 1] < cost[up + bx] { bx = x + 1 }
                x = bx
                seam[y] = x
            }
            // take it out
            var next = [Float](repeating: 0, count: (cw - 1) * h)
            var nextP = prot.isEmpty ? [] : [Float](repeating: 0, count: (cw - 1) * h)
            for y in 0..<h {
                let s = seam[y]
                removed[y].append(cols[y][s])
                cols[y].remove(at: s)
                var o = y * (cw - 1)
                for xx in 0..<cw where xx != s {
                    next[o] = cur[y * cw + xx]
                    if !prot.isEmpty { nextP[o] = prot[y * cw + xx] }
                    o += 1
                }
            }
            cur = next; prot = nextP; cw -= 1
        }
        return removed
    }

    /// Gradient magnitude (|∂x| + |∂y|) plus a large cost on protected pixels.
    static func energy(_ l: [Float], _ w: Int, _ h: Int, _ protect: [Float], into e: inout [Float]) {
        l.withUnsafeBufferPointer { p in
            for y in 0..<h {
                let row = y * w
                let up = max(0, y - 1) * w, dn = min(h - 1, y + 1) * w
                for x in 0..<w {
                    let lx = p[row + max(0, x - 1)], rx = p[row + min(w - 1, x + 1)]
                    let uy = p[up + x], dy = p[dn + x]
                    var v = abs(rx - lx) + abs(dy - uy)
                    if !protect.isEmpty { v += protect[row + x] * 1000 }
                    e[row + x] = v
                }
            }
        }
    }

    /// Skin tones (YCbCr box rule, softened), 0…1 per pixel.
    public static func skinMask(_ img: CAImage) -> [Float] {
        var m = [Float](repeating: 0, count: img.count)
        for i in 0..<img.count {
            let r = img.rgb[i * 3] * 255, g = img.rgb[i * 3 + 1] * 255, b = img.rgb[i * 3 + 2] * 255
            let cb = 128 - 0.168736 * r - 0.331264 * g + 0.5 * b
            let cr = 128 + 0.5 * r - 0.418688 * g - 0.081312 * b
            if cb >= 77, cb <= 127, cr >= 133, cr <= 173, r > 60 { m[i] = 1 }
        }
        return CAMask.blur(m, width: img.width, height: img.height, radius: 2, passes: 1)
    }

    /// `img` scaled to `tw`×`th` by seam carving. Seams are found with the long edge at most
    /// `workEdge` px; `protect` is `img`-sized (0…1).
    public static func scale(_ img: CAImage, width tw: Int, height th: Int, protect: [Float]? = nil, workEdge: Int = 640) -> CAImage {
        let W = img.width, H = img.height
        guard tw >= 1, th >= 1, W > 1, H > 1 else { return img }
        if tw == W, th == H { return img }
        let k = min(1, Float(workEdge) / Float(max(W, H)))
        let lw = max(2, Int((Float(W) * k).rounded())), lh = max(2, Int((Float(H) * k).rounded()))
        let small = img.resized(lw, lh)
        var lum = small.luma
        // transparent pixels: cheap to remove, so a layer's empty margins go first
        for i in 0..<small.count { lum[i] *= small.alpha[i] }
        var prot: [Float]? = nil
        if let p = protect {
            let pi = CAImage(width: W, height: H, rgb: p.flatMap { [$0, $0, $0] }).resized(lw, lh)
            prot = (0..<(lw * lh)).map { pi.rgb[$0 * 3] }
        }
        let tlw = max(1, Int((Float(tw) * Float(lw) / Float(W)).rounded()))
        let tlh = max(1, Int((Float(th) * Float(lh) / Float(H)).rounded()))
        // seams across, then (on the result, transposed) seams down
        let mapX = seamMap(luma: lum, width: lw, height: lh, targetWidth: tlw, protect: prot)
        let lumX = (0..<lh).flatMap { y in mapX[y].map { lum[y * lw + $0] } }
        let protX = prot.map { p in (0..<lh).flatMap { y in mapX[y].map { p[y * lw + $0] } } }
        let lumT = transpose(lumX, tlw, lh)
        let mapY = seamMap(luma: lumT, width: lh, height: tlw, targetWidth: tlh, protect: protX.map { transpose($0, tlw, lh) })

        // full size: rows through mapX, then columns through mapY
        func lookup(_ map: [[Int]], _ line: Float, _ u: Float) -> Float {
            let l0 = max(0, min(map.count - 1, Int(line.rounded(.down)))), l1 = min(map.count - 1, l0 + 1)
            let tl = max(0, min(1, line - Float(l0)))
            func along(_ row: [Int]) -> Float {
                let uu = max(0, min(Float(row.count - 1), u))
                let a = Int(uu.rounded(.down)), b = min(row.count - 1, a + 1), t = uu - Float(a)
                return Float(row[a]) * (1 - t) + Float(row[b]) * t
            }
            return along(map[l0]) * (1 - tl) + along(map[l1]) * tl
        }
        var stage = CAImage(width: tw, height: H)
        if let k = img.ink { stage.ink = CAInk(count: stage.count, space: k.space) }
        let sxL = Float(lw) / Float(W), syL = Float(lh) / Float(H)
        for Y in 0..<H {
            let line = (Float(Y) + 0.5) * syL - 0.5
            for X in 0..<tw {
                let u = (Float(X) + 0.5) * Float(tlw) / Float(tw) - 0.5
                let xl = lookup(mapX, line, u)
                let s = img.sample((xl + 0.5) / sxL - 0.5, Float(Y))
                let i = Y * tw + X
                stage.rgb[i * 3] = s.0; stage.rgb[i * 3 + 1] = s.1; stage.rgb[i * 3 + 2] = s.2; stage.alpha[i] = s.3
                if let k = img.ink { stage.ink![i] = img.sampleInk(k, (xl + 0.5) / sxL - 0.5, Float(Y)) }
            }
        }
        var out = CAImage(width: tw, height: th)
        if let k = img.ink { out.ink = CAInk(count: out.count, space: k.space) }
        let numbers = stage.ink
        for X in 0..<tw {
            let line = (Float(X) + 0.5) * Float(tlw) / Float(tw) - 0.5
            for Y in 0..<th {
                let v = (Float(Y) + 0.5) * Float(tlh) / Float(th) - 0.5
                let yl = lookup(mapY, line, v)
                let s = stage.sample(Float(X), (yl + 0.5) / syL - 0.5)
                let i = Y * tw + X
                out.rgb[i * 3] = s.0; out.rgb[i * 3 + 1] = s.1; out.rgb[i * 3 + 2] = s.2; out.alpha[i] = s.3
                if let numbers { out.ink![i] = stage.sampleInk(numbers, Float(X), (yl + 0.5) / syL - 0.5) }
            }
        }
        return out
    }

    static func transpose(_ a: [Float], _ w: Int, _ h: Int) -> [Float] {
        var out = [Float](repeating: 0, count: w * h)
        for y in 0..<h { for x in 0..<w { out[x * h + y] = a[y * w + x] } }
        return out
    }
}
