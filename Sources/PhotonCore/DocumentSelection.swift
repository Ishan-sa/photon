import CoreGraphics
import CoreImage
import Foundation

// Selections on documents: a `Mask` normalised to the canvas (0…1, top-left origin), base 0 =
// nothing selected. Combining, inverting, moving and mapping them; rendering them to grey
// rasters; freezing rasters into the package; bounds. Shared by the selection tools, Magic Wand /
// Quick Selection / Color Range and the Select menu.
//
// Mask algebra (the `maskCombine` kernel): add = m + a(1 − m), subtract = m(1 − a). With it the
// complement of a mask is exactly the same items with the base and every op flipped. An inverted item
// is 1 − a: subtracting it is m·a, an intersection.

/// How a new selection combines with the current one (⇧ add, ⌥ subtract, ⇧⌥ intersect).
public enum SelectionOp: String, CaseIterable, Codable, Sendable {
    case replace, add, subtract, intersect

    /// The op for modifier keys held when a selection gesture starts (nil = the tool's own mode).
    public static func from(shift: Bool, option: Bool) -> SelectionOp? {
        switch (shift, option) {
        case (true, true): .intersect
        case (true, false): .add
        case (false, true): .subtract
        default: nil
        }
    }
}

/// A grey bitmap, row 0 at the top (selection rasters, channels, contours, bounds): 8 bits per pixel,
/// and in a 16 bits/channel document the 16-bit values they are rounded from.
public struct SelectionBitmap: Equatable, Sendable {
    public var width: Int
    public var height: Int
    /// 0…255. Changing them drops the 16-bit values: what's left is 8 bits.
    public var pixels: [UInt8] { didSet { deep = nil } }
    /// 0…65535, when the bitmap has them.
    public private(set) var deep: [UInt16]?

    public init(width: Int, height: Int, deep: [UInt16]) {
        self.width = width; self.height = height; self.deep = deep
        pixels = deep.map { UInt8((UInt32($0) + 128) / 257) }
    }

    public init(width: Int, height: Int, pixels: [UInt8]) {
        self.width = width; self.height = height; self.pixels = pixels
    }

    public init(width: Int, height: Int, value: UInt8 = 0) {
        self.init(width: width, height: height, pixels: [UInt8](repeating: value, count: max(0, width * height)))
    }

    public subscript(x: Int, y: Int) -> UInt8 { pixels[y * width + x] }

    /// Renders a grey CIImage (value in red; Core Image's y-up, extent at the origin) of `width`×`height`,
    /// with 16-bit values when `deep`.
    public init(_ grey: CIImage, width: Int, height: Int, deep: Bool = false) {
        let w = max(1, width), h = max(1, height)
        if deep {
            var f = [Float](repeating: 0, count: w * h)
            MaskRaster.deepContext.render(grey, toBitmap: &f, rowBytes: w * 4, bounds: CGRect(x: 0, y: 0, width: w, height: h), format: .Rf, colorSpace: nil)
            self.init(width: w, height: h, floats: f)
            return
        }
        var rgba = [UInt8](repeating: 0, count: w * h * 4)
        MaskRaster.ctx.render(grey, toBitmap: &rgba, rowBytes: w * 4, bounds: CGRect(x: 0, y: 0, width: w, height: h),
                              format: .RGBA8, colorSpace: nil)
        var g = [UInt8](repeating: 0, count: w * h)
        // CI's bitmap rows come out top row first
        for i in 0..<(w * h) { g[i] = rgba[i * 4] }
        self.init(width: w, height: h, pixels: g)
    }

    /// Values 0…1 with 16 bits.
    init(width: Int, height: Int, floats: [Float]) {
        self.init(width: width, height: height, deep: floats.map { UInt16((min(max($0, 0), 1) * 65535).rounded()) })
    }

    /// The part in `r` (whole px, from the top left, inside the bitmap).
    public func cropped(_ r: CGRect) -> SelectionBitmap {
        let x = Int(r.minX), w = Int(r.width)
        func part<T>(_ v: [T]) -> [T] {
            var out: [T] = []
            out.reserveCapacity(w * Int(r.height))
            for y in Int(r.minY)..<Int(r.maxY) { out += v[(y * width + x)..<(y * width + x + w)] }
            return out
        }
        if let deep { return SelectionBitmap(width: w, height: Int(r.height), deep: part(deep)) }
        return SelectionBitmap(width: w, height: Int(r.height), pixels: part(pixels))
    }

