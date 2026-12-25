import CoreGraphics
import CoreImage
import Foundation
import Vision

/// Turns a `Mask` into a grey CIImage (value in red) covering a given extent.
public enum MaskRenderer {
    /// Longest edge of the bitmap vector items are drawn at.
    public static var maxBitmapEdge: CGFloat = 4096

    /// (Core Image doesn't give the bitmap back.)
    private final class Box: NSObject, @unchecked Sendable {
        let image: CIImage, bitmap: CGImage
        var cost: Int { bitmap.bytesPerRow * bitmap.height }
        init(_ b: CGImage) { bitmap = b; image = CIImage(cgImage: b, options: [.colorSpace: NSNull()]) }
    }
    private static let cache = WorkingSetCache<NSString, Box>(countLimit: 64, costLimit: 700 << 20, keepCount: 16, keepCost: 300 << 20)
    private static let wanted = WantedTwice()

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
        /// `a` joins the mask the way `item` says.
        func join(_ a: CIImage, _ item: MaskItem) {
            m = combine(m, item.inverted ? inverse(a) : a, subtract: item.op == .subtract)
        }
        func flush() {
            guard let first = batch.first else { return }
            if first.inverted { brush(batch, extent: ext).map { join($0, first) } } else { join(vector(batch, extent: ext), first) }
            batch = []
        }
        /// Whether a drawn item can go with those before it: they add, or they subtract; inverted
        /// strokes are one brush, and other inverted shapes stand alone.
        func continues(_ item: MaskItem) -> Bool {
            guard let last = batch.last else { return true }
            return item.inverted ? item.continuesBrush(of: last) : last.op == item.op && !last.inverted
        }
        for item in mask.items {
            switch item.shape {
            case .stroke, .linear, .radial, .path:
                if !continues(item) { flush() }
                batch.append(item)
            case .subject:
                flush()
                if let s = subject?() { join(s, item) }
            case .luminance(let lo, let hi, let feather):
                flush()
                let a = AdjustKernels.color("lumaMask").apply(extent: ext, arguments: [base, lo, hi, feather]) ?? m
                join(a, item)
            case .colorRange(let c, let range):
                flush()
                let a = AdjustKernels.color("colorRangeMask").apply(
                    extent: ext, arguments: [base, CIVector(x: c.r, y: c.g, z: c.b), range]) ?? m
                join(a, item)
            case .sky, .background, .people, .object:
                flush()
                join(AIMasks.render(item.shape, base: base, key: key), item)
            case .raster(let id):
                flush()
                if let r = rasters?(id), r.extent.width > 0, r.extent.height > 0 {
                    // clamped: stretching blends the outermost pixels with what is past them, which is nothing
                    let fitted = r.clampedToExtent().transformed(by: CGAffineTransform(translationX: -r.extent.minX, y: -r.extent.minY)
                        .concatenating(CGAffineTransform(scaleX: ext.width / r.extent.width, y: ext.height / r.extent.height))
                        .concatenating(CGAffineTransform(translationX: ext.minX, y: ext.minY))).cropped(to: ext)
                    join(fitted, item)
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

    static func inverse(_ a: CIImage) -> CIImage {
        AdjustKernels.color("maskFinish").apply(extent: a.extent, arguments: [a, 1.0, 1.0]) ?? a
    }

    /// Inverted items drawn together: one shape, or a brush's strokes with what its eraser took away
    /// (nil: only erasing, which is no brush at all).
    static func brush(_ items: [MaskItem], extent: CGRect) -> CIImage? {
        guard let start = items.firstIndex(where: { !$0.erases }) else { return nil }
        var out: CIImage?, rest = items[start...]
        while let first = rest.first {
            let run = rest.prefix { $0.erases == first.erases }
            let v = vector(Array(run), extent: extent)
            out = out.map { combine($0, v, subtract: first.erases) } ?? v
            rest = rest.dropFirst(run.count)
        }
        return out
    }

    /// Draws strokes and gradients (white with alpha over black) at bitmap resolution, scaled to `extent`.
    static func vector(_ items: [MaskItem], extent: CGRect) -> CIImage {
        let k = min(1, maxBitmapEdge / max(extent.width, extent.height))
        let w = max(1, Int((extent.width * k).rounded())), h = max(1, Int((extent.height * k).rounded()))
        func key(_ items: ArraySlice<MaskItem>) -> NSString {
            var hasher = Hasher()
            hasher.combine(items); hasher.combine(w); hasher.combine(h)
            return "\(hasher.finalize())" as NSString
        }
        let k0 = key(items[...])
        let img: CIImage
        if let hit = cache.object(forKey: k0) {
            img = hit.image
        } else {
            // a stroke on top of what was drawn already (being painted, or just added): start there
            var before: CGImage?
            if items.count > 1, case .stroke? = items.last?.shape {
                let k = key(items.dropLast())
                before = cache.object(forKey: k)?.bitmap
                if before == nil, wanted.again(k.hash) {
                    let b = bitmap(Array(items.dropLast()), w: w, h: h)
                    let kept = Box(b)
                    cache.setObject(kept, forKey: k, cost: kept.cost)
                    before = b
                }
            }
            let b = Box(bitmap(items, w: w, h: h, after: before))
            img = b.image
            cache.setObject(b, forKey: k0, cost: b.cost)
        }
        let sx = extent.width / CGFloat(w), sy = extent.height / CGFloat(h)
        return img.transformed(by: CGAffineTransform(scaleX: sx, y: sy)
            .concatenating(CGAffineTransform(translationX: extent.minX, y: extent.minY)))
            .cropped(to: extent)
    }

    /// Exposed for tests: the raw bitmap (top-left coordinates in `items`, y-up CIImage out).
    static func draw(_ items: [MaskItem], w: Int, h: Int) -> CIImage {
        CIImage(cgImage: bitmap(items, w: w, h: h), options: [.colorSpace: NSNull()])
    }

    /// `after`: the same items without the last, already drawn.
    static func bitmap(_ items: [MaskItem], w: Int, h: Int, after: CGImage? = nil) -> CGImage {
        // 16 bits under a gradient or a soft brush: in 8 its 256 steps show as bands in a smooth sky
        let deep = items.contains {
            switch $0.shape {
            case .linear, .radial: true
            case .stroke(let s): s.hardness < 1 || s.flow < 1 || s.opacity < 1 || s.brush != nil
            default: false
            }
        }
        let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: deep ? 16 : 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceGray(),
                            bitmapInfo: CGImageAlphaInfo.none.rawValue | (deep ? CGBitmapInfo.byteOrder16Little.rawValue : 0))!
        ctx.setFillColor(gray: 0, alpha: 1)
        ctx.fill(CGRect(x: 0, y: 0, width: w, height: h))
        let W = CGFloat(w), H = CGFloat(h)
        func pt(_ x: Double, _ y: Double) -> CGPoint { CGPoint(x: CGFloat(x) * W, y: (1 - CGFloat(y)) * H) }
        let gray = CGColorSpaceCreateDeviceGray()
        let on = CGColor(gray: 1, alpha: 1), off = CGColor(gray: 1, alpha: 0)

        if let after { ctx.interpolationQuality = .none; ctx.draw(after, in: CGRect(x: 0, y: 0, width: w, height: h)) }
        for item in after == nil ? items[...] : items.suffix(1) {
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
                drawStroke(s, in: ctx, W: W, H: H, deep: deep)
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
        return ctx.makeImage()!
    }

    static func drawStroke(_ s: BrushStroke, in ctx: CGContext, W: CGFloat, H: CGFloat, deep: Bool = false) {
        let box = PaintRaster.box(PaintStroke(stroke: s, color: .black), W: W, H: H).intersection(CGRect(x: 0, y: 0, width: W, height: H))
        let look = StrokeCoverage.Look(size: s.size, hardness: s.hardness, flow: s.flow, opacity: s.opacity, deep: deep, W: W, H: H)
        let made = s.brush == nil ? StrokeCoverage.image(points: s.points, pressures: nil, look: look, box: box)
            : PaintRaster.brushed(PaintStroke(stroke: s, color: .black, pressures: s.pen?.pressure), box: box, W: W, H: H, deep: deep)?.mask
        guard let c = made else { return }
        ctx.saveGState()
        ctx.interpolationQuality = .none
        // white over the mask by the coverage: 1 − (1 − mask)(1 − coverage). (Not a clip: Core
        // Graphics misreads a 16-bit picture as one.)
        ctx.setBlendMode(.screen)
        ctx.draw(c, in: box)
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
