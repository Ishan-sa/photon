import CoreImage
import Foundation

/// Develop's Tone Curve, like Lightroom's: a parametric curve (four regions with three split
/// points) followed by point curves for RGB and each channel. Values in 0…255.
public struct ToneCurveParams: Codable, Equatable, Hashable, Sendable {
    public static let identity = [CurvePoint(0, 0), CurvePoint(255, 255)]
    /// Parametric regions, −100…100.
    public var highlights: Double = 0
    public var lights: Double = 0
    public var darks: Double = 0
    public var shadows: Double = 0
    /// Split points between the regions, 0…100 (Lightroom's defaults 25 / 50 / 75).
    public var shadowSplit: Double = 25
    public var midSplit: Double = 50
    public var highlightSplit: Double = 75
    /// Point curves (0…255 in display values), applied after the parametric curve.
    public var rgb = ToneCurveParams.identity
    public var red = ToneCurveParams.identity
    public var green = ToneCurveParams.identity
    public var blue = ToneCurveParams.identity
    public init() {}

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        func v(_ k: CodingKeys, _ d: Double) -> Double { (try? c.decodeIfPresent(Double.self, forKey: k)) ?? d }
        func pts(_ k: CodingKeys) -> [CurvePoint] {
            let a = (try? c.decodeIfPresent([CurvePoint].self, forKey: k)) ?? []
            return a.count >= 2 ? a : ToneCurveParams.identity
        }
        highlights = v(.highlights, 0); lights = v(.lights, 0); darks = v(.darks, 0); shadows = v(.shadows, 0)
        shadowSplit = v(.shadowSplit, 25); midSplit = v(.midSplit, 50); highlightSplit = v(.highlightSplit, 75)
        rgb = pts(.rgb); red = pts(.red); green = pts(.green); blue = pts(.blue)
    }

    public var isDefault: Bool { self == ToneCurveParams() }

    /// True when the parametric sliders are all at zero (the splits alone change nothing).
    public var parametricIsFlat: Bool { highlights == 0 && lights == 0 && darks == 0 && shadows == 0 }

    /// True when the whole tone curve leaves every value where it was.
    public var isIdentity: Bool {
        parametricIsFlat && ToneCurve.isIdentity(rgb) && ToneCurve.isIdentity(red)
            && ToneCurve.isIdentity(green) && ToneCurve.isIdentity(blue)
    }

    /// The split points (0…1) as the curve uses them: kept in order and at least 5 apart.
    public var splits: (shadow: Double, mid: Double, highlight: Double) {
        let s = min(max(shadowSplit, 5), 85) / 100
        let m = min(max(midSplit / 100, s + 0.05), 0.90)
        let h = min(max(highlightSplit / 100, m + 0.05), 0.95)
        return (s, m, h)
    }
}

/// Runs after Basic tone and presence. Works on the picture's sRGB numbers, like the Curves layer.
public enum ToneCurve {
    /// The tone curve on `img`; the input itself when the curve changes nothing.
    public static func apply(_ img: CIImage, _ p: ToneCurveParams) -> CIImage {
        guard !p.isDefault, !p.isIdentity else { return img }
        let ext = img.extent
        let t = tables(p)
        return WideColour.keeping(img) { img in
            ToneCurveKernels.general("toneCurveLUT").apply(
                extent: ext,
                roiCallback: { i, r in i == 0 ? r : t.lut.extent },
                arguments: [img, t.lut, t.lo, t.loSlope, t.hi, t.hiSlope])?.cropped(to: ext) ?? img
        }
    }

    /// True when these points draw the diagonal from black to white.
    public static func isIdentity(_ pts: [CurvePoint]) -> Bool {
        let s = pts.sorted { $0.x < $1.x }
        guard let first = s.first, let last = s.last else { return true }
        return first.x <= 0 && last.x >= 255 && s.allSatisfy { abs($0.x - $0.y) < 1e-9 }
    }

    /// The final curve for each channel on 0…1 display values: parametric, then the RGB point
    /// curve, then that channel's point curve.
    public static func channels(_ p: ToneCurveParams) -> (r: (Double) -> Double, g: (Double) -> Double, b: (Double) -> Double) {
        let par = parametric(p)
        let rgb = ToneCurve.isIdentity(p.rgb) ? { $0 } : LUT.curve(p.rgb)
        func chain(_ pts: [CurvePoint]) -> (Double) -> Double {
            if ToneCurve.isIdentity(pts) { return { rgb(par($0)) } }
            let c = LUT.curve(pts)
            return { c(rgb(par($0))) }
        }
        return (chain(p.red), chain(p.green), chain(p.blue))
    }

    // MARK: Parametric curve

    /// One region's bump: 0 at `l` and `r`, 1 at the peak `c`, raised-cosine on both sides.
    /// Neighbouring bumps add up to 1 between their peaks, so equal sliders bend smoothly.
    private struct Bump {
        let l, c, r: Double
        func at(_ x: Double) -> Double {
            if x <= l || x >= r { return 0 }
            if x < c { let s = sin(.pi / 2 * (x - l) / (c - l)); return s * s }
            let s = cos(.pi / 2 * (x - c) / (r - c)); return s * s
        }
        /// The biggest lift (`up`) or drop that keeps the curve rising: the steepest side of
        /// a raised cosine of half-width w has slope π / 2w, so the amplitude stays below 2w/π.
        func amplitude(_ v: Double) -> Double {
            let a = min(max(v / 100, -1), 1)
            let base = 0.6 * (r - l) / 2
            let side = a >= 0 ? r - c : c - l
            return a * min(base, 0.8 * 2 * side / .pi)
        }
    }

