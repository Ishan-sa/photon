import CoreGraphics
import CoreImage
import Foundation

/// One generation: the part of the picture an engine is shown, and its answers put back.
///
/// It works in a "space" of pixels, top-left origin: the canvas (or the canvas made smaller, for a
/// very big area), or a layer's own content when more variations are made for a layer that was
/// moved, scaled or turned.
struct GenerativeWork: Sendable {
    /// What's shown to the engine, px of the space.
    let box: CGRect
    /// What a variation's bitmap covers, px of the space; inside `box`.
    let content: CGRect
    /// The picture in `box`, in the document's numbers.
    let full: CAImage
    /// What's to be made in `box`: the selection, and a little past it so its edge has pixels under it.
    let hole: [Bool]
    let format: DocPixelFormat

    /// The most pixels a generation is worked at. Engines answer at about one megapixel, so a
    /// bigger area gains nothing from more.
    static let mostPixels: CGFloat = 8_000_000

    /// The context for a selection inside `s`: about twice its size and at least half the engine's
    /// own, square where the picture allows, moved rather than cut at the picture's edges.
    static func box(around s: CGRect, in area: CGRect, engine: any InpaintEngine) -> CGRect {
        let side = max(max(s.width, s.height) * 2.2, CGFloat(engine.workingSize) / 2).rounded(.up)
        let w = min(side, area.width), h = min(side, area.height)
        let x = min(max((s.midX - w / 2).rounded(), area.minX), area.maxX - w), y = min(max((s.midY - h / 2).rounded(), area.minY), area.maxY - h)
        return CGRect(x: x, y: y, width: w, height: h).integral.intersection(area.integral)
    }

    /// - Parameters:
    ///   - picture, selection: in Core Image's coordinates of the space, which is `height` high.
    ///   - area: where there's picture to look at (px of the space).
    ///   - inside: keep the result in this rect (a layer's own content); nil = as big as the selection needs.
    init(picture: CIImage, selection: CIImage, height: CGFloat, bounds s: CGRect, area: CGRect, engine: any InpaintEngine,
         inside: CGRect? = nil, format: DocPixelFormat) throws {
        let b = Self.box(around: s, in: inside.map { area.union($0) } ?? area, engine: engine)
        guard b.width >= 1, b.height >= 1 else { throw GenerativeError.noSelection }
        let w = Int(b.width), h = Int(b.height), ci = CGRect(x: b.minX, y: height - b.maxY, width: b.width, height: b.height)
        let sel = CAMask.from(ciImage: selection.composited(over: CIImage(color: .black).cropped(to: ci)).cropped(to: ci), rect: ci)
        var hole = CAMask.dilate(sel.map { $0 > 0.02 }, width: w, height: h, radius: 3)
        if let r = inside {
            for y in 0..<h { for x in 0..<w where hole[y * w + x] && !r.contains(CGPoint(x: b.minX + CGFloat(x) + 0.5, y: b.minY + CGFloat(y) + 0.5)) { hole[y * w + x] = false } }
        }
        guard let hb = CAMask.bounds(hole.map { $0 ? 1 : 0 }, width: w, height: h) else { throw GenerativeError.noSelection }
        box = b
        content = inside ?? hb.insetBy(dx: -4, dy: -4).intersection(CGRect(x: 0, y: 0, width: w, height: h)).offsetBy(dx: b.minX, dy: b.minY)
        full = CAImage(ciImage: picture.composited(over: CIImage(color: .clear).cropped(to: ci)).cropped(to: ci), rect: ci, format: format)
        self.hole = hole
        self.format = format
    }

    // MARK: Running

    /// Up to `count` results, each a bitmap covering `content`.
    func run(_ engine: any InpaintEngine, prompt: String?, count: Int) async throws -> [CGImage] {
        try Task.checkCancellation()
        if let ca = engine as? ContentAwareEngine { return try matched(ca, count: count) }
        let k = CGFloat(engine.workingSize) / max(box.width, box.height), scale = engine.needsExactSize ? k : min(1, k)
        let w = max(1, Int((box.width * scale).rounded())), h = max(1, Int((box.height * scale).rounded()))
        let small = Self.covered(full.resized(w, h))
        let (mask, _) = PreciseInpaint.engineMask(hole, width: full.width, height: full.height, to: w, h)
        guard let shown = small.cgImage(mask: [Float](repeating: 1, count: small.count), format: format).flatMap(Self.sRGB), let mask else { throw InpaintError.badResult }
        let answers = try await GenerativeEngines.run(engine, image: shown, mask: mask, prompt: prompt, count: count)
        return try answers.map { a in
            try Task.checkCancellation()
            guard let r = Self.read(a, format) else { throw InpaintError.badResult }
            return try patch(settled(r))
        }
    }

