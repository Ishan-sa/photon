import CoreGraphics
import Foundation

// Select and Mask's refinement (Photoshop's Edge Detection, Global Refinements and Decontaminate
// Colors) on plain bitmaps, so it runs anywhere: the app's workspace (on a ≤ 2048 px copy while
// you work, the full raster on OK) and `photon-cli doc refine-mask`.
//
// Edge Detection makes a trimap: a band `radius` px either side of the selection's edge (narrower
// along crisp edges with Smart Radius), plus whatever the Refine Edge Brush painted, is unknown;
// the rest stays as it was. In the band the matte is recomputed from colour (RefineEdgeMatting):
// the local foreground and background colours are estimated from the known areas, each pixel's
// alpha is where its colour sits between them, and a guided filter cleans that up so the edge
// follows the picture (hair included). Then Smooth, Feather, Contrast and Shift Edge, in that
// order, as in Photoshop.

/// Where Select and Mask's result goes.
public enum RefineOutput: String, Codable, CaseIterable, Sendable {
    case selection, layerMask, newLayer, newLayerWithMask, newDocument

    public var label: String {
        switch self {
        case .selection: "Selection"
        case .layerMask: "Layer Mask"
        case .newLayer: "New Layer"
        case .newLayerWithMask: "New Layer with Layer Mask"
        case .newDocument: "New Document"
        }
    }

    /// Decontaminate Colors writes new pixels, so (as in Photoshop) it can't output a selection or
    /// change the layer's own mask.
    public var allowsDecontaminate: Bool { self == .newLayer || self == .newLayerWithMask || self == .newDocument }
}

/// Select and Mask's Properties. Sizes are canvas px at 100%.
public struct RefineEdgeSettings: Codable, Equatable, Hashable, Sendable {
    /// Edge Detection: half-width of the band whose alpha is recomputed from colour, px.
    public var radius: Double = 0
    /// Narrower along crisp edges, the full radius where the edge is soft or busy (hair).
    public var smartRadius = false
    /// Global Refinements. Smooth 0…100 rounds off a jagged outline.
    public var smooth: Double = 0
    /// Feather, px (a Gaussian).
    public var feather: Double = 0
    /// Contrast 0…100 %: hardens soft edges (100 = hard).
    public var contrast: Double = 0
    /// Shift Edge −100…100 %: moves the edge in or out.
    public var shiftEdge: Double = 0
    /// Output Settings.
    public var decontaminate = false
    /// Decontaminate amount 0…100 %.
    public var decontaminateAmount: Double = 50
    public var output: RefineOutput = .selection

    public init() {}

    public init(radius: Double = 0, smartRadius: Bool = false, smooth: Double = 0, feather: Double = 0, contrast: Double = 0,
                shiftEdge: Double = 0) {
        self.radius = radius; self.smartRadius = smartRadius; self.smooth = smooth
        self.feather = feather; self.contrast = contrast; self.shiftEdge = shiftEdge
    }

    enum CodingKeys: String, CodingKey {
        case radius, smartRadius, smooth, feather, contrast, shiftEdge, decontaminate, decontaminateAmount, output
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        func v<T: Decodable>(_ k: CodingKeys, _ d: T) -> T { ((try? c.decodeIfPresent(T.self, forKey: k)) ?? nil) ?? d }
        radius = v(.radius, 0); smartRadius = v(.smartRadius, false); smooth = v(.smooth, 0); feather = v(.feather, 0)
        contrast = v(.contrast, 0); shiftEdge = v(.shiftEdge, 0); decontaminate = v(.decontaminate, false)
        decontaminateAmount = v(.decontaminateAmount, 50); output = v(.output, .selection)
    }

    /// Clamped to Photoshop's ranges.
    public var clamped: RefineEdgeSettings {
        var s = self
        s.radius = min(max(radius, 0), 250)
        s.smooth = min(max(smooth, 0), 100)
        s.feather = min(max(feather, 0), 1000)
        s.contrast = min(max(contrast, 0), 100)
        s.shiftEdge = min(max(shiftEdge, -100), 100)
        s.decontaminateAmount = min(max(decontaminateAmount, 0), 100)
        return s
    }

