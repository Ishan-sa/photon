import CoreGraphics
import CoreImage
import Foundation

// Shared pieces for Photoshop's content-aware features (Content-Aware Fill, Patch, Content-Aware
// Move, Red Eye, Content-Aware Scale): a float RGB(A) picture, masks as Float arrays, distance-based
// dilation and a fast Laplace solver for gradient-domain (Poisson) blending.

/// A picture as floats: `rgb` 3 per pixel (gamma-encoded numbers in the profile it was read in,
/// 0…1, floats from a 16-bit or wide-gamut document), `alpha` 1 per pixel, rows top first.
public struct CAImage: Sendable, Equatable {
    public var width: Int
    public var height: Int
    public var rgb: [Float]
    public var alpha: [Float]
    /// The document's own numbers in a CMYK or Lab document (ContentAwareInk.swift); nil in any other.
    public var ink: CAInk?

    public init(width: Int, height: Int, rgb: [Float], alpha: [Float]? = nil) {
        self.width = width; self.height = height; self.rgb = rgb
        self.alpha = alpha ?? [Float](repeating: 1, count: width * height)
    }

    public init(width: Int, height: Int, color: (Float, Float, Float) = (0, 0, 0)) {
        self.width = width; self.height = height
        rgb = [Float](repeating: 0, count: width * height * 3)
        for i in 0..<(width * height) { rgb[i * 3] = color.0; rgb[i * 3 + 1] = color.1; rgb[i * 3 + 2] = color.2 }
        alpha = [Float](repeating: 1, count: width * height)
    }

    public var count: Int { width * height }

    @inline(__always) public func pixel(_ x: Int, _ y: Int) -> (Float, Float, Float) {
        let i = (y * width + x) * 3
        return (rgb[i], rgb[i + 1], rgb[i + 2])
    }

    /// Bilinear sample at a pixel-centre position (clamped to the edges).
    @inline(__always) public func sample(_ x: Float, _ y: Float) -> (Float, Float, Float, Float) {
        let fx = max(0, min(Float(width - 1), x)), fy = max(0, min(Float(height - 1), y))
        let x0 = Int(fx), y0 = Int(fy)
        let x1 = min(width - 1, x0 + 1), y1 = min(height - 1, y0 + 1)
        let tx = fx - Float(x0), ty = fy - Float(y0)
        func c(_ xx: Int, _ yy: Int, _ k: Int) -> Float { rgb[(yy * width + xx) * 3 + k] }
        func a(_ xx: Int, _ yy: Int) -> Float { alpha[yy * width + xx] }
        func mix(_ v00: Float, _ v10: Float, _ v01: Float, _ v11: Float) -> Float {
            (v00 * (1 - tx) + v10 * tx) * (1 - ty) + (v01 * (1 - tx) + v11 * tx) * ty
        }
        return (mix(c(x0, y0, 0), c(x1, y0, 0), c(x0, y1, 0), c(x1, y1, 0)),
                mix(c(x0, y0, 1), c(x1, y0, 1), c(x0, y1, 1), c(x1, y1, 1)),
                mix(c(x0, y0, 2), c(x1, y0, 2), c(x0, y1, 2), c(x1, y1, 2)),
                mix(a(x0, y0), a(x1, y0), a(x0, y1), a(x1, y1)))
    }

    /// The pixels of `rect` (clamped to the picture).
    public func cropped(_ rect: CGRect) -> CAImage {
        let r = rect.integral.intersection(CGRect(x: 0, y: 0, width: width, height: height))
        guard !r.isNull, r.width >= 1, r.height >= 1 else { return CAImage(width: 1, height: 1) }
        let x0 = Int(r.minX), y0 = Int(r.minY), w = Int(r.width), h = Int(r.height)
        var out = CAImage(width: w, height: h)
        for y in 0..<h {
            for x in 0..<w {
                let s = (y0 + y) * width + x0 + x, d = y * w + x
                out.rgb[d * 3] = rgb[s * 3]; out.rgb[d * 3 + 1] = rgb[s * 3 + 1]; out.rgb[d * 3 + 2] = rgb[s * 3 + 2]
                out.alpha[d] = alpha[s]
            }
        }
        out.ink = croppedInk(x0, y0, w, h)
        return out
    }

