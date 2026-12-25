import CoreGraphics
import CoreImage
import Foundation

// The tools that work on the pixels already there: Blur, Sharpen, Smudge (Photoshop's focus
// group) and the Mixer Brush. Each stroke is worked out on a patch of the picture around it (the
// layer's own pixels, or the composite with Sample All Layers) and kept as a History-Brush-style
// stroke whose dabs paint that worked-out patch back (`PaintStroke.sourceAssetID` + `sourceRect`),
// so it's one item in the paint layer, undoable, and nothing else in the document is touched.
// The app's tool is Photoshop/Paint/PixelBrushTools.swift.

/// Premultiplied RGBA floats, 0…1, rows top first: the compositor's numbers (gamma-encoded sRGB).
/// In a wide document (16 bits or a profile wider than sRGB, DocumentPixels.swift) they can go
/// outside 0…1 and the patch comes back as a half-float image.
public struct PixelPatch: Equatable, Sendable {
    public let width: Int
    public let height: Int
    public var px: [Float]
    /// Made from (and made back into) a half-float working image.
    public var wide = false
    /// A CMYK document's numbers for the same pixels, C, M and Y then K (`px` is how they look); else empty.
    public var inks: [PixelPatch] = []

    public init(width: Int, height: Int, px: [Float]) {
        precondition(px.count == width * height * 4)
        self.width = width; self.height = height; self.px = px
    }

    public init(width: Int, height: Int, color: RGB, alpha: Float = 1) {
        self.width = width; self.height = height
        px = [Float](repeating: 0, count: width * height * 4)
        for i in 0..<(width * height) {
            px[i * 4] = Float(color.r) * alpha; px[i * 4 + 1] = Float(color.g) * alpha; px[i * 4 + 2] = Float(color.b) * alpha
            px[i * 4 + 3] = alpha
        }
        if let ink = color.ink { inks = InkPlane.allCases.map { PixelPatch(width: width, height: height, color: $0.numbers(ink), alpha: alpha) } }
    }

    /// A plane's numbers: its own, or worked out from how the pixels look.
    func plane(_ p: InkPlane, _ profile: InkProfile) -> PixelPatch {
        if inks.count == 2 { return inks[p == .cmy ? 0 : 1] }
        var out = self
        for i in stride(from: 0, to: px.count, by: 4) where px[i + 3] > 0 {
            let a = Double(px[i + 3]), n = p.numbers(profile.separate(RGB(Double(px[i]) / a, Double(px[i + 1]) / a, Double(px[i + 2]) / a)))
            out.px[i] = Float(n.r * a); out.px[i + 1] = Float(n.g * a); out.px[i + 2] = Float(n.b * a)
        }
        return out
    }

    /// The image's pixels (the compositor's numbers), drawn at its size. A half-float image
    /// (a wide document's) gives a wide patch.
    public init?(cgImage img: CGImage) {
        let w = img.width, h = img.height, wide = PixelBrush.isWide(img)
        guard let ctx = LayerRaster.rgbaContext(w, h, wide: wide) else { return nil }
        ctx.draw(img, in: CGRect(x: 0, y: 0, width: w, height: h))
        self.init(width: w, height: h, px: DocumentPixels.floats(ctx))
        self.wide = wide
        if let i = img.carriedInk { inks = InkPlane.allCases.compactMap { PixelPatch(cgImage: i[$0]) } }
    }

    public func cgImage() -> CGImage? { cgImage(CGRect(x: 0, y: 0, width: width, height: height)) }

    /// The pixels in `r` (patch px, top-left origin) as an image (8-bit, or half-float when wide).
    public func cgImage(_ r: CGRect) -> CGImage? {
        let rr = r.integral.intersection(CGRect(x: 0, y: 0, width: width, height: height))
        guard !rr.isEmpty, let ctx = LayerRaster.rgbaContext(Int(rr.width), Int(rr.height), wide: wide) else { return nil }
        let w = Int(rr.width), h = Int(rr.height), x0 = Int(rr.minX), y0 = Int(rr.minY)
        if w == width, h == height { DocumentPixels.store(px, into: ctx); return ctx.makeImage() }
        var part: [Float] = []
        part.reserveCapacity(w * h * 4)
        for y in y0..<(y0 + h) { part += px[((y * width + x0) * 4)..<((y * width + x0 + w) * 4)] }
        DocumentPixels.store(part, into: ctx)
        return ctx.makeImage()
    }

    @inline(__always) func index(_ x: Int, _ y: Int) -> Int { (y * width + x) * 4 }
}

public enum PixelBrush {
    /// A dab's strength at `d` (distance / radius): full out to `hardness`, fading to nothing at
    /// the edge, as Photon's soft brushes.
    @inline(__always) public static func falloff(_ d: Float, hardness: Float) -> Float {
        if d >= 1 { return 0 }
        if d <= hardness { return 1 }
        return (1 - d) / max(1 - hardness, 1e-4)
    }

