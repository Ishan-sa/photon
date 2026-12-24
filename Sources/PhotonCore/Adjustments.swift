import CoreImage
import CoreImage.CIFilterBuiltins

/// Metal kernels for adjustment layers and masks. Inputs are linear light (Core Image's working
/// space); colour work happens on gamma-2.2 values like Photoshop's sRGB numbers.
enum AdjustKernels {
    static let source = """
    #include <CoreImage/CoreImage.h>
    using namespace metal;

    constant float3 LUM = float3(0.2126, 0.7152, 0.0722);
    static float3 enc(float3 c) { return pow(max(c, 0.0), float3(1.0 / 2.2)); }
    static float3 dec(float3 p) { return pow(max(p, 0.0), float3(2.2)); }

    static float lut1(coreimage::sampler lut, float v, int ch) {
        float n = lut.size().x;
        float x = clamp(v, 0.0, 1.0) * (n - 1.0) + 0.5;
        float4 s = lut.sample(lut.transform(float2(x, 0.5)));
        return ch == 0 ? s.r : ch == 1 ? s.g : ch == 2 ? s.b : s.a;
    }

    // Per-channel LUT (r, g, b) followed by the master LUT (a). Used by Levels, Curves,
    // Brightness/Contrast, Posterize, Invert.
    [[stitchable]] float4 lutRGB(coreimage::sampler src, coreimage::sampler lut) {
        float4 s = src.sample(src.coord());
        float3 p = enc(s.rgb);
        float3 q = float3(lut1(lut, p.r, 0), lut1(lut, p.g, 1), lut1(lut, p.b, 2));
        q = float3(lut1(lut, q.r, 3), lut1(lut, q.g, 3), lut1(lut, q.b, 3));
        return float4(dec(q), s.a);
    }

    // Luminance → colour LUT. Used by Gradient Map and Threshold.
    [[stitchable]] float4 lumaLUT(coreimage::sampler src, coreimage::sampler lut) {
        float4 s = src.sample(src.coord());
        float L = clamp(dot(enc(s.rgb), LUM), 0.0, 1.0);
        float n = lut.size().x;
        float4 c = lut.sample(lut.transform(float2(L * (n - 1.0) + 0.5, 0.5)));
        return float4(dec(c.rgb), s.a);
    }

    [[stitchable]] float4 exposureAdj(coreimage::sample_t s, float ev, float offset, float gamma) {
        float3 c = s.rgb * exp2(ev) + offset;
        c = sign(c) * pow(abs(c), float3(1.0 / gamma));
        return float4(c, s.a);
    }

    static float3 rgb2hsl(float3 c) {
        float mx = max(c.r, max(c.g, c.b)), mn = min(c.r, min(c.g, c.b));
        float l = (mx + mn) * 0.5, d = mx - mn, h = 0.0, s = 0.0;
        if (d > 1e-5) {
            s = l > 0.5 ? d / (2.0 - mx - mn) : d / (mx + mn);
            if (mx == c.r) h = (c.g - c.b) / d + (c.g < c.b ? 6.0 : 0.0);
            else if (mx == c.g) h = (c.b - c.r) / d + 2.0;
            else h = (c.r - c.g) / d + 4.0;
            h *= 60.0;
        }
        return float3(h, s, l);
    }
    static float hue2rgb(float p, float q, float t) {
        t = fract(t);
        if (t < 1.0 / 6.0) return p + (q - p) * 6.0 * t;
        if (t < 0.5) return q;
        if (t < 2.0 / 3.0) return p + (q - p) * (2.0 / 3.0 - t) * 6.0;
        return p;
    }
    static float3 hsl2rgb(float3 hsl) {
        float h = hsl.x / 360.0, s = hsl.y, l = hsl.z;
        if (s <= 0.0) return float3(l);
        float q = l < 0.5 ? l * (1.0 + s) : l + s - l * s, p = 2.0 * l - q;
        return float3(hue2rgb(p, q, h + 1.0 / 3.0), hue2rgb(p, q, h), hue2rgb(p, q, h - 1.0 / 3.0));
    }
    // Weight of hue h (degrees) in a range: w.x is where it starts to fade in, w.yzw how far on from there it is in
    // full, stops being in full and has faded out (HueSaturation.weight).
    static float rangeWeight(float h, float4 w) {
        float x = fmod(h - w.x + 720.0, 360.0);
        if (x < w.y) return x / w.y;
        if (x <= w.z) return 1.0;
        return x < w.w ? (w.w - x) / (w.w - w.z) : 0.0;
    }
    static float3 applyLight(float3 c, float l) {
        return l >= 0.0 ? c + (1.0 - c) * l : c * (1.0 + l);
    }

    // master = (hue°, sat, light) in −1…1 (hue in degrees); r0..r5 per colour range.
    [[stitchable]] float4 hueSat(coreimage::sample_t s, float3 master, float3 r0, float3 r1, float3 r2,
                                 float3 r3, float3 r4, float3 r5, float4 w0, float4 w1, float4 w2, float4 w3,
                                 float4 w4, float4 w5, float colorize) {
        float3 p = clamp(enc(s.rgb), 0.0, 1.0);
        float3 hsl = rgb2hsl(p);
        if (colorize > 0.5) {
            float3 g = float3(dot(p, LUM));
            float3 c = hsl2rgb(float3(master.x < 0.0 ? master.x + 360.0 : master.x, clamp(master.y, 0.0, 1.0), 0.5));
            float3 t = g * 2.0 * c;                       // tint mids towards the hue
            t = mix(t, 1.0 - 2.0 * (1.0 - g) * (1.0 - c), step(0.5, g));
            t = applyLight(t, master.z);
            return float4(dec(t), s.a);
        }
        float3 rs[6] = { r0, r1, r2, r3, r4, r5 };
        float4 ws[6] = { w0, w1, w2, w3, w4, w5 };
        // Greys belong to no colour range, and a pixel only as far as it has colour: a range's lightness moves the
        // colour in a pixel and leaves the grey under it (measured on a Photoshop file, within rounding).
        float mx = max(p.r, max(p.g, p.b)), mn = min(p.r, min(p.g, p.b));
        float3 only = float3(0.0);
        if (mx - mn > 1e-5) { for (int i = 0; i < 6; i++) { only += rs[i] * rangeWeight(hsl.x, ws[i]); } }
        float3 d = float3(master.xy + only.xy, master.z);
        hsl.x = fmod(hsl.x + d.x + 360.0, 360.0);
        hsl.y = clamp(d.y >= 0.0 ? hsl.y * (1.0 + d.y * 1.5) : hsl.y * (1.0 + d.y), 0.0, 1.0);
        float3 q = hsl2rgb(hsl);
        float l = clamp(only.z, -1.0, 1.0);
        if (l < 0.0) { float grey = min(mn, min(q.r, min(q.g, q.b))); q = grey + (q - grey) * (1.0 + l); }
        else if (l > 0.0) { float top = max(mx, max(q.r, max(q.g, q.b))); q += (top - q) * l; }
        q = applyLight(q, d.z);
        return float4(dec(q), s.a);
    }

    // sh/mid/hi = (cyan–red, magenta–green, yellow–blue) in −1…1.
    [[stitchable]] float4 colorBalance(coreimage::sample_t s, float3 sh, float3 mid, float3 hi, float preserve) {
        float3 p = clamp(enc(s.rgb), 0.0, 1.0);
        float L = dot(p, LUM);
        float ws = 1.0 - smoothstep(0.0, 0.55, L), wh = smoothstep(0.45, 1.0, L);
        float wm = clamp(1.0 - ws - wh, 0.0, 1.0);
        float3 q = p + (sh * ws * 0.25 + mid * wm * 0.3 + hi * wh * 0.25) * (1.0 - abs(p * 2.0 - 1.0) * 0.5);
        q = clamp(q, 0.0, 1.0);
        if (preserve > 0.5) { float Lq = dot(q, LUM); if (Lq > 1e-4) q = clamp(q * (L / Lq), 0.0, 1.0); }
        return float4(dec(q), s.a);
    }

    // w0..w5 = weights for reds, yellows, greens, cyans, blues, magentas (fractions).
    [[stitchable]] float4 blackWhite(coreimage::sample_t s, float3 wPrim, float3 wSec, float4 tint) {
        float3 p = clamp(enc(s.rgb), 0.0, 1.0);
        float mx = max(p.r, max(p.g, p.b)), mn = min(p.r, min(p.g, p.b));
        float md = p.r + p.g + p.b - mx - mn;
        // primary = the largest channel (R, G or B); secondary = the two largest (Y, C or M)
        float prim = p.r >= p.g && p.r >= p.b ? wPrim.x : (p.g >= p.b ? wPrim.y : wPrim.z);
        float sec;
        if (p.b <= p.r && p.b <= p.g) sec = wSec.x;        // R+G = yellow
        else if (p.r <= p.g && p.r <= p.b) sec = wSec.y;   // G+B = cyan
        else sec = wSec.z;                                 // R+B = magenta
        float g = clamp(mn + (md - mn) * sec + (mx - md) * prim, 0.0, 1.0);
        float3 q = float3(g);
        if (tint.a > 0.5) {
            float tl = dot(tint.rgb, LUM);
            q = clamp(g + (tint.rgb - tl) * 4.0 * g * (1.0 - g), 0.0, 1.0);
        }
        return float4(dec(q), s.a);
    }

    [[stitchable]] float4 photoFilter(coreimage::sample_t s, float3 color, float density, float preserve) {
        float3 p = clamp(enc(s.rgb), 0.0, 1.0);
        float L = dot(p, LUM);
        float3 q = p * mix(float3(1.0), color, density);
        if (preserve > 0.5) { float Lq = dot(q, LUM); if (Lq > 1e-4) q = clamp(q * (L / Lq), 0.0, 1.0); }
        return float4(dec(q), s.a);
    }

    [[stitchable]] float4 channelMixer(coreimage::sample_t s, float4 r, float4 g, float4 b) {
        float3 p = enc(s.rgb);
        float3 q = float3(dot(r.rgb, p) + r.a, dot(g.rgb, p) + g.a, dot(b.rgb, p) + b.a);
        return float4(dec(clamp(q, 0.0, 1.0)), s.a);
    }

    // Each target: (cyan, magenta, yellow, black) in −1…1. Order: R Y G C B M W N K.
    [[stitchable]] float4 selectiveColor(coreimage::sample_t s, float4 tR, float4 tY, float4 tG, float4 tC,
                                         float4 tB, float4 tM, float4 tW, float4 tN, float4 tK, float absolute) {
        float3 p = clamp(enc(s.rgb), 0.0, 1.0);
        float mx = max(p.r, max(p.g, p.b)), mn = min(p.r, min(p.g, p.b));
        float md = p.r + p.g + p.b - mx - mn;
        float wPrim = mx - md, wSec = md - mn;
        float4 adj = float4(0.0);
        if (p.r >= p.g && p.r >= p.b) adj += tR * wPrim; else if (p.g >= p.b) adj += tG * wPrim; else adj += tB * wPrim;
        if (p.b <= p.r && p.b <= p.g) adj += tY * wSec; else if (p.r <= p.g && p.r <= p.b) adj += tC * wSec; else adj += tM * wSec;
        adj += tW * max(mn - 0.5, 0.0) * 2.0;
        adj += tK * max(0.5 - mx, 0.0) * 2.0;
        adj += tN * (1.0 - (abs(mx - 0.5) + abs(mn - 0.5)));
        float3 ink = float3(adj.x, adj.y, adj.z) + adj.w;                 // C→R, M→G, Y→B; K darkens all
        float3 scale = absolute > 0.5 ? float3(1.0) : (1.0 - p);          // relative: scale by existing ink
        float3 q = clamp(p - ink * mix(scale, p, step(0.0, -ink)), 0.0, 1.0);
        return float4(dec(q), s.a);
    }

    // Colour-range mask: closeness of the pixel's hue/sat to the target, range 0…1.
    [[stitchable]] float4 colorRangeMask(coreimage::sample_t s, float3 target, float range) {
        float3 a = rgb2hsl(clamp(enc(s.rgb), 0.0, 1.0)), b = rgb2hsl(target);
        float dh = abs(fmod(a.x - b.x + 540.0, 360.0) - 180.0) / 180.0;
        float d = length(float2(dh * 1.5, (a.y - b.y))) + abs(a.z - b.z) * 0.3;
        float r = max(range, 0.01);
        float m = 1.0 - smoothstep(r * 0.5, r, d);
        return float4(m, m, m, 1.0);
    }

    [[stitchable]] float4 lumaMask(coreimage::sample_t s, float lo, float hi, float feather) {
        float L = dot(clamp(enc(s.rgb), 0.0, 1.0), LUM);
        float f = max(feather * 0.25, 1e-3);
        float m = smoothstep(lo - f, lo, L) * (1.0 - smoothstep(hi, hi + f, L));
        return float4(m, m, m, 1.0);
    }

    // Mask algebra on the red channel: add = paint white, subtract = paint black.
    [[stitchable]] float4 maskCombine(coreimage::sample_t m, coreimage::sample_t a, float subtract) {
        float v = subtract > 0.5 ? m.r * (1.0 - a.r) : m.r + a.r * (1.0 - m.r);
        return float4(v, v, v, 1.0);
    }

    [[stitchable]] float4 maskFinish(coreimage::sample_t m, float invert, float density) {
        float v = invert > 0.5 ? 1.0 - m.r : m.r;
        v = 1.0 - density * (1.0 - v);
        return float4(v, v, v, 1.0);
    }

    // Healing: source detail + (target surroundings − source surroundings). The blurred
    // inputs are premultiplied by the "outside the stroke" weight, which is in w.
    [[stitchable]] float4 healCombine(coreimage::sample_t src, coreimage::sample_t bt, coreimage::sample_t bs, coreimage::sample_t w) {
        float k = max(w.r, 1e-4);
        float3 c = src.rgb + (bt.rgb - bs.rgb) / k;
        // no darker than black, unless the colour here or there is outside sRGB
        return float4(max(c, min(min(src.rgb, bt.rgb / k), 0.0)), src.a);
    }

    [[stitchable]] float4 weightBy(coreimage::sample_t s, coreimage::sample_t w) {
        return float4(s.rgb * w.r, 1.0);
    }

    // below → top by mask × opacity.
    [[stitchable]] float4 layerMix(coreimage::sample_t below, coreimage::sample_t top, coreimage::sample_t mask, float opacity) {
        return mix(below, top, clamp(mask.r * opacity, 0.0, 1.0));
    }
    """

