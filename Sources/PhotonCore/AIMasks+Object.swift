import CoreImage
import Foundation

// Select Object: the main object inside the user's box. The box (plus a margin) is cut out and
// enlarged so the object fills Vision's view, the foreground instance mask is run on that crop, and
// the instances that sit mostly inside the box are kept. If Vision finds nothing there, a colour
// model (inside the box vs the ring around it) fills the box, refined to follow the photo's edges.
extension AIMasks {
    static let objectEdge: CGFloat = 1024

    static func objectMask(_ base: CIImage, box: CGRect) -> ObjectPiece? {
        let ext = base.extent
        let unit = CGRect(x: 0, y: 0, width: 1, height: 1)
        let b = box.standardized.intersection(unit)
        guard !b.isNull, b.width * ext.width >= 4, b.height * ext.height >= 4 else { return nil }
        // margin: 15% of the box's long side (in pixels), at least 1% of the photo
        let mPx = max(max(b.width * ext.width, b.height * ext.height) * 0.15, max(ext.width, ext.height) * 0.01)
        let crop = b.insetBy(dx: -mPx / ext.width, dy: -mPx / ext.height).intersection(unit)
        let cr = CGRect(x: ext.minX + crop.minX * ext.width, y: ext.minY + (1 - crop.maxY) * ext.height,
                        width: crop.width * ext.width, height: crop.height * ext.height)
        // analysis size: the crop's long edge at objectEdge (small boxes are enlarged, up to 4×)
        let s = min(objectEdge / max(cr.width, cr.height), 4)
        let w = max(8, Int((cr.width * s).rounded())), h = max(8, Int((cr.height * s).rounded()))
        guard let img = MaskRGB(base.cropped(to: cr), w: w, h: h) else { return nil }

        // the box in crop pixels (top-left origin)
        let bx0 = Int(((b.minX - crop.minX) / crop.width * CGFloat(w)).rounded()), bx1 = Int(((b.maxX - crop.minX) / crop.width * CGFloat(w)).rounded())
        let by0 = Int(((b.minY - crop.minY) / crop.height * CGFloat(h)).rounded()), by1 = Int(((b.maxY - crop.minY) / crop.height * CGFloat(h)).rounded())
        let inBox = { (x: Int, y: Int) in x >= bx0 && x < bx1 && y >= by0 && y < by1 }
        let boxArea = Float(max(1, (bx1 - bx0) * (by1 - by0)))

        var mask: MaskPlane?
        let instances = foregroundInstances(img.cg, w: w, h: h)
        var scored: [(plane: MaskPlane, inside: Float, frac: Float)] = []
        for p in instances {
            var total: Float = 0, inside: Float = 0
            for y in 0..<h { for x in 0..<w { let v = p.v[y * w + x]; total += v; if inBox(x, y) { inside += v } } }
            if total > 0 { scored.append((p, inside, inside / total)) }
        }
        var chosen = scored.filter { $0.frac >= 0.6 && $0.inside >= 0.03 * boxArea }
        if chosen.isEmpty, let best = scored.max(by: { $0.inside < $1.inside }), best.inside >= 0.08 * boxArea { chosen = [best] }
        if !chosen.isEmpty {
            mask = chosen.dropFirst().reduce(chosen[0].plane) { MaskPlane.zip($0, $1.plane, max) }
        }
        let luma = img.luma
        if mask == nil { mask = boxFill(img, luma: luma, box: (bx0, by0, bx1, by1)) }
        guard var m = mask else { return nil }

        // keep it to the box, letting it run a little past a loosely drawn edge
        let margin = Float(max(2, mPx * s * 0.9))
        for y in 0..<h {
            for x in 0..<w {
                let dx = Float(max(bx0 - x, 0, x - bx1 + 1)), dy = Float(max(by0 - y, 0, y - by1 + 1))
                let d = (dx * dx + dy * dy).squareRoot()
                if d > 0 { m.v[y * w + x] *= 1 - aiSmooth(0, margin, d) }
            }
        }
        return ObjectPiece(mask: m.ciImage(), rect: crop)
    }

