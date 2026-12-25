import CoreGraphics
import CoreImage
import Foundation
import ImageIO

// Layer masks on documents: which space a mask lives in, turning canvas gestures into mask
// items, rendering a layer's mask onto the canvas, and frozen (raster) image-derived masks.
//
// Spaces (see the design doc's Coordinates):
// - a linked mask on a layer with its own placement (image, paint, shape, paragraph text) is
//   normalised to the layer's untransformed content, so it moves and scales with the layer;
// - unlinked masks, and every mask on a full-canvas layer (adjustment, fill, group), are
//   normalised to the canvas.

/// The space a layer's mask (or an image layer's erase strokes) is normalised to.
public struct DocumentMaskSpace: Equatable, Sendable {
    /// Size of the space in px: the layer's content, or the canvas.
    public let size: CGSize
    /// Mask px (top-left origin, 0…size) → canvas px (top-left origin).
    public let toCanvas: CGAffineTransform
    /// True when the space is the canvas itself.
    public let isCanvas: Bool
    /// A distorted layer (Skew / Distort / Perspective): mask px → canvas px, projective.
    /// `toCanvas` is then the placement's affine part only.
    public private(set) var projective: Matrix3?
    /// A warped layer (Free Transform ▸ Warp, Warp Text): the patch, normalised (uv → warped
    /// content, 0…1), applied before the placement (`projective` is then set too).
    public private(set) var warp: WarpMesh?

    /// The space `layer`'s mask lives in; `linked` overrides the mask's own switch (erase
    /// strokes always use the content).
    public init(layer: DocLayer, canvas: DocCanvas, linked: Bool? = nil) {
        self.init(layer: layer, canvas: canvas, content: layer.contentSize(canvas: canvas), linked: linked)
    }

    /// As above, measuring the content like the compositor does (point text, shapes).
    public init(layer: DocLayer, in doc: PhotonDocument, linked: Bool? = nil) {
        self.init(layer: layer, canvas: doc.canvas, content: DocumentRenderer.contentSize(of: layer, in: doc), linked: linked)
    }

    init(layer: DocLayer, canvas: DocCanvas, content: CGSize, linked: Bool?) {
        let link = linked ?? layer.mask?.linked ?? true
        if link, let t = layer.content.placement, content.width > 1, content.height > 1 {
            self.init(size: content, toCanvas: t.affine(content: content), isCanvas: false)
            if t.isDistorted { projective = t.homography(content: content) }
            if let W = t.warpMesh(content: content) { warp = W; projective = t.homography(content: content) }
        } else {
            self.init(canvas: canvas)
        }
    }

    /// Canvas space.
    public init(canvas: DocCanvas) {
        self.init(size: CGSize(width: canvas.width, height: canvas.height), toCanvas: .identity, isCanvas: true)
    }

    public init(size: CGSize, toCanvas: CGAffineTransform, isCanvas: Bool = false) {
        self.size = size; self.toCanvas = toCanvas; self.isCanvas = isCanvas
    }

    /// A canvas that `H` puts in perspective on another one (Perspective Crop); `near` is the affine map closest to it.
    init(size: CGSize, projective H: Matrix3, near: CGAffineTransform) {
        self.init(size: size, toCanvas: near, isCanvas: false)
        projective = H
    }

    public var fromCanvas: CGAffineTransform { toCanvas.inverted() }

    /// Canvas px per mask px (the geometric mean of the layer's scale).
    public var scale: CGFloat {
        let t = toCanvas
        return max(abs(t.a * t.d - t.b * t.c).squareRoot(), 1e-6)
    }

    /// Canvas px → normalised mask coordinates (0…1, top-left origin).
    public func normalised(_ p: CGPoint) -> CGPoint {
        let q = projective.flatMap { $0.inverse().map(p) } ?? p.applying(fromCanvas)
        let n = CGPoint(x: q.x / size.width, y: q.y / size.height)
        // through a warp: back to the content's own (u, v), by Newton's method on the patch
        if let W = warp { return W.inverse(n) ?? n }
        return n
    }

    /// Normalised mask coordinates → canvas px.
    public func canvasPoint(_ n: CGPoint) -> CGPoint {
        let w = warp.map { $0.point(Double(n.x), Double(n.y)) } ?? n
        let q = CGPoint(x: w.x * size.width, y: w.y * size.height)
        return projective.flatMap { $0.map(q) } ?? q.applying(toCanvas)
    }