    /// True when nothing would change the matte (the result is the input).
    public var changesNothing: Bool { radius <= 0 && smooth <= 0 && feather <= 0 && contrast <= 0 && shiftEdge == 0 }

    /// Shift Edge's distance in canvas px: ±100 % moves the edge by the radius (at least 3 px).
    public var shiftDistance: Double { shiftEdge / 100 * max(3, radius) }

    /// Smooth's blur, canvas px (100 rounds off about 25 px).
    public var smoothSigma: Double { smooth * 0.25 }
}

/// What the edge detection made: the recomputed matte and the area it worked on.
public struct RefineEdgeMatting: Sendable {
    /// The matte after edge detection, before the global refinements.
    public var alpha: SelectionMatte
    /// The refinement area (0…1): the radius band plus the Refine Edge Brush's strokes (Show Edge).
    public var band: SelectionMatte
}

public enum RefineEdge {
    /// The whole refinement on bitmaps of the same size. `scale` is bitmap px per canvas px (the
    /// settings are canvas px); `zone` is what the Refine Edge Brush painted (nil = nothing).
    public static func refine(image: RGBABitmap, matte: SelectionMatte, zone: SelectionMatte? = nil,
                              settings: RefineEdgeSettings, scale: Double = 1,
                              progress: ((Double) -> Void)? = nil) -> SelectionMatte {
        let s = settings.clamped
        let m = matting(image: image, matte: matte, zone: zone, radius: s.radius * scale, smart: s.smartRadius,
                        progress: progress.map { p in { p($0 * 0.85) } })
        let out = globalRefinements(m.alpha, settings: s, scale: scale)
        progress?(1)
        return out
    }

    // MARK: Edge detection

    /// The trimap's unknown area and the matte recomputed in it. `radius` is in bitmap px.
    public static func matting(image: RGBABitmap, matte input: SelectionMatte, zone: SelectionMatte?, radius: Double,
                               smart: Bool, progress: ((Double) -> Void)? = nil) -> RefineEdgeMatting {
        let w = image.width, h = image.height
        let matte = input.width == w && input.height == h ? input : input.resized(width: w, height: h)
        let zone = zone.map { $0.width == w && $0.height == h ? $0 : $0.resized(width: w, height: h) }
        let band = edgeBand(image: image, matte: matte, zone: zone, radius: radius, smart: smart)
        progress?(0.2)
        guard let box = band.bounds(threshold: 0.001) else { return RefineEdgeMatting(alpha: matte, band: band) }
        // the colours the band reads come from up to ~3 radii away
        let reach = max(4, radius, zoneReach(zone))
        let margin = Int((reach * 3 + 8).rounded(.up))
        let crop = box.insetBy(dx: -CGFloat(margin), dy: -CGFloat(margin)).intersection(CGRect(x: 0, y: 0, width: w, height: h)).integral
        let cx = Int(crop.minX), cy = Int(crop.minY), cw = Int(crop.width), ch = Int(crop.height)

        let col = Planes(image, x: cx, y: cy, w: cw, h: ch)
        let a0 = Plane(matte.values, fullWidth: w, x: cx, y: cy, w: cw, h: ch)
        let u = Plane(band.values, fullWidth: w, x: cx, y: cy, w: cw, h: ch)
        // known foreground and background: outside the band, (almost) fully in or out
        var kf = Plane(w: cw, h: ch), kb = Plane(w: cw, h: ch)
        for i in 0..<(cw * ch) where u.v[i] <= 0.001 {
            if a0.v[i] >= 0.95 { kf.v[i] = 1 } else if a0.v[i] <= 0.05 { kb.v[i] = 1 }
        }
        let (fg, _) = estimateColors(col, known: kf, reach: reach)
        progress?(0.45)
        let (bg, _) = estimateColors(col, known: kb, reach: reach)
        progress?(0.65)

        // alpha where each colour sits between its local foreground and background
        let fallback = a0.blurred(sigma: max(1, reach / 4))
        var est = a0
        for i in 0..<(cw * ch) where u.v[i] > 0.001 {
            let c = col.rgb(i), f = fg.rgb(i), b = bg.rgb(i)
            let d = f - b, dd = (d * d).sum()
            let proj = ((c - b) * d).sum() / (dd + 1e-5)
            let conf = dd / (dd + 0.006)
            let a = conf * min(1, max(0, proj)) + (1 - conf) * fallback.v[i]
            est.v[i] = a
        }
        // a guided filter lets the matte follow the picture's own edges
        let luma = col.luma
        let gf = guidedFilter(guide: luma, input: est, radius: max(1, Int((radius / 24).rounded())), eps: 2e-4)
        progress?(0.9)

        var out = matte
        out.values.withUnsafeMutableBufferPointer { o in
            for y in 0..<ch {
                for x in 0..<cw {
                    let i = y * cw + x, t = u.v[i]
                    guard t > 0.001 else { continue }
                    // tidy the near-0 / near-1 speckle the colour model leaves
                    var q = (gf.v[i] - 0.03) / 0.94
                    q = min(1, max(0, q))
                    let j = (cy + y) * w + cx + x
                    o[j] = a0.v[i] + t * (q - a0.v[i])
                }
            }
        }
        return RefineEdgeMatting(alpha: out, band: band)
    }

