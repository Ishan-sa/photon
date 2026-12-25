import CoreImage
import Foundation

/// Metal kernels for the document compositor.
///
/// The compositor works on **gamma-encoded, premultiplied** RGBA (the sRGB curve, as Photoshop
/// blends an sRGB document's numbers). Content arrives either already encoded (drawn layers,
/// tagged with no colour space) or linear (developed photos) and goes through `docEncode`; the
/// finished canvas goes back through `docDecode` so Core Image's output matching sees linear light.
enum DocKernels {
    static let source = """
    #include <CoreImage/CoreImage.h>
    using namespace metal;

    static float encC(float c) { float a = abs(c); return sign(c) * (a <= 0.0031308 ? a * 12.92 : 1.055 * pow(a, 1.0 / 2.4) - 0.055); }
    static float decC(float c) { float a = abs(c); return sign(c) * (a <= 0.04045 ? a / 12.92 : pow((a + 0.055) / 1.055, 2.4)); }

    // Linear premultiplied → encoded premultiplied (sign-preserving, so wide-gamut values survive).
    [[stitchable]] float4 docEncode(coreimage::sample_t s) {
        if (s.a <= 0.0) { return float4(0.0); }
        float3 c = s.rgb / s.a;
        return float4(float3(encC(c.r), encC(c.g), encC(c.b)) * s.a, s.a);
    }

    [[stitchable]] float4 docWithAlpha(coreimage::sample_t c, coreimage::sample_t a) { return float4(c.rgb * a.a, a.a); }

    // Numbers (premultiplied) ↔ what the adjustment kernels read (number^2.2, not premultiplied).
    [[stitchable]] float4 docToWork(coreimage::sample_t s) {
        if (s.a <= 0.0) { return float4(0.0); }
        float3 c = s.rgb / s.a;
        return float4(sign(c) * pow(abs(c), float3(2.2)), s.a);
    }
    [[stitchable]] float4 docFromWork(coreimage::sample_t s) {
        return float4(sign(s.rgb) * pow(abs(s.rgb), float3(1.0 / 2.2)) * s.a, s.a);
    }

    [[stitchable]] float4 docDecode(coreimage::sample_t s) {
        if (s.a <= 0.0) { return float4(0.0); }
        float3 c = s.rgb / s.a;
        return float4(float3(decC(c.r), decC(c.g), decC(c.b)) * s.a, s.a);
    }

    // Grayscale documents (DocumentGrayscale.swift): the light's luminance as one number, back, and
    // numbers made grey. `g` is the profile's gamma.
    static float lumY(float3 c) { return dot(c, float3(0.2225045, 0.7168786, 0.0606169)); }
    [[stitchable]] float4 docEncodeGray(coreimage::sample_t s, float g) {
        if (s.a <= 0.0) { return float4(0.0); }
        float v = pow(max(lumY(s.rgb / s.a), 0.0), 1.0 / g);
        return float4(float3(v) * s.a, s.a);
    }
    [[stitchable]] float4 docDecodeGray(coreimage::sample_t s, float g) {
        if (s.a <= 0.0) { return float4(0.0); }
        float y = lumY(pow(max(s.rgb / s.a, float3(0.0)), float3(g)));
        return float4(float3(y) * s.a, s.a);
    }
    [[stitchable]] float4 docNeutral(coreimage::sample_t s, float g) {
        if (s.a <= 0.0) { return float4(0.0); }
        if (s.r == s.g && s.g == s.b) { return s; }
        float v = pow(lumY(pow(max(s.rgb / s.a, float3(0.0)), float3(g))), 1.0 / g);
        return float4(float3(v) * s.a, s.a);
    }

    // × the white input's alpha: Core Image evaluates a colour kernel wherever it's asked, not
    // only inside the extent given to apply(), so a kernel that ignored its input painted the
    // colour past its extent; the input (white cropped to the extent) is clear outside it.
    [[stitchable]] float4 docConst(coreimage::sample_t s, float4 c) {
        return float4(c.rgb * c.a, c.a) * s.a;
    }

    // Photoshop's non-separable modes (W3C formulas, Rec.601 weights as Photoshop uses).
    static float lum3(float3 c) { return dot(c, float3(0.3, 0.59, 0.11)); }
    static float3 clipColor(float3 c) {
        float l = lum3(c);
        float n = min(c.r, min(c.g, c.b)), x = max(c.r, max(c.g, c.b));
        if (n < 0.0) { c = l + (c - l) * l / max(l - n, 1e-6); }
        if (x > 1.0) { c = l + (c - l) * (1.0 - l) / max(x - l, 1e-6); }
        return c;
    }
    static float3 setLum(float3 c, float l) { return clipColor(c + (l - lum3(c))); }
    static float sat3(float3 c) { return max(c.r, max(c.g, c.b)) - min(c.r, min(c.g, c.b)); }
    static float3 setSat(float3 c, float s) {
        float mx = max(c.r, max(c.g, c.b)), mn = min(c.r, min(c.g, c.b));
        if (mx <= mn) { return float3(0.0); }
        return (c - mn) * s / (mx - mn);
    }
    static float softLight1(float b, float s) {
        return s <= 0.5 ? b - (1.0 - 2.0 * s) * b * (1.0 - b) : b + (2.0 * s - 1.0) * (sqrt(b) - b);
    }
    static float hardLight1(float b, float s) {
        return s <= 0.5 ? 2.0 * b * s : 1.0 - 2.0 * (1.0 - b) * (1.0 - s);
    }
    static float dodge1(float b, float s) { return b <= 0.0 ? 0.0 : (s >= 1.0 ? 1.0 : min(1.0, b / (1.0 - s))); }
    static float burn1(float b, float s) { return b >= 1.0 ? 1.0 : (s <= 0.0 ? 0.0 : 1.0 - min(1.0, (1.0 - b) / s)); }

    // Adobe's definitions for the rest (b = backdrop, s = source, 0…1 per channel).
    static float vivid1(float b, float s) { return s <= 0.5 ? burn1(b, 2.0 * s) : dodge1(b, 2.0 * s - 1.0); }
    static float pin1(float b, float s) { return s <= 0.5 ? min(b, 2.0 * s) : max(b, 2.0 * s - 1.0); }
    static float divide1(float b, float s) { return s <= 0.0 ? (b <= 0.0 ? 0.0 : 1.0) : min(1.0, b / s); }

    // Mode numbers are BlendMode.index (the first 16 kept from before the rest were added).
    static float3 blendRGB(float3 b, float3 s, int m) {
        if (m == 0 || m == 16) { return s; }   // Normal; Dissolve picks pixels, then paints them Normal
        b = clamp(b, 0.0, 1.0); s = clamp(s, 0.0, 1.0);
        switch (m) {
            case 1: return b * s;
            case 2: return b + s - b * s;
            case 3: return float3(hardLight1(s.r, b.r), hardLight1(s.g, b.g), hardLight1(s.b, b.b));
            case 4: return float3(softLight1(b.r, s.r), softLight1(b.g, s.g), softLight1(b.b, s.b));
            case 5: return float3(hardLight1(b.r, s.r), hardLight1(b.g, s.g), hardLight1(b.b, s.b));
            case 6: return float3(dodge1(b.r, s.r), dodge1(b.g, s.g), dodge1(b.b, s.b));
            case 7: return float3(burn1(b.r, s.r), burn1(b.g, s.g), burn1(b.b, s.b));
            case 8: return min(b, s);
            case 9: return max(b, s);
            case 10: return abs(b - s);
            case 11: return b + s - 2.0 * b * s;
            case 12: return setLum(setSat(s, sat3(b)), lum3(b));
            case 13: return setLum(setSat(b, sat3(s)), lum3(b));
            case 14: return setLum(s, lum3(b));
            case 15: return setLum(b, lum3(s));
            case 17: return (s.r + s.g + s.b) < (b.r + b.g + b.b) ? s : b;     // Darker Color: lower channel total
            case 18: return max(b + s - 1.0, 0.0);                             // Linear Burn
            case 19: return (s.r + s.g + s.b) > (b.r + b.g + b.b) ? s : b;     // Lighter Color
            case 20: return min(b + s, 1.0);                                   // Linear Dodge (Add)
            case 21: return float3(vivid1(b.r, s.r), vivid1(b.g, s.g), vivid1(b.b, s.b));
            case 22: return clamp(b + 2.0 * s - 1.0, 0.0, 1.0);               // Linear Light
            case 23: return float3(pin1(b.r, s.r), pin1(b.g, s.g), pin1(b.b, s.b));
            case 24: return select(float3(0.0), float3(1.0), b + s >= 1.0);    // Hard Mix (Vivid Light thresholded)
            case 25: return max(b - s, 0.0);                                   // Subtract
            case 26: return float3(divide1(b.r, s.r), divide1(b.g, s.g), divide1(b.b, s.b));
        }
        return s;
    }

    // Source over backdrop in a blend mode (premultiplied in and out), source coverage scaled by
    // mask × opacity. co = cs(1−ab) + cb(1−as) + as·ab·B(Cb, Cs).
    [[stitchable]] float4 docBlend(coreimage::sample_t dst, coreimage::sample_t src, coreimage::sample_t mask, float opacity, float mode) {
        float k = clamp(mask.r * opacity, 0.0, 1.0);
        float as = src.a * k;
        if (as <= 0.0) { return dst; }
        float ab = dst.a;
        float3 Cs = src.rgb / max(src.a, 1e-6);
        float3 Cb = ab > 0.0 ? dst.rgb / ab : float3(0.0);
        float3 B = blendRGB(Cb, Cs, int(mode + 0.5));
        float3 co = as * (1.0 - ab) * Cs + ab * (1.0 - as) * Cb + as * ab * B;
        return float4(co, as + ab * (1.0 - as));
    }

    // Text's soft edges, as Photoshop mixes them (Color Settings: Blend Text Colors Using Gamma 1.45, on by default):
    // in linear light raised to 1/gamma, so dark text on white isn't heavier than white text on dark.
    static float3 textLight(float3 c, float g) {
        c = max(c, 0.0);
        float3 l = select(pow((c + 0.055) / 1.055, 2.4), c / 12.92, c <= 0.04045);
        return pow(l, 1.0 / g);
    }
    static float3 textInk(float3 c, float g) {
        float3 l = pow(max(c, 0.0), g);
        return select(1.055 * pow(max(l, 1e-9), 1.0 / 2.4) - 0.055, l * 12.92, l <= 0.0031308);
    }
    static float4 textMix(float4 under, float4 over, float k, float g) {
        float wo = over.a * k, wu = under.a * (1.0 - k), a = wo + wu;
        if (a <= 0.0) { return float4(0.0); }
        float3 u = under.a > 0.0 ? under.rgb / under.a : float3(0.0);
        float3 o = over.a > 0.0 ? over.rgb / over.a : float3(0.0);
        return float4(textInk((wo * textLight(o, g) + wu * textLight(u, g)) / a, g) * a, a);
    }

    // Blend RGB Colors Using Gamma: a picture's numbers to light raised to 1/gamma, and back (ColorBlendingRender.swift).
    [[stitchable]] float4 docToBlend(coreimage::sample_t s, float gamma) {
        if (s.a <= 0.0) { return float4(0.0); }
        return float4(textLight(s.rgb / s.a, gamma) * s.a, s.a);
    }
    [[stitchable]] float4 docFromBlend(coreimage::sample_t s, float gamma) {
        if (s.a <= 0.0) { return float4(0.0); }
        return float4(textInk(s.rgb / s.a, gamma) * s.a, s.a);
    }

    // Text in Normal mode over `dst`.
    [[stitchable]] float4 docBlendText(coreimage::sample_t dst, coreimage::sample_t src, coreimage::sample_t mask, float opacity, float gamma) {
        float k = src.a * clamp(mask.r * opacity, 0.0, 1.0);
        if (k <= 0.0) { return dst; }
        if (k >= 1.0) { return src; }
        return textMix(dst, float4(src.rgb / src.a, 1.0), k, gamma);
    }

    // `after` where the text's shape is, `before` where it isn't.
    [[stitchable]] float4 docMixText(coreimage::sample_t before, coreimage::sample_t after, coreimage::sample_t mask, float gamma) {
        float k = clamp(mask.r, 0.0, 1.0);
        if (k <= 0.0) { return before; }
        if (k >= 1.0) { return after; }
        return textMix(before, after, k, gamma);
    }

    // Apply Image's Add and Subtract: (target ± source) / scale + offset, composited as docBlend does.
    [[stitchable]] float4 docApplyAdd(coreimage::sample_t dst, coreimage::sample_t src, coreimage::sample_t mask, float opacity, float sgn, float divisor, float offset) {
        float as = src.a * clamp(mask.r * opacity, 0.0, 1.0);
        if (as <= 0.0) { return dst; }
        float ab = dst.a;
        float3 Cs = src.rgb / max(src.a, 1e-6);
        float3 Cb = ab > 0.0 ? dst.rgb / ab : float3(0.0);
        float3 B = clamp((Cb + sgn * Cs) / divisor + offset, 0.0, 1.0);
        return float4(as * (1.0 - ab) * Cs + ab * (1.0 - as) * Cb + as * ab * B, as + ab * (1.0 - as));
    }

    // One channel as grey (which: 1 0 0 = red…; 0 0 0 1 = the alpha, opaque), keeping the alpha.
    [[stitchable]] float4 docPick(coreimage::sample_t s, float4 which) {
        if (which.a > 0.5) { return float4(s.a, s.a, s.a, 1.0); }
        float v = dot(s.rgb, which.rgb);
        return float4(v, v, v, s.a);
    }

    // Invert the colour, not the alpha.
    [[stitchable]] float4 docInvert(coreimage::sample_t s) { return float4(s.a - s.rgb, s.a); }

    // Fill inside the formula for Photoshop's special eight (AdvancedBlending.swift, FillBlend):
    // the layer's colour is pulled towards the mode's neutral colour by Fill before the blend.
    static float fill1(float b, float s, int m, float f) {
        switch (m) {
            case 7: return burn1(b, 1.0 - f * (1.0 - s));                       // Color Burn
            case 18: return clamp(b - f * (1.0 - s), 0.0, 1.0);                 // Linear Burn
            case 6: return dodge1(b, f * s);                                     // Color Dodge
            case 20: return clamp(b + f * s, 0.0, 1.0);                          // Linear Dodge (Add)
            case 21: return vivid1(b, 0.5 + f * (s - 0.5));                      // Vivid Light
            case 22: return clamp(b + f * (2.0 * s - 1.0), 0.0, 1.0);            // Linear Light
            case 10: return abs(b - f * s);                                      // Difference
            case 24:                                                             // Hard Mix
                if (f >= 0.9999) { return b + s >= 1.0 ? 1.0 : 0.0; }
                return clamp((b - f * (1.0 - s)) / (1.0 - f), 0.0, 1.0);
        }
        return b;
    }

    // A layer in a special-eight mode at Fill `fill` (and Opacity × mask): over the backdrop the
    // formula takes Fill; over transparency the layer shows at Fill × its alpha.
    [[stitchable]] float4 docBlendFill(coreimage::sample_t dst, coreimage::sample_t src, coreimage::sample_t mask, float opacity, float mode, float fill) {
        float k = clamp(mask.r * opacity, 0.0, 1.0);
        float as = src.a * k;
        if (as <= 0.0) { return dst; }
        float ab = dst.a;
        float f = clamp(fill, 0.0, 1.0);
        float3 Cs = clamp(src.rgb / max(src.a, 1e-6), 0.0, 1.0);
        float3 Cb = ab > 0.0 ? clamp(dst.rgb / ab, 0.0, 1.0) : float3(0.0);
        int m = int(mode + 0.5);
        float3 B = float3(fill1(Cb.r, Cs.r, m, f), fill1(Cb.g, Cs.g, m, f), fill1(Cb.b, Cs.b, m, f));
        float af = as * f;
        float3 co = af * (1.0 - ab) * Cs + ab * (1.0 - as) * Cb + as * ab * B;
        return float4(co, af * (1.0 - ab) + ab);
    }

    // Advanced Blending ▸ Channels: an unchecked channel (ch = 0) keeps the colour below.
    [[stitchable]] float4 docChannels(coreimage::sample_t before, coreimage::sample_t after, float3 ch) {
        float a = after.a;
        float3 Cb = before.a > 0.0 ? before.rgb / before.a : float3(0.0);
        float3 Ca = a > 0.0 ? after.rgb / a : float3(0.0);
        return float4(mix(Cb, Ca, ch) * a, a);
    }

    // Painting with some channels selected: the others (ch = 0) keep what was there, white where
    // there was nothing (ColorChannels.swift).
    [[stitchable]] float4 docOnlyChannels(coreimage::sample_t before, coreimage::sample_t after, float3 ch) {
        float3 kept = after.a >= before.a ? before.rgb + (after.a - before.a) : before.rgb * (after.a / before.a);
        return float4(mix(kept, after.rgb, ch), after.a);
    }

    // Dissolve's per-pixel threshold: a stable hash of the pixel and the layer's seed in [0, 1).
    static float dissolveNoise(float2 p, float seed) {
        uint x = uint(int(floor(p.x))) * 0x8da6b343u ^ uint(int(floor(p.y))) * 0xd8163841u ^ uint(seed) * 0xcb1ab31fu;
        x ^= x >> 16; x *= 0x7feb352du; x ^= x >> 15; x *= 0x846ca68bu; x ^= x >> 16;
        return float(x >> 8) / 16777216.0;
    }

    // Dissolve: where the source's coverage (alpha × mask × opacity) beats the pixel's random
    // threshold it shows fully opaque, elsewhere not at all.
    [[stitchable]] float4 docDissolve(coreimage::sample_t dst, coreimage::sample_t src, coreimage::sample_t mask, float opacity, float seed, coreimage::destination dest) {
        float as = src.a * clamp(mask.r * opacity, 0.0, 1.0);
        if (as <= 0.0 || dissolveNoise(dest.coord(), seed) >= as) { return dst; }
        return float4(src.rgb / max(src.a, 1e-6), 1.0);
    }

    // An adjustment layer in Dissolve: the adjusted colour or the one below, pixel by pixel.
    [[stitchable]] float4 docAdjustDissolve(coreimage::sample_t below, coreimage::sample_t adj, coreimage::sample_t mask, float opacity, float seed, coreimage::destination dest) {
        float a = below.a;
        if (a <= 0.0) { return below; }
        float k = clamp(mask.r * opacity, 0.0, 1.0);
        if (k <= 0.0 || dissolveNoise(dest.coord(), seed) >= k) { return below; }
        return float4(adj.rgb / max(adj.a, 1e-6) * a, a);
    }

    // Adjustment layers: the adjusted colours blend into the colours below; alpha stays.
    [[stitchable]] float4 docAdjustMix(coreimage::sample_t below, coreimage::sample_t adj, coreimage::sample_t mask, float opacity, float mode) {
        float a = below.a;
        if (a <= 0.0) { return below; }
        float k = clamp(mask.r * opacity, 0.0, 1.0);
        float3 Cb = below.rgb / a;
        float3 Cs = adj.rgb / max(adj.a, 1e-6);
        float3 B = blendRGB(Cb, Cs, int(mode + 0.5));
        return float4(mix(Cb, B, k) * a, a);
    }

    // Pass Through groups: between before and after by mask × opacity.
    [[stitchable]] float4 docMix(coreimage::sample_t before, coreimage::sample_t after, coreimage::sample_t mask, float opacity) {
        return mix(before, after, clamp(mask.r * opacity, 0.0, 1.0));
    }

    // Premultiplied image × (grey mask × f).
    [[stitchable]] float4 docScale(coreimage::sample_t s, coreimage::sample_t m, float f) {
        return s * clamp(m.r * f, 0.0, 1.0);
    }

    // Premultiplied image × another image's alpha (clipping sets).
    [[stitchable]] float4 docAlphaMul(coreimage::sample_t s, coreimage::sample_t a) {
        return s * clamp(a.a, 0.0, 1.0);
    }

    // The base of a clipping set as the backdrop its clipped layers paint on: its colour at Fill
    // opacity, ignoring its own transparency (that is applied to the whole set afterwards).
    [[stitchable]] float4 docClipBackdrop(coreimage::sample_t s, float fill) {
        if (s.a <= 0.0) { return float4(0.0); }
        return float4(s.rgb / s.a * fill, fill);
    }

    [[stitchable]] float4 docErase(coreimage::sample_t s, coreimage::sample_t m) {
        return s * clamp(1.0 - m.r, 0.0, 1.0);
    }

    // A colour (encoded) in the shape of an image's alpha.
    [[stitchable]] float4 docTint(coreimage::sample_t s, float3 color, float opacity) {
        float a = clamp(s.a * opacity, 0.0, 1.0);
        return float4(color * a, a);
    }

    [[stitchable]] float4 docMaskMul(coreimage::sample_t a, coreimage::sample_t b) {
        float v = a.r * b.r;
        return float4(v, v, v, 1.0);
    }

    [[stitchable]] float4 docMaskFinish(coreimage::sample_t m, float invert, float density) {
        float v = invert > 0.5 ? 1.0 - m.r : m.r;
        v = 1.0 - density * (1.0 - v);
        return float4(v, v, v, 1.0);
    }

    [[stitchable]] float4 docAlphaToGrey(coreimage::sample_t s) {
        return float4(s.a, s.a, s.a, 1.0);
    }

    // Gradient fills. geom = (centre x, centre y, angle radians, half length), CI pixels (y up).
    // Styles: 0 linear, 1 radial, 2 angle, 3 reflected, 4 diamond.
    [[stitchable]] float4 docGradient(coreimage::sampler lut, float4 geom, float style, float reverse, coreimage::destination dest) {
        float2 p = dest.coord() - geom.xy;
        float2 d = float2(cos(geom.z), sin(geom.z));
        float along = dot(p, d);
        float across = dot(p, float2(-d.y, d.x));
        float L = max(geom.w, 1e-4);
        int st = int(style + 0.5);
        float t;
        if (st == 0) { t = along / (2.0 * L) + 0.5; }
        else if (st == 1) { t = length(p) / L; }
        else if (st == 2) { t = atan2(across, along) / 6.2831853; t = t - floor(t); }
        else if (st == 3) { t = abs(along) / L; }
        else { t = (abs(along) + abs(across)) / L; }
        t = clamp(t, 0.0, 1.0);
        if (reverse > 0.5) { t = 1.0 - t; }
        float n = lut.size().x;
        return lut.sample(lut.transform(float2(t * (n - 1.0) + 0.5, 0.5)));
    }
    """

