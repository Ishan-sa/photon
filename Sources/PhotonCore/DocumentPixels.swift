import CoreGraphics
import CoreImage
import Foundation
import ImageIO

// Pixel layers at the document's colour space and bit depth (Photoshop's Image ▸ Mode ▸
// 8 Bits/Channel / 16 Bits/Channel). Every bitmap a pixel layer holds is written and read here.
//
// - Stored bitmaps (`PaintContent.bitmapAssetID`, stroke sources, merge/stamp results, pastes…)
//   are PNGs in the document's profile at its depth: 8- or 16-bit integers, ICC-tagged. Reading
//   one colour-matches from its own tag, so older 8-bit sRGB assets read exactly as before, and a
//   document converted to another profile still reads bitmaps written in the old one. A 32-bit
//   document's are TIFFs of light itself: 32-bit floats in linear sRGB, open at both ends, so
//   wider colours and anything brighter than white keep their numbers (Float32/FloatTIFF.swift).
// - Working rasters (a paint layer's pixels with its strokes drawn on, brush buffers) hold the
//   compositor's numbers: gamma-encoded sRGB, premultiplied. An 8-bit sRGB document keeps the
//   8-bit sRGB rasters it always had; any other document (16 bits, or a wider profile) uses
//   16-bit half-float extended-sRGB rasters, so colours outside sRGB (negative or above 1) and
//   fine steps survive.

/// How a document's pixel layers hold their pixels.
public struct DocPixelFormat: Equatable, Hashable, Sendable {
    public var space: DocColorSpace
    /// 8, 16, or 32 (floating point).
    public var bits: Int
    public init(space: DocColorSpace, bits: Int) { self.space = space; self.bits = DocCanvas.validDepth(bits) }

    /// 8-bit sRGB: how every document worked before bit depth existed.
    public static let legacy = DocPixelFormat(space: .sRGB, bits: 8)
    public var isLegacy: Bool { space == .sRGB && bits == 8 }
    /// For `DocumentPackage.addAsset(image:format:)`: keep the image as it is (image layers'
    /// embedded files, Remove fills: read colour-managed from their own tag, any depth).
    public static let asGiven = legacy
    /// Working rasters are half-float extended sRGB (not 8-bit sRGB).
    public var wide: Bool { !isLegacy }
    public var isFloat: Bool { bits == 32 }
    // (A CMYK document's rasters are its planes', each as an sRGB document of the same depth has them.)
}

extension DocCanvas {
    public var pixelFormat: DocPixelFormat { DocPixelFormat(space: colorSpace, bits: bitDepth) }
    /// Photoshop's status bar Document Profile: "ProPhoto RGB (16bpc)".
    public var profileStatusLabel: String {
        if let k = special?.kind { return "\(k.command) (\(isBitmap ? 1 : 8)bpc)" }
        return "\(colorSpace.profileName) (\(bitDepth)bpc)"
    }
}

public enum DocumentPixels {
    static let srgb = CGColorSpace(name: CGColorSpace.sRGB)!
    static let extendedSRGB = CGColorSpace(name: CGColorSpace.extendedSRGB)!

    // MARK: Working rasters

    /// A working raster: premultiplied RGBA holding the compositor's numbers. 8-bit sRGB for
    /// `wide == false`, else 16-bit half floats in extended sRGB.
    public static func workingContext(_ w: Int, _ h: Int, wide: Bool) -> CGContext? {
        let w = max(1, w), h = max(1, h)
        guard wide else {
            return CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0, space: srgb,
                             bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
        }
        return CGContext(data: nil, width: w, height: h, bitsPerComponent: 16, bytesPerRow: 0, space: extendedSRGB,
                         bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.floatComponents.rawValue
                            | CGBitmapInfo.byteOrder16Little.rawValue)
    }

    public static func workingContext(_ w: Int, _ h: Int, _ f: DocPixelFormat) -> CGContext? {
        workingContext(w, h, wide: f.wide)
    }

    /// True for a half-float working raster (or image) rather than an 8-bit one.
    static func isHalfFloat(_ ctx: CGContext) -> Bool { ctx.bitsPerComponent == 16 && ctx.bitmapInfo.contains(.floatComponents) }

