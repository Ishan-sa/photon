import CoreGraphics
import Foundation

/// Draws a paint layer: the embedded bitmap, then each `PaintItem` in order. Strokes paint (or
/// erase) the foreground colour through their dabs, fills a colour through their area, gradients
/// Photoshop's five styles between two points. Clips (the selection a stroke or gradient was made
/// through) and areas are grey masks the caller renders at the layer's size.
public enum PaintRaster {
    /// Spacing between dabs, canvas px: `spacing` × the diameter, or the soft-brush default.
    public static func dabSpacing(radius r: CGFloat, hardness: Double, spacing: Double?) -> CGFloat {
        if let spacing { return max(2 * r * CGFloat(min(max(spacing, 0.01), 10)), 0.5) }
        return max(r * (hardness > 0.9 ? 0.15 : 0.25), 0.5)
    }

    /// Lays dabs along a polyline at an even spacing, carrying the leftover between segments, so a
    /// stroke can be stamped all at once or a few points at a time (the live preview).
    public struct Dabber: Sendable {
        public let spacing: CGFloat
        /// Dabs centred outside it are left out (nil: none are): the picture and the brush's reach.
        /// A stroke may run a long way off a cropped picture, or off the world in a damaged file.
        public let within: CGRect?
        private var last: CGPoint?
        private var lastPressure: CGFloat = 1
        private var carry: CGFloat = 0

        public init(spacing: CGFloat, within: CGRect? = nil) { self.spacing = max(spacing, 0.25); self.within = within }

        /// The dabs `first`, `first + spacing`… along a → b (`len` long) that land in `box`: their
        /// numbers, and how many there are in all.
        static func landing(from a: CGPoint, to b: CGPoint, len: CGFloat, first: CGFloat, spacing: CGFloat, in box: CGRect?) -> (range: Range<Int>, count: Int) {
            guard first <= len, len.isFinite else { return (0..<0, 0) }
            let count = Int(min(((len - first) / spacing).rounded(.down), 1e15)) + 1
            guard let box else { return (0..<count, count) }
            var lo: CGFloat = 0, hi: CGFloat = 1
            for (p, d, c0, c1) in [(a.x, b.x - a.x, box.minX, box.maxX), (a.y, b.y - a.y, box.minY, box.maxY)] {
                if d == 0 { if p < c0 || p > c1 { return (0..<0, count) }; continue }
                let u = (c0 - p) / d, v = (c1 - p) / d
                lo = max(lo, min(u, v)); hi = min(hi, max(u, v))
            }
            guard lo <= hi else { return (0..<0, count) }
            let i0 = max(0, Int(((lo * len - first) / spacing).rounded(.down))), i1 = min(count, Int(((hi * len - first) / spacing).rounded(.down)) + 2)
            return (i0..<max(i0, i1), count)
        }

        /// Adds a point; returns the dabs to stamp (position, pressure).
        public mutating func add(_ q: CGPoint, pressure: CGFloat = 1) -> [(CGPoint, CGFloat)] {
            guard let a = last else {
                last = q; lastPressure = pressure
                return [(q, pressure)]
            }
            let dx = q.x - a.x, dy = q.y - a.y, len = (dx * dx + dy * dy).squareRoot()
            guard len > 0 else { return [] }
            let first = spacing - carry
            let on = Self.landing(from: a, to: q, len: len, first: first, spacing: spacing, in: within)
            let out = on.range.map { i in
                let u = (first + CGFloat(i) * spacing) / len
                return (CGPoint(x: a.x + dx * u, y: a.y + dy * u), lastPressure + (pressure - lastPressure) * u)
            }
            carry = len - (first + CGFloat(on.count - 1) * spacing)
            last = q; lastPressure = pressure
            return out
        }
    }

