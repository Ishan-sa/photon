import CoreGraphics
import CoreImage
import Foundation

// Bitmaps the smart selections work on (Magic Wand, Quick Selection, Color Range, Select ▸ Modify):
// a grey selection (0…1 per pixel) and an RGBA picture of the document. Plain arrays, row 0 at
// the top, so the loops are simple and run anywhere.

/// A grey selection in floats (0 = not selected, 1 = selected), for the smart selections' pixel
/// work; `DocumentSelection`'s 8-bit `SelectionMatte` is what gets frozen. Row 0 is the top row.
public struct SelectionMatte: Equatable, Sendable {
    public var width: Int
    public var height: Int
    public var values: [Float]

    public init(width: Int, height: Int, values: [Float]) {
        precondition(values.count == width * height)
        self.width = width; self.height = height; self.values = values
    }

    public init(width: Int, height: Int, fill: Float = 0) {
        self.init(width: width, height: height, values: [Float](repeating: fill, count: width * height))
    }

    public subscript(x: Int, y: Int) -> Float {
        get { values[y * width + x] }
        set { values[y * width + x] = newValue }
    }

    /// The pixel rectangle (top-left origin) of everything above `threshold`, nil if none.
    public func bounds(threshold: Float = 0) -> CGRect? {
        var x0 = width, y0 = height, x1 = -1, y1 = -1
        values.withUnsafeBufferPointer { v in
            for y in 0..<height {
                let row = y * width
                for x in 0..<width where v[row + x] > threshold {
                    if x < x0 { x0 = x }
                    if x > x1 { x1 = x }
                    if y < y0 { y0 = y }
                    y1 = y
                }
            }
        }
        guard x1 >= 0 else { return nil }
        return CGRect(x: x0, y: y0, width: x1 - x0 + 1, height: y1 - y0 + 1)
    }

    public var isEmpty: Bool { !values.contains { $0 > 0.004 } }

    /// Number of pixels at least half selected.
    public var selectedCount: Int { values.reduce(0) { $0 + ($1 >= 0.5 ? 1 : 0) } }

    /// Combines `other` (same size) into this one: add = max, subtract = a × (1 − b), intersect = min.
    public mutating func combine(_ other: SelectionMatte, _ op: SelectionOp) {
        precondition(other.width == width && other.height == height)
        values.withUnsafeMutableBufferPointer { a in
            other.values.withUnsafeBufferPointer { b in
                for i in 0..<a.count {
                    switch op {
                    case .replace: a[i] = b[i]
                    case .add: a[i] = max(a[i], b[i])
                    case .subtract: a[i] = a[i] * (1 - b[i])
                    case .intersect: a[i] = min(a[i], b[i])
                    }
                }
            }
        }
    }

    public func inverted() -> SelectionMatte {
        SelectionMatte(width: width, height: height, values: values.map { 1 - $0 })
    }

    /// Bilinear resample to `w × h`.
    public func resized(width w: Int, height h: Int) -> SelectionMatte {
        if w == width && h == height { return self }
        var out = [Float](repeating: 0, count: w * h)
        let sx = Float(width) / Float(w), sy = Float(height) / Float(h)
        values.withUnsafeBufferPointer { v in
            out.withUnsafeMutableBufferPointer { o in
                for y in 0..<h {
                    let fy = max(0, min(Float(height - 1), (Float(y) + 0.5) * sy - 0.5))
                    let y0 = Int(fy), y1 = min(height - 1, y0 + 1), ty = fy - Float(y0)
                    for x in 0..<w {
                        let fx = max(0, min(Float(width - 1), (Float(x) + 0.5) * sx - 0.5))
                        let x0 = Int(fx), x1 = min(width - 1, x0 + 1), tx = fx - Float(x0)
                        let a = v[y0 * width + x0] * (1 - tx) + v[y0 * width + x1] * tx
                        let b = v[y1 * width + x0] * (1 - tx) + v[y1 * width + x1] * tx
                        o[y * w + x] = a * (1 - ty) + b * ty
                    }
                }
            }
        }
        return SelectionMatte(width: w, height: h, values: out)
    }

