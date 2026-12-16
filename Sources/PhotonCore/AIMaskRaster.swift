import CoreGraphics
import CoreImage
import CoreVideo
import Foundation

// Small CPU raster toolkit for the AI masks: the masks are worked out at an analysis size
// (about 1000–1500 px on the long edge), then scaled back onto the photo.

/// A single-channel float raster, row 0 = top.
struct MaskPlane {
    var w: Int, h: Int
    var v: [Float]

    init(w: Int, h: Int, fill: Float = 0) { self.w = w; self.h = h; v = [Float](repeating: fill, count: w * h) }
    init(w: Int, h: Int, v: [Float]) { self.w = w; self.h = h; self.v = v }

    var count: Int { w * h }
    subscript(x: Int, y: Int) -> Float {
        get { v[y * w + x] }
        set { v[y * w + x] = newValue }
    }

    /// Value at a clamped position.
    func at(_ x: Int, _ y: Int) -> Float { v[min(max(y, 0), h - 1) * w + min(max(x, 0), w - 1)] }

    func map(_ f: (Float) -> Float) -> MaskPlane { MaskPlane(w: w, h: h, v: v.map(f)) }
    static func zip(_ a: MaskPlane, _ b: MaskPlane, _ f: (Float, Float) -> Float) -> MaskPlane {
        var o = a
        for i in 0..<a.count { o.v[i] = f(a.v[i], b.v[i]) }
        return o
    }
    static func * (a: MaskPlane, b: MaskPlane) -> MaskPlane { zip(a, b, *) }
    func clamped() -> MaskPlane { map { min(max($0, 0), 1) } }
    var sum: Float { v.reduce(0, +) }
    var mean: Float { count > 0 ? sum / Float(count) : 0 }

    // MARK: Filters

    /// Mean over a (2r+1)² window, edges handled by shrinking the window.
    func boxBlur(_ r: Int) -> MaskPlane {
        guard r > 0 else { return self }
        return MaskPlane(w: w, h: h, v: MaskPlane.box(v, w, h, r))
    }

    static func box(_ a: [Float], _ w: Int, _ h: Int, _ r: Int) -> [Float] {
        var tmp = [Float](repeating: 0, count: w * h)
        var out = tmp
        var pre = [Double](repeating: 0, count: max(w, h) + 1)
        a.withUnsafeBufferPointer { a in
            tmp.withUnsafeMutableBufferPointer { t in
                for y in 0..<h {
                    let row = y * w
                    for x in 0..<w { pre[x + 1] = pre[x] + Double(a[row + x]) }
                    for x in 0..<w {
                        let lo = max(0, x - r), hi = min(w, x + r + 1)
                        t[row + x] = Float((pre[hi] - pre[lo]) / Double(hi - lo))
                    }
                }
            }
        }
        tmp.withUnsafeBufferPointer { t in
            out.withUnsafeMutableBufferPointer { o in
                for x in 0..<w {
                    for y in 0..<h { pre[y + 1] = pre[y] + Double(t[y * w + x]) }
                    for y in 0..<h {
                        let lo = max(0, y - r), hi = min(h, y + r + 1)
                        o[y * w + x] = Float((pre[hi] - pre[lo]) / Double(hi - lo))
                    }
                }
            }
        }
        return out
    }

    /// Edge-following smoothing (He et al.'s guided filter) with a grey guide.
    func guided(by guide: MaskPlane, r: Int, eps: Float) -> MaskPlane {
        let I = guide.v, p = v
        let mI = MaskPlane.box(I, w, h, r), mP = MaskPlane.box(p, w, h, r)
        var II = I, IP = I
        for i in 0..<count { II[i] = I[i] * I[i]; IP[i] = I[i] * p[i] }
        let mII = MaskPlane.box(II, w, h, r), mIP = MaskPlane.box(IP, w, h, r)
        var a = mI, b = mI
        for i in 0..<count {
            let varI = mII[i] - mI[i] * mI[i], cov = mIP[i] - mI[i] * mP[i]
            a[i] = cov / (varI + eps)
            b[i] = mP[i] - a[i] * mI[i]
        }
        let mA = MaskPlane.box(a, w, h, r), mB = MaskPlane.box(b, w, h, r)
        var o = self
        for i in 0..<count { o.v[i] = min(max(mA[i] * I[i] + mB[i], 0), 1) }
        return o
    }