    /// Resampled to `w`×`h` (box-filtered when shrinking, bilinear when growing).
    public func resized(_ w: Int, _ h: Int) -> CAImage {
        guard w != width || h != height else { return self }
        var out = CAImage(width: w, height: h)
        let sx = Float(width) / Float(w), sy = Float(height) / Float(h)
        if sx > 1.0001 || sy > 1.0001 {
            for y in 0..<h {
                let ya = Float(y) * sy, yb = Float(y + 1) * sy
                for x in 0..<w {
                    let xa = Float(x) * sx, xb = Float(x + 1) * sx
                    var acc: (Float, Float, Float, Float) = (0, 0, 0, 0), n: Float = 0
                    for yy in Int(ya)..<max(Int(ya) + 1, min(height, Int(yb.rounded(.up)))) {
                        for xx in Int(xa)..<max(Int(xa) + 1, min(width, Int(xb.rounded(.up)))) {
                            let i = yy * width + xx
                            acc.0 += rgb[i * 3]; acc.1 += rgb[i * 3 + 1]; acc.2 += rgb[i * 3 + 2]; acc.3 += alpha[i]; n += 1
                        }
                    }
                    let d = y * w + x
                    out.rgb[d * 3] = acc.0 / n; out.rgb[d * 3 + 1] = acc.1 / n; out.rgb[d * 3 + 2] = acc.2 / n; out.alpha[d] = acc.3 / n
                }
            }
        } else {
            for y in 0..<h {
                for x in 0..<w {
                    let s = sample((Float(x) + 0.5) * sx - 0.5, (Float(y) + 0.5) * sy - 0.5)
                    let d = y * w + x
                    out.rgb[d * 3] = s.0; out.rgb[d * 3 + 1] = s.1; out.rgb[d * 3 + 2] = s.2; out.alpha[d] = s.3
                }
            }
        }
        out.ink = resizedInk(w, h)
        return out
    }

    // MARK: Core Graphics / Core Image