    /// An engine's picture at full size, without the colour drift it brought along.
    ///
    /// Remove matches a fill to the pixels that touch the hole (`PreciseInpaint.rebase`), which is
    /// right for a wall that goes on and wrong for a red lamp on it: the lamp would be pulled towards
    /// the wall. Here the drift is what's different away from the hole, where nothing was asked to
    /// change. It's kept near its middle value, since services repaint a little there as well.
    func settled(_ result: CAImage) -> CAImage {
        let w = full.width, h = full.height, up = max(Float(w) / Float(max(1, result.width)), Float(h) / Float(max(1, result.height)))
        var back = result
        if let hb = CAMask.bounds(hole.map { $0 ? 1 : 0 }, width: w, height: h) {
            let sx = CGFloat(result.width) / CGFloat(w), sy = CGFloat(result.height) / CGFloat(h)
            back = PreciseInpaint.dequantize(result, region: CGRect(x: hb.minX * sx, y: hb.minY * sy, width: hb.width * sx, height: hb.height * sy).insetBy(dx: -4, dy: -4))
        }
        back = back.resized(w, h)
        // scaling mixes the hole's colours into the pixels beside it: those say nothing about drift
        let near = CAMask.dilate(hole, width: w, height: h, radius: max(3, 2 * up + 1.5))
        var diff = CAImage(width: w, height: h, rgb: [Float](repeating: 0, count: w * h * 3), alpha: [Float](repeating: 0, count: w * h))
        for i in 0..<(w * h) where !near[i] && full.alpha[i] > 0.98 {
            for c in 0..<3 { diff.rgb[i * 3 + c] = full.rgb[i * 3 + c] - back.rgb[i * 3 + c] }
            diff.alpha[i] = 1
        }
        let k = min(1, 128 / Float(max(w, h))), sw = max(1, Int(Float(w) * k)), sh = max(1, Int(Float(h) * k))
        var s = diff.resized(sw, sh)
        let known = s.alpha.map { $0 > 0.5 }, seen = (0..<(sw * sh)).filter { known[$0] }
        guard !seen.isEmpty else { return back }                       // nothing to compare with
        for c in 0..<3 {
            for i in seen { s.rgb[i * 3 + c] /= s.alpha[i] }
            let mid = max(-0.15, min(0.15, seen.map { s.rgb[$0 * 3 + c] }.sorted()[seen.count / 2]))
            for i in seen { s.rgb[i * 3 + c] = max(mid - 0.05, min(mid + 0.05, s.rgb[i * 3 + c])) }
        }
        s.rgb = CABlend.harmonic(s.rgb, unknown: known.map { !$0 }, known: known, width: sw, height: sh)
        s.alpha = [Float](repeating: 1, count: sw * sh)
        let fix = s.resized(w, h)
        var out = full
        for i in 0..<(w * h) where hole[i] { for c in 0..<3 { out.rgb[i * 3 + c] = back.rgb[i * 3 + c] + fix.rgb[i * 3 + c] } }
        return out
    }

    /// Content-Aware's variations: other starting points and patch sizes.
    private func matched(_ ca: ContentAwareEngine, count: Int) throws -> [CGImage] {
        let w = full.width, h = full.height
        let known = zip(hole, full.alpha).map { !$0 && $1 > 0.98 }
        guard known.contains(true) else { throw InpaintError.engine("The selection covers the whole picture: there's nothing to copy from.") }
        let k = min(1, CGFloat(ca.workingSize) / CGFloat(max(w, h))), sw = max(1, Int((CGFloat(w) * k).rounded())), sh = max(1, Int((CGFloat(h) * k).rounded()))
        let small = Self.covered(full.resized(sw, sh))
        let (_, holeSmall) = PreciseInpaint.engineMask(hole, width: w, height: h, to: sw, sh)
        let sample = k < 1 ? PreciseRemove.shrunk(known, w, h, to: sw, sh, except: holeSmall) : known
        return try (0..<min(max(1, count), GenerativeEngines.limit(ca))).map { i in
            try Task.checkCancellation()
            var o = ContentAwareSynth.Options()
            o.radius = ca.patchRadius + [0, 2, 1][i % 3]
            o.seed &+= UInt64(i) &* 0x9E37_79B9
            let s = ContentAwareSynth.fill(small, hole: holeSmall, sample: sample, options: o)
            return try patch(k < 1 ? PreciseInpaint.rebase(s, onto: full, hole: hole, dequantize: false) : s)
        }
    }

