import CoreImage
import Foundation

/// Effects panel: post-crop vignette and film grain.
public struct EffectsParams: Codable, Equatable, Hashable, Sendable {
    public var vignetteAmount: Double = 0       // −100 (darken) … 100 (lighten)
    public var vignetteMidpoint: Double = 50    // 0…100
    public var vignetteRoundness: Double = 0    // −100 (rectangular) … 100 (circular)
    public var vignetteFeather: Double = 50     // 0…100
    public var vignetteHighlights: Double = 0   // 0…100: keep bright areas bright under a dark vignette
    public var grainAmount: Double = 0          // 0…100
    public var grainSize: Double = 25           // 0…100
    public var grainRoughness: Double = 50      // 0…100
    public init() {}

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        func v(_ k: CodingKeys, _ d: Double) -> Double { (try? c.decodeIfPresent(Double.self, forKey: k)) ?? d }
        vignetteAmount = v(.vignetteAmount, 0); vignetteMidpoint = v(.vignetteMidpoint, 50)
        vignetteRoundness = v(.vignetteRoundness, 0); vignetteFeather = v(.vignetteFeather, 50)
        vignetteHighlights = v(.vignetteHighlights, 0)
        grainAmount = v(.grainAmount, 0); grainSize = v(.grainSize, 25); grainRoughness = v(.grainRoughness, 50)
    }

    public var isDefault: Bool { self == EffectsParams() }
}

/// Post-crop vignette (Lightroom's Highlight Priority style) and film grain.
/// Runs last, on the cropped frame. Geometry is relative to the frame and grain is defined in
/// full-resolution pixels, so a preview proxy looks like the export.
public enum Effects {
    /// `scale` = this image's pixels per full-resolution pixel (preview proxies are below 1).
    public static func apply(_ img: CIImage, _ p: EffectsParams, scale: CGFloat) -> CIImage {
        var out = vignette(img, p)
        out = grain(out, p, scale: scale)
        return out
    }

    /// Darkens (exposure-like, hue kept) or lightens the frame's edges.
    public static func vignette(_ img: CIImage, _ p: EffectsParams) -> CIImage {
        let amount = clamp(p.vignetteAmount, -100, 100) / 100
        guard amount != 0 else { return img }
        let ext = img.extent
        guard ext.width >= 1, ext.height >= 1, !ext.isInfinite else { return img }
        let g = geometry(p, size: ext.size)
        let highlights = amount < 0 ? clamp(p.vignetteHighlights, 0, 100) / 100 : 0
        let args: [Any] = [img,
                           CIVector(x: ext.midX, y: ext.midY, z: g.ax, w: g.ay),
                           CIVector(x: g.power, y: g.corner, z: g.inner, w: g.outer),
                           amount, highlights]
        return EffectsKernels.color("vignette").apply(extent: ext, arguments: args)?.cropped(to: ext) ?? img
    }

    /// Monochrome film grain, strongest in the midtones. The same settings give the same grain
    /// on every render; its size is in full-resolution pixels.
    public static func grain(_ img: CIImage, _ p: EffectsParams, scale: CGFloat) -> CIImage {
        let amount = clamp(p.grainAmount, 0, 100) / 100
        guard amount > 0 else { return img }
        let ext = img.extent
        guard ext.width >= 1, ext.height >= 1, !ext.isInfinite else { return img }
        let s = max(0.01, min(1, Double(scale)))
        let cell = grainCell(p.grainSize)                    // full-res pixels per grain
        let rough = clamp(p.grainRoughness, 0, 100) / 100
        let args: [Any] = [img,
                           CIVector(x: ext.minX, y: ext.minY, z: CGFloat(1 / s), w: CGFloat(cell)),
                           CIVector(x: CGFloat(amount * 0.11), y: CGFloat(rough), z: CGFloat(s * cell), w: 0)]
        return EffectsKernels.color("grain").apply(extent: ext, arguments: args)?.cropped(to: ext) ?? img
    }

    /// Grain diameter in full-resolution pixels for the Size slider: 0 → 0.9 px, 25 → 1.5 px, 100 → 5 px.
    static func grainCell(_ size: Double) -> Double {
        0.9 * pow(2, clamp(size, 0, 100) / 100 * 2.5)
    }