    /// The 16-bit values: its own, or the 8-bit ones spread out.
    var wide: [UInt16] { deep ?? pixels.map { UInt16($0) * 257 } }

    /// White for black.
    public var inverted: SelectionBitmap {
        if let deep { return SelectionBitmap(width: width, height: height, deep: deep.map { 65535 - $0 }) }
        return SelectionBitmap(width: width, height: height, pixels: pixels.map { 255 - $0 })
    }

    /// The one value every pixel has, if they're all alike (0…1).
    var uniform: Double? {
        if let deep { return deep.first.flatMap { f in deep.contains { $0 != f } ? nil : Double(f) / 65535 } }
        return pixels.first.flatMap { f in pixels.contains { $0 != f } ? nil : Double(f) / 255 }
    }

    /// `self` over `under` as much as `cover` has (all the same size), with 16 bits when either has them.
    func laid(over under: SelectionBitmap, by cover: SelectionBitmap) -> SelectionBitmap {
        if deep != nil || under.deep != nil {
            var out = under.wide
            let a = wide, m = cover.wide
            for i in out.indices where m[i] > 0 {
                let k = Int(m[i]), over = Int(a[i]) * k, below = Int(out[i]) * (65535 - k)
                out[i] = UInt16((over + below + 32767) / 65535)
            }
            return SelectionBitmap(width: width, height: height, deep: out)
        }
        var out = under
        for i in out.pixels.indices where cover.pixels[i] > 0 {
            let a = Int(cover.pixels[i])
            out.pixels[i] = UInt8((Int(pixels[i]) * a + Int(out.pixels[i]) * (255 - a) + 127) / 255)
        }
        return out
    }

    /// As a grey CGImage (for `DocumentPackage.addMask`): 16 bits when it has them, else 8.
    public var cgImage: CGImage? {
        if let deep, width > 0, height > 0, let provider = CGDataProvider(data: deep.withUnsafeBytes { Data($0) } as CFData) {
            return CGImage(width: width, height: height, bitsPerComponent: 16, bitsPerPixel: 16, bytesPerRow: width * 2,
                           space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.none.rawValue | CGBitmapInfo.byteOrder16Little.rawValue),
                           provider: provider, decode: nil, shouldInterpolate: true, intent: .defaultIntent)
        }
        guard width > 0, height > 0, let provider = CGDataProvider(data: Data(pixels) as CFData) else { return nil }
        return CGImage(width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 8, bytesPerRow: width,
                       space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.none.rawValue),
                       provider: provider, decode: nil, shouldInterpolate: true, intent: .defaultIntent)
    }

    /// As a grey CIImage (value in r, g, b; y-up; extent at the origin).
    public var ciImage: CIImage {
        if let deep {
            return CIImage(bitmapData: deep.withUnsafeBytes { Data($0) }, bytesPerRow: width * 2, size: CGSize(width: width, height: height), format: .L16, colorSpace: nil)
        }
        var rgba = [UInt8](repeating: 255, count: width * height * 4)
        for i in 0..<(width * height) { let v = pixels[i]; rgba[i * 4] = v; rgba[i * 4 + 1] = v; rgba[i * 4 + 2] = v }
        return CIImage(bitmapData: Data(rgba), bytesPerRow: width * 4, size: CGSize(width: width, height: height),
                       format: .RGBA8, colorSpace: nil)
    }

    /// True if no pixel reaches `threshold`.
    public func isEmpty(threshold: UInt8 = 128) -> Bool { !pixels.contains { $0 >= threshold } }

    /// Bounds of the pixels at or above `threshold`, in bitmap px (top-left origin); nil if none.
    public func bounds(threshold: UInt8 = 1) -> CGRect? {
        var x0 = width, y0 = height, x1 = -1, y1 = -1
        for y in 0..<height {
            let row = y * width
            var first = -1, last = -1
            for x in 0..<width where pixels[row + x] >= threshold {
                if first < 0 { first = x }
                last = x
            }
            if first >= 0 {
                x0 = min(x0, first); x1 = max(x1, last)
                y0 = min(y0, y); y1 = y
            }
        }
        guard x1 >= x0, y1 >= y0 else { return nil }
        return CGRect(x: x0, y: y0, width: x1 - x0 + 1, height: y1 - y0 + 1)
    }
}