    /// How far the Refine Edge Brush's strokes are from known pixels, roughly (its widest stroke).
    static func zoneReach(_ zone: SelectionMatte?) -> Double {
        guard let zone, !zone.isEmpty else { return 0 }
        let d = SelectionMorphology.distance(zone) { $0 < 0.5 }
        return Double(d.max() ?? 0)
    }

    /// The unknown band (0…1): within `radius` px of the 50 % edge (scaled per place with Smart
    /// Radius), plus the zone.
    public static func edgeBand(image: RGBABitmap, matte: SelectionMatte, zone: SelectionMatte?, radius: Double,
                                smart: Bool) -> SelectionMatte {
        let w = matte.width, h = matte.height
        var band = SelectionMatte(width: w, height: h)
        if radius >= 0.5 {
            let dIn = SelectionMorphology.distance(matte) { $0 < 0.5 }      // inside: to the nearest outside pixel
            let dOut = SelectionMorphology.distance(matte) { $0 >= 0.5 }    // outside: to the nearest inside pixel
            let factor = smart ? smartFactor(image: image, matte: matte, radius: radius) : nil
            let big = Float(1e5)
            band.values.withUnsafeMutableBufferPointer { b in
                for i in 0..<(w * h) {
                    let inside = matte.values[i] >= 0.5
                    let d = inside ? dIn[i] : dOut[i]
                    guard d < big else { continue }
                    let r = Float(radius) * (factor?[i] ?? 1)
                    // distance from the edge, which sits half a pixel past the last inside pixel
                    b[i] = min(1, max(0, r - (d - 0.5) + 0.5))
                }
            }
        }
        if let zone {
            band.combine(zone, .add)
        }
        return band
    }