    /// Each kernel is compiled from its own tagged copy of the source (Core Image otherwise mixes
    /// up kernels that come from one shared string; see `AdjustKernels`).
    nonisolated(unsafe) private static var compiled: [String: CIKernel] = [:]
    private static let lock = NSLock()

    static func kernel(_ name: String) -> CIKernel {
        lock.lock(); defer { lock.unlock() }
        if let k = compiled[name] { return k }
        do {
            let ks = try CIKernel.kernels(withMetalString: "// photon document kernel: \(name)\n" + source)
            guard let k = ks.first(where: { $0.name == name }) else { fatalError("No kernel named \(name)") }
            compiled[name] = k
            return k
        } catch {
            fatalError("Document kernels failed to compile: \(error)")
        }
    }

    static func color(_ name: String) -> CIColorKernel { kernel(name) as! CIColorKernel }

    // MARK: Helpers (all keep `extent`)

    static func encode(_ i: CIImage) -> CIImage { color("docEncode").apply(extent: i.extent, arguments: [i]) ?? i }
    static func decode(_ i: CIImage) -> CIImage { color("docDecode").apply(extent: i.extent, arguments: [i]) ?? i }

    /// A flat encoded colour (no colour management: the numbers are the compositor's).
    static func constant(_ r: Double, _ g: Double, _ b: Double, _ a: Double = 1, extent: CGRect) -> CIImage {
        let white = CIImage(color: CIColor(red: 1, green: 1, blue: 1)).cropped(to: extent)
        return color("docConst").apply(extent: extent, arguments: [white, CIVector(x: r, y: g, z: b, w: a)]) ?? white
    }

