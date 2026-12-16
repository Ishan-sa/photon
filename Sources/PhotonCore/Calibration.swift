import CoreImage
import Foundation

/// Lightroom's Calibration panel: shadow tint and the red/green/blue primaries, −100…100 each.
public struct CalibrationParams: Codable, Equatable, Hashable, Sendable {
    public var shadowsTint: Double = 0
    public var redHue: Double = 0
    public var redSaturation: Double = 0
    public var greenHue: Double = 0
    public var greenSaturation: Double = 0
    public var blueHue: Double = 0
    public var blueSaturation: Double = 0
    public init() {}

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        func v(_ k: CodingKeys) -> Double { (try? c.decodeIfPresent(Double.self, forKey: k)) ?? 0 }
        shadowsTint = v(.shadowsTint); redHue = v(.redHue); redSaturation = v(.redSaturation)
        greenHue = v(.greenHue); greenSaturation = v(.greenSaturation); blueHue = v(.blueHue); blueSaturation = v(.blueSaturation)
    }

    public var isDefault: Bool { self == CalibrationParams() }
}

/// Lightroom-style calibration. Each primary owns the part of a colour that leans towards it
/// (its opponent axis: red vs cyan, green vs magenta, blue vs yellow) in a gamma-encoded,
/// "linear-ish" RGB. Hue turns that part around the grey axis; Saturation stretches or shrinks it.
/// The result is one 3×3 matrix, so every colour shifts smoothly and greys never move; moving all
/// three primaries together equals a global hue/saturation change. Blue Saturation + therefore
/// makes skies bluer *and* skin more orange: the well-known "teal/orange pop".
/// Brightness is held per pixel and anything pushed out of gamut is pulled back towards grey.
/// Shadows Tint pushes the dark tones towards green (−) or magenta (+).
/// Runs early, right after noise reduction (before dehaze and tone), like a camera profile tweak.
public enum Calibration {
    public static func apply(_ img: CIImage, _ p: CalibrationParams) -> CIImage {
        guard !p.isDefault else { return img }
        let m = matrix(p), h = hueShifts(p)
        let tint = min(100, max(-100, p.shadowsTint)) / 100
        func vec(_ t: (Double, Double, Double)) -> CIVector { CIVector(x: t.0, y: t.1, z: t.2) }
        let args: [Any] = [img,
                           CIVector(x: m.m[0], y: m.m[1], z: m.m[2]),
                           CIVector(x: m.m[3], y: m.m[4], z: m.m[5]),
                           CIVector(x: m.m[6], y: m.m[7], z: m.m[8]),
                           vec(h[0]), vec(h[1]), vec(h[2]), tint]
        return CalibrationKernels.color("calibrate").apply(extent: img.extent, arguments: args)?.cropped(to: img.extent) ?? img
    }

    /// The primary's chroma axis vᵢ = eᵢ − (⅓,⅓,⅓).
    static func axis(_ i: Int) -> (Double, Double, Double) {
        (i == 0 ? 2 / 3.0 : -1 / 3.0, i == 1 ? 2 / 3.0 : -1 / 3.0, i == 2 ? 2 / 3.0 : -1 / 3.0)
    }

    /// Saturation factor: ±100 stretches the primary's share of every colour by ±45 %.
    static func factor(_ s: Double) -> Double { 1 + 0.45 * min(100, max(-100, s)) / 100 }

    /// The gamma-space saturation matrix (row-major); identity when no saturation moved.
    /// M = I + 1.5 · Σ (fᵢ − 1) vᵢ vᵢᵀ. Saturation uses the whole axis (red *and* cyan), which is
    /// what makes Blue Saturation + warm the skin as it deepens the sky.
    public static func matrix(_ p: CalibrationParams) -> Matrix3 {
        let sats = [p.redSaturation, p.greenSaturation, p.blueSaturation]
        if sats.allSatisfy({ $0 == 0 }) { return .identity }
        var m = Matrix3.identity.m
        for (i, s) in sats.enumerated() {
            let v = axis(i), k = 1.5 * (factor(s) - 1)
            let a = [v.0, v.1, v.2]
            for row in 0..<3 { for col in 0..<3 { m[row * 3 + col] += k * a[row] * a[col] } }
        }
        return Matrix3(m)
    }

    /// Per primary, how a colour's lean towards it moves when the Hue turns it: 1.5 · f · (R(θ)v − v).
    /// The kernel applies it only to colours on the primary's side of grey (softly), so Red Hue
    /// moves reds and skin without dragging the cyans of a sky along. ±100 = ±25°, + is towards the
    /// next primary (red→yellow, green→cyan, blue→purple).
    public static func hueShifts(_ p: CalibrationParams) -> [(Double, Double, Double)] {
        [(p.redHue, p.redSaturation), (p.greenHue, p.greenSaturation), (p.blueHue, p.blueSaturation)].enumerated().map { i, hs in
            let v = axis(i), r = rotate(v, degrees: min(100, max(-100, hs.0)) / 100 * 25), k = 1.5 * factor(hs.1)
            return (k * (r.0 - v.0), k * (r.1 - v.1), k * (r.2 - v.2))
        }
    }

/// Rodrigues rotation around the grey axis (1,1,1)/√3.
    static func rotate(_ v: (Double, Double, Double), degrees: Double) -> (Double, Double, Double) {
        guard degrees != 0 else { return v }
        let t = degrees * .pi / 180, c = cos(t), s = sin(t), n = 1 / 3.0.squareRoot()
        let k = (n, n, n)
        let cross = (k.1 * v.2 - k.2 * v.1, k.2 * v.0 - k.0 * v.2, k.0 * v.1 - k.1 * v.0)
        let dot = k.0 * v.0 + k.1 * v.1 + k.2 * v.2
        return (v.0 * c + cross.0 * s + k.0 * dot * (1 - c),
                v.1 * c + cross.1 * s + k.1 * dot * (1 - c),
                v.2 * c + cross.2 * s + k.2 * dot * (1 - c))
    }
}

