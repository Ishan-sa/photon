import CoreGraphics
import CoreImage
import Foundation

// The rest of Photoshop's Filter menu: Render (Clouds, Difference Clouds, Fibers, Lens Flare),
// Oil Paint, and the small ones of Blur, Distort, Noise, Pixelate, Sharpen and Stylize.
//
// What is made up (clouds, dots, tiles) is laid out in document px from the layer's top left, by a
// hash of the place and the filter's seed: the same at every zoom and in the export, and it moves
// with the layer.

extension SmartFilterKind {
    /// It paints with the foreground and background colours there were when it was applied.
    public var usesColors: Bool { [.clouds, .differenceClouds, .fibers, .pointillize, .tiles].contains(self) }
    /// Each time it is applied it comes out another way.
    public var isRandom: Bool {
        [.addNoise, .clouds, .differenceClouds, .fibers, .crystallize, .pointillize, .mezzotint, .diffuse, .tiles, .wind, .extrude].contains(self)
    }

    var moreParams: [SmartFilterParam] {
        typealias P = SmartFilterParam
        switch self {
        case .polarCoordinates:
            return [P("method", "Method", 0, 1, 0, choices: ["Rectangular to Polar", "Polar to Rectangular"])]
        case .zigZag:
            return [P("amount", "Amount", -100, 100, 10), P("ridges", "Ridges", 0, 20, 5),
                    P("style", "Style", 0, 2, 2, choices: ["Around Center", "Out From Center", "Pond Ripples"])]
        case .crystallize: return [P("cell", "Cell Size", 3, 300, 10, px: true)]
        case .pointillize: return [P("cell", "Cell Size", 3, 300, 5, px: true)]
        case .mezzotint:
            return [P("type", "Type", 0, 9, 0, choices: ["Fine Dots", "Medium Dots", "Grainy Dots", "Coarse Dots", "Short Lines", "Medium Lines", "Long Lines",
                                                         "Short Strokes", "Medium Strokes", "Long Strokes"])]
        case .fibers: return [P("variance", "Variance", 1, 64, 16, decimals: 1), P("strength", "Strength", 1, 64, 4, decimals: 1)]
        case .lensFlare:
            return [P("brightness", "Brightness", 10, 300, 100, unit: "%"),
                    P("centerx", "Flare Center X", 0, 100, 30, unit: "%", decimals: 1), P("centery", "Flare Center Y", 0, 100, 30, unit: "%", decimals: 1),
                    P("lens", "Lens Type", 0, 3, 0, choices: ["50-300mm Zoom", "35mm Prime", "105mm Prime", "Movie Prime"])]
        case .diffuse: return [P("mode", "Mode", 0, 3, 0, choices: ["Normal", "Darken Only", "Lighten Only", "Anisotropic"])]
        case .oilPaint:
            return [P("stylization", "Stylization", 0.1, 10, 4, decimals: 1, section: "Brush"), P("cleanliness", "Cleanliness", 0, 10, 2.3, decimals: 1, section: "Brush"),
                    P("scale", "Scale", 0.1, 10, 0.8, decimals: 1, section: "Brush"), P("bristle", "Bristle Detail", 0, 10, 10, decimals: 1, section: "Brush"),
                    P("lighting", "Lighting", 0, 1, 1, toggle: true, section: "Lighting"), P("angle", "Angle", -180, 180, -60, unit: "°", section: "Lighting"),
                    P("shine", "Shine", 0, 10, 1.3, decimals: 1, section: "Lighting")]
        case .tiles:
            return [P("number", "Number Of Tiles", 1, 99, 10), P("offset", "Maximum Offset", 1, 99, 10, unit: "%"),
                    P("fill", "Fill Empty Area With", 0, 3, 0, choices: ["Background Color", "Foreground Color", "Inverse Image", "Unaltered Image"])]
        case .traceContour:
            return [P("level", "Level", 0, 255, 128), P("edge", "Edge", 0, 1, 1, choices: ["Lower", "Upper"])]
        case .wind:
            return [P("method", "Method", 0, 2, 0, choices: ["Wind", "Blast", "Stagger"]), P("direction", "Direction", 0, 1, 0, choices: ["From the Right", "From the Left"])]
        case .custom: return [P("scale", "Scale", 1, 9999, 1), P("offset", "Offset", -9999, 9999, 0)]
        case .displace:
            return [P("horizontal", "Horizontal Scale", -999, 999, 10, unit: "%"), P("vertical", "Vertical Scale", -999, 999, 10, unit: "%"),
                    P("fit", "Displacement Map", 0, 1, 0, choices: ["Stretch To Fit", "Tile"]),
                    P("undefined", "Undefined Areas", 0, 1, 0, choices: ["Wrap Around", "Repeat Edge Pixels"])]
        case .shear: return [P("undefined", "Undefined Areas", 0, 1, 0, choices: ["Wrap Around", "Repeat Edge Pixels"])]
        case .extrude:
            return [P("type", "Type", 0, 1, 0, choices: ["Blocks", "Pyramids"]), P("size", "Size", 2, 255, 30, unit: "Pixels", px: true),
                    P("depth", "Depth", 1, 255, 30), P("mode", "Depth Is", 0, 1, 0, choices: ["Random", "Level-based"]),
                    P("solid", "Solid Front Faces", 0, 1, 0, toggle: true), P("mask", "Mask Incomplete Blocks", 0, 1, 0, toggle: true)]
        default: return []                 // the ones that apply at once
        }
    }
}

