import CoreGraphics
import CoreImage
import Foundation

// The content-aware tools in a CMYK or Lab document. Patches are found and seams judged on how the
// picture looks, as in any document; then the document's own numbers go through the same moves. Black
// ink stays black ink alone, and what a tool leaves alone comes back to the last level.

/// A work picture's numbers in a CMYK or Lab document: 4 per pixel, straight, as the planes hold them
/// (1 − C, 1 − M, 1 − Y, 1 − K; or L, a, b and nothing).
public struct CAInk: Sendable, Equatable {
    public var px: [Float]
    public var space: DocColorSpace

    /// What a pixel nobody wrote holds: no ink, or plain white.
    static func none(_ space: DocColorSpace) -> SIMD4<Float> { space.isLab ? SIMD4(1, 128 / 255, 128 / 255, 1) : SIMD4(1, 1, 1, 1) }

    init(count: Int, space: DocColorSpace) {
        px = [Float](repeating: 1, count: count * 4)
        self.space = space
        if space.isLab { let v = Self.none(space); for i in 0..<count { self[i] = v } }
    }

    @inline(__always) subscript(i: Int) -> SIMD4<Float> {
        get { SIMD4(px[i * 4], px[i * 4 + 1], px[i * 4 + 2], px[i * 4 + 3]) }
        set { px[i * 4] = newValue[0]; px[i * 4 + 1] = newValue[1]; px[i * 4 + 2] = newValue[2]; px[i * 4 + 3] = newValue[3] }
    }

    /// Reads `rect` of a picture: the inks it carries, or ones worked out from how it looks. Nil in a
    /// document without planes.
    init?(_ img: CIImage, rect: CGRect, space: DocColorSpace) {
        guard let profile = space.ink else { return nil }
        let p = img.ink(as: profile), w = max(1, Int(rect.width)), h = max(1, Int(rect.height))
        func numbers(_ i: CIImage) -> [Float] {
            var buf = [Float](repeating: 0, count: w * h * 4)
            CAImage.context.render(i, toBitmap: &buf, rowBytes: w * 16, bounds: CGRect(x: rect.minX, y: rect.minY, width: CGFloat(w), height: CGFloat(h)),
                                   format: .RGBAf, colorSpace: nil)
            return buf
        }
        let a = numbers(p.cmy), b = p.k === p.cmy ? nil : numbers(p.k)
        self.init(count: w * h, space: space)
        for i in 0..<(w * h) {
            let t = a[i * 4 + 3]
            guard t > 0 else { continue }
            var k: Float = 1
            if let b { k = b[i * 4] / max(b[i * 4 + 3], 1e-6) }
            self[i] = SIMD4(a[i * 4] / t, a[i * 4 + 1] / t, a[i * 4 + 2] / t, k)
        }
    }

    /// As stored planes, with `alpha`.
    func bitmap(_ w: Int, _ h: Int, alpha: [Float]) -> InkBitmap? {
        var b = InkBitmap.make(w, h, bits: 16, ink: { i, c in
            Int(((1 - max(0, min(1, px[i * 4 + c]))) * 65535).rounded())
        }, alpha: { Int((max(0, min(1, alpha[$0])) * 65535).rounded()) }, lab: space.isLab)
        b?.profile = space.ink
        return b
    }
}

extension CAImage {
    /// The numbers at a pixel-centre position, as `sample` reads the look.
    @inline(__always) func sampleInk(_ k: CAInk, _ x: Float, _ y: Float) -> SIMD4<Float> {
        let fx = max(0, min(Float(width - 1), x)), fy = max(0, min(Float(height - 1), y))
        let x0 = Int(fx), y0 = Int(fy), x1 = min(width - 1, x0 + 1), y1 = min(height - 1, y0 + 1)
        let tx = fx - Float(x0), ty = fy - Float(y0)
        let top = k[y0 * width + x0] * (1 - tx) + k[y0 * width + x1] * tx
        let bottom = k[y1 * width + x0] * (1 - tx) + k[y1 * width + x1] * tx
        return top * (1 - ty) + bottom * ty
    }

    /// Copies what `from` holds at a position into pixel `i`: its look, and its inks.
    @inline(__always) mutating func paste(_ i: Int, from: CAImage, _ x: Float, _ y: Float) {
        let s = from.sample(x, y)
        rgb[i * 3] = s.0; rgb[i * 3 + 1] = s.1; rgb[i * 3 + 2] = s.2
        if let k = from.ink { ink?[i] = from.sampleInk(k, x, y) }
    }

    /// The numbers of a part of the picture.
    func croppedInk(_ x0: Int, _ y0: Int, _ w: Int, _ h: Int) -> CAInk? {
        guard let ink else { return nil }
        var out = CAInk(count: w * h, space: ink.space)
        for y in 0..<h { for x in 0..<w { out[y * w + x] = ink[(y0 + y) * width + x0 + x] } }
        return out
    }

    /// The numbers at another size, as `resized` does the look.
    func resizedInk(_ w: Int, _ h: Int) -> CAInk? {
        guard let ink else { return nil }
        var out = CAInk(count: w * h, space: ink.space)
        let sx = Float(width) / Float(w), sy = Float(height) / Float(h)
        let box = sx > 1.0001 || sy > 1.0001
        for y in 0..<h {
            for x in 0..<w {
                guard box else {
                    out[y * w + x] = sampleInk(ink, (Float(x) + 0.5) * sx - 0.5, (Float(y) + 0.5) * sy - 0.5)
                    continue
                }
                var acc = SIMD4<Float>.zero, n: Float = 0
                let ya = Int(Float(y) * sy), yb = max(ya + 1, min(height, Int((Float(y + 1) * sy).rounded(.up))))
                let xa = Int(Float(x) * sx), xb = max(xa + 1, min(width, Int((Float(x + 1) * sx).rounded(.up))))
                for yy in ya..<yb { for xx in xa..<xb { acc += ink[yy * width + xx]; n += 1 } }
                out[y * w + x] = acc / n
            }
        }
        return out
    }

    /// Pixels a tool made anew (`new`, 0…1 each): their inks are worked out from how they look, through
    /// the profile, and mixed in by as much. Every other pixel's stay.
    mutating func inksFromLook(_ new: [Float]) {
        guard var k = ink, let p = k.space.ink else { return }
        var solid = self
        solid.ink = nil
        guard let cg = solid.cgImage(mask: [Float](repeating: 1, count: count), format: DocPixelFormat(space: k.space, bits: 16)),
              let made = CAInk(InkPicture(light: CIImage(cgImage: cg), profile: p).look, rect: CGRect(x: 0, y: 0, width: width, height: height), space: k.space) else { return }
        for i in 0..<count where new[i] > 0 {
            let m = min(new[i], 1)
            k[i] = m == 1 ? made[i] : k[i] * (1 - m) + made[i] * m
        }
        ink = k
    }
}

extension CGImage {
    /// For Core Image, with the inks it carries.
    func ciKeepingInk() -> CIImage {
        guard let k = carriedInk, let p = k.profile else { return CIImage(cgImage: self) }
        return k.picture(p).look
    }
}