    /// The dab image for a soft brush: flow at the centre and out to `hardness`, fading to nothing.
    static func dabGradient(_ hardness: Double, flow: Double) -> CGGradient {
        let hard = CGFloat(min(max(hardness, 0), 1)), f = CGFloat(min(max(flow, 0.01), 1))
        let gray = CGColorSpaceCreateDeviceGray()
        return CGGradient(colorsSpace: gray,
                          colors: [CGColor(gray: 1, alpha: f), CGColor(gray: 1, alpha: f), CGColor(gray: 1, alpha: 0)] as CFArray,
                          locations: [0, min(hard, 0.99), 1])!
    }

    /// Stamps one dab (white) into a coverage context. `square`: the Eraser's Block, a hard square
    /// `2r` on a side.
    public static func stamp(_ c: CGPoint, radius r: CGFloat, aliased: Bool, gradient: CGGradient?, flow: Double,
                             square: Bool = false, in ctx: CGContext) {
        if square {
            ctx.setFillColor(gray: 1, alpha: CGFloat(min(max(flow, 0.01), 1)))
            ctx.fill(CGRect(x: c.x - r, y: c.y - r, width: 2 * r, height: 2 * r))
        } else if aliased {
            ctx.setFillColor(gray: 1, alpha: CGFloat(min(max(flow, 0.01), 1)))
            ctx.fillEllipse(in: CGRect(x: c.x - r, y: c.y - r, width: 2 * r, height: 2 * r))
        } else if let gradient {
            ctx.drawRadialGradient(gradient, startCenter: c, startRadius: 0, endCenter: c, endRadius: r, options: [])
        }
    }

    /// A stroke's dabs (white = paint) into `ctx`, whose space is the layer at `W`×`H` px, y up.
    /// Dabs build up at the flow to the stroke's opacity; with pen pressure on opacity, each dab's
    /// cap is the opacity × its pressure (the coverage is the build-up × the largest cap under it).
    static func drawCoverage(_ s: PaintStroke, in ctx: CGContext, W: CGFloat, H: CGFloat) {
        let b = s.stroke
        guard !b.points.isEmpty else { return }
        let r = max(CGFloat(b.size) * W / 2, 0.5)
        let square = s.square == true, aliased = s.aliased || square
        let spacing = dabSpacing(radius: r, hardness: aliased ? 1 : b.hardness, spacing: square ? min(s.spacing ?? 0.25, 1) : s.spacing)
        let pressure = s.pressureControls
        let opacity = CGFloat(min(max(b.opacity, 0), 1))
        var gradients: [Int: CGGradient] = [:]
        func gradient(_ flow: Double) -> CGGradient? {
            guard !aliased else { return nil }
            let k = Int((min(max(flow, 0.01), 1) * 128).rounded())
            if let g = gradients[k] { return g }
            let g = dabGradient(b.hardness, flow: Double(k) / 128)
            gradients[k] = g
            return g
        }
        // the opacity caps (grey, lightened dab by dab), when pressure varies them
        var cap: CGContext?
        if pressure.contains(.opacity), let c = LayerRaster.grayContext(ctx.width, ctx.height) {
            c.concatenate(ctx.ctm)
            c.setShouldAntialias(!aliased)
            c.setBlendMode(.lighten)
            cap = c
        }
        ctx.saveGState()
        ctx.setShouldAntialias(!aliased)
        if cap == nil { ctx.setAlpha(opacity) }
        ctx.beginTransparencyLayer(auxiliaryInfo: nil)
        var dabber = Dabber(spacing: spacing, within: CGRect(x: 0, y: 0, width: W, height: H).insetBy(dx: -1.5 * r - 2, dy: -1.5 * r - 2))
        for (i, p) in b.points.enumerated() {
            let q = CGPoint(x: CGFloat(p.x) * W, y: (1 - CGFloat(p.y)) * H)
            let pr = s.pressures.flatMap { i < $0.count ? CGFloat(min(max($0[i], 0.05), 1)) : nil } ?? 1
            for (c, k) in dabber.add(q, pressure: pr) {
                let rad = pressure.contains(.size) ? max(r * k, 0.5) : r
                let flow = pressure.contains(.flow) ? b.flow * Double(k) : b.flow
                stamp(c, radius: rad, aliased: aliased, gradient: gradient(flow), flow: flow, square: square, in: ctx)
                if let cap {
                    cap.setFillColor(gray: opacity * k, alpha: 1)
                    let box = CGRect(x: c.x - rad, y: c.y - rad, width: 2 * rad, height: 2 * rad)
                    if square { cap.fill(box) } else { cap.fillEllipse(in: box) }
                }
            }
        }
        ctx.endTransparencyLayer()
        ctx.restoreGState()
        if let cap, let img = cap.makeImage() {
            ctx.saveGState()
            ctx.concatenate(ctx.ctm.inverted())
            ctx.setBlendMode(.multiply)
            ctx.draw(img, in: CGRect(x: 0, y: 0, width: ctx.width, height: ctx.height))
            ctx.restoreGState()
        }
    }

