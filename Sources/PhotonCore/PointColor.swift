import CoreImage
import Foundation

/// One Point Color swatch: a picked colour and how to shift colours near it.
public struct PointColorSwatch: Codable, Equatable, Hashable, Sendable, Identifiable {
    public var id = UUID()
    /// The picked colour, sRGB display values 0…1.
    public var color: RGB
    /// Shifts, −100…100.
    public var hueShift: Double = 0
    public var saturationShift: Double = 0
    public var luminanceShift: Double = 0
    /// 0…100: how far from the picked colour the change reaches (default 50).
    public var range: Double = 50
    public init(color: RGB) { self.color = color }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = (try? c.decodeIfPresent(UUID.self, forKey: .id)) ?? UUID()
        color = (try? c.decodeIfPresent(RGB.self, forKey: .color)) ?? RGB(0.5, 0.5, 0.5)
        hueShift = (try? c.decodeIfPresent(Double.self, forKey: .hueShift)) ?? 0
        saturationShift = (try? c.decodeIfPresent(Double.self, forKey: .saturationShift)) ?? 0
        luminanceShift = (try? c.decodeIfPresent(Double.self, forKey: .luminanceShift)) ?? 0
        range = (try? c.decodeIfPresent(Double.self, forKey: .range)) ?? 50
    }
}

/// Lightroom's Point Color: up to 8 picked colours, each with its own shifts.
public struct PointColorParams: Codable, Equatable, Hashable, Sendable {
    public static let maxSwatches = 8
    public var swatches: [PointColorSwatch] = []
    public init() {}

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        swatches = Array(((try? c.decodeIfPresent([PointColorSwatch].self, forKey: .swatches)) ?? []).prefix(Self.maxSwatches))
    }

    public var isDefault: Bool { swatches.isEmpty }
}

extension PointColorSwatch {
    /// True when the swatch changes anything.
    public var isActive: Bool { hueShift != 0 || saturationShift != 0 || luminanceShift != 0 }
}

/// Point Color: each swatch selects colours near its picked colour (by hue, saturation and
/// lightness in Oklab, with a smooth falloff whose reach is Range) and shifts them. Runs after
/// HSL on linear extended sRGB; the picked colour is gamma-2.2 sRGB of the image this stage sees.
public enum PointColor {
    public static func apply(_ img: CIImage, _ p: PointColorParams) -> CIImage {
        let active = p.swatches.prefix(PointColorParams.maxSwatches).filter(\.isActive)
        guard !active.isEmpty else { return img }
        var picks: [CIVector] = [], shifts: [CIVector] = []
        for i in 0..<PointColorParams.maxSwatches {
            guard i < active.count else {
                picks.append(CIVector(x: 0, y: 0, z: 0, w: 1)); shifts.append(CIVector(x: 0, y: 0, z: 0, w: 0))
                continue
            }
            let s = active[i]
            let lab = oklab(s.color)
            picks.append(CIVector(x: lab.L, y: lab.a, z: lab.b, w: reach(s.range)))
            shifts.append(CIVector(x: clamp(s.hueShift) / 100 * maxHueShift * .pi / 180,
                                   y: clamp(s.saturationShift) / 100,
                                   z: clamp(s.luminanceShift) / 100, w: 1))
        }
        let out = PointColorKernels.color("pointColor").apply(extent: img.extent, arguments: [img] + picks + shifts)
        return out?.cropped(to: img.extent) ?? img
    }

    /// Hue Shift ±100 turns hues by up to this many degrees.
    public static let maxHueShift = 35.0

    /// How far the selection reaches for a Range of 0…100: 0.4× … 1× (at 50) … 2.5× the base tolerances.
    static func reach(_ range: Double) -> Double { 0.4 * pow(6.25, min(100, max(0, range)) / 100) }

    private static func clamp(_ v: Double) -> Double { min(100, max(-100, v)) }