extension SmartFilter {
    /// "#rrggbb" or "#rgb" as a colour.
    static func color(hex: String) -> RGB? {
        var t = hex.trimmingCharacters(in: CharacterSet(charactersIn: "# "))
        if t.count == 3 { t = t.map { "\($0)\($0)" }.joined() }
        guard t.count == 6, t.allSatisfy(\.isHexDigit), let n = Int(t, radix: 16) else { return nil }
        return unpack(Double(n), .black)
    }
    static func hex(_ c: RGB) -> String { String(format: "#%06x", Int(pack(c))) }

    private static func pack(_ c: RGB) -> Double {
        func b(_ v: Double) -> Int { Int((min(max(v, 0), 1) * 255).rounded()) }
        return Double(b(c.r) << 16 | b(c.g) << 8 | b(c.b))
    }
    private static func unpack(_ v: Double?, _ none: RGB) -> RGB {
        guard let v, v.isFinite, v >= 0, v < 16_777_216 else { return none }
        let n = Int(v)
        return RGB(Double(n >> 16 & 255) / 255, Double(n >> 8 & 255) / 255, Double(n & 255) / 255)
    }
    /// The colours it paints with (`SmartFilterKind.usesColors`).
    public var foreground: RGB { get { color("foreground", .black) } set { setColor("foreground", newValue) } }
    public var background: RGB { get { color("background", .white) } set { setColor("background", newValue) } }

    /// A colour given in inks (or L, a, b) keeps them beside how it looks: `<key>.0` … `.3`.
    private func color(_ key: String, _ none: RGB) -> RGB {
        let c = Self.unpack(values[key], none), v = (0..<4).compactMap { values["\(key).\($0)"] }
        guard v.count == 4 else { return c }
        return RGB(c, ink: Ink(v[0], v[1], v[2], v[3]))
    }
    private mutating func setColor(_ key: String, _ c: RGB) {
        values[key] = Self.pack(c)
        let own = c.ink?.values
        for n in 0..<4 { values["\(key).\(n)"] = own?[n] }
    }
    /// Which of its chance patterns: the one given, or the filter's own.
    public var seed: Int {
        get {
            if let v = values["seed"], v.isFinite { return Int(min(max(v, 0), 65535)) }
            return Int(id.uuid.0) << 8 | Int(id.uuid.1)
        }
        set { values["seed"] = Double(min(max(newValue, 0), 65535)) }
    }
}

enum MoreFilterKernels {
    static let common = """
    #include <CoreImage/CoreImage.h>
    using namespace metal;
    static float3 unpre(float4 c) { return c.a > 0.0 ? c.rgb / c.a : float3(0.0); }
    static float luma(float3 c) { return dot(c, float3(0.3, 0.59, 0.11)); }
    // atan2 has no answer for (0, 0), and gives anything: a flat area has no direction.
    static float angle(float y, float x) { return x == 0.0 && y == 0.0 ? 0.0 : atan2(y, x); }
    static uint hash3(uint x, uint y, uint s) {
        uint h = x * 374761393u + y * 668265263u + s * 2246822519u + 3266489917u;
        h = (h ^ (h >> 15)) * 2246822519u; h = (h ^ (h >> 13)) * 3266489917u; return h ^ (h >> 16);
    }
    static float rnd(int2 c, int s) { return float(hash3(uint(c.x), uint(c.y), uint(s)) >> 8) / 16777215.0; }
    static float2 grad(int2 c, int s) { float a = 6.2831853 * rnd(c, s); return float2(cos(a), sin(a)); }
    // Gradient noise, about -0.7 … 0.7.
    static float noise(float2 p, int s) {
        float2 fl = floor(p), f = p - fl; int2 i = int2(fl);
        float2 u = f * f * f * (f * (f * 6.0 - 15.0) + 10.0);
        float a = dot(grad(i, s), f), b = dot(grad(i + int2(1, 0), s), f - float2(1.0, 0.0));
        float c = dot(grad(i + int2(0, 1), s), f - float2(0.0, 1.0)), d = dot(grad(i + int2(1, 1), s), f - float2(1.0, 1.0));
        return mix(mix(a, b, u.x), mix(c, d, u.x), u.y);
    }
    // Render px (y up) to document px from the layer's top left (y down).
    static float2 place(float2 p, float2 o, float s) { return float2(p.x - o.x, o.y - p.y) / s; }

    """

