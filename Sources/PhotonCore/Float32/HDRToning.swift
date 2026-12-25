import CoreImage
import Foundation

/// Image ▸ Adjustments ▸ HDR Toning, and the way from 32 bits to 8 or 16: light of any range brought into black to white.
///
/// The four methods and their controls are Photoshop's. How Adobe works them out isn't published, so the maths here is Photon's own:
/// - Exposure and Gamma: light × 2^exposure, raised to 1/gamma, cut at white.
/// - Highlight Compression: v(1 + v/w²)/(1 + v) on each pixel's brightest channel, w the brightest in the picture: that
///   comes out white, and a picture with nothing above white stays as it is.
/// - Equalize Histogram: each brightness goes where its share of the picture puts it, with the steepest parts held back.
/// - Local Adaptation: the picture's broad light (found with an edge-keeping blur: Radius, and Strength, the step in stops that counts
///   as an edge) is squeezed into 7 stops when it has more; the detail on top of it is kept, times Detail.
public struct HDRToning: Codable, Equatable, Hashable, Sendable {
    public enum Method: String, Codable, CaseIterable, Sendable {
        case exposureAndGamma, highlightCompression, equalizeHistogram, localAdaptation
        public var label: String {
            switch self {
            case .exposureAndGamma: "Exposure and Gamma"
            case .highlightCompression: "Highlight Compression"
            case .equalizeHistogram: "Equalize Histogram"
            case .localAdaptation: "Local Adaptation"
            }
        }
        public static func parse(_ s: String) -> Method? {
            let k = s.lowercased().filter(\.isLetter)
            return allCases.first { $0.rawValue.lowercased() == k } ?? (k == "exposure" ? .exposureAndGamma : k == "highlights" ? .highlightCompression
                : k == "equalize" || k == "equalise" ? .equalizeHistogram : k == "local" ? .localAdaptation : nil)
        }
    }
    public var method = Method.localAdaptation
    /// Exposure and Gamma, and Local Adaptation's Tone and Detail: −20…20 stops, 0.1…10.
    public var exposure: Double = 0
    public var gamma: Double = 1
    /// Edge Glow: 1…500 px, 0.1…4.
    public var radius: Double = 35
    public var strength: Double = 0.52
    public var smoothEdges = false
    /// −30…300 %.
    public var detail: Double = 30
    /// −100…100 %.
    public var shadow: Double = 0
    public var highlight: Double = 0
    public var vibrance: Double = 20
    public var saturation: Double = 20
    /// Toning Curve and Histogram: 0…255 points on what comes out.
    public var curve: [CurvePoint] = [CurvePoint(0, 0), CurvePoint(255, 255)]