    /// `src` over `dst` in `mode`. `seed` picks Dissolve's pattern (stable per layer: `seed(for:)`).
    static func blend(_ src: CIImage, onto dst: CIImage, mode: BlendMode, opacity: Double, mask: CIImage? = nil,
                      seed: Double = 0, picked: CIImage? = nil, lab: Bool = false, light: Bool = false, extent: CGRect) -> CIImage {
        if mode == .normal, opacity >= 1, mask == nil { return src.composited(over: dst).cropped(to: extent) }
        let m = mask ?? white(extent)
        if let picked { return InkMixKernels.color("inkBlendPicked").apply(extent: extent, arguments: [dst, src, m, picked, opacity]) ?? dst }
        if mode == .dissolve {
            return color("docDissolve").apply(extent: extent, arguments: [dst, src, m, opacity, seed]) ?? dst
        }
        if lab { return LabKernels.color("labBlend").apply(extent: extent, arguments: [dst, src, m, opacity, Double(mode.index), 1.0]) ?? dst }
        if light { return FloatKernels.color("floatBlend").apply(extent: extent, arguments: [dst, src, m, opacity, Double(mode.index), 1.0]) ?? dst }
        return color("docBlend").apply(extent: extent, arguments: [dst, src, m, opacity, Double(mode.index)]) ?? dst
    }