    /// The stroke's bounding box in layer px (y up), padded for the brush.
    static func box(_ s: PaintStroke, W: CGFloat, H: CGFloat) -> CGRect {
        let r = max(CGFloat(s.stroke.size) * W / 2, 0.5) + 2
        let xs = s.stroke.points.map { CGFloat($0.x) * W }, ys = s.stroke.points.map { (1 - CGFloat($0.y)) * H }
        guard let x0 = xs.min(), let x1 = xs.max(), let y0 = ys.min(), let y1 = ys.max() else { return .null }
        return CGRect(x: x0 - r, y: y0 - r, width: x1 - x0 + 2 * r, height: y1 - y0 + 2 * r).integral
    }

    /// Draws the items into `ctx` (RGBA, `w`×`h`, y up), on top of what's there.
    /// `pattern` supplies pattern fills' tiles; `patternScale` is context px per content px.
    /// `source` supplies History Brush strokes' rasters (`PaintStroke.sourceAssetID`).
    public static func draw(_ items: [PaintItem], in ctx: CGContext, w: Int, h: Int,
                            pattern: (PatternFill) -> CGImage? = { PatternTiles.tile($0) }, patternScale: CGFloat = 1,
                            source: (String) -> CGImage? = { _ in nil },
                            mask: (Mask) -> CGImage?) {
        let full = CGRect(x: 0, y: 0, width: w, height: h)
        let W = CGFloat(w), H = CGFloat(h)
        for item in items {
            // Edit ▸ Fade: the item blends over what was there before it (DocumentFade.swift)
            let beforeFade = item.fade != nil ? ctx.makeImage() : nil
            defer { if let f = item.fade, let beforeFade { DocumentFade.fade(ctx, before: beforeFade, f) } }
            switch item {
            case .fill(let f):
                guard f.opacity > 0, let m = mask(f.area) else { continue }
                ctx.saveGState()
                ctx.clip(to: full, mask: m)
                let atop = f.preserveAlpha == true
                if atop { beginAtop(ctx) }
                if let pt = f.pattern {                                   // patterns agent: Fill ▸ Pattern
                    if let tile = pattern(pt) {
                        ctx.setAlpha(CGFloat(min(max(f.opacity, 0), 1)))
                        PatternTiles.draw(pt, tile: tile, in: ctx, rect: full, k: patternScale)
                    }
                } else {
                    ctx.setFillColor(LayerRaster.color(f.color, alpha: min(max(f.opacity, 0), 1)))
                    ctx.fill(full)
                }
                if atop { ctx.endTransparencyLayer() }
                ctx.restoreGState()

            case .stroke(let s):
                let box = Self.box(s, W: W, H: H).intersection(full)
                guard !box.isEmpty, let g = LayerRaster.grayContext(Int(box.width), Int(box.height)) else { continue }
                g.translateBy(x: -box.minX, y: -box.minY)
                drawCoverage(s, in: g, W: W, H: H)
                guard let dab = g.makeImage() else { continue }
                let atop = s.preserveAlpha == true
                // locked transparency: nothing to do for Behind (only paints transparent pixels) or erasing
                if atop, s.erase || s.behind == true { continue }
                if !s.erase, s.behind != true, s.sourceAssetID == nil, let m = s.mode, softwareModes.contains(m) {
                    if atop {
                        preservingAlpha(ctx, in: box) { blendStroke(s, mode: m, dab: dab, box: box, in: ctx, full: full, mask: mask) }
                    } else {
                        blendStroke(s, mode: m, dab: dab, box: box, in: ctx, full: full, mask: mask)
                    }
                    continue
                }
                if atop, s.sourceAssetID == nil, let m = s.mode, cgMode(m) != nil {
                    preservingAlpha(ctx, in: box) {
                        draw([.stroke(unlocked(s))], in: ctx, w: w, h: h, pattern: pattern, patternScale: patternScale, source: source, mask: mask)
                    }
                    continue
                }
                ctx.saveGState()
                if let clip = s.clip {
                    guard let cm = mask(clip) else { ctx.restoreGState(); continue }
                    ctx.clip(to: full, mask: cm)
                }
                ctx.clip(to: box, mask: dab)
                if let src = s.sourceAssetID {
                    // History Brush: lerp towards the source state's pixels by the dab's coverage
                    // (premultiplied: D·(1−m), then + S·m), so transparency comes back too; with
                    // the layer's transparency locked, only the colours come back (source-atop)
                    if let img = source(src) {               // a missing raster paints nothing
                        ctx.interpolationQuality = .high
                        // a patch (PixelBrush) covers only its rect; a History Brush raster the layer
                        let at = s.sourceRect.flatMap { r in r.count == 4 ? CGRect(x: r[0] * W, y: (1 - r[1] - r[3]) * H, width: r[2] * W, height: r[3] * H) : nil } ?? full
                        if atop {
                            ctx.setBlendMode(.sourceAtop)
                            ctx.draw(img, in: at)
                        } else {
                            ctx.setBlendMode(.destinationOut)
                            ctx.setFillColor(gray: 0, alpha: 1)
                            ctx.fill(box)
                            ctx.setBlendMode(.plusLighter)
                            ctx.draw(img, in: at)
                        }
                    }
                    ctx.restoreGState()
                    continue
                }
                if s.erase {
                    ctx.setBlendMode(.destinationOut)
                    ctx.setFillColor(gray: 0, alpha: 1)
                } else {
                    ctx.setFillColor(LayerRaster.color(s.color))
                    if atop { ctx.setBlendMode(.sourceAtop) }
                    else if s.behind == true { ctx.setBlendMode(.destinationOver) } else if let m = s.mode, let cg = Self.cgMode(m) { ctx.setBlendMode(cg) }
                }
                ctx.fill(box)
                ctx.restoreGState()

            case .gradient(let gr):
                guard gr.opacity > 0 else { continue }
                ctx.saveGState()
                if let area = gr.area {
                    guard let m = mask(area) else { ctx.restoreGState(); continue }
                    ctx.clip(to: full, mask: m)
                }
                ctx.setAlpha(CGFloat(min(max(gr.opacity, 0), 1)))
                let atop = gr.preserveAlpha == true
                if atop { beginAtop(ctx) }
                drawGradient(gr, in: ctx, W: W, H: H)
                if atop { ctx.endTransparencyLayer() }
                ctx.restoreGState()
            }
        }
    }