    public init(_ m: Method = .localAdaptation) { method = m }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self), d = HDRToning()
        func v<T: Decodable>(_ k: CodingKeys, _ d: T) -> T { ((try? c.decodeIfPresent(T.self, forKey: k)) ?? nil) ?? d }
        method = v(.method, d.method); exposure = v(.exposure, 0); gamma = v(.gamma, 1); radius = v(.radius, d.radius); strength = v(.strength, d.strength)
        smoothEdges = v(.smoothEdges, false); detail = v(.detail, d.detail); shadow = v(.shadow, 0); highlight = v(.highlight, 0)
        vibrance = v(.vibrance, d.vibrance); saturation = v(.saturation, d.saturation); curve = v(.curve, d.curve)
    }

    /// Every setting within its slider.
    public var clamped: HDRToning {
        func c(_ v: Double, _ a: Double, _ b: Double, _ d: Double) -> Double { v.isFinite ? min(max(v, a), b) : d }
        var t = self
        t.exposure = c(exposure, -20, 20, 0); t.gamma = c(gamma, 0.1, 10, 1); t.radius = c(radius, 1, 500, 35); t.strength = c(strength, 0.1, 4, 0.52)
        t.detail = c(detail, -30, 300, 30); t.shadow = c(shadow, -100, 100, 0); t.highlight = c(highlight, -100, 100, 0)
        t.vibrance = c(vibrance, -100, 100, 20); t.saturation = c(saturation, -100, 100, 20)
        if curve.count < 2 { t.curve = HDRToning().curve }
        return t
    }

    /// What the methods have to know of the whole picture, read once (the dialog's preview uses it again and again).
    public struct Measure: Sendable {
        var width = 0, height = 0
        /// Long edge over the measured one's.
        var scale: CGFloat = 1
        /// log₂ of each measured pixel's luminance.
        var stops: [Float] = []
        var peak: Double = 1

        public init(_ light: CIImage) {
            let e = light.extent
            guard !e.isInfinite, e.width >= 1, e.height >= 1 else { return }
            let i = light.transformed(by: CGAffineTransform(translationX: -e.minX, y: -e.minY))
            let p = PixelAdjust.read(i, frame: i.extent, maxEdge: 1024)
            width = p.width; height = p.height; scale = e.width / CGFloat(p.width)
            stops = [Float](repeating: 0, count: p.count)
            for k in 0..<p.count { stops[k] = log2(max(Self.y(p.rgb(k)), ToneKernels.floor)) }
            peak = ToneKernels.brightest(i)
        }
        static func y(_ c: SIMD3<Float>) -> Float { 0.2126 * c.x + 0.7152 * c.y + 0.0722 * c.z }
        /// The value `share` of the pixels are under.
        static func percentile(_ v: [Float], _ share: Double) -> Float {
            guard !v.isEmpty else { return 0 }
            let s = v.sorted()
            return s[min(max(Int(Double(s.count - 1) * share), 0), s.count - 1)]
        }
    }

    /// `light` (premultiplied, 1 = white) within black and white.
    public func apply(to light: CIImage) -> CIImage { apply(to: light, Measure(light)) }

    /// `size`: canvas px per px of `light`, for a small preview's Radius.
    public func apply(to light: CIImage, _ m: Measure, size: CGFloat = 1) -> CIImage {
        let t = clamped, ext = light.extent
        guard !m.stops.isEmpty else { return light }
        switch t.method {
        case .exposureAndGamma: return ToneKernels.cut(ToneKernels.exposure(light, stops: t.exposure, gamma: t.gamma))
        case .highlightCompression:
            return ToneKernels.cut(ToneKernels.compress(light, peak: CIImage(color: CIColor(red: m.peak, green: m.peak, blue: m.peak, alpha: 1, colorSpace: DocumentPixels.linearSRGB)!).cropped(to: ext)))
        case .equalizeHistogram: return ToneKernels.cut(t.equalized(light, m))
        case .localAdaptation: return ToneKernels.cut(t.adapted(light, m, size: size))
        }
    }

    private func equalized(_ light: CIImage, _ m: Measure) -> CIImage {
        let lo = HDRToning.Measure.percentile(m.stops, 0.001), hi = max(m.stops.max() ?? 0, lo + 0.01), n = 1024
        var h = [Double](repeating: 0, count: n)
        for v in m.stops { h[min(max(Int((v - lo) / (hi - lo) * Float(n - 1)), 0), n - 1)] += 1 }
        // no brightness is spread more than four times as far as an even picture's would be
        let top = 4 * Double(m.stops.count) / Double(n)
        let over = h.reduce(0) { $0 + max($1 - top, 0) } / Double(n)
        var sum = 0.0
        let share = h.map { v -> Double in sum += min(v, top) + over; return sum }
        let lut = LUT.image { x in let v = share[Int((x * Double(n - 1)).rounded())] / max(sum, 1); return (v, v, v, 1) }
        return ToneKernels.general("toneEqualize").apply(extent: light.extent, roiCallback: { i, r in i == 0 ? r : lut.extent }, arguments: [light, lut, lo, hi]) ?? light
    }

    private func adapted(_ light: CIImage, _ m: Measure, size: CGFloat) -> CIImage {
        let ext = light.extent, w = m.width, h = m.height
        // the broad light as a·stops + b, from the measured picture (a guided filter), stretched over the full one
        let r = max(1, Int((radius / Double(m.scale * size)).rounded()))
        let eps = Float(strength * strength)
        let mean = Self.box(m.stops, w, h, r), square = Self.box(m.stops.map { $0 * $0 }, w, h, r)
        var a = [Float](repeating: 0, count: w * h), b = a
        for k in 0..<(w * h) { let v = max(square[k] - mean[k] * mean[k], 0); a[k] = v / (v + eps); b[k] = mean[k] * (1 - a[k]) }
        for _ in 0..<(smoothEdges ? 2 : 1) { a = Self.box(a, w, h, r); b = Self.box(b, w, h, r) }
        var broad = [Float](repeating: 0, count: w * h)
        for k in 0..<(w * h) { broad[k] = a[k] * m.stops[k] + b[k] }
        let hi = max(Measure.percentile(broad, 0.998), 0), lo = min(Measure.percentile(broad, 0.01), hi - 1)
        let squeeze = min(1, 7 / (hi - lo))
        var map = [Float](repeating: 1, count: w * h * 4)
        for k in 0..<(w * h) { map[k * 4] = a[k]; map[k * 4 + 1] = b[k]; map[k * 4 + 2] = 0 }
        let small = CIImage(bitmapData: map.withUnsafeBytes { Data($0) }, bytesPerRow: w * 16, size: CGSize(width: w, height: h), format: .RGBAf, colorSpace: nil)
        let ab = small.clampedToExtent().transformed(by: CGAffineTransform(scaleX: ext.width / CGFloat(w), y: ext.height / CGFloat(h))
            .concatenating(CGAffineTransform(translationX: ext.minX, y: ext.minY))).cropped(to: ext)
        var out = ToneKernels.color("toneLocal").apply(extent: ext, arguments: [
            light, ab, CIVector(x: CGFloat(hi), y: CGFloat(squeeze), z: 1 + detail / 100, w: exposure),
            CIVector(x: 1 / gamma, y: shadow / 100, z: highlight / 100, w: 0), CIVector(x: vibrance / 100, y: saturation / 100)]) ?? light
        if curve != HDRToning().curve {
            var c = Curves()
            c.rgb = curve
            out = Adjustment.curves(c).apply(to: out).cropped(to: ext)
        }
        return out
    }

    /// The mean of the (2r + 1)² pixels around each, those past the edge left out.
    static func box(_ v: [Float], _ w: Int, _ h: Int, _ r: Int) -> [Float] {
        func pass(_ v: [Float], _ w: Int, _ h: Int) -> [Float] {               // along the rows, into columns
            var out = [Float](repeating: 0, count: w * h)
            v.withUnsafeBufferPointer { v in out.withUnsafeMutableBufferPointer { out in
                for y in 0..<h {
                    let row = y * w
                    var sum = 0.0, n = 0
                    for x in 0..<min(r, w) { sum += Double(v[row + x]); n += 1 }
                    for x in 0..<w {
                        if x + r < w { sum += Double(v[row + x + r]); n += 1 }
                        if x - r - 1 >= 0 { sum -= Double(v[row + x - r - 1]); n -= 1 }
                        out[x * h + y] = Float(sum / Double(n))
                    }
                }
            } }
            return out
        }
        return pass(pass(v, w, h), h, w)
    }
}

