import Foundation

/// Select ▸ Modify on a selection bitmap, in pixels of that bitmap. Like Photoshop with "Apply
/// effect at canvas bounds" off: the canvas edge doesn't count as an edge of the selection.
public enum SelectionMorphology {
    /// Grows the selection by `r` px (round corners).
    public static func expand(_ s: SelectionBitmap, by r: Double) -> SelectionBitmap {
        guard r > 0 else { return s }
        let d = distance(s) { $0 >= 0.5 }
        var out = s
        let rf = Float(r)
        out.values.withUnsafeMutableBufferPointer { o in
            d.withUnsafeBufferPointer { d in
                for i in 0..<o.count { o[i] = max(o[i], min(1, max(0, rf + 1 - d[i]))) }
            }
        }
        return out
    }

    /// Shrinks the selection by `r` px.
    public static func contract(_ s: SelectionBitmap, by r: Double) -> SelectionBitmap {
        guard r > 0 else { return s }
        let d = distance(s) { $0 < 0.5 }
        var out = s
        let rf = Float(r)
        out.values.withUnsafeMutableBufferPointer { o in
            d.withUnsafeBufferPointer { d in
                for i in 0..<o.count { o[i] = min(o[i], min(1, max(0, d[i] - rf))) }
            }
        }
        return out
    }

    /// A band `width` px wide along the selection's edge (half inside, half outside).
    public static func border(_ s: SelectionBitmap, width w: Double) -> SelectionBitmap {
        guard w > 0 else { return s }
        let outer = expand(s, by: w / 2), inner = contract(s, by: w / 2)
        var out = outer
        out.combine(inner, .subtract)
        return out
    }

    /// Rounds off corners and removes specks: a majority vote over a `(2r+1)²` square.
    public static func smooth(_ s: SelectionBitmap, radius r: Int) -> SelectionBitmap {
        guard r > 0 else { return s }
        let m = boxMean(s, radius: r)
        var out = m
        out.values.withUnsafeMutableBufferPointer { o in
            for i in 0..<o.count {
                let t = min(1, max(0, (o[i] - 0.4) / 0.2))
                o[i] = t * t * (3 - 2 * t)
            }
        }
        return out
    }

    /// Softens the edge with a Gaussian of `sigma` px (Photoshop's feather radius).
    public static func feather(_ s: SelectionBitmap, radius sigma: Double) -> SelectionBitmap {
        guard sigma > 0 else { return s }
        var out = s
        for r in boxRadii(sigma: sigma, passes: 3) where r > 0 { out = boxBlur(out, radius: r) }
        return out
    }

    // MARK: Building blocks

    /// Euclidean distance from every pixel to the nearest pixel where `isFeature` (0 on features;
    /// a huge number if there are none). Felzenszwalb–Huttenlocher, linear time.
    public static func distance(_ s: SelectionBitmap, isFeature: (Float) -> Bool) -> [Float] {
        let w = s.width, h = s.height
        let inf: Float = 1e12
        var f = [Float](repeating: 0, count: w * h)
        s.values.withUnsafeBufferPointer { v in
            f.withUnsafeMutableBufferPointer { f in
                for i in 0..<v.count { f[i] = isFeature(v[i]) ? 0 : inf }
            }
        }
        let n = max(w, h)
        var line = [Float](repeating: 0, count: n), out = [Float](repeating: 0, count: n)
        var vtx = [Int](repeating: 0, count: n), z = [Float](repeating: 0, count: n + 1)
        f.withUnsafeMutableBufferPointer { f in
            line.withUnsafeMutableBufferPointer { line in
                out.withUnsafeMutableBufferPointer { out in
                    vtx.withUnsafeMutableBufferPointer { vtx in
                        z.withUnsafeMutableBufferPointer { z in
                            // columns
                            for x in 0..<w {
                                for y in 0..<h { line[y] = f[y * w + x] }
                                edt1D(line, h, out, vtx, z)
                                for y in 0..<h { f[y * w + x] = out[y] }
                            }
                            // rows
                            for y in 0..<h {
                                for x in 0..<w { line[x] = f[y * w + x] }
                                edt1D(line, w, out, vtx, z)
                                for x in 0..<w { f[y * w + x] = out[x] }
                            }
                        }
                    }
                }
            }
        }
        return f.map { $0 >= inf * 0.5 ? inf : $0.squareRoot() }
    }

