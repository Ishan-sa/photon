import CoreImage
import Foundation

/// Lightroom's eight colour bands for the HSL / Color mixer.
public enum ColorBand: Int, CaseIterable, Identifiable, Sendable {
    case red, orange, yellow, green, aqua, blue, purple, magenta

    public var id: Int { rawValue }

    public var label: String {
        ["Red", "Orange", "Yellow", "Green", "Aqua", "Blue", "Purple", "Magenta"][rawValue]
    }

    /// Centre hue in degrees.
    public var hue: Double { Self.centres[rawValue] }
    static let centres: [Double] = [0, 30, 60, 120, 180, 225, 270, 315]
}

/// HSL / Color mixer: hue, saturation and luminance per colour band, each −100…100.
public struct HSLParams: Codable, Equatable, Hashable, Sendable {
    public var hue = [Double](repeating: 0, count: 8)
    public var saturation = [Double](repeating: 0, count: 8)
    public var luminance = [Double](repeating: 0, count: 8)
    public init() {}

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        func v(_ k: CodingKeys) -> [Double] {
            let a = (try? c.decodeIfPresent([Double].self, forKey: k)) ?? []
            return (a + [Double](repeating: 0, count: 8)).prefix(8).map { min(100, max(-100, $0)) }
        }
        hue = v(.hue); saturation = v(.saturation); luminance = v(.luminance)
    }

    public var isDefault: Bool { self == HSLParams() }
}

/// Detail: sharpening and noise reduction, like Lightroom's Detail panel.
public struct DetailParams: Codable, Equatable, Hashable, Sendable {
    public var sharpenAmount: Double = 0       // 0…150
    public var sharpenRadius: Double = 1       // 0.5…3 px
    public var sharpenDetail: Double = 25      // 0…100: higher keeps fine texture, lower stops halos
    public var sharpenMasking: Double = 0      // 0…100: higher sharpens edges only
    public var noiseLuminance: Double = 0      // 0…100
    public var noiseColor: Double = 0          // 0…100
    public init() {}

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        func v(_ k: CodingKeys, _ d: Double) -> Double { (try? c.decodeIfPresent(Double.self, forKey: k)) ?? d }
        sharpenAmount = v(.sharpenAmount, 0); sharpenRadius = v(.sharpenRadius, 1)
        sharpenDetail = v(.sharpenDetail, 25); sharpenMasking = v(.sharpenMasking, 0)
        noiseLuminance = v(.noiseLuminance, 0); noiseColor = v(.noiseColor, 0)
    }

    public var isDefault: Bool { self == DetailParams() }
}

public enum Detail {
    /// The HSL mixer.
    public static func hsl(_ img: CIImage, _ p: HSLParams) -> CIImage {
        guard !p.isDefault else { return img }
        func vec(_ a: [Double], _ k: Double, _ from: Int) -> CIVector {
            CIVector(x: a[from] * k, y: a[from + 1] * k, z: a[from + 2] * k, w: a[from + 3] * k)
        }
        let args: [Any] = [vec(p.hue, 0.3, 0), vec(p.hue, 0.3, 4),             // ±30°
                           vec(p.saturation, 0.01, 0), vec(p.saturation, 0.01, 4),
                           vec(p.luminance, 0.01, 0), vec(p.luminance, 0.01, 4)]
        return WideColour.keeping(img, headroom: true) { DetailKernels.color("hslMixer").apply(extent: $0.extent, arguments: [$0] + args) ?? $0 }
    }

    /// Noise reduction. `scale` = this image's pixels per full-resolution pixel (proxies are < 1),
    /// so a preview looks like the export.
    public static func denoise(_ img: CIImage, _ d: DetailParams, scale: CGFloat) -> CIImage {
        var out = img
        let ext = img.extent
        if d.noiseColor > 0 {
            // colour first, so brightness smoothing doesn't spread colour blotches
            let a = min(1, d.noiseColor / 100)
            out = pass("chromaNR", out, sigma: 0.012 + 0.07 * a, step: max(1, 2 * scale), ext: ext)
            if a > 0.4 { out = pass("chromaNR", out, sigma: 0.01 + 0.05 * a, step: max(1, 4 * scale), ext: ext) }
        }
        if d.noiseLuminance > 0 {
            let a = min(1, d.noiseLuminance / 100)
            let grain = out
            out = pass("lumaNR", out, sigma: 0.004 + 0.04 * a, step: max(0.5, scale), ext: ext)
            if a > 0.55 { out = pass("lumaNR", out, sigma: 0.003 + 0.025 * a, step: max(1, 2 * scale), ext: ext) }
            // a touch of the original grain keeps skin and skies from looking plastic
            out = DetailKernels.color("keepGrain").apply(extent: ext, arguments: [grain, out, 0.12 * (1 - a * 0.5)]) ?? out
        }
        return out
    }