    /// Photoshop's Blend Text Colors Using Gamma, at its default (Color Settings changes it: `ColorBlending`).
    static let textGamma = 1.45

    /// Text in Normal mode (`docBlendText`).
    static func blendText(_ src: CIImage, onto dst: CIImage, opacity: Double, mask: CIImage?, gamma: Double = textGamma, extent: CGRect) -> CIImage {
        color("docBlendText").apply(extent: extent, arguments: [dst, src, mask ?? white(extent), opacity, gamma]) ?? dst
    }

    /// `after` in the text's shape (grey), `before` around it, their edge mixed as text's.
    static func mixText(_ before: CIImage, _ after: CIImage, shape: CIImage, gamma: Double = textGamma, extent: CGRect) -> CIImage {
        color("docMixText").apply(extent: extent, arguments: [before, after, shape, gamma]) ?? after
    }

    /// A layer's content in its blend mode at Fill `fill` (Opacity `opacity` × `mask`): the
    /// special eight take Fill inside their formula, every other mode fades the content by it.
    static func blendLayer(_ src: CIImage, onto dst: CIImage, mode: BlendMode, fill: Double, opacity: Double, mask: CIImage? = nil,
                           seed: Double = 0, picked: CIImage? = nil, lab: Bool = false, light: Bool = false, extent: CGRect) -> CIImage {
        guard fill > 0 else { return dst }
        if mode.fillWorksInFormula, fill < 1 {
            if lab { return LabKernels.color("labBlend").apply(extent: extent, arguments: [dst, src, mask ?? white(extent), opacity, Double(mode.index), fill]) ?? dst }
            if light, BlendMode.inFloat.contains(mode) {
                return FloatKernels.color("floatBlend").apply(extent: extent, arguments: [dst, src, mask ?? white(extent), opacity, Double(mode.index), fill]) ?? dst
            }
            if light { return blend(scale(src, by: nil, fill), onto: dst, mode: .normal, opacity: opacity, mask: mask, extent: extent) }
            return color("docBlendFill").apply(extent: extent, arguments: [dst, src, mask ?? white(extent), opacity, Double(mode.index), fill]) ?? dst
        }
        return blend(scale(src, by: nil, fill), onto: dst, mode: mode, opacity: opacity, mask: mask, seed: seed, picked: picked, lab: lab, light: light, extent: extent)
    }