    /// Separable max (dilate) or min (erode) over a (2r+1)² square.
    func morph(_ r: Int, max isMax: Bool) -> MaskPlane {
        guard r > 0 else { return self }
        var tmp = v, out = v
        for y in 0..<h {
            let row = y * w
            for x in 0..<w {
                var m = v[row + x]
                for k in max(0, x - r)...min(w - 1, x + r) { m = isMax ? Swift.max(m, v[row + k]) : Swift.min(m, v[row + k]) }
                tmp[row + x] = m
            }
        }
        for x in 0..<w {
            for y in 0..<h {
                var m = tmp[y * w + x]
                for k in max(0, y - r)...min(h - 1, y + r) { m = isMax ? Swift.max(m, tmp[k * w + x]) : Swift.min(m, tmp[k * w + x]) }
                out[y * w + x] = m
            }
        }
        return MaskPlane(w: w, h: h, v: out)
    }
    func dilated(_ r: Int) -> MaskPlane { morph(r, max: true) }
    func eroded(_ r: Int) -> MaskPlane { morph(r, max: false) }

    /// Resamples to another size (bilinear), for combining rasters made at different sizes.
    func resized(_ W: Int, _ H: Int) -> MaskPlane {
        if W == w && H == h { return self }
        var o = MaskPlane(w: W, h: H)
        let sx = Float(w) / Float(W), sy = Float(h) / Float(H)
        for y in 0..<H {
            let fy = max(0, (Float(y) + 0.5) * sy - 0.5), y0 = min(Int(fy), h - 1), y1 = min(y0 + 1, h - 1), ty = fy - Float(y0)
            for x in 0..<W {
                let fx = max(0, (Float(x) + 0.5) * sx - 0.5), x0 = min(Int(fx), w - 1), x1 = min(x0 + 1, w - 1), tx = fx - Float(x0)
                let a = v[y0 * w + x0] * (1 - tx) + v[y0 * w + x1] * tx
                let b = v[y1 * w + x0] * (1 - tx) + v[y1 * w + x1] * tx
                o.v[y * W + x] = a * (1 - ty) + b * ty
            }
        }
        return o
    }

    // MARK: Regions

    /// 4-connected components of `on` pixels: a label per pixel (-1 = off) and each component's size
    /// and whether it touches the top row / any border.
    struct Components { var label: [Int32]; var size: [Int]; var touchesTop: [Bool]; var touchesBorder: [Bool] }

    static func components(_ on: [Bool], _ w: Int, _ h: Int) -> Components {
        var label = [Int32](repeating: -1, count: w * h)
        var c = Components(label: [], size: [], touchesTop: [], touchesBorder: [])
        var stack: [Int32] = []
        for start in 0..<(w * h) where on[start] && label[start] < 0 {
            let id = Int32(c.size.count)
            var size = 0, top = false, border = false
            label[start] = id; stack.append(Int32(start))
            while let p = stack.popLast() {
                let i = Int(p), x = i % w, y = i / w
                size += 1
                if y == 0 { top = true }
                if x == 0 || y == 0 || x == w - 1 || y == h - 1 { border = true }
                if x > 0, on[i - 1], label[i - 1] < 0 { label[i - 1] = id; stack.append(Int32(i - 1)) }
                if x < w - 1, on[i + 1], label[i + 1] < 0 { label[i + 1] = id; stack.append(Int32(i + 1)) }
                if y > 0, on[i - w], label[i - w] < 0 { label[i - w] = id; stack.append(Int32(i - w)) }
                if y < h - 1, on[i + w], label[i + w] < 0 { label[i + w] = id; stack.append(Int32(i + w)) }
            }
            c.size.append(size); c.touchesTop.append(top); c.touchesBorder.append(border)
        }
        c.label = label
        return c
    }