public enum DocumentSelection {
    /// Longest edge of the rasters selections are combined, feathered and frozen at.
    public static var rasterMaxEdge: CGFloat = 4096

    // MARK: Simple masks

    /// Select ▸ All.
    public static var all: Mask { Mask(base: 1) }

    /// A filled outline (canvas px, top-left origin) as a selection.
    public static func path(_ v: VectorPath, canvas: CGSize) -> Mask {
        Mask(base: 0, items: [MaskItem(.add, .path(normalise(v, canvas: canvas)))])
    }

    public static func rect(_ r: CGRect, canvas: CGSize) -> Mask { path(.rectangle(r.standardized), canvas: canvas) }
    public static func ellipse(_ r: CGRect, canvas: CGSize) -> Mask { path(.ellipse(in: r.standardized), canvas: canvas) }
    public static func polygon(_ pts: [CGPoint], canvas: CGSize) -> Mask { path(.polygon(pts), canvas: canvas) }

    /// Canvas px → canvas-normalised.
    public static func normalise(_ v: VectorPath, canvas: CGSize) -> VectorPath {
        v.applying(CGAffineTransform(scaleX: 1 / max(canvas.width, 1), y: 1 / max(canvas.height, 1)))
    }

    // MARK: Kinds

    /// Every item is drawn from geometry (no pixels read, nothing frozen).
    public static func isVector(_ m: Mask) -> Bool {
        m.items.allSatisfy { item in
            switch item.shape {
            case .path, .stroke, .linear, .radial: true
            default: false
            }
        }
    }

    /// Only filled outlines: the marching ants can be drawn straight from the paths.
    public static func isPathOnly(_ m: Mask) -> Bool {
        m.items.allSatisfy { if case .path = $0.shape { return !$0.inverted }; return false }
    }

    /// Base 0, no invert, every item adds: a plain union of shapes that can join another mask item by item.
    public static func isUnion(_ m: Mask) -> Bool {
        m.base <= 0 && !m.invert && m.density >= 1 && m.items.allSatisfy { $0.op == .add && !$0.inverted }
    }

    /// The everything-selected mask.
    public static func isAll(_ m: Mask) -> Bool { m.base >= 1 && m.items.isEmpty && !m.invert && m.density >= 1 }

    /// Ids of the frozen rasters a selection uses.
    public static func rasterIDs(_ m: Mask) -> [String] {
        m.items.compactMap { if case .raster(let id) = $0.shape { return id }; return nil }
    }

    // MARK: Inverse, combine, move

    /// Select ▸ Inverse: exact under the mask algebra (base and ops flipped).
    public static func inverse(_ m: Mask) -> Mask {
        if m.invert { var o = m; o.invert = false; return o }
        var o = m
        o.base = 1 - m.base
        o.items = m.items.map(\.flipped)
        return o
    }

    public enum Combined: Equatable, Sendable {
        /// The result as mask items (nil = nothing selected).
        case mask(Mask?)
        /// Needs rendering both and combining pixels (`combineImage`).
        case raster
    }

    /// Combines selections item by item where the algebra allows; `.raster` where it doesn't.
    public static func combine(_ a: Mask?, _ b: Mask, op: SelectionOp) -> Combined {
        switch op {
        case .replace:
            return .mask(b)
        case .add:
            guard let a else { return .mask(b) }
            if isAll(a) || isAll(b) { return .mask(all) }
            guard !a.invert, a.density >= 1, isUnion(b) else { return .raster }
            var o = a
            o.items += b.items
            return .mask(o)
        case .subtract:
            guard let a else { return .mask(nil) }
            if isAll(b) { return .mask(nil) }
            guard !a.invert, a.density >= 1, isUnion(b) else { return .raster }
            var o = a
            o.items += b.items.map { MaskItem(.subtract, $0.shape) }
            return .mask(o)
        case .intersect:
            guard let a else { return .mask(nil) }
            if isAll(a) { return .mask(b) }
            if isAll(b) { return .mask(a) }
            return .raster
        }
    }

