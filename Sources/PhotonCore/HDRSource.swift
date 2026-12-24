import CoreImage
import CoreImage.CIFilterBuiltins
import Foundation

/// A merged HDR or panorama (a floating-point linear DNG) as a photo to develop: Lightroom's merged
/// DNGs develop like a RAW, with the Exposure slider extended to ±10 EV.
///
/// The file holds scene-referred linear light. A camera RAW in Photon goes through Core Image's
/// RAW decoder, whose default look (its "boost" tone curve) brightens the mid-tones and rolls off
/// the highlights; a merged file goes through the same curve (`BaseCurve`, measured from the
/// decoder), so the merge of a bracket looks like its middle exposure. Before the curve:
///
/// - White balance relative to the reference photo's as-shot one (Kelvin and tint as a RAW's).
/// - Exposure as a linear gain, then the camera decoder's black offset (`LinearDNG.Info.blackOffset`).
/// - Highlights below 0 also compress the range above white (an extended Reinhard curve on
///   luminance whose white point grows to 8 stops above white at −100), which is how a merged
///   file's extra range is brought in; the tone sliders then work on the result as on any RAW.
public final class HDRSource: @unchecked Sendable {
    public let url: URL
    public let width: Int, height: Int
    public let baselineExposure: Double
    public let info: LinearDNG.Info
    /// Parts of the picture are empty (a panorama's uncovered edges, Auto Crop off): shown white.
    public let hasTransparency: Bool
    private var full: CIImage?
    private var proxy: (CGFloat, CIImage)?
    private let lock = NSLock()

    public init(url: URL, probe: LinearDNG.Probe) {
        self.url = url
        width = probe.width; height = probe.height
        baselineExposure = probe.baselineExposure
        info = probe.info ?? LinearDNG.Info()
        hasTransparency = probe.hasTransparency
    }

    /// Where the picture is (1) and isn't (0), as grey, the size `linear(maxDimension:)` gives;
    /// nil when the file has no transparency mask.
    public func transparency(maxDimension: CGFloat?) -> CIImage? {
        guard hasTransparency else { return nil }
        let img = linear(maxDimension: maxDimension)
        return Self.alphaKernel.apply(extent: img.extent, arguments: [img])
    }

    static let alphaKernel: CIColorKernel = {
        let src = """
        #include <CoreImage/CoreImage.h>
        using namespace metal;
        [[stitchable]] float4 hdrAlphaToGrey(coreimage::sample_t s) { float a = clamp(s.a, 0.0, 1.0); return float4(a, a, a, 1.0); }
        """
        return try! CIKernel.kernels(withMetalString: src).first as! CIColorKernel
    }()

    /// The file's pixels as linear light (Rec. 2020 primaries, Core Image converts), at
    /// `maxDimension` (nil = full size). Decoded once; a proxy is made once per size.
    public func linear(maxDimension: CGFloat?) -> CIImage {
        lock.lock(); defer { lock.unlock() }
        let wantsFull = maxDimension.map { $0 >= CGFloat(max(width, height)) } ?? true
        if wantsFull && full == nil {
            guard let img = try? LinearDNG.read(url) else { return CIImage.empty() }
            full = CIImage(bitmapData: img.rgba, bytesPerRow: img.width * 8, size: CGSize(width: img.width, height: img.height),
                           format: .RGBAh, colorSpace: Self.space)
        }
        if wantsFull { return full ?? CIImage.empty() }
        let scale = maxDimension.map { min(1, $0 / CGFloat(max(width, height))) } ?? 1
        guard scale < 1, let maxDimension else { return full ?? CIImage.empty() }
        if let (d, img) = proxy, d == maxDimension { return img }
        // a box-averaged decode at a whole fraction of the size (at least the proxy's), then Lanczos to it
        let img: CIImage
        if let small = try? LinearDNG.read(url, maxDimension: Int(maxDimension)) {
            let base = CIImage(bitmapData: small.rgba, bytesPerRow: small.width * 8, size: CGSize(width: small.width, height: small.height),
                               format: .RGBAh, colorSpace: Self.space)
            img = Self.resized(base, to: maxDimension)
        } else {
            img = CIImage.empty()
        }
        proxy = (maxDimension, img)
        return img
    }

    /// `img` scaled so its long edge is `edge`, kept as pixels.
    static func resized(_ base: CIImage, to edge: CGFloat) -> CIImage {
        let k = min(1, edge / max(base.extent.width, base.extent.height))
        guard k < 1 else { return base }
        let r = CGRect(x: 0, y: 0, width: (base.extent.width * k).rounded(), height: (base.extent.height * k).rounded())
        return kept(base.applyingFilter("CILanczosScaleTransform", parameters: [kCIInputScaleKey: k, kCIInputAspectRatioKey: 1]).cropped(to: r))
    }

