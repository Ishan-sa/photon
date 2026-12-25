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

    /// A stroke's coverage (white = paint) over `box`, in a layer of `W`×`H` px, y up. Dabs build up
    /// at the flow to the stroke's opacity; with pen pressure on opacity, each dab's cap is the
    /// opacity × its pressure (the coverage is the build-up × the largest cap under it).
    /// With 16 bits when `deep`.
    static func coverage(_ s: PaintStroke, box: CGRect, W: CGFloat, H: CGFloat, deep: Bool = false) -> CGImage? {
        let b = s.stroke, square = s.square == true, pressure = s.pressureControls
        if b.brush != nil { return brushed(s, box: box, W: W, H: H, deep: deep)?.mask }
        return StrokeCoverage.image(points: b.points, pressures: s.pressures, look: StrokeCoverage.Look(
            size: b.size, hardness: b.hardness, flow: b.flow, opacity: b.opacity, spacing: s.spacing, aliased: s.aliased || square, square: square,
            pressureSize: pressure.contains(.size), pressureOpacity: pressure.contains(.opacity), pressureFlow: pressure.contains(.flow), deep: deep, W: W, H: H), box: box)
    }

    /// The same for a brush with settings, with its dabs' colours when they have their own.
    static func brushed(_ s: PaintStroke, box: CGRect, W: CGFloat, H: CGFloat, deep: Bool = false) -> (mask: CGImage, colour: CGImage?)? {
        let b = s.stroke
        return StrokeCoverage.brushed(points: b.points, pressures: s.pressures, pen: b.pen, look: StrokeCoverage.Look(
            size: b.size, hardness: b.hardness, flow: b.flow, opacity: b.opacity, aliased: s.aliased, deep: deep, W: W, H: H,
            brush: b.brush, color: b.brush?.coloursDabs == true ? s.color : nil), box: box)
    }

    /// Fills `box` with the stroke's colour, or with its dabs' own.
    private static func fillColour(_ s: PaintStroke, _ colour: CGImage?, _ box: CGRect, in ctx: CGContext) {
        if let colour {
            ctx.interpolationQuality = .none
            ctx.draw(colour, in: box)
        } else {
            ctx.setFillColor(LayerRaster.color(s.stroke.brush?.strokeColor(s.color) ?? s.color))
            ctx.fill(box)
        }
    }

    /// The stroke's bounding box in layer px (y up), padded for the brush.
    static func box(_ s: PaintStroke, W: CGFloat, H: CGFloat) -> CGRect {
        let r = max(CGFloat(s.stroke.size) * W / 2, 0.5) * CGFloat(s.stroke.brush?.settings.reach ?? 1) + 2
        let xs = s.stroke.points.map { CGFloat($0.x) * W }, ys = s.stroke.points.map { (1 - CGFloat($0.y)) * H }
        guard let x0 = xs.min(), let x1 = xs.max(), let y0 = ys.min(), let y1 = ys.max() else { return .null }
        return CGRect(x: x0 - r, y: y0 - r, width: x1 - x0 + 2 * r, height: y1 - y0 + 2 * r).integral
    }

    /// Draws the items into `ctx` (RGBA, `w`×`h`, y up), on top of what's there.
    /// `pattern` supplies pattern fills' tiles; `patternScale` is context px per content px.
    /// `source` supplies History Brush strokes' rasters (`PaintStroke.sourceAssetID`); `space` is the
    /// document's profile, for items on some of its channels.
    public static func draw(_ items: [PaintItem], in ctx: CGContext, w: Int, h: Int,
                            pattern: (PatternFill) -> CGImage? = { PatternTiles.tile($0) }, patternScale: CGFloat = 1,
                            source: (String) -> CGImage? = { _ in nil }, space: DocColorSpace = .sRGB,
                            mask: (Mask) -> CGImage?) {
        let full = CGRect(x: 0, y: 0, width: w, height: h)
        let W = CGFloat(w), H = CGFloat(h)
        for item in items {
            // Edit ▸ Fade: the item blends over what was there before it (DocumentFade.swift)
            // and a selected colour channel (ColorChannels.swift): the others go back to it
            let before = item.fade != nil || item.channels != nil ? ctx.makeImage() : nil
            defer {
                if let before {
                    if let f = item.fade { DocumentFade.fade(ctx, before: before, f, lab: space.isLab) }
                    if let c = item.channels { keep(c, in: ctx, before: before, space: space) }
                }
            }
            // through a 16-bit selection (PaintThroughMask.swift)
            var found = item.masks.first.flatMap(mask)
            if let m = found, m.bitsPerComponent > 8 {
                if through(m, item, in: ctx, w: w, h: h, paint: { one, all in
                    draw([one], in: ctx, w: w, h: h, pattern: pattern, patternScale: patternScale, source: source, space: space, mask: all)
                }) { continue }
                found = eightBit(m)
            }
            let area = found, mask: (Mask) -> CGImage? = { _ in area }
            switch item {
            case .fill(let f):
                guard f.opacity > 0, let m = mask(f.area) else { continue }
                if f.how != .normal || f.sourceAssetID != nil {           // a Mode, or History (FillMode.swift)
                    var picture: CGImage?
                    if let id = f.sourceAssetID { picture = source(id); if picture == nil { continue } }      // a missing raster paints nothing
                    fill(f.how, opacity: f.opacity, atop: f.preserveAlpha == true, replacing: picture != nil, area: m, in: ctx, full: full, lab: space.isLab) { c in
                        if let picture { c.interpolationQuality = .high; c.draw(picture, in: full) }
                        else if let pt = f.pattern { if let tile = pattern(pt) { PatternTiles.draw(pt, tile: tile, in: c, rect: full, k: patternScale) } }
                        else { c.setFillColor(LayerRaster.color(f.color)); c.fill(full) }
                    }
                    continue
                }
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
                let box = Self.box(s, W: W, H: H).intersection(full), deep = DocumentPixels.isHalfFloat(ctx) && s.mode != .dissolve
                let own = s.stroke.brush == nil ? nil : brushed(s, box: box, W: W, H: H, deep: deep)
                guard let dab = own?.mask ?? (s.stroke.brush == nil ? coverage(s, box: box, W: W, H: H, deep: deep) : nil) else { continue }
                func paint(_ dab: CGImage) { stroke(s, dab: dab, colour: own?.colour, box: box, in: ctx, full: full, source: source, lab: space.isLab, mask: mask) }
                if dab.bitsPerComponent == 8 { paint(dab) }
                else if let white, mix(box, dab, in: ctx, paint: { paint(white) }) {}       // through its 16 bits (PaintThroughMask.swift)
                else if let low = eightBit(dab) { paint(low) }

            case .gradient(let gr):
                guard gr.opacity > 0 else { continue }
                if gr.how != .normal {                                    // a Mode (FillMode.swift)
                    var area: CGImage?
                    if let a = gr.area { area = mask(a); if area == nil { continue } }
                    fill(gr.how, opacity: gr.opacity, atop: gr.preserveAlpha == true, area: area, in: ctx, full: full) { drawGradient(gr, in: $0, W: W, H: H) }
                    continue
                }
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

    /// Paints (or erases) a stroke on `ctx` through its coverage `dab`, which lies on `box`.
    private static func stroke(_ s: PaintStroke, dab: CGImage, colour: CGImage?, box: CGRect, in ctx: CGContext, full: CGRect,
                               source: (String) -> CGImage?, lab: Bool, mask: (Mask) -> CGImage?) {
        let W = full.width, H = full.height
        let atop = s.preserveAlpha == true
        // locked transparency: nothing to do for Behind (only paints transparent pixels) or erasing
        if atop, s.erase || s.behind == true { return }
        if !s.erase, s.behind != true, s.sourceAssetID == nil, let m = s.mode, softwareModes.contains(m) || (lab && m != .normal) {
            if atop {
                preservingAlpha(ctx, in: box) { blendStroke(s, mode: m, dab: dab, colour: colour, box: box, in: ctx, full: full, lab: lab, mask: mask) }
            } else {
                blendStroke(s, mode: m, dab: dab, colour: colour, box: box, in: ctx, full: full, lab: lab, mask: mask)
            }
            return
        }
        if atop, s.sourceAssetID == nil, let m = s.mode, cgMode(m) != nil {
            preservingAlpha(ctx, in: box) {
                stroke(unlocked(s), dab: dab, colour: colour, box: box, in: ctx, full: full, source: source, lab: lab, mask: mask)
            }
            return
        }
        ctx.saveGState()
        if let clip = s.clip {
            guard let cm = mask(clip) else { ctx.restoreGState(); return }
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
            return
        }
        if s.erase {
            ctx.setBlendMode(.destinationOut)
            ctx.setFillColor(gray: 0, alpha: 1)
            ctx.fill(box)
        } else {
            if atop { ctx.setBlendMode(.sourceAtop) }
            else if s.behind == true { ctx.setBlendMode(.destinationOver) } else if let m = s.mode, let cg = Self.cgMode(m) { ctx.setBlendMode(cg) }
            fillColour(s, colour, box, in: ctx)
        }
        ctx.restoreGState()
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
    static func blendStroke(_ s: PaintStroke, mode: BlendMode, dab: CGImage, colour: CGImage? = nil, box: CGRect, in ctx: CGContext, full: CGRect, lab: Bool = false,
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
        fillColour(s, colour, box, in: src)
        // rows top first in memory: the box's top row is the context's row (height − box.maxY)
        let seed = UInt32(truncatingIfNeeded: s.stroke.points.first.map { Int($0.x * 65_521 + $0.y * 7_919) } ?? 0)
        guard let sp = WorkingPixels(src) else { return }
        BlendMath.composite(sp, w: bw, h: bh, onto: dst, x0: Int(box.minX), y0: ctx.height - Int(box.maxY), mode: mode, seed: seed, lab: lab)
    }

    // MARK: Gradients

    /// Stops sorted, reversed if asked, each with its colour and opacity.
    static func stops(_ g: GradientFill) -> [(t: CGFloat, c: RGB, a: CGFloat)] {
        if !g.opacityStops.isEmpty || g.midpoints.contains(where: { $0 != 0.5 }) { return detailedStops(g) }
        var s = g.stops.enumerated().map { (i, st) in
            (t: CGFloat(min(max(st.location, 0), 1)), c: st.color, a: CGFloat(i < g.opacities.count ? min(max(g.opacities[i], 0), 1) : 1))
        }
        if g.reverse { s = s.map { (t: 1 - $0.t, c: $0.c, a: $0.a) } }
        s.sort { $0.t < $1.t }
        if s.isEmpty { s = [(0, .black, 1), (1, .white, 1)] }
        return s
    }

    /// The same for a gradient with opacity stops of its own or moved midpoints (GradientEditing.swift):
    /// one at every colour and opacity stop, and along the segments a midpoint bends. Each stretch has
    /// its own two ends, so two stops in one place stay a hard edge.
    private static func detailedStops(_ g: GradientFill) -> [(t: CGFloat, c: RGB, a: CGFloat)] {
        let bent = g.midpoints.contains { $0 != 0.5 } || g.opacityStops.contains { $0.midpoint != 0.5 }
        let at = Set((g.stops.map(\.location) + g.opacityStops.map(\.location)).map { min(max($0, 0), 1) }).sorted()
        func stop(_ t: Double, seenAt u: Double) -> (t: CGFloat, c: RGB, a: CGFloat) {
            (t: CGFloat(t), c: g.color(at: u), a: CGFloat(min(max(g.opacity(at: u), 0), 1)))
        }
        var out: [(t: CGFloat, c: RGB, a: CGFloat)] = []
        for (p, q) in zip(at, at.dropFirst()) {
            let n = bent ? 24 : 1, inset = (q - p) * 1e-6
            for i in 0...n {
                let t = p + (q - p) * Double(i) / Double(n)
                out.append(stop(t, seenAt: min(max(t, p + inset), q - inset)))
            }
        }
        if out.isEmpty { out = at.map { stop($0, seenAt: $0) } }
        if out.isEmpty { return [(0, .black, 1), (1, .white, 1)] }
        return g.reverse ? out.reversed().map { (t: 1 - $0.t, c: $0.c, a: $0.a) } : out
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
            // sweeps once round the start point, counter-clockwise on screen from the drag's direction
            let a0 = atan2(b.y - a.y, b.x - a.x)
            drawEachPixel(s, in: ctx, W: W, H: H) { x, y in
                let t = (atan2(y - a.y, x - a.x) - a0) / (2 * .pi)
                return t - t.rounded(.down)
            }
        case .diamond:
            // squares round the start point, with a corner at the end point
            let u = CGPoint(x: (b.x - a.x) / (len * len), y: (b.y - a.y) / (len * len))
            drawEachPixel(s, in: ctx, W: W, H: H) { x, y in
                let dx = x - a.x, dy = y - a.y
                return min(abs(dx * u.x + dy * u.y) + abs(dy * u.x - dx * u.y), 1)
            }
        }
    }

    /// The gradients Core Graphics has no call for: `along` says how far along the stops (0…1) each
    /// pixel's middle is (px, y up). Drawn in one piece, so see-through ones have no seams.
    private static func drawEachPixel(_ s: [(t: CGFloat, c: RGB, a: CGFloat)], in ctx: CGContext, W: CGFloat, H: CGFloat,
                                      along: (CGFloat, CGFloat) -> CGFloat) {
        let r = ctx.boundingBoxOfClipPath.integral.intersection(CGRect(x: 0, y: 0, width: W, height: H))
        guard r.width >= 1, r.height >= 1 else { return }
        let w = Int(r.width), h = Int(r.height), n = 4096
        // premultiplied colours along it, one more at the end to blend with
        let lut = (0...(n + 1)).map { i -> SIMD4<Float> in
            let (c, a) = sample(s, CGFloat(min(i, n)) / CGFloat(n))
            return SIMD4(Float(c.r) * Float(a), Float(c.g) * Float(a), Float(c.b) * Float(a), Float(a))
        }
        var px = [SIMD4<Float16>](repeating: .zero, count: w * h)
        px.withUnsafeMutableBufferPointer { out in
            nonisolated(unsafe) let out = out
            withoutActuallyEscaping(along) { along in
                nonisolated(unsafe) let along = along
                DispatchQueue.concurrentPerform(iterations: h) { row in
                    let y = r.maxY - CGFloat(row) - 0.5
                    for x in 0..<w {
                        let f = Float(min(max(along(r.minX + CGFloat(x) + 0.5, y), 0), 1)) * Float(n), k = Int(f)
                        out[row * w + x] = SIMD4<Float16>(lut[k] + (lut[k + 1] - lut[k]) * (f - Float(k)))
                    }
                }
            }
        }
        let info = CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.floatComponents.rawValue | CGBitmapInfo.byteOrder16Little.rawValue
        guard let data = CGDataProvider(data: px.withUnsafeBytes { Data($0) } as CFData),
              let img = CGImage(width: w, height: h, bitsPerComponent: 16, bitsPerPixel: 64, bytesPerRow: w * 8, space: DocumentPixels.extendedSRGB,
                                bitmapInfo: CGBitmapInfo(rawValue: info), provider: data, decode: nil, shouldInterpolate: false, intent: .defaultIntent) else { return }
        ctx.draw(img, in: r)
    }
}