    /// Softens a hard edge by about a pixel (anti-alias): a 3×3 average.
    public func antialiased() -> SelectionMatte {
        SelectionMorphology.boxBlur(self, radius: 1)
    }

    // MARK: Images

    public init(_ b: SelectionBitmap) {
        self.init(width: b.width, height: b.height, values: b.deep?.map { Float($0) / 65535 } ?? b.pixels.map { Float($0) / 255 })
    }

    /// As the 8-bit bitmap selections freeze (`DocumentSelection.freeze`).
    public var bitmap: SelectionBitmap {
        SelectionBitmap(width: width, height: height, pixels: values.map { UInt8(max(0, min(255, ($0 * 255).rounded()))) })
    }

    /// The same, with 16 bits when `deep`.
    public func bitmap(deep: Bool) -> SelectionBitmap { deep ? SelectionBitmap(width: width, height: height, floats: values) : bitmap }

    /// An 8-bit grey image (white = selected), for `DocumentPackage.addMask`.
    public func cgImage() -> CGImage? {
        guard width > 0, height > 0 else { return nil }
        var grey = [UInt8](repeating: 0, count: width * height)
        values.withUnsafeBufferPointer { v in
            grey.withUnsafeMutableBufferPointer { g in
                for i in 0..<v.count { g[i] = UInt8(max(0, min(255, (v[i] * 255).rounded()))) }
            }
        }
        guard let provider = CGDataProvider(data: Data(grey) as CFData) else { return nil }
        return CGImage(width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 8, bytesPerRow: width,
                       space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.none.rawValue),
                       provider: provider, decode: nil, shouldInterpolate: true, intent: .defaultIntent)
    }

    /// A grey mask CIImage (value in r, g, b; extent at the origin, Core Image's y-up).
    public func ciImage() -> CIImage? { cgImage().map(MaskRaster.ciImage) }

    /// Reads a grey CIImage's red channel over its (integral) extent.
    public init(ciImage img: CIImage) {
        let ext = img.extent.integral
        let w = max(1, Int(ext.width)), h = max(1, Int(ext.height))
        var rgba = [UInt8](repeating: 0, count: w * h * 4)
        MaskRaster.ctx.render(img, toBitmap: &rgba, rowBytes: w * 4, bounds: CGRect(x: ext.minX, y: ext.minY, width: CGFloat(w), height: CGFloat(h)),
                              format: .RGBA8, colorSpace: nil)
        var v = [Float](repeating: 0, count: w * h)
        rgba.withUnsafeBufferPointer { p in
            v.withUnsafeMutableBufferPointer { o in
                for i in 0..<(w * h) { o[i] = Float(p[i * 4]) / 255 }
            }
        }
        self.init(width: w, height: h, values: v)
    }
}

/// An RGBA picture (8 bits a channel, not premultiplied). Row 0 is the top row.
public struct RGBABitmap: Sendable {
    public let width: Int
    public let height: Int
    public var pixels: [UInt8]

    public init(width: Int, height: Int, pixels: [UInt8]) {
        precondition(pixels.count == width * height * 4)
        self.width = width; self.height = height; self.pixels = pixels
    }

    /// Colour-managed (unlike the mask context): pictures come out gamma-encoded in the asked space.
    nonisolated(unsafe) static let context = CIContext(options: [.cacheIntermediates: false])

    /// Renders `img` over its (integral) extent in `colorSpace` (sRGB by default).
    public init(ciImage img: CIImage, colorSpace: CGColorSpace? = nil) {
        let ext = img.extent.integral
        let w = max(1, Int(ext.width)), h = max(1, Int(ext.height))
        var rgba = [UInt8](repeating: 0, count: w * h * 4)
        let cs = colorSpace ?? CGColorSpace(name: CGColorSpace.sRGB)!
        Self.context.render(img, toBitmap: &rgba, rowBytes: w * 4, bounds: CGRect(x: ext.minX, y: ext.minY, width: CGFloat(w), height: CGFloat(h)),
                              format: .RGBA8, colorSpace: cs)
        rgba.withUnsafeMutableBufferPointer { p in
            for i in stride(from: 0, to: p.count, by: 4) {
                let a = p[i + 3]
                if a > 0 && a < 255 {
                    let k = 255 / Float(a)
                    p[i] = UInt8(min(255, Float(p[i]) * k)); p[i + 1] = UInt8(min(255, Float(p[i + 1]) * k)); p[i + 2] = UInt8(min(255, Float(p[i + 2]) * k))
                }
            }
        }
        self.init(width: w, height: h, pixels: rgba)
    }

