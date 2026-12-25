import CoreGraphics
import CoreImage
import Foundation

/// Fills at the picture's own precision. The built-in engine (patch synthesis) works on floats
/// directly. An AI engine (LaMa, a cloud service) only takes and gives 8-bit sRGB; its result is
/// re-based on the full-precision picture so the 8 bits don't show:
///
/// 1. Dequantized: the smoothest picture within half an 8-bit step of what came back, so smooth
///    areas inside the fill are smooth ramps again instead of 1/255 stairs (detail moves by at
///    most half a step).
/// 2. Matched to the full-precision surroundings: just outside the engine's hole the engine gave
///    back what it was sent (8-bit, clipped to 0…1, perhaps shifted in colour by a cloud model's
///    JPEG); the difference to the real pixels there is spread smoothly across the fill (a
///    membrane, Laplace's equation). The low-frequency colour and tone at the seam then come from
///    the full-precision picture: no step, no clipped colour, no drift.
public enum PreciseInpaint {
    // MARK: Extended sRGB numbers

    /// Linear → sRGB-encoded, mirrored for negative numbers and continued above 1 (extended sRGB).
    @inline(__always) public static func encode(_ v: Float) -> Float {
        let a = abs(v)
        let e = a <= 0.0031308 ? a * 12.92 : 1.055 * pow(a, 1 / 2.4) - 0.055
        return v < 0 ? -e : e
    }

    /// sRGB-encoded → linear (the inverse of `encode`).
    @inline(__always) public static func decode(_ v: Float) -> Float {
        let a = abs(v)
        let l = a <= 0.04045 ? a / 12.92 : pow((a + 0.055) / 1.055, 2.4)
        return v < 0 ? -l : l
    }

    static let linearSpace = CGColorSpace(name: CGColorSpace.extendedLinearSRGB)!

    /// `rect` (CI coordinates) of a Core Image picture in its linear working numbers, encoded with
    /// the sRGB curve (extended: nothing clips), unpremultiplied, rows top first.
    public static func linearPicture(_ img: CIImage, rect: CGRect) -> CAImage {
        let r = rect.integral
        let w = max(1, Int(r.width)), h = max(1, Int(r.height))
        var buf = [Float](repeating: 0, count: w * h * 4)
        CAImage.context.render(img, toBitmap: &buf, rowBytes: w * 16, bounds: CGRect(x: r.minX, y: r.minY, width: CGFloat(w), height: CGFloat(h)),
                               format: .RGBAf, colorSpace: linearSpace)
        var out = CAImage(width: w, height: h)
        for i in 0..<(w * h) {
            let a = min(max(buf[i * 4 + 3], 0), 1)
            out.alpha[i] = a
            guard a > 0 else { continue }
            for c in 0..<3 { out.rgb[i * 3 + c] = encode(buf[i * 4 + c] / a) }
        }
        return out
    }