    /// Channels: `after` with the unchecked channels' colour taken from `before`.
    static func channels(_ before: CIImage, _ after: CIImage, _ b: AdvancedBlending, extent: CGRect) -> CIImage {
        guard !b.allChannels else { return after }
        return color("docChannels").apply(extent: extent, arguments: [before, after, CIVector(x: b.red ? 1 : 0, y: b.green ? 1 : 0, z: b.blue ? 1 : 0)]) ?? after
    }

    static func adjustMix(_ below: CIImage, _ adjusted: CIImage, mask: CIImage?, opacity: Double, mode: BlendMode,
                          seed: Double = 0, lab: Bool = false, light: Bool = false, extent: CGRect) -> CIImage {
        if mode == .dissolve {
            return color("docAdjustDissolve").apply(extent: extent, arguments: [below, adjusted, mask ?? white(extent), opacity, seed]) ?? below
        }
        if lab, mode != .normal {
            return LabKernels.color("labAdjustMix").apply(extent: extent, arguments: [below, adjusted, mask ?? white(extent), opacity, Double(mode.index)]) ?? below
        }
        if light { return FloatKernels.color("floatAdjustMix").apply(extent: extent, arguments: [below, adjusted, mask ?? white(extent), opacity, Double(mode.index)]) ?? below }
        return color("docAdjustMix").apply(extent: extent, arguments: [below, adjusted, mask ?? white(extent), opacity, Double(mode.index)]) ?? below
    }

