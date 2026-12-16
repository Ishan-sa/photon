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
        let m = matrix(p)
        let tint = min(100, max(-100, p.shadowsTint)) / 100
        let args: [Any] = [img,
                           CIVector(x: m.m[0], y: m.m[1], z: m.m[2]),
                           CIVector(x: m.m[3], y: m.m[4], z: m.m[5]),
                           CIVector(x: m.m[6], y: m.m[7], z: m.m[8]),
                           tint]
        return CalibrationKernels.color("calibrate").apply(extent: img.extent, arguments: args)?.cropped(to: img.extent) ?? img
    }

    /// The gamma-space matrix (row-major) for the primaries; identity when they are untouched.
    /// M = I + 1.5 · Σ (f·R(θ)·v − v) vᵀ, with v = eᵢ − (⅓,⅓,⅓) the primary's chroma axis.
    public static func matrix(_ p: CalibrationParams) -> Matrix3 {
        let sets = [(p.redHue, p.redSaturation), (p.greenHue, p.greenSaturation), (p.blueHue, p.blueSaturation)]
        if sets.allSatisfy({ $0.0 == 0 && $0.1 == 0 }) { return .identity }
        var m = Matrix3.identity.m
        for (i, (h, s)) in sets.enumerated() {
            var v = (-1 / 3.0, -1 / 3.0, -1 / 3.0)
            if i == 0 { v.0 += 1 } else if i == 1 { v.1 += 1 } else { v.2 += 1 }
            // Hue: ±100 turns the primary ±25° (+ = towards the next primary: red→yellow, green→cyan, blue→purple)
            let r = rotate(v, degrees: min(100, max(-100, h)) / 100 * 25)
            // Saturation: ±100 stretches the primary's share of every colour by ±45 %
            let f = 1 + 0.45 * min(100, max(-100, s)) / 100
            let d = [f * r.0 - v.0, f * r.1 - v.1, f * r.2 - v.2]
            let w = [v.0, v.1, v.2]
            for row in 0..<3 { for col in 0..<3 { m[row * 3 + col] += 1.5 * d[row] * w[col] } }
        }
        return Matrix3(m)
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

    // Linear RGB in. r0…r2 = gamma-space matrix rows. tint = −1 (green) … +1 (magenta) in the shadows.
    [[stitchable]] float4 calibrate(coreimage::sample_t s, float3 r0, float3 r1, float3 r2, float tint) {
        float3 c = s.rgb;
        float3 o = c;
        if (!(r0.x == 1.0 && r1.y == 1.0 && r2.z == 1.0 && r0.y == 0.0 && r0.z == 0.0 && r1.x == 0.0 && r1.z == 0.0 && r2.x == 0.0 && r2.y == 0.0)) {
            float3 g = sign(c) * pow(abs(c), float3(1.0 / 2.2));
            float3 q = float3(dot(r0, g), dot(r1, g), dot(r2, g));
            o = sign(q) * pow(abs(q), float3(2.2));
            // hold each pixel's brightness; greys are untouched by the matrix anyway
            float Y = dot(c, LUM), Yo = dot(o, LUM);
            if (Y > 1e-6 && Yo > 1e-6) o *= clamp(Y / Yo, 0.5, 2.0);
            else o = c;
            // pull anything pushed out of 0…1 back towards grey, keeping hue and brightness
            float Yn = dot(o, LUM);
            float mn = min(o.r, min(o.g, o.b)), mx = max(o.r, max(o.g, o.b));
            float cmx = max(1.0, max(c.r, max(c.g, c.b)));
            float t = 1.0;
            if (mn < 0.0 && min(c.r, min(c.g, c.b)) >= 0.0) t = min(t, Yn / (Yn - mn));
            if (mx > cmx && Yn < cmx) t = min(t, (cmx - Yn) / (mx - Yn));
            o = Yn + (o - Yn) * max(t, 0.0);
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
