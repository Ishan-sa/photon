import CoreGraphics
import CoreImage
import Foundation

/// Seamless Tones and Colors: a gain per layer and channel (Photo Merge's exposure compensation), then
/// a correction that takes the rest of the step out at the edges and fades smoothly inwards: the
/// gradient-domain blend, worked out small (it is smooth) and added to the full-size pixels.
enum AutoBlendTones {
    /// Longest edge of the grid it is worked out on.
    static let edge: CGFloat = 1024

    struct Tone { var gain: (Float, Float, Float); var field: [Float]; var w: Int, h: Int }

    /// Box averages at `scale` ≤ 1; a cell counts as covered when all of it is.
    static func reduced(_ p: MergePixels, to scale: CGFloat) -> MergePixels {
        let f = max(1, Int((1 / scale).rounded(.up))), w = (p.w + f - 1) / f, h = (p.h + f - 1) / f
        var out = [Float](repeating: 0, count: w * h * 4)
        for y in 0..<h { for x in 0..<w {
            var s: (Float, Float, Float) = (0, 0, 0), n: Float = 0, a: Float = 1
            for yy in (y * f)..<min(p.h, y * f + f) { for xx in (x * f)..<min(p.w, x * f + f) {
                let i = (yy * p.w + xx) * 4
                s = (s.0 + p.px[i], s.1 + p.px[i + 1], s.2 + p.px[i + 2]); a = min(a, p.px[i + 3]); n += 1
            } }
            let o = (y * w + x) * 4
            out[o] = s.0 / n; out[o + 1] = s.1 / n; out[o + 2] = s.2 / n; out[o + 3] = a
        } }
        return MergePixels(w: w, h: h, px: out)
    }

    /// What each layer needs; nil for one that is fine as it is.
    static func solve(_ p: [MergePixels], label: [Int]) -> [Tone?] {
        let w = p[0].w, h = p[0].h, n = w * h
        let valid = p.map { q in (0..<n).map { q.px[$0 * 4 + 3] > 0.99 } }
        // gains, from what is neither black nor blown out in any layer
        var gains = [[Double]]()
        for c in 0..<3 {
            gains.append(PanoMerge.exposureGains(p.indices.map { i in
                var lum = [Float](repeating: 0, count: n), ok = valid[i]
                for k in 0..<n { lum[k] = p[i].px[k * 4 + c]; if lum[k] < 0.002 || lum[k] > 0.97 { ok[k] = false } }
                return PanoMerge.Plane(lum: lum, valid: ok)
            }).map { abs($0 - 1) < 0.004 ? 1 : $0 })
        }
        // perceptual values with the gains in
        let u = p.indices.map { i -> [Float] in
            var v = [Float](repeating: 0, count: n * 3)
            for k in 0..<n { for c in 0..<3 { v[k * 3 + c] = pow(max(p[i].px[k * 4 + c] * Float(gains[c][i]), 0), 1 / 2.2) } }
            return v
        }
        // the step to take out between two neighbouring cells of different layers: how the two differ round there
        func step(_ a: Int, _ b: Int, _ x: Int, _ y: Int) -> (Float, Float, Float)? {
            var s: (Float, Float, Float) = (0, 0, 0), m: Float = 0, r: (Float, Float, Float) = (0, 0, 0), rm: Float = 0
            for yy in max(0, y - 2)...min(h - 1, y + 2) { for xx in max(0, x - 2)...min(w - 1, x + 2) {
                let k = yy * w + xx
                guard valid[a][k], valid[b][k] else { continue }
                let d = (u[b][k * 3] - u[a][k * 3], u[b][k * 3 + 1] - u[a][k * 3 + 1], u[b][k * 3 + 2] - u[a][k * 3 + 2])
                r = (r.0 + d.0, r.1 + d.1, r.2 + d.2); rm += 1
                let top = max(p[a].peak(k), p[b].peak(k))
                if top < 0.97 { s = (s.0 + d.0, s.1 + d.1, s.2 + d.2); m += 1 }
            } }
            if m >= 3 { return (s.0 / m, s.1 / m, s.2 / m) }
            return rm > 0 ? (r.0 / rm, r.1 / rm, r.2 / rm) : nil
        }
        var g = Grid(w: w, h: h), b = [[Float]](repeating: [Float](repeating: 0, count: n), count: 3)
        let covered = (0..<n).map { label[$0] >= 0 && valid[label[$0]][$0] }
        for y in 0..<h { for x in 0..<w {
            let k = y * w + x
            guard covered[k] else { continue }
            for (q, across) in [(k + 1, true), (k + w, false)] {
                guard across ? x + 1 < w : y + 1 < h, covered[q] else { continue }
                if label[k] != label[q] {
                    guard let d = step(label[k], label[q], x, y) else { continue }        // they only touch: nothing to go by
                    b[0][k] += d.0; b[1][k] += d.1; b[2][k] += d.2
                    b[0][q] -= d.0; b[1][q] -= d.1; b[2][q] -= d.2
                }
                if across { g.right[k] = 1 } else { g.down[k] = 1 }
            }
        } }
        // a slight pull back to the picture as it was, so that a long row of pictures doesn't drift
        let pull = 1 / Float(max(w, h) * max(w, h)) * 4
        for k in 0..<n where covered[k] { g.pull[k] = pull }
        let c = b.map { g.solve($0) }

        return p.indices.map { i in
            let gain = (Float(gains[0][i]), Float(gains[1][i]), Float(gains[2][i]))
            var field = [Float](repeating: 0, count: n * 3), known = [Bool](repeating: false, count: n), most: Float = 0
            for k in 0..<n where covered[k] && label[k] == i {
                known[k] = true
                for ch in 0..<3 { field[k * 3 + ch] = c[ch][k]; most = max(most, abs(c[ch][k])) }
            }
            // half a level of 8 bits: nothing to see, so the pixels stay as they are
            if most < 0.6 / 255, gain == (1, 1, 1) { return nil }
            if known.contains(true) {
                let near = CAMask.dilate(valid[i], width: w, height: h, radius: 4)
                field = CABlend.harmonic(field, unknown: (0..<n).map { near[$0] && !known[$0] }, known: known, width: w, height: h)
            }
            return Tone(gain: gain, field: field, w: w, h: h)
        }
    }