/// HDR Toning's and the 32-bit preview's kernels: light in, light out, premultiplied.
enum ToneKernels {
    /// The darkest light with stops of its own: 16 below white.
    static let floor: Float = 1.0 / 65536

    static let source = """
    #include <CoreImage/CoreImage.h>
    using namespace metal;
    constant float3 LUM = float3(0.2126, 0.7152, 0.0722);
    static float stops(float3 c) { return log2(max(dot(c, LUM), 1.0 / 65536.0)); }

    [[stitchable]] float4 toneExposure(coreimage::sample_t s, float k, float g) {
        if (s.a <= 0.0) { return s; }
        float3 c = s.rgb / s.a * k;
        if (g != 1.0) { c = sign(c) * pow(abs(c), float3(g)); }
        return float4(c * s.a, s.a);
    }
    [[stitchable]] float4 toneCompress(coreimage::sample_t s, coreimage::sample_t peak) {
        if (s.a <= 0.0) { return s; }
        float3 c = max(s.rgb / s.a, 0.0);
        float v = max(c.r, max(c.g, c.b)), w = max(max(peak.r, max(peak.g, peak.b)), 1.0);
        return float4(c * (1.0 + v / (w * w)) / (1.0 + v) * s.a, s.a);
    }
    // Into black to white: a colour brighter than white goes towards white, its light kept as far as it can be.
    [[stitchable]] float4 toneCut(coreimage::sample_t s) {
        if (s.a <= 0.0) { return s; }
        return float4(clamp(s.rgb / s.a, 0.0, 1.0) * s.a, s.a);
    }
    [[stitchable]] float4 toneEqualize(coreimage::sampler src, coreimage::sampler lut, float lo, float hi) {
        float4 s = src.sample(src.coord());
        if (s.a <= 0.0) { return s; }
        float3 c = max(s.rgb / s.a, 0.0);
        float L = stops(c), n = lut.size().x;
        float x = clamp((L - lo) / (hi - lo), 0.0, 1.0) * (n - 1.0) + 0.5;
        float v = lut.sample(lut.transform(float2(x, 0.5))).r;
        return float4(c * pow(max(v, 0.0), 2.2) / exp2(L) * s.a, s.a);
    }
    // top: x where white is (stops), y how far the broad light is squeezed, z the detail's strength, w exposure.
    // tone: x 1/gamma, y shadow, z highlight. colour: x vibrance, y saturation.
    [[stitchable]] float4 toneLocal(coreimage::sample_t s, coreimage::sample_t ab, float4 top, float4 tone, float2 colour) {
        if (s.a <= 0.0) { return s; }
        float3 c = max(s.rgb / s.a, 0.0);
        float L = stops(c), broad = ab.r * L + ab.g;
        float o = (broad - top.x) * top.y + (L - broad) * top.z + top.w;
        o *= tone.x;
        float p = clamp(exp2(o / 2.2), 0.0, 1.0);                          // about how bright it looks
        o += tone.y * 2.0 * (1.0 - smoothstep(0.0, 0.6, p)) + tone.z * smoothstep(0.4, 1.0, p);
        c *= exp2(o - L);
        float Y = dot(c, LUM), mx = max(c.r, max(c.g, c.b)), mn = min(c.r, min(c.g, c.b));
        float has = mx > 1e-6 ? (mx - mn) / mx : 0.0;
        c = max(Y + (c - Y) * max(1.0 + colour.y + colour.x * (1.0 - has), 0.0), 0.0);
        mx = max(c.r, max(c.g, c.b));
        if (mx > 1.0) { c = Y >= 1.0 ? float3(1.0) : Y + (c - Y) * (1.0 - Y) / (mx - Y); }
        return float4(c * s.a, s.a);
    }
    [[stitchable]] float4 toneMax(coreimage::sample_t s) {
        float v = s.a > 0.0 ? max(s.r, max(s.g, s.b)) / s.a : 0.0;
        return float4(v, v, v, 1.0);
    }
    """