enum CalibrationKernels {
    static let source = """
    #include <CoreImage/CoreImage.h>
    using namespace metal;

    constant float3 LUM = float3(0.2126, 0.7152, 0.0722);

    static float room(float3 p, float3 d) {
        float r = 1e6;
        for (int i = 0; i < 3; i++) {
            if (d[i] > 1e-5) r = min(r, (1.0 - p[i]) / d[i]);
            else if (d[i] < -1e-5) r = min(r, p[i] / -d[i]);
        }
        return max(r, 0.0);
    }

    // Soft positive part: 0 for colours on the far side of grey, a for those leaning in.
    static float lean(float a) { return 0.5 * (a + sqrt(a * a + 0.0004)) - 0.01; }

    // Linear RGB in. r0…r2 = gamma-space saturation matrix rows, hr/hg/hb = hue shifts per primary,
    // tint = −1 (green) … +1 (magenta) in the shadows.
    [[stitchable]] float4 calibrate(coreimage::sample_t s, float3 r0, float3 r1, float3 r2,
                                    float3 hr, float3 hg, float3 hb, float tint) {
        float3 c = s.rgb;
        float3 o = c;
        bool hue = any(hr != 0.0) || any(hg != 0.0) || any(hb != 0.0);
        bool sat = !(all(r0 == float3(1, 0, 0)) && all(r1 == float3(0, 1, 0)) && all(r2 == float3(0, 0, 1)));
        if (hue || sat) {
            float3 g = sign(c) * pow(abs(c), float3(1.0 / 2.2));
            float m = (g.r + g.g + g.b) / 3.0;
            float3 q = float3(dot(r0, g), dot(r1, g), dot(r2, g))
                     + hr * lean(g.r - m) + hg * lean(g.g - m) + hb * lean(g.b - m);
            o = sign(q) * pow(abs(q), float3(2.2));
            // hold each pixel's brightness; greys are untouched anyway
            float Y = dot(c, LUM), Yo = dot(o, LUM);
            if (Y > 1e-6 && Yo > 1e-6) o *= clamp(Y / Yo, 0.5, 2.0);
            else o = c;
            // never step out of 0…1 (or past the pixel's own HDR peak): stop where the move
            // would clip, so colours already at the edge stay as they were instead of turning odd
            float hiLim = max(1.0, max(c.r, max(c.g, c.b)));
            float t = 1.0;
            for (int i = 0; i < 3; i++) {
                float d = o[i] - c[i];
                if (o[i] > hiLim && d > 1e-6) t = min(t, max(0.0, hiLim - c[i]) / d);
                if (o[i] < 0.0 && d < -1e-6 && c[i] >= 0.0) t = min(t, c[i] / -d);
            }
            o = c + (o - c) * t;
        }

        if (tint != 0.0) {
            // in gamma space, so the tint sits in the visible shadows rather than only in black
            float3 p = pow(clamp(o, 0.0, 1.0), float3(1.0 / 2.2));
            float L = pow(max(dot(clamp(o, 0.0, 1.0), LUM), 0.0), 1.0 / 2.2);
            float w = 1.0 - smoothstep(0.08, 0.55, L);
            float3 d = normalize(float3(0.7152, -0.2848, 0.7152)) * tint;      // magenta, zero luma
            float a = 0.09 * abs(tint) * w;
            float r = room(p, d / abs(tint));
            float3 q = p + (d / abs(tint)) * (r > 1e-6 ? r * (1.0 - exp(-a / r)) : 0.0);
            float Lq = pow(max(dot(pow(q, float3(2.2)), LUM), 0.0), 1.0 / 2.2);
            q = clamp(q + (L - Lq), 0.0, 1.0);
            o += pow(q, float3(2.2)) - pow(p, float3(2.2));
        }
        return float4(o, s.a);
    }
    """

    nonisolated(unsafe) private static var compiled: [String: CIKernel] = [:]
    private static let lock = NSLock()

    static func kernel(_ name: String) -> CIKernel {
        lock.lock(); defer { lock.unlock() }
        if let k = compiled[name] { return k }
        do {
            let ks = try CIKernel.kernels(withMetalString: "// photon calibration kernel: \(name)\n" + source)
            guard let k = ks.first(where: { $0.name == name }) else { fatalError("No kernel named \(name)") }
            compiled[name] = k
            return k
        } catch {
            fatalError("Calibration kernels failed to compile: \(error)")
        }
    }

    static func color(_ name: String) -> CIColorKernel { kernel(name) as! CIColorKernel }
}
