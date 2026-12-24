import CoreImage
import Foundation

/// How an HDR photo looks on a screen without HDR (Lightroom's Preview for SDR Display settings).
/// Each −100…100, 0 = Photon's own rendering of it.
public struct SDRRendition: Codable, Equatable, Hashable, Sendable {
    public var brightness: Double = 0
    public var contrast: Double = 0
    public var clarity: Double = 0
    public var highlights: Double = 0
    public var shadows: Double = 0
    public var midtones: Double = 0
    public var whites: Double = 0
    /// Color Saturation.
    public var saturation: Double = 0
    public init() {}
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        func v(_ k: CodingKeys) -> Double {
            guard let n = (try? c.decodeIfPresent(Double.self, forKey: k)) ?? nil, n.isFinite else { return 0 }
            return min(max(n, -100), 100)
        }
        brightness = v(.brightness); contrast = v(.contrast); clarity = v(.clarity); highlights = v(.highlights)
        shadows = v(.shadows); midtones = v(.midtones); whites = v(.whites); saturation = v(.saturation)
    }
    public var isDefault: Bool { self == SDRRendition() }
}

/// HDR editing: Basic's HDR button, the HDR Limit, and the look on SDR screens.
public struct HDRParams: Codable, Equatable, Hashable, Sendable {
    /// The HDR button.
    public var enabled = false
    /// HDR Limit: how many stops above SDR white the brightest parts may go, 0…4.
    public var limit: Double = HDRParams.maxLimit
    public var sdr = SDRRendition()
    public static let maxLimit = 4.0
    public init() {}
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        enabled = (try? c.decodeIfPresent(Bool.self, forKey: .enabled)) ?? false
        let l = ((try? c.decodeIfPresent(Double.self, forKey: .limit)) ?? nil) ?? Self.maxLimit
        limit = l.isFinite ? min(max(l, 0), Self.maxLimit) : Self.maxLimit
        sdr = (try? c.decodeIfPresent(SDRRendition.self, forKey: .sdr)) ?? SDRRendition()
    }
    public var isDefault: Bool { self == HDRParams() }
    /// The brightest a colour may be: 1 = SDR white.
    public var peak: Double { pow(2, limit) }
}

/// Which look of an HDR photo to draw. Photos without HDR look the same either way.
public enum HDROutput: Sendable {
    /// What an SDR screen, a print or an SDR file shows.
    case sdr
    /// The HDR picture: values above 1 are brighter than SDR white, up to the HDR Limit.
    case hdr
}

/// The last step for a photo edited in HDR.
public enum HDR {
    /// `img` (linear, 1 = SDR white, brighter parts above it) as it's shown.
    public static func finish(_ img: CIImage, _ p: HDRParams, _ out: HDROutput, scale: CGFloat = 1) -> CIImage {
        guard p.enabled else { return img }
        let e = img.extent
        switch out {
        case .hdr: return HDRKernels.color("hdrLimit", e, [img, p.peak])
        case .sdr:
            let s = p.sdr
            var o = HDRKernels.color("hdrToSDR", e, [img, p.peak, pow(2, s.brightness / 100 * 1.5), pow(2, -s.midtones / 100 * 0.8)])
            var l = LightParams()
            l.contrast = s.contrast; l.highlights = s.highlights; l.shadows = s.shadows; l.whites = s.whites; l.saturation = s.saturation
            o = Pipeline.tone(o, l, exposureInKernel: false)
            if s.clarity != 0 {
                var c = LightParams(); c.clarity = s.clarity
                o = Presence.localContrast(o, c)
            }
            return asSDR(HDRKernels.color("hdrLimit", e, [o, 1.0]))
        }
    }

    /// Core Image remembers how bright an HDR file gets through every filter, and folds the picture into SDR
    /// by a curve of its own when it's drawn to an SDR screen or file. Here that's done already.
    static func asSDR(_ img: CIImage) -> CIImage {
        if #available(macOS 26, *) { return img.settingContentHeadroom(1) }
        return img
    }

    /// `img` at `size`, as Lanczos scales an SDR photo. The light above white is scaled by itself, with a
    /// filter that has no negative parts: beside a lamp three stops above white, Lanczos leaves a dark ring.
    static func scaled(_ img: CIImage, to size: CGRect) -> CIImage {
        let kx = size.width / img.extent.width, ky = size.height / img.extent.height
        let base = HDRKernels.color("hdrBelow", img.extent, [img]).clampedToExtent()
            .applyingFilter("CILanczosScaleTransform", parameters: [kCIInputScaleKey: ky, kCIInputAspectRatioKey: kx / ky]).cropped(to: size)
        var above = HDRKernels.color("hdrAbove", img.extent, [img]).clampedToExtent()
        if ky < 1 { above = above.applyingFilter("CIGaussianBlur", parameters: [kCIInputRadiusKey: 0.42 / ky]) }
        above = above.transformed(by: CGAffineTransform(scaleX: kx, y: ky)).cropped(to: size)
        return HDRKernels.color("hdrAdd", size, [base, above])
    }