    /// Reads a CGImage (sRGB unless `colorSpace` says otherwise); alpha unpremultiplied.
    public init(cgImage cg: CGImage, colorSpace: CGColorSpace? = nil) {
        let w = cg.width, h = cg.height
        var buf = [UInt8](repeating: 0, count: w * h * 4)
        let cs = colorSpace ?? CGColorSpace(name: CGColorSpace.sRGB)!
        let ctx = CGContext(data: &buf, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4, space: cs,
                            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        ctx.draw(cg, in: CGRect(x: 0, y: 0, width: w, height: h))
        self.init(rgbaPremultiplied: buf, width: w, height: h)
    }

    /// Renders a CIImage's `rect` (CI coordinates, y-up) into a picture (rows top first).
    public init(ciImage img: CIImage, rect: CGRect, colorSpace: CGColorSpace? = nil) {
        let r = rect.integral
        let w = max(1, Int(r.width)), h = max(1, Int(r.height))
        var buf = [UInt8](repeating: 0, count: w * h * 4)
        CAImage.context.render(img, toBitmap: &buf, rowBytes: w * 4, bounds: CGRect(x: r.minX, y: r.minY, width: CGFloat(w), height: CGFloat(h)),
                               format: .RGBA8, colorSpace: colorSpace ?? CGColorSpace(name: CGColorSpace.sRGB)!)
        self.init(rgbaPremultiplied: buf, width: w, height: h)
    }

    init(rgbaPremultiplied buf: [UInt8], width w: Int, height h: Int) {
        var rgb = [Float](repeating: 0, count: w * h * 3)
        var alpha = [Float](repeating: 0, count: w * h)
        for i in 0..<(w * h) {
            let a = Float(buf[i * 4 + 3]) / 255
            alpha[i] = a
            let k: Float = a > 0 ? 1 / (255 * a) : 0
            rgb[i * 3] = min(1, Float(buf[i * 4]) * k); rgb[i * 3 + 1] = min(1, Float(buf[i * 4 + 1]) * k); rgb[i * 3 + 2] = min(1, Float(buf[i * 4 + 2]) * k)
        }
        self.init(width: w, height: h, rgb: rgb, alpha: alpha)
    }

    nonisolated(unsafe) static let context = CIContext(options: [.cacheIntermediates: false])

    // MARK: At a document's colour space and depth

    /// Renders a CIImage's `rect` (CI coordinates, y-up) as a document's pixels are: numbers in its
    /// profile. An 8-bit sRGB document reads 8-bit sRGB exactly as before; any other (16 bits, or
    /// a wider profile) reads floats, so fine steps and colours outside sRGB come through whole.
    public init(ciImage img: CIImage, rect: CGRect, format f: DocPixelFormat) {
        guard f.wide else { self.init(ciImage: img, rect: rect, colorSpace: f.space.cgSpace); return }
        let r = rect.integral
        let w = max(1, Int(r.width)), h = max(1, Int(r.height))
        var buf = [Float](repeating: 0, count: w * h * 4)
        CAImage.context.render(img, toBitmap: &buf, rowBytes: w * 16, bounds: CGRect(x: r.minX, y: r.minY, width: CGFloat(w), height: CGFloat(h)),
                               format: .RGBAf, colorSpace: f.space.cgSpace)
        var rgb = [Float](repeating: 0, count: w * h * 3)
        var alpha = [Float](repeating: 0, count: w * h)
        for i in 0..<(w * h) {
            let a = min(max(buf[i * 4 + 3], 0), 1)
            alpha[i] = a
            guard a > 0 else { continue }
            rgb[i * 3] = buf[i * 4] / a; rgb[i * 3 + 1] = buf[i * 4 + 1] / a; rgb[i * 3 + 2] = buf[i * 4 + 2] / a
        }
        self.init(width: w, height: h, rgb: rgb, alpha: alpha)
        ink = CAInk(img, rect: r, space: f.space)
    }

    /// As an RGBA CGImage in a document's profile: 8-bit sRGB for an 8-bit sRGB document (exactly
    /// as `cgImage(mask:colorSpace:)`), else 32-bit floats, clipped to the profile's gamut as the
    /// stored pixels will be (`DocumentPackage.addAsset(image:format:)` takes it to the depth).
    public func cgImage(mask: [Float]? = nil, format f: DocPixelFormat) -> CGImage? {
        guard f.wide else { return cgImage(mask: mask, colorSpace: f.space.cgSpace) }
        var buf = [Float](repeating: 0, count: count * 4)
        let a = mask ?? alpha
        for i in 0..<count {
            let al = max(0, min(1, a[i]))
            buf[i * 4 + 3] = al
            for c in 0..<3 { buf[i * 4 + c] = max(0, min(1, rgb[i * 3 + c])) * al }
        }
        let data = buf.withUnsafeBufferPointer { Data(buffer: $0) }
        guard let provider = CGDataProvider(data: data as CFData) else { return nil }
        let out = CGImage(width: width, height: height, bitsPerComponent: 32, bitsPerPixel: 128, bytesPerRow: width * 16,
                          space: f.space.cgSpace,
                          bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.floatComponents.rawValue
                                                       | CGBitmapInfo.byteOrder32Little.rawValue),
                          provider: provider, decode: nil, shouldInterpolate: true, intent: .defaultIntent)
        if let ink, f.space.hasPlanes, ink.space.isLab == f.space.isLab { out?.carriedInk = ink.bitmap(width, height, alpha: a) }
        return out
    }

    /// As an RGBA CGImage (alpha from `alpha`, or `mask` if given), in sRGB unless told otherwise.
    public func cgImage(mask: [Float]? = nil, colorSpace: CGColorSpace? = nil) -> CGImage? {
        var buf = [UInt8](repeating: 0, count: count * 4)
        let a = mask ?? alpha
        for i in 0..<count {
            let al = max(0, min(1, a[i]))
            buf[i * 4 + 3] = UInt8((al * 255).rounded())
            for c in 0..<3 { buf[i * 4 + c] = UInt8((max(0, min(1, rgb[i * 3 + c])) * al * 255).rounded()) }
        }
        guard let provider = CGDataProvider(data: Data(buf) as CFData) else { return nil }
        return CGImage(width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: width * 4,
                       space: colorSpace ?? CGColorSpace(name: CGColorSpace.sRGB)!,
                       bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue),
                       provider: provider, decode: nil, shouldInterpolate: true, intent: .defaultIntent)
    }

    /// Luma (Rec. 601) per pixel.
    public var luma: [Float] {
        var out = [Float](repeating: 0, count: count)
        for i in 0..<count { out[i] = 0.299 * rgb[i * 3] + 0.587 * rgb[i * 3 + 1] + 0.114 * rgb[i * 3 + 2] }
        return out
    }
}