    /// Moved by `dx`, `dy` canvas px; nil when it holds frozen rasters (those are re-rendered).
    public static func translated(_ m: Mask, dx: Double, dy: Double, canvas: CGSize) -> Mask? {
        guard isVector(m) else { return nil }
        let tx = dx / Double(max(canvas.width, 1)), ty = dy / Double(max(canvas.height, 1))
        var o = m
        o.items = m.items.map { item in
            switch item.shape {
            case .path(let v): return item.with(.path(v.applying(CGAffineTransform(translationX: tx, y: ty))))
            case .stroke(var s):
                s.points = s.points.map { CurvePoint($0.x + tx, $0.y + ty) }
                return item.with(.stroke(s))
            case .linear(let x1, let y1, let x2, let y2):
                return item.with(.linear(x1: x1 + tx, y1: y1 + ty, x2: x2 + tx, y2: y2 + ty))
            case .radial(let cx, let cy, let rx, let ry, let f):
                return item.with(.radial(cx: cx + tx, cy: cy + ty, rx: rx, ry: ry, feather: f))
            default: return item
            }
        }
        return o
    }

    /// The selection normalised to another space (a layer's content, for a linked mask or a paint
    /// layer's fill); nil when it holds rasters (render it in that space instead).
    public static func mapped(_ m: Mask, canvas: CGSize, to space: DocumentMaskSpace) -> Mask? {
        if space.isCanvas { return m }
        guard isVector(m) else { return nil }
        if space.isBent {
            // a distorted layer: its outline maps through the bend; the rest (and a warp) is redrawn in it
            guard space.warp == nil, isPathOnly(m) else { return nil }
            var o = m
            o.items = m.items.map { item in
                guard case .path(let v) = item.shape else { return item }
                return item.with(space.shape(canvasPath: v.applying(CGAffineTransform(scaleX: canvas.width, y: canvas.height))))
            }
            return o
        }
        // canvas-normalised → canvas px → space px → space-normalised
        let t = CGAffineTransform(scaleX: canvas.width, y: canvas.height)
            .concatenating(space.fromCanvas)
            .concatenating(CGAffineTransform(scaleX: 1 / max(space.size.width, 1), y: 1 / max(space.size.height, 1)))
        func pt(_ x: Double, _ y: Double) -> CGPoint { CGPoint(x: x, y: y).applying(t) }
        // lengths along x in canvas widths → space widths
        let lx = Double(canvas.width) / Double(space.scale) / Double(max(space.size.width, 1))
        let ly = Double(canvas.height) / Double(space.scale) / Double(max(space.size.height, 1))
        var o = m
        o.items = m.items.map { item in
            switch item.shape {
            case .path(let v): return item.with(.path(v.applying(t)))
            case .stroke(var s):
                s.points = s.points.map { let p = pt($0.x, $0.y); return CurvePoint(p.x, p.y) }
                s.size *= lx
                return item.with(.stroke(s))
            case .linear(let x1, let y1, let x2, let y2):
                let a = pt(x1, y1), b = pt(x2, y2)
                return item.with(.linear(x1: a.x, y1: a.y, x2: b.x, y2: b.y))
            case .radial(let cx, let cy, let rx, let ry, let f):
                let c = pt(cx, cy)
                return item.with(.radial(cx: c.x, cy: c.y, rx: rx * lx, ry: ry * ly, feather: f))
            default: return item
            }
        }
        return o
    }

    // MARK: Rasters

    /// Raster size for a canvas, the long edge at most `maxEdge`.
    public static func rasterSize(canvas: CGSize, maxEdge: CGFloat = rasterMaxEdge) -> (width: Int, height: Int) {
        let k = min(1, maxEdge / max(canvas.width, canvas.height, 1))
        return (max(1, Int((canvas.width * k).rounded())), max(1, Int((canvas.height * k).rounded())))
    }

    /// The selection as grey (value in red), extent (0, 0, width, height), Core Image's y-up.
    public static func image(_ m: Mask?, width: Int, height: Int, rasters: ((String) -> CIImage?)?) -> CIImage {
        let ext = CGRect(x: 0, y: 0, width: width, height: height)
        guard let m else { return CIImage(color: .black).cropped(to: ext) }
        let base = CIImage(color: .black).cropped(to: ext)
        return MaskRenderer.render(m, base: base, subject: nil, rasters: rasters).cropped(to: ext)
    }

    public static func bitmap(_ m: Mask?, width: Int, height: Int, rasters: ((String) -> CIImage?)?, deep: Bool = false) -> SelectionBitmap {
        SelectionBitmap(image(m, width: width, height: height, rasters: rasters), width: width, height: height, deep: deep)
    }