    /// Fills polygons (top-left pixel coordinates) into a 0…1 raster.
    static func polygons(_ polys: [[CGPoint]], w: Int, h: Int, strokeWidth: CGFloat = 0) -> MaskPlane {
        var out = MaskPlane(w: w, h: h)
        guard polys.contains(where: { $0.count >= 2 }) else { return out }
        let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w,
                            space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue)!
        ctx.translateBy(x: 0, y: CGFloat(h)); ctx.scaleBy(x: 1, y: -1)
        ctx.setFillColor(gray: 1, alpha: 1); ctx.setStrokeColor(gray: 1, alpha: 1)
        ctx.setLineWidth(strokeWidth); ctx.setLineJoin(.round); ctx.setLineCap(.round)
        for p in polys where p.count >= 2 {
            ctx.beginPath(); ctx.addLines(between: p); ctx.closePath()
            if strokeWidth > 0 { ctx.drawPath(using: .fillStroke) } else { ctx.fillPath() }
        }
        guard let data = ctx.data else { return out }
        let px = data.bindMemory(to: UInt8.self, capacity: w * h)
        for y in 0..<h { for x in 0..<w { out.v[y * w + x] = Float(px[y * ctx.bytesPerRow + x]) / 255 } }
        return out
    }

    /// Draws one closed CGPath (top-left pixel coordinates).
    static func path(_ path: CGPath, w: Int, h: Int) -> MaskPlane {
        var out = MaskPlane(w: w, h: h)
        let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w,
                            space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue)!
        ctx.translateBy(x: 0, y: CGFloat(h)); ctx.scaleBy(x: 1, y: -1)
        ctx.setFillColor(gray: 1, alpha: 1)
        ctx.addPath(path); ctx.fillPath()
        guard let data = ctx.data else { return out }
        let px = data.bindMemory(to: UInt8.self, capacity: w * h)
        for y in 0..<h { for x in 0..<w { out.v[y * w + x] = Float(px[y * ctx.bytesPerRow + x]) / 255 } }
        return out
    }

    // MARK: Conversions

    /// 8-bit grey CIImage (value in r = g = b, alpha 1), extent (0, 0, w, h), not colour managed.
    func ciImage() -> CIImage {
        var bytes = [UInt8](repeating: 0, count: count)
        for i in 0..<count { bytes[i] = UInt8(min(max(v[i], 0), 1) * 255 + 0.5) }
        let provider = CGDataProvider(data: Data(bytes) as CFData)!
        let cg = CGImage(width: w, height: h, bitsPerComponent: 8, bitsPerPixel: 8, bytesPerRow: w,
                         space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.none.rawValue),
                         provider: provider, decode: nil, shouldInterpolate: true, intent: .defaultIntent)!
        return CIImage(cgImage: cg, options: [.colorSpace: NSNull()])
    }

    /// The red channel of `image` resampled to w×h (no colour management): for Vision's masks.
    static func from(_ image: CIImage, w: Int, h: Int) -> MaskPlane {
        let e = image.extent
        let fitted = image.clampedToExtent()
            .transformed(by: CGAffineTransform(translationX: -e.minX, y: -e.minY))
            .transformed(by: CGAffineTransform(scaleX: CGFloat(w) / e.width, y: CGFloat(h) / e.height))
        var buf = [Float](repeating: 0, count: w * h * 4)
        AIMasks.ctx.render(fitted, toBitmap: &buf, rowBytes: w * 16, bounds: CGRect(x: 0, y: 0, width: w, height: h),
                           format: .RGBAf, colorSpace: nil)
        var o = MaskPlane(w: w, h: h)
        for i in 0..<(w * h) { o.v[i] = buf[i * 4] }
        return o
    }

    /// A Vision float/byte mask buffer resampled to w×h.
    static func from(_ pb: CVPixelBuffer, w: Int, h: Int) -> MaskPlane {
        from(CIImage(cvPixelBuffer: pb, options: [.colorSpace: NSNull()]), w: w, h: h)
    }
}