    /// Dab centres along a polyline, `spacing` apart (the first point is a dab).
    public static func dabs(_ points: [CGPoint], spacing: CGFloat) -> [CGPoint] {
        var d = PaintRaster.Dabber(spacing: spacing)
        return points.flatMap { d.add($0).map(\.0) }
    }

    /// The canvas rect a stroke can change: its points' bounds padded by the radius (and `margin`).
    public static func box(_ points: [CGPoint], radius: CGFloat, margin: CGFloat = 0, within bounds: CGRect) -> CGRect {
        guard let x0 = points.map(\.x).min(), let x1 = points.map(\.x).max(),
              let y0 = points.map(\.y).min(), let y1 = points.map(\.y).max() else { return .null }
        let r = radius + margin + 2
        return CGRect(x: x0 - r, y: y0 - r, width: x1 - x0 + 2 * r, height: y1 - y0 + 2 * r).integral.intersection(bounds)
    }

    // MARK: Blur / Sharpen

    public enum Focus: String, Sendable { case blur, sharpen }

    /// Canvas px a Blur stroke softens by at `strength` (1…100): Photoshop's tool builds up gently.
    public static func blurRadius(strength: Double) -> Double { 0.4 + 3.6 * min(max(strength, 0), 100) / 100 }

    /// Room a focus filter needs around the box (its reach), canvas px.
    public static func focusMargin(strength: Double) -> CGFloat { CGFloat(ceil(blurRadius(strength: strength) * 3)) + 4 }

    /// `img` blurred or sharpened (same size). `scale` is image px per canvas px (previews are
    /// smaller). Protect Detail sharpens gently, on the luminance, to keep pixelation down;
    /// without it the sharpening is stronger and on every channel.
    public static func focus(_ img: CGImage, _ kind: Focus, strength: Double, protectDetail: Bool, scale: Double = 1) -> CGImage? {
        let extent = CGRect(x: 0, y: 0, width: img.width, height: img.height)
        let src = CIImage(cgImage: img, options: [.colorSpace: NSNull()])
        let s = min(max(strength, 0), 100) / 100
        let out: CIImage
        switch kind {
        case .blur:
            out = src.clampedToExtent().applyingGaussianBlur(sigma: blurRadius(strength: strength) * scale).cropped(to: extent)
        case .sharpen:
            if protectDetail {
                out = src.applyingFilter("CISharpenLuminance", parameters: ["inputSharpness": 0.2 + 1.6 * s,
                                                                         "inputRadius": max(0.5, 1.5 * scale)])
            } else {
                out = src.clampedToExtent().applyingFilter("CIUnsharpMask", parameters: ["inputRadius": max(0.5, 1.2 * scale),
                                                                                        "inputIntensity": 0.4 + 2.6 * s]).cropped(to: extent)
            }
        }
        if isWide(img) {
            return context.createCGImage(out.cropped(to: extent), from: extent, format: .RGBAh, colorSpace: DocumentPixels.extendedSRGB)
        }
        return context.createCGImage(out.cropped(to: extent), from: extent, format: .RGBA8, colorSpace: nil)
    }

    /// A half-float working image (a wide document's, DocumentPixels.swift) rather than an 8-bit one.
    public static func isWide(_ img: CGImage) -> Bool { img.bitmapInfo.contains(.floatComponents) }

    nonisolated(unsafe) static let context = CIContext(options: [.cacheIntermediates: false, .workingColorSpace: NSNull(), .outputColorSpace: NSNull()])

    // MARK: Modes

    /// The brush Modes Blur, Sharpen and Smudge offer (Photoshop's list for them).
    public static let modes: [BlendMode] = [.normal, .darken, .lighten, .hue, .saturation, .color, .luminosity]

    /// `result` laid over `base` in `mode` (the tool's Mode baked into what the stroke paints back).
    public static func apply(_ mode: BlendMode, result: CGImage, over base: CGImage) -> CGImage? {
        guard mode != .normal else { return result }
        let w = base.width, h = base.height
        guard let ctx = LayerRaster.rgbaContext(w, h, wide: isWide(base)) else { return nil }
        let r = CGRect(x: 0, y: 0, width: w, height: h)
        ctx.draw(base, in: r)
        let cg: CGBlendMode = switch mode {
        case .darken: .darken
        case .lighten: .lighten
        case .hue: .hue
        case .saturation: .saturation
        case .color: .color
        case .luminosity: .luminosity
        default: .normal
        }
        ctx.setBlendMode(cg)
        ctx.draw(result, in: r)
        // keep the base's transparency: a mode changes colours, not coverage
        ctx.setBlendMode(.destinationIn)
        ctx.draw(base, in: r)
        return ctx.makeImage()
    }

    // MARK: Smudge