    /// `img` (at the origin) as pixels in memory, 16-bit floating point.
    static func kept(_ small: CIImage) -> CIImage {
        let r = small.extent, w = Int(r.width), h = Int(r.height)
        var data = Data(count: w * h * 8)
        data.withUnsafeMutableBytes { b in
            context.render(small, toBitmap: b.baseAddress!, rowBytes: w * 8, bounds: r, format: .RGBAh, colorSpace: space)
        }
        return CIImage(bitmapData: data, bytesPerRow: w * 8, size: r.size, format: .RGBAh, colorSpace: space)
    }

    /// The picture developed to the point a RAW decoder hands over: white balance, exposure,
    /// extended highlights, base curve. `hdr`: with the curve's shoulder let go, for HDR editing.
    public func image(light: LightParams, maxDimension: CGFloat?, hdr: Bool = false) -> CIImage {
        var img = linear(maxDimension: maxDimension)
        guard !img.extent.isEmpty else { return img }
        let ext = img.extent
        // the empty parts are drawn white at the end (`Pipeline.render`); developed as opaque
        if hasTransparency { img = img.settingAlphaOne(in: ext) }
        let wb = light.effectiveWhiteBalance(asShotKelvin: info.asShotKelvin, asShotTint: info.asShotTint)
        if abs(wb.kelvin - info.asShotKelvin) > 0.5 || abs(wb.tint - info.asShotTint) > 0.05 {
            img = Self.balanced(img, from: (info.asShotKelvin, info.asShotTint), to: wb)
        }
        let gain = Float(exp2(baselineExposure + light.exposure))
        let hi = Float(max(0, -light.highlights / 100))
        // the decoder takes it off before its exposure
        let black = Float(info.blackOffset * exp2(light.exposure))
        return (hdr ? Self.wideKernel : Self.kernel).apply(extent: ext, arguments: [img, gain, black, hi]) ?? img
    }

    /// A linear picture balanced for `a` as it is balanced for `b` (Kelvin and tint, a RAW's).
    static func balanced(_ img: CIImage, from a: (kelvin: Double, tint: Double), to b: (kelvin: Double, tint: Double)) -> CIImage {
        let f = CIFilter.temperatureAndTint()
        f.inputImage = img
        f.neutral = CIVector(x: 6500, y: 0)
        f.targetNeutral = CIVector(x: 6500 * a.kelvin / max(b.kelvin, 1000), y: -(b.tint - a.tint) / 1.5)
        return f.outputImage!.cropped(to: img.extent)
    }

    /// The Exposure slider's range for a merged file (Lightroom: ±10 for HDR DNGs).
    public static let exposureRange: ClosedRange<Double> = -10...10

    static let space = CGColorSpace(name: CGColorSpace.extendedLinearITUR_2020)!
    static let context = CIContext(options: [.workingColorSpace: CGColorSpace(name: CGColorSpace.extendedLinearSRGB)!, .cacheIntermediates: false])

    static let kernel = developKernel("hdrDevelop", curve: "baseCurve")
    /// The same up to the mid-tones; above them the curve doesn't roll off to white but runs on, in
    /// the end as fast as the light does.
    static let wideKernel = developKernel("hdrDevelopWide", curve: "wideCurve")

    private static func developKernel(_ name: String, curve: String) -> CIColorKernel {
        let src = """
        #include <CoreImage/CoreImage.h>
        using namespace metal;
        \(BaseCurve.metalFunction)
        static float wideCurve(float v) {
            const float k = 0.401303, y = 0.719297, s = 0.82, w = 0.5;
            return v <= k ? baseCurve(v) : y + (v - k) - (1.0 - s) * w * (1.0 - exp((k - v) / w));
        }
        [[stitchable]] float4 \(name)(coreimage::sample_t s, float gain, float black, float hi) {
            float3 c = s.rgb * gain;
            c -= black * (1.0 - clamp(c, 0.0, 1.0));
            if (hi > 0.0) {
                const float3 lum = float3(0.2627, 0.6780, 0.0593);
                float Y = dot(max(c, float3(0.0)), lum);
                const float k = 0.5;
                if (Y > k) {
                    float H = exp2(hi * 8.0);
                    float Lw = (H - k) / (1.0 - k);
                    float u = (Y - k) / (1.0 - k);
                    float u2 = u * (1.0 + u / (Lw * Lw)) / (1.0 + u);
                    c *= (k + u2 * (1.0 - k)) / Y;
                }
            }
            return float4(\(curve)(c.r), \(curve)(c.g), \(curve)(c.b), s.a);
        }
        """
        let ks = try! CIKernel.kernels(withMetalString: src)
        return ks.first { $0.name == name } as! CIColorKernel
    }
}