/// Grey masks (0…1 per pixel, rows top first) and their helpers.
public enum CAMask {
    /// A grey CGImage (or the red channel of a colour one) as 0…1 values, resized to `w`×`h`.
    public static func from(cgImage cg: CGImage, width w: Int, height h: Int) -> [Float] {
        var buf = [UInt8](repeating: 0, count: w * h)
        let ctx = CGContext(data: &buf, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w,
                            space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue)!
        ctx.interpolationQuality = .medium
        ctx.draw(cg, in: CGRect(x: 0, y: 0, width: w, height: h))
        return buf.map { Float($0) / 255 }
    }

    /// The grey CIImage (value in red) of `rect` (CI coordinates) as 0…1 values, rows top first.
    public static func from(ciImage img: CIImage, rect: CGRect) -> [Float] {
        let r = rect.integral
        let w = max(1, Int(r.width)), h = max(1, Int(r.height))
        var buf = [UInt8](repeating: 0, count: w * h * 4)
        CAImage.context.render(img, toBitmap: &buf, rowBytes: w * 4, bounds: CGRect(x: r.minX, y: r.minY, width: CGFloat(w), height: CGFloat(h)),
                               format: .RGBA8, colorSpace: nil)
        return (0..<(w * h)).map { Float(buf[$0 * 4]) / 255 }
    }

    public static func cgImage(_ m: [Float], width w: Int, height h: Int) -> CGImage? {
        let bytes = m.map { UInt8((max(0, min(1, $0)) * 255).rounded()) }
        guard let provider = CGDataProvider(data: Data(bytes) as CFData) else { return nil }
        return CGImage(width: w, height: h, bitsPerComponent: 8, bitsPerPixel: 8, bytesPerRow: w, space: CGColorSpaceCreateDeviceGray(),
                       bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.none.rawValue), provider: provider, decode: nil,
                       shouldInterpolate: true, intent: .defaultIntent)
    }

    /// Bounds of the pixels above `threshold` (px, top-left origin); nil if none.
    public static func bounds(_ m: [Float], width w: Int, height h: Int, threshold: Float = 0.5) -> CGRect? {
        var x0 = w, y0 = h, x1 = -1, y1 = -1
        for y in 0..<h { for x in 0..<w where m[y * w + x] > threshold {
            x0 = min(x0, x); x1 = max(x1, x); y0 = min(y0, y); y1 = max(y1, y)
        } }
        return x1 < 0 ? nil : CGRect(x: x0, y: y0, width: x1 - x0 + 1, height: y1 - y0 + 1)
    }

    /// Distance (px) from each pixel to the nearest `true` one (two-pass chamfer 3-4, ≈ Euclidean).
    public static func distance(to set: [Bool], width w: Int, height h: Int) -> [Float] {
        let big: Float = 1e9
        var d = set.map { $0 ? Float(0) : big }
        let a: Float = 1, b: Float = 1.4142
        for y in 0..<h { for x in 0..<w {
            let i = y * w + x
            var v = d[i]
            if x > 0 { v = min(v, d[i - 1] + a) }
            if y > 0 {
                v = min(v, d[i - w] + a)
                if x > 0 { v = min(v, d[i - w - 1] + b) }
                if x < w - 1 { v = min(v, d[i - w + 1] + b) }
            }
            d[i] = v
        } }
        for y in stride(from: h - 1, through: 0, by: -1) { for x in stride(from: w - 1, through: 0, by: -1) {
            let i = y * w + x
            var v = d[i]
            if x < w - 1 { v = min(v, d[i + 1] + a) }
            if y < h - 1 {
                v = min(v, d[i + w] + a)
                if x < w - 1 { v = min(v, d[i + w + 1] + b) }
                if x > 0 { v = min(v, d[i + w - 1] + b) }
            }
            d[i] = v
        } }
        return d
    }

    /// `set` grown by `radius` px.
    public static func dilate(_ set: [Bool], width w: Int, height h: Int, radius: Float) -> [Bool] {
        guard radius > 0 else { return set }
        return distance(to: set, width: w, height: h).map { $0 <= radius }
    }

    /// `set` shrunk by `radius` px.
    public static func erode(_ set: [Bool], width w: Int, height h: Int, radius: Float) -> [Bool] {
        guard radius > 0 else { return set }
        return dilate(set.map { !$0 }, width: w, height: h, radius: radius).map { !$0 }
    }

    /// Separable box blur, `radius` px (edges clamped), `passes` times (3 ≈ Gaussian).
    public static func blur(_ m: [Float], width w: Int, height h: Int, radius r: Int, passes: Int = 2) -> [Float] {
        guard r > 0 else { return m }
        var a = m, tmp = m
        let k = 1 / Float(2 * r + 1)
        for _ in 0..<passes {
            for y in 0..<h {
                var acc: Float = 0
                for dx in -r...r { acc += a[y * w + max(0, min(w - 1, dx))] }
                for x in 0..<w {
                    tmp[y * w + x] = acc * k
                    acc += a[y * w + min(w - 1, x + r + 1)] - a[y * w + max(0, x - r)]
                }
            }
            for x in 0..<w {
                var acc: Float = 0
                for dy in -r...r { acc += tmp[max(0, min(h - 1, dy)) * w + x] }
                for y in 0..<h {
                    a[y * w + x] = acc * k
                    acc += tmp[min(h - 1, y + r + 1) * w + x] - tmp[max(0, y - r) * w + x]
                }
            }
        }
        return a
    }
}