    /// One 7×7 edge-preserving pass of `kernel` with taps `step` pixels apart.
    private static func pass(_ kernel: String, _ img: CIImage, sigma: Double, step: CGFloat, ext: CGRect) -> CIImage {
        let reach = 3 * step + 2
        return DetailKernels.general(kernel).apply(
            extent: ext,
            roiCallback: { _, r in r.insetBy(dx: -reach, dy: -reach) },
            arguments: [img.clampedToExtent(), sigma, step, bounds(ext)])?.cropped(to: ext) ?? img
    }

    /// Unsharp mask on luminance with Lightroom's Amount / Radius / Detail / Masking.
    public static func sharpen(_ img: CIImage, _ d: DetailParams, scale: CGFloat) -> CIImage {
        guard d.sharpenAmount > 0 else { return img }
        let ext = img.extent
        let sigma = max(0.3, min(3, d.sharpenRadius) * Double(scale))
        let blurred = img.clampedToExtent().applyingGaussianBlur(sigma: sigma)
        let amount = min(150, d.sharpenAmount) / 100 * 1.6
        let limit = 0.03 + 0.4 * pow(min(100, max(0, d.sharpenDetail)) / 100, 1.5)
        let masking = min(100, max(0, d.sharpenMasking)) / 100
        return DetailKernels.general("sharpen").apply(
            extent: ext,
            roiCallback: { _, r in r.insetBy(dx: -2, dy: -2) },
            arguments: [img.clampedToExtent(), blurred, amount, limit, masking, bounds(ext)])?.cropped(to: ext) ?? img
    }
}

/// The rect kernels may write to. Core Image can evaluate a kernel past its crop once the
/// preview scales the image, which drew smeared edge pixels around the photo.
private func bounds(_ r: CGRect) -> CIVector { CIVector(x: r.minX, y: r.minY, z: r.maxX, w: r.maxY) }