    /// Lightroom's parametric curve on 0…1: Shadows, Darks, Lights and Highlights each bulge
    /// the curve over their own region (split by the three split points), fading into the
    /// neighbouring ones. Black and white stay put and the curve always rises.
    public static func parametric(_ p: ToneCurveParams) -> (Double) -> Double {
        guard !p.parametricIsFlat else { return { $0 } }
        let (s, m, h) = p.splits
        let cS = s / 2, cD = (s + m) / 2, cL = (m + h) / 2, cH = (h + 1) / 2
        let bumps = [Bump(l: 0, c: cS, r: cD), Bump(l: cS, c: cD, r: cL), Bump(l: cD, c: cL, r: cH), Bump(l: cL, c: cH, r: 1)]
        let amps = zip(bumps, [p.shadows, p.darks, p.lights, p.highlights]).map { $0.amplitude($1) }
        func lift(_ x: Double) -> Double { zip(bumps, amps).reduce(0) { $0 + $1.1 * $1.0.at(x) } }
        // Opposing neighbours (e.g. Shadows +100 next to Darks −100) can still fold the curve
        // back; scale the whole bend down just enough to keep a positive slope everywhere.
        let n = 2048
        var minSlope = Double.infinity, prev = lift(0)
        for i in 1...n {
            let v = lift(Double(i) / Double(n))
            minSlope = min(minSlope, (v - prev) * Double(n))
            prev = v
        }
        let k = minSlope < -0.95 ? 0.95 / -minSlope : 1
        return { x in
            guard x > 0, x < 1 else { return x }
            return min(max(x + k * lift(x), 0), 1)
        }
    }

    // MARK: Lookup table

    /// The baked lookup table (r, g, b = the three channel curves) and the straight-line
    /// continuation of each end for values outside 0…1 (extended range, out-of-gamut colour).
    struct Tables {
        let lut: CIImage
        let lo, loSlope, hi, hiSlope: CIVector
    }

    nonisolated(unsafe) private static var cache: (ToneCurveParams, Tables)?
    private static let cacheLock = NSLock()

    static func tables(_ p: ToneCurveParams) -> Tables {
        cacheLock.lock(); defer { cacheLock.unlock() }
        if let c = cache, c.0 == p { return c.1 }
        let f = channels(p)
        let n = Double(LUT.size - 1)
        func ends(_ g: (Double) -> Double) -> (Double, Double, Double, Double) {
            (g(0), (g(1 / n) - g(0)) * n, g(1), (g(1) - g(1 - 1 / n)) * n)
        }
        let r = ends(f.r), g = ends(f.g), b = ends(f.b)
        let t = Tables(lut: LUT.image { x in (f.r(x), f.g(x), f.b(x), 1) },
                       lo: CIVector(x: r.0, y: g.0, z: b.0), loSlope: CIVector(x: r.1, y: g.1, z: b.1),
                       hi: CIVector(x: r.2, y: g.2, z: b.2), hiSlope: CIVector(x: r.3, y: g.3, z: b.3))
        cache = (p, t)
        return t
    }
}

enum ToneCurveKernels {
    static let source = """
    #include <CoreImage/CoreImage.h>
    using namespace metal;

    // The sRGB curve, signed: the curve's points are the picture's numbers, as the histogram and
    // Lightroom's curve have them (on gamma 2.2 a point at 20 moved what is 13).
    static float3 encS(float3 c) { float3 a = abs(c); return sign(c) * select(1.055 * pow(a, float3(1.0 / 2.4)) - 0.055, a * 12.92, a <= 0.0031308); }
    static float3 decS(float3 p) { float3 a = abs(p); return sign(p) * select(pow((a + 0.055) / 1.055, float3(2.4)), a / 12.92, a <= 0.04045); }

    static float3 lutAt(coreimage::sampler lut, float3 v) {
        float n = lut.size().x;
        float3 x = clamp(v, 0.0, 1.0) * (n - 1.0) + 0.5;
        return float3(lut.sample(lut.transform(float2(x.r, 0.5))).r,
                      lut.sample(lut.transform(float2(x.g, 0.5))).g,
                      lut.sample(lut.transform(float2(x.b, 0.5))).b);
    }

    // Per-channel tone curve from a 1-pixel-high LUT (r, g, b). Values past black or white
    // continue the curve's end in a straight line instead of clipping.
    [[stitchable]] float4 toneCurveLUT(coreimage::sampler src, coreimage::sampler lut,
                                       float3 lo, float3 loSlope, float3 hi, float3 hiSlope) {
        float4 s = src.sample(src.coord());
        float3 p = encS(s.rgb);
        float3 q = lutAt(lut, p);
        q = select(q, lo + p * loSlope, p < 0.0);
        q = select(q, hi + (p - 1.0) * hiSlope, p > 1.0);
        return float4(decS(q), s.a);
    }
    """

    /// Each kernel is compiled from its own tagged copy of the source (see `AdjustKernels`).
    nonisolated(unsafe) private static var compiled: [String: CIKernel] = [:]
    private static let lock = NSLock()

    static func kernel(_ name: String) -> CIKernel {
        lock.lock(); defer { lock.unlock() }
        if let k = compiled[name] { return k }
        do {
            let ks = try CIKernel.kernels(withMetalString: "// photon tone curve kernel: \(name)\n" + source)
            guard let k = ks.first(where: { $0.name == name }) else { fatalError("No kernel named \(name)") }
            compiled[name] = k
            return k
        } catch {
            fatalError("Tone curve kernels failed to compile: \(error)")
        }
    }

    static func general(_ name: String) -> CIKernel { kernel(name) }
}