    /// Smudge: the brush picks up what's under it at the start (or the foreground colour with
    /// Finger Painting) and drags it along; `strength` 0…1 is how far it carries (1: all the way).
    /// `dabs` and `radius` in patch px.
    public static func smudge(_ p: inout PixelPatch, dabs: [CGPoint], radius: CGFloat, hardness: Double, strength: Double,
                              finger: RGB?) {
        var f = Finger(radius: radius, hardness: hardness, strength: strength, color: finger)
        f.smudge(&p, dabs: dabs)
    }

    /// How strong a dab is at each pixel of a brush of `radius`, brush-local rows of `side`.
    static func weights(radius: CGFloat, hardness: Double) -> [Float] {
        let r = max(1, Int(ceil(radius))), side = 2 * r + 1, h = Float(min(max(hardness / 100, 0), 1))
        var out = [Float](repeating: 0, count: side * side)
        out.withUnsafeMutableBufferPointer { o in
            for j in 0..<side {
                for i in 0..<side { o[j * side + i] = falloff((Float((i - r) * (i - r) + (j - r) * (j - r))).squareRoot() / Float(radius), hardness: h) }
            }
        }
        return out
    }

    /// The Smudge tool's finger: what it carries lasts from one call to the next, so a stroke
    /// shown as it's drawn is the one worked out in the end.
    public struct Finger: Sendable {
        let r: Int, side: Int, strength: Float, color: RGB?
        var weights: [Float]
        /// What it carries, brush-local; nil until it touches down.
        private var load: [SIMD4<Float>]?

        /// `radius` in patch px, `strength` 0…1; with `color` it starts out dipped in it.
        public init(radius: CGFloat, hardness: Double, strength: Double, color: RGB?) {
            r = max(1, Int(ceil(radius))); side = 2 * r + 1
            self.strength = Float(min(max(strength, 0), 1)); self.color = color
            weights = PixelBrush.weights(radius: radius, hardness: hardness)
        }

        /// For a brush with settings, whose dabs are `r` px round their middles (TipWalker).
        public init(r: Int, strength: Double, color: RGB?) {
            self.r = r; side = 2 * r + 1
            self.strength = Float(min(max(strength, 0), 1)); self.color = color
            weights = []
        }

        public mutating func smudge(_ p: inout PixelPatch, dabs: [TipDab]) {
            for d in dabs {
                weights = d.weights
                now = strength * d.strength
                smudge(&p, dabs: [d.centre])
            }
            now = nil
        }
        /// The strength of the dab at hand.
        private var now: Float?

        public mutating func smudge(_ p: inout PixelPatch, dabs: [CGPoint]) {
            guard let first = dabs.first else { return }
            let W = p.width, H = p.height, r = r, side = side, s = now ?? strength
            var rest = dabs[...]
            var b = load ?? []
            load = nil                                          // changed in place, not copied
            if b.isEmpty {
                b = [SIMD4<Float>](repeating: color.map { SIMD4(Float($0.r), Float($0.g), Float($0.b), 1) } ?? .zero, count: side * side)
                if color == nil {
                    // it picks up what's under it
                    let cx = Int(first.x.rounded()), cy = Int(first.y.rounded())
                    p.px.withUnsafeBufferPointer { px in
                        for j in 0..<side {
                            for i in 0..<side {
                                let q = (min(max(cy + j - r, 0), H - 1) * W + min(max(cx + i - r, 0), W - 1)) * 4
                                b[j * side + i] = SIMD4(px[q], px[q + 1], px[q + 2], px[q + 3])
                            }
                        }
                    }
                    rest = rest.dropFirst()
                }
            }
            p.px.withUnsafeMutableBytes { raw in
                let px = raw.bindMemory(to: SIMD4<Float>.self)
                b.withUnsafeMutableBufferPointer { b in
                    weights.withUnsafeBufferPointer { ws in
                        for c in rest {
                            let cx = Int(c.x.rounded()) - r, cy = Int(c.y.rounded()) - r
                            let i0 = max(0, -cx), i1 = min(side, W - cx)
                            guard i0 < i1 else { continue }
                            for j in max(0, -cy)..<max(max(0, -cy), min(side, H - cy)) {
                                let row = (cy + j) * W + cx, br = j * side
                                for i in i0..<i1 {
                                    let w = ws[br + i]
                                    guard w > 0 else { continue }
                                    let old = px[row + i], cv = old + (b[br + i] - old) * (w * s)
                                    px[row + i] = cv
                                    b[br + i] += (cv - b[br + i]) * (w * (1 - s))
                                }
                            }
                        }
                    }
                }
            }
            load = b
        }
    }

    // MARK: Mixer Brush