    /// Smart Radius: per pixel, the share of the radius to use (0.3 on a crisp straight edge, 1 on
    /// a soft or busy one), taken from the edge nearest it. Crisp = the picture's gradients along
    /// the edge agree in direction (coherent); hair and fur point every way.
    static func smartFactor(image: RGBABitmap, matte: SelectionMatte, radius: Double) -> [Float] {
        let w = image.width, h = image.height
        let col = Planes(image, x: 0, y: 0, w: w, h: h)
        let l = col.luma
        var gx = Plane(w: w, h: h), gy = Plane(w: w, h: h), gm = Plane(w: w, h: h)
        for y in 0..<h {
            for x in 0..<w {
                let i = y * w + x
                let dx = l.v[y * w + min(w - 1, x + 1)] - l.v[y * w + max(0, x - 1)]
                let dy = l.v[min(h - 1, y + 1) * w + x] - l.v[max(0, y - 1) * w + x]
                gx.v[i] = dx; gy.v[i] = dy; gm.v[i] = (dx * dx + dy * dy).squareRoot()
            }
        }
        let r = max(2, Int((radius / 3).rounded()))
        gx.box(r); gy.box(r); gm.box(r)
        // the factor at edge pixels, spread to the band around them
        var num = Plane(w: w, h: h), den = Plane(w: w, h: h)
        for y in 0..<h {
            for x in 0..<w {
                let i = y * w + x
                let inside = matte.values[i] >= 0.5
                var edge = false
                if x > 0, (matte.values[i - 1] >= 0.5) != inside { edge = true }
                if !edge, x < w - 1, (matte.values[i + 1] >= 0.5) != inside { edge = true }
                if !edge, y > 0, (matte.values[i - w] >= 0.5) != inside { edge = true }
                if !edge, y < h - 1, (matte.values[i + w] >= 0.5) != inside { edge = true }
                guard edge else { continue }
                let coh = (gx.v[i] * gx.v[i] + gy.v[i] * gy.v[i]).squareRoot() / (gm.v[i] + 1e-3)
                let busy = min(1, max(0, 1 - coh))
                num.v[i] = 0.3 + 0.7 * min(1, busy * 1.6)
                den.v[i] = 1
            }
        }
        let sigma = max(2, radius / 2)
        num = num.blurred(sigma: sigma); den = den.blurred(sigma: sigma)
        return (0..<(w * h)).map { den.v[$0] > 1e-4 ? min(1, max(0.3, num.v[$0] / den.v[$0])) : 1 }
    }

    // MARK: Global refinements

    /// Smooth, Feather, Contrast, then Shift Edge (Photoshop's order). `scale` = bitmap px per canvas px.
    public static func globalRefinements(_ a: SelectionMatte, settings s: RefineEdgeSettings, scale: Double = 1) -> SelectionMatte {
        var m = a
        if s.smooth > 0 { m = smooth(m, sigma: s.smoothSigma * scale) }
        if s.feather > 0 { m = SelectionMorphology.feather(m, radius: s.feather * scale) }
        if s.contrast > 0 { m = contrast(m, s.contrast) }
        if s.shiftEdge != 0 { m = shift(m, by: s.shiftDistance * scale) }
        return m
    }

    /// Rounds off a jagged outline: the hard shape is blurred and cut again at 50 % (with a pixel
    /// of anti-aliasing), where the edge is hard; soft areas (hair) keep their detail.
    public static func smooth(_ a: SelectionMatte, sigma: Double) -> SelectionMatte {
        guard sigma >= 0.3 else { return a }
        let w = a.width, h = a.height
        var hard = Plane(w: w, h: h), soft = Plane(w: w, h: h)
        for i in 0..<(w * h) {
            let v = a.values[i]
            hard.v[i] = v >= 0.5 ? 1 : 0
            soft.v[i] = 4 * v * (1 - v)
        }
        let hs = hard.blurred(sigma: sigma)
        let softness = soft.blurred(sigma: max(1, sigma))
        // slope of a blurred step at its middle is 1/(σ√2π): scale it back to about one pixel
        let gain = Float(max(1, sigma * 2.5066))
        var out = a
        for i in 0..<(w * h) {
            let sh = min(1, max(0, (hs.v[i] - 0.5) * gain + 0.5))
            let keep = min(1, max(0, 1 - 3 * softness.v[i]))
            out.values[i] = a.values[i] + keep * (sh - a.values[i])
        }
        return out
    }

    /// Contrast (0…100 %): steepens the edge about 50 %.
    public static func contrast(_ a: SelectionMatte, _ c: Double) -> SelectionMatte {
        guard c > 0 else { return a }
        let g = Float(1 / max(0.01, 1 - min(c, 100) / 100))
        var out = a
        for i in out.values.indices { out.values[i] = min(1, max(0, (out.values[i] - 0.5) * g + 0.5)) }
        return out
    }