    /// The colour space a colour's numbers (sRGB, maybe outside 0…1) are drawn in: plain sRGB when
    /// they fit, so 8-bit documents draw exactly as before; extended sRGB when they don't.
    public static func space(for c: RGB) -> CGColorSpace {
        let fits = [c.r, c.g, c.b].allSatisfy { $0 >= 0 && $0 <= 1 }
        return fits ? srgb : extendedSRGB
    }

    /// A colour given as numbers in `space` (gamma-encoded, 0…1, as Photoshop's Color Picker and
    /// Info panel show them) as the compositor's numbers (gamma-encoded extended sRGB: outside
    /// 0…1 when sRGB can't hold it). What layers keep in their `RGB`s.
    /// In a CMYK document the numbers are the inks a colour holds.
    public static func compositorColor(_ n: RGB, from space: DocColorSpace) -> RGB {
        if let p = space.ink { return p.own(n) }
        guard space != .sRGB else { return n.plain }
        if let g = space.gray { return g.color(n) }
        guard let c = CGColor(colorSpace: space.cgSpace, components: [CGFloat(n.r), CGFloat(n.g), CGFloat(n.b), 1])?
                .converted(to: extendedSRGB, intent: .relativeColorimetric, options: nil)?.components, c.count >= 3 else { return n }
        return RGB(Double(c[0]), Double(c[1]), Double(c[2]))
    }

    /// The compositor's numbers as numbers in `space`, clipped to 0…1 (its gamut).
    public static func documentNumbers(_ c: RGB, in space: DocColorSpace) -> RGB {
        func clip(_ v: CGFloat) -> Double { min(max(Double(v), 0), 1) }
        if let p = space.ink { return p.own(c) }
        guard space != .sRGB else { return RGB(clip(CGFloat(c.r)), clip(CGFloat(c.g)), clip(CGFloat(c.b))) }
        if let g = space.gray { return g.numbers(c) }
        guard let x = CGColor(colorSpace: extendedSRGB, components: [CGFloat(c.r), CGFloat(c.g), CGFloat(c.b), 1])?
                .converted(to: space.cgSpace, intent: .relativeColorimetric, options: nil)?.components, x.count >= 3 else {
            return RGB(clip(CGFloat(c.r)), clip(CGFloat(c.g)), clip(CGFloat(c.b)))
        }
        return RGB(clip(x[0]), clip(x[1]), clip(x[2]))
    }

    /// The compositor's numbers as a 32-bit document's: light in `space`'s colours, open at both ends.
    public static func lightNumbers(_ c: RGB, in space: DocColorSpace) -> RGB {
        func light(_ v: Double) -> Double { let a = abs(v); return (a <= 0.04045 ? a / 12.92 : pow((a + 0.055) / 1.055, 2.4)) * (v < 0 ? -1 : 1) }
        let l = RGB(light(c.r), light(c.g), light(c.b))
        if space.isGray { let w = GrayProfile.weights, y = w[0] * l.r + w[1] * l.g + w[2] * l.b; return RGB(y, y, y) }
        guard space != .sRGB, let x = CGColor(colorSpace: linearSRGB, components: [CGFloat(l.r), CGFloat(l.g), CGFloat(l.b), 1])?
                .converted(to: space.lightSpace, intent: .relativeColorimetric, options: nil)?.components, x.count >= 3 else { return l }
        return RGB(Double(x[0]), Double(x[1]), Double(x[2]))
    }

    /// `lightNumbers` back to what layers keep.
    public static func compositorColor(light n: RGB, from space: DocColorSpace) -> RGB {
        func number(_ v: Double) -> Double { let a = abs(v); return (a <= 0.0031308 ? a * 12.92 : 1.055 * pow(a, 1 / 2.4) - 0.055) * (v < 0 ? -1 : 1) }
        var l = n
        if space.isGray { let w = GrayProfile.weights, y = w[0] * n.r + w[1] * n.g + w[2] * n.b; l = RGB(y, y, y) }
        else if space != .sRGB, let x = CGColor(colorSpace: space.lightSpace, components: [CGFloat(n.r), CGFloat(n.g), CGFloat(n.b), 1])?
                    .converted(to: linearSRGB, intent: .relativeColorimetric, options: nil)?.components, x.count >= 3 { l = RGB(Double(x[0]), Double(x[1]), Double(x[2])) }
        return RGB(number(l.r), number(l.g), number(l.b))
    }

