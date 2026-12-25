import CoreGraphics
import CoreImage
import Foundation

// The skies Sky Replacement ships with. Every one is computed (none is a photo and nothing is
// downloaded): the colour of the air by how high you look and how close to the sun, cumulus as a
// slab of 3D noise lit by marching a ray through it towards the sun, and thin high cloud as
// stretched, folded noise on a plane. The camera stands on the ground looking at the horizon, so
// clouds shrink and crowd together towards the bottom of the picture as real ones do, which is
// where a house's roof line meets them. The same preset is the same picture on every Mac.

public struct SkyPreset: Identifiable, Equatable, Sendable {
    public enum Folder: String, CaseIterable, Sendable {
        case blue = "Blue Skies", spectacular = "Spectacular", sunsets = "Sunsets"
    }

    public let id: String
    public let name: String
    public let folder: Folder

    // the air: linear light, straight up, at the horizon, and around the sun
    var zenith: SIMD3<Float>
    var horizon: SIMD3<Float>
    var glow: SIMD3<Float>
    /// How fast the horizon's colour gives way going up.
    var falloff: Float = 3
    /// Degrees: the sun's height, and how far right of centre it is (past ±45 it's out of the picture).
    var sunHeight: Float = 40
    var sunSide: Float = -60
    var sunColor = SIMD3<Float>(1, 0.96, 0.9)
    // cumulus: how much of the sky (0…1), how big, how dense, how tall
    var cover: Float = 0
    var size: Float = 1
    var density: Float = 1
    var tall: Float = 1
    /// Light from the sky on the clouds' shaded sides.
    var shade = SIMD3<Float>(0.42, 0.5, 0.62)
    // thin high cloud: how much, how stretched
    var veil: Float = 0
    var streak: Float = 3
    var exposure: Float = 1
    var seed: Float = 1

    public static let size = CGSize(width: 6000, height: 3750)