    /// One kernel each, so that a filter compiles only its own.
    static let sources: [String: String] = [
        "mfAverage": """
        [[stitchable]] float4 mfAverage(coreimage::sample_t c, coreimage::sample_t mean) { return float4(clamp(unpre(mean), 0.0, TOP) * c.a, c.a); }
        """,
        "mfSolarize": """
        [[stitchable]] float4 mfSolarize(coreimage::sample_t c) { float3 v = clamp(unpre(c), 0.0, 1.0); return float4(min(v, 1.0 - v) * c.a, c.a); }
        """,
        "mfClouds": """
        [[stitchable]] float4 mfClouds(coreimage::sample_t c, float2 o, float s, float seed, float3 fg, float3 bg, float mode, coreimage::destination dest) {
            float2 q = place(dest.coord(), o, s);
            float v = 0.0, amp = 1.0, period = 256.0;
            for (int k = 0; k < 8; k++) {
                float seen = clamp(period * s - 1.0, 0.0, 1.0);
                if (seen <= 0.0) { break; }
                float a = float(k) * 0.65; float2 t = float2(q.x * cos(a) - q.y * sin(a), q.x * sin(a) + q.y * cos(a));
                v += seen * amp * noise(t / period + float(k) * 17.3, int(seed) + k); amp *= 0.55; period *= 0.5;
            }
            v = clamp(0.5 + v * (mode > 1.5 ? 2.4 : 0.8), 0.0, 1.0);
            float3 made = mix(bg, fg, v);
            if (mode > 0.5 && mode < 1.5) { return float4(abs(unpre(c) - made) * c.a, c.a); }
            return float4(made, 1.0);
        }
        """,
        "mfFibers": """
        [[stitchable]] float4 mfFibers(coreimage::sample_t c, float2 o, float s, float seed, float3 fg, float3 bg, float variance, float strength, coreimage::destination dest) {
            float2 q = place(dest.coord(), o, s);
            float len = 3000.0 / variance, v = 0.0, amp = 1.0, w = 24.0;
            q.x += 10.0 * noise(float2(q.x / 90.0, q.y / len), int(seed) + 90);
            for (int k = 0; k < 5; k++) {
                float seen = clamp(w * s - 0.5, 0.0, 1.0);
                if (seen <= 0.0) { break; }
                v += seen * amp * noise(float2(q.x / w, q.y / len + float(k) * 7.7), int(seed) + k); amp *= 0.85; w *= 0.5; len *= 0.8;
            }
            v = clamp(0.5 + v * (0.35 + strength * 0.11), 0.0, 1.0);
            return float4(mix(bg, fg, v), 1.0);
        }
        """,
        "mfFlare": """
        // A soft disc, with a brighter rim.
        static float ghost(float2 d, float2 at, float r, float rim) {
            float x = length(d - at) / r;
            return (1.0 - smoothstep(0.86, 1.0, x)) * mix(1.0, smoothstep(0.35, 0.95, x), rim);
        }
        static float ring(float x, float at, float w) { float t = (x - at) / w; return exp(-t * t); }
        [[stitchable]] float4 mfFlare(coreimage::sample_t c, float2 at, float2 mid, float size, float b, float lens, coreimage::destination dest) {
            float2 d = (dest.coord() - at) / size, axis = (mid - at) / size;
            float r = length(d), a = angle(d.y, d.x), k = sqrt(b);
            int t = int(lens + 0.5);
            float3 f = float3(0.0);
            float core = t == 2 ? 0.030 : t == 1 ? 0.017 : t == 3 ? 0.014 : 0.020;
            f += float3(1.0, 0.97, 0.92) * 1.6 * exp(-r * r / (2.0 * core * core * b));
            f += float3(1.0, 0.72, 0.45) * 0.55 * k * exp(-r / (0.055 * k));
            f += float3(0.9, 0.45, 0.35) * 0.10 * b * exp(-r / (0.22 * k));
            if (t == 0) {
                float rays = 0.6 * pow(abs(cos(a * 3.0 + 0.4)), 60.0) + 0.4 * pow(abs(cos(a * 7.0 + 1.1)), 40.0) + 0.25 * pow(abs(cos(a * 11.0)), 24.0);
                f += float3(1.0, 0.85, 0.7) * rays * 0.7 * k * exp(-r / (0.07 * k));
                f += float3(0.75, 0.25, 0.16) * 0.34 * k * ring(r, 0.115, 0.007) + float3(0.2, 0.35, 0.5) * 0.12 * k * ring(r, 0.128, 0.009);
                f += k * (float3(0.10, 0.28, 0.22) * ghost(d, axis * 0.45, 0.018, 0.3) + float3(0.32, 0.22, 0.08) * ghost(d, axis * 0.72, 0.011, 0.0)
                        + float3(0.12, 0.20, 0.30) * ghost(d, axis * 1.25, 0.034, 0.6) + float3(0.26, 0.12, 0.08) * ghost(d, axis * 1.45, 0.014, 0.0)
                        + float3(0.10, 0.24, 0.14) * ghost(d, axis * 1.70, 0.052, 0.8) + float3(0.22, 0.15, 0.28) * ghost(d, axis * 2.05, 0.085, 0.9)
                        + float3(0.30, 0.26, 0.14) * ghost(d, axis * 1.95, 0.020, 0.2));
            } else if (t == 1) {
                f += float3(0.65, 0.30, 0.20) * 0.30 * k * ring(r, 0.075, 0.006);
                f += k * (float3(0.12, 0.26, 0.30) * ghost(d, axis * 0.6, 0.014, 0.2) + float3(0.30, 0.18, 0.10) * ghost(d, axis * 1.3, 0.022, 0.5)
                        + float3(0.10, 0.22, 0.16) * ghost(d, axis * 1.6, 0.040, 0.8) + float3(0.18, 0.16, 0.30) * ghost(d, axis * 2.0, 0.062, 0.9));
            } else if (t == 2) {
                f += float3(1.0, 0.8, 0.6) * 0.35 * k * exp(-r / (0.12 * k));
                f += float3(0.45, 0.22, 0.30) * 0.25 * k * ring(r, 0.19, 0.014);
                f += k * (float3(0.20, 0.20, 0.10) * ghost(d, axis * 1.5, 0.028, 0.4) + float3(0.10, 0.16, 0.28) * ghost(d, axis * 2.0, 0.100, 0.9));
            } else {
                // Movie Prime: a long blue streak across, and blue discs
                f += float3(0.25, 0.5, 1.0) * 0.9 * k * exp(-abs(d.y) / (0.0032 * k)) * exp(-abs(d.x) / (0.30 * k));
                f += float3(0.6, 0.8, 1.0) * 0.5 * k * exp(-abs(d.y) / 0.0016) * exp(-abs(d.x) / (0.12 * k));
                f += k * (float3(0.06, 0.16, 0.34) * ghost(d, axis * 0.7, 0.016, 0.2) + float3(0.08, 0.18, 0.36) * ghost(d, axis * 1.4, 0.030, 0.5)
                        + float3(0.05, 0.14, 0.32) * ghost(d, axis * 2.0, 0.055, 0.8));
            }
            f = 1.0 - exp(-f * 1.25);
            if (TOP > 1.0) { return float4(c.rgb + c.a * max(f, 0.0), c.a); }                  // light is added
            return float4(c.rgb + (float3(c.a) - c.rgb) * clamp(f, 0.0, 1.0), c.a);
        }
        """,
        "mfPolar": """
        [[stitchable]] float4 mfPolar(coreimage::sampler src, float4 box, float method, coreimage::destination dest) {
            float2 h = box.zw * 0.5, m = box.xy + h, p = dest.coord(), t;
            if (p.x < box.x || p.y < box.y || p.x > box.x + box.z || p.y > box.y + box.w) { return src.sample(src.transform(p)); }
            if (method < 0.5) {
                float2 d = (p - m) / h;                                      // the top edge goes to the middle, its ends meet at 12 o'clock
                float a = angle(-d.x, d.y) / 6.2831853; a -= floor(a);
                t = float2(box.x + a * box.z, box.y + box.w - min(length(d), 1.0) * box.w);
            } else {
                float a = (p.x - box.x) / box.z * 6.2831853, r = (box.y + box.w - p.y) / box.w;
                t = m + r * float2(-sin(a), cos(a)) * h;
            }
            return src.sample(src.transform(clamp(t, box.xy + 0.5, box.xy + box.zw - 0.5)));
        }
        """,
        "mfZigZag": """
        [[stitchable]] float4 mfZigZag(coreimage::sampler src, float4 box, float amount, float ridges, float style, coreimage::destination dest) {
            float2 h = box.zw * 0.5, m = box.xy + h, p = dest.coord(), d = p - m;
            float x = length(d / h);
            if (x >= 1.0) { return src.sample(src.transform(p)); }
            float w = amount * (1.0 - x) * sin(x * ridges * 6.2831853);
            int k = int(style + 0.5);
            if (k == 0) { float a = w * 1.2, cs = cos(a), sn = sin(a); d = float2(d.x * cs - d.y * sn, d.x * sn + d.y * cs); }
            else if (k == 1) { d *= 1.0 + w * 0.6; }
            else { d += w * 0.12 * min(h.x, h.y) * float2(1.0, -1.0); }
            return src.sample(src.transform(m + d));
        }
        """,
        "mfCells": """
        [[stitchable]] float4 mfCells(coreimage::sampler src, coreimage::sampler mean, float2 o, float cell, float seed, float dots, float3 bg, coreimage::destination dest) {
            float2 p = dest.coord(), g = place(p, o, cell); int2 i = int2(floor(g));
            float best = 1e9, order = -1.0; float2 at = g; bool hit = false;
            for (int y = -2; y <= 2; y++) { for (int x = -2; x <= 2; x++) {
                int2 n = i + int2(x, y);
                float2 q = float2(n) + float2(rnd(n, int(seed)), rnd(n, int(seed) + 1));
                float l = length(g - q);
                if (dots > 0.5) { float z = rnd(n, int(seed) + 2); if (l < 0.62 && z > order) { order = z; at = q; hit = true; } }
                else if (l < best) { best = l; at = q; hit = true; }
            } }
            float a = src.sample(src.transform(p)).a;
            float4 c = mean.sample(mean.transform(float2(o.x + at.x * cell, o.y - at.y * cell)));
            if (!hit) { return float4(bg * a, a); }
            return c.a > 0.0 ? float4(unpre(c) * a, a) : src.sample(src.transform(p));
        }
        """,
        "mfFragment": """
        [[stitchable]] float4 mfFragment(coreimage::sampler src, float d, coreimage::destination dest) {
            float2 p = dest.coord();
            return 0.25 * (src.sample(src.transform(p + float2(d, d))) + src.sample(src.transform(p + float2(-d, d)))
                         + src.sample(src.transform(p + float2(d, -d))) + src.sample(src.transform(p + float2(-d, -d))));
        }
        """,
        "mfMezzotint": """
        [[stitchable]] float4 mfMezzotint(coreimage::sample_t c, float2 o, float s, float seed, float type, coreimage::destination dest) {
            float2 q = place(dest.coord(), o, s); int t = int(type + 0.5); float3 v = unpre(c), n;
            for (int k = 0; k < 3; k++) {
                int sd = int(seed) + k * 31;
                if (t < 4) { float w = t == 0 ? 1.0 : t == 1 ? 2.0 : t == 2 ? 1.0 : 3.0; n[k] = rnd(int2(floor(q / w)), sd); if (t == 2) { n[k] = 0.5 * (n[k] + rnd(int2(floor(q / 3.0)), sd + 7)); } }
                else {
                    float len = (t == 4 || t == 7) ? 8.0 : (t == 5 || t == 8) ? 18.0 : 45.0; bool stroke = t > 6;
                    float w = stroke ? 2.0 : 1.0; int row = int(floor(q.y / w));
                    float x = q.x / len + 40.0 * rnd(int2(row, 3), sd);
                    n[k] = stroke ? clamp(0.5 + 0.9 * noise(float2(x * 2.0, float(row) * 0.71), sd), 0.0, 1.0) : rnd(int2(int(floor(x)), row), sd);
                }
            }
            float3 made = select(float3(0.0), float3(1.0), v > n);
            return float4(mix(v, made, min(s, 1.0)) * c.a, c.a);                // seen smaller, the dots are their mean
        }
        """,
        "mfDiffuse": """
        [[stitchable]] float4 mfDiffuse(coreimage::sampler src, float2 o, float s, float seed, float mode, coreimage::destination dest) {
            float2 p = dest.coord(); int2 q = int2(floor(place(p, o, s)));
            float2 d = floor(float2(rnd(q, int(seed)), rnd(q, int(seed) + 1)) * 3.0) - 1.0;
            float4 a = src.sample(src.transform(p)), b = src.sample(src.transform(p + d * s));
            if (mode > 0.5 && mode < 1.5) { return luma(b.rgb) < luma(a.rgb) ? b : a; }
            if (mode > 1.5) { return luma(b.rgb) > luma(a.rgb) ? b : a; }
            return b;
        }
        """,
        "mfTiles": """
        [[stitchable]] float4 mfTiles(coreimage::sampler src, float4 box, float tile, float far, float seed, float fill, float3 fg, float3 bg, coreimage::destination dest) {
            float2 p = dest.coord();
            if (p.x < floor(box.x) || p.y < floor(box.y) || p.x > ceil(box.x + box.z) || p.y > ceil(box.y + box.w)) { return float4(0.0); }
            float2 g = float2(p.x - box.x, box.y + box.w - p.y) / tile; int2 i = int2(floor(g));
            float4 here = src.sample(src.transform(p)); float order = -1.0; float2 from = p; bool hit = false;
            for (int y = -1; y <= 1; y++) { for (int x = -1; x <= 1; x++) {
                int2 n = i + int2(x, y);
                if (n.x < 0 || n.y < 0 || float(n.x) * tile >= box.z || float(n.y) * tile >= box.w) { continue; }
                float2 d = (float2(rnd(n, int(seed)), rnd(n, int(seed) + 1)) * 2.0 - 1.0) * far, q = g - d - float2(n);
                float z = rnd(n, int(seed) + 2);
                if (q.x >= 0.0 && q.y >= 0.0 && q.x < 1.0 && q.y < 1.0 && z > order) { order = z; from = p + float2(-d.x, d.y) * tile; hit = true; }
            } }
            if (hit) { return src.sample(src.transform(from)); }
            int k = int(fill + 0.5);
            return k == 0 ? float4(bg * here.a, here.a) : k == 1 ? float4(fg * here.a, here.a) : k == 2 ? float4(here.a - here.rgb, here.a) : here;
        }
        """,
        "mfContour": """
        [[stitchable]] float4 mfContour(coreimage::sampler src, float level, float upper, float s, coreimage::destination dest) {
            float2 p = dest.coord(); float4 c = src.sample(src.transform(p)); float3 v = unpre(c), lo = v, hi = v;
            const float2 near[4] = { float2(1, 0), float2(-1, 0), float2(0, 1), float2(0, -1) };
            for (int k = 0; k < 4; k++) { float3 n = unpre(src.sample(src.transform(p + near[k]))); lo = min(lo, n); hi = max(hi, n); }
            bool3 line = upper > 0.5 ? ((v >= level) && (lo < level)) : ((v < level) && (hi >= level));
            return float4(select(float3(1.0), float3(1.0 - min(s, 1.0)), line) * c.a, c.a);        // seen smaller, the lines are fainter
        }
        """,
        "mfWind": """
        [[stitchable]] float4 mfWind(coreimage::sampler src, float2 o, float s, float seed, float method, float dir, coreimage::destination dest) {
            float2 p = dest.coord(); int row = int(floor(place(p, o, s).y)); int m = int(method + 0.5);
            float r = rnd(int2(row, 1), int(seed)), len = m == 1 ? 12.0 + 70.0 * r : 3.0 + 24.0 * r * r;
            float shift = m == 2 ? floor(12.0 * rnd(int2(row, 2), int(seed))) : 0.0;
            float4 c = src.sample(src.transform(p + float2(dir * shift * s, 0.0))), out = c;
            float base = luma(c.rgb);
            int n = int(min(len, 82.0));
            for (int i = 1; i <= n; i++) {
                float4 v = src.sample(src.transform(p + float2(dir * (float(i) + shift) * s, 0.0)));
                float w = 1.0 - float(i) / (len + 1.0);
                if (luma(v.rgb) > base + 0.06) { float4 t = mix(c, v, m == 1 ? sqrt(w) : w); if (luma(t.rgb) > luma(out.rgb)) { out = t; } }
            }
            return out;
        }
        """,
        "mfTensor": """
        [[stitchable]] float4 mfTensor(coreimage::sampler src, float w, coreimage::destination dest) {
            float2 p = dest.coord(); float3 s[9];
            for (int j = 0; j < 3; j++) { for (int i = 0; i < 3; i++) { s[j * 3 + i] = src.sample(src.transform(p + float2(float(i - 1), float(j - 1)) * w)).rgb; } }
            float3 x = (s[2] + 2.0 * s[5] + s[8]) - (s[0] + 2.0 * s[3] + s[6]), y = (s[6] + 2.0 * s[7] + s[8]) - (s[0] + 2.0 * s[1] + s[2]);
            return float4(dot(x, x), dot(y, y), dot(x, y), 1.0);
        }
        """,
        // Each pixel takes the calmest of the eight wedges round it: flat dabs with clean edges.
        "mfDabs": """
        [[stitchable]] float4 mfDabs(coreimage::sampler src, float r, coreimage::destination dest) {
            float2 p = dest.coord(); int k = int(min(ceil(r), 6.0)); float step = r / float(k);
            float4 m[8]; float3 q[8]; float n[8];
            for (int i = 0; i < 8; i++) { m[i] = float4(0.0); q[i] = float3(0.0); n[i] = 0.0; }
            for (int y = -k; y <= k; y++) { for (int x = -k; x <= k; x++) {
                float2 d = float2(float(x), float(y)); float l = length(d) / float(k);
                if (l > 1.02) { continue; }
                float4 c = src.sample(src.transform(p + d * step)); float w = exp(-1.5 * l * l);
                if (x == 0 && y == 0) { for (int i = 0; i < 8; i++) { m[i] += c * w; q[i] += c.rgb * c.rgb * w; n[i] += w; } continue; }
                float a = angle(d.y, d.x) / 0.78539816 + 8.0; int i = int(floor(a)) % 8; float f = a - floor(a);
                m[i] += c * w * (1.0 - f); q[i] += c.rgb * c.rgb * w * (1.0 - f); n[i] += w * (1.0 - f);
                int j = (i + 1) % 8; m[j] += c * w * f; q[j] += c.rgb * c.rgb * w * f; n[j] += w * f;
            } }
            float4 out = float4(0.0); float all = 0.0;
            for (int i = 0; i < 8; i++) {
                float4 c = m[i] / n[i]; float3 v = max(q[i] / n[i] - c.rgb * c.rgb, 0.0);
                float w = 1.0 / (1.0 + pow(40.0 * sqrt(v.r + v.g + v.b), 8.0));
                out += c * w; all += w;
            }
            return out / all;
        }
        """,
        // Averages along the way the picture runs: across the tensor's stronger direction.
        "mfFlow": """
        static float2 along(coreimage::sampler t, float2 p, float2 was) {
            float4 v = t.sample(t.transform(p)); float a = 0.5 * angle(2.0 * v.z, v.x - v.y) + 1.5707963;
            float2 d = float2(cos(a), sin(a)); return dot(d, was) < 0.0 ? -d : d;
        }
        [[stitchable]] float4 mfFlow(coreimage::sampler src, coreimage::sampler t, float len, float step, float2 o, float grain, float seed, coreimage::destination dest) {
            float2 p = dest.coord(), start = along(t, p, float2(1.0, 0.0)); float4 acc = float4(0.0); float all = 0.0;
            int n = int(min(ceil(len / step), 24.0));
            for (int side = 0; side < 2; side++) {
                float2 q = p, d = side == 0 ? start : -start;
                for (int i = side; i <= n; i++) {
                    if (i > 0) { q += d * step; d = along(t, q, d); }
                    float x = float(i) / float(n + 1), w = 1.0 - x * x;
                    acc += w * (grain > 0.0 ? float4(noise(place(q, o, grain), int(seed)) + 0.5 * noise(place(q, o, grain * 0.5), int(seed) + 5)) : src.sample(src.transform(q))); all += w;
                }
            }
            return acc / all;
        }
        """,
        "mfBristle": """
        [[stitchable]] float4 mfBristle(coreimage::sample_t c, coreimage::sampler h, float2 light, float amount, coreimage::destination dest) {
            float2 p = dest.coord();
            float d = h.sample(h.transform(p - light)).r - h.sample(h.transform(p + light)).r;
            float3 v = unpre(c); float e = clamp(d * amount, -0.6, 0.6);
            v = e > 0.0 ? v + (1.0 - v) * e * 0.55 : v * (1.0 + e);
            return float4(clamp(v, 0.0, 1.0) * c.a, c.a);
        }
        """,
    ]