    /// A brush diameter in canvas px as `BrushStroke.size` (a fraction of the space's width).
    public func strokeSize(diameter: Double) -> Double {
        diameter / Double(scale) / Double(size.width)
    }

    /// A brush stroke from canvas-px points.
    public func stroke(_ points: [CGPoint], diameter: Double, hardness: Double, flow: Double = 1, opacity: Double = 1) -> BrushStroke {
        BrushStroke(points: points.map { let n = normalised($0); return CurvePoint(n.x, n.y) },
                    size: strokeSize(diameter: diameter), hardness: hardness, flow: flow, opacity: opacity)
    }

    /// A linear gradient fully on at `from`, off at `to` (canvas px).
    public func linear(from a: CGPoint, to b: CGPoint) -> MaskShape {
        let p = normalised(a), q = normalised(b)
        return .linear(x1: p.x, y1: p.y, x2: q.x, y2: q.y)
    }

    /// A circle centred at `center` with `radius` (canvas px), on inside, fading out by `feather` (0…1).
    public func radial(center c: CGPoint, radius: Double, feather: Double) -> MaskShape {
        let n = normalised(c)
        let r = radius / Double(scale)
        return .radial(cx: n.x, cy: n.y, rx: r / Double(size.width), ry: r / Double(size.height), feather: feather)
    }

    /// A canvas-px rectangle as the normalised box (top-left origin) that covers it in this space.
    public func box(_ r: CGRect) -> CGRect {
        let pts = [CGPoint(x: r.minX, y: r.minY), CGPoint(x: r.maxX, y: r.minY),
                   CGPoint(x: r.maxX, y: r.maxY), CGPoint(x: r.minX, y: r.maxY)].map(normalised)
        let xs = pts.map(\.x), ys = pts.map(\.y)
        let x0 = max(0, xs.min()!), y0 = max(0, ys.min()!), x1 = min(1, xs.max()!), y1 = min(1, ys.max()!)
        return CGRect(x: x0, y: y0, width: max(0, x1 - x0), height: max(0, y1 - y0))
    }

    /// Core Image transform (y-up) from this space rendered at `size × k` onto the canvas at `scale`
    /// (y-up, extent origin 0,0).
    public func ciTransform(maskScale k: CGFloat, canvasHeight: CGFloat, scale: CGFloat) -> CGAffineTransform {
        // mask CI px → mask top-left px → canvas top-left px → canvas CI px at `scale`
        let fromCI = CGAffineTransform(a: 1 / k, b: 0, c: 0, d: -1 / k, tx: 0, ty: size.height)
        let toCI = CGAffineTransform(a: scale, b: 0, c: 0, d: -scale, tx: 0, ty: canvasHeight * scale)
        return fromCI.concatenating(toCanvas).concatenating(toCI)
    }

    /// As `ciTransform`, projective, for a distorted layer (nil otherwise).
    public func ciProjective(maskScale k: CGFloat, canvasHeight: CGFloat, scale: CGFloat) -> Matrix3? {
        guard let H = projective else { return nil }
        let fromCI = CGAffineTransform(a: 1 / k, b: 0, c: 0, d: -1 / k, tx: 0, ty: size.height)
        let toCI = CGAffineTransform(a: scale, b: 0, c: 0, d: -scale, tx: 0, ty: canvasHeight * scale)
        return Matrix3(toCI) * H * Matrix3(fromCI)
    }
}

/// Grey mask rasters (white = reveal): the frozen image-derived masks in a package's `masks/`.
/// Stored as DeviceGray PNG, 8 bits or a 16 bits/channel document's 16, and read back without colour management, so values round-trip.
public enum MaskRaster {
    private final class Box: NSObject, @unchecked Sendable { let image: CIImage; init(_ i: CIImage) { image = i } }
    private static let cache = WorkingSetCache<NSString, Box>(countLimit: 64, keepCount: 8)
    nonisolated(unsafe) static let ctx = CIContext(options: [.cacheIntermediates: false, .workingColorSpace: NSNull()])
    /// For 16-bit values: Core Image's usual half floats keep 11 bits. It works in the compositor's
    /// space, so a mask made from a picture's light (a luminance range) reads as it does there.
    nonisolated(unsafe) static let deepContext = CIContext(options: [.cacheIntermediates: false, .workingFormat: CIFormat.RGBAf])