    /// The first three are the ones that pass for photographs; the drawn cumulus further on look drawn
    /// next to a real house at full size.
    public static let all: [SkyPreset] = [
        SkyPreset(id: "clear-blue", name: "Clear Blue", folder: .blue, zenith: [0.075, 0.21, 0.56], horizon: [0.46, 0.64, 0.86], glow: [0.5, 0.45, 0.35],
                  veil: 0.12, seed: 3),
        SkyPreset(id: "wispy-blue", name: "Wispy Blue", folder: .blue, zenith: [0.065, 0.2, 0.55], horizon: [0.45, 0.62, 0.84], glow: [0.5, 0.45, 0.35],
                  veil: 0.6, streak: 3.2, seed: 11),
        SkyPreset(id: "bright-overcast", name: "Soft Overcast", folder: .blue, zenith: [0.33, 0.43, 0.58], horizon: [0.7, 0.74, 0.79], glow: [0.4, 0.38, 0.34],
                  sunHeight: 45, cover: 0.78, size: 1.5, density: 0.55, tall: 0.7, shade: [0.58, 0.62, 0.68], veil: 0.4, seed: 71),
        SkyPreset(id: "fair-weather", name: "Fair Weather", folder: .blue, zenith: [0.07, 0.205, 0.55], horizon: [0.47, 0.64, 0.85], glow: [0.5, 0.45, 0.35],
                  cover: 0.42, size: 0.55, tall: 0.9, veil: 0.18, seed: 5),
        SkyPreset(id: "scattered-clouds", name: "Scattered Clouds", folder: .blue, zenith: [0.062, 0.19, 0.53], horizon: [0.46, 0.63, 0.84], glow: [0.5, 0.45, 0.35],
                  sunHeight: 48, cover: 0.47, size: 0.8, density: 1.1, tall: 1.3, veil: 0.1, seed: 26),
        SkyPreset(id: "summer-clouds", name: "Summer Clouds", folder: .blue, zenith: [0.06, 0.185, 0.52], horizon: [0.46, 0.62, 0.83], glow: [0.5, 0.45, 0.35],
                  sunHeight: 48, cover: 0.47, size: 0.8, density: 1.1, tall: 1.3, veil: 0.1, seed: 29),
        SkyPreset(id: "soft-morning", name: "Soft Morning", folder: .blue, zenith: [0.16, 0.31, 0.6], horizon: [0.7, 0.75, 0.82], glow: [0.7, 0.55, 0.38],
                  falloff: 2.4, sunHeight: 18, sunSide: 58, sunColor: [1, 0.9, 0.76], cover: 0.33, size: 1.1, density: 0.7, tall: 0.6, veil: 0.5, streak: 2.5, seed: 31),
        SkyPreset(id: "towering-clouds", name: "Towering Clouds", folder: .spectacular, zenith: [0.045, 0.15, 0.46], horizon: [0.42, 0.57, 0.78], glow: [0.5, 0.45, 0.35],
                  sunHeight: 38, sunSide: 65, cover: 0.55, size: 1.9, density: 1.4, tall: 2.1, veil: 0.05, seed: 41),
        SkyPreset(id: "breaking-storm", name: "Breaking Storm", folder: .spectacular, zenith: [0.1, 0.19, 0.38], horizon: [0.5, 0.56, 0.62], glow: [0.8, 0.65, 0.4],
                  sunHeight: 26, sunSide: -48, sunColor: [1, 0.88, 0.7], cover: 0.69, size: 1.7, density: 1.7, tall: 1.6, shade: [0.24, 0.28, 0.35], seed: 57),
        SkyPreset(id: "golden-hour", name: "Golden Hour", folder: .sunsets, zenith: [0.11, 0.2, 0.42], horizon: [0.95, 0.56, 0.26], glow: [1.5, 0.75, 0.25],
                  falloff: 3.4, sunHeight: 5, sunSide: 30, sunColor: [1.25, 0.72, 0.36], cover: 0.4, size: 1.2, density: 0.9, tall: 0.7,
                  shade: [0.3, 0.27, 0.33], veil: 0.75, streak: 4, seed: 83),
        SkyPreset(id: "pink-dusk", name: "Pink Dusk", folder: .sunsets, zenith: [0.1, 0.12, 0.32], horizon: [0.88, 0.4, 0.34], glow: [0.9, 0.35, 0.25],
                  falloff: 2.7, sunHeight: 1, sunSide: -25, sunColor: [1.3, 0.5, 0.42], cover: 0.45, size: 1.4, density: 0.8, tall: 0.55,
                  shade: [0.22, 0.17, 0.3], veil: 0.85, streak: 5, seed: 97),
        SkyPreset(id: "red-sunset", name: "Red Sunset", folder: .sunsets, zenith: [0.07, 0.08, 0.22], horizon: [1.0, 0.33, 0.1], glow: [1.5, 0.45, 0.1],
                  falloff: 3.8, sunHeight: 2, sunSide: 12, sunColor: [1.5, 0.45, 0.16], cover: 0.5, size: 1.3, density: 1.1, tall: 0.6,
                  shade: [0.13, 0.09, 0.15], veil: 0.8, streak: 3.5, seed: 103),
        SkyPreset(id: "blue-hour", name: "Blue Hour", folder: .sunsets, zenith: [0.016, 0.04, 0.14], horizon: [0.3, 0.27, 0.36], glow: [0.55, 0.25, 0.12],
                  falloff: 4.2, sunHeight: -3, sunSide: 20, sunColor: [0.35, 0.22, 0.24], cover: 0.34, size: 1.3, density: 0.7, tall: 0.5,
                  shade: [0.05, 0.065, 0.12], veil: 0.6, streak: 4.5, seed: 113),
    ]

    public static func named(_ s: String) -> SkyPreset? {
        let k = s.lowercased().replacingOccurrences(of: " ", with: "-")
        return all.first { $0.id == k }
    }

    /// Bumped when a preset would draw differently, so cached files aren't mistaken for it.
    static let version = 2

    // MARK: Drawing