    /// Shift Edge: moves the whole edge profile out (`d` > 0) or in by `d` px (a grey dilation /
    /// erosion, so soft edges keep their softness).
    public static func shift(_ a: SelectionMatte, by d: Double) -> SelectionMatte {
        guard abs(d) >= 0.05 else { return a }
        let grow = d > 0
        var src = Plane(w: a.width, h: a.height)
        for i in src.v.indices { src.v[i] = grow ? a.values[i] : 1 - a.values[i] }
        let r0 = Int(abs(d).rounded(.down)), t = Float(abs(d) - Double(r0))
        let lo = r0 > 0 ? src.maxFilter(r0) : src
        let hi = t > 0.01 ? src.maxFilter(r0 + 1) : lo
        var out = a
        for i in out.values.indices {
            let v = lo.v[i] + t * (hi.v[i] - lo.v[i])
            out.values[i] = grow ? v : 1 - v
        }
        return out
    }

    // MARK: Decontaminate Colors

    /// Replaces the colour fringe in the matte's soft edge with the subject's own colour (the
    /// background's contribution taken out, and nearby fully-selected colours where the edge is
    /// thin). `amount` 0…1. Returns the picture with new colours (alpha unchanged).
    public static func decontaminate(image: RGBABitmap, alpha: SelectionMatte, amount: Double,
                                     reach: Double = 8) -> RGBABitmap {
        var out = image
        out.pixels.withUnsafeMutableBufferPointer { p in
            decontaminate(width: image.width, height: image.height, alpha: alpha, amount: amount, reach: reach,
                          colors: { Planes(image, x: $0, y: $1, w: $2, h: $3) }) { i, n in
                let j = i * 4
                p[j] = UInt8(min(255, max(0, (n.x * 255).rounded())))
                p[j + 1] = UInt8(min(255, max(0, (n.y * 255).rounded())))
                p[j + 2] = UInt8(min(255, max(0, (n.z * 255).rounded())))
            }
        }
        return out
    }

    /// Decontaminate Colors on a float picture (a 16-bit or wide-gamut document's numbers, in its
    /// profile): the same as the 8-bit one, the new colours kept as floats.
    public static func decontaminate(colors image: CAImage, alpha: SelectionMatte, amount: Double, reach: Double = 8) -> CAImage {
        var out = image
        out.rgb.withUnsafeMutableBufferPointer { p in
            decontaminate(width: image.width, height: image.height, alpha: alpha, amount: amount, reach: reach,
                          colors: { Planes(image, x: $0, y: $1, w: $2, h: $3) }) { i, n in
                p[i * 3] = n.x; p[i * 3 + 1] = n.y; p[i * 3 + 2] = n.z
            }
        }
        // a CMYK or Lab document's numbers the same way: an edge takes the subject's own inks
        if let ink = image.ink {
            for black in ink.space.isLab ? [false] : [false, true] {
                var part = CAImage(width: image.width, height: image.height)
                for i in 0..<image.count { for c in 0..<3 { part.rgb[i * 3 + c] = ink.px[i * 4 + (black ? 3 : c)] } }
                decontaminate(width: image.width, height: image.height, alpha: alpha, amount: amount, reach: reach,
                              colors: { Planes(part, x: $0, y: $1, w: $2, h: $3) }) { i, n in
                    if black { out.ink?.px[i * 4 + 3] = n.x } else { for c in 0..<3 { out.ink?.px[i * 4 + c] = n[c] } }
                }
            }
        }
        return out
    }