    /// The Mixer Brush's settings, 0…1 (Photoshop's percentages).
    public struct Mixer: Equatable, Sendable {
        /// How much paint the brush picks up from the canvas (0: dry, it only lays down its own).
        public var wet: Double = 0.5
        /// How much paint the reservoir holds: low loads dry out sooner along a stroke.
        public var load: Double = 0.5
        /// Canvas paint to reservoir paint in what's laid down (0: all reservoir).
        public var mix: Double = 0.5
        /// How fast paint goes on.
        public var flow: Double = 1
        public init(wet: Double = 0.5, load: Double = 0.5, mix: Double = 0.5, flow: Double = 1) {
            self.wet = wet; self.load = load; self.mix = mix; self.flow = flow
        }
    }

    /// What's in the Mixer Brush: the reservoir (a colour, or a patch of the canvas ⌥-clicked into
    /// it), how much of it is left, and the canvas paint it has picked up (nil: clean).
    public struct MixerBrushLoad: Equatable, Sendable {
        /// Brush-local paint, `side`×`side` (premultiplied), or nil: empty.
        public var reservoir: PixelPatch?
        /// 0…1 of the reservoir left.
        public var amount: Double = 1
        /// The colour of the canvas paint on the bristles (brush-local), or nil: clean.
        public var pickup: PixelPatch?
        /// How much canvas paint each bristle holds, 0…1 (brush-local, `pickup`'s size; nil: full).
        public var pickupQuantity: [Float]?
        public init(reservoir: PixelPatch? = nil, amount: Double = 1, pickup: PixelPatch? = nil, pickupQuantity: [Float]? = nil) {
            self.reservoir = reservoir; self.amount = amount; self.pickup = pickup; self.pickupQuantity = pickupQuantity
        }

        /// A brush loaded with one colour.
        public static func color(_ c: RGB) -> MixerBrushLoad { MixerBrushLoad(reservoir: PixelPatch(width: 1, height: 1, color: c)) }
        public var isClean: Bool { reservoir == nil && pickup == nil }
    }

    /// The patch under a brush of `radius` at `c` (⌥-click: load the brush from the canvas), or its
    /// average colour (Load Solid Colors Only).
    public static func sample(_ p: PixelPatch, at c: CGPoint, radius: CGFloat, solid: Bool) -> PixelPatch {
        if p.inks.count == 2 {
            var look = p; look.inks = []
            var out = sample(look, at: c, radius: radius, solid: solid)
            out.inks = p.inks.map { sample($0, at: c, radius: radius, solid: solid) }
            return out
        }
        let r = max(1, Int(ceil(radius))), side = 2 * r + 1
        var out = [Float](repeating: 0, count: side * side * 4)
        var sum = [Float](repeating: 0, count: 4)
        let cx = Int(c.x.rounded()), cy = Int(c.y.rounded())
        for j in 0..<side {
            for i in 0..<side {
                let x = min(max(cx + i - r, 0), p.width - 1), y = min(max(cy + j - r, 0), p.height - 1)
                let q = p.index(x, y), d = (j * side + i) * 4
                for k in 0..<4 { out[d + k] = p.px[q + k]; sum[k] += p.px[q + k] }
            }
        }
        if solid {
            let n = Float(side * side), a = sum[3] / n
            guard a > 0 else { return PixelPatch(width: 1, height: 1, px: [0, 0, 0, 0]) }
            return PixelPatch(width: 1, height: 1, px: [sum[0] / n, sum[1] / n, sum[2] / n, a])
        }
        return PixelPatch(width: side, height: side, px: out)
    }

    /// A brush-local patch read at offset (i, j) of a `side`-wide brush (nearest, any size).
    @inline(__always) static func read(_ p: PixelPatch, _ i: Int, _ j: Int, side: Int, _ k: Int) -> Float {
        if p.width == 1 { return p.px[k] }
        let x = min(p.width - 1, i * p.width / side), y = min(p.height - 1, j * p.height / side)
        return p.px[(y * p.width + x) * 4 + k]
    }

    /// How far a full reservoir goes at `load` (0…1), in patch px, for a brush of `radius`:
    /// Load 100% never runs out; low loads dry out within a few brush widths.
    public static func reach(load: Double, radius: CGFloat) -> Double {
        load >= 0.999 ? .infinity : Double(2 * radius) * (1 + 40 * min(max(load, 0), 1))
    }