    /// Dissolve's seed for a layer: a hash of its id, so the speckle stays put as it is edited.
    static func seed(for id: UUID) -> Double {
        var h: UInt32 = 2166136261
        for b in id.uuidString.utf8 { h = (h ^ UInt32(b)) &* 16777619 }
        return Double(h & 0xFFFF)
    }

    static func mix(_ before: CIImage, _ after: CIImage, mask: CIImage?, opacity: Double, extent: CGRect) -> CIImage {
        color("docMix").apply(extent: extent, arguments: [before, after, mask ?? white(extent), opacity]) ?? after
    }

    static func scale(_ i: CIImage, by mask: CIImage?, _ f: Double = 1) -> CIImage {
        if mask == nil && f >= 1 { return i }
        return color("docScale").apply(extent: i.extent, arguments: [i, mask ?? white(i.extent), f]) ?? i
    }

    static func alphaMul(_ i: CIImage, _ a: CIImage) -> CIImage {
        color("docAlphaMul").apply(extent: i.extent, arguments: [i, a]) ?? i
    }

    static func clipBackdrop(_ i: CIImage, fill: Double) -> CIImage {
        color("docClipBackdrop").apply(extent: i.extent, arguments: [i, fill]) ?? i
    }

    static func erase(_ i: CIImage, _ m: CIImage) -> CIImage {
        color("docErase").apply(extent: i.extent, arguments: [i, m]) ?? i
    }