    /// A grey CIImage (value in red) as an 8-bit grey CGImage of its extent.
    public static func cgImage(_ mask: CIImage) -> CGImage? {
        let ext = mask.extent.integral
        let w = Int(ext.width), h = Int(ext.height)
        guard w > 0, h > 0, !ext.isInfinite else { return nil }
        var rgba = [UInt8](repeating: 0, count: w * h * 4)
        ctx.render(mask, toBitmap: &rgba, rowBytes: w * 4, bounds: ext, format: .RGBA8, colorSpace: nil)
        var grey = [UInt8](repeating: 0, count: w * h)
        for i in 0..<(w * h) { grey[i] = rgba[i * 4] }
        guard let provider = CGDataProvider(data: Data(grey) as CFData) else { return nil }
        return CGImage(width: w, height: h, bitsPerComponent: 8, bitsPerPixel: 8, bytesPerRow: w,
                       space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.none.rawValue),
                       provider: provider, decode: nil, shouldInterpolate: true, intent: .defaultIntent)
    }

    /// A grey CGImage as a mask CIImage (value in r, g and b; extent at the origin).
    public static func ciImage(_ cg: CGImage) -> CIImage {
        // expand to RGBA bytes ourselves: CI would otherwise colour-manage a grey image
        let w = cg.width, h = cg.height
        if cg.bitsPerComponent == 16 {
            var v = [UInt16](repeating: 0, count: w * h)
            if let c = CGContext(data: &v, width: w, height: h, bitsPerComponent: 16, bytesPerRow: w * 2, space: LayerRaster.gray,
                                 bitmapInfo: CGImageAlphaInfo.none.rawValue | CGBitmapInfo.byteOrder16Little.rawValue) {
                c.draw(cg.copy(colorSpace: LayerRaster.gray) ?? cg, in: CGRect(x: 0, y: 0, width: w, height: h))
            }
            return SelectionBitmap(width: w, height: h, deep: v).ciImage
        }
        var grey = [UInt8](repeating: 0, count: w * h)
        if let c = CGContext(data: &grey, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w,
                             space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue) {
            c.draw(cg, in: CGRect(x: 0, y: 0, width: w, height: h))
        }
        var rgba = [UInt8](repeating: 255, count: w * h * 4)
        for i in 0..<(w * h) { rgba[i * 4] = grey[i]; rgba[i * 4 + 1] = grey[i]; rgba[i * 4 + 2] = grey[i] }
        return CIImage(bitmapData: Data(rgba), bytesPerRow: w * 4, size: CGSize(width: w, height: h),
                       format: .RGBA8, colorSpace: nil)
    }

    private static let lock = NSLock()
    nonisolated(unsafe) private static var held: [(path: String, image: CIImage)] = []

    /// A mask that is only shown (a stroke under way): it has an id like a stored one, and no file.
    /// The last few are kept.
    public static func hold(_ grey: CIImage, in package: DocumentPackage) -> String {
        let id = "live-\(UUID().uuidString).png"
        lock.lock(); defer { lock.unlock() }
        held.append((package.maskURL(id).path, grey))
        if held.count > 6 { held.removeFirst() }
        return id
    }

    nonisolated(unsafe) private static var pinned: [String: CIImage] = [:]

    /// The same, there until `unpin`: a mask an edit is working from.
    static func pin(_ grey: CIImage, in package: DocumentPackage) -> String {
        let id = "live-\(UUID().uuidString).png"
        lock.lock(); defer { lock.unlock() }
        pinned[package.maskURL(id).path] = grey
        return id
    }

    static func unpin(_ id: String, in package: DocumentPackage) {
        lock.lock(); defer { lock.unlock() }
        pinned[package.maskURL(id).path] = nil
    }

    /// Whether `id` has no file: it can be shown, not kept in a document.
    static func isLive(_ id: String) -> Bool { id.hasPrefix("live-") }

    static func live(_ url: URL) -> CIImage? {
        guard isLive(url.lastPathComponent) else { return nil }
        lock.lock(); defer { lock.unlock() }
        return pinned[url.path] ?? held.last { $0.path == url.path }?.image
    }

    /// Reads a stored mask (cached by path).
    public static func load(_ url: URL) -> CIImage? {
        if let i = live(url) { return i }
        let key = url.path as NSString
        if let hit = cache.object(forKey: key) { return hit.image }
        guard let src = CGImageSourceCreateWithURL(url as CFURL, nil),
              let cg = CGImageSourceCreateImageAtIndex(src, 0, nil) else { return nil }
        let img = ciImage(cg)
        cache.setObject(Box(img), forKey: key)
        return img
    }
}

