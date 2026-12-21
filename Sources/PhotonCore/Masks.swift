import CoreGraphics
import CoreImage
import Foundation
import Vision

/// Turns a `Mask` into a grey CIImage (value in red) covering a given extent.
public enum MaskRenderer {
    /// Longest edge of the bitmap vector items are drawn at.
    public static var maxBitmapEdge: CGFloat = 4096

    private final class Box: NSObject, @unchecked Sendable { let image: CIImage; init(_ i: CIImage) { image = i } }
    private static let cache = WorkingSetCache<NSString, Box>(countLimit: 64, keepCount: 16)

    /// - Parameters:
    ///   - base: the developed photo the mask lives on (used by luminance and colour-range items).
    ///   - subject: Select Subject's mask for this photo, sized to `base`, if available.
    ///   - key: identifies the photo and its geometry, for caching AI mask detection.
    ///   - rasters: loads a frozen `.raster` mask by id (documents); it is stretched over the extent.
    public static func render(_ mask: Mask, base: CIImage, subject: (() -> CIImage?)?, key: String = "",
                              rasters: ((String) -> CIImage?)? = nil) -> CIImage {
        let ext = base.extent
        // a grey base (a gradient from or to a grey) is that number, not a colour to convert
        var m = mask.base <= 0 || mask.base >= 1 ? CIImage(color: CIColor(red: mask.base, green: mask.base, blue: mask.base)).cropped(to: ext)
            : DocKernels.constant(mask.base, mask.base, mask.base, extent: ext)
        var batch: [MaskItem] = []
        func flush() {
            guard let op = batch.first?.op else { return }
            m = combine(m, vector(batch, extent: ext), subtract: op == .subtract)
            batch = []
        }
        for item in mask.items {
            switch item.shape {
            case .stroke, .linear, .radial, .path:
                if let op = batch.first?.op, op != item.op { flush() }
                batch.append(item)
            case .subject:
                flush()
                if let s = subject?() { m = combine(m, s, subtract: item.op == .subtract) }
            case .luminance(let lo, let hi, let feather):
                flush()
                let a = AdjustKernels.color("lumaMask").apply(extent: ext, arguments: [base, lo, hi, feather]) ?? m
                m = combine(m, a, subtract: item.op == .subtract)
            case .colorRange(let c, let range):
                flush()
                let a = AdjustKernels.color("colorRangeMask").apply(
                    extent: ext, arguments: [base, CIVector(x: c.r, y: c.g, z: c.b), range]) ?? m
                m = combine(m, a, subtract: item.op == .subtract)
            case .sky, .background, .people, .object:
                flush()
                m = combine(m, AIMasks.render(item.shape, base: base, key: key), subtract: item.op == .subtract)
            case .raster(let id):
                flush()
                if let r = rasters?(id), r.extent.width > 0, r.extent.height > 0 {
                    // clamped: stretching blends the outermost pixels with what is past them, which is nothing
                    let fitted = r.clampedToExtent().transformed(by: CGAffineTransform(translationX: -r.extent.minX, y: -r.extent.minY)
                        .concatenating(CGAffineTransform(scaleX: ext.width / r.extent.width, y: ext.height / r.extent.height))
                        .concatenating(CGAffineTransform(translationX: ext.minX, y: ext.minY))).cropped(to: ext)
                    m = combine(m, fitted, subtract: item.op == .subtract)
                }
            }
        }
        flush()
        if mask.invert || mask.density < 1 {
            m = AdjustKernels.color("maskFinish").apply(extent: ext, arguments: [m, mask.invert ? 1.0 : 0.0, mask.density]) ?? m
        }
        return m
    }

    static func combine(_ m: CIImage, _ a: CIImage, subtract: Bool) -> CIImage {
        AdjustKernels.color("maskCombine").apply(extent: m.extent, arguments: [m, a, subtract ? 1.0 : 0.0]) ?? m
    }

    /// Draws strokes and gradients (white with alpha over black) at bitmap resolution, scaled to `extent`.
    static func vector(_ items: [MaskItem], extent: CGRect) -> CIImage {
        let k = min(1, maxBitmapEdge / max(extent.width, extent.height))
        let w = max(1, Int((extent.width * k).rounded())), h = max(1, Int((extent.height * k).rounded()))
        var hasher = Hasher()
        hasher.combine(items); hasher.combine(w); hasher.combine(h)
        let key = "\(hasher.finalize())" as NSString
        let img: CIImage
        if let hit = cache.object(forKey: key) {
            img = hit.image
        } else {
            img = draw(items, w: w, h: h)
            cache.setObject(Box(img), forKey: key)
        }
        let sx = extent.width / CGFloat(w), sy = extent.height / CGFloat(h)
        return img.transformed(by: CGAffineTransform(scaleX: sx, y: sy)
            .concatenating(CGAffineTransform(translationX: extent.minX, y: extent.minY)))
            .cropped(to: extent)
    }