    // MARK: Lock Transparent Pixels

    /// Starts a transparency layer that lands source-atop (colours change, the alpha under it
    /// stays): what follows paints only where the layer has pixels. End it with
    /// `endTransparencyLayer()` before the next `restoreGState()`.
    static func beginAtop(_ ctx: CGContext) {
        ctx.setBlendMode(.sourceAtop)
        ctx.beginTransparencyLayer(auxiliaryInfo: nil)
        ctx.setBlendMode(.normal)
    }

    /// The stroke without its lock (drawn inside `preservingAlpha`).
    static func unlocked(_ s: PaintStroke) -> PaintStroke {
        var u = s
        u.preserveAlpha = nil
        return u
    }

    /// Runs `body` (drawing in any mode) on the pixels in `rect` as if the layer were opaque there,
    /// then puts the layer's alpha back: Photoshop's Lock Transparent Pixels for blend-mode
    /// strokes, which mix with what's there (8-bit premultiplied RGBA contexts; others draw as is).
    static func preservingAlpha(_ ctx: CGContext, in rect: CGRect, _ body: () -> Void) {
        let r = rect.integral.intersection(CGRect(x: 0, y: 0, width: ctx.width, height: ctx.height))
        guard !r.isEmpty, let px = WorkingPixels(ctx) else { body(); return }
        if !px.half { preservingAlpha8(ctx, in: r, body); return }
        let x0 = Int(r.minX), x1 = Int(r.maxX), y0 = ctx.height - Int(r.maxY), y1 = ctx.height - Int(r.minY)
        let n = x1 - x0
        var alpha = [Double](repeating: 0, count: n * (y1 - y0))
        for y in y0..<y1 {
            for x in x0..<x1 {
                let a = px.get(x, y, 3)
                alpha[(y - y0) * n + x - x0] = a
                for c in 0..<3 { px.set(x, y, c, a > 0 ? px.get(x, y, c) / a : 0) }
                px.set(x, y, 3, 1)
            }
        }
        body()
        for y in y0..<y1 {
            for x in x0..<x1 {
                let a = alpha[(y - y0) * n + x - x0], na = px.get(x, y, 3)
                for c in 0..<3 {
                    let v = na > 0 ? px.get(x, y, c) / na : 0
                    px.set(x, y, c, v * a)
                }
                px.set(x, y, 3, a)
            }
        }
    }