extension DocumentPackage {
    /// A frozen mask from `masks/`, or nil if it's missing.
    /// (in its place, when it moved with its space: MaskRasterPlacement.swift).
    public func maskImage(_ id: String) -> CIImage? {
        MaskRaster.load(maskURL(MaskRasterPlacement.file(id))).map { MaskRasterPlacement.place($0, id) }
    }

    /// Freezes a grey mask image into `masks/` and returns its id for `MaskShape.raster`.
    public func freezeMask(_ grey: CIImage) throws -> String {
        if deepMasks {
            let ext = grey.extent.integral
            let v = SelectionBitmap(grey.transformed(by: CGAffineTransform(translationX: -ext.minX, y: -ext.minY)), width: Int(ext.width), height: Int(ext.height), deep: true)
            guard let cg = v.cgImage else { throw DocumentError.unreadable(directory, "can't make the mask image") }
            return try addMask(cg)
        }
        guard let cg = MaskRaster.cgImage(grey) else { throw DocumentError.unreadable(directory, "can't make the mask image") }
        return try addMask(cg)
    }
}

public enum DocumentMasks {
    /// Longest edge frozen AI masks are stored at.
    public static var frozenMaxEdge: CGFloat = 2048

    /// Runs an image-derived mask (subject, sky, background, people, object) on `base`; the result
    /// is grey with `base`'s extent. Black if nothing was found.
    public static func compute(_ shape: MaskShape, base: CIImage, key: String) -> CIImage {
        let ext = base.extent
        switch shape {
        case .subject:
            return SubjectMasker.mask(for: base, key: key) ?? CIImage(color: .black).cropped(to: ext)
        case .sky, .background, .people, .object:
            return AIMasks.render(shape, base: base, key: key)
        default:
            return MaskRenderer.render(Mask(base: 0, items: [MaskItem(.add, shape)]), base: base, subject: nil)
        }
    }

    /// Computes `shape` on `base` (scaled to at most `frozenMaxEdge`) and stores it in the package.
    /// Returns the raster id. `base` is in the mask's own space (its extent is the whole space).
    public static func freeze(_ shape: MaskShape, base: CIImage, key: String, into package: DocumentPackage) throws -> String {
        let ext = base.extent
        let k = min(1, frozenMaxEdge / max(ext.width, ext.height))
        let small = base.transformed(by: CGAffineTransform(translationX: -ext.minX, y: -ext.minY).concatenating(CGAffineTransform(scaleX: k, y: k)))
        let r = CGRect(x: 0, y: 0, width: (ext.width * k).rounded(), height: (ext.height * k).rounded())
        let m = compute(shape, base: small.cropped(to: r), key: key).cropped(to: r)
        return try package.freezeMask(m)
    }

    /// Whether a shape reads Select Subject's subject (Select Subject, Select Background).
    public static func usesSubject(_ shape: MaskShape) -> Bool {
        switch shape { case .subject, .background: true; default: false }
    }

    /// `compute`, with the subject from the chosen Select Subject engine (cloud or model) for
    /// shapes that read it. Returns the mask and a notice for the user (a fallback, a missing setup).
    public static func compute(_ shape: MaskShape, base: CIImage, key: String, subject choice: SubjectEngineChoice) async -> (CIImage, String?) {
        var notice: String?
        if usesSubject(shape) { notice = await SubjectMasker.prepare(base: base, key: key, choice: choice).notice }
        let m = compute(shape, base: base, key: key)
        if usesSubject(shape) { SubjectMasker.forget(key) }      // one-off keys: don't keep them around
        return (m, notice)
    }

    /// `freeze`, with the subject from the chosen Select Subject engine.
    public static func freeze(_ shape: MaskShape, base: CIImage, key: String, into package: DocumentPackage,
                              subject choice: SubjectEngineChoice) async throws -> (String, String?) {
        let ext = base.extent
        let k = min(1, frozenMaxEdge / max(ext.width, ext.height))
        let small = base.transformed(by: CGAffineTransform(translationX: -ext.minX, y: -ext.minY).concatenating(CGAffineTransform(scaleX: k, y: k)))
        let r = CGRect(x: 0, y: 0, width: (ext.width * k).rounded(), height: (ext.height * k).rounded())
        let (m, notice) = await compute(shape, base: small.cropped(to: r), key: key, subject: choice)
        return (try package.freezeMask(m.cropped(to: r)), notice)
    }

