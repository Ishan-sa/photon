import CoreImage
import Foundation

/// Spot Healing: chooses where a heal stroke copies from when the user didn't say.
public enum SpotHeal {
    nonisolated(unsafe) static let ctx = CIContext(options: [.cacheIntermediates: false])

    /// Tries 16 nearby offsets and returns the one (normalised) whose pixels best match the
    /// area around the stroke, avoiding the stroke itself and the photo's edges.
    public static func bestOffset(for stroke: BrushStroke, in img: CIImage) -> CGPoint {
        let ext = img.extent.integral
        let w = Int(ext.width), h = Int(ext.height)
        guard w > 8, h > 8, !stroke.points.isEmpty else { return CGPoint(x: 0.05, y: 0) }
        var px = [UInt8](repeating: 0, count: w * h * 4)
        ctx.render(img, toBitmap: &px, rowBytes: w * 4, bounds: ext, format: .RGBA8, colorSpace: CGColorSpace(name: CGColorSpace.sRGB))

        func maskBits(_ s: BrushStroke) -> [UInt8] {
            let m = MaskRenderer.draw([MaskItem(.add, .stroke(s))], w: w, h: h)
            var b = [UInt8](repeating: 0, count: w * h * 4)
            ctx.render(m, toBitmap: &b, rowBytes: w * 4, bounds: CGRect(x: 0, y: 0, width: w, height: h), format: .RGBA8, colorSpace: nil)
            return b
        }
        var hard = stroke; hard.hardness = 1; hard.opacity = 1; hard.flow = 1
        let inside = maskBits(hard)
        var big = hard; big.size = stroke.size * 2.2
        let around = maskBits(big)

        var ring: [Int] = [], core: [Int] = []
        var minX = w, minY = h, maxX = 0, maxY = 0
        for y in Swift.stride(from: 0, to: h, by: 1) { for x in Swift.stride(from: 0, to: w, by: 1) {
            let i = y * w + x
            if inside[i * 4] > 127 {
                core.append(i); minX = min(minX, x); maxX = max(maxX, x); minY = min(minY, y); maxY = max(maxY, y)
            } else if around[i * 4] > 127 { ring.append(i) }
        } }
        guard !core.isEmpty, !ring.isEmpty else { return CGPoint(x: 0.05, y: 0) }
        // subsample for speed
        let ringS = Swift.stride(from: 0, to: ring.count, by: max(1, ring.count / 1500)).map { ring[$0] }
        let coreS = Swift.stride(from: 0, to: core.count, by: max(1, core.count / 800)).map { core[$0] }
        func luma(_ i: Int) -> Double { 0.3 * Double(px[i * 4]) + 0.59 * Double(px[i * 4 + 1]) + 0.11 * Double(px[i * 4 + 2]) }
        let ringMean = ringS.map(luma).reduce(0, +) / Double(ringS.count)

        // Look one to a few brush-widths away in 16 directions: for a long stroke, the best
        // match is usually right beside it, not a stroke-length away.
        let r = Double(stroke.size) * Double(w) / 2
        var best = (score: Double.infinity, dx: 0, dy: 0)
        for mult in [1.3, 2.0, 3.0, 4.5] {
            let dist = mult * 2 * r
            for k in 0..<16 {
                let a = Double(k) * .pi / 8
                let dx = Int((cos(a) * dist).rounded()), dy = Int((sin(a) * dist).rounded())
                let m = Int(r.rounded(.up)) * 2
                guard minX + dx - m >= 0, maxX + dx + m < w, minY + dy - m >= 0, maxY + dy + m < h else { continue }
                var diff = 0.0
                for i in ringS {
                    let j = i + dy * w + dx
                    for c in 0..<3 { diff += abs(Double(px[i * 4 + c]) - Double(px[j * 4 + c])) }
                }
                diff /= Double(ringS.count * 3)
                // the pixels it would paste should look like the surroundings, not like another blemish
                var inner = 0.0
                for i in coreS { inner += abs(luma(i + dy * w + dx) - ringMean) }
                inner /= Double(coreS.count)
                let score = diff + inner * 0.5 + mult * 1.5
                if score < best.score { best = (score, dx, dy) }
            }
        }
        if best.score == .infinity { return CGPoint(x: Double(stroke.size) * 1.5, y: 0) }
        // pixel offsets (top-left space, rows from the top) → normalised
        return CGPoint(x: Double(best.dx) / Double(w), y: Double(best.dy) / Double(h))
    }
}