    /// Core Image mixes up kernels that come from one shared source string (the second one used
    /// runs the first one's code), so each kernel is compiled from its own, uniquely tagged copy.
    nonisolated(unsafe) private static var compiled: [String: CIKernel] = [:]
    private static let lock = NSLock()

    static func kernel(_ name: String) -> CIKernel {
        lock.lock(); defer { lock.unlock() }
        if let k = compiled[name] { return k }
        do {
            let ks = try CIKernel.kernels(withMetalString: "// photon kernel: \(name)\n" + source)
            guard let k = ks.first(where: { $0.name == name }) else { fatalError("No kernel named \(name)") }
            compiled[name] = k
            return k
        } catch {
            fatalError("Adjustment kernels failed to compile: \(error)")
        }
    }

    static func color(_ name: String) -> CIColorKernel { kernel(name) as! CIColorKernel }
    static func general(_ name: String) -> CIKernel { kernel(name) }
}

// MARK: - Lookup tables

public enum LUT {
    public static let size = 1024

    /// Photoshop's curve through 0…255 points, evaluated on 0…1: a natural cubic spline, level past the first and
    /// last point, clipped to 0…1. It may dip or bulge between points, as Photoshop's does (measured on a
    /// Photoshop file: a curve through (188, 67) is black up to 146).
    public static func curve(_ pts: [CurvePoint]) -> (Double) -> Double {
        var p: [(x: Double, y: Double)] = []
        for q in pts.sorted(by: { $0.x < $1.x }).map({ (x: $0.x / 255, y: $0.y / 255) }) {
            if let l = p.last, q.x - l.x < 1e-6 { p[p.count - 1] = q } else { p.append(q) }
        }
        guard pts.count >= 2 else { return { $0 } }
        guard p.count >= 2 else { let y = p[0].y; return { _ in y } }
        let n = p.count
        // the second derivatives: none at the ends, the slope unbroken at every point (a tridiagonal system)
        var m = [Double](repeating: 0, count: n), c = m, r = m
        for i in stride(from: 1, to: n - 1, by: 1) {
            let h0 = p[i].x - p[i - 1].x, h1 = p[i + 1].x - p[i].x
            let d = 6 * ((p[i + 1].y - p[i].y) / h1 - (p[i].y - p[i - 1].y) / h0), w = 2 * (h0 + h1) - h0 * c[i - 1]
            c[i] = h1 / w; r[i] = (d - h0 * r[i - 1]) / w
        }
        for i in stride(from: n - 2, to: 0, by: -1) { m[i] = r[i] - c[i] * m[i + 1] }
        return { x in
            if x <= p[0].x { return p[0].y }
            if x >= p[n - 1].x { return p[n - 1].y }
            var i = 0
            while i < n - 2 && x > p[i + 1].x { i += 1 }
            let h = p[i + 1].x - p[i].x, a = (p[i + 1].x - x) / h, b = 1 - a
            let y = a * p[i].y + b * p[i + 1].y + ((a * a * a - a) * m[i] + (b * b * b - b) * m[i + 1]) * h * h / 6
            return min(max(y, 0), 1)
        }
    }