    nonisolated(unsafe) private static var compiled: [String: CIKernel] = [:]
    private static let lock = NSLock()

    static func kernel(_ name: String) -> CIKernel {
        lock.lock(); defer { lock.unlock() }
        if let k = compiled[name] { return k }
        let plain = SmartFilterKernels.plain(name)
        do {
            let ks = try CIKernel.kernels(withMetalString: "// photon filter kernel: \(name)\n" + SmartFilterKernels.top(name) + common + (sources[plain] ?? ShapeFilterKernels.sources[plain] ?? ""))
            guard let k = ks.first(where: { $0.name == plain }) else { fatalError("No kernel named \(name)") }
            compiled[name] = k
            return k
        } catch { fatalError("Filter kernel \(name) failed to compile: \(error)") }
    }

    static func color(_ name: String, _ extent: CGRect, _ args: [Any]) -> CIImage? { (kernel(name) as? CIColorKernel)?.apply(extent: extent, arguments: args) }

    /// A kernel reading up to `reach` px round each pixel.
    static func near(_ name: String, _ extent: CGRect, _ reach: CGFloat, _ args: [Any]) -> CIImage? {
        kernel(name).apply(extent: extent, roiCallback: { _, r in r.insetBy(dx: -reach - 2, dy: -reach - 2) }, arguments: args)
    }