    // MARK: Stored bitmaps

    /// `image` as the document stores it: in `f`'s profile at its depth (premultiplied RGBA).
    /// An 8-bit sRGB document keeps the image as it is (the old behaviour). Colours outside the
    /// profile's gamut clip, as Photoshop's pixels do.
    public static func storable(_ image: CGImage, _ f: DocPixelFormat) -> CGImage? {
        if f.isFloat {
            if image.bitsPerComponent == 32, image.bitmapInfo.contains(.floatComponents), image.bitsPerPixel == 128,
               isLight(image.colorSpace), image.alphaInfo == .premultipliedLast || image.alphaInfo == .noneSkipLast { return image }
            return cgImage(light(image), f)
        }
        // from a 32-bit document: what is brighter than white ends there
        if image.bitsPerComponent == 32, image.bitmapInfo.contains(.floatComponents) { return cgImage(light(image), f) }
        if f.isLegacy { return image }
        if image.bitsPerComponent == f.bits, !image.bitmapInfo.contains(.floatComponents),
           let cs = image.colorSpace, DocColorSpace.matching(cs) == f.space, cs.name != CGColorSpace.extendedSRGB,
           image.alphaInfo == .premultipliedLast || image.alphaInfo == .last {
            return image
        }
        if f.space.isGray { return cgImage(light(image), f) }
        let w = image.width, h = image.height
        let info = f.bits == 16 ? CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder16Little.rawValue
                                : CGImageAlphaInfo.premultipliedLast.rawValue
        guard let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: f.bits, bytesPerRow: 0, space: f.space.cgSpace,
                                  bitmapInfo: info) else { return nil }
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
        return ctx.makeImage()
    }

    /// A rendered image (Core Image's linear working space) as a stored bitmap in `f`: what
    /// `createCGImage` makes (RGBX when Core Image knows the image is opaque), rendered now into
    /// its own mapping. `createCGImage`'s image renders again, into a fresh malloc'd copy, each
    /// time its bytes are asked for; a merge of a 24 MP 16-bit layer left ~200 MB behind each time.
    public static func cgImage(_ image: CIImage, _ f: DocPixelFormat, context: CIContext = DocumentRenderer.context) -> CGImage? {
        let r = image.extent.integral
        guard !r.isInfinite, r.width >= 1, r.height >= 1 else { return nil }
        if let ink = f.space.ink {                                      // how it looks, carrying its inks (InkDocument.swift)
            return image.ink(as: ink).map { $0.cropped(to: r) }.bitmap(bits: f.bits)?.look(ink)
        }
        let w = Int(r.width), h = Int(r.height)
        if f.isFloat { return floatImage(f.space.isGray ? GrayProfile.linear.decode(GrayProfile.linear.encode(image)) : image, r) }
        let bpr = w * 4 * f.bits / 8
        let buf = MappedBytes()
        buf.resize(to: bpr * h)
        guard let base = buf.base else { return nil }
        // a grey document's numbers are worked out here, so the three channels are exactly equal
        let numbers = f.space.gray.map { $0.encode(image) }
        context.render(numbers ?? image, toBitmap: base, rowBytes: bpr, bounds: r, format: f.bits == 16 ? .RGBA16 : .RGBA8,
                       colorSpace: numbers == nil ? f.space.cgSpace : nil)
        var info = (image.isOpaque ? CGImageAlphaInfo.noneSkipLast : .premultipliedLast).rawValue
        if f.bits == 16 { info |= CGBitmapInfo.byteOrder16Little.rawValue }
        guard let provider = CGDataProvider(data: buf.data() as CFData) else { return nil }
        return CGImage(width: w, height: h, bitsPerComponent: f.bits, bitsPerPixel: f.bits * 4, bytesPerRow: bpr, space: f.space.cgSpace,
                       bitmapInfo: CGBitmapInfo(rawValue: info), provider: provider, decode: nil, shouldInterpolate: true, intent: .defaultIntent)
    }

    /// Reads a stored bitmap (any depth, keeping its own profile).
    public static func read(_ url: URL) -> CGImage? {
        guard let src = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
        return CGImageSourceCreateImageAtIndex(src, 0, nil)
    }

    static let linearSRGB = CGColorSpace(name: CGColorSpace.extendedLinearSRGB)!
    private static let linearICC = linearSRGB.copyICCData() as Data?
    /// Linear sRGB, as a 32-bit document's bitmaps are. Read back from a TIFF it has lost its name but not its numbers; relabelling
    /// such an image (`copy(colorSpace:)`, or its provider in a new one) does nothing or loses the pixels.
    static func isLight(_ s: CGColorSpace?) -> Bool {
        guard let s else { return false }
        return s.name == CGColorSpace.extendedLinearSRGB || (s.name == nil && s.copyICCData() as Data? == linearICC)
    }
    /// Works in 32-bit floats all the way.
    static let floatContext = CIContext(options: [.cacheIntermediates: false, .workingFormat: CIFormat.RGBAf.rawValue, .workingColorSpace: linearSRGB])

    /// Light as a 32-bit document stores it.
    private static func floatImage(_ image: CIImage, _ r: CGRect) -> CGImage? {
        let w = Int(r.width), h = Int(r.height), row = w * 16, buf = MappedBytes()
        buf.resize(to: row * h)
        guard let base = buf.base else { return nil }
        floatContext.render(image, toBitmap: base, rowBytes: row, bounds: r, format: .RGBAf, colorSpace: linearSRGB)
        let info = (image.isOpaque ? CGImageAlphaInfo.noneSkipLast : .premultipliedLast).rawValue | CGBitmapInfo.floatComponents.rawValue | CGBitmapInfo.byteOrder32Little.rawValue
        guard let provider = CGDataProvider(data: buf.data() as CFData) else { return nil }
        return CGImage(width: w, height: h, bitsPerComponent: 32, bitsPerPixel: 128, bytesPerRow: row, space: linearSRGB,
                       bitmapInfo: CGBitmapInfo(rawValue: info), provider: provider, decode: nil, shouldInterpolate: true, intent: .defaultIntent)
    }

    /// Draws a stored bitmap into a working raster (colour-matched from its own profile; into a
    /// half-float raster, colours outside sRGB stay).
    public static func draw(_ image: CGImage, into ctx: CGContext, in rect: CGRect) {
        ctx.interpolationQuality = .high
        ctx.draw(grey(image) == nil ? image : drawn(light(image)) ?? image, in: rect)
    }

    /// A stored bitmap as linear light. A grey document's numbers are written with `GrayProfile`'s curve and
    /// have to be read with it: macOS 26 bends the darkest end of a plain gamma its own way, and 20 came back as 23.
    static func light(_ image: CGImage) -> CIImage {
        grey(image).map { $0.decode(LayerRaster.encoded(image)) } ?? CIImage(cgImage: image)
    }

    private static func grey(_ image: CGImage) -> GrayProfile? {
        guard let cs = image.colorSpace, cs.model == .rgb || cs.model == .monochrome else { return nil }
        return DocColorSpace.matching(cs)?.gray
    }

    /// Linear light as a half-float picture of extended sRGB numbers, as working rasters hold them.
    private static func drawn(_ light: CIImage) -> CGImage? {
        let r = light.extent.integral, w = Int(r.width), h = Int(r.height), row = w * 8, buf = MappedBytes()
        buf.resize(to: row * h)
        guard let base = buf.base else { return nil }
        DocumentRenderer.context.render(light, toBitmap: base, rowBytes: row, bounds: r, format: .RGBAh, colorSpace: extendedSRGB)
        let info = CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.floatComponents.rawValue | CGBitmapInfo.byteOrder16Little.rawValue
        guard let provider = CGDataProvider(data: buf.data() as CFData) else { return nil }
        return CGImage(width: w, height: h, bitsPerComponent: 16, bitsPerPixel: 64, bytesPerRow: row, space: extendedSRGB,
                       bitmapInfo: CGBitmapInfo(rawValue: info), provider: provider, decode: nil, shouldInterpolate: true, intent: .defaultIntent)
    }

    // MARK: Numbers

    /// A working raster's (or working image's) pixels as premultiplied floats, rows top first.
    public static func floats(_ ctx: CGContext) -> [Float] {
        let w = ctx.width, h = ctx.height
        var out = [Float](repeating: 0, count: w * h * 4)
        guard let data = ctx.data else { return out }
        let row = ctx.bytesPerRow
        let half = isHalfFloat(ctx)
        out.withUnsafeMutableBufferPointer { o in
            let all = o.baseAddress!
            rows(h, width: w) { y in
                let to = all + y * w * 4
                if half {
                    let p = (data + y * row).assumingMemoryBound(to: Float16.self)
                    for i in 0..<(w * 4) { to[i] = Float(p[i]) }
                } else {
                    let p = (data + y * row).assumingMemoryBound(to: UInt8.self)
                    for i in 0..<(w * 4) { to[i] = Float(p[i]) / 255 }
                }
            }
        }
        return out
    }

    /// Writes premultiplied floats (rows top first) into a working raster: an 8-bit one clips to
    /// 0…alpha, a half-float one keeps them.
    public static func store(_ px: [Float], into ctx: CGContext) {
        let w = ctx.width, h = ctx.height
        guard let data = ctx.data, px.count >= w * h * 4 else { return }
        let row = ctx.bytesPerRow, half = isHalfFloat(ctx)
        px.withUnsafeBufferPointer { px in
            rows(h, width: w) { y in
                let from = px.baseAddress! + y * w * 4
                if half {
                    let p = (data + y * row).assumingMemoryBound(to: Float16.self)
                    for x in stride(from: 0, to: w * 4, by: 4) {
                        let a = min(max(from[x + 3], 0), 1)
                        p[x + 3] = Float16(a)
                        for c in x..<(x + 3) { p[c] = Float16(a > 0 ? from[c] : 0) }
                    }
                } else {
                    let p = (data + y * row).assumingMemoryBound(to: UInt8.self)
                    for x in stride(from: 0, to: w * 4, by: 4) {
                        let a = min(max(from[x + 3], 0), 1)
                        p[x + 3] = UInt8(a * 255 + 0.5)
                        for c in x..<(x + 3) { p[c] = UInt8(min(max(from[c], 0), a) * 255 + 0.5) }
                    }
                }
            }
        }
    }

    /// Runs `body` for each row, on every core when there are enough pixels to share out.
    static func rows(_ h: Int, width: Int, _ body: (Int) -> Void) {
        guard h * width > 250_000 else { for y in 0..<h { body(y) }; return }
        let band = 64
        withoutActuallyEscaping(body) { body in
            struct Job: @unchecked Sendable { let run: (Int) -> Void }
            let job = Job(run: body)
            DispatchQueue.concurrentPerform(iterations: (h + band - 1) / band) { b in
                for y in (b * band)..<min(h, (b + 1) * band) { job.run(y) }
            }
        }
    }
}