    /// The shared work: `colors` gives a crop of the picture as planes, `write` takes each new
    /// colour (pixel index in the full picture).
    static func decontaminate(width w: Int, height h: Int, alpha: SelectionMatte, amount: Double, reach: Double,
                              colors: (Int, Int, Int, Int) -> Planes, write: (Int, SIMD3<Float>) -> Void) {
        let a = alpha.width == w && alpha.height == h ? alpha : alpha.resized(width: w, height: h)
        var soft = SelectionMatte(width: w, height: h)
        for i in 0..<(w * h) where a.values[i] > 0.002 && a.values[i] < 0.998 { soft.values[i] = 1 }
        guard amount > 0, let box = soft.bounds() else { return }
        let margin = Int((reach * 4 + 8).rounded(.up))
        let crop = box.insetBy(dx: -CGFloat(margin), dy: -CGFloat(margin)).intersection(CGRect(x: 0, y: 0, width: w, height: h)).integral
        let cx = Int(crop.minX), cy = Int(crop.minY), cw = Int(crop.width), ch = Int(crop.height)
        let col = colors(cx, cy, cw, ch)
        let ap = Plane(a.values, fullWidth: w, x: cx, y: cy, w: cw, h: ch)
        var kf = Plane(w: cw, h: ch), kb = Plane(w: cw, h: ch)
        for i in 0..<(cw * ch) {
            if ap.v[i] >= 0.98 { kf.v[i] = 1 } else if ap.v[i] <= 0.02 { kb.v[i] = 1 }
        }
        let (fg, _) = estimateColors(col, known: kf, reach: reach)
        let (bg, _) = estimateColors(col, known: kb, reach: reach)
        let k = Float(min(max(amount, 0), 1))
        for y in 0..<ch {
            for x in 0..<cw {
                let i = y * cw + x, al = ap.v[i]
                guard al > 0.002, al < 0.998 else { continue }
                let c = col.rgb(i), fe = fg.rgb(i), be = bg.rgb(i)
                // C = αF + (1 − α)B, solved for F where α carries enough of it
                var f = fe
                if al > 0.08 {
                    let solved = (c - (1 - al) * be) / al
                    let clampedSolved = SIMD3<Float>(min(1, max(0, solved.x)), min(1, max(0, solved.y)), min(1, max(0, solved.z)))
                    let t = min(1, max(0, (al - 0.08) / 0.5))
                    f = fe + t * (clampedSolved - fe)
                }
                write((cy + y) * w + cx + x, c + k * (f - c))
            }
        }
    }

    // MARK: Colour estimates

    /// The local mean colour of the `known` pixels around every pixel (normalised convolution,
    /// coarse to fine), on a reduced copy for speed. Returns the estimate and its weight.
    static func estimateColors(_ col: Planes, known: Plane, reach: Double) -> (Planes, Plane) {
        let f = min(8, max(2, Int(reach / 4)))
        let w = col.w, h = col.h
        let small = col.downsampled(f), ks = known.downsampled(f)
        let rs = reach / Double(f)
        var sigmas: [Double] = []
        var s = max(1.0, rs / 3)
        while sigmas.count < 4 { sigmas.append(s); if s >= rs * 3 { break }; s *= 2.5 }
        var est = Planes(w: small.w, h: small.h)
        var weight = Plane(w: small.w, h: small.h)
        for (n, sg) in sigmas.reversed().enumerated() {
            let d = ks.blurred(sigma: sg)
            let num = [small.r.times(ks).blurred(sigma: sg), small.g.times(ks).blurred(sigma: sg), small.b.times(ks).blurred(sigma: sg)]
            for i in 0..<(small.w * small.h) {
                guard d.v[i] > 1e-6 else { continue }
                let c = SIMD3<Float>(num[0].v[i], num[1].v[i], num[2].v[i]) / d.v[i]
                // the coarsest level fills everything; finer ones take over where they have support
                let t: Float = n == 0 ? 1 : min(1, d.v[i] / 0.15)
                est.r.v[i] += t * (c.x - est.r.v[i])
                est.g.v[i] += t * (c.y - est.g.v[i])
                est.b.v[i] += t * (c.z - est.b.v[i])
                weight.v[i] = max(weight.v[i], d.v[i])
            }
        }
        return (est.upsampled(f, w: w, h: h), weight.upsampled(f, w: w, h: h))
    }

    // MARK: Guided filter

    /// He et al.'s guided filter (grey guide): `input` smoothed so its edges follow `guide`'s.
    static func guidedFilter(guide I: Plane, input p: Plane, radius r: Int, eps: Float) -> Plane {
        let mI = I.boxed(r), mp = p.boxed(r)
        let cII = I.times(I).boxed(r), cIp = I.times(p).boxed(r)
        var a = Plane(w: I.w, h: I.h), b = Plane(w: I.w, h: I.h)
        for i in 0..<(I.w * I.h) {
            let varI = cII.v[i] - mI.v[i] * mI.v[i]
            let cov = cIp.v[i] - mI.v[i] * mp.v[i]
            a.v[i] = cov / (varI + eps)
            b.v[i] = mp.v[i] - a.v[i] * mI.v[i]
        }
        let ma = a.boxed(r), mb = b.boxed(r)
        var q = Plane(w: I.w, h: I.h)
        for i in 0..<(I.w * I.h) { q.v[i] = ma.v[i] * I.v[i] + mb.v[i] }
        return q
    }
}