    /// A kernel reading anywhere in `area`.
    static func whole(_ name: String, _ extent: CGRect, _ area: CGRect, _ args: [Any]) -> CIImage? {
        kernel(name).apply(extent: extent, roiCallback: { _, r in r.union(area) }, arguments: args)
    }
}

enum MoreFilters {
    /// nil when it isn't one of these, or there is nothing to do at this scale.
    static func run(_ f: SmartFilter, _ img: CIImage, _ clamped: CIImage, _ ctx: SmartFilterContext) -> CIImage? {
        typealias K = MoreFilterKernels
        let s = ctx.scale, ext = ctx.extent, b = ctx.bounds, frame = ctx.layerFrame ?? b
        let o = CIVector(x: frame.minX, y: frame.maxY), box = CIVector(x: b.minX, y: b.minY, z: b.width, w: b.height)
        func vec(_ c: RGB) -> CIVector { CIVector(x: c.r, y: c.g, z: c.b) }
        let fg = vec(f.foreground), bg = vec(f.background), seed = Double(f.seed)
        func unsharp(_ radius: CGFloat, _ amount: Double, _ threshold: Double) -> CIImage? {
            guard radius * s >= 0.05 else { return nil }
            return SmartFilterKernels.color("sfUnsharp", ext, [img, SmartFilterEngine.gaussian(img, sigma: radius * s), amount * Double(min(s, 1)), threshold])
        }
        switch f.kind {
        case .average:
            let mean = img.applyingFilter("CIAreaAverage", parameters: [kCIInputExtentKey: CIVector(cgRect: ext)]).clampedToExtent()
            return K.color("mfAverage" + (ctx.light ? SmartFilterKernels.open : ""), ext, [img, mean])
        case .blurOnce: return SmartFilterEngine.gaussian(img, sigma: 0.6 * s)
        case .blurMore: return SmartFilterEngine.gaussian(img, sigma: 1.1 * s)
        case .sharpenOnce: return unsharp(0.6, 0.8, 0)
        case .sharpenMore: return unsharp(0.6, 2.4, 0)
        case .sharpenEdges: return unsharp(0.6, 1.4, 6)
        case .despeckle:
            guard s >= 0.5, let m = SmartFilterEngine.median(clamped, r: max(1, s), ext: ext),
                  let blur = SmartFilterKernels.general("sfSurface", ext, reach: 2 * s, [m.clampedToExtent(), 2 * s, max(1, s), 12.0 / 255]) else { return nil }
            return blur
        case .solarize: return K.color("mfSolarize", ext, [img])
        case .clouds, .differenceClouds:
            let mode = f.kind == .differenceClouds ? 1.0 : (f.values["stark"] ?? 0) >= 0.5 ? 2.0 : 0.0
            return K.color("mfClouds", ext, [img, o, s, seed, fg, bg, mode])
        case .fibers: return K.color("mfFibers", ext, [img, o, s, seed, fg, bg, f.value("variance"), f.value("strength")])
        case .lensFlare:
            let at = CIVector(x: frame.minX + frame.width * f.value("centerx") / 100, y: frame.maxY - frame.height * f.value("centery") / 100)
            return K.color("mfFlare" + (ctx.light ? SmartFilterKernels.open : ""), ext, [img, at, CIVector(x: frame.midX, y: frame.midY), max(frame.width, frame.height), f.value("brightness") / 100, f.value("lens")])
        case .polarCoordinates: return K.whole("mfPolar", ext, b, [clamped, box, f.value("method")])
        case .zigZag: return K.whole("mfZigZag", ext, b, [clamped, box, f.value("amount") / 100, f.value("ridges"), f.value("style")])
        case .crystallize, .pointillize:
            let cell = CGFloat(f.value("cell")) * s
            guard cell >= 1 else { return nil }
            let mean = clamped.applyingFilter("CIBoxBlur", parameters: [kCIInputRadiusKey: max(cell * 0.4, 0.5)])
            return K.near("mfCells", ext, cell * 3, [clamped, mean, o, cell, seed, f.kind == .pointillize ? 1.0 : 0.0, bg])
        case .facet: return s < 0.34 ? nil : K.near("mfDabs", ext, 3 * s, [clamped, 3 * s])
        case .fragment: return K.near("mfFragment", ext, 4 * s, [clamped, 4 * s])
        case .mezzotint: return K.color("mfMezzotint", ext, [img, o, s, seed, f.value("type")])
        case .diffuse:
            if f.value("mode") > 2.5 {
                guard let t = tensor(clamped, ext, sigma: 1.5 * s) else { return nil }
                return flow(clamped, t, ext, length: 6 * s, o)
            }
            return K.near("mfDiffuse", ext, 2 * s, [clamped, o, s, seed, f.value("mode")])
        case .tiles:
            let tile = b.height / f.value("number")
            guard tile >= 1 else { return nil }
            // the whole canvas: made only as big as the layer, Core Image repeats its outermost pixels to the canvas's edge
            return K.near("mfTiles", ext, tile * 2, [clamped, box, tile, f.value("offset") / 100, seed, f.value("fill"), fg, bg])
        case .traceContour: return K.near("mfContour", ext, 1, [clamped, f.value("level") / 255, f.value("edge"), s])
        case .wind: return K.near("mfWind", ext, 96 * s, [clamped, o, s, seed, f.value("method"), f.value("direction") < 0.5 ? 1.0 : -1.0])
        case .oilPaint: return oilPaint(f, clamped, ctx, o)
        case .custom, .displace, .shear, .extrude: return ShapeFilters.run(f, ctx.scale == 1 ? img.clampedToExtent() : clamped, ctx)      // at 100 % the outermost pixels are real ones
        default: return nil
        }
    }

