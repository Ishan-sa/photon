import CoreImage
import Foundation

/// Lens Corrections, like Lightroom's panel.
public struct LensParams: Codable, Equatable, Hashable, Sendable {
    /// RAW only: let the RAW decoder apply the camera's lens correction, where it supports it.
    /// Off means the decoder's own correction is switched off too (see `SourceImage.image`).
    /// On by default: Apple's RAW decoder has always applied it, so unedited RAWs keep their look.
    public var profile = true
    /// The profile's Vignetting amount (0…200; 100 = the profile's own): the light the lens loses towards
    /// the corners, where the RAW says how much (`LensShading`). Edits saved before Photon had it say
    /// nothing about it and read as 0, so they keep their look.
    public var profileVignetting: Double = 100
    /// Remove colour fringes along high-contrast edges.
    public var removeChromaticAberration = false
    /// −100 (fix pincushion) … 100 (fix barrel).
    public var distortion: Double = 0
    /// −100 (darken corners) … 100 (brighten corners): undo lens vignetting before the crop.
    public var vignetting: Double = 0
    /// 0…100: how far the vignetting correction reaches in from the corners.
    public var vignettingMidpoint: Double = 50

    // Manual ▸ Defringe, as in Lightroom: how strongly purple and green fringes go (0…20), and
    // which hues count as one (0…100 along each strip, `LensFringe`).
    public var purpleAmount: Double = 0
    public var purpleHueLow: Double = 30
    public var purpleHueHigh: Double = 70
    public var greenAmount: Double = 0
    public var greenHueLow: Double = 40
    public var greenHueHigh: Double = 60
    // Manual ▸ Chromatic Aberration (Lightroom had these up to version 3): resizes the red or the
    // blue channel (−100…100), for red/cyan (or orange) and blue/yellow edges that get wider towards the corners.
    public var redCyan: Double = 0
    public var blueYellow: Double = 0
    public init() {}

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        profile = (try? c.decodeIfPresent(Bool.self, forKey: .profile)) ?? true
        profileVignetting = (try? c.decodeIfPresent(Double.self, forKey: .profileVignetting)) ?? 0
        removeChromaticAberration = (try? c.decodeIfPresent(Bool.self, forKey: .removeChromaticAberration)) ?? false
        distortion = (try? c.decodeIfPresent(Double.self, forKey: .distortion)) ?? 0
        vignetting = (try? c.decodeIfPresent(Double.self, forKey: .vignetting)) ?? 0
        vignettingMidpoint = (try? c.decodeIfPresent(Double.self, forKey: .vignettingMidpoint)) ?? 50
        func d(_ k: CodingKeys, _ v: Double) -> Double { (try? c.decodeIfPresent(Double.self, forKey: k)) ?? v }
        purpleAmount = d(.purpleAmount, 0); purpleHueLow = d(.purpleHueLow, 30); purpleHueHigh = d(.purpleHueHigh, 70)
        greenAmount = d(.greenAmount, 0); greenHueLow = d(.greenHueLow, 40); greenHueHigh = d(.greenHueHigh, 60)
        redCyan = d(.redCyan, 0); blueYellow = d(.blueYellow, 0)
    }

    /// The lens settings in a preset: one saved before the profile had a Vignetting amount leaves it at
    /// the profile's own, so putting it on a photo doesn't turn the correction off.
    static func inPreset<K: CodingKey>(_ c: KeyedDecodingContainer<K>, _ key: K) -> LensParams {
        guard var p = try? c.decodeIfPresent(LensParams.self, forKey: key) else { return LensParams() }
        if let n = try? c.nestedContainer(keyedBy: CodingKeys.self, forKey: key), !n.contains(.profileVignetting) { p.profileVignetting = 100 }
        return p
    }

    /// The Vignetting amount the decoder gives back: none with the profile off.
    public var shading: Double { profile ? profileVignetting : 0 }

    public var isDefault: Bool { self == LensParams() }
}

/// Runs right after the photo is decoded and turned, before noise reduction and tone, so it works
/// on the lens's own light. (The RAW profile is applied in `SourceImage`.)
///
/// Order: the red and blue channels are lined up, fringes are removed, then vignetting is undone in sensor
/// positions, then the distortion warp moves everything. Every position is measured from the
/// image centre in units of the half-diagonal, so a preview proxy and the full-resolution export
/// match.
public enum Lens {
    /// Strongest distortion coefficient (at ±100). Radial model: a pixel at normalised radius r
    /// reads the source at r·(1 + k·r²); corners sit at r = 1. Below 1/3 the map stays monotonic.
    static let maxK = 0.25
    /// Strongest vignetting correction at the corners, in stops (at ±100).
    static let maxStops = 2.0