    /// The selection rendered in another space (a layer's content), at about `maxEdge` px.
    public static func image(_ m: Mask, canvas: CGSize, in space: DocumentMaskSpace, maxEdge: CGFloat = rasterMaxEdge,
                             rasters: ((String) -> CIImage?)?) -> CIImage {
        let k = min(1, maxEdge / max(space.size.width, space.size.height, 1))
        let rect = CGRect(x: 0, y: 0, width: max(1, (space.size.width * k).rounded()), height: max(1, (space.size.height * k).rounded()))
        let cs = rasterSize(canvas: canvas, maxEdge: maxEdge)
        let onCanvas = image(m, width: cs.width, height: cs.height, rasters: rasters)
        if space.isCanvas {
            return onCanvas.transformed(by: CGAffineTransform(scaleX: rect.width / CGFloat(cs.width), y: rect.height / CGFloat(cs.height))).cropped(to: rect)
        }
        let canvasScale = CGFloat(cs.width) / canvas.width
        if space.isBent { return space.pull(onCanvas, canvasHeight: canvas.height, scale: canvasScale, k: k, rect: rect) }
        let t = space.ciTransform(maskScale: k, canvasHeight: canvas.height, scale: canvasScale)
        // outside the canvas nothing is selected
        return onCanvas.composited(over: CIImage(color: .black)).transformed(by: t.inverted()).cropped(to: rect)
    }

    /// Two selections combined pixel by pixel (grey, extent width × height).
    public static func combineImage(_ a: Mask?, _ b: Mask, op: SelectionOp, width: Int, height: Int,
                                    rasters: ((String) -> CIImage?)?) -> CIImage {
        let ib = image(b, width: width, height: height, rasters: rasters)
        guard op != .replace else { return ib }
        let ia = image(a, width: width, height: height, rasters: rasters)
        return combineImages(ia, ib, op: op)
    }

    /// Grey images (same extent) combined: add = union, subtract, intersect = product.
    public static func combineImages(_ a: CIImage, _ b: CIImage, op: SelectionOp) -> CIImage {
        let ext = a.extent
        switch op {
        case .replace: return b
        case .add: return MaskRenderer.combine(a, b, subtract: false).cropped(to: ext)
        case .subtract: return MaskRenderer.combine(a, b, subtract: true).cropped(to: ext)
        case .intersect: return b.applyingFilter("CIMultiplyCompositing", parameters: [kCIInputBackgroundImageKey: a]).cropped(to: ext)
        }
    }

    /// Gaussian feather of `radius` px (Photoshop's Feather radius ≈ 2σ... close enough at σ = radius / 2).
    public static func feathered(_ grey: CIImage, radius: Double) -> CIImage {
        guard radius > 0 else { return grey }
        let ext = grey.extent
        return grey.clampedToExtent().applyingGaussianBlur(sigma: radius / 2).cropped(to: ext)
    }

    /// Where Edit ▸ Stroke paints for a selection: a band `width` px wide inside, centred on or
    /// outside the 50% edge (grey in, grey out).
    public static func strokeBand(_ grey: CIImage, width: Double, alignment: StrokeAlignment) -> CIImage {
        let ext = grey.extent
        guard width > 0 else { return CIImage(color: .black).cropped(to: ext) }
        // threshold first so the band follows the marching ants
        let hard = grey.applyingFilter("CIColorThreshold", parameters: ["inputThreshold": 0.5]).cropped(to: ext)
        func grow(_ i: CIImage, _ r: Double) -> CIImage {
            r < 0.5 ? i : i.composited(over: CIImage(color: .black)).applyingFilter("CIMorphologyMaximum", parameters: [kCIInputRadiusKey: r]).cropped(to: ext)
        }
        func shrink(_ i: CIImage, _ r: Double) -> CIImage {
            r < 0.5 ? i : i.composited(over: CIImage(color: .black)).applyingFilter("CIMorphologyMinimum", parameters: [kCIInputRadiusKey: r]).cropped(to: ext)
        }
        let outer: CIImage, inner: CIImage
        switch alignment {
        case .inside: outer = hard; inner = shrink(hard, width)
        case .center: outer = grow(hard, width / 2); inner = shrink(hard, width / 2)
        case .outside: outer = grow(hard, width); inner = hard
        }
        return MaskRenderer.combine(outer, inner, subtract: true).cropped(to: ext)
    }