    public static func levels(_ c: LevelsChannel) -> (Double) -> Double {
        { x in
            let lo = c.inBlack / 255, hi = max(c.inWhite / 255, lo + 1e-3)
            var v = min(max((x - lo) / (hi - lo), 0), 1)
            v = pow(v, 1 / max(c.gamma, 0.01))
            return (c.outBlack + v * (c.outWhite - c.outBlack)) / 255
        }
    }

    /// Photoshop's Brightness/Contrast as a tone curve: brightness first, then contrast.
    ///
    /// Measured on Photoshop files (−61/62 and −33/100, within rounding): below the middle, darkening by b scales
    /// the level by 2^(b/110), and contrast c is (1 − k)v + 2kv² with k = 0.0076c, mirrored above the middle.
    /// Not measured, so a guess: how darkening comes back to white near the top, brightening (taken as darkening
    /// undone) and contrast below 0 (taken as the same parabola).
    public static func brightnessContrast(_ b: BrightnessContrast) -> (Double) -> Double {
        if b.legacy { return legacyBrightnessContrast(b) }
        let s = pow(2, -abs(min(max(b.brightness, -150), 150)) / 110), k = min(max(b.contrast, -50), 100) * 0.0076
        let knee = 0.75, y0 = s * knee, h = 1 - knee, m1 = (1 - y0) / h
        func darker(_ x: Double) -> Double {
            if x <= knee { return s * x }
            let u = (x - knee) / h, u2 = u * u, u3 = u2 * u
            return (2 * u3 - 3 * u2 + 1) * y0 + (u3 - 2 * u2 + u) * h * s + (3 * u2 - 2 * u3) + (u3 - u2) * h * m1
        }
        func lighter(_ y: Double) -> Double {
            if y <= y0 { return y / s }
            var lo = knee, hi = 1.0
            for _ in 0..<30 { let mid = (lo + hi) / 2; if darker(mid) < y { lo = mid } else { hi = mid } }
            return (lo + hi) / 2
        }
        return { x in
            var v = min(max(x, 0), 1)
            if b.brightness < 0 { v = darker(v) } else if b.brightness > 0 { v = lighter(v) }
            let d = v < 0.5 ? v : 1 - v, c = (1 - k) * d + 2 * k * d * d
            return min(max(v < 0.5 ? c : 1 - c, 0), 1)
        }
    }