    /// An extended-sRGB-encoded picture (as `linearPicture` reads) as a premultiplied 32-bit float
    /// CGImage in linear extended sRGB, alpha from `alpha`. Nothing clips.
    public static func linearCGImage(_ img: CAImage, alpha: [Float]) -> CGImage? {
        let n = img.count
        var buf = [Float](repeating: 0, count: n * 4)
        for i in 0..<n {
            let a = max(0, min(1, alpha[i]))
            buf[i * 4 + 3] = a
            guard a > 0 else { continue }
            for c in 0..<3 { buf[i * 4 + c] = decode(img.rgb[i * 3 + c]) * a }
        }
        let data = buf.withUnsafeBufferPointer { Data(buffer: $0) }
        guard let provider = CGDataProvider(data: data as CFData) else { return nil }
        return CGImage(width: img.width, height: img.height, bitsPerComponent: 32, bitsPerPixel: 128, bytesPerRow: img.width * 16,
                       space: linearSpace,
                       bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.floatComponents.rawValue
                                                    | CGBitmapInfo.byteOrder32Little.rawValue),
                       provider: provider, decode: nil, shouldInterpolate: true, intent: .defaultIntent)
    }

    // MARK: Re-basing an 8-bit result

    /// The smoothest picture within half a `step` of `img` (an 8-bit result read as floats) over
    /// `region` (px, top-left; nil = all of it): repeated blurs, coarse to fine, each held to the
    /// quantization bin. Ramps that came back as stairs become ramps; edges and texture move by
    /// at most half a step.
    public static func dequantize(_ img: CAImage, step: Float = 1 / 255, region: CGRect? = nil) -> CAImage {
        let full = CGRect(x: 0, y: 0, width: img.width, height: img.height)
        let r = (region ?? full).integral.intersection(full)
        guard !r.isNull, r.width >= 2, r.height >= 2 else { return img }
        let x0 = Int(r.minX), y0 = Int(r.minY), w = Int(r.width), h = Int(r.height)
        let n = w * h
        let half = step / 2
        var out = img
        let radii = [32, 16, 8, 4, 2, 1].filter { $0 < max(w, h) / 2 }
        for c in 0..<3 {
            var q = [Float](repeating: 0, count: n)
            for y in 0..<h { for x in 0..<w { q[y * w + x] = img.rgb[((y0 + y) * img.width + x0 + x) * 3 + c] } }
            var v = q
            for rad in radii {
                v = CAMask.blur(v, width: w, height: h, radius: rad, passes: 2)
                for i in 0..<n { v[i] = min(max(v[i], q[i] - half), q[i] + half) }
            }
            for y in 0..<h { for x in 0..<w { out.rgb[((y0 + y) * img.width + x0 + x) * 3 + c] = v[y * w + x] } }
        }
        return out
    }

    /// `result` (an engine's picture of the same area, any size) put into `original`'s `hole`
    /// (`original`-sized), dequantized first when it came back as 8 bits, then matched to the
    /// full-precision pixels around the hole (see the type's notes). The hole is taken as far as
    /// the engine's own (smaller) mask and the scaling back reach past it; outside that the
    /// original comes back unchanged.
    public static func rebase(_ result: CAImage, onto original: CAImage, hole holeIn: [Bool], dequantize deq: Bool) -> CAImage {
        let w = original.width, h = original.height
        // at the engine's size, its mask grows the hole by up to a pixel and scaling back spreads
        // it by another: those full-size pixels are the engine's too, not the original's
        let up = max(CGFloat(w) / CGFloat(max(1, result.width)), CGFloat(h) / CGFloat(max(1, result.height)))
        let hole = up > 1.01 ? CAMask.dilate(holeIn, width: w, height: h, radius: Float(2 * up + 1.5)) : holeIn
        guard let hb = CAMask.bounds(hole.map { $0 ? 1 : 0 }, width: w, height: h) else { return original }
        var r = result
        if deq {
            // only around the hole (in the result's own pixels)
            let sx = CGFloat(result.width) / CGFloat(w), sy = CGFloat(result.height) / CGFloat(h)
            let area = CGRect(x: hb.minX * sx, y: hb.minY * sy, width: hb.width * sx, height: hb.height * sy).insetBy(dx: -4, dy: -4)
            r = dequantize(result, region: area)
        }
        let back = r.resized(w, h)
        // work in the hole's box and a margin (the ring the correction is measured on)
        let box = hb.insetBy(dx: -4, dy: -4).intersection(CGRect(x: 0, y: 0, width: w, height: h))
        let bx = Int(box.minX), by = Int(box.minY), bw = Int(box.width), bh = Int(box.height)
        var sub = [Bool](repeating: false, count: bw * bh)
        for y in 0..<bh { for x in 0..<bw { sub[y * bw + x] = hole[(by + y) * w + bx + x] } }
        let ring = CAMask.dilate(sub, width: bw, height: bh, radius: 2).enumerated().map { $0.element && !sub[$0.offset] }
        var out = original
        guard ring.contains(true) else {
            for i in 0..<(w * h) where hole[i] { for c in 0..<3 { out.rgb[i * 3 + c] = back.rgb[i * 3 + c] } }
            if let k = back.ink { for i in 0..<(w * h) where hole[i] { out.ink?[i] = k[i] } } else if out.ink != nil { out.inksFromLook(hole.map { $0 ? 1 : 0 }) }
            return out
        }
        var diff = [Float](repeating: 0, count: bw * bh * 3)
        for y in 0..<bh { for x in 0..<bw where ring[y * bw + x] {
            let i = (by + y) * w + bx + x
            // (bounded: precision, clipping and colour drift, not a different picture)
            for c in 0..<3 { diff[(y * bw + x) * 3 + c] = max(-0.5, min(0.5, original.rgb[i * 3 + c] - back.rgb[i * 3 + c])) }
        } }
        let corr = CABlend.harmonic(diff, unknown: sub, known: ring, width: bw, height: bh)
        for y in 0..<bh { for x in 0..<bw where sub[y * bw + x] {
            let i = (by + y) * w + bx + x
            for c in 0..<3 { out.rgb[i * 3 + c] = back.rgb[i * 3 + c] + corr[(y * bw + x) * 3 + c] }
        } }
        // a CMYK or Lab document's numbers: matched the same way when the result has them, else new
        // pixels, worked out from their look; outside the hole they are the original's
        guard let own = original.ink else { return out }
        guard let made = back.ink else { out.inksFromLook(hole.map { $0 ? 1 : 0 }); return out }
        var d = [Float](repeating: 0, count: bw * bh * 4)
        for y in 0..<bh { for x in 0..<bw where ring[y * bw + x] {
            let v = own[(by + y) * w + bx + x] - made[(by + y) * w + bx + x]
            for c in 0..<4 { d[(y * bw + x) * 4 + c] = max(-0.5, min(0.5, v[c])) }
        } }
        let k = CABlend.harmonic(d, unknown: sub, known: ring, width: bw, height: bh, channels: 4)
        for y in 0..<bh { for x in 0..<bw where sub[y * bw + x] {
            let i = (by + y) * w + bx + x, j = (y * bw + x) * 4
            out.ink![i] = made[i] + SIMD4(k[j], k[j + 1], k[j + 2], k[j + 3])
        } }
        return out
    }

    /// A work picture's numbers as the 8-bit RGBA picture an engine takes (clipped to 0…1, tagged
    /// sRGB: the engine sees the numbers as they are, and gives them back the same way).
    static func engineInput(_ img: CAImage) -> CGImage? {
        img.cgImage(mask: [Float](repeating: 1, count: img.count))
    }

    /// The engine's mask for `hole` at `w`×`h`: white wherever any of a pixel's area is hole.
    static func engineMask(_ hole: [Bool], width: Int, height: Int, to w: Int, _ h: Int) -> (CGImage?, [Bool]) {
        let m = CAImage(width: width, height: height, rgb: hole.flatMap { $0 ? [Float(1), 1, 1] : [Float(0), 0, 0] }).resized(w, h)
        let hard: [Float] = (0..<(w * h)).map { m.rgb[$0 * 3] > 0.01 ? 1 : 0 }
        return (CAMask.cgImage(hard, width: w, height: h), hard.map { $0 > 0.5 })
    }
}