    /// `scale` = this image's pixels per full-resolution pixel (preview proxies are below 1), used
    /// for the fringe search radius. Fringes are a few sensor pixels wide.
    public static func apply(_ img: CIImage, _ p: LensParams, scale: CGFloat = 1) -> CIImage {
        guard !p.isDefault, !img.extent.isInfinite, img.extent.width >= 2, img.extent.height >= 2 else { return img }
        var out = img
        if p.redCyan != 0 || p.blueYellow != 0 { out = LensFringe.align(out, redCyan: p.redCyan, blueYellow: p.blueYellow) }
        if p.removeChromaticAberration { out = defringe(out, scale: scale) }
        if p.purpleAmount > 0 || p.greenAmount > 0 { out = LensFringe.defringe(out, p, scale: scale) }
        if p.vignetting != 0 { out = vignette(out, amount: p.vignetting, midpoint: p.vignettingMidpoint) }
        if p.distortion != 0 { out = distort(out, amount: p.distortion) }
        return out
    }

    // MARK: Distortion

    /// −100…100 → k. Positive fixes barrel (k < 0 pulls the corners out), negative fixes pincushion.
    static func coefficient(_ amount: Double) -> Double { -min(100, max(-100, amount)) / 100 * maxK }

    /// The zoom that fills the frame: the largest source scale `s` for which every output pixel
    /// reads from inside the photo, so no empty edges appear (like Lightroom's Constrain Crop).
    /// Positions are in pixels from the centre; pixel centres span ±(w/2 − ½).
    static func fillScale(k: Double, width w: Double, height h: Double) -> Double {
        let ax = max(0.5, w / 2 - 0.5), ay = max(0.5, h / 2 - 0.5)
        let invR2 = 4 / (w * w + h * h)
        var worst = 0.0
        let n = 64
        for j in 0...n {
            for i in 0...n {
                let x = ax * (2 * Double(i) / Double(n) - 1), y = ay * (2 * Double(j) / Double(n) - 1)
                let f = 1 + k * (x * x + y * y) * invR2
                worst = max(worst, abs(x * f) / ax, abs(y * f) / ay)
            }
        }
        return worst > 0 ? 1 / worst : 1
    }

    /// Radial barrel / pincushion correction, scaled to fill, Catmull-Rom sampled.
    static func distort(_ img: CIImage, amount: Double) -> CIImage {
        let ext = img.extent
        let k = coefficient(amount)
        let w = Double(ext.width), h = Double(ext.height)
        let s = fillScale(k: k, width: w, height: h)
        let cx = Double(ext.midX), cy = Double(ext.midY)
        let invR2 = 4 / (w * w + h * h)
        // output position → source position, for the region of interest
        func map(_ x: Double, _ y: Double) -> CGPoint {
            let dx = x - cx, dy = y - cy
            let f = s * (1 + k * (dx * dx + dy * dy) * invR2)
            return CGPoint(x: cx + dx * f, y: cy + dy * f)
        }
        let roi: CIKernelROICallback = { _, r in
            // the map is monotonic along each axis, so the source box of a tile comes from its
            // outline plus the centre lines inside it (where |x| or |y| can peak)
            var xs: [Double] = [], ys: [Double] = []
            let n = 8
            for i in 0...n {
                let t = Double(i) / Double(n)
                xs.append(Double(r.minX) + t * Double(r.width)); ys.append(Double(r.minY) + t * Double(r.height))
            }
            if Double(r.minX) < cx && cx < Double(r.maxX) { xs.append(cx) }
            if Double(r.minY) < cy && cy < Double(r.maxY) { ys.append(cy) }
            var box = CGRect.null
            for x in xs { for y in ys { box = box.union(CGRect(origin: map(x, y), size: .zero)) } }
            let m = 3 + 0.02 * max(box.width, box.height)
            return box.insetBy(dx: -m, dy: -m).intersection(ext.insetBy(dx: -4, dy: -4))
        }
        let out = LensKernels.general("lensDistort").apply(
            extent: ext, roiCallback: roi,
            arguments: [img.clampedToExtent(), CIVector(x: CGFloat(cx), y: CGFloat(cy)), invR2, k, s,
                        CIVector(cgRect: ext)])
        return out?.cropped(to: ext) ?? img
    }