    /// A layer's transparency as a selection (grey from alpha).
    public static func alphaAsGrey(_ image: CIImage) -> CIImage {
        image.applyingFilter("CIColorMatrix", parameters: [
            "inputRVector": CIVector(x: 0, y: 0, z: 0, w: 1), "inputGVector": CIVector(x: 0, y: 0, z: 0, w: 1),
            "inputBVector": CIVector(x: 0, y: 0, z: 0, w: 1), "inputAVector": CIVector(x: 0, y: 0, z: 0, w: 0),
            "inputBiasVector": CIVector(x: 0, y: 0, z: 0, w: 1),
        ]).cropped(to: image.extent)
    }

    // MARK: Frozen rasters

    private final class Box: NSObject, @unchecked Sendable { let image: CIImage; init(_ i: CIImage) { image = i } }
    private static let memory = WorkingSetCache<NSString, Box>(countLimit: 48, keepCount: 4)

    /// Stores a grey image (extent at the origin) as a frozen raster in the package's `masks/`
    /// (kept in memory too, so the live selection survives garbage collection); returns the id
    /// for `MaskShape.raster`.
    public static func freeze(_ grey: CIImage, into package: DocumentPackage) throws -> String {
        let ext = grey.extent.integral
        let bmp = SelectionBitmap(grey.transformed(by: CGAffineTransform(translationX: -ext.minX, y: -ext.minY)),
                                  width: Int(ext.width), height: Int(ext.height), deep: package.deepMasks)
        return try freeze(bmp, into: package)
    }

    public static func freeze(_ bmp: SelectionBitmap, into package: DocumentPackage) throws -> String {
        guard let cg = bmp.cgImage else { throw DocumentError.unreadable(package.directory, "can't make the selection image") }
        let id = try package.addMask(cg)
        memory.setObject(Box(bmp.ciImage), forKey: id as NSString)
        return id
    }

    /// Loads frozen rasters for selections: memory first, then the package.
    public static func rasters(_ package: DocumentPackage) -> (String) -> CIImage? {
        { id in
            memory.object(forKey: MaskRasterPlacement.file(id) as NSString).map { MaskRasterPlacement.place($0.image, id) } ?? package.maskImage(id)
        }
    }

    /// A grey image as a selection: one frozen raster item (nil if nothing reaches 50%... kept
    /// anyway when partly selected, as feathered selections are).
    public static func frozenSelection(_ grey: CIImage, into package: DocumentPackage) throws -> Mask {
        Mask(base: 0, items: [MaskItem(.add, .raster(id: try freeze(grey, into: package)))])
    }

    // MARK: Bounds and outlines

    /// The selection's bounds on the canvas (px, top-left origin), clipped to it; nil if empty.
    public static func bounds(_ m: Mask?, canvas: CGSize, rasters: ((String) -> CIImage?)?, maxEdge: CGFloat = 2048) -> CGRect? {
        guard let m else { return nil }
        let canvasRect = CGRect(origin: .zero, size: canvas)
        if isPathOnly(m), let outline = outline(m, canvas: canvas) {
            let b = outline.boundingBoxOfPath.intersection(canvasRect)
            guard !b.isNull, !b.isEmpty else { return nil }
            // path booleans leave float noise; whole pixels stay whole (Crop uses `integral`)
            func snap(_ v: CGFloat) -> CGFloat { abs(v - v.rounded()) < 1e-3 ? v.rounded() : v }
            return CGRect(x: snap(b.minX), y: snap(b.minY), width: snap(b.maxX) - snap(b.minX), height: snap(b.maxY) - snap(b.minY))
        }
        let s = rasterSize(canvas: canvas, maxEdge: maxEdge)
        let bmp = bitmap(m, width: s.width, height: s.height, rasters: rasters)
        guard let b = bmp.bounds(threshold: 13) else { return nil }
        let kx = canvas.width / CGFloat(s.width), ky = canvas.height / CGFloat(s.height)
        return CGRect(x: b.minX * kx, y: b.minY * ky, width: b.width * kx, height: b.height * ky).intersection(canvasRect)
    }