/// Gradient-domain blending: `harmonic` fills the unknown pixels of a field so it varies as
/// smoothly as possible (Laplace's equation) from the known values around them. Adding that
/// field to a pasted patch is Poisson cloning (Pérez et al. 2003): the patch keeps its texture
/// and takes the colour and brightness of the place it lands, like Photoshop's healing.
public enum CABlend {
    /// Solves Laplace's equation for the `unknown` pixels of `values` (`channels` per pixel),
    /// keeping the `known` ones fixed (others are ignored; nil = every pixel that isn't unknown);
    /// coarse-to-fine so big areas converge in a few sweeps.
    public static func harmonic(_ values: [Float], unknown: [Bool], known: [Bool]? = nil, width w: Int, height h: Int, channels nc: Int = 3) -> [Float] {
        guard unknown.contains(true) else { return values }
        // 0 ignored, 1 known, 2 unknown
        var state = [UInt8](repeating: 0, count: w * h)
        for i in 0..<(w * h) { state[i] = unknown[i] ? 2 : (known?[i] ?? true) ? 1 : 0 }
        struct Level { var w: Int; var h: Int; var v: [Float]; var state: [UInt8] }
        var levels = [Level(w: w, h: h, v: values, state: state)]
        // coarser levels: known if any child is (their average), unknown if any child is
        while let l = levels.last, min(l.w, l.h) > 8, levels.count < 12 {
            let cw = (l.w + 1) / 2, ch = (l.h + 1) / 2
            var v = [Float](repeating: 0, count: cw * ch * nc)
            var st = [UInt8](repeating: 0, count: cw * ch)
            for y in 0..<ch { for x in 0..<cw {
                var n: Float = 0, anyUnknown = false
                var acc = [Float](repeating: 0, count: nc)
                for dy in 0..<2 { for dx in 0..<2 {
                    let sx = x * 2 + dx, sy = y * 2 + dy
                    guard sx < l.w, sy < l.h else { continue }
                    let s = l.state[sy * l.w + sx]
                    if s == 2 { anyUnknown = true }
                    guard s == 1 else { continue }
                    for c in 0..<nc { acc[c] += l.v[(sy * l.w + sx) * nc + c] }
                    n += 1
                } }
                let o = y * cw + x
                if n > 0 {
                    st[o] = 1
                    for c in 0..<nc { v[o * nc + c] = acc[c] / n }
                } else if anyUnknown { st[o] = 2 }
            } }
            levels.append(Level(w: cw, h: ch, v: v, state: st))
            if !st.contains(1) || !st.contains(2) { break }
        }
        // coarsest: unknown pixels start at the mean of the known ones
        var top = levels[levels.count - 1]
        var mean = [Float](repeating: 0, count: nc), n: Float = 0
        for i in 0..<(top.w * top.h) where top.state[i] == 1 { for c in 0..<nc { mean[c] += top.v[i * nc + c] }; n += 1 }
        if n > 0 { for c in 0..<nc { mean[c] /= n } }
        for i in 0..<(top.w * top.h) where top.state[i] == 2 { for c in 0..<nc { top.v[i * nc + c] = mean[c] } }
        relax(&top.v, top.state, top.w, top.h, nc, sweeps: 200)
        levels[levels.count - 1] = top
        for li in stride(from: levels.count - 2, through: 0, by: -1) {
            var l = levels[li]
            let c = levels[li + 1]
            for y in 0..<l.h { for x in 0..<l.w where l.state[y * l.w + x] == 2 {
                // from the coarser level: the nearest pixel that's been solved or known
                let cx = min(c.w - 1, x / 2), cy = min(c.h - 1, y / 2)
                for ch in 0..<nc { l.v[(y * l.w + x) * nc + ch] = c.v[(cy * c.w + cx) * nc + ch] }
            } }
            relax(&l.v, l.state, l.w, l.h, nc, sweeps: li == 0 ? 40 : 20)
            levels[li] = l
        }
        return levels[0].v
    }