    /// Exposed for tests: the raw bitmap (top-left coordinates in `items`, y-up CIImage out).
    static func draw(_ items: [MaskItem], w: Int, h: Int) -> CIImage {
        let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0,
                            space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue)!
        ctx.setFillColor(gray: 0, alpha: 1)
        ctx.fill(CGRect(x: 0, y: 0, width: w, height: h))
        let W = CGFloat(w), H = CGFloat(h)
        func pt(_ x: Double, _ y: Double) -> CGPoint { CGPoint(x: CGFloat(x) * W, y: (1 - CGFloat(y)) * H) }
        let gray = CGColorSpaceCreateDeviceGray()
        let on = CGColor(gray: 1, alpha: 1), off = CGColor(gray: 1, alpha: 0)

        for item in items {
            switch item.shape {
            case .sky, .background, .people, .object, .subject, .luminance, .colorRange, .raster:
                continue                                                // rendered from the photo, not drawn
            case .path(let v):
                ctx.saveGState()
                ctx.setFillColor(gray: 1, alpha: 1)
                ctx.addPath(v.applying(CGAffineTransform(a: W, b: 0, c: 0, d: -H, tx: 0, ty: H)).cgPath)
                if v.evenOdd { ctx.fillPath(using: .evenOdd) } else { ctx.fillPath() }
                ctx.restoreGState()
            case .stroke(let s):
                drawStroke(s, in: ctx, W: W, H: H)
            case .linear(let x1, let y1, let x2, let y2):
                let g = CGGradient(colorsSpace: gray, colors: [on, off] as CFArray, locations: [0, 1])!
                ctx.drawLinearGradient(g, start: pt(x1, y1), end: pt(x2, y2), options: [.drawsBeforeStartLocation])
            case .radial(let cx, let cy, let rx, let ry, let feather):
                let f = min(max(feather, 0), 1)
                let g = CGGradient(colorsSpace: gray, colors: [on, on, off] as CFArray, locations: [0, CGFloat(1 - f), 1])!
                ctx.saveGState()
                let c = pt(cx, cy)
                ctx.translateBy(x: c.x, y: c.y)
                ctx.scaleBy(x: max(CGFloat(rx) * W, 0.5), y: max(CGFloat(ry) * H, 0.5))
                ctx.drawRadialGradient(g, startCenter: .zero, startRadius: 0, endCenter: .zero, endRadius: 1, options: [])
                ctx.restoreGState()
            default:
                break
            }
        }
        let cg = ctx.makeImage()!
        return CIImage(cgImage: cg, options: [.colorSpace: NSNull()])
    }

    static func drawStroke(_ s: BrushStroke, in ctx: CGContext, W: CGFloat, H: CGFloat) {
        guard let first = s.points.first else { return }
        let r = max(CGFloat(s.size) * W / 2, 0.5)
        let hard = CGFloat(min(max(s.hardness, 0), 1))
        let flow = CGFloat(min(max(s.flow, 0.01), 1))
        let gray = CGColorSpaceCreateDeviceGray()
        let dab = CGGradient(colorsSpace: gray,
                             colors: [CGColor(gray: 1, alpha: flow), CGColor(gray: 1, alpha: flow), CGColor(gray: 1, alpha: 0)] as CFArray,
                             locations: [0, min(hard, 0.99), 1])!
        let spacing = max(r * (hard > 0.9 ? 0.15 : 0.25), 0.5)
        ctx.saveGState()
        ctx.setAlpha(CGFloat(min(max(s.opacity, 0), 1)))
        ctx.beginTransparencyLayer(auxiliaryInfo: nil)
        func p(_ c: CurvePoint) -> CGPoint { CGPoint(x: CGFloat(c.x) * W, y: (1 - CGFloat(c.y)) * H) }
        func stamp(_ c: CGPoint) {
            ctx.drawRadialGradient(dab, startCenter: c, startRadius: 0, endCenter: c, endRadius: r, options: [])
        }
        var last = p(first)
        stamp(last)
        var carry: CGFloat = 0
        for q in s.points.dropFirst().map(p) {
            let dx = q.x - last.x, dy = q.y - last.y, len = (dx * dx + dy * dy).squareRoot()
            if len == 0 { continue }
            var t = spacing - carry
            while t <= len {
                stamp(CGPoint(x: last.x + dx * t / len, y: last.y + dy * t / len))
                t += spacing
            }
            carry = len - (t - spacing)
            last = q
        }
        ctx.endTransparencyLayer()
        ctx.restoreGState()
    }
}