    /// The `content` part of a finished picture: solid where it was made, as see-through as the picture is elsewhere.
    private func patch(_ done: CAImage) throws -> CGImage {
        var p = done
        for i in 0..<p.count { p.alpha[i] = hole[i] ? 1 : full.alpha[i] }
        // `content` may reach past the context (a layer bigger than what's left of its mask)
        let r = content.offsetBy(dx: -box.minX, dy: -box.minY)
        let W = Int(content.width), H = Int(content.height)
        var out = CAImage(width: W, height: H, rgb: [Float](repeating: 0, count: W * H * 3), alpha: [Float](repeating: 0, count: W * H))
        let ox = Int(r.minX), oy = Int(r.minY)
        for y in max(0, -oy)..<max(max(0, -oy), min(H, p.height - oy)) {
            for x in max(0, -ox)..<max(max(0, -ox), min(W, p.width - ox)) {
                let s = (y + oy) * p.width + x + ox, d = y * W + x
                for c in 0..<3 { out.rgb[d * 3 + c] = p.rgb[s * 3 + c] }
                out.alpha[d] = p.alpha[s]
            }
        }
        guard let cg = out.cgImage(format: format) else { throw InpaintError.badResult }
        return cg
    }

    // MARK: Pictures

    /// The picture with nothing see-through: empty parts take the colours around them, smoothly, so an
    /// engine isn't shown black where the canvas grew. All empty: white.
    static func covered(_ img: CAImage) -> CAImage {
        guard img.alpha.contains(where: { $0 < 0.996 }) else { return img }
        let known = img.alpha.map { $0 > 0.98 }
        guard known.contains(true) else { return CAImage(width: img.width, height: img.height, color: (1, 1, 1)) }
        let k = min(1, 256 / Float(max(img.width, img.height)))
        let w = max(1, Int(Float(img.width) * k)), h = max(1, Int(Float(img.height) * k))
        // only solid pixels count in the small copy
        var solid = img
        for i in 0..<img.count where !known[i] { solid.rgb[i * 3] = 0; solid.rgb[i * 3 + 1] = 0; solid.rgb[i * 3 + 2] = 0; solid.alpha[i] = 0 }
        for i in 0..<img.count where known[i] { solid.alpha[i] = 1 }
        var s = solid.resized(w, h)
        var ok = [Bool](repeating: false, count: w * h)
        for i in 0..<(w * h) where s.alpha[i] > 0.05 { ok[i] = true; for c in 0..<3 { s.rgb[i * 3 + c] /= s.alpha[i] } }
        guard ok.contains(true) else { return CAImage(width: img.width, height: img.height, color: (1, 1, 1)) }
        s.rgb = CABlend.harmonic(s.rgb, unknown: ok.map { !$0 }, known: ok, width: w, height: h)
        s.alpha = [Float](repeating: 1, count: w * h)
        let under = s.resized(img.width, img.height)
        var out = img
        for i in 0..<img.count where img.alpha[i] < 0.996 {
            let a = img.alpha[i]
            for c in 0..<3 { out.rgb[i * 3 + c] = img.rgb[i * 3 + c] * a + under.rgb[i * 3 + c] * (1 - a) }
            out.alpha[i] = 1
        }
        return out
    }

    /// As engines take it: 8 bits, in sRGB's own colours (not the document's numbers called sRGB,
    /// which would show a ProPhoto picture pale and bring colours back too strong).
    static func sRGB(_ cg: CGImage) -> CGImage? {
        guard let c = CGContext(data: nil, width: cg.width, height: cg.height, bitsPerComponent: 8, bytesPerRow: 0, space: DocumentPixels.srgb,
                                bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return nil }
        c.draw(cg, in: CGRect(x: 0, y: 0, width: cg.width, height: cg.height))
        return c.makeImage()
    }

    /// An engine's picture in the document's numbers (grey in a Grayscale document).
    static func read(_ cg: CGImage, _ f: DocPixelFormat) -> CAImage? {
        guard f.wide else { return CAImage(cgImage: cg) }
        guard let own = DocumentPixels.cgImage(CIImage(cgImage: cg), f) else { return nil }
        let img = CIImage(cgImage: own)
        return CAImage(ciImage: img, rect: img.extent, format: f)
    }
}