/// Core Image's RAW "boost" curve, the look Photon's RAWs have by default: output linear light for
/// input linear light, measured on a linear DNG ramp decoded with boost 0 and boost 1
/// (Darwin 27, 2026-12-21). Merged files are developed through it so they look like their
/// sources; JPEG sources are taken back through its inverse before merging.
public enum BaseCurve {
    /// Measured (linear in, linear out).
    static let points: [(Double, Double)] = [
        (0.000772, 0.000566), (0.002842, 0.002191), (0.005633, 0.004624), (0.009406, 0.008342),
        (0.014528, 0.014147), (0.021459, 0.023309), (0.030860, 0.037936), (0.043558, 0.061218),
        (0.060795, 0.098064), (0.084105, 0.154417), (0.115696, 0.235027), (0.158512, 0.339249),
        (0.216542, 0.460994), (0.295059, 0.590880), (0.401303, 0.719297), (0.545579, 0.837556),
        (0.740401, 0.937307), (1.0, 1.0),
    ]
    static let lowLog2 = -11.0
    static let toeSlope = 0.733
    static let shoulderSlope = 0.24

    /// log2(output) at evenly spaced log2(input) from `lowLog2` to 0.
    static let table: [Double] = (0..<64).map { i in
        let l = lowLog2 + (0 - lowLog2) * Double(i) / 63
        return log2(apply(exp2(l)))
    }

    /// The curve (piecewise linear in log–log between the measured points).
    public static func apply(_ v: Double) -> Double {
        if v <= 0 { return v * toeSlope }
        if v >= 1 { return 1 + (v - 1) * shoulderSlope }
        let p = points
        if v <= p[0].0 { return v * (p[0].1 / p[0].0) }
        for i in 1..<p.count where v <= p[i].0 {
            let t = (log2(v) - log2(p[i - 1].0)) / (log2(p[i].0) - log2(p[i - 1].0))
            return exp2(log2(p[i - 1].1) + t * (log2(p[i].1) - log2(p[i - 1].1)))
        }
        return 1
    }

    /// The inverse: what linear light the curve turns into `v`.
    public static func inverse(_ v: Double) -> Double {
        if v <= 0 { return v / toeSlope }
        if v >= 1 { return 1 + (v - 1) / shoulderSlope }
        let p = points
        if v <= p[0].1 { return v * (p[0].0 / p[0].1) }
        for i in 1..<p.count where v <= p[i].1 {
            let t = (log2(v) - log2(p[i - 1].1)) / (log2(p[i].1) - log2(p[i - 1].1))
            return exp2(log2(p[i - 1].0) + t * (log2(p[i].0) - log2(p[i - 1].0)))
        }
        return 1
    }

    /// `static float baseCurve(float v)` for Metal kernels.
    static var metalFunction: String {
        let t = table.map { String(format: "%.6f", $0) }.joined(separator: ", ")
        return """
        constant float baseCurveTable[\(table.count)] = { \(t) };
        static float baseCurve(float v) {
            const float lo = \(lowLog2), hi = 0.0;
            const int n = \(table.count);
            if (v <= 0.0) { return v * \(toeSlope); }
            if (v >= 1.0) { return 1.0 + (v - 1.0) * \(shoulderSlope); }
            float l = log2(v);
            if (l <= lo) { return v * \(toeSlope); }
            float t = (l - lo) / (hi - lo) * float(n - 1);
            int i = min(int(t), n - 2);
            float f = t - float(i);
            return exp2(mix(baseCurveTable[i], baseCurveTable[i + 1], f));
        }
        """
    }

    /// A Core Image kernel that applies the inverse per channel (JPEG → scene-linear before merging).
    static let inverseKernel: CIColorKernel = {
        let table = (0..<64).map { i -> String in
            let l = lowLog2 + (0 - lowLog2) * Double(i) / 63
            return String(format: "%.6f", log2(inverse(exp2(l))))
        }.joined(separator: ", ")
        let src = """
        #include <CoreImage/CoreImage.h>
        using namespace metal;
        constant float invTable[64] = { \(table) };
        static float inv(float v) {
            const float lo = \(lowLog2);
            if (v <= 0.0) { return v / \(toeSlope); }
            if (v >= 1.0) { return 1.0 + (v - 1.0) / \(shoulderSlope); }
            float l = log2(v);
            if (l <= lo) { return v / \(toeSlope); }
            float t = (l - lo) / (0.0 - lo) * 63.0;
            int i = min(int(t), 62);
            return exp2(mix(invTable[i], invTable[i + 1], t - float(i)));
        }
        [[stitchable]] float4 baseCurveInverse(coreimage::sample_t s) { return float4(inv(s.r), inv(s.g), inv(s.b), s.a); }
        """
        return try! CIKernel.kernels(withMetalString: src).first { $0.name == "baseCurveInverse" } as! CIColorKernel
    }()

    public static func inverse(_ img: CIImage) -> CIImage {
        inverseKernel.apply(extent: img.extent, arguments: [img]) ?? img
    }
}