    /// How selected a canvas point is (0…1), read from a raster of at most `maxEdge` px.
    public static func value(_ m: Mask?, at p: CGPoint, canvas: CGSize, rasters: ((String) -> CIImage?)?, maxEdge: CGFloat = 2048) -> Double {
        guard let m else { return 0 }
        if isPathOnly(m), let o = outline(m, canvas: canvas) { return o.contains(p) ? 1 : 0 }
        let s = rasterSize(canvas: canvas, maxEdge: maxEdge)
        let x = Int(p.x / canvas.width * CGFloat(s.width)), y = Int(p.y / canvas.height * CGFloat(s.height))
        guard x >= 0, y >= 0, x < s.width, y < s.height else { return 0 }
        var px = [UInt8](repeating: 0, count: 4)
        // Core Image is y-up: row y from the top is s.height − 1 − y from the bottom
        MaskRaster.ctx.render(image(m, width: s.width, height: s.height, rasters: rasters), toBitmap: &px, rowBytes: 4,
                              bounds: CGRect(x: x, y: s.height - 1 - y, width: 1, height: 1), format: .RGBA8, colorSpace: nil)
        return Double(px[0]) / 255
    }

    /// True if nothing is selected (at 50%).
    public static func isEmpty(_ m: Mask?, canvas: CGSize, rasters: ((String) -> CIImage?)?, threshold: UInt8 = 128) -> Bool {
        guard let m else { return true }
        if isAll(m) { return false }
        if isPathOnly(m), let o = outline(m, canvas: canvas) { return o.isEmpty || o.boundingBoxOfPath.isEmpty }
        let s = rasterSize(canvas: canvas, maxEdge: 1024)
        return bitmap(m, width: s.width, height: s.height, rasters: rasters).isEmpty(threshold: threshold)
    }

    /// The exact outline of a selection made only of paths (canvas px, clipped to the canvas), by
    /// path booleans; nil for anything else (use `contourPath`).
    public static func outline(_ m: Mask, canvas: CGSize) -> CGPath? {
        guard isPathOnly(m), m.density >= 1 else { return nil }
        let canvasRect = CGRect(origin: .zero, size: canvas)
        let full = CGPath(rect: canvasRect, transform: nil)
        let toPx = CGAffineTransform(scaleX: canvas.width, y: canvas.height)
        var out: CGPath = m.base >= 0.5 ? full : CGMutablePath()
        for item in m.items {
            guard case .path(let v) = item.shape else { return nil }
            let p = v.applying(toPx).cgPath.normalized(using: v.evenOdd ? .evenOdd : .winding)
            out = item.op == .add ? out.union(p) : out.subtracting(p)
        }
        if m.invert { out = full.subtracting(out) }
        return out.intersection(full)
    }

    /// Marching squares on a grey bitmap: closed polylines along `threshold`, in bitmap px
    /// (top-left origin; pixel centres at +0.5). Outside the bitmap counts as unselected, so every
    /// line closes. Lines are simplified to within `tolerance` px.
    public static func contours(_ bmp: SelectionBitmap, threshold: UInt8 = 128, tolerance: Double = 0.3) -> [[CGPoint]] {
        let w = bmp.width, h = bmp.height
        guard w > 0, h > 0 else { return [] }
        let t = Double(threshold) - 0.5
        // samples padded by one on every side: grid (w + 2) × (h + 2), sample (i, j) = pixel (i − 1, j − 1)
        let W = w + 2, H = h + 2
        @inline(__always) func v(_ i: Int, _ j: Int) -> Double {
            let x = i - 1, y = j - 1
            return x < 0 || y < 0 || x >= w || y >= h ? 0 : Double(bmp.pixels[y * w + x])
        }
        // edges: horizontal (i, j)→(i+1, j) = 2·(j·W + i); vertical (i, j)→(i, j+1) = 2·(j·W + i) + 1
        var links: [Int: (Int, Int)] = [:]
        func link(_ a: Int, _ b: Int) {
            if let e = links[a] { links[a] = (e.0, b) } else { links[a] = (b, -1) }
            if let e = links[b] { links[b] = (e.0, a) } else { links[b] = (a, -1) }
        }
        for j in 0..<(H - 1) {
            for i in 0..<(W - 1) {
                let tl = v(i, j), tr = v(i + 1, j), br = v(i + 1, j + 1), bl = v(i, j + 1)
                let c = (tl > t ? 8 : 0) | (tr > t ? 4 : 0) | (br > t ? 2 : 0) | (bl > t ? 1 : 0)
                if c == 0 || c == 15 { continue }
                let top = 2 * (j * W + i), bottom = 2 * ((j + 1) * W + i)
                let left = 2 * (j * W + i) + 1, right = 2 * (j * W + i + 1) + 1
                switch c {
                case 1, 14: link(left, bottom)
                case 2, 13: link(bottom, right)
                case 3, 12: link(left, right)
                case 4, 11: link(top, right)
                case 6, 9: link(top, bottom)
                case 7, 8: link(left, top)
                case 5:     // tr + bl
                    if (tl + tr + br + bl) / 4 > t { link(left, top); link(bottom, right) } else { link(left, bottom); link(top, right) }
                case 10:    // tl + br
                    if (tl + tr + br + bl) / 4 > t { link(top, right); link(left, bottom) } else { link(left, top); link(bottom, right) }
                default: break
                }
            }
        }
        func point(_ e: Int) -> CGPoint {
            let k = e >> 1, i = k % W, j = k / W
            let (i2, j2) = e & 1 == 0 ? (i + 1, j) : (i, j + 1)
            let a = v(i, j), b = v(i2, j2)
            let f = a == b ? 0.5 : min(max((t - a) / (b - a), 0), 1)
            // sample (i, j) sits at pixel centre (i − 1 + 0.5, j − 1 + 0.5)
            let x = Double(i) - 0.5 + f * Double(i2 - i), y = Double(j) - 0.5 + f * Double(j2 - j)
            return CGPoint(x: x, y: y)
        }
        var seen = Set<Int>()
        var out: [[CGPoint]] = []
        for start in links.keys where !seen.contains(start) {
            var line: [CGPoint] = []
            var prev = -1, cur = start
            while cur >= 0, !seen.contains(cur) {
                seen.insert(cur)
                line.append(point(cur))
                guard let n = links[cur] else { break }
                let next = n.0 != prev ? n.0 : n.1
                prev = cur; cur = next
            }
            if line.count >= 3 { out.append(simplify(line, tolerance: tolerance)) }
        }
        return out
    }