    /// `preservingAlpha` on an 8-bit raster, in integers (as it always was).
    private static func preservingAlpha8(_ ctx: CGContext, in r: CGRect, _ body: () -> Void) {
        guard let base = ctx.data?.assumingMemoryBound(to: UInt8.self) else { body(); return }
        let x0 = Int(r.minX), x1 = Int(r.maxX), y0 = ctx.height - Int(r.maxY), y1 = ctx.height - Int(r.minY)
        let row = ctx.bytesPerRow, n = x1 - x0
        var alpha = [UInt8](repeating: 0, count: n * (y1 - y0))
        for y in y0..<y1 {
            for x in x0..<x1 {
                let p = base + y * row + x * 4, a = Int(p[3])
                alpha[(y - y0) * n + x - x0] = UInt8(a)
                if a == 0 { p[0] = 0; p[1] = 0; p[2] = 0 }
                else if a < 255 { for c in 0..<3 { p[c] = UInt8(min(255, (Int(p[c]) * 255 + a / 2) / a)) } }
                p[3] = 255
            }
        }
        body()
        for y in y0..<y1 {
            for x in x0..<x1 {
                let p = base + y * row + x * 4, a = Int(alpha[(y - y0) * n + x - x0]), na = Int(p[3])
                for c in 0..<3 {
                    var v = Int(p[c])
                    if na == 0 { v = 0 } else if na < 255 { v = min(255, (v * 255 + na / 2) / na) }
                    p[c] = UInt8((v * a + 127) / 255)
                }
                p[3] = UInt8(a)
            }
        }
    }

    // MARK: Brush modes

    /// Modes Core Graphics composites as Photoshop does (the non-separable four, on sRGB numbers).
    static func cgMode(_ m: BlendMode) -> CGBlendMode? {
        switch m {
        case .hue: .hue
        case .saturation: .saturation
        case .color: .color
        case .luminosity: .luminosity
        default: nil
        }
    }

    /// Modes painted pixel by pixel with the compositor's formulas (`BlendMath`): every separable
    /// one, Darker / Lighter Color and Dissolve.
    static let softwareModes: Set<BlendMode> = Set(BlendMode.allCases).subtracting([.normal, .hue, .saturation, .color, .luminosity])

