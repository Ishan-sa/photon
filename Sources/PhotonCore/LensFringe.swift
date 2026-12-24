import CoreImage
import Foundation

/// Lens Corrections ▸ Manual: Defringe, and lining up the red and blue channels.
///
/// The hue sliders run 0…100 along a strip of purples (blue-violet to magenta) or greens (yellow-green
/// to blue-green), as Lightroom's do. Adobe doesn't publish its degrees; these are Photon's own.
public enum LensFringe {
    public enum Kind: Sendable { case purple, green }
    public static let amountRange: ClosedRange<Double> = 0...20
    /// The closest a strip's two handles come.
    public static let minimumSpan: Double = 10

    static func degrees(_ k: Kind) -> ClosedRange<Double> { k == .purple ? 225...345 : 60...180 }

    /// Slider position → hue in degrees.
    public static func hue(_ position: Double, _ k: Kind) -> Double {
        let d = degrees(k)
        return d.lowerBound + min(100, max(0, position)) / 100 * (d.upperBound - d.lowerBound)
    }

    /// Slider position of a hue, or nil when it's neither a purple nor a green.
    static func position(ofHue h: Double) -> (kind: Kind, position: Double)? {
        for k in [Kind.purple, .green] where degrees(k).contains(h) {
            let d = degrees(k)
            return (k, (h - d.lowerBound) / (d.upperBound - d.lowerBound) * 100)
        }
        return nil
    }

    static func defringe(_ img: CIImage, _ p: LensParams, scale: CGFloat) -> CIImage {
        let ext = img.extent
        // amount 20 is full strength; the first steps already show
        func vector(_ amount: Double, _ lo: Double, _ hi: Double, _ k: Kind) -> CIVector {
            let a = min(1, max(0, amount / amountRange.upperBound))
            let reach = max(1.5, (3 + 6 * a) * Double(scale))
            return CIVector(x: 1 - pow(1 - a, 3), y: hue(min(lo, hi), k), z: hue(max(lo, hi), k), w: reach)
        }
        let purple = vector(p.purpleAmount, p.purpleHueLow, p.purpleHueHigh, .purple)
        let green = vector(p.greenAmount, p.greenHueLow, p.greenHueHigh, .green)
        let reach = 3 * max(purple.w, green.w) + 2
        let out = LensKernels.general("lensFringe").apply(
            extent: ext, roiCallback: { _, r in r.insetBy(dx: -reach, dy: -reach) },
            arguments: [img.clampedToExtent(), purple, green, CIVector(cgRect: ext)])
        return out?.cropped(to: ext) ?? img
    }

    /// Positive values fix what Compose's Lens Correction fixes with the same sign.
    static func align(_ img: CIImage, redCyan: Double, blueYellow: Double) -> CIImage {
        let ext = img.extent, m = LensCorrection.maxFringe / 100
        let red = 1 + max(-100, min(100, redCyan)) * m, blue = 1 + max(-100, min(100, blueYellow)) * m
        let reach = max(ext.width, ext.height) / 2 * max(abs(red - 1), abs(blue - 1)) + 2
        let out = LensKernels.general("lensAlign").apply(
            extent: ext, roiCallback: { _, r in r.insetBy(dx: -reach, dy: -reach).intersection(ext) },
            arguments: [img, CIVector(x: ext.midX, y: ext.midY), CIVector(x: red, y: blue), CIVector(cgRect: ext)])
        return out?.cropped(to: ext) ?? img
    }

    /// The Fringe Color Selector: looks for the strongest purple or green within a few pixels of
    /// `p` (normalised, top-left, before the crop) at full size, and returns settings that remove it.
    /// Nil when there's no such colour there.
    public static func picked(_ src: SourceImage, _ e: EditSettings, at p: CGPoint) -> LensParams? {
        var lens = e.lens
        lens.purpleAmount = 0; lens.greenAmount = 0; lens.removeChromaticAberration = false
        var img = Pipeline.turn(src.image(light: e.light, maxDimension: nil, lensProfile: e.lens.profile, shading: e.lens.shading), e.quarterTurns)
        img = Lens.apply(img, lens)
        img = Pipeline.warp(img, e.transform)
        let r: CGFloat = 6
        let c = CGPoint(x: img.extent.minX + p.x * img.extent.width, y: img.extent.minY + (1 - p.y) * img.extent.height)
        let box = CGRect(x: c.x - r, y: c.y - r, width: 2 * r, height: 2 * r).integral.intersection(img.extent.integral)
        guard box.width >= 1, box.height >= 1 else { return nil }
        let w = Int(box.width), h = Int(box.height)
        var px = [Float](repeating: 0, count: w * h * 4)
        Exporter.context.render(img, toBitmap: &px, rowBytes: w * 16, bounds: box, format: .RGBAf, colorSpace: nil)
        var best: (kind: Kind, position: Double, chroma: Double)?
        for i in 0..<(w * h) {
            let v = (0..<3).map { pow(max(Double(px[i * 4 + $0]), 0), 1 / 2.2) }
            let mx = v.max()!, mn = v.min()!, d = mx - mn
            guard d > 0.03, d > (best?.chroma ?? 0) else { continue }
            var hue = mx == v[0] ? (v[1] - v[2]) / d : mx == v[1] ? (v[2] - v[0]) / d + 2 : (v[0] - v[1]) / d + 4
            if hue < 0 { hue += 6 }
            if let q = position(ofHue: hue * 60) { best = (q.kind, q.position, d) }
        }
        guard let best else { return nil }
        var out = e.lens
        // the picked hue with room either side; an amount already set is kept if it's higher
        let lo = max(0, min(best.position - 20, 60)).rounded(), hi = min(100, max(best.position + 20, 40)).rounded()
        switch best.kind {
        case .purple:
            out.purpleHueLow = lo; out.purpleHueHigh = hi
            out.purpleAmount = max(out.purpleAmount, 8)
        case .green:
            out.greenHueLow = lo; out.greenHueHigh = hi
            out.greenAmount = max(out.greenAmount, 8)
        }
        return out
    }
}