    /// Visualize HDR: the photo in grey, what's brighter than SDR white in a colour for each stop
    /// (up to 1 stop cyan, 2 blue, 3 purple, above that magenta).
    public static func visualize(_ img: CIImage) -> CIImage { asSDR(HDRKernels.color("hdrVisualize", img.extent, [img])) }
}

extension HDR {
    /// The clipping warning for the HDR look: yellow what's brighter than SDR white, red what reaches the
    /// HDR Limit, blue what's black.
    public static func clipping(_ img: CIImage, limit: Double) -> CIImage { HDRKernels.color("hdrClipping", img.extent, [img, pow(2, limit)]) }
}

enum HDRKernels {
    static let source = """
    #include <CoreImage/CoreImage.h>
    using namespace metal;
    constant float3 LUM = float3(0.2126, 0.7152, 0.0722);

    // The largest part of a colour, measured in Rec. 2020: a strong red that lies outside sRGB has a
    // red above 1 there and isn't HDR for that.
    static float top(float3 c) {
        float3 w = float3(dot(c, float3(0.627404, 0.329283, 0.043313)), dot(c, float3(0.069097, 0.919540, 0.011362)), dot(c, float3(0.016391, 0.088013, 0.895595)));
        return max(w.r, max(w.g, w.b));
    }

    [[stitchable]] float4 hdrLimit(coreimage::sample_t s, float peak) {
        float m = top(s.rgb);
        return m > peak ? float4(s.rgb * (peak / m), s.a) : s;
    }

    // A colour's part up to white and the light above that; `hdrAdd` puts them together again.
    [[stitchable]] float4 hdrBelow(coreimage::sample_t s) { return float4(s.rgb / max(top(s.rgb), 1.0), s.a); }
    [[stitchable]] float4 hdrAbove(coreimage::sample_t s) { return float4(s.rgb - s.rgb / max(top(s.rgb), 1.0), 0.0); }
    [[stitchable]] float4 hdrAdd(coreimage::sample_t a, coreimage::sample_t b) { return float4(a.rgb + b.rgb, a.a); }

    // Up to half of SDR white (about 73 % on screen) stays as it is; what's above is folded into the
    // rest, the limit landing on white.
    [[stitchable]] float4 hdrToSDR(coreimage::sample_t s, float peak, float gain, float mid) {
        float3 c = s.rgb * gain;
        float m = top(c);
        if (m <= 0.0) return float4(c, s.a);
        const float knee = 0.5;
        float P = max(peak * gain, 1.0), y = m;
        if (m > knee) {
            float x = (min(m, P) - knee) / (1.0 - knee), X = (P - knee) / (1.0 - knee);
            y = knee + (1.0 - knee) * x * (1.0 + x / (X * X)) / (1.0 + x);
        }
        y = pow(clamp(y, 0.0, 1.0), mid);
        return float4(c * (y / m), s.a);
    }

    [[stitchable]] float4 hdrClipping(coreimage::sample_t s, float peak) {
        if (s.a <= 0.0) return s;                     // beside the photo
        float m = top(s.rgb);
        if (m >= peak * 0.998) return float4(1.0, 0.0, 0.0, 1.0);
        if (m > 1.001) return float4(0.9, 0.75, 0.0, 1.0);
        return m <= 0.002 ? float4(0.0, 0.0, 1.0, 1.0) : s;
    }

    [[stitchable]] float4 hdrVisualize(coreimage::sample_t s) {
        float m = top(s.rgb), y = clamp(dot(s.rgb, LUM), 0.0, 1.0);
        if (m <= 1.0001) return float4(float3(y * 0.6), s.a);
        float3 c = m <= 2.0 ? float3(0.0, 0.75, 0.85) : m <= 4.0 ? float3(0.02, 0.10, 0.95) : m <= 8.0 ? float3(0.30, 0.02, 0.75) : float3(0.95, 0.0, 0.55);
        return float4(c, s.a);
    }
    """

    nonisolated(unsafe) private static var compiled: [String: CIKernel] = [:]
    private static let lock = NSLock()

    static func color(_ name: String, _ extent: CGRect, _ args: [Any]) -> CIImage {
        (kernel(name) as! CIColorKernel).apply(extent: extent, arguments: args)!
    }

    /// Each kernel is compiled from its own tagged copy of the source (see `AdjustKernels`).
    static func kernel(_ name: String) -> CIKernel {
        lock.lock(); defer { lock.unlock() }
        if let k = compiled[name] { return k }
        do {
            let ks = try CIKernel.kernels(withMetalString: "// photon hdr kernel: \(name)\n" + source)
            guard let k = ks.first(where: { $0.name == name }) else { fatalError("No kernel named \(name)") }
            compiled[name] = k
            return k
        } catch {
            fatalError("HDR kernels failed to compile: \(error)")
        }
    }
}