    /// Squared-distance transform of one line (lower envelope of parabolas).
    @inline(__always)
    private static func edt1D(_ f: UnsafeMutableBufferPointer<Float>, _ n: Int, _ d: UnsafeMutableBufferPointer<Float>,
                              _ v: UnsafeMutableBufferPointer<Int>, _ z: UnsafeMutableBufferPointer<Float>) {
        let inf: Float = 1e20
        // skip lines without a finite value: they stay "no feature"
        var any = false
        for q in 0..<n where f[q] < 1e11 { any = true; break }
        guard any else { for q in 0..<n { d[q] = f[q] }; return }
        var k = 0
        v[0] = 0; z[0] = -inf; z[1] = inf
        if n > 1 {
            for q in 1..<n {
                var s: Float
                repeat {
                    let p = v[k]
                    s = ((f[q] + Float(q * q)) - (f[p] + Float(p * p))) / Float(2 * q - 2 * p)
                    if s <= z[k] { k -= 1 } else { break }
                } while k >= 0
                if k < 0 { k = 0; v[0] = q; z[0] = -inf; z[1] = inf; continue }
                k += 1
                v[k] = q; z[k] = s; z[k + 1] = inf
            }
        }
        k = 0
        for q in 0..<n {
            while z[k + 1] < Float(q) { k += 1 }
            let p = v[k]
            d[q] = Float((q - p) * (q - p)) + f[p]
        }
    }

    /// Mean over a `(2r+1)²` square, the canvas edge clamped (summed-area table).
    static func boxMean(_ s: SelectionBitmap, radius r: Int) -> SelectionBitmap {
        let w = s.width, h = s.height
        var sat = [Double](repeating: 0, count: (w + 1) * (h + 1))
        s.values.withUnsafeBufferPointer { v in
            sat.withUnsafeMutableBufferPointer { t in
                for y in 0..<h {
                    var row = 0.0
                    for x in 0..<w {
                        row += Double(v[y * w + x])
                        t[(y + 1) * (w + 1) + x + 1] = t[y * (w + 1) + x + 1] + row
                    }
                }
            }
        }
        var out = [Float](repeating: 0, count: w * h)
        sat.withUnsafeBufferPointer { t in
            out.withUnsafeMutableBufferPointer { o in
                for y in 0..<h {
                    let y0 = max(0, y - r), y1 = min(h, y + r + 1)
                    for x in 0..<w {
                        let x0 = max(0, x - r), x1 = min(w, x + r + 1)
                        let sum = t[y1 * (w + 1) + x1] - t[y0 * (w + 1) + x1] - t[y1 * (w + 1) + x0] + t[y0 * (w + 1) + x0]
                        o[y * w + x] = Float(sum / Double((y1 - y0) * (x1 - x0)))
                    }
                }
            }
        }
        return SelectionBitmap(width: w, height: h, values: out)
    }

    /// A box blur of radius `r` with the edges clamped (separable, sliding sums).
    public static func boxBlur(_ s: SelectionBitmap, radius r: Int) -> SelectionBitmap {
        guard r > 0 else { return s }
        let w = s.width, h = s.height
        var tmp = [Float](repeating: 0, count: w * h), out = [Float](repeating: 0, count: w * h)
        let k = 1 / Float(2 * r + 1)
        s.values.withUnsafeBufferPointer { v in
            tmp.withUnsafeMutableBufferPointer { t in
                for y in 0..<h {
                    let row = y * w
                    var acc: Float = 0
                    for i in -r...r { acc += v[row + min(w - 1, max(0, i))] }
                    for x in 0..<w {
                        t[row + x] = acc * k
                        acc += v[row + min(w - 1, x + r + 1)] - v[row + max(0, x - r)]
                    }
                }
            }
        }
        tmp.withUnsafeBufferPointer { t in
            out.withUnsafeMutableBufferPointer { o in
                for x in 0..<w {
                    var acc: Float = 0
                    for i in -r...r { acc += t[min(h - 1, max(0, i)) * w + x] }
                    for y in 0..<h {
                        // sliding sums leave ±1e-7 residue: snap it so empty stays exactly empty
                        let v = acc * k
                        o[y * w + x] = v < 1e-5 ? 0 : v > 1 - 1e-5 ? 1 : v
                        acc += t[min(h - 1, y + r + 1) * w + x] - t[max(0, y - r) * w + x]
                    }
                }
            }
        }
        return SelectionBitmap(width: w, height: h, values: out)
    }

    /// Box radii whose repeated blur approximates a Gaussian of `sigma`.
    static func boxRadii(sigma: Double, passes n: Int) -> [Int] {
        let ideal = (12 * sigma * sigma / Double(n) + 1).squareRoot()
        var wl = Int(ideal.rounded(.down))
        if wl % 2 == 0 { wl -= 1 }
        let wu = wl + 2
        let mIdeal = (12 * sigma * sigma - Double(n * wl * wl) - Double(4 * n * wl) - Double(3 * n)) / Double(-4 * wl - 4)
        let m = Int(mIdeal.rounded())
        return (0..<n).map { ((($0 < m) ? wl : wu) - 1) / 2 }
    }
}
