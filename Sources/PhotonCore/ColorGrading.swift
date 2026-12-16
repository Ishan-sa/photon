import CoreImage
import Foundation

/// One colour wheel: hue 0…360°, saturation 0…100, luminance −100…100.
public struct GradeWheel: Codable, Equatable, Hashable, Sendable {
    public var hue: Double = 0
    public var saturation: Double = 0
    public var luminance: Double = 0
    public init() {}
    public init(hue: Double, saturation: Double, luminance: Double = 0) {
        self.hue = hue; self.saturation = saturation; self.luminance = luminance
    }
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        hue = (try? c.decodeIfPresent(Double.self, forKey: .hue)) ?? 0
        saturation = (try? c.decodeIfPresent(Double.self, forKey: .saturation)) ?? 0
        luminance = (try? c.decodeIfPresent(Double.self, forKey: .luminance)) ?? 0
    }
    public var isDefault: Bool { saturation == 0 && luminance == 0 }
}

/// Lightroom's Color Grading: shadows, midtones, highlights and global wheels.
public struct ColorGradingParams: Codable, Equatable, Hashable, Sendable {
    public var shadows = GradeWheel()
    public var midtones = GradeWheel()
    public var highlights = GradeWheel()
    public var global = GradeWheel()
    /// 0…100: how much the three ranges overlap (default 50).
    public var blending: Double = 50
    /// −100…100: moves the split between shadows and highlights (default 0).
    public var balance: Double = 0
    public init() {}

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        func w(_ k: CodingKeys) -> GradeWheel { (try? c.decodeIfPresent(GradeWheel.self, forKey: k)) ?? GradeWheel() }
        shadows = w(.shadows); midtones = w(.midtones); highlights = w(.highlights); global = w(.global)
        blending = (try? c.decodeIfPresent(Double.self, forKey: .blending)) ?? 50
        balance = (try? c.decodeIfPresent(Double.self, forKey: .balance)) ?? 0
    }

    /// True when no wheel does anything (blending/balance alone change nothing).
    public var isNeutral: Bool { shadows.isDefault && midtones.isDefault && highlights.isDefault && global.isDefault }
    public var isDefault: Bool { self == ColorGradingParams() }
}

/// Tints shadows, midtones and highlights (and the whole image) the way Lightroom does: each wheel
/// pushes colour along its hue in a perceptual (gamma 2.2) space, weighted by how much a pixel
/// belongs to that tonal range. Brightness is held where it was unless a Luminance slider moves it,
/// and the push is softly limited by how much room a pixel has, so nothing clips or turns odd.
/// Runs after HSL and Point Color.
public enum ColorGrading {
    public static func apply(_ img: CIImage, _ p: ColorGradingParams) -> CIImage {
        guard !p.isNeutral else { return img }
        let o = min(100, max(0, p.blending)) / 100
        // positive Balance gives the highlights more of the range, so the split moves down
        let pivot = 0.5 - min(100, max(-100, p.balance)) / 100 * 0.3
        let c1 = 0.33 + 0.17 * o                 // where shadows hand over (and 1 − c1 for highlights)
        let hw = 0.04 + 0.46 * o                 // half-width of that hand-over
        let m0 = 0.12 * (1 - o), m1 = 0.2 + 0.35 * o   // midtone plateau and edge, from 0.5
        let args: [Any] = [img, wheel(p.shadows), wheel(p.midtones), wheel(p.highlights), wheel(p.global),
                           CIVector(x: pivot, y: c1, z: hw, w: 0), CIVector(x: m0, y: m1)]
        return GradeKernels.color("colorGrade").apply(extent: img.extent, arguments: args)?.cropped(to: img.extent) ?? img
    }

    /// The wheel's push as (direction × strength, luminance shift). The direction is the hue's
    /// chroma with its brightness removed, normalised so every hue pushes about as hard.
    static func wheel(_ w: GradeWheel) -> CIVector {
        let s = min(100, max(0, w.saturation)) / 100
        let lum = min(100, max(-100, w.luminance)) / 100 * 0.3
        guard s > 0 else { return CIVector(x: 0, y: 0, z: 0, w: lum) }
        let d = chromaDirection(hue: w.hue)
        let a = 0.35 * pow(s, 1.3)               // gentle at low saturation, like Lightroom
        return CIVector(x: d.0 * a, y: d.1 * a, z: d.2 * a, w: lum)
    }

    /// Unit-length, zero-luma direction (gamma space) for a hue in degrees.
    public static func chromaDirection(hue: Double) -> (Double, Double, Double) {
        let h = (hue.truncatingRemainder(dividingBy: 360) + 360).truncatingRemainder(dividingBy: 360)
        func f(_ n: Double) -> Double {
            let k = (n + h / 60).truncatingRemainder(dividingBy: 6)
            return 1 - max(0, min(k, 4 - k, 1))
        }
        let r = f(5), g = f(3), b = f(1)
        let y = 0.2126 * r + 0.7152 * g + 0.0722 * b
        let v = (r - y, g - y, b - y)
        let len = (v.0 * v.0 + v.1 * v.1 + v.2 * v.2).squareRoot()
        return len > 0 ? (v.0 / len, v.1 / len, v.2 / len) : (0, 0, 0)
    }