    /// The colour at a pixel (0…1, gamma-encoded).
    public func color(x: Int, y: Int) -> RGB {
        let i = (max(0, min(height - 1, y)) * width + max(0, min(width - 1, x))) * 4
        return RGB(Double(pixels[i]) / 255, Double(pixels[i + 1]) / 255, Double(pixels[i + 2]) / 255)
    }

    /// The average colour in a `(2r+1)²` square around a pixel.
    public func averageColor(x: Int, y: Int, radius r: Int) -> RGB {
        var s = (0.0, 0.0, 0.0), n = 0.0
        for yy in max(0, y - r)...min(height - 1, y + r) {
            for xx in max(0, x - r)...min(width - 1, x + r) {
                let i = (yy * width + xx) * 4
                s.0 += Double(pixels[i]); s.1 += Double(pixels[i + 1]); s.2 += Double(pixels[i + 2]); n += 1
            }
        }
        guard n > 0 else { return color(x: x, y: y) }
        return RGB(s.0 / n / 255, s.1 / n / 255, s.2 / n / 255)
    }
}

/// CIE L*a*b* (D65) per pixel, for perceptual colour distances.
public struct LabImage: Sendable {
    public let width: Int
    public let height: Int
    /// L, a, b interleaved.
    public var lab: [Float]

    private static let linear: [Float] = (0..<256).map { i in
        let c = Float(i) / 255
        return c <= 0.04045 ? c / 12.92 : powf((c + 0.055) / 1.055, 2.4)
    }

    public init(_ img: RGBABitmap) {
        width = img.width; height = img.height
        var out = [Float](repeating: 0, count: img.width * img.height * 3)
        let lin = Self.linear
        img.pixels.withUnsafeBufferPointer { p in
            out.withUnsafeMutableBufferPointer { o in
                lin.withUnsafeBufferPointer { l in
                    for i in 0..<(img.width * img.height) {
                        let v = Self.labLinear(l[Int(p[i * 4])], l[Int(p[i * 4 + 1])], l[Int(p[i * 4 + 2])])
                        o[i * 3] = v.x; o[i * 3 + 1] = v.y; o[i * 3 + 2] = v.z
                    }
                }
            }
        }
        lab = out
    }

    /// Lab of a gamma-encoded sRGB colour.
    public static func lab(_ c: RGB) -> SIMD3<Float> {
        func lin(_ v: Double) -> Float { let c = Float(min(max(v, 0), 1)); return c <= 0.04045 ? c / 12.92 : powf((c + 0.055) / 1.055, 2.4) }
        return labLinear(lin(c.r), lin(c.g), lin(c.b))
    }

    @inline(__always) static func labLinear(_ r: Float, _ g: Float, _ b: Float) -> SIMD3<Float> {
        let x = (0.4124 * r + 0.3576 * g + 0.1805 * b) / 0.95047
        let y = 0.2126 * r + 0.7152 * g + 0.0722 * b
        let z = (0.0193 * r + 0.1192 * g + 0.9505 * b) / 1.08883
        @inline(__always) func f(_ t: Float) -> Float { t > 0.008856 ? cbrtf(t) : 7.787 * t + 16.0 / 116.0 }
        let fx = f(x), fy = f(y), fz = f(z)
        return SIMD3(116 * fy - 16, 500 * (fx - fy), 200 * (fy - fz))
    }

    public func at(_ i: Int) -> SIMD3<Float> { SIMD3(lab[i * 3], lab[i * 3 + 1], lab[i * 3 + 2]) }
}