/// The photo at analysis size: sRGB-encoded channels (0…1, row 0 = top) plus a CGImage for Vision.
struct MaskRGB {
    let w: Int, h: Int
    var r: [Float], g: [Float], b: [Float]
    let cg: CGImage

    /// Renders `image` (any extent) to exactly w×h, high-quality downscaled.
    init?(_ image: CIImage, w: Int, h: Int) {
        let e = image.extent
        guard w > 0, h > 0, !e.isEmpty, !e.isInfinite else { return nil }
        let sx = CGFloat(w) / e.width, sy = CGFloat(h) / e.height
        var src = image.transformed(by: CGAffineTransform(translationX: -e.minX, y: -e.minY))
        if sy < 0.75 {
            src = src.clampedToExtent().applyingFilter("CILanczosScaleTransform", parameters: [
                kCIInputScaleKey: sy, kCIInputAspectRatioKey: sx / sy])
        } else {
            src = src.clampedToExtent().transformed(by: CGAffineTransform(scaleX: sx, y: sy))
        }
        var bytes = [UInt8](repeating: 0, count: w * h * 4)
        let cs = CGColorSpace(name: CGColorSpace.sRGB)!
        AIMasks.ctx.render(src, toBitmap: &bytes, rowBytes: w * 4, bounds: CGRect(x: 0, y: 0, width: w, height: h),
                           format: .RGBA8, colorSpace: cs)
        let n = w * h
        r = [Float](repeating: 0, count: n); g = r; b = r
        for i in 0..<n {
            r[i] = Float(bytes[i * 4]) / 255; g[i] = Float(bytes[i * 4 + 1]) / 255; b[i] = Float(bytes[i * 4 + 2]) / 255
            bytes[i * 4 + 3] = 255
        }
        guard let provider = CGDataProvider(data: Data(bytes) as CFData),
              let cg = CGImage(width: w, height: h, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: w * 4, space: cs,
                               bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipLast.rawValue), provider: provider,
                               decode: nil, shouldInterpolate: true, intent: .defaultIntent) else { return nil }
        self.w = w; self.h = h; self.cg = cg
    }

    /// Analysis size for an extent: long edge `edge` (never upscaled past the photo).
    static func size(for e: CGRect, edge: CGFloat) -> (w: Int, h: Int) {
        let s = min(1, edge / max(e.width, e.height))
        return (max(1, Int((e.width * s).rounded())), max(1, Int((e.height * s).rounded())))
    }

    /// Encoded (perceptual) luminance.
    var luma: MaskPlane {
        var o = MaskPlane(w: w, h: h)
        for i in 0..<(w * h) { o.v[i] = 0.2126 * r[i] + 0.7152 * g[i] + 0.0722 * b[i] }
        return o
    }

    /// YCbCr chroma (Cb, Cr around 0.5) for skin tests.
    func cbcr(_ i: Int) -> (y: Float, cb: Float, cr: Float) {
        let y = 0.299 * r[i] + 0.587 * g[i] + 0.114 * b[i]
        return (y, 0.5 + (b[i] - y) * 0.564, 0.5 + (r[i] - y) * 0.713)
    }
}

@inline(__always) func aiSmooth(_ a: Float, _ b: Float, _ x: Float) -> Float {
    let t = min(max((x - a) / (b - a), 0), 1)
    return t * t * (3 - 2 * t)
}

// TEMP debug
extension MaskPlane {
    func debugDump(_ name: String) {
        guard let d = ProcessInfo.processInfo.environment["AIMASK_DUMPDIR"] else { return }
        try? AIMasks.ctx.writePNGRepresentation(of: ciImage(), to: URL(fileURLWithPath: d).appendingPathComponent(name + ".png"),
                                                 format: .RGBA8, colorSpace: CGColorSpace(name: CGColorSpace.sRGB)!)
    }
}