    /// Paints a Mixer Brush stroke into `p`, Photoshop's two reservoirs:
    /// - the reservoir (Load): the loaded paint (a colour, or a patch ⌥-clicked from the canvas). It
    ///   drains as paint goes on, faster at low Load and high Flow; a dry brush fades out with it.
    /// - the pickup (the bristles): canvas paint taken up under each dab. Wet sets how much they
    ///   hold (a moist brush only a little, a very wet one a full load), and they turn it over at a
    ///   steady rate as they lay paint down and take up more, so wetter brushes drag the canvas's
    ///   colours into longer, stronger streaks. It stays on the brush across strokes until cleaned.
    /// Each dab lays down reservoir and bristle paint, the bristles' share being Mix × how much they
    /// hold (Mix 0: all reservoir; Wet 0 picks nothing up, so Mix does nothing), at Flow; a wet brush
    /// lays its pigment thinner, blending more with the canvas. `spacing` patch px between dabs (it
    /// sets how fast the reservoir drains). Plain arithmetic on the patch's floats, so it's the same
    /// at 8 and 16 bits (and keeps a wide document's numbers outside 0…1).
    public static func mix(_ p: inout PixelPatch, dabs: [CGPoint], radius: CGFloat, hardness: Double, settings m: Mixer,
                           brush: inout MixerBrushLoad, spacing: CGFloat) {
        mix(&p, dabs: dabs, r: max(1, Int(ceil(radius))), radius: radius, weights: weights(radius: radius, hardness: hardness), each: nil,
            settings: m, brush: &brush, spacing: spacing)
    }

    /// The same with the dabs of a brush with settings, `r` px round their middles.
    public static func mix(_ p: inout PixelPatch, dabs: [TipDab], r: Int, radius: CGFloat, settings m: Mixer, brush: inout MixerBrushLoad, spacing: CGFloat) {
        mix(&p, dabs: dabs.map(\.centre), r: r, radius: radius, weights: [], each: dabs, settings: m, brush: &brush, spacing: spacing)
    }

    private static func mix(_ p: inout PixelPatch, dabs: [CGPoint], r: Int, radius: CGFloat, weights: [Float], each: [TipDab]?, settings m: Mixer,
                            brush: inout MixerBrushLoad, spacing: CGFloat) {
        guard !dabs.isEmpty else { return }
        let side = 2 * r + 1
        let wet0 = Float(min(max(m.wet, 0), 1)), mix0 = Float(min(max(m.mix, 0), 1)), flow0 = Float(min(max(m.flow, 0), 1))
        let reservoir = brush.reservoir
        // the bristles: the colour of the canvas paint they carry and how much, brush-local at this size
        var pick = [SIMD4<Float>](repeating: .zero, count: side * side)
        var held = [Float](repeating: 0, count: side * side)
        if let old = brush.pickup {
            for j in 0..<side {
                for i in 0..<side {
                    for k in 0..<4 { pick[j * side + i][k] = read(old, i, j, side: side, k) }
                    if let q = brush.pickupQuantity, q.count == old.width * old.height {
                        let x = min(old.width - 1, i * old.width / side), y = min(old.height - 1, j * old.height / side)
                        held[j * side + i] = q[y * old.width + x]
                    } else { held[j * side + i] = 1 }
                }
            }
        }
        let reach = Self.reach(load: m.load, radius: radius)
        let shed: Float = 0.35                          // bristle paint laid down per dab
        var amount = Float(brush.amount)
        let W = p.width, H = p.height
        // the loaded paint at this brush size
        var paint = [SIMD4<Float>](repeating: .zero, count: reservoir == nil ? 0 : side * side)
        if let reservoir {
            for j in 0..<side { for i in 0..<side { for k in 0..<4 { paint[j * side + i][k] = read(reservoir, i, j, side: side, k) } } }
        }
        for (n, c) in dabs.enumerated() {
            let own = each?[n], ws = own?.weights ?? weights
            let wet = wet0 * (own?.wet ?? 1), mixK = mix0 * (own?.mix ?? 1), flow = flow0 * (own?.flow ?? 1) * (own?.strength ?? 1)
            let absorb = wet * 0.5                      // canvas paint taken up per dab
            let thin = 1 - 0.5 * wet                    // a wet brush lays pigment thinner
            let cx = Int(c.x.rounded()) - r, cy = Int(c.y.rounded()) - r
            let res: Float = reservoir != nil ? amount : 0                        // reservoir paint left
            let i0 = max(0, -cx), i1 = min(side, W - cx), j0 = max(0, -cy), j1 = min(side, H - cy)
            if i0 < i1, j0 < j1 {
                p.px.withUnsafeMutableBytes { raw in pick.withUnsafeMutableBufferPointer { pick in held.withUnsafeMutableBufferPointer { held in
                ws.withUnsafeBufferPointer { ws in paint.withUnsafeBufferPointer { paint in
                    let px = raw.bindMemory(to: SIMD4<Float>.self)
                    for j in j0..<j1 {
                        let row = (cy + j) * W + cx
                        for i in i0..<i1 {
                            let b = j * side + i, w = ws[b]
                            guard w > 0 else { continue }
                            // what goes on: the reservoir's and the bristles' paint, and how much of it
                            let cs = mixK * held[b]                              // the bristles' share
                            let rw = res * (1 - cs), total = rw + cs
                            let dep = w * flow * total * thin
                            let old = px[row + i]
                            if dep > 0 {
                                let rv = paint.isEmpty ? SIMD4<Float>.zero : paint[b]
                                px[row + i] = old + ((rv * rw + pick[b] * cs) / total - old) * dep
                            }
                            // the bristles shed some paint and take up the canvas as it was
                            let a = w * absorb
                            guard a > 0 else { continue }
                            let kept = held[b] * (1 - w * shed)
                            pick[b] += (old - pick[b]) * (a / (kept + a))
                            held[b] = min(1, kept + a)
                        }
                    }
                } } } } }
            }
            if reach.isFinite, reservoir != nil { amount = max(0, amount - Float(Double(spacing) * Double(flow) / reach)) }
        }
        brush.amount = Double(amount)
        if wet0 > 0 || brush.pickup != nil {
            brush.pickup = PixelPatch(width: side, height: side, px: pick.withUnsafeBytes { Array($0.bindMemory(to: Float.self)) })
            brush.pickupQuantity = held
        }
    }
}