    /// Use Legacy: brightness is added to every level, contrast stretches around the middle, both clip. From memory.
    static func legacyBrightnessContrast(_ b: BrightnessContrast) -> (Double) -> Double {
        let add = min(max(b.brightness, -100), 100) / 255, c = min(max(b.contrast, -100), 100) / 100, mid = 127.0 / 255
        let slope = c > 0 ? 1 / max(1 - c, 1e-3) : 1 + c
        return { x in min(max((min(max(x, 0), 1) + add - mid) * slope + mid, 0), 1) }
    }

    /// A 1-pixel-high RGBA float image; `fn` returns (r, g, b, a) for an input in 0…1.
    static func image(_ fn: (Double) -> (Double, Double, Double, Double)) -> CIImage {
        var data = [Float](repeating: 0, count: size * 4)
        for i in 0..<size {
            let (r, g, b, a) = fn(Double(i) / Double(size - 1))
            data[i * 4] = Float(r); data[i * 4 + 1] = Float(g); data[i * 4 + 2] = Float(b); data[i * 4 + 3] = Float(a)
        }
        return CIImage(bitmapData: Data(bytes: data, count: data.count * 4), bytesPerRow: size * 16,
                       size: CGSize(width: size, height: 1), format: .RGBAf, colorSpace: nil)
    }