    /// Red-black Gauss–Seidel sweeps with over-relaxation on the unknown pixels.
    static func relax(_ v: inout [Float], _ state: [UInt8], _ w: Int, _ h: Int, _ nc: Int, sweeps: Int) {
        let omega: Float = 1.7
        var idx: [[Int]] = [[], []]
        for i in 0..<(w * h) where state[i] == 2 { idx[(i % w + i / w) & 1].append(i) }
        guard !(idx[0].isEmpty && idx[1].isEmpty) else { return }
        v.withUnsafeMutableBufferPointer { p in
            state.withUnsafeBufferPointer { st in
                for _ in 0..<sweeps {
                    for parity in 0..<2 {
                        for i in idx[parity] {
                            let x = i % w, y = i / w
                            var n: Float = 0
                            var nb = (-1, -1, -1, -1)
                            if x > 0, st[i - 1] != 0 { nb.0 = i - 1; n += 1 }
                            if x < w - 1, st[i + 1] != 0 { nb.1 = i + 1; n += 1 }
                            if y > 0, st[i - w] != 0 { nb.2 = i - w; n += 1 }
                            if y < h - 1, st[i + w] != 0 { nb.3 = i + w; n += 1 }
                            guard n > 0 else { continue }
                            for c in 0..<nc {
                                var s: Float = 0
                                if nb.0 >= 0 { s += p[nb.0 * nc + c] }
                                if nb.1 >= 0 { s += p[nb.1 * nc + c] }
                                if nb.2 >= 0 { s += p[nb.2 * nc + c] }
                                if nb.3 >= 0 { s += p[nb.3 * nc + c] }
                                let old = p[i * nc + c]
                                p[i * nc + c] = old + omega * (s / n - old)
                            }
                        }
                    }
                }
            }
        }
    }

    /// Poisson cloning: `patch` pasted into `base` over `region` (both the same size) with its
    /// colour corrected so the seam disappears. `patch` must hold the pasted picture over the
    /// region and a pixel or two around it (the seam is measured there). `amount` (0…1) scales
    /// the correction (0 = a plain paste). Pixels outside `region` come back as `base`.
    public static func seamless(patch: CAImage, base: CAImage, region: [Bool], amount: Float = 1) -> CAImage {
        let w = base.width, h = base.height
        // correction = base − patch on the region's outside border, harmonic inside
        var diff = [Float](repeating: 0, count: w * h * 3)
        for i in 0..<(w * h) where !region[i] {
            for c in 0..<3 { diff[i * 3 + c] = base.rgb[i * 3 + c] - patch.rgb[i * 3 + c] }
        }
        // only the ring right outside the region is the boundary; the far field is ignored
        let ring = CAMask.dilate(region, width: w, height: h, radius: 1.5)
        let known = (0..<(w * h)).map { ring[$0] && !region[$0] }
        let corr = harmonic(diff, unknown: region, known: known, width: w, height: h)
        var out = base
        for i in 0..<(w * h) where region[i] {
            for c in 0..<3 { out.rgb[i * 3 + c] = max(0, min(1, patch.rgb[i * 3 + c] + amount * corr[i * 3 + c])) }
        }
        if let p = patch.ink, let b = base.ink {                // each ink by itself, the same way
            var d = [Float](repeating: 0, count: w * h * 4)
            for i in 0..<(w * h) where known[i] { for c in (i * 4)..<(i * 4 + 4) { d[c] = b.px[c] - p.px[c] } }
            let k = harmonic(d, unknown: region, known: known, width: w, height: h, channels: 4)
            for i in 0..<(w * h) where region[i] { for c in (i * 4)..<(i * 4 + 4) { out.ink?.px[c] = max(0, min(1, p.px[c] + amount * k[c])) } }
        }
        return out
    }
}
