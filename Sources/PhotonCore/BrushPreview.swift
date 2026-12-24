import CoreGraphics
import Foundation

// Pictures of brushes: the stroke at the bottom of Brush Settings and in the Brushes panel's rows, and
// the tip on its own. Drawn by the engine, so they show what the brush does.

extension BrushSettings {
    /// A stroke along Photoshop's S, thin at both ends when the pen drives something. White on
    /// nothing. `tip` caps the size, in the picture's px (nil: a bit over half its height).
    public func strokePicture(width: Int, height: Int, tip most: Double? = nil, color: RGB = .white, background: RGB? = nil) -> CGImage? {
        guard width >= 8, height >= 8, width <= 4096, height <= 4096 else { return nil }
        let w = Double(width), h = Double(height)
        let size = max(min(tip.diameter, most ?? h * 0.55), 1)
        var s = sized(size)
        // the texture shrinks with the tip, or a small picture shows one blot of it
        if let t = s.texture, tip.diameter > size { s.texture?.pattern.scale = max(t.pattern.scale * size / tip.diameter, 5) }
        guard let b = BrushBuild(BrushMark(s, seed: 11, background: background), size: size, flow: 1, opacity: 1, color: color, W: w, H: h,
                                 area: CGRect(x: 0, y: 0, width: w, height: h)) else { return nil }
        let side = min(size / 2 + 4, w / 4), n = 60
        for i in 0...n {
            let t = Double(i) / Double(n)
            let p = CGPoint(x: side + t * (w - 2 * side), y: h / 2 - sin(t * 2 * .pi) * max(h / 2 - size / 2 - 2, h * 0.12))
            _ = b.add(p, PenPoint(pressure: max(sin(t * .pi), 0.03), wheel: max(sin(t * .pi), 0.03)))
        }
        _ = b.finish()
        return Self.inked(b, width, height, b.mark.strokeColor(color))
    }

    /// The tip, as big as the picture (or its own size, when that's smaller).
    public func tipPicture(side: Int, color: RGB = .white) -> CGImage? {
        guard side >= 4, side <= 4096 else { return nil }
        var s = BrushSettings(tip: tip)
        s.tip.spacing = 1
        let size = min(tip.diameter, Double(side - 2))
        s.tip.diameter = size
        let all = CGRect(x: 0, y: 0, width: side, height: side)
        guard let b = BrushBuild(BrushMark(s, seed: 1), size: size, flow: 1, opacity: 1, W: Double(side), H: Double(side), area: all) else { return nil }
        _ = b.add(CGPoint(x: Double(side) / 2, y: Double(side) / 2), PenPoint())
        _ = b.finish()
        return Self.inked(b, side, side, color)
    }

    private static func inked(_ b: BrushBuild, _ w: Int, _ h: Int, _ c: RGB) -> CGImage? {
        let all = CGRect(x: 0, y: 0, width: w, height: h)
        guard let p = b.picture(all), let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                                          bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        ctx.clip(to: all, mask: p.mask)
        if let own = p.colour { ctx.draw(own, in: all) } else {
            ctx.setFillColor(CGColor(srgbRed: CGFloat(c.r), green: CGFloat(c.g), blue: CGFloat(c.b), alpha: 1)); ctx.fill(all)
        }
        return ctx.makeImage()
    }
}