    static func rgb(r: (Double) -> Double = { $0 }, g: (Double) -> Double = { $0 }, b: (Double) -> Double = { $0 },
                    master: (Double) -> Double = { $0 }) -> CIImage {
        image { x in (r(x), g(x), b(x), master(x)) }
    }

    /// Colour along a gradient at t (0…1), stops in sRGB.
    public static func gradient(_ stops: [GradientStop], _ t: Double) -> RGB {
        let s = stops.sorted { $0.location < $1.location }
        guard let first = s.first, let last = s.last else { return .black }
        if t <= first.location { return first.color }
        if t >= last.location { return last.color }
        for i in 0..<(s.count - 1) where t <= s[i + 1].location {
            let a = s[i], b = s[i + 1], u = (t - a.location) / max(b.location - a.location, 1e-9)
            return RGB(a.color.r + (b.color.r - a.color.r) * u, a.color.g + (b.color.g - a.color.g) * u, a.color.b + (b.color.b - a.color.b) * u)
        }
        return last.color
    }
}

// MARK: - Applying an adjustment

extension Adjustment {
    /// The adjusted photo of a Photos-mode layer: `apply`, on the photo's sRGB numbers where
    /// Photoshop's maths works on numbers, keeping the colours outside sRGB and, when the adjustment
    /// leaves white where it is, the light above white for the layers over it.
    func applied(toPhoto img: CIImage) -> CIImage {
        switch self {
        case .develop, .exposure, .retouch, .colorLookup:
            return apply(to: img)                              // these work on light (Color Lookup is Compose's only)
        case .solidColor, .threshold, .gradientMap, .blackWhite, .posterize:
            return WideColour.onNumbers(img, apply)            // the photo's own colours are gone
        default:
            return WideColour.keeping(img, headroom: keepsWhite) { WideColour.onNumbers($0, apply) }
        }
    }