    /// Which way the picture runs at each place, smoothed over `sigma` px.
    private static func tensor(_ clamped: CIImage, _ ext: CGRect, sigma: CGFloat) -> CIImage? {
        MoreFilterKernels.near("mfTensor", ext, 2, [clamped, 1.0])?.clampedToExtent().applyingGaussianBlur(sigma: Double(max(sigma, 0.7)))
    }

    private static func flow(_ src: CIImage, _ t: CIImage, _ ext: CGRect, length: CGFloat, _ o: CIVector, grain: CGFloat = 0, seed: Double = 0) -> CIImage? {
        guard length >= 0.5 else { return grain > 0 ? nil : src.cropped(to: ext) }
        return MoreFilterKernels.near("mfFlow", ext, length + 2, [src, t, length, max(1, length / 24), o, grain, seed])
    }

    private static func oilPaint(_ f: SmartFilter, _ clamped: CIImage, _ ctx: SmartFilterContext, _ o: CIVector) -> CIImage? {
        let s = ctx.scale, ext = ctx.extent
        let style = CGFloat(f.value("stylization")), clean = CGFloat(f.value("cleanliness")), scale = CGFloat(f.value("scale"))
        guard let t = tensor(clamped, ext, sigma: (1 + style * 1.2) * s) else { return nil }
        var img = clamped
        let dab = (1.5 + clean * 0.9) * s
        if dab >= 0.75, let d = MoreFilterKernels.near("mfDabs", ext, dab, [clamped, dab]) { img = d.clampedToExtent() }
        guard let paint = flow(img, t, ext, length: (1 + style * 2.5) * s, o) else { return nil }
        let shine = f.value("shine"), detail = f.value("bristle"), grain = max(scale * 2.5, 1.2) * s
        // bristles finer than a pixel aren't seen
        guard f.value("lighting") >= 0.5, shine > 0, detail > 0, grain >= 0.6,
              let h = flow(img, t, ext, length: (8 + style * 3 + scale * 6) * s, o, grain: grain, seed: 11) else { return paint }
        let a = f.value("angle") * .pi / 180, d = max(grain * 0.3, 0.5)
        return MoreFilterKernels.near("mfBristle", ext, d + 1, [paint, h.clampedToExtent(), CIVector(x: cos(a) * d, y: sin(a) * d), shine * detail / 10 * 0.9]) ?? paint
    }
}