    static let source = """
    #include <CoreImage/CoreImage.h>
    using namespace metal;

    static float h31(float3 p) {
        uint x = uint(int(p.x)) * 0x8da6b343u ^ uint(int(p.y)) * 0xd8163841u ^ uint(int(p.z)) * 0xcb1ab31fu;
        x ^= x >> 16; x *= 0x7feb352du; x ^= x >> 15; x *= 0x846ca68bu; x ^= x >> 16;
        return float(x >> 8) / 16777216.0;
    }
    static float noise3(float3 p) {
        float3 i = floor(p), f = p - i;
        f = f * f * f * (f * (f * 6.0 - 15.0) + 10.0);
        return mix(mix(mix(h31(i), h31(i + float3(1,0,0)), f.x), mix(h31(i + float3(0,1,0)), h31(i + float3(1,1,0)), f.x), f.y),
                   mix(mix(h31(i + float3(0,0,1)), h31(i + float3(1,0,1)), f.x), mix(h31(i + float3(0,1,1)), h31(i + float3(1,1,1)), f.x), f.y), f.z);
    }
    static float fbm(float3 p, int n) {
        float s = 0.0, a = 0.5, t = 0.0;
        for (int i = 0; i < n; i++) {
            s += a * noise3(p); t += a; a *= 0.5;
            p = float3(0.8 * p.x + 0.6 * p.z, p.y, -0.6 * p.x + 0.8 * p.z) * 2.03 + 17.1;
        }
        return s / t;
    }
    // rounded lumps: the billows cumulus tops are made of
    static float billow(float3 p, int n) {
        float s = 0.0, a = 0.5, t = 0.0;
        for (int i = 0; i < n; i++) {
            s += a * (1.0 - abs(noise3(p) * 2.0 - 1.0)); t += a; a *= 0.5;
            p = float3(0.8 * p.x + 0.6 * p.z, p.y, -0.6 * p.x + 0.8 * p.z) * 2.07 + 9.3;
        }
        return s / t;
    }

    constant float BASE = 1.3;
    // a = (cover, size, density, tall); how much cloud there is at `p` (km)
    static float cloud(float3 p, float4 a, float seed, int detail) {
        float top = BASE + 0.9 * a.w * a.y;
        float h = (p.y - BASE) / (top - BASE);
        if (h <= 0.0 || h >= 1.0) { return 0.0; }
        float3 q = float3(p.x, p.y * 1.25, p.z) / a.y + seed * 13.7;
        // where clouds are at all: gatherings, and heaps of different sizes in them
        float where_ = fbm(q * 0.27, 3) * 0.72 + fbm(q * 0.8 + 50.0, 2) * 0.28;
        float body = fbm(q * 0.95 + 5.0, 3) * 0.55 + billow(q * 1.7, detail) * 0.45;
        float n = where_ * 0.62 + body * 0.38;
        // wisps and curls eat into the edges (only the eye's own rays need them)
        if (detail > 4) {
            float3 e = q * 5.2 + (float3(noise3(q * 3.0), noise3(q * 3.0 + 19.0), noise3(q * 3.0 + 41.0)) - 0.5) * 1.6;
            n -= (1.0 - billow(e + 2.0, 5)) * 0.085 * (0.55 + 0.6 * h) + (fbm(e * 2.6, 4) - 0.5) * 0.045;
        }
        // flat bases, rounded tops
        float shape = smoothstep(0.0, 0.1, h) * (1.0 - smoothstep(0.25, 1.0, h) * 0.34);
        float need = 0.76 - a.x * 0.42;
        // some rims are crisp (a growing top), others fray out softly
        float crisp = mix(4.5, 17.0, smoothstep(0.36, 0.62, noise3(q * 0.7 + 77.0)) * smoothstep(0.05, 0.6, h));
        float k = clamp((n * shape - need) * (detail > 4 ? crisp : min(crisp, 12.0)), 0.0, 1.0);
        return k * k * (3.0 - 2.0 * k) * a.z;
    }

    static float phase(float mu, float g) { float d = 1.0 + g * g - 2.0 * g * mu; return (1.0 - g * g) / (d * sqrt(d)); }

    // size = the picture's, px; sun = towards it
    [[stitchable]] float4 skyDraw(float2 size, float3 zenith, float3 horizon, float3 glow, float3 sun, float3 sunColor, float3 shade,
                                  float4 cum, float4 more, float2 last, coreimage::destination dest) {
        float falloff = more.x, veil = more.y, streak = more.z, exposure = more.w, seed = last.x;
        float2 uv = dest.coord() / size;
        float aspect = size.x / size.y;
        // 80 degrees across; the horizon sits just under the bottom edge
        float3 d = normalize(float3((uv.x - 0.5) * 1.68, uv.y * 1.68 / aspect + 0.012, 1.0));
        float mu = dot(d, sun);
        float up = max(d.y, 0.0);

        float3 air = mix(zenith, horizon, exp(-up * falloff) * 0.94 + 0.0);
        float m = max(mu, 0.0);
        air += glow * (pow(m, 6.0) * 0.16 + pow(m, 40.0) * 0.28 + pow(m, 600.0) * 0.9) * exp(-up * 0.6);
        float3 col = air;

        // thin high cloud on a plane 8 km up
        if (veil > 0.0) {
            float t = 8.0 / (d.y + 0.03);
            float2 g = d.xz * t * 0.075;
            float an = 0.5 + seed;
            g = float2(cos(an) * g.x - sin(an) * g.y, sin(an) * g.x + cos(an) * g.y);
            float3 q = float3(g.x / streak, seed, g.y);
            float3 w = float3(fbm(q * 1.3, 3), 0.0, fbm(q * 1.3 + 31.0, 3)) - 0.5;
            float a = fbm(float3(g.x / streak, seed * 2.0, g.y * 1.6) + w * 1.7, 6);
            float patch_ = smoothstep(0.38, 0.66, fbm(float3(g.x * 0.22, seed, g.y * 0.22) + 3.0, 3));
            float c = smoothstep(0.46, 0.86, a) * patch_ * veil * smoothstep(0.02, 0.16, d.y);
            float3 lit = sunColor * (0.72 + 0.5 * pow(m, 8.0)) + shade * 0.3;
            col = mix(col, lit, clamp(c, 0.0, 0.92));
        }

        // cumulus: march through the slab
        if (cum.x > 0.0) {
            float top = BASE + 0.9 * cum.w * cum.y;
            float t0 = BASE / max(d.y, 0.012), t1 = min(top / max(d.y, 0.012), t0 + 9.0 * cum.y);
            const int N = 96;
            float step = (t1 - t0) / float(N);
            float jitter = h31(float3(floor(dest.coord()), 7.0));
            float T = 1.0;
            float3 L = float3(0.0);
            float ph = mix(phase(mu, 0.55), phase(mu, -0.2), 0.45) * 0.62 + 0.42;
            float dist = 0.0, seen = 0.0;
            float3 sd = normalize(float3(sun.x, max(sun.y, 0.1), sun.z));
            for (int i = 0; i < N && T > 0.02; i++) {
                float t = t0 + (float(i) + jitter) * step;
                float3 p = d * t;
                float k = cloud(p, cum, seed, 5);
                if (k <= 0.0) { continue; }
                float o = 0.0, s = 0.055 * cum.y;                         // towards the sun: how deep in cloud
                for (int j = 0; j < 6; j++) { o += cloud(p + sd * s * (float(j) + 0.5) * (1.0 + 0.45 * float(j)), cum, seed, 3) * s * (1.0 + 0.9 * float(j)); }
                float h = clamp((p.y - BASE) / (top - BASE), 0.0, 1.0);
                float beer = exp(-o * 9.0) * 0.75 + exp(-o * 2.2) * 0.25;     // light that has bounced gets deeper
                float powder = 1.0 - 0.55 * exp(-k * 5.0 - o * 7.0);
                float3 light = sunColor * beer * powder * ph * 1.3 + shade * mix(0.72, 1.12, h);
                float a = 1.0 - exp(-k * step * 15.0 / cum.y);
                L += T * a * light;
                dist += T * a * t; seen += T * a;
                T *= 1.0 - a;
            }
            // far clouds sink into the haze
            float far = seen > 0.0 ? dist / seen : 0.0;
            float haze = 1.0 - exp(-max(far - 2.5, 0.0) * 0.085);
            float3 mixIn = mix(horizon, air, 0.5) * 1.05;
            col = mix(col * T + mix(L, mixIn * seen, haze), air, smoothstep(0.12, 0.02, d.y) * 0.9);
        }

        col *= exposure;
        // a soft shoulder, so bright cloud keeps its shape instead of clipping
        col = select(col, 1.0 - 0.32 * exp(-(col - 0.68) / 0.32), col > 0.68);
        // half a level of noise: smooth blue mustn't band
        col += (h31(float3(floor(dest.coord()), 3.0)) - 0.5) * 0.004 * sqrt(max(col, 0.0));
        return float4(max(col, 0.0), 1.0);
    }
    """