    /// Whether white comes out white.
    var keepsWhite: Bool {
        func white(_ f: (Double) -> Double...) -> Bool { f.allSatisfy { $0(1) > 0.9995 } }
        switch self {
        case .brightnessContrast(let p): return white(LUT.brightnessContrast(p))
        case .levels(let p): return white(LUT.levels(p.rgb), LUT.levels(p.red), LUT.levels(p.green), LUT.levels(p.blue))
        case .curves(let p): return white(LUT.curve(p.rgb), LUT.curve(p.red), LUT.curve(p.green), LUT.curve(p.blue))
        case .exposure, .vibrance, .develop, .retouch, .colorLookup: return true
        case .hueSaturation(let p): return !p.colorize && p.master.lightness == 0
        case .colorBalance(let p): return p.highlights.allSatisfy { $0 == 0 }
        case .photoFilter(let p): return p.density == 0
        case .channelMixer(let p): return (p.monochrome ? [p.red] : [p.red, p.green, p.blue]).allSatisfy { abs($0.reduce(0, +) - 100) < 1e-6 && ($0.last ?? 0) == 0 }
        case .selectiveColor(let p): return p.cmyk.count < 7 || p.cmyk[6].allSatisfy { $0 == 0 }
        case .blackWhite, .invert, .posterize, .threshold, .gradientMap, .solidColor: return false
        }
    }