// MARK: - Remove at full precision

/// Remove (`Remover.fill`) for a wide document or a photo's linear pipeline.
enum PreciseRemove {
    /// A yes/no picture at another size: yes only where nothing under it was no.
    static func shrunk(_ m: [Bool], _ w: Int, _ h: Int, to W: Int, _ H: Int, except hole: [Bool]) -> [Bool] {
        var out = hole.map { !$0 }
        for y in 0..<h { for x in 0..<w where !m[y * w + x] { out[min(H - 1, y * H / h) * W + min(W - 1, x * W / w)] = false } }
        return out.contains(true) ? out : hole.map { !$0 }
    }

    static func fill(engine: InpaintEngine, composite: CIImage, selection selImage: CIImage, feather: CIImage, prompt: String?,
                     geometry g: Remover.Geometry, avoid: CIImage? = nil, precision: RemovePrecision) async throws -> CGImage {
        let bw = Int(g.box.width), bh = Int(g.box.height)
        let rect = CGRect(x: 0, y: 0, width: bw, height: bh)
        let crop = g.crop(composite)
        let full: CAImage
        if case .document(let f) = precision {
            full = CAImage(ciImage: crop, rect: rect, format: f)
        } else {
            full = PreciseInpaint.linearPicture(crop, rect: rect)
        }
        // the engine's hole at full size: the hard selection grown as far as the feather reaches
        let sel = CAMask.from(ciImage: g.crop(selImage), rect: rect)
        let hole = CAMask.dilate(sel.map { $0 > 0.02 }, width: bw, height: bh, radius: Float(max(3, g.reach) / g.k))
        guard hole.contains(true) else { throw InpaintError.emptySelection }
        guard hole.contains(false) else { throw InpaintError.engine("The selection covers the whole area: there's nothing to copy from.") }
        let alpha = CAMask.from(ciImage: feather, rect: rect)

        // what may be copied: everything that stays, but not what's to be avoided (as long as that leaves something)
        let sample: [Bool] = {
            let open = hole.map { !$0 }
            guard let avoid else { return open }
            let no = CAMask.from(ciImage: g.crop(avoid), rect: rect), rest = zip(open, no).map { $0 && $1 < 0.02 }
            return rest.reduce(0) { $0 + ($1 ? 1 : 0) } > bw * bh / 10 ? rest : open
        }()
        let filled: CAImage
        if let ca = engine as? ContentAwareEngine {
            // the built-in engine works on the floats (at its own size when the area is bigger)
            var o = ContentAwareSynth.Options()
            o.radius = ca.patchRadius
            if g.outW == bw && g.outH == bh {
                filled = ContentAwareSynth.fill(full, hole: hole, sample: sample, options: o)
            } else {
                let small = full.resized(g.outW, g.outH)
                let (_, holeSmall) = PreciseInpaint.engineMask(hole, width: bw, height: bh, to: g.outW, g.outH)
                let s = ContentAwareSynth.fill(small, hole: holeSmall, sample: avoid == nil ? holeSmall.map { !$0 } : Self.shrunk(sample, bw, bh, to: g.outW, g.outH, except: holeSmall), options: o)
                filled = PreciseInpaint.rebase(s, onto: full, hole: hole, dequantize: false)
            }
        } else {
            // an AI engine: 8-bit sRGB in and out, re-based on the full-precision picture
            let small = full.resized(g.outW, g.outH)
            let (cgMask, _) = PreciseInpaint.engineMask(hole, width: bw, height: bh, to: g.outW, g.outH)
            guard let cgImage = PreciseInpaint.engineInput(small), let cgMask else { throw InpaintError.badResult }
            let result = try await engine.inpaint(image: cgImage, mask: cgMask, prompt: prompt)
            filled = PreciseInpaint.rebase(CAImage(cgImage: result), onto: full, hole: hole, dequantize: true)
        }
        let patch: CGImage?
        if case .document(let f) = precision { patch = filled.cgImage(mask: alpha, format: f) }
        else { patch = PreciseInpaint.linearCGImage(filled, alpha: alpha) }
        guard let patch else { throw InpaintError.badResult }
        return patch
    }
}