    /// Edge-aware box fill: colours common inside the box but rare around it, kept to the box and
    /// refined with a guided filter. Falls back to a feathered box when the colours don't separate.
    static func boxFill(_ img: MaskRGB, luma: MaskPlane, box: (Int, Int, Int, Int)) -> MaskPlane {
        let (bx0, by0, bx1, by1) = box
        let w = img.w, h = img.h
        let bw = bx1 - bx0, bh = by1 - by0
        let bins = 16
        func bin(_ i: Int) -> Int {
            let r = min(Int(img.r[i] * Float(bins)), bins - 1), g = min(Int(img.g[i] * Float(bins)), bins - 1), b = min(Int(img.b[i] * Float(bins)), bins - 1)
            return (r * bins + g) * bins + b
        }
        var fg = [Float](repeating: 0, count: bins * bins * bins), bg = fg
        // inside: the central part of the box, weighted to the centre
        let ix0 = bx0 + bw / 6, ix1 = bx1 - bw / 6, iy0 = by0 + bh / 6, iy1 = by1 - bh / 6
        for y in iy0..<max(iy0, iy1) { for x in ix0..<max(ix0, ix1) { fg[bin(y * w + x)] += 1 } }
        // around: the ring outside the box, or the box's own border when the box fills the crop
        var ringCount = 0
        for y in 0..<h { for x in 0..<w where !(x >= bx0 && x < bx1 && y >= by0 && y < by1) { bg[bin(y * w + x)] += 1; ringCount += 1 } }
        if ringCount < (bw * bh) / 20 {
            let t = max(1, min(bw, bh) / 12)
            for y in by0..<by1 { for x in bx0..<bx1 where x < bx0 + t || x >= bx1 - t || y < by0 + t || y >= by1 - t { bg[bin(y * w + x)] += 1 } }
        }
        let fs = max(1, fg.reduce(0, +)), bs = max(1, bg.reduce(0, +))
        var m = MaskPlane(w: w, h: h)
        let cx = Float(bx0 + bx1) / 2, cy = Float(by0 + by1) / 2
        for y in by0..<by1 {
            for x in bx0..<bx1 {
                let i = y * w + x, k = bin(i)
                let pf = fg[k] / fs + 1e-4, pb = bg[k] / bs + 1e-4
                let like = pf / (pf + pb)
                let dx = (Float(x) - cx) / Float(bw), dy = (Float(y) - cy) / Float(bh)
                let prior = exp(-(dx * dx + dy * dy) / (2 * 0.3 * 0.3))
                m.v[i] = aiSmooth(0.35, 0.65, like * 0.75 + prior * 0.25)
            }
        }
        let r = max(2, max(w, h) / 200)
        m = m.boxBlur(1).guided(by: luma, r: r, eps: 0.002)
        // keep the biggest region: the object, not stray matches
        let comps = MaskPlane.components(m.v.map { $0 > 0.5 }, w, h)
        if let big = comps.size.indices.max(by: { comps.size[$0] < comps.size[$1] }) {
            let keep = MaskPlane(w: w, h: h, v: comps.label.map { $0 == Int32(big) ? 1 : 0 }).dilated(2).boxBlur(2)
            m = m * keep
        }
        var area: Float = 0
        for y in by0..<by1 { for x in bx0..<bx1 { area += m.v[y * w + x] } }
        if area < 0.1 * Float(bw * bh) {
            // nothing stands out: a softly feathered box
            m = MaskPlane(w: w, h: h)
            for y in by0..<by1 { for x in bx0..<bx1 { m.v[y * w + x] = 1 } }
            m = m.boxBlur(max(1, min(bw, bh) / 20))
        }
        return m
    }
}