    /// Oklab of a gamma-2.2 sRGB colour (the swatch's colour space).
    static func oklab(_ c: RGB) -> (L: Double, a: Double, b: Double) {
        func lin(_ v: Double) -> Double { pow(min(max(v, 0), 1), 2.2) }
        let r = lin(c.r), g = lin(c.g), b = lin(c.b)
        let l = cbrt(0.4122214708 * r + 0.5363325363 * g + 0.0514459929 * b)
        let m = cbrt(0.2119034982 * r + 0.6806995451 * g + 0.1073969566 * b)
        let s = cbrt(0.0883024619 * r + 0.2817188376 * g + 0.6299787005 * b)
        return (0.2104542553 * l + 0.7936177850 * m - 0.0040720468 * s,
                1.9779984951 * l - 2.4285922050 * m + 0.4505937099 * s,
                0.0259040371 * l + 0.7827717662 * m - 0.8086757660 * s)
    }

    /// The colour Point Color sees around a normalised point `p` (warped photo before crop,
    /// top-left origin): the developed photo up to and including HSL, as gamma-2.2 sRGB, so a
    /// picked colour selects itself exactly. `maxDimension` should match the preview's proxy
    /// so raster sources reuse their cached thumbnail.
    public static func sampleColor(_ src: SourceImage, _ e: EditSettings, at p: CGPoint, maxDimension: CGFloat = 768) -> RGB {
        var before = e
        before.pointColor = PointColorParams()
        before.colorGrading = ColorGradingParams()
        let img = Pipeline.develop(src, before, maxDimension: maxDimension)
        let w = img.extent.width, h = img.extent.height
        let r = max(2, min(w, h) * 0.006)
        let c = CGPoint(x: img.extent.minX + p.x * w, y: img.extent.minY + (1 - p.y) * h)
        let area = img.cropped(to: CGRect(x: c.x - r, y: c.y - r, width: 2 * r, height: 2 * r).intersection(img.extent))
        guard !area.extent.isEmpty else { return RGB(0.5, 0.5, 0.5) }
        let m = AutoWhiteBalance.meanRGB(area)
        func enc(_ v: Double) -> Double { pow(min(max(v, 0), 1), 1 / 2.2) }
        return RGB(enc(m.0), enc(m.1), enc(m.2))
    }
}