    static func tint(_ i: CIImage, _ c: RGB, opacity: Double = 1) -> CIImage {
        color("docTint").apply(extent: i.extent, arguments: [i, CIVector(x: c.r, y: c.g, z: c.b), opacity]) ?? i
    }

    static func maskMul(_ a: CIImage, _ b: CIImage) -> CIImage {
        color("docMaskMul").apply(extent: a.extent, arguments: [a, b]) ?? a
    }

    static func maskFinish(_ m: CIImage, invert: Bool, density: Double) -> CIImage {
        if !invert && density >= 1 { return m }
        return color("docMaskFinish").apply(extent: m.extent, arguments: [m, invert ? 1.0 : 0.0, density]) ?? m
    }

    static func alphaToGrey(_ i: CIImage) -> CIImage {
        color("docAlphaToGrey").apply(extent: i.extent, arguments: [i]) ?? i
    }

    static func white(_ extent: CGRect) -> CIImage {
        CIImage(color: CIColor(red: 1, green: 1, blue: 1)).cropped(to: extent)
    }
}

extension BlendMode {
    /// The mode's number in the compositor's kernels (`blendRGB`): fixed, whatever the menu order.
    var index: Int {
        switch self {
        case .normal: 0
        case .multiply: 1
        case .screen: 2
        case .overlay: 3
        case .softLight: 4
        case .hardLight: 5
        case .colorDodge: 6
        case .colorBurn: 7
        case .darken: 8
        case .lighten: 9
        case .difference: 10
        case .exclusion: 11
        case .hue: 12
        case .saturation: 13
        case .color: 14
        case .luminosity: 15
        case .dissolve: 16
        case .darkerColor: 17
        case .linearBurn: 18
        case .lighterColor: 19
        case .linearDodge: 20
        case .vividLight: 21
        case .linearLight: 22
        case .pinLight: 23
        case .hardMix: 24
        case .subtract: 25
        case .divide: 26
        }
    }
}