    /// A stroke in `mode` onto the layer's pixels in `ctx` (8-bit premultiplied RGBA): the dabs in
    /// the stroke's colour go into a scratch bitmap the size of `box`, then blend in one by one.
    static func blendStroke(_ s: PaintStroke, mode: BlendMode, dab: CGImage, box: CGRect, in ctx: CGContext, full: CGRect,
                            mask: (Mask) -> CGImage?) {
        let bw = Int(box.width), bh = Int(box.height)
        guard bw > 0, bh > 0, let dst = WorkingPixels(ctx),
              let src = LayerRaster.rgbaContext(bw, bh, wide: dst.half) else { return }
        src.translateBy(x: -box.minX, y: -box.minY)
        if let clip = s.clip {
            guard let cm = mask(clip) else { return }
            src.clip(to: full, mask: cm)
        }
        src.clip(to: box, mask: dab)
        src.setFillColor(LayerRaster.color(s.color))
        src.fill(box)
        // rows top first in memory: the box's top row is the context's row (height − box.maxY)
        let seed = UInt32(truncatingIfNeeded: s.stroke.points.first.map { Int($0.x * 65_521 + $0.y * 7_919) } ?? 0)
        guard let sp = WorkingPixels(src) else { return }
        BlendMath.composite(sp, w: bw, h: bh, onto: dst, x0: Int(box.minX), y0: ctx.height - Int(box.maxY), mode: mode, seed: seed)
    }

    // MARK: Gradients

    /// Stops sorted, reversed if asked, each with its colour and opacity.
    static func stops(_ g: GradientFill) -> [(t: CGFloat, c: RGB, a: CGFloat)] {
        var s = g.stops.enumerated().map { (i, st) in
            (t: CGFloat(min(max(st.location, 0), 1)), c: st.color, a: CGFloat(i < g.opacities.count ? min(max(g.opacities[i], 0), 1) : 1))
        }
        if g.reverse { s = s.map { (t: 1 - $0.t, c: $0.c, a: $0.a) } }
        s.sort { $0.t < $1.t }
        if s.isEmpty { s = [(0, .black, 1), (1, .white, 1)] }
        return s
    }

    static func cgGradient(_ s: [(t: CGFloat, c: RGB, a: CGFloat)]) -> CGGradient {
        let comps = s.flatMap { [CGFloat($0.c.r), CGFloat($0.c.g), CGFloat($0.c.b), $0.a] }
        let wide = s.contains { DocumentPixels.space(for: $0.c) !== LayerRaster.srgb }
        return CGGradient(colorSpace: wide ? DocumentPixels.extendedSRGB : LayerRaster.srgb, colorComponents: comps, locations: s.map(\.t), count: s.count)!
    }

    /// Colour and opacity at `t` (0…1) along sorted stops.
    static func sample(_ s: [(t: CGFloat, c: RGB, a: CGFloat)], _ t: CGFloat) -> (RGB, CGFloat) {
        guard let f = s.first, let l = s.last else { return (.black, 1) }
        if t <= f.t { return (f.c, f.a) }
        if t >= l.t { return (l.c, l.a) }
        for i in 0..<(s.count - 1) where t <= s[i + 1].t {
            let a = s[i], b = s[i + 1], u = Double((t - a.t) / max(b.t - a.t, 1e-9))
            return (RGB(a.c.r + (b.c.r - a.c.r) * u, a.c.g + (b.c.g - a.c.g) * u, a.c.b + (b.c.b - a.c.b) * u),
                    a.a + (b.a - a.a) * CGFloat(u))
        }
        return (l.c, l.a)
    }