    // MARK: Vignetting

    /// −100…100 → stops at the corners; midpoint 0…100 → falloff exponent (higher = only the corners).
    static func vignetteExponent(_ midpoint: Double) -> Double { pow(8, min(100, max(0, midpoint)) / 100) }

    static func vignette(_ img: CIImage, amount: Double, midpoint: Double) -> CIImage {
        let ext = img.extent
        let stops = min(100, max(-100, amount)) / 100 * maxStops
        let invR = 2 / Double(hypot(ext.width, ext.height))
        let out = LensKernels.general("lensVignette").apply(
            extent: ext, roiCallback: { _, r in r },
            arguments: [img, CIVector(x: ext.midX, y: ext.midY), invR, stops, vignetteExponent(midpoint)])
        return out?.cropped(to: ext) ?? img
    }

    // MARK: Chromatic aberration

    /// Removes colour fringes (purple/green halos and lateral red/cyan, blue/yellow) where the local
    /// brightness range is high, keeping colours that belong to either side of the edge.
    static func defringe(_ img: CIImage, scale: CGFloat) -> CIImage {
        let ext = img.extent
        let step = max(1, 1.5 * scale)
        let reach = 3 * step + 2
        let out = LensKernels.general("lensDefringe").apply(
            extent: ext, roiCallback: { _, r in r.insetBy(dx: -reach, dy: -reach) },
            arguments: [img.clampedToExtent(), step, CIVector(cgRect: ext)])
        return out?.cropped(to: ext) ?? img
    }
}