/// Select Subject's mask, cached per photo state. Apple Vision's foreground mask unless a
/// Select Subject engine (`SubjectEngines`) put another one in for the key: `prime` in memory,
/// or `SubjectMaskStore` on disk for photos.
public enum SubjectMasker {
    private final class Box: NSObject, @unchecked Sendable { let image: CIImage?; init(_ i: CIImage?) { image = i } }
    private static let cache = WorkingSetCache<NSString, Box>(countLimit: 16, keepCount: 8)
    nonisolated(unsafe) private static let ctx = CIContext(options: [.cacheIntermediates: false])

    /// Mask for `base` (any size); `key` identifies the photo and its geometry.
    public static func mask(for base: CIImage, key: String) -> CIImage? {
        let ext = base.extent
        let k = key as NSString
        let m: CIImage?
        if let hit = cache.object(forKey: k) {
            m = hit.image
        } else if let stored = SubjectMaskStore.load(key) {
            m = stored.mask
            cache.setObject(Box(m), forKey: k)
        } else {
            m = compute(base)
            cache.setObject(Box(m), forKey: k)
        }
        guard let m else { return nil }
        return m.transformed(by: CGAffineTransform(scaleX: ext.width / m.extent.width, y: ext.height / m.extent.height))
            .transformed(by: CGAffineTransform(translationX: ext.minX, y: ext.minY))
            .cropped(to: ext)
    }

    /// Makes `mask` (grey, extent at the origin, any size) the subject for `key`.
    public static func prime(_ key: String, _ mask: CIImage) {
        let e = mask.extent
        cache.setObject(Box(mask.transformed(by: CGAffineTransform(translationX: -e.minX, y: -e.minY))), forKey: key as NSString)
    }

    /// Drops the cached subject for `key` (the next render works it out again).
    public static func forget(_ key: String) { cache.removeObject(forKey: key as NSString) }

    /// For tests: what's cached for `key` (nil if nothing, or nothing found).
    static func cached(_ key: String) -> CIImage? { cache.object(forKey: key as NSString)?.image }

    static func compute(_ base: CIImage) -> CIImage? {
        let ext = base.extent
        let s = min(1, 1536 / max(ext.width, ext.height))
        let small = base.transformed(by: CGAffineTransform(scaleX: s, y: s))
        let r = small.extent.integral
        guard let cg = ctx.createCGImage(small, from: r, format: .RGBA8, colorSpace: CGColorSpace(name: CGColorSpace.sRGB)) else { return nil }
        return vision(cg)
    }

    /// Apple Vision's foreground mask for an image: grey (value in r, g, b), extent at the origin,
    /// at the image's size. Nil when there's no subject.
    static func vision(_ cg: CGImage) -> CIImage? {
        let req = VNGenerateForegroundInstanceMaskRequest()
        let handler = VNImageRequestHandler(cgImage: cg, options: [:])
        do {
            try VisionTurn.perform([req], on: handler)
            guard let obs = req.results?.first else { return nil }
            let pb = try obs.generateScaledMaskForImage(forInstances: obs.allInstances, from: handler)
            let mi = CIImage(cvPixelBuffer: pb, options: [.colorSpace: NSNull()])
            // single-channel float → grey in red/green/blue
            let grey = mi.applyingFilter("CIColorMatrix", parameters: [
                "inputRVector": CIVector(x: 1, y: 0, z: 0, w: 0), "inputGVector": CIVector(x: 1, y: 0, z: 0, w: 0),
                "inputBVector": CIVector(x: 1, y: 0, z: 0, w: 0), "inputAVector": CIVector(x: 0, y: 0, z: 0, w: 0),
                "inputBiasVector": CIVector(x: 0, y: 0, z: 0, w: 1),
            ]).cropped(to: mi.extent)   // the bias would otherwise make it infinite
            return grey.transformed(by: CGAffineTransform(translationX: -grey.extent.minX, y: -grey.extent.minY))
        } catch {
            return nil
        }
    }
}