    /// The gradient over the whole layer (`W`×`H` px, y up).
    static func drawGradient(_ gr: PaintGradient, in ctx: CGContext, W: CGFloat, H: CGFloat) {
        let a = CGPoint(x: CGFloat(gr.x1) * W, y: (1 - CGFloat(gr.y1)) * H)
        var b = CGPoint(x: CGFloat(gr.x2) * W, y: (1 - CGFloat(gr.y2)) * H)
        if hypot(b.x - a.x, b.y - a.y) < 0.5 { b = CGPoint(x: a.x + 0.5, y: a.y) }
        let s = stops(gr.gradient)
        let len = hypot(b.x - a.x, b.y - a.y)
        switch gr.gradient.style {
        case .linear:
            ctx.drawLinearGradient(cgGradient(s), start: a, end: b, options: [.drawsBeforeStartLocation, .drawsAfterEndLocation])
        case .radial:
            ctx.drawRadialGradient(cgGradient(s), startCenter: a, startRadius: 0, endCenter: a, endRadius: len,
                                   options: [.drawsAfterEndLocation])
        case .reflected:
            // the first stop at the start point, mirrored out to the end point on both sides
            let m = s.map { (t: 0.5 + $0.t / 2, c: $0.c, a: $0.a) }
            let mirrored = s.reversed().map { (t: 0.5 - $0.t / 2, c: $0.c, a: $0.a) } + m
            let from = CGPoint(x: 2 * a.x - b.x, y: 2 * a.y - b.y)
            ctx.drawLinearGradient(cgGradient(mirrored), start: from, end: b, options: [.drawsBeforeStartLocation, .drawsAfterEndLocation])
        case .angle:
            // sweeps once round the start point, from the drag's direction
            // sweeps once round the start point, counter-clockwise on screen from the drag's direction
            let a0 = atan2(b.y - a.y, b.x - a.x), R = hypot(W, H) * 2
            let n = 720
            ctx.saveGState()
            ctx.setShouldAntialias(false)
            for k in 0..<n {
                let t0 = CGFloat(k) / CGFloat(n), t1 = CGFloat(k + 1) / CGFloat(n)
                let (c, al) = sample(s, (t0 + t1) / 2)
                // canvas y is up here, so a screen counter-clockwise sweep is a positive angle
                let p = CGMutablePath()
                p.move(to: a)
                p.addLine(to: CGPoint(x: a.x + cos(a0 + t0 * 2 * .pi) * R, y: a.y + sin(a0 + t0 * 2 * .pi) * R))
                p.addLine(to: CGPoint(x: a.x + cos(a0 + t1 * 2 * .pi + 0.002) * R, y: a.y + sin(a0 + t1 * 2 * .pi + 0.002) * R))
                p.closeSubpath()
                ctx.setFillColor(LayerRaster.color(c, alpha: Double(al)))
                ctx.addPath(p)
                ctx.fillPath()
            }
            ctx.restoreGState()
        case .diamond:
            // concentric squares with a corner at the end point, outside in
            let u = CGPoint(x: (b.x - a.x) / len, y: (b.y - a.y) / len), v = CGPoint(x: -u.y, y: u.x)
            ctx.beginTransparencyLayer(auxiliaryInfo: nil)
            let last = sample(s, 1)
            ctx.setFillColor(LayerRaster.color(last.0, alpha: Double(last.1)))
            ctx.fill(CGRect(x: 0, y: 0, width: W, height: H))
            ctx.setBlendMode(.copy)
            let n = max(16, min(256, Int(len / 2)))
            for k in stride(from: n, through: 1, by: -1) {
                let t = CGFloat(k) / CGFloat(n), r = len * t
                let (c, al) = sample(s, t)
                let p = CGMutablePath()
                p.addLines(between: [CGPoint(x: a.x + u.x * r, y: a.y + u.y * r), CGPoint(x: a.x + v.x * r, y: a.y + v.y * r),
                                     CGPoint(x: a.x - u.x * r, y: a.y - u.y * r), CGPoint(x: a.x - v.x * r, y: a.y - v.y * r)])
                p.closeSubpath()
                ctx.setFillColor(LayerRaster.color(c, alpha: Double(al)))
                ctx.addPath(p)
                ctx.fillPath()
            }
            ctx.endTransparencyLayer()
        }
    }
}