enum PointColorKernels {
    static let source = """
    #include <CoreImage/CoreImage.h>
    using namespace metal;

    static float cbrt3(float v) { return sign(v) * pow(abs(v), 1.0 / 3.0); }

    static float3 toLab(float3 c) {
        float l = cbrt3(dot(c, float3(0.4122214708, 0.5363325363, 0.0514459929)));
        float m = cbrt3(dot(c, float3(0.2119034982, 0.6806995451, 0.1073969566)));
        float s = cbrt3(dot(c, float3(0.0883024619, 0.2817188376, 0.6299787005)));
        float3 q = float3(l, m, s);
        return float3(dot(q, float3(0.2104542553, 0.7936177850, -0.0040720468)),
                      dot(q, float3(1.9779984951, -2.4285922050, 0.4505937099)),
                      dot(q, float3(0.0259040371, 0.7827717662, -0.8086757660)));
    }

    static float3 fromLab(float3 c) {
        float l = c.x + 0.3963377774 * c.y + 0.2158037573 * c.z;
        float m = c.x - 0.1055613458 * c.y - 0.0638541728 * c.z;
        float s = c.x - 0.0894841775 * c.y - 1.2914855480 * c.z;
        float3 q = float3(l * l * l, m * m * m, s * s * s);
        return float3(dot(q, float3(4.0767416621, -3.3077115913, 0.2309699292)),
                      dot(q, float3(-1.2684380046, 2.6097574011, -0.3413193965)),
                      dot(q, float3(-0.0041960863, -0.7034186147, 1.7076147010)));
    }

    // Saturation-like measure that stays put across the light and shade of one surface.
    static float satOf(float L, float C) { return C / (max(L, 0.0) + 0.08); }

    // How much a pixel (Oklab `x`) belongs to a swatch picked at `p.xyz`, reach `p.w`.
    // Distances in lightness, saturation and hue (hue only counts where both colours have
    // colour), each against its own tolerance, combined and faded out smoothly.
    static float weight(float3 x, float4 p) {
        float C = length(x.yz), C0 = length(p.yz);
        float S = satOf(x.x, C), S0 = satOf(p.x, C0);
        float f = p.w;
        float dL = (x.x - p.x) / (0.22 * f);
        float dS = (S - S0) / ((0.04 + 0.3 * S0) * f);
        float dh = atan2(p.y * x.z - p.z * x.y, p.y * x.y + p.z * x.z);
        float cc = sqrt(C * C0);
        float conf = cc / (cc + 0.02);
        float dH = dh / (0.35 * f) * conf;
        float d = sqrt(dL * dL + dS * dS + dH * dH);
        return 1.0 - smoothstep(0.5, 2.0, d);
    }

    // Up to 8 swatches: p = picked Oklab + reach, q = (hue turn in radians, saturation −1…1,
    // luminance −1…1, active). Each swatch's selection is measured on the original colour.
    [[stitchable]] float4 pointColor(coreimage::sample_t s,
                                     float4 p0, float4 p1, float4 p2, float4 p3, float4 p4, float4 p5, float4 p6, float4 p7,
                                     float4 q0, float4 q1, float4 q2, float4 q3, float4 q4, float4 q5, float4 q6, float4 q7) {
        float4 P[8] = { p0, p1, p2, p3, p4, p5, p6, p7 };
        float4 Q[8] = { q0, q1, q2, q3, q4, q5, q6, q7 };
        float3 lab = toLab(s.rgb);
        float turn = 0.0, sat = 0.0, lum = 0.0;
        for (int i = 0; i < 8; i++) {
            if (Q[i].w == 0.0) continue;
            float w = weight(lab, P[i]);
            turn += w * Q[i].x; sat += w * Q[i].y; lum += w * Q[i].z;
        }
        if (turn == 0.0 && sat == 0.0 && lum == 0.0) return s;
        sat = clamp(sat, -1.0, 1.0); lum = clamp(lum, -1.0, 1.0);

        float2 ab = lab.yz;
        float cs = cos(turn), sn = sin(turn);
        ab = float2(ab.x * cs - ab.y * sn, ab.x * sn + ab.y * cs);
        ab *= 1.0 + sat;

        // Luminance: a gentle curve on Oklab lightness that never clips; darkening is a plain
        // exposure change (colour kept), brightening lets colour thin out a little like light does.
        float L = lab.x, L2 = L;
        if (lum != 0.0 && L > 1e-4) {
            float Lc = min(L, 1.0);
            L2 = pow(Lc, exp2(-lum * 0.75)) + (L - Lc);
            float k = L2 / L;
            ab *= lum < 0.0 ? k : sqrt(k);
        }
        float3 out = fromLab(float3(L2, ab));

        // Pull colours pushed past the sRGB floor back towards their grey.
        float floorV = min(0.0, min(s.r, min(s.g, s.b)));
        float lo = min(out.r, min(out.g, out.b));
        if (lo < floorV) {
            float g = L2 * L2 * L2;
            float t = clamp((g - floorV) / max(g - lo, 1e-6), 0.0, 1.0);
            out = g + t * (out - g);
        }
        return float4(out, s.a);
    }
    """

    /// Each kernel is compiled from its own tagged copy of the source (see `DetailKernels`).
    nonisolated(unsafe) private static var compiled: [String: CIKernel] = [:]
    private static let lock = NSLock()

    static func kernel(_ name: String) -> CIKernel {
        lock.lock(); defer { lock.unlock() }
        if let k = compiled[name] { return k }
        do {
            let ks = try CIKernel.kernels(withMetalString: "// photon point color kernel: \(name)\n" + source)
            guard let k = ks.first(where: { $0.name == name }) else { fatalError("No kernel named \(name)") }
            compiled[name] = k
            return k
        } catch {
            fatalError("Point Color kernels failed to compile: \(error)")
        }
    }

    static func color(_ name: String) -> CIColorKernel { kernel(name) as! CIColorKernel }
}