// MARK: - Mixer Brush presets and the brush between strokes

extension PixelBrush {
    /// Photoshop's "Useful mixer brush combinations" (the pop-up beside the load toggles): Wet,
    /// Load and Mix; Flow isn't part of them. Four paint states (Dry, Moist, Wet, Very Wet), each
    /// with a medium setting first and a light and heavy one: Dry varies the Load, the others the
    /// Mix. Numbers as reported by Photoshop users (Adobe's help names the menu, not the numbers).
    public enum MixerPreset: String, CaseIterable, Sendable {
        case dry = "Dry"
        case dryLightLoad = "Dry, Light Load"
        case dryHeavyLoad = "Dry, Heavy Load"
        case moist = "Moist"
        case moistLightMix = "Moist, Light Mix"
        case moistHeavyMix = "Moist, Heavy Mix"
        case wet = "Wet"
        case wetLightMix = "Wet, Light Mix"
        case wetHeavyMix = "Wet, Heavy Mix"
        case veryWet = "Very Wet"
        case veryWetLightMix = "Very Wet, Light Mix"
        case veryWetHeavyMix = "Very Wet, Heavy Mix"

        public var label: String { rawValue }

        /// Wet, Load, Mix in percent.
        public var percents: (wet: Double, load: Double, mix: Double) {
            switch self {
            case .dry: (0, 50, 0)
            case .dryLightLoad: (0, 5, 0)
            case .dryHeavyLoad: (0, 100, 0)
            case .moist: (10, 5, 50)
            case .moistLightMix: (10, 5, 0)
            case .moistHeavyMix: (10, 5, 100)
            case .wet: (50, 50, 50)
            case .wetLightMix: (50, 50, 0)
            case .wetHeavyMix: (50, 50, 100)
            case .veryWet: (100, 50, 50)
            case .veryWetLightMix: (100, 50, 0)
            case .veryWetHeavyMix: (100, 50, 100)
            }
        }

        /// `m` with this preset's Wet, Load and Mix (Flow kept).
        public func applied(to m: Mixer) -> Mixer {
            let v = percents
            return Mixer(wet: v.wet / 100, load: v.load / 100, mix: v.mix / 100, flow: m.flow)
        }

        /// The preset `m` matches (nil: Photoshop's "Custom"). A dry brush ignores Mix.
        public static func matching(_ m: Mixer) -> MixerPreset? {
            allCases.first { p in
                let v = p.percents
                func eq(_ a: Double, _ b: Double) -> Bool { abs(a * 100 - b) < 0.5 }
                return eq(m.wet, v.wet) && eq(m.load, v.load) && (v.wet == 0 || eq(m.mix, v.mix))
            }
        }

        /// A name as typed (any case, commas and spaces optional: "very-wet-heavy-mix", "Dry").
        public static func parse(_ s: String) -> MixerPreset? {
            let key = { (t: String) in t.lowercased().filter { $0.isLetter } }
            return allCases.first { key($0.rawValue) == key(s) }
        }

        /// The menu's groups (a separator between each).
        public static let groups: [[MixerPreset]] = [[.dry, .dryLightLoad, .dryHeavyLoad], [.moist, .moistLightMix, .moistHeavyMix],
                                                     [.wet, .wetLightMix, .wetHeavyMix], [.veryWet, .veryWetLightMix, .veryWetHeavyMix]]
    }
}

extension PixelBrush.MixerBrushLoad {
    /// After a stroke, Photoshop's two toggles: "Clean the brush after each stroke" empties it
    /// (reservoir and bristles), "Load the brush after each stroke" refills the reservoir with
    /// `source` (the foreground colour, or the paint last ⌥-clicked from the canvas). Both on: a
    /// clean, freshly loaded brush every stroke; both off: the brush carries on as it is, dirty
    /// and draining.
    public mutating func afterStroke(load: Bool, clean: Bool, source: PixelPatch?) {
        if clean { self = .init() }
        if load, let source { reservoir = source; amount = 1 }
    }
}