    private static let kernel: CIKernel = {
        do {
            let ks = try CIKernel.kernels(withMetalString: "// photon sky kernel\n" + source)
            return ks.first { $0.name == "skyDraw" }!
        } catch { fatalError("The sky kernel failed to compile: \(error)") }
    }()

    /// The preset at any size (linear light, extent at the origin).
    public func image(width: Int, height: Int) -> CIImage {
        let ext = CGRect(x: 0, y: 0, width: width, height: height)
        func v(_ s: SIMD3<Float>) -> CIVector { CIVector(x: CGFloat(s.x), y: CGFloat(s.y), z: CGFloat(s.z)) }
        let e = sunHeight * .pi / 180, a = sunSide * .pi / 180
        let sun = SIMD3<Float>(sin(a) * cos(e), sin(e), cos(a) * cos(e))
        return Self.kernel.apply(extent: ext, roiCallback: { _, r in r }, arguments: [
            CIVector(x: CGFloat(width), y: CGFloat(height)), v(zenith), v(horizon), v(glow), v(sun), v(sunColor), v(shade),
            CIVector(x: CGFloat(cover), y: CGFloat(size), z: CGFloat(density), w: CGFloat(tall)),
            CIVector(x: CGFloat(falloff), y: CGFloat(veil), z: CGFloat(streak), w: CGFloat(exposure)), CIVector(x: CGFloat(seed), y: 0),
        ]) ?? CIImage(color: .blue).cropped(to: ext)
    }