    /// The adjusted image (before blending), same extent as `img`.
    public func apply(to img: CIImage) -> CIImage {
        let ext = img.extent
        func lut(_ l: CIImage) -> CIImage {
            AdjustKernels.general("lutRGB").apply(extent: ext, roiCallback: { i, r in i == 0 ? r : l.extent },
                                                  arguments: [img, l]) ?? img
        }
        func luma(_ l: CIImage) -> CIImage {
            AdjustKernels.general("lumaLUT").apply(extent: ext, roiCallback: { i, r in i == 0 ? r : l.extent },
                                                   arguments: [img, l]) ?? img
        }
        func color(_ name: String, _ args: [Any]) -> CIImage {
            AdjustKernels.color(name).apply(extent: ext, arguments: [img] + args) ?? img
        }
        func v3(_ v: [Double], _ k: Double = 1) -> CIVector {
            let a = v + [0, 0, 0]           // a damaged file's list can be short
            return CIVector(x: CGFloat(a[0] * k), y: CGFloat(a[1] * k), z: CGFloat(a[2] * k))
        }

        switch self {
        case .brightnessContrast(let p):
            return lut(LUT.rgb(master: LUT.brightnessContrast(p)))
        case .levels(let p):
            return lut(LUT.rgb(r: LUT.levels(p.red), g: LUT.levels(p.green), b: LUT.levels(p.blue), master: LUT.levels(p.rgb)))
        case .curves(let p):
            return lut(LUT.rgb(r: LUT.curve(p.red), g: LUT.curve(p.green), b: LUT.curve(p.blue), master: LUT.curve(p.rgb)))
        case .exposure(let p):
            return color("exposureAdj", [p.exposure, p.offset, max(p.gamma, 0.01)])
        case .vibrance(let p):
            var l = LightParams(); l.vibrance = p.vibrance; l.saturation = p.saturation
            return Pipeline.tone(img, l, exposureInKernel: false)
        case .hueSaturation(let p):
            func v(_ s: HSLShift) -> CIVector { CIVector(x: CGFloat(s.hue), y: CGFloat(s.saturation / 100), z: CGFloat(s.lightness / 100)) }
            var master = v(p.master)
            if p.colorize {   // colorize: hue 0…360, saturation 0…100 (defaults 0 / 25)
                let sat = p.master.saturation == 0 ? 0.25 : max(p.master.saturation, 0) / 100
                master = CIVector(x: CGFloat(p.master.hue), y: CGFloat(sat), z: CGFloat(p.master.lightness / 100))
            }
            let r = (0..<6).map { i in i < p.ranges.count ? v(p.ranges[i]) : CIVector(x: 0, y: 0, z: 0) }
            let w = (0..<6).map { i -> CIVector in
                let s = p.stops(i)
                func on(_ a: Double, _ b: Double) -> Double { let d = (b - a).truncatingRemainder(dividingBy: 360); return d < 0 ? d + 360 : d }
                let rise = on(s[0], s[1]), hold = rise + on(s[1], s[2])
                return CIVector(x: s[0], y: rise, z: hold, w: hold + on(s[2], s[3]))
            }
            return color("hueSat", [master] + r + w + [p.colorize ? 1.0 : 0.0])
        case .colorBalance(let p):
            return color("colorBalance", [v3(p.shadows, 0.01), v3(p.midtones, 0.01), v3(p.highlights, 0.01), p.preserveLuminosity ? 1.0 : 0.0])
        case .blackWhite(let p):
            let w = p.weights.count == 6 ? p.weights.map { $0 / 100 } : [0.4, 0.6, 0.4, 0.6, 0.2, 0.8]
            let t = p.tintColor
            return color("blackWhite", [CIVector(x: w[0], y: w[2], z: w[4]), CIVector(x: w[1], y: w[3], z: w[5]),
                                        CIVector(x: t.r, y: t.g, z: t.b, w: p.tint ? 1 : 0)])
        case .photoFilter(let p):
            return color("photoFilter", [CIVector(x: p.color.r, y: p.color.g, z: p.color.b), p.density / 100, p.preserveLuminosity ? 1.0 : 0.0])
        case .channelMixer(let p):
            func row(_ v: [Double]) -> CIVector { let a = v + [0, 0, 0, 0]; return CIVector(x: a[0] / 100, y: a[1] / 100, z: a[2] / 100, w: a[3] / 100) }
            let r = row(p.red)
            return color("channelMixer", p.monochrome ? [r, r, r] : [r, row(p.green), row(p.blue)])
        case .selectiveColor(let p):
            let t = (0..<9).map { i -> CIVector in
                let a = i < p.cmyk.count && p.cmyk[i].count == 4 ? p.cmyk[i] : [0, 0, 0, 0]
                return CIVector(x: a[0] / 100, y: a[1] / 100, z: a[2] / 100, w: a[3] / 100)
            }
            return color("selectiveColor", t + [p.absolute ? 1.0 : 0.0])
        case .invert:
            return lut(LUT.rgb(master: { 1 - $0 }))
        case .posterize(let levels):
            let n = max(2, levels.rounded())
            return lut(LUT.rgb(master: { min((($0 * n).rounded(.down)) / (n - 1), 1) }))
        case .threshold(let level):
            let t = (level - 0.5) / 255                        // halfway to the level below, so the level itself is white
            return luma(LUT.image { x in x >= t ? (1, 1, 1, 1) : (0, 0, 0, 1) })
        case .gradientMap(let p):
            return luma(LUT.image { x in
                let c = LUT.gradient(p.stops, p.reverse ? 1 - x : x)
                return (c.r, c.g, c.b, 1)
            })
        case .develop(let p):
            var out = img
            if p.light.temperature != 0 || p.light.tint != 0 {
                let f = CIFilter.temperatureAndTint()
                f.inputImage = out
                f.neutral = CIVector(x: 6500, y: 0)
                f.targetNeutral = CIVector(x: 6500 * pow(2, -p.light.temperature / 100), y: -p.light.tint)
                out = f.outputImage!.cropped(to: ext)
            }
            out = Presence.dehaze(out, p.light)
            out = Pipeline.tone(out, p.light, exposureInKernel: true)
            return Presence.localContrast(out, p.light)
        case .retouch(let r):
            return r.apply(to: img)
        case .colorLookup:
            return img                  // the LUT is in the document's package: ColorLookupRender draws it
        case .solidColor(let c):
            func lin(_ v: Double) -> CGFloat { CGFloat(pow(max(v, 0), 2.2)) }
            let cs = CGColorSpace(name: CGColorSpace.extendedLinearSRGB)!
            return CIImage(color: CIColor(red: lin(c.r), green: lin(c.g), blue: lin(c.b), alpha: 1, colorSpace: cs)!).cropped(to: ext)
        }
    }
}