    nonisolated(unsafe) private static var compiled: [String: CIKernel] = [:]
    private static let lock = NSLock()
    static func general(_ name: String) -> CIKernel {
        lock.lock(); defer { lock.unlock() }
        if let k = compiled[name] { return k }
        do {
            let ks = try CIKernel.kernels(withMetalString: "// photon tone kernel: \(name)\n" + source)
            guard let k = ks.first(where: { $0.name == name }) else { fatalError("No kernel named \(name)") }
            compiled[name] = k
            return k
        } catch { fatalError("Tone kernels failed to compile: \(error)") }
    }
    static func color(_ name: String) -> CIColorKernel { general(name) as! CIColorKernel }

    static func exposure(_ i: CIImage, stops: Double, gamma: Double) -> CIImage {
        stops == 0 && gamma == 1 ? i : color("toneExposure").apply(extent: i.extent, arguments: [i, pow(2, stops), 1 / gamma]) ?? i
    }
    static func compress(_ i: CIImage, peak: CIImage) -> CIImage { color("toneCompress").apply(extent: i.extent, arguments: [i, peak]) ?? i }
    static func cut(_ i: CIImage) -> CIImage { color("toneCut").apply(extent: i.extent, arguments: [i]) ?? i }

    /// The brightest channel anywhere in `i`, everywhere.
    static func peak(_ i: CIImage) -> CIImage {
        let v = color("toneMax").apply(extent: i.extent, arguments: [i]) ?? i
        return v.applyingFilter("CIAreaMaximum", parameters: [kCIInputExtentKey: CIVector(cgRect: i.extent)]).clampedToExtent().cropped(to: i.extent)
    }
    /// The same as a number, at least 1.
    static func brightest(_ i: CIImage) -> Double {
        var px = [Float](repeating: 0, count: 4)
        let m = (color("toneMax").apply(extent: i.extent, arguments: [i]) ?? i).applyingFilter("CIAreaMaximum", parameters: [kCIInputExtentKey: CIVector(cgRect: i.extent)])
        DocumentPixels.floatContext.render(m, toBitmap: &px, rowBytes: 16, bounds: CGRect(x: 0, y: 0, width: 1, height: 1), format: .RGBAf, colorSpace: nil)
        return px[0].isFinite ? max(1, Double(px[0])) : 1
    }
}