    /// The layer's pixels with `t` in them, at the layer's own size and in its own place: only values change.
    static func apply(_ t: Tone, to l: DocLayer, frame: CGRect, cellsOver: CGSize, in d: inout PhotonDocument, renderer: DocumentRenderer) throws {
        let size = DocumentRenderer.contentSize(of: l, in: d), rect = CGRect(x: 0, y: 0, width: size.width.rounded(), height: size.height.rounded())
        guard rect.width >= 1, rect.height >= 1, let place = l.content.transform else { return }
        let space = DocumentMaskSpace(layer: l, in: d, linked: true), H = CGFloat(d.canvas.height)
        var rgba = [Float](repeating: 1, count: t.w * t.h * 4)
        for k in 0..<(t.w * t.h) { for c in 0..<3 { rgba[k * 4 + c] = t.field[k * 3 + c] } }
        let onCanvas = AutoBlend.onCanvas(MergePixels(w: t.w, h: t.h, px: rgba).ciImage(), size: cellsOver, frame: frame, canvasHeight: H)
        let field = space.pull(onCanvas, canvasHeight: H, scale: 1, k: 1, rect: rect)

        // the layer alone at its own size, unturned
        var solo = l.ownPixels(filters: false)
        solo.content.transform = LayerTransform(x: Double(size.width) / 2, y: Double(size.height) / 2)
        var alone = d.holding([solo])
        alone.canvas.width = Int(rect.width); alone.canvas.height = Int(rect.height)
        let own = renderer.render(alone, layers: [solo.id], scale: 1).composited(over: CIImage(color: .clear)).cropped(to: rect)
        guard let toned = AutoBlend.kernels.tone.apply(extent: rect, arguments: [own, field, CIVector(x: CGFloat(t.gain.0), y: CGFloat(t.gain.1), z: CGFloat(t.gain.2))]),
              let cg = renderer.cgImage(toned, format: d.canvas.pixelFormat) else {
            throw DocumentError.unreadable(renderer.package.directory, "couldn't render the blended layer")
        }
        let asset = try renderer.package.addAsset(image: cg, format: d.canvas.pixelFormat)
        d.update(l.id) { $0.content = .paint(PaintContent(width: Int(rect.width), height: Int(rect.height), transform: place, bitmapAssetID: asset)) }
    }

    // MARK: The equations

    /// Σ over joined neighbours (x_p − x_q − d_pq)² + pull · x² at its least: conjugate gradients, with
    /// a multigrid sweep (cells joined two by two) as the preconditioner.
    struct Grid {
        var w: Int, h: Int
        /// How firmly a cell is joined to the one on its right and below it.
        var right: [Float], down: [Float], pull: [Float]
        init(w: Int, h: Int) {
            self.w = w; self.h = h
            right = [Float](repeating: 0, count: w * h); down = right; pull = right
        }