    /// How much a perceptual lightness 0…1 belongs to (shadows, midtones, highlights);
    /// mirrors the kernel, for the UI and tests.
    public static func weights(lightness L: Double, blending: Double = 50, balance: Double = 0) -> (Double, Double, Double) {
        let o = min(100, max(0, blending)) / 100
        let pivot = 0.5 - min(100, max(-100, balance)) / 100 * 0.3
        let c1 = 0.33 + 0.17 * o, hw = 0.04 + 0.46 * o, m0 = 0.12 * (1 - o), m1 = 0.2 + 0.35 * o
        func ss(_ a: Double, _ b: Double, _ x: Double) -> Double { let t = min(1, max(0, (x - a) / (b - a))); return t * t * (3 - 2 * t) }
        let l = min(1, max(0, L))
        let x = l < pivot ? 0.5 * l / pivot : 0.5 + 0.5 * (l - pivot) / (1 - pivot)
        return (1 - ss(c1 - hw, c1 + hw, x), 1 - ss(m0, m1, abs(x - 0.5)), ss(1 - c1 - hw, 1 - c1 + hw, x))
    }
}

enum GradeKernels {
    static let source = """
    #include <CoreImage/CoreImage.h>
    using namespace metal;

    constant float3 LUM = float3(0.2126, 0.7152, 0.0722);
    static float enc1(float v) { return pow(max(v, 0.0), 1.0 / 2.2); }
    static float3 enc(float3 c) { return pow(max(c, 0.0), float3(1.0 / 2.2)); }
    static float3 dec(float3 p) { return pow(max(p, 0.0), float3(2.2)); }

    // Largest step along `d` that keeps `p` inside 0…1.
    static float room(float3 p, float3 d) {
        float r = 1e6;
        for (int i = 0; i < 3; i++) {
            if (d[i] > 1e-5) r = min(r, (1.0 - p[i]) / d[i]);
            else if (d[i] < -1e-5) r = min(r, p[i] / -d[i]);
        }
        return max(r, 0.0);
    }

    // Wheels: xyz = chroma push (gamma space), w = luminance shift. range = (pivot, c1, half-width, –),
    // mid = (plateau, edge). Weights follow ColorGrading.weights in Swift.
    [[stitchable]] float4 colorGrade(coreimage::sample_t s, float4 sh, float4 md, float4 hi, float4 gl,
                                     float4 range, float2 mid) {
        float3 p = clamp(enc(s.rgb), 0.0, 1.0);
        float L = clamp(enc1(dot(max(s.rgb, 0.0), LUM)), 0.0, 1.0);
        float pv = range.x;
        float x = L < pv ? 0.5 * L / pv : 0.5 + 0.5 * (L - pv) / (1.0 - pv);
        float ws = 1.0 - smoothstep(range.y - range.z, range.y + range.z, x);
        float wh = smoothstep(1.0 - range.y - range.z, 1.0 - range.y + range.z, x);
        float wm = 1.0 - smoothstep(mid.x, mid.y, abs(x - 0.5));

        float3 D = sh.xyz * ws + md.xyz * wm + hi.xyz * wh + gl.xyz;
        float shape = 4.0 * L * (1.0 - L);       // brightness moves keep black and white where they are
        float Lt = clamp(L + (sh.w * ws + md.w * wm + hi.w * wh + gl.w) * shape, 0.0, 1.0);

        float3 q = p;
        float a = length(D);
        if (a > 1e-6) {
            float3 dir = D / a;
            float r = room(p, dir);
            q = p + dir * (r > 1e-6 ? r * (1.0 - exp(-a / r)) : 0.0);
        }
        // put brightness back (or where the Luminance sliders asked)
        for (int i = 0; i < 2; i++) {
            float Lq = enc1(dot(dec(q), LUM));
            q = clamp(q + (Lt - Lq), 0.0, 1.0);
        }
        float3 delta = dec(q) - dec(p);
        return float4(s.rgb + delta, s.a);
    }
    """

    nonisolated(unsafe) private static var compiled: [String: CIKernel] = [:]
    private static let lock = NSLock()

    static func kernel(_ name: String) -> CIKernel {
        lock.lock(); defer { lock.unlock() }
        if let k = compiled[name] { return k }
        do {
            let ks = try CIKernel.kernels(withMetalString: "// photon color grading kernel: \(name)\n" + source)
            guard let k = ks.first(where: { $0.name == name }) else { fatalError("No kernel named \(name)") }
            compiled[name] = k
            return k
        } catch {
            fatalError("Color grading kernels failed to compile: \(error)")
        }
    }

    static func color(_ name: String) -> CIColorKernel { kernel(name) as! CIColorKernel }
}