    struct Geometry { var ax, ay, power, corner, inner, outer: CGFloat }

    /// Shape of the vignette in pixels of a frame of `size`.
    /// Roundness 0 is an ellipse that fits the frame, 100 a circle, −100 a rounded rectangle.
    static func geometry(_ p: EffectsParams, size: CGSize) -> Geometry {
        let w = size.width / 2, h = size.height / 2
        let r = CGFloat(clamp(p.vignetteRoundness, -100, 100) / 100)
        var ax = w, ay = h, power: CGFloat = 2
        if r > 0 {
            let m = (w * h).squareRoot()
            ax = w + (m - w) * r; ay = h + (m - h) * r
        } else if r < 0 {
            power = 2 * pow(2, -r * 2.3)          // up to ~10: nearly rectangular, still rounded corners
        }
        // distance of the corner, so Midpoint and Feather mean the same at any roundness
        let corner = pow(pow(w / ax, power) + pow(h / ay, power), 1 / power)
        let mid = CGFloat(0.2 + 0.85 * clamp(p.vignetteMidpoint, 0, 100) / 100)
        let feather = CGFloat(0.015 + 0.985 * clamp(p.vignetteFeather, 0, 100) / 100)
        return Geometry(ax: ax, ay: ay, power: power, corner: corner,
                        inner: mid - feather * 0.5, outer: mid + feather * 0.5)
    }

    private static func clamp(_ v: Double, _ lo: Double, _ hi: Double) -> Double { min(hi, max(lo, v)) }
}