// MARK: - One stroke, start to finish (the app's tools and photon-cli's doc pixel-brush)

extension PixelBrush {
    public enum Kind: String, CaseIterable, Sendable {
        case blur, sharpen, smudge, mixer
        public var label: String {
            switch self {
            case .blur: "Blur Tool"
            case .sharpen: "Sharpen Tool"
            case .smudge: "Smudge Tool"
            case .mixer: "Mixer Brush Tool"
            }
        }
    }

    /// A stroke's settings.
    public struct Job: Sendable {
        public var kind: Kind
        /// Canvas px.
        public var points: [CGPoint]
        /// Brush radius, canvas px.
        public var radius: CGFloat
        /// 0…100.
        public var hardness: Double = 50
        /// Blur / Sharpen / Smudge Strength, 0…100.
        public var strength: Double = 50
        public var protectDetail = true
        public var mode: BlendMode = .normal
        /// Smudge's Finger Painting colour (nil: off).
        public var finger: RGB?
        public var mixer = Mixer()
        /// The brush, when it is more than a plain round tip, and what the pen does at each point.
        public var brush: BrushMark?
        public var pen: PenTrack?
        public init(kind: Kind, points: [CGPoint], radius: CGFloat) { self.kind = kind; self.points = points; self.radius = radius }

        public var isFocus: Bool { kind == .blur || kind == .sharpen }

        /// How far from its points it can change anything.
        public var reach: CGFloat { radius * CGFloat(brush?.settings.reach ?? 1) }

        /// Dab spacing at radius `r`: the smearing tools step finely.
        public func spacing(_ r: CGFloat) -> CGFloat {
            isFocus ? PaintRaster.dabSpacing(radius: r, hardness: hardness / 100, spacing: nil) : max(0.5, r * 0.2)
        }
    }

    /// Works a stroke out on the canvas-sized `source`: the changed patch and where it goes
    /// (canvas px, top-left). `brush` is the Mixer Brush's load (updated).
    public static func work(_ job: Job, source src: CGImage, brush: inout MixerBrushLoad) -> (image: CGImage, rect: CGRect)? {
        if let inks = src.carriedInk { return work(job, inks: inks, brush: &brush) }
        guard !job.points.isEmpty else { return nil }
        let canvasRect = CGRect(x: 0, y: 0, width: src.width, height: src.height)
        let margin = job.isFocus ? focusMargin(strength: job.strength) : 0
        let inner = box(job.points, radius: job.reach, within: canvasRect)
        let outer = box(job.points, radius: job.reach, margin: margin, within: canvasRect)
        guard !inner.isEmpty, let outerImg = src.cropping(to: outer), let base = src.cropping(to: inner) else { return nil }
        let local = job.points.map { CGPoint(x: $0.x - inner.minX, y: $0.y - inner.minY) }
        let dabs = self.dabs(local, spacing: job.spacing(job.radius))
        var walker = job.isFocus ? nil : job.brush.flatMap { TipWalker($0, size: job.radius * 2, within: CGRect(origin: .zero, size: inner.size)) }
        let tips: [TipDab]? = walker == nil ? nil : local.enumerated().flatMap { walker!.add($1, job.pen?.at($0) ?? PenPoint()) } + walker!.finish()
        var result: CGImage?
        switch job.kind {
        case .blur, .sharpen:
            guard let f = focus(outerImg, job.kind == .blur ? .blur : .sharpen, strength: job.strength, protectDetail: job.protectDetail),
                  let cropped = f.cropping(to: inner.offsetBy(dx: -outer.minX, dy: -outer.minY)) else { return nil }
            result = apply(job.mode, result: cropped, over: base)
        case .smudge:
            guard var patch = PixelPatch(cgImage: base) else { return nil }
            if let tips, let r = walker?.r {
                var f = Finger(r: r, strength: job.strength / 100, color: job.finger)
                f.smudge(&patch, dabs: tips)
            } else { smudge(&patch, dabs: dabs, radius: job.radius, hardness: job.hardness, strength: job.strength / 100, finger: job.finger) }
            result = patch.cgImage().flatMap { apply(job.mode, result: $0, over: base) }
        case .mixer:
            guard var patch = PixelPatch(cgImage: base) else { return nil }
            if let tips, let r = walker?.r {
                mix(&patch, dabs: tips, r: r, radius: job.radius, settings: job.mixer, brush: &brush, spacing: job.spacing(job.radius))
            } else { mix(&patch, dabs: dabs, radius: job.radius, hardness: job.hardness, settings: job.mixer, brush: &brush, spacing: job.spacing(job.radius)) }
            result = patch.cgImage()
        }
        return result.map { ($0, inner) }
    }