/// Premultiplied RGBA access to a working raster, 8-bit or half-float, for the code that works
/// pixel by pixel (Lock Transparent Pixels, software blend modes, Fade).
struct WorkingPixels {
    let base: UnsafeMutableRawPointer
    let row: Int
    let half: Bool
    let width: Int
    let height: Int

    init?(_ ctx: CGContext) {
        guard let d = ctx.data else { return nil }
        let half = DocumentPixels.isHalfFloat(ctx)
        guard half || (ctx.bitsPerComponent == 8 && ctx.bitsPerPixel == 32) else { return nil }
        base = d; row = ctx.bytesPerRow; self.half = half; width = ctx.width; height = ctx.height
    }

    /// Channel `c` of the pixel at (x, y), rows top first, 0…1 (or beyond, half-float).
    @inline(__always) func get(_ x: Int, _ y: Int, _ c: Int) -> Double {
        if half { return Double((base + y * row).assumingMemoryBound(to: Float16.self)[x * 4 + c]) }
        return Double((base + y * row).assumingMemoryBound(to: UInt8.self)[x * 4 + c]) / 255
    }

    /// Sets channel `c`; 8-bit rasters round and clip to 0…1.
    @inline(__always) func set(_ x: Int, _ y: Int, _ c: Int, _ v: Double) {
        if half { (base + y * row).assumingMemoryBound(to: Float16.self)[x * 4 + c] = Float16(v); return }
        (base + y * row).assumingMemoryBound(to: UInt8.self)[x * 4 + c] = UInt8((min(max(v, 0), 1) * 255).rounded())
    }
}