    /// A layer's mask rendered on the canvas: grey (value in red), extent (0, 0, canvas × scale),
    /// Core Image's y-up. Linked masks on placed layers are rendered in the layer's own space and
    /// mapped through its transform; outside the layer's content the mask reveals.
    ///
    /// - Parameter base: what image-reading items (luminance, colour range, subject) look at, on the
    ///   canvas at `scale` (the layer's own pixels for image layers, the composite below otherwise).
    public static func render(_ lm: LayerMask, layer: DocLayer, canvas: DocCanvas, scale: CGFloat,
                              base: CIImage?, package: DocumentPackage?, key: String = "") -> CIImage {
        let canvasRect = CGRect(x: 0, y: 0, width: CGFloat(canvas.width) * scale, height: CGFloat(canvas.height) * scale)
        let space = DocumentMaskSpace(layer: layer, canvas: canvas, linked: lm.linked)
        let rasters: ((String) -> CIImage?)? = package.map { p in { p.maskImage($0) } }
        var out: CIImage
        if space.isCanvas {
            let b = base?.cropped(to: canvasRect) ?? CIImage(color: .black).cropped(to: canvasRect)
            let src = b.extent.isEmpty ? CIImage(color: .black).cropped(to: canvasRect) : b
            out = MaskRenderer.render(lm.mask, base: src, subject: { SubjectMasker.mask(for: src, key: key) }, key: key, rasters: rasters)
        } else {
            // the mask at about the resolution it lands on the canvas
            let k = min(max(space.scale * scale, 0.01), MaskRenderer.maxBitmapEdge / max(space.size.width, space.size.height))
            let maskRect = CGRect(x: 0, y: 0, width: max(1, (space.size.width * k).rounded()), height: max(1, (space.size.height * k).rounded()))
            let toCanvas = space.ciTransform(maskScale: k, canvasHeight: CGFloat(canvas.height), scale: scale)
            if let W = space.warp, let H = space.projective {
                // a warped layer: through its patch, then its placement (black outside it)
                let toCI = CGAffineTransform(a: scale, b: 0, c: 0, d: -scale, tx: 0, ty: CGFloat(canvas.height) * scale)
                let P = Matrix3(toCI) * H
                let Wpx = W.scaled(to: space.size)
                // uv → mask CI px (y up)
                let uvToMask = CGAffineTransform(a: space.size.width * k, b: 0, c: 0, d: -space.size.height * k, tx: 0, ty: space.size.height * k)
                let src = base.map { DocPatchWarp.pull($0, mesh: Wpx, destToUV: uvToMask.inverted(), contentToSource: P, extent: maskRect) }
                    ?? CIImage(color: .black).cropped(to: maskRect)
                let m = MaskRenderer.render(lm.mask, base: src, subject: { SubjectMasker.mask(for: src, key: key) }, key: key, rasters: rasters)
                out = DocPatchWarp.apply(m.clampedToExtent(), mesh: Wpx, uvToSource: uvToMask, contentToOutput: P,
                                         domain: CGRect(x: 0, y: 0, width: 1, height: 1), extent: canvasRect, sourceRect: maskRect)
                    .composited(over: CIImage(color: .black)).cropped(to: canvasRect)
                if lm.feather > 0 {
                    out = out.clampedToExtent().applyingGaussianBlur(sigma: lm.feather * Double(scale)).cropped(to: canvasRect)
                }
                return out
            }
            if let P = space.ciProjective(maskScale: k, canvasHeight: CGFloat(canvas.height), scale: scale) {
                // a distorted layer: through its homography (black outside its quad)
                let src = base.map { DocWarp.apply($0, P.inverse(), extent: maskRect) } ?? CIImage(color: .black).cropped(to: maskRect)
                let m = MaskRenderer.render(lm.mask, base: src, subject: { SubjectMasker.mask(for: src, key: key) }, key: key, rasters: rasters)
                out = DocWarp.apply(m.clampedToExtent(), P, extent: canvasRect, sourceRect: maskRect)
                    .composited(over: CIImage(color: .black)).cropped(to: canvasRect)
                if lm.feather > 0 {
                    out = out.clampedToExtent().applyingGaussianBlur(sigma: lm.feather * Double(scale)).cropped(to: canvasRect)
                }
                return out
            }
            let src: CIImage
            if let base {
                src = TurnedPicture.place(base, toCanvas.inverted(), extent: maskRect)
            } else {
                src = CIImage(color: .black).cropped(to: maskRect)
            }
            let m = MaskRenderer.render(lm.mask, base: src, subject: { SubjectMasker.mask(for: src, key: key) }, key: key, rasters: rasters)
            // Outside the content: reveal (the layer has no pixels there anyway). The mask's own
            // kernels are opaque everywhere once Core Image moves the transform into them, so
            // the content's outline is its own plain image, used as the blend mask.
            let region = CIImage(color: .white).cropped(to: maskRect).transformed(by: toCanvas)
            out = TurnedPicture.place(m, toCanvas, extent: canvasRect).applyingFilter("CIBlendWithMask", parameters: [
                kCIInputBackgroundImageKey: CIImage(color: .white),
                kCIInputMaskImageKey: region.composited(over: CIImage(color: .black)),
            ]).cropped(to: canvasRect)
        }
        if lm.feather > 0 {
            out = out.clampedToExtent().applyingGaussianBlur(sigma: lm.feather * Double(scale)).cropped(to: canvasRect)
        }
        return out
    }