// MARK: - Float planes

/// One float channel, row 0 at the top.
struct Plane: Sendable {
    var w: Int
    var h: Int
    var v: [Float]

    init(w: Int, h: Int, fill: Float = 0) { self.w = w; self.h = h; v = [Float](repeating: fill, count: max(0, w * h)) }

    init(w: Int, h: Int, v: [Float]) { precondition(v.count == w * h); self.w = w; self.h = h; self.v = v }

    /// A crop of a full-size array.
    init(_ full: [Float], fullWidth: Int, x: Int, y: Int, w: Int, h: Int) {
        self.w = w; self.h = h
        var out = [Float](repeating: 0, count: w * h)
        full.withUnsafeBufferPointer { f in
            for yy in 0..<h { for xx in 0..<w { out[yy * w + xx] = f[(y + yy) * fullWidth + x + xx] } }
        }
        v = out
    }

    func times(_ o: Plane) -> Plane {
        var p = self
        for i in p.v.indices { p.v[i] *= o.v[i] }
        return p
    }

    /// Box mean of radius `r`, edges clamped (separable sliding sums).
    mutating func box(_ r: Int) {
        guard r > 0, w > 0, h > 0 else { return }
        var tmp = [Float](repeating: 0, count: w * h)
        let k = 1 / Float(2 * r + 1)
        let (W, H) = (w, h)
        v.withUnsafeBufferPointer { s in
            tmp.withUnsafeMutableBufferPointer { t in
                for y in 0..<H {
                    let row = y * W
                    var acc: Float = 0
                    for i in -r...r { acc += s[row + min(W - 1, max(0, i))] }
                    for x in 0..<W {
                        t[row + x] = acc * k
                        acc += s[row + min(W - 1, x + r + 1)] - s[row + max(0, x - r)]
                    }
                }
            }
        }
        v.withUnsafeMutableBufferPointer { o in
            tmp.withUnsafeBufferPointer { t in
                for x in 0..<W {
                    var acc: Float = 0
                    for i in -r...r { acc += t[min(H - 1, max(0, i)) * W + x] }
                    for y in 0..<H {
                        o[y * W + x] = acc * k
                        acc += t[min(H - 1, y + r + 1) * W + x] - t[max(0, y - r) * W + x]
                    }
                }
            }
        }
    }

    func boxed(_ r: Int) -> Plane { var p = self; p.box(r); return p }

    /// About a Gaussian of `sigma` (three box passes).
    func blurred(sigma: Double) -> Plane {
        guard sigma > 0.2 else { return self }
        var p = self
        for r in SelectionMorphology.boxRadii(sigma: sigma, passes: 3) where r > 0 { p.box(r) }
        return p
    }

    /// Grey dilation over a (2r+1)² square (sliding maximum, linear time).
    func maxFilter(_ r: Int) -> Plane {
        guard r > 0 else { return self }
        func pass(_ src: [Float], _ n: Int, _ count: Int, _ stride: Int, _ step: Int) -> [Float] {
            var out = src
            var dq = [Int](repeating: 0, count: n)
            for line in 0..<count {
                let base = line * stride
                var head = 0, tail = 0
                // window [i − r, i + r]: push ahead to i + r, emit i
                var next = 0
                for i in 0..<n {
                    while next <= min(n - 1, i + r) {
                        let val = src[base + next * step]
                        while tail > head, src[base + dq[tail - 1] * step] <= val { tail -= 1 }
                        dq[tail] = next; tail += 1
                        next += 1
                    }
                    while dq[head] < i - r { head += 1 }
                    out[base + i * step] = src[base + dq[head] * step]
                }
            }
            return out
        }
        var p = self
        p.v = pass(p.v, w, h, w, 1)          // rows
        p.v = pass(p.v, h, w, 1, w)          // columns
        return p
    }

