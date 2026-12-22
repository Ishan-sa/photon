import CoreImage

/// Core Image kernels written in Metal, compiled once at runtime.
enum Kernels {
    static let source = """
    #include <CoreImage/CoreImage.h>
    using namespace metal;

    // Inverse of smoothstep on [0,1].
    static float invSmooth(float x) { return 0.5 - sin(asin(clamp(1.0 - 2.0 * x, -1.0, 1.0)) / 3.0); }

    [[stitchable]] float4 basicTone(coreimage::sample_t s, float ev, float contrast, float hi, float sh,
                                    float wh, float bl, float sat, float vib) {
        const float3 lum = float3(0.2126, 0.7152, 0.0722);
        // sign-preserving gamma: negative channels carry colours outside sRGB (wide-gamut RAW),
        // so they must survive tone edits rather than be clipped to 0
        float3 c = s.rgb * exp2(ev);
        float3 p = sign(c) * pow(abs(c), float3(1.0 / 2.2));
        float L0 = dot(p, lum);
        float L = L0;
        float k = contrast / 100.0;
        if (k != 0.0) {
            float Lc = clamp(L, 0.0, 1.0);
            float curve = k > 0.0 ? Lc * Lc * (3.0 - 2.0 * Lc) : invSmooth(Lc);
            L = L + (curve - Lc) * abs(k) * 0.8;
        }
        if (hi != 0.0) { L += (hi / 100.0) * 0.25 * smoothstep(0.45, 1.0, L); }
        if (sh != 0.0) { float w = smoothstep(0.0, 0.15, L) * (1.0 - smoothstep(0.2, 0.6, L)); L += (sh / 100.0) * 0.25 * w; }
        if (wh != 0.0) { L += (wh / 100.0) * 0.15 * smoothstep(0.6, 1.0, L); }
        if (bl != 0.0) { L += (bl / 100.0) * 0.15 * (1.0 - smoothstep(0.0, 0.35, L)); }
        L = max(L, 0.0);
        if (L0 > 1e-3) { p = p * min(L / L0, 8.0); } else { p = p + (L - L0); }
        if (sat != 0.0 || vib != 0.0) {
            float Ln = dot(p, lum);
            float chroma = max(p.r, max(p.g, p.b)) - min(p.r, min(p.g, p.b));
            float amt = sat / 100.0 + (vib / 100.0) * (1.0 - clamp(chroma * 1.5, 0.0, 1.0));
            p = Ln + (p - Ln) * (1.0 + amt);
        }
        return float4(sign(p) * pow(abs(p), float3(2.2)), s.a);
    }

    static float4 catmull(float t) {
        float t2 = t * t, t3 = t2 * t;
        return float4(-0.5 * t3 + t2 - 0.5 * t,
                       1.5 * t3 - 2.5 * t2 + 1.0,
                      -1.5 * t3 + 2.0 * t2 + 0.5 * t,
                       0.5 * t3 - 0.5 * t2);
    }

    // Projective warp with Catmull-Rom bicubic sampling. r0..r2 are the rows of the
    // output→source matrix in Core Image (y-up) pixel space; bounds = source x, y, w, h.
    [[stitchable]] float4 bicubicWarp(coreimage::sampler src, float3 r0, float3 r1, float3 r2, float4 bounds,
                                      coreimage::destination dest) {
        float2 dc = dest.coord();
        // the output canvas is the same size as the source; nothing exists outside it
        if (dc.x < bounds.x || dc.y < bounds.y || dc.x > bounds.x + bounds.z || dc.y > bounds.y + bounds.w) { return float4(0.0); }
        float3 q = float3(dc, 1.0);
        float w = dot(r2, q);
        if (w <= 0.0) { return float4(0.0); }
        float2 s = float2(dot(r0, q), dot(r1, q)) / w;
        float2 lo = bounds.xy, hi = bounds.xy + bounds.zw;
        if (s.x < lo.x - 0.5 || s.y < lo.y - 0.5 || s.x > hi.x + 0.5 || s.y > hi.y + 0.5) { return float4(0.0); }
        s = clamp(s, lo + 0.5, hi - 0.5);
        float2 p = s - 0.5;
        float2 f = fract(p);
        float2 base = floor(p) + 0.5;
        float4 wx = catmull(f.x), wy = catmull(f.y);
        float4 acc = float4(0.0), least = float4(0.0);
        for (int j = 0; j < 4; j++) {
            float4 row = float4(0.0);
            for (int i = 0; i < 4; i++) {
                float2 c = clamp(base + float2(float(i - 1), float(j - 1)), lo + 0.5, hi - 0.5);
                float4 t = src.sample(src.transform(c));
                least = min(least, t);
                row += t * wx[i];
            }
            acc += row * wy[j];
        }
        // the filter may not ring below black; a colour outside sRGB really has a channel there
        return max(acc, least);
    }
    """

    nonisolated(unsafe) static let all: [String: CIKernel] = {
        do {
            let ks = try CIKernel.kernels(withMetalString: source)
            return Dictionary(uniqueKeysWithValues: ks.map { ($0.name, $0) })
        } catch {
            fatalError("Core Image kernels failed to compile: \(error)")
        }
    }()

    static var tone: CIColorKernel { all["basicTone"] as! CIColorKernel }
    static var warp: CIKernel { all["bicubicWarp"]! }
}