    /// Photoshop's grey for a colour: what Brush paints on a mask.
    public static func grey(_ c: RGB) -> Double { 0.2126 * c.r + 0.7152 * c.g + 0.0722 * c.b }

    /// How a brush or gradient in colour `c` paints a mask: white reveals, black hides; greys
    /// paint the nearer of the two at partial strength.
    public static func paint(_ c: RGB) -> (op: MaskOp, strength: Double) {
        let g = grey(c)
        return g >= 0.5 ? (.add, g) : (.subtract, 1 - g)
    }

    /// Adds a gradient item drawn from `from` (foreground) to `to` (background). On a mask with no
    /// items yet, the mask's base becomes the background grey first, so the result matches
    /// Photoshop's gradient (foreground at the start, background at the end).
    public static func appendGradient(_ shape: MaskShape, foreground: RGB, background: RGB, to m: inout Mask) {
        let f = grey(foreground), b = grey(background)
        if m.items.isEmpty { m.base = b; m.invert = false } else { m = m.withoutInvert }
        // the item is on at the start: paint toward the foreground there
        let op: MaskOp = f > b ? .add : f < b ? .subtract : paint(foreground).op
        m.items.append(MaskItem(op, shape))
    }
}

extension DocumentMasks {
    nonisolated(unsafe) static let sampleContext = CIContext(options: [.cacheIntermediates: false])

    /// The average colour of `img` in a `radius` px square around `p` (Core Image coordinates),
    /// gamma-encoded like the colour-range kernel expects.
    public static func sampleColor(_ img: CIImage, at p: CGPoint, radius: CGFloat = 3) -> RGB {
        let r = CGRect(x: p.x - radius, y: p.y - radius, width: 2 * radius + 1, height: 2 * radius + 1).intersection(img.extent)
        guard !r.isEmpty else { return .white }
        let f = CIFilter(name: "CIAreaAverage")!
        f.setValue(img, forKey: kCIInputImageKey)
        f.setValue(CIVector(cgRect: r), forKey: kCIInputExtentKey)
        var px = [Float](repeating: 0, count: 4)
        sampleContext.render(f.outputImage!, toBitmap: &px, rowBytes: 16, bounds: CGRect(x: 0, y: 0, width: 1, height: 1),
                             format: .RGBAf, colorSpace: CGColorSpace(name: CGColorSpace.linearSRGB)!)
        func enc(_ v: Float) -> Double { pow(min(max(Double(v), 0), 1), 1 / 2.2) }
        return RGB(enc(px[0]), enc(px[1]), enc(px[2]))
    }

    /// True if rendering `m` needs the image under it (luminance, colour range, live AI items).
    public static func readsImage(_ m: Mask) -> Bool {
        m.items.contains { item in
            switch item.shape {
            case .stroke, .linear, .radial, .path, .raster: false
            default: true
            }
        }
    }
}
