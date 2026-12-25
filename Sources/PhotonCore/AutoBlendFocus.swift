import CoreGraphics
import CoreImage
import Foundation

/// Stack Images: which layer is the sharpest at each place. Sharp detail is read at full size, in
/// strips, so a stack of big photos needs memory for one strip and not for the photos.
enum AutoBlendFocus {
    /// The sharpest layer per cell (−1: none there). A cell is `f` × `f` px of `frame`.
    static func labels(_ planes: [PanoMerge.Plane], w: Int, h: Int, cell f: Int, frame: CGRect, cancelled: () -> Bool,
                       picture: (Int) -> CIImage) throws -> [Int] {
        let n = w * h
        var best = [Float](repeating: -1, count: n), second = best, label = [Int](repeating: -1, count: n)
        for i in planes.indices {
            if cancelled() { throw CancellationError() }
            let s = autoreleasepool { () -> [Float] in
                let e = detail(picture(i), w: w, h: h, cell: f, frame: frame)
                // detail close by counts most; where there is none, what is further off decides
                let a = CAMask.blur(e, width: w, height: h, radius: 2, passes: 2), b = CAMask.blur(e, width: w, height: h, radius: 6, passes: 2)
                let c = CAMask.blur(e, width: w, height: h, radius: 20, passes: 2)
                var s = a
                for k in 0..<n { s[k] = a[k] + 0.25 * b[k] + 0.05 * c[k] }
                return s
            }
            for k in 0..<n where planes[i].valid[k] {
                if s[k] > best[k] { second[k] = best[k]; best[k] = s[k]; label[k] = i } else if s[k] > second[k] { second[k] = s[k] }
            }
        }
        // every cell's vote counts by how clear the case is there, and the neighbourhood decides: no specks
        let level = best.filter { $0 > 0 }.sorted()
        let faint = level.isEmpty ? 1e-6 : 0.25 * level[level.count / 4] + 1e-6
        var sure = [Float](repeating: 0, count: n)
        for k in 0..<n where label[k] >= 0 { sure[k] = 0.02 + max(0, best[k] - max(second[k], 0)) / (best[k] + max(second[k], 0) + faint) }
        for r in [4, 2] {
            var top = [Float](repeating: -1, count: n), next = label
            for i in planes.indices {
                if cancelled() { throw CancellationError() }
                var v = [Float](repeating: 0, count: n)
                for k in 0..<n where label[k] == i { v[k] = sure[k] }
                v = CAMask.blur(v, width: w, height: h, radius: r, passes: 2)
                for k in 0..<n where planes[i].valid[k] && v[k] > top[k] { top[k] = v[k]; next[k] = i }
            }
            label = next
        }
        return label
    }

    /// How much fine detail each cell has: second differences of the perceptual brightness, one and two px apart.
    static func detail(_ img: CIImage, w: Int, h: Int, cell f: Int, frame: CGRect) -> [Float] {
        let W = Int(frame.width), H = Int(frame.height)
        var out = [Float](repeating: 0, count: w * h)
        let rows = max(1, 512 / f) * f, pad = 2
        let full = img.composited(over: CIImage(color: .clear))
        for y0 in stride(from: 0, to: H, by: rows) {
            autoreleasepool {
                let y1 = min(H, y0 + rows), a = max(0, y0 - pad), b = min(H, y1 + pad)
                let p = MergePixels(full.cropped(to: CGRect(x: 0, y: H - b, width: W, height: b - a)))
                var lum = [Float](repeating: 0, count: p.w * p.h)
                for i in lum.indices { lum[i] = pow(max(p.lum(i), 0), 1 / 2.2) }
                lum.withUnsafeBufferPointer { l in p.px.withUnsafeBufferPointer { px in out.withUnsafeMutableBufferPointer { o in
                    for y in y0..<y1 where y >= pad && y < H - pad {
                        let row = (y - a) * W
                        for x in pad..<max(pad, W - pad) {
                            let k = row + x
                            // the picture's own edge isn't detail
                            guard px[(k - 2) * 4 + 3] > 0.99, px[(k + 2) * 4 + 3] > 0.99, px[(k - 2 * W) * 4 + 3] > 0.99, px[(k + 2 * W) * 4 + 3] > 0.99 else { continue }
                            let c = 2 * l[k]
                            let e = abs(c - l[k - 1] - l[k + 1]) + abs(c - l[k - W] - l[k + W])
                            let e2 = abs(c - l[k - 2] - l[k + 2]) + abs(c - l[k - 2 * W] - l[k + 2 * W])
                            o[(y / f) * w + x / f] += e + 0.5 * e2
                        }
                    }
                } } }
            }
        }
        let per = 1 / Float(f * f)
        if f > 1 { for i in out.indices { out[i] *= per } }
        return out
    }
}