    /// The same in a CMYK document: each plane's numbers on their own, so inks smear and blur as they
    /// are and black stays black ink.
    private static func work(_ job: Job, inks: InkBitmap, brush: inout MixerBrushLoad) -> (image: CGImage, rect: CGRect)? {
        let profile = inks.profile ?? .working
        var used: [MixerBrushLoad] = [], done: [CGImage] = [], rect = CGRect.zero
        for p in profile.isLab ? [.cmy] : InkPlane.allCases {
            var j = job, b = brush
            j.finger = job.finger.map { p.numbers(profile.ink($0)) }
            b.reservoir = brush.reservoir?.plane(p, profile); b.pickup = brush.pickup?.plane(p, profile)
            guard let (img, r) = work(j, source: inks[p], brush: &b) else { return nil }
            used.append(b); done.append(img); rect = r
        }
        func both(_ k: KeyPath<MixerBrushLoad, PixelPatch?>) -> PixelPatch? {
            guard let c = used[0][keyPath: k], let k = used[used.count - 1][keyPath: k] else { return nil }
            var out = c
            out.inks = profile.isLab ? [c] : [c, k]
            for i in stride(from: 0, to: out.px.count, by: 4) where c.px[i + 3] > 0 {
                let a = Double(c.px[i + 3]), look = profile.color(Ink(1 - Double(c.px[i]) / a, 1 - Double(c.px[i + 1]) / a, 1 - Double(c.px[i + 2]) / a, profile.isLab ? -1 : 1 - Double(k.px[i]) / a))
                out.px[i] = Float(look.r * a); out.px[i + 1] = Float(look.g * a); out.px[i + 2] = Float(look.b * a)
            }
            return out
        }
        brush.amount = used[0].amount; brush.pickupQuantity = used[0].pickupQuantity
        if job.kind == .mixer { brush.reservoir = both(\.reservoir); brush.pickup = both(\.pickup) }
        guard let look = InkBitmap(cmy: done[0], k: done[done.count - 1]).look(profile) else { return nil }
        return (look, rect)
    }

    /// The paint-layer stroke that paints a worked-out patch (asset `asset`, at canvas `rect`) back
    /// into `layer` (a pixel layer covering the canvas), through `clip` (the selection).
    public static func stroke(_ job: Job, asset: String, rect: CGRect, layer: DocLayer, in d: PhotonDocument, clip: Mask?) -> PaintStroke {
        let W = Double(d.canvas.width), H = Double(d.canvas.height)
        // (a smudged or mixed patch goes back whole: its dabs are in it already)
        var s = PaintOps.stroke(job.points, layer: layer, in: d, color: .black, diameter: Double((job.isFocus ? job.radius : job.reach) * 2),
                                hardness: job.isFocus ? job.hardness / 100 : 1, opacity: 1, flow: 1, spacing: nil, aliased: false,
                                erase: false, clip: clip)
        if job.isFocus { s.stroke.brush = job.brush; s.stroke.pen = job.pen }
        s.sourceAssetID = asset
        s.sourceRect = [Double(rect.minX) / W, Double(rect.minY) / H, Double(rect.width) / W, Double(rect.height) / H]
        return s
    }

    /// A pixel layer exactly over the canvas (its pixels are canvas pixels).
    public static func coversCanvas(_ l: DocLayer, _ d: PhotonDocument) -> Bool {
        guard case .paint(let p) = l.content else { return false }
        return p.width == d.canvas.width && p.height == d.canvas.height && p.transform == .centred(in: d.canvas)
    }

    /// What a stroke reads, canvas-sized: the composite (`sampleAll`), a canvas-covering pixel
    /// layer's own pixels, or another layer's look on the canvas. A wide document's (16 bits, or a
    /// profile wider than sRGB) is a half-float working image, so the stroke keeps its precision.
    public static func source(_ d: PhotonDocument, layer: UUID?, sampleAll: Bool, renderer r: DocumentRenderer) -> CGImage? {
        let rect = CGRect(x: 0, y: 0, width: d.canvas.width, height: d.canvas.height)
        func image(_ img: CIImage) -> CGImage? {
            if d.canvas.hasPlanes { return DocumentPixels.cgImage(img, d.canvas.pixelFormat) }
            guard d.canvas.pixelFormat.wide else { return r.cgImage(img, colorSpace: d.canvas.colorSpace) }
            return DocumentRenderer.context.createCGImage(img, from: img.extent.integral, format: .RGBAh, colorSpace: DocumentPixels.extendedSRGB)
        }
        if !sampleAll, let id = layer, let l = d.layer(id) {
            if coversCanvas(l, d) { return DocHistoryBrush.layerRaster(id, in: d, width: d.canvas.width, height: d.canvas.height, renderer: r) }
            switch l.content {
            case .adjustment, .fill, .group: break                  // their look is the whole picture's
            default: return image(r.render(d, layers: [id], scale: 1).keepingInk { $0.cropped(to: rect) })
            }
        }
        return image(r.render(d, scale: 1).keepingInk { $0.cropped(to: rect) })
    }
}