    /// Ramer–Douglas–Peucker on a closed line (the first point is kept).
    static func simplify(_ pts: [CGPoint], tolerance: Double) -> [CGPoint] {
        guard pts.count > 4, tolerance > 0 else { return pts }
        var keep = [Bool](repeating: false, count: pts.count)
        keep[0] = true; keep[pts.count - 1] = true
        // split the loop at its farthest point from the start so both halves are open lines
        var far = 0, best = -1.0
        for (k, p) in pts.enumerated() {
            let d = Double(hypot(p.x - pts[0].x, p.y - pts[0].y))
            if d > best { best = d; far = k }
        }
        keep[far] = true
        var stack = [(0, far), (far, pts.count - 1)]
        let tol2 = tolerance * tolerance
        while let (a, b) = stack.popLast() {
            guard b > a + 1 else { continue }
            let pa = pts[a], pb = pts[b]
            let dx = Double(pb.x - pa.x), dy = Double(pb.y - pa.y), len2 = max(dx * dx + dy * dy, 1e-12)
            var idx = -1, dmax = 0.0
            for k in (a + 1)..<b {
                let px = Double(pts[k].x - pa.x), py = Double(pts[k].y - pa.y)
                let cross = px * dy - py * dx
                let d2 = cross * cross / len2
                if d2 > dmax { dmax = d2; idx = k }
            }
            if dmax > tol2, idx > 0 { keep[idx] = true; stack.append((a, idx)); stack.append((idx, b)) }
        }
        return pts.indices.filter { keep[$0] }.map { pts[$0] }
    }

    /// The 50% outline of any selection as a path in canvas px: exact for path-only selections,
    /// traced from a raster of about `maxEdge` px otherwise.
    public static func contourPath(_ m: Mask, canvas: CGSize, maxEdge: CGFloat, rasters: ((String) -> CIImage?)?) -> CGPath {
        if let o = outline(m, canvas: canvas) { return o }
        let s = rasterSize(canvas: canvas, maxEdge: maxEdge)
        let bmp = bitmap(m, width: s.width, height: s.height, rasters: rasters)
        return path(contours(bmp), scaleX: canvas.width / CGFloat(s.width), scaleY: canvas.height / CGFloat(s.height))
    }

    static func path(_ lines: [[CGPoint]], scaleX: CGFloat, scaleY: CGFloat) -> CGPath {
        let p = CGMutablePath()
        for l in lines where l.count > 1 {
            p.addLines(between: l.map { CGPoint(x: $0.x * scaleX, y: $0.y * scaleY) })
            p.closeSubpath()
        }
        return p
    }
}
