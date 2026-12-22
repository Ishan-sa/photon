import CoreImage
import Foundation

/// RGB + luminance histogram of a rendered image, for the Develop panel.
public struct Histogram: Equatable, Sendable {
    public static let bins = 128
    /// Counts per bin (0 = black … bins−1 = white), in display (sRGB) values.
    public var red: [Float] = []
    public var green: [Float] = []
    public var blue: [Float] = []
    public var luminance: [Float] = []
    /// Share of pixels clipped to pure black / pure white in any channel.
    public var shadowClipping: Float = 0
    public var highlightClipping: Float = 0
    /// Share of pixels the clipping overlay paints blue (every channel at or below ~0.002 linear,
    /// 6/255 in display values). The shadow triangle lights from this, so it agrees with the overlay;
    /// `shadowClipping` alone also counts saturated colours that have one channel at 0.
    public var crushedShadows: Float = 0
    public init() {}

    /// Longest edge the image is shrunk to before counting: plenty for a 128-bin histogram.
    public static let maxEdge: CGFloat = 512

    /// Counts the image's display (8-bit sRGB) values. Fast enough to run after every edit,
    /// off the main thread: the image is shrunk to `maxEdge` first. Transparent pixels
    /// (outside a Transform warp) don't count.
    public static func compute(_ img: CIImage, context: CIContext) -> Histogram {
        var h = Histogram()
        h.red = [Float](repeating: 0, count: bins)
        h.green = h.red; h.blue = h.red; h.luminance = h.red
        let ext = img.extent
        guard !ext.isEmpty, !ext.isInfinite else { return h }

        let k = min(1, maxEdge / max(ext.width, ext.height))
        let w = max(1, Int((ext.width * k).rounded(.down))), ht = max(1, Int((ext.height * k).rounded(.down)))
        // clamp first so the shrink doesn't blend the border with the transparent outside
        let small = img.clampedToExtent()
            .transformed(by: CGAffineTransform(translationX: -ext.minX, y: -ext.minY).concatenating(CGAffineTransform(scaleX: k, y: k)))
        var buf = [UInt8](repeating: 0, count: w * ht * 4)
        context.render(small, toBitmap: &buf, rowBytes: w * 4, bounds: CGRect(x: 0, y: 0, width: w, height: ht),
                       format: .RGBA8, colorSpace: CGColorSpace(name: CGColorSpace.sRGB)!)
        // which pixels are blown, as the clipping overlay says it
        var blown = [UInt8](repeating: 0, count: w * ht * 4)
        if let flags = HistogramKernels.color("blownFlag").apply(extent: small.extent, arguments: [small]) {
            context.render(flags, toBitmap: &blown, rowBytes: w * 4, bounds: CGRect(x: 0, y: 0, width: w, height: ht), format: .RGBA8, colorSpace: nil)
        }

        var r = [Int](repeating: 0, count: 256), g = r, b = r, y = r
        var low = 0, high = 0, crushed = 0, counted = 0
        buf.withUnsafeBufferPointer { p in
            var i = 0
            let n = w * ht * 4
            while i < n {
                let a = Int(p[i + 3])
                if a > 0 {
                    var R = Int(p[i]), G = Int(p[i + 1]), B = Int(p[i + 2])
                    if a < 255 {          // premultiplied: undo it for edge pixels
                        R = min(255, R * 255 / a); G = min(255, G * 255 / a); B = min(255, B * 255 / a)
                    }
                    r[R] += 1; g[G] += 1; b[B] += 1
                    // Rec. 709 luma of the display values
                    y[(R * 54 + G * 183 + B * 19 + 128) >> 8] += 1
                    if R == 0 || G == 0 || B == 0 { low += 1 }
                    if (R == 255 || G == 255 || B == 255) && blown[i] > 127 { high += 1 }
                    if max(R, G, B) <= 6 { crushed += 1 }
                    counted += 1
                }
                i += 4
            }
        }
        guard counted > 0 else { return h }
        let per = 256 / bins
        for v in 0..<256 {
            let bin = v / per
            h.red[bin] += Float(r[v]); h.green[bin] += Float(g[v])
            h.blue[bin] += Float(b[v]); h.luminance[bin] += Float(y[v])
        }
        h.shadowClipping = Float(low) / Float(counted)
        h.highlightClipping = Float(high) / Float(counted)
        h.crushedShadows = Float(crushed) / Float(counted)
        return h
    }
}

/// Lightroom's clipping warning: blown highlights in red, crushed shadows in blue.
public enum ClippingOverlay {
    /// Pixels with any channel at or above 1.0 (linear) turn solid red; pixels with every channel
    /// at or below ~0.002 turn solid blue; the rest are untouched. A colour outside sRGB always has
    /// a channel past its end; it is blown only when ProPhoto RGB, which Lightroom's warnings go
    /// by, can't hold it either.
    public static func apply(_ img: CIImage) -> CIImage {
        let ext = img.extent
        guard !ext.isEmpty else { return img }
        return HistogramKernels.color("clipWarning").apply(extent: ext, arguments: [img])?.cropped(to: ext) ?? img
    }
}

enum HistogramKernels {
    static let source = """
    #include <CoreImage/CoreImage.h>
    using namespace metal;

    static bool blown(float3 c) {
        float mx = max(c.r, max(c.g, c.b)), mn = min(c.r, min(c.g, c.b));
        if (mx < 0.9999) return false;
        if (mn > -0.002) return true;
        float3 p = float3(dot(c, float3(0.5293, 0.3300, 0.1407)), dot(c, float3(0.0983, 0.8734, 0.0282)), dot(c, float3(0.0169, 0.1177, 0.8654)));
        return max(p.r, max(p.g, p.b)) >= 0.9999;
    }
    [[stitchable]] float4 blownFlag(coreimage::sample_t s) {
        float v = s.a > 0.0 && blown(s.rgb / s.a) ? 1.0 : 0.0;
        return float4(v, v, v, 1.0);
    }

    // Highlights: any channel at 1.0 or above (half floats put the next value below 1 at 0.9995).
    // Shadows: every channel at or below 0.002 (about 6/255 in display values).
    [[stitchable]] float4 clipWarning(coreimage::sample_t s) {
        if (s.a <= 0.0) return s;
        float3 c = s.rgb / s.a;
        if (blown(c)) return float4(s.a, 0.0, 0.0, s.a);
        if (max(c.r, max(c.g, c.b)) <= 0.002) return float4(0.0, 0.0, s.a, s.a);
        return s;
    }
    """

    /// Each kernel is compiled from its own tagged copy of the source (see `AdjustKernels`).
    nonisolated(unsafe) private static var compiled: [String: CIKernel] = [:]
    private static let lock = NSLock()

    static func kernel(_ name: String) -> CIKernel {
        lock.lock(); defer { lock.unlock() }
        if let k = compiled[name] { return k }
        do {
            let ks = try CIKernel.kernels(withMetalString: "// photon histogram kernel: \(name)\n" + source)
            guard let k = ks.first(where: { $0.name == name }) else { fatalError("No kernel named \(name)") }
            compiled[name] = k
            return k
        } catch {
            fatalError("Histogram kernels failed to compile: \(error)")
        }
    }

    static func color(_ name: String) -> CIColorKernel { kernel(name) as! CIColorKernel }
}