        var diagonal: [Float] {
            var d = pull
            for y in 0..<h { for x in 0..<w {
                let k = y * w + x
                if x + 1 < w { d[k] += right[k]; d[k + 1] += right[k] }
                if y + 1 < h { d[k] += down[k]; d[k + w] += down[k] }
            } }
            return d
        }

        var halved: Grid {
            var g = Grid(w: (w + 1) / 2, h: (h + 1) / 2)
            for y in 0..<h { for x in 0..<w {
                let k = y * w + x, c = (y / 2) * g.w + x / 2
                g.pull[c] += pull[k]
                if x % 2 == 1, x + 1 < w { g.right[c] += right[k] }
                if y % 2 == 1, y + 1 < h { g.down[c] += down[k] }
            } }
            return g
        }

        func times(_ v: [Float]) -> [Float] {
            var o = [Float](repeating: 0, count: w * h)
            v.withUnsafeBufferPointer { v in o.withUnsafeMutableBufferPointer { o in
                for y in 0..<h { for x in 0..<w {
                    let k = y * w + x
                    o[k] += pull[k] * v[k]
                    if x + 1 < w, right[k] > 0 { let f = right[k] * (v[k] - v[k + 1]); o[k] += f; o[k + 1] -= f }
                    if y + 1 < h, down[k] > 0 { let f = down[k] * (v[k] - v[k + w]); o[k] += f; o[k + w] -= f }
                } }
            } }
            return o
        }

        /// One Gauss–Seidel pass over the cells of one colour.
        func relax(_ v: inout [Float], _ b: [Float], _ d: [Float], _ colour: Int) {
            v.withUnsafeMutableBufferPointer { v in
                for y in 0..<h { for x in stride(from: (y + colour) % 2, to: w, by: 2) {
                    let k = y * w + x
                    guard d[k] > 0 else { continue }
                    var s = b[k]
                    if x > 0 { s += right[k - 1] * v[k - 1] }
                    if x + 1 < w { s += right[k] * v[k + 1] }
                    if y > 0 { s += down[k - w] * v[k - w] }
                    if y + 1 < h { s += down[k] * v[k + w] }
                    v[k] = s / d[k]
                } }
            }
        }

        func solve(_ b: [Float]) -> [Float] {
            var x = [Float](repeating: 0, count: w * h)
            func dot(_ a: [Float], _ b: [Float]) -> Double { var s = 0.0; for i in a.indices { s += Double(a[i]) * Double(b[i]) }; return s }
            let size = dot(b, b)
            guard size > 0 else { return x }
            var grids = [self]
            while let l = grids.last, max(l.w, l.h) > 3 { grids.append(l.halved) }
            let ds = grids.map(\.diagonal)
            func sweep(_ l: Int, _ b: [Float]) -> [Float] {
                let g = grids[l]
                var v = [Float](repeating: 0, count: b.count)
                if l == grids.count - 1 { for i in 0..<40 { g.relax(&v, b, ds[l], i % 2) }; for i in 0..<40 { g.relax(&v, b, ds[l], (i + 1) % 2) }; return v }
                g.relax(&v, b, ds[l], 0); g.relax(&v, b, ds[l], 1)
                let a = g.times(v), c = grids[l + 1]
                var r = [Float](repeating: 0, count: c.w * c.h)
                for y in 0..<g.h { for x in 0..<g.w { let k = y * g.w + x; r[(y / 2) * c.w + x / 2] += b[k] - a[k] } }
                let e = sweep(l + 1, r)
                for y in 0..<g.h { for x in 0..<g.w { let k = y * g.w + x; if ds[l][k] > 0 { v[k] += e[(y / 2) * c.w + x / 2] } } }
                g.relax(&v, b, ds[l], 1); g.relax(&v, b, ds[l], 0)
                return v
            }
            var r = b, z = sweep(0, r), p = z, rz = dot(r, z)
            for _ in 0..<60 {
                let q = times(p), pq = dot(p, q)
                guard pq > 0, rz.isFinite else { break }
                let a = Float(rz / pq)
                for i in x.indices { x[i] += a * p[i]; r[i] -= a * q[i] }
                if dot(r, r) < 1e-8 * size { break }
                z = sweep(0, r)
                let new = dot(r, z), beta = Float(new / rz)
                rz = new
                for i in p.indices { p[i] = z[i] + beta * p[i] }
            }
            return x
        }
    }
}