    /// Box-averaged down by `f`.
    func downsampled(_ f: Int) -> Plane {
        guard f > 1 else { return self }
        let sw = max(1, (w + f - 1) / f), sh = max(1, (h + f - 1) / f)
        var out = Plane(w: sw, h: sh)
        var cnt = [Float](repeating: 0, count: sw * sh)
        for y in 0..<h {
            let sy = y / f
            for x in 0..<w {
                let j = sy * sw + x / f
                out.v[j] += v[y * w + x]; cnt[j] += 1
            }
        }
        for j in out.v.indices where cnt[j] > 0 { out.v[j] /= cnt[j] }
        return out
    }

    /// Bilinear back up to `w × h` from a copy reduced by `f`.
    func upsampled(_ f: Int, w W: Int, h H: Int) -> Plane {
        guard f > 1 else { return self }
        var out = Plane(w: W, h: H)
        let ff = Float(f)
        for y in 0..<H {
            let fy = max(0, min(Float(h - 1), (Float(y) + 0.5) / ff - 0.5))
            let y0 = Int(fy), y1 = min(h - 1, y0 + 1), ty = fy - Float(y0)
            for x in 0..<W {
                let fx = max(0, min(Float(w - 1), (Float(x) + 0.5) / ff - 0.5))
                let x0 = Int(fx), x1 = min(w - 1, x0 + 1), tx = fx - Float(x0)
                let a = v[y0 * w + x0] * (1 - tx) + v[y0 * w + x1] * tx
                let b = v[y1 * w + x0] * (1 - tx) + v[y1 * w + x1] * tx
                out.v[y * W + x] = a * (1 - ty) + b * ty
            }
        }
        return out
    }
}

/// Three float planes (0…1, gamma-encoded as the picture is).
struct Planes: Sendable {
    var r: Plane, g: Plane, b: Plane
    var w: Int { r.w }
    var h: Int { r.h }

    init(w: Int, h: Int) { r = Plane(w: w, h: h); g = Plane(w: w, h: h); b = Plane(w: w, h: h) }
    init(r: Plane, g: Plane, b: Plane) { self.r = r; self.g = g; self.b = b }

    /// A crop of an RGBA picture.
    init(_ img: RGBABitmap, x: Int, y: Int, w: Int, h: Int) {
        var R = Plane(w: w, h: h), G = Plane(w: w, h: h), B = Plane(w: w, h: h)
        img.pixels.withUnsafeBufferPointer { p in
            for yy in 0..<h {
                for xx in 0..<w {
                    let j = ((y + yy) * img.width + x + xx) * 4, i = yy * w + xx
                    R.v[i] = Float(p[j]) / 255; G.v[i] = Float(p[j + 1]) / 255; B.v[i] = Float(p[j + 2]) / 255
                }
            }
        }
        r = R; g = G; b = B
    }

    /// A crop of a float picture.
    init(_ img: CAImage, x: Int, y: Int, w: Int, h: Int) {
        var R = Plane(w: w, h: h), G = Plane(w: w, h: h), B = Plane(w: w, h: h)
        img.rgb.withUnsafeBufferPointer { p in
            for yy in 0..<h {
                for xx in 0..<w {
                    let j = ((y + yy) * img.width + x + xx) * 3, i = yy * w + xx
                    R.v[i] = p[j]; G.v[i] = p[j + 1]; B.v[i] = p[j + 2]
                }
            }
        }
        r = R; g = G; b = B
    }

    func rgb(_ i: Int) -> SIMD3<Float> { SIMD3(r.v[i], g.v[i], b.v[i]) }

    var luma: Plane {
        var l = Plane(w: w, h: h)
        for i in l.v.indices { l.v[i] = 0.299 * r.v[i] + 0.587 * g.v[i] + 0.114 * b.v[i] }
        return l
    }

    func downsampled(_ f: Int) -> Planes { Planes(r: r.downsampled(f), g: g.downsampled(f), b: b.downsampled(f)) }
    func upsampled(_ f: Int, w W: Int, h H: Int) -> Planes {
        Planes(r: r.upsampled(f, w: W, h: H), g: g.upsampled(f, w: W, h: H), b: b.upsampled(f, w: W, h: H))
    }
}