enum LensKernels {
    static let source = """
    #include <CoreImage/CoreImage.h>
    using namespace metal;

    constant float3 LUM = float3(0.2126, 0.7152, 0.0722);
    // sign-preserving, so colours outside sRGB (negative channels) survive
    static float3 enc(float3 c) { return sign(c) * pow(abs(c), float3(1.0 / 2.2)); }
    static float3 dec(float3 p) { return sign(p) * pow(abs(p), float3(2.2)); }

    static float4 catmull(float t) {
        float t2 = t * t, t3 = t2 * t;
        return float4(-0.5 * t3 + t2 - 0.5 * t,
                       1.5 * t3 - 2.5 * t2 + 1.0,
                      -1.5 * t3 + 2.0 * t2 + 0.5 * t,
                       0.5 * t3 - 0.5 * t2);
    }

    // Radial distortion: the output pixel at d from the centre reads the source at
    // centre + d·s·(1 + k·r²), r = |d| / half-diagonal. Catmull-Rom bicubic, clamped to the
    // 2×2 neighbours so sharp edges don't ring. bounds = source x, y, w, h.
    [[stitchable]] float4 lensDistort(coreimage::sampler src, float2 centre, float invR2, float k, float s,
                                      float4 bounds, coreimage::destination dest) {
        float2 dc = dest.coord();
        // Core Image can evaluate a kernel past its crop once the result is scaled or moved;
        // nothing exists outside the photo
        if (dc.x < bounds.x || dc.y < bounds.y || dc.x > bounds.x + bounds.z || dc.y > bounds.y + bounds.w) return float4(0.0);
        float2 d = dc - centre;
        float2 q = centre + d * (s * (1.0 + k * dot(d, d) * invR2));
        float2 lo = bounds.xy + 0.5, hi = bounds.xy + bounds.zw - 0.5;
        q = clamp(q, lo, hi);
        float2 p = q - 0.5;
        float2 f = fract(p);
        float2 base = floor(p) + 0.5;
        float4 wx = catmull(f.x), wy = catmull(f.y);
        float4 acc = float4(0.0), mn = float4(1e9), mx = float4(-1e9);
        for (int j = 0; j < 4; j++) {
            float4 row = float4(0.0);
            for (int i = 0; i < 4; i++) {
                float4 c = src.sample(src.transform(clamp(base + float2(float(i - 1), float(j - 1)), lo, hi)));
                row += c * wx[i];
                if ((i == 1 || i == 2) && (j == 1 || j == 2)) { mn = min(mn, c); mx = max(mx, c); }
            }
            acc += row * wy[j];
        }
        return clamp(acc, mn, mx);
    }

    // Undo lens vignetting: an exposure gain that grows towards the corners, in linear light so
    // colours keep their balance. r = distance from the centre / half-diagonal (1 at the corners).
    [[stitchable]] float4 lensVignette(coreimage::sample_t s, float2 centre, float invR, float stops, float expo,
                                       coreimage::destination dest) {
        float r = min(length(dest.coord() - centre) * invR, 1.0);
        float g = exp2(stops * pow(r, expo));
        return float4(s.rgb * g, s.a);
    }

    static float hueOf(float3 c) {
        float mx = max(c.r, max(c.g, c.b)), mn = min(c.r, min(c.g, c.b)), d = mx - mn, h = 0.0;
        if (d < 1e-5) return -1.0;
        if (mx == c.r) h = (c.g - c.b) / d + (c.g < c.b ? 6.0 : 0.0);
        else if (mx == c.g) h = (c.b - c.r) / d + 2.0;
        else h = (c.r - c.g) / d + 4.0;
        return h * 60.0;
    }

    // How purple (violet…magenta) or fringe-green a hue is, 0…1: the axial fringes lenses
    // make around highlights.
    static float fringeHue(float h) {
        if (h < 0.0) return 0.0;
        float purple = smoothstep(245.0, 268.0, h) * (1.0 - smoothstep(318.0, 340.0, h));
        float green = smoothstep(80.0, 100.0, h) * (1.0 - smoothstep(140.0, 160.0, h));
        return max(purple, green);
    }

    // Remove colour fringes along high-contrast edges. Around each pixel the darkest and the
    // brightest neighbours stand for the two sides of the edge; a pixel in between should carry
    // a blend of their colours. Colour that neither side has (purple/green halos, the red/cyan
    // and blue/yellow of lateral CA) is a fringe and is pulled to that blend. A coloured object is
    // one of the two sides, so its own colour, right up to its edge, stays. Brightness is never
    // changed.
    [[stitchable]] float4 lensDefringe(coreimage::sampler src, float step, float4 bounds, coreimage::destination dest) {
        float2 dc = dest.coord();
        if (dc.x < bounds.x || dc.y < bounds.y || dc.x > bounds.x + bounds.z || dc.y > bounds.y + bounds.w) return float4(0.0);
        float4 c = src.sample(src.transform(dc));
        float3 p = enc(c.rgb);
        float Y0 = dot(p, LUM);
        float3 C0 = p - Y0;
        float lo = Y0, hi = Y0;
        for (int y = -3; y <= 3; y++) {
            for (int x = -3; x <= 3; x++) {
                if (x * x + y * y > 10) continue;
                float Y = dot(enc(src.sample(src.transform(dc + float2(x, y) * step)).rgb), LUM);
                lo = min(lo, Y); hi = max(hi, Y);
            }
        }
        float range = hi - lo;
        // purple and green halos are trusted as fringes at gentler edges than other colours
        float edge = max(smoothstep(0.15, 0.35, range), fringeHue(hueOf(p)) * smoothstep(0.08, 0.25, range));
        if (edge <= 0.0 || length(C0) < 1e-4) return c;
        // the colour of each side: neighbours in the darkest / brightest tenth of the range
        float3 cl = float3(0.0), ch = float3(0.0);
        float wl = 0.0, wh = 0.0;
        for (int y = -3; y <= 3; y++) {
            for (int x = -3; x <= 3; x++) {
                if (x * x + y * y > 10) continue;
                float3 n = enc(src.sample(src.transform(dc + float2(x, y) * step)).rgb);
                float Y = dot(n, LUM);
                float t = (Y - lo) / range;
                float a = 1.0 - smoothstep(0.04, 0.12, t), b = smoothstep(0.88, 0.96, t);
                cl += (n - Y) * a; wl += a;
                ch += (n - Y) * b; wh += b;
            }
        }
        cl /= max(wl, 1e-4); ch /= max(wh, 1e-4);
        float t0 = clamp((Y0 - lo) / range, 0.0, 1.0);
        float3 Ce = mix(cl, ch, t0);
        // only ever take colour away: keep the expected hue but no more chroma than the pixel had
        float le = length(Ce), l0 = length(C0);
        if (le > l0) Ce *= l0 / le;
        return float4(dec(Y0 + mix(C0, Ce, edge)), c.a);
    }

    // How much a hue belongs to lo…hi (degrees), with a soft edge.
    static float inHues(float h, float lo, float hi) {
        return h < 0.0 ? 0.0 : smoothstep(lo - 12.0, lo, h) * (1.0 - smoothstep(hi, hi + 12.0, h));
    }

    // Manual Defringe: near an edge between dark and light, colour in the chosen hues fades to the
    // colour of the two sides without those hues in them (grey when they have nothing else).
    // purple / green: strength 0…1, first hue, last hue (degrees), reach in pixels.
    [[stitchable]] float4 lensFringe(coreimage::sampler src, float4 purple, float4 green, float4 bounds, coreimage::destination dest) {
        float2 dc = dest.coord();
        if (dc.x < bounds.x || dc.y < bounds.y || dc.x > bounds.x + bounds.z || dc.y > bounds.y + bounds.w) return float4(0.0);
        float4 c = src.sample(src.transform(dc));
        float3 p = enc(c.rgb);
        float h = hueOf(p);
        float wp = purple.x * inHues(h, purple.y, purple.z), wg = green.x * inHues(h, green.y, green.z);
        if (max(wp, wg) <= 0.0) return c;
        float amount = wp >= wg ? purple.x : green.x, reach = wp >= wg ? purple.w : green.w;
        float Y0 = dot(p, LUM), lo = Y0, hi = Y0, w = 0.0;
        float3 other = float3(0.0);
        for (int y = -4; y <= 4; y++) {
            for (int x = -4; x <= 4; x++) {
                if (x * x + y * y > 17) continue;
                float3 n = enc(src.sample(src.transform(dc + float2(x, y) * (reach / 4.0))).rgb);
                float Y = dot(n, LUM), hn = hueOf(n);
                lo = min(lo, Y); hi = max(hi, Y);
                float k = 1.0 - max(purple.x > 0.0 ? inHues(hn, purple.y, purple.z) : 0.0, green.x > 0.0 ? inHues(hn, green.y, green.z) : 0.0);
                other += (n - Y) * k; w += k;
            }
        }
        // A fringe is a thin line; something purple or green carries on. Look three times as far:
        // a line fills little of that disc, the edge of a thing about half of it.
        float2 hues = wp >= wg ? purple.yz : green.yz;
        float same = 0.0;
        for (int i = 0; i < 40; i++) {
            float r = 3.0 * reach * sqrt((float(i) + 0.5) / 40.0), a = float(i) * 2.399963;
            float3 n = enc(src.sample(src.transform(dc + r * float2(cos(a), sin(a)))).rgb);
            float mx = max(n.r, max(n.g, n.b)), mn = min(n.r, min(n.g, n.b));
            same += inHues(hueOf(n), hues.x, hues.y) * smoothstep(0.03, 0.10, mx - mn);
        }
        float thing = smoothstep(0.26, 0.38, same / 40.0);
        // a higher amount trusts gentler edges
        float t = mix(0.4, 0.12, amount);
        float edge = smoothstep(t * 0.5, t, hi - lo);
        float3 C0 = p - Y0, Ce = w > 0.5 ? other / w : float3(0.0);
        float le = length(Ce), l0 = length(C0);
        if (le > l0 * 0.5) Ce *= l0 * 0.5 / max(le, 1e-5);
        return float4(dec(Y0 + mix(C0, Ce, max(wp, wg) * edge * (1.0 - thing))), c.a);
    }

    // Red and blue read at a slightly different size from green (scale.x, scale.y), from the centre.
    [[stitchable]] float4 lensAlign(coreimage::sampler src, float2 centre, float2 scale, float4 bounds, coreimage::destination dest) {
        float2 dc = dest.coord(), d = dc - centre, lo = bounds.xy + 0.5, hi = bounds.xy + bounds.zw - 0.5;
        float4 c = src.sample(src.transform(dc));
        c.r = src.sample(src.transform(clamp(centre + d * scale.x, lo, hi))).r;
        c.b = src.sample(src.transform(clamp(centre + d * scale.y, lo, hi))).b;
        return c;
    }
    """

    /// Each kernel is compiled from its own tagged copy of the source (see `DetailKernels`).
    nonisolated(unsafe) private static var compiled: [String: CIKernel] = [:]
    private static let lock = NSLock()

    static func general(_ name: String) -> CIKernel {
        lock.lock(); defer { lock.unlock() }
        if let k = compiled[name] { return k }
        do {
            let ks = try CIKernel.kernels(withMetalString: "// photon lens kernel: \(name)\n" + source)
            guard let k = ks.first(where: { $0.name == name }) else { fatalError("No kernel named \(name)") }
            compiled[name] = k
            return k
        } catch {
            fatalError("Lens kernels failed to compile: \(error)")
        }
    }
}