    /// Drawn in strips (each a short piece of GPU work, so the Mac's screen keeps moving) as a
    /// 10-bit HEIC in Display P3.
    func write(to url: URL, width: Int = Int(SkyPreset.size.width), height: Int = Int(SkyPreset.size.height)) throws {
        let img = image(width: width, height: height)
        let cs = CGColorSpace(name: CGColorSpace.displayP3)!
        let row = width * 8, strip = 256
        var px = [UInt8](repeating: 0, count: row * height)
        px.withUnsafeMutableBytes { p in
            var y = 0
            while y < height {
                let n = min(strip, height - y)
                Self.context.render(img, toBitmap: p.baseAddress! + y * row, rowBytes: row,
                                    bounds: CGRect(x: 0, y: height - y - n, width: width, height: n), format: .RGBA16, colorSpace: cs)
                y += n
            }
        }
        let whole = CIImage(bitmapData: Data(px), bytesPerRow: row, size: CGSize(width: width, height: height), format: .RGBA16, colorSpace: cs)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let tmp = url.deletingLastPathComponent().appendingPathComponent(".\(UUID().uuidString).heic")
        try StackRoom.offWorkers {
            try Self.context.writeHEIF10Representation(of: whole, to: tmp, colorSpace: cs,
                                                       options: [CIImageRepresentationOption(rawValue: kCGImageDestinationLossyCompressionQuality as String): 0.9])
        }
        if FileManager.default.fileExists(atPath: url.path) { try? FileManager.default.removeItem(at: tmp) } else { try FileManager.default.moveItem(at: tmp, to: url) }
    }

    static let context = CIContext(options: [.cacheIntermediates: false])
}