enum DetailKernels {
    static let source = """
    #include <CoreImage/CoreImage.h>
    using namespace metal;

    constant float3 LUM = float3(0.2126, 0.7152, 0.0722);
    // sign-preserving, so colours outside sRGB (negative channels) survive
    static float3 enc(float3 c) { return sign(c) * pow(abs(c), float3(1.0 / 2.2)); }
    static float3 dec(float3 p) { return sign(p) * pow(abs(p), float3(2.2)); }

    static bool outside(float2 p, float4 b) { return p.x < b.x || p.y < b.y || p.x > b.z || p.y > b.w; }

    static float3 rgb2hsv(float3 c) {
        float mx = max(c.r, max(c.g, c.b)), mn = min(c.r, min(c.g, c.b)), d = mx - mn, h = 0.0;
        if (d > 1e-5) {
            if (mx == c.r) h = (c.g - c.b) / d + (c.g < c.b ? 6.0 : 0.0);
            else if (mx == c.g) h = (c.b - c.r) / d + 2.0;
            else h = (c.r - c.g) / d + 4.0;
            h *= 60.0;
        }
        return float3(h, mx > 1e-5 ? d / mx : 0.0, mx);
    }
    static float3 hsv2rgb(float3 c) {
        float3 k = fmod(float3(5.0, 3.0, 1.0) + c.x / 60.0, 6.0);
        return c.z - c.z * c.y * max(min(min(k, 4.0 - k), 1.0), 0.0);
    }

    // Per band (red, orange, yellow, green, aqua, blue, purple, magenta): hue shift in degrees,
    // saturation and luminance in −1…1. Each hue sits between two band centres and takes a
    // smooth blend of both, so neighbouring colours never break apart.
    [[stitchable]] float4 hslMixer(coreimage::sample_t s, float4 h0, float4 h1, float4 s0, float4 s1, float4 l0, float4 l1) {
        float3 p = clamp(enc(s.rgb), 0.0, 1.0);
        float3 hsv = rgb2hsv(p);
        const float C[9] = { 0.0, 30.0, 60.0, 120.0, 180.0, 225.0, 270.0, 315.0, 360.0 };
        float H[8] = { h0.x, h0.y, h0.z, h0.w, h1.x, h1.y, h1.z, h1.w };
        float S[8] = { s0.x, s0.y, s0.z, s0.w, s1.x, s1.y, s1.z, s1.w };
        float L[8] = { l0.x, l0.y, l0.z, l0.w, l1.x, l1.y, l1.z, l1.w };
        float h = hsv.x, dh = 0.0, ds = 0.0, dl = 0.0;
        for (int i = 0; i < 8; i++) {
            if (h >= C[i] && h < C[i + 1]) {
                float t = smoothstep(0.0, 1.0, (h - C[i]) / (C[i + 1] - C[i]));
                int j = (i + 1) % 8;
                dh = mix(H[i], H[j], t); ds = mix(S[i], S[j], t); dl = mix(L[i], L[j], t);
            }
        }
        // greys and near-blacks belong to no colour
        float w = smoothstep(0.02, 0.15, hsv.y) * smoothstep(0.01, 0.06, hsv.z);
        hsv.x = fmod(hsv.x + dh * w + 360.0, 360.0);
        hsv.y = clamp(hsv.y * (1.0 + (ds >= 0.0 ? ds * 1.2 : ds) * w), 0.0, 1.0);
        float3 q = hsv2rgb(hsv);
        float k = dl * w;
        q = k >= 0.0 ? mix(q * exp2(k * 0.9), float3(1.0), k * 0.12) : q * exp2(k * 1.4);
        return float4(dec(clamp(q, 0.0, 1.0)), s.a);
    }

    // Colour noise: keep the pixel's own brightness and average its colour with neighbours of
    // similar brightness and similar colour, so real colour edges (twigs against sky) stay put.
    [[stitchable]] float4 chromaNR(coreimage::sampler src, float sigmaC, float step, float4 bounds, coreimage::destination dest) {
        float2 dc = dest.coord();
        if (outside(dc, bounds)) return float4(0.0);
        float4 c = src.sample(src.transform(dc));
        float3 p = enc(c.rgb);
        float Y0 = dot(p, LUM);
        float3 C0 = p - Y0, acc = float3(0.0);
        float wsum = 0.0;
        for (int y = -3; y <= 3; y++) {
            for (int x = -3; x <= 3; x++) {
                float3 n = enc(src.sample(src.transform(dc + float2(x, y) * step)).rgb);
                float Y = dot(n, LUM);
                float3 C = n - Y;
                float dy = (Y - Y0) / 0.06, dcl = length(C - C0) / sigmaC;
                float wgt = exp(-float(x * x + y * y) / 8.0) * exp(-0.5 * dy * dy) * exp(-0.5 * dcl * dcl);
                acc += C * wgt; wsum += wgt;
            }
        }
        return float4(dec(Y0 + acc / wsum), c.a);
    }

    [[stitchable]] float4 keepGrain(coreimage::sample_t orig, coreimage::sample_t smooth, float keep) {
        return mix(smooth, orig, keep);
    }

    // Luminance noise: an edge-preserving (bilateral) smooth of brightness only, 7×7 taps.
    [[stitchable]] float4 lumaNR(coreimage::sampler src, float sigmaR, float step, float4 bounds, coreimage::destination dest) {
        float2 dc = dest.coord();
        if (outside(dc, bounds)) return float4(0.0);
        float4 c = src.sample(src.transform(dc));
        float3 p = enc(c.rgb);
        float Y0 = dot(p, LUM);
        float sum = 0.0, wsum = 0.0;
        for (int y = -3; y <= 3; y++) {
            for (int x = -3; x <= 3; x++) {
                float4 n = src.sample(src.transform(dc + float2(x, y) * step));
                float Y = dot(enc(n.rgb), LUM);
                float r = (Y - Y0) / sigmaR;
                float wgt = exp(-float(x * x + y * y) / 8.0) * exp(-0.5 * r * r);
                sum += Y * wgt; wsum += wgt;
            }
        }
        return float4(dec(p + (sum / wsum - Y0)), c.a);
    }

    // Unsharp mask on brightness. `limit` caps the boost (Detail: low = no halos);
    // `masking` keeps flat areas (skin, sky) from being sharpened.
    [[stitchable]] float4 sharpen(coreimage::sampler src, coreimage::sampler blur, float amount, float limit,
                                  float masking, float4 bounds, coreimage::destination dest) {
        float2 dc = dest.coord();
        if (outside(dc, bounds)) return float4(0.0);
        float4 c = src.sample(src.transform(dc));
        float3 p = enc(c.rgb);
        float Yb = dot(enc(blur.sample(blur.transform(dc)).rgb), LUM);
        float d = clamp(dot(p, LUM) - Yb, -limit, limit);
        float m = 1.0;
        if (masking > 0.0) {
            float gx = dot(enc(blur.sample(blur.transform(dc + float2(1, 0))).rgb), LUM)
                     - dot(enc(blur.sample(blur.transform(dc - float2(1, 0))).rgb), LUM);
            float gy = dot(enc(blur.sample(blur.transform(dc + float2(0, 1))).rgb), LUM)
                     - dot(enc(blur.sample(blur.transform(dc - float2(0, 1))).rgb), LUM);
            float g = length(float2(gx, gy)) * 6.0;
            m = smoothstep(masking * 0.6, masking * 0.6 + 0.12, g);
        }
        return float4(dec(p + d * amount * m), c.a);
    }
    """

    /// Each kernel is compiled from its own tagged copy of the source (see `AdjustKernels`).
    nonisolated(unsafe) private static var compiled: [String: CIKernel] = [:]
    private static let lock = NSLock()

    static func kernel(_ name: String) -> CIKernel {
        lock.lock(); defer { lock.unlock() }
        if let k = compiled[name] { return k }
        do {
            let ks = try CIKernel.kernels(withMetalString: "// photon detail kernel: \(name)\n" + source)
            guard let k = ks.first(where: { $0.name == name }) else { fatalError("No kernel named \(name)") }
            compiled[name] = k
            return k
        } catch {
            fatalError("Detail kernels failed to compile: \(error)")
        }
    }

    static func color(_ name: String) -> CIColorKernel { kernel(name) as! CIColorKernel }
    static func general(_ name: String) -> CIKernel { kernel(name) }
}