enum EffectsKernels {
    static let source = """
    #include <CoreImage/CoreImage.h>
    using namespace metal;

    constant float3 LUM = float3(0.2126, 0.7152, 0.0722);
    constant float NOISE_NORM = 1.9;
    // sign-preserving, so colours outside sRGB (negative channels) survive
    static float3 enc(float3 c) { return sign(c) * pow(abs(c), float3(1.0 / 2.2)); }
    static float3 dec(float3 p) { return sign(p) * pow(abs(p), float3(2.2)); }

    // centre.xy = frame centre, centre.zw = half-axes; shape = (power, corner distance, inner, outer)
    // in units of the corner distance. amount −1…1, highlights 0…1.
    [[stitchable]] float4 vignette(coreimage::sample_t s, float4 centre, float4 shape, float amount,
                                   float highlights, coreimage::destination dest) {
        float2 d = abs(dest.coord() - centre.xy) / centre.zw;
        float pw = shape.x;
        float r = pow(pow(d.x, pw) + pow(d.y, pw), 1.0 / pw) / shape.y;
        float t = clamp((r - shape.z) / (shape.w - shape.z), 0.0, 1.0);
        float m = t * t * t * (t * (t * 6.0 - 15.0) + 10.0);      // smootherstep: no visible edge
        if (m <= 0.0) return s;
        if (amount < 0.0) {
            // exposure-like: up to −3.2 stops in the corners, colours keep their hue
            float y = dot(enc(s.rgb), LUM);
            float keep = highlights * smoothstep(mix(0.9, 0.45, highlights), 1.0, y);
            return float4(s.rgb * exp2(amount * 3.2 * m * (1.0 - keep)), s.a);
        }
        // lighten towards white without clipping: the inverse of darkening in display values
        float3 p = enc(s.rgb);
        float3 q = 1.0 - (1.0 - min(p, 1.0)) * exp2(-amount * 2.0 * m) + max(p - 1.0, 0.0);
        return float4(dec(q), s.a);
    }

    static float hash(int2 c, int seed) {
        uint h = uint(c.x) * 1597334677u ^ uint(c.y) * 3812015801u ^ uint(seed) * 2654435761u;
        h ^= h >> 16; h *= 2246822519u; h ^= h >> 13; h *= 3266489917u; h ^= h >> 16;
        return float(h) * (1.0 / 4294967295.0);
    }

    // Smooth value noise on a unit lattice; lattice values are triangular-distributed in −1…1.
    static float vnoise(float2 q, int seed) {
        float2 i = floor(q), f = q - i;
        int2 c = int2(i);
        float2 u = f * f * f * (f * (f * 6.0 - 15.0) + 10.0);
        float a = hash(c, seed) + hash(c, seed + 101) - 1.0;
        float b = hash(c + int2(1, 0), seed) + hash(c + int2(1, 0), seed + 101) - 1.0;
        float e = hash(c + int2(0, 1), seed) + hash(c + int2(0, 1), seed + 101) - 1.0;
        float g = hash(c + int2(1, 1), seed) + hash(c + int2(1, 1), seed + 101) - 1.0;
        return mix(mix(a, b, u.x), mix(e, g, u.x), u.y);
    }

    // Three lattices turned 60° apart and summed, so the grain has no grid direction and no
    // square blobs. `px` = lattice cell in output pixels: cells smaller than a pixel are averaged
    // away, like a downsized scan. Normalised to a spread of about 1.
    static float grainNoise(float2 q, float px, int seed) {
        float2 r1 = float2(0.9397 * q.x - 0.3420 * q.y, 0.3420 * q.x + 0.9397 * q.y);   // 20°
        float2 r2 = float2(0.1736 * q.x - 0.9848 * q.y, 0.9848 * q.x + 0.1736 * q.y);   // 80°
        float2 r3 = float2(-0.7660 * q.x - 0.6428 * q.y, 0.6428 * q.x - 0.7660 * q.y);  // 140°
        float n = vnoise(r1 + 17.3, seed) + vnoise(r2 - 41.7, seed + 7) + vnoise(r3 + 5.9, seed + 13);
        return n * NOISE_NORM * min(1.0, px);
    }

    // frame = (origin x, origin y, full-res pixels per output pixel, grain cell in full-res px);
    // params = (strength, roughness 0…1, grain cell in output px, unused).
    [[stitchable]] float4 grain(coreimage::sample_t s, float4 frame, float4 params, coreimage::destination dest) {
        float2 q = (dest.coord() - frame.xy) * frame.z / frame.w;   // position in grain cells
        float rough = params.y, px = params.z;
        // fine grains, plus clumps of grains twice and four times as big as the roughness rises
        float n = grainNoise(q, px, 11);
        n += rough * 0.75 * grainNoise(q * 0.5, px * 2.0, 23);
        n += rough * rough * 0.45 * grainNoise(q * 0.25, px * 4.0, 37);
        // big grains keep a little fine structure inside, so they read as grain, not blur
        float cell = frame.w, fine = 0.4 * clamp((cell - 1.5) / 3.0, 0.0, 1.0);
        if (fine > 0.0) n += fine * grainNoise(q * (cell / 0.9), px * (0.9 / cell), 61);
        n /= sqrt(1.0 + rough * rough * 0.5625 + rough * rough * rough * rough * 0.2025 + fine * fine);
        // rough grain is patchy: its strength drifts across the frame
        float patch = vnoise(q * 0.125 + 3.1, 53);
        n *= max(0.0, 1.0 + rough * 0.7 * patch);
        float3 p = enc(s.rgb);
        float y = clamp(dot(p, LUM), 0.0, 1.0);
        float w = pow(max(4.0 * y * (1.0 - y), 0.0), 0.6);           // full in midtones, fades at both ends
        float delta = params.x * w * n;
        return float4(dec(p + delta), s.a);
    }
    """

    /// Each kernel is compiled from its own tagged copy of the source (see `AdjustKernels`).
    nonisolated(unsafe) private static var compiled: [String: CIKernel] = [:]
    private static let lock = NSLock()

    static func kernel(_ name: String) -> CIKernel {
        lock.lock(); defer { lock.unlock() }
        if let k = compiled[name] { return k }
        do {
            let ks = try CIKernel.kernels(withMetalString: "// photon effects kernel: \(name)\n" + source)
            guard let k = ks.first(where: { $0.name == name }) else { fatalError("No kernel named \(name)") }
            compiled[name] = k
            return k
        } catch {
            fatalError("Effects kernels failed to compile: \(error)")
        }
    }

    static func color(_ name: String) -> CIColorKernel { kernel(name) as! CIColorKernel }
}
