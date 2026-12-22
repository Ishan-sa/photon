import CoreGraphics
import CoreImage
import Foundation

/// Lightroom's crop Auto (⇧A): how far the photo's strong near-level and near-plumb edges lean.
/// Edges are found with a Sobel filter on a small grey copy; each edge pixel votes, by its
/// strength, for its lean from the nearest axis (within ±`maxTilt`°). The winning lean is the tilt.
public enum AutoStraighten {
    /// The Rotate that makes a line drawn on the photo (y down) level, or plumb if that's closer,
    /// from the Rotate it has. ±45°.
    public static func rotation(leveling a: CGPoint, _ b: CGPoint, from now: Double) -> Double {
        var deg = atan2(b.y - a.y, b.x - a.x) * 180 / .pi
        // the nearest of 0°, ±90°, 180°
        while deg > 45 { deg -= 90 }
        while deg < -45 { deg += 90 }
        return max(-45, min(45, now - deg))
    }

    /// The tilt in degrees of the photo's dominant horizontals/verticals, as drawn with y pointing
    /// down (positive: lines fall to the right). Setting `transform.rotate` to minus this levels
    /// them. nil when there are no clear straight edges.
    public static func estimate(_ image: CIImage, maxTilt: Double = 15, edge: CGFloat = 400) -> Double? {
        let ext = image.extent
        guard ext.width > 8, ext.height > 8, ext.width.isFinite, ext.height.isFinite else { return nil }
        let s = min(1, edge / max(ext.width, ext.height))
        let small = image.transformed(by: CGAffineTransform(translationX: -ext.minX, y: -ext.minY).scaledBy(x: s, y: s))
            .applyingFilter("CIPhotoEffectMono")
        let w = Int((ext.width * s).rounded(.down)), h = Int((ext.height * s).rounded(.down))
        guard w > 8, h > 8 else { return nil }
        var px = [Float](repeating: 0, count: w * h)
        let ctx = CIContext(options: [.workingColorSpace: NSNull(), .outputColorSpace: NSNull()])
        ctx.render(small, toBitmap: &px, rowBytes: w * 4, bounds: CGRect(x: 0, y: 0, width: w, height: h), format: .Rf, colorSpace: nil)
        // CoreImage rows run bottom-up: flip so y points down like the photo
        var grey = [Float](repeating: 0, count: w * h)
        for y in 0..<h { for x in 0..<w { grey[y * w + x] = px[(h - 1 - y) * w + x] } }
        return estimate(grey: grey, width: w, height: h, maxTilt: maxTilt)
    }

    /// The same on a grey buffer (rows top first).
    public static func estimate(grey raw: [Float], width w: Int, height h: Int, maxTilt: Double = 15) -> Double? {
        guard w > 4, h > 4, raw.count >= w * h else { return nil }
        // a light blur so pixel stair-steps don't vote for the axes
        var g = raw
        for y in 1..<(h - 1) {
            for x in 1..<(w - 1) {
                var sum: Float = 0
                for dy in -1...1 { for dx in -1...1 { sum += raw[(y + dy) * w + x + dx] * (dx == 0 && dy == 0 ? 4 : dx == 0 || dy == 0 ? 2 : 1) } }
                g[y * w + x] = sum / 16
            }
        }
        let binsPerDegree = 10.0
        let n = Int(2 * maxTilt * binsPerDegree) + 1
        var votes = [Double](repeating: 0, count: n)
        var total = 0.0
        for y in 1..<(h - 1) {
            for x in 1..<(w - 1) {
                func p(_ dx: Int, _ dy: Int) -> Double { Double(g[(y + dy) * w + x + dx]) }
                let gx = (p(1, -1) + 2 * p(1, 0) + p(1, 1)) - (p(-1, -1) + 2 * p(-1, 0) + p(-1, 1))
                let gy = (p(-1, 1) + 2 * p(0, 1) + p(1, 1)) - (p(-1, -1) + 2 * p(0, -1) + p(1, -1))
                let mag = hypot(gx, gy)
                guard mag > 0.25 else { continue }
                total += mag
                // the edge runs across the gradient; its lean from the nearest axis
                var a = atan2(gy, gx) * 180 / .pi + 90
                while a > 45 { a -= 90 }
                while a <= -45 { a += 90 }
                guard abs(a) <= maxTilt else { continue }
                votes[Int(((a + maxTilt) * binsPerDegree).rounded())] += mag
            }
        }
        guard total > 0 else { return nil }
        // smooth over ±0.3° and take the peak
        let k = 3
        var smooth = votes
        for i in 0..<n { smooth[i] = (max(0, i - k)...min(n - 1, i + k)).reduce(0) { $0 + votes[$1] } }
        guard let best = smooth.indices.max(by: { smooth[$0] < smooth[$1] }) else { return nil }
        // a real line stands out from the texture around it
        let mean = smooth.reduce(0, +) / Double(n)
        guard smooth[best] > mean * 3, smooth[best] > total * 0.02 else { return nil }
        return Double(best) / binsPerDegree - maxTilt
    }
}
