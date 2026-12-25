import CoreGraphics
import CoreImage
import Foundation

// Image ▸ Mode ▸ Lab Color. A Lab document keeps Lightness, a and b themselves, as Photoshop does, so
// editing the Lightness channel leaves the colour alone and colours no RGB profile holds survive.
//
// It is stored and composited as a CMYK document is (InkDocument.swift): its numbers are a plane of
// their own, which only joins sRGB when it is shown. r, g, b of the plane are L / 100, (a + 128) / 255
// and (b + 128) / 255, the numbers an 8-bit Lab file holds; there is no second plane. A colour in a Lab
// document holds its Lab values where a CMYK one's holds its inks (`Ink.lab`).
//
// Lab goes to light and back with formulas, never through a profile: ColorSync's own conversion
// moves greys by 1.2 of 255, and Core Image's drops the colours sRGB lacks.

extension Ink {
    /// A Lab colour's numbers, kept the way inks are (1 − number). No amount of black marks them.
    public init(lab c: LabColor) {
        let n = c.numbers
        self.init(1 - n.r, 1 - n.g, 1 - n.b, -1)
    }
    public var isLab: Bool { k < 0 }
    /// The Lab colour a Lab document's colour holds; nil for inks.
    public var lab: LabColor? { isLab ? LabColor(numbers: RGB(1 - c, 1 - m, 1 - y)) : nil }
}

extension LabColor {
    /// As a Lab document's numbers, 0…1.
    public var numbers: RGB {
        func u(_ v: Double) -> Double { min(max(v, 0), 1) }
        return RGB(u(l / 100), u((a + 128) / 255), u((b + 128) / 255))
    }
    public init(numbers n: RGB) { self.init(l: n.r * 100, a: n.g * 255 - 128, b: n.b * 255 - 128) }
    /// a = 0 and b = 0 as numbers.
    static let neutral = 128.0 / 255
}

extension DocColorSpace {
    /// A Lab Color document's.
    public var isLab: Bool { self == .lab }
    /// The document's numbers are planes of their own: a CMYK or a Lab document.
    public var hasPlanes: Bool { isCMYK || isLab }
    /// What the canvas is drawn on screen in: the document's own profile; for a CMYK or Lab document,
    /// whose colours sRGB often lacks (cyan ink), Display P3.
    public var screenSpace: CGColorSpace { hasPlanes ? DocColorSpace.displayP3.cgSpace : cgSpace }
}

extension DocCanvas {
    public var isLab: Bool { colorSpace.isLab }
    public var hasPlanes: Bool { colorSpace.hasPlanes }
}

extension InkProfile {
    /// The numbers of a Lab document. There is no file behind it.
    public static let lab = InkProfile(labNamed: "Lab Color")

    /// A Lab colour as a Lab document keeps it.
    public static func lab(_ c: LabColor) -> RGB { lab.color(Ink(lab: c)) }
}

extension DocumentMode {
    /// Image ▸ Mode ▸ Lab Color.
    public static func toLab(_ doc: inout PhotonDocument, flatten: Bool = false, dither: Bool = true, renderer: DocumentRenderer) throws {
        guard !doc.canvas.isLab else { return }
        try DocumentColorProfile.convert(&doc, to: .lab, dither: dither, flatten: flatten, renderer: renderer)
    }
}

extension BlendMode {
    /// Whether a document with this profile has the mode. Photoshop dims Darken, Lighten, Color Dodge,
    /// Color Burn, Difference, Exclusion, Subtract and Divide in Lab.
    public func available(in space: DocColorSpace) -> Bool {
        guard space.isLab else { return true }
        switch self {
        case .darken, .lighten, .colorDodge, .colorBurn, .difference, .exclusion, .subtract, .divide: return false
        default: return true
        }
    }
}

extension DocumentRenderPass {
    /// This plane is a Lab document's Lightness, a and b.
    var isLab: Bool { plane == .cmy && space.isLab }

    /// What adjustment `a` makes of a Lab document's numbers. Levels, Curves, Invert and Posterize bend
    /// each channel; Brightness/Contrast and Threshold read Lightness; the others work on how the
    /// picture looks in sRGB, and the change they make there is the change to L, a and b, so colours
    /// sRGB lacks stay where they are until something moves them.
    func labAdjusted(_ a: Adjustment, _ acc: CIImage) -> CIImage {
        func kernel(_ name: String, _ args: [Any]) -> CIImage { LabKernels.color(name).apply(extent: canvas, arguments: args) ?? acc }
        /// Lightness alone through `a`; a and b stay, or become 0.
        func lightness(neutral: Bool) -> CIImage { kernel("labTakeL", [adjustedNumbers(a, kernel("labGrey", [acc])), acc, neutral ? 1.0 : 0.0]) }
        /// `f` on the picture's sRGB numbers, inside 0…1.
        func onLook(_ f: (CIImage) -> CIImage) -> CIImage {
            let clipped = kernel("labClip", [DocKernels.encode(decodeLab(acc))])
            return kernel("labMoved", [acc, encode(DocKernels.decode(f(clipped))), encode(DocKernels.decode(clipped))])
        }
        switch a {
        case .levels, .curves, .posterize:
            return adjustedNumbers(a.byLabChannel, acc)
        case .invert:
            return kernel("labInvert", [acc])
        case .brightnessContrast:
            return lightness(neutral: false)
        case .threshold:
            return lightness(neutral: true)
        case .retouch(let rt):
            // the numbers are copied from place to place as they are
            let load = { (id: String) in self.r.planeFill(id, .cmy, self.inks) }
            let out = DocumentRenderer.placeFills(Retouch(strokes: rt.strokes).apply(to: DocKernels.decode(acc).unpremultiplyingAlpha(), load: load), rt.fills, load: load)
            return DocKernels.encode(out.cropped(to: canvas).premultiplyingAlpha())
        case .exposure, .develop:
            return encode(a.apply(to: decodeLab(acc).unpremultiplyingAlpha()).cropped(to: canvas).premultiplyingAlpha())
        case .solidColor, .gradientMap:
            let work = kernel("docWork", [kernel("labClip", [DocKernels.encode(decodeLab(acc))])])
            return encode(DocKernels.decode(kernel("docUnwork", [a.recoloured(\.plain).apply(to: work).cropped(to: canvas)])))
        case .colorLookup(let p):
            return onLook { ColorLookupRender.apply(p, to: $0.unpremultiplyingAlpha(), canvas: doc.canvas, package: r.package).cropped(to: canvas).premultiplyingAlpha() }
        default:
            return onLook { kernel("docUnwork", [a.recoloured(\.plain).apply(to: kernel("docWork", [$0])).cropped(to: canvas)]) }
        }
    }

    /// Lab numbers as light.
    func decodeLab(_ numbers: CIImage) -> CIImage { inks.look(cmy: numbers, k: numbers) }
}

extension Adjustment {
    /// Levels and Curves as a Lab document has them: there is no composite, so what an RGB one's does
    /// is done to Lightness.
    var byLabChannel: Adjustment {
        switch self {
        case .levels(var p):
            if p.rgb != LevelsChannel() { if p.red == LevelsChannel() { p.red = p.rgb }; p.rgb = LevelsChannel() }
            return .levels(p)
        case .curves(var p):
            if p.rgb != Curves.identity { if p.red == Curves.identity { p.red = p.rgb }; p.rgb = Curves.identity }
            return .curves(p)
        default: return self
        }
    }
    /// A Lab document's Levels or Curves for one that has a composite: Lightness is the nearest thing to it.
    var fromLabChannels: Adjustment {
        switch self {
        case .levels(let p): var q = Levels(); q.rgb = p.red; return .levels(q)
        case .curves(let p): var q = Curves(); q.rgb = p.red; return .curves(q)
        default: return self
        }
    }
}

extension BlendMath {
    /// The blend modes on L, a and b (numbers 0…1): the same as `LabKernels`' `labBlendRGB`. Lightness goes
    /// through the mode; for a and b see there.
    static func lab(_ b: (Double, Double, Double), _ s: (Double, Double, Double), _ m: BlendMode) -> (Double, Double, Double) {
        let n = LabColor.neutral
        func u(_ v: Double) -> Double { min(max(v, 0), 1) }
        func each(_ f: (Double, Double) -> Double) -> (Double, Double) { (f(b.1, s.1), f(b.2, s.2)) }
        switch m {
        case .normal, .dissolve: return s
        case .darken, .darkerColor: return s.0 < b.0 ? s : b
        case .lighten, .lighterColor: return s.0 > b.0 ? s : b
        case .luminosity: return (s.0, b.1, b.2)
        case .color: return (b.0, s.1, s.2)
        case .hue, .saturation:
            let (from, to) = m == .hue ? (s, b) : (b, s)
            let h = hypot(from.1 - n, from.2 - n), c = hypot(to.1 - n, to.2 - n)
            guard h > 1e-4 else { return (b.0, n, n) }
            return (b.0, u(n + (from.1 - n) * c / h), u(n + (from.2 - n) * c / h))
        case .overlay, .softLight, .hardLight, .vividLight, .linearLight, .pinLight, .hardMix:
            let ab = each { u(channel($0 + 0.5 - n, $1 + 0.5 - n, m == .hardMix ? .linearLight : m) - 0.5 + n) }
            return (channel(b.0, s.0, m), ab.0, ab.1)
        case .multiply, .linearBurn, .colorBurn:
            let ab = each { u(n + ($0 - n) * u(s.0) + ($1 - n) * u(b.0)) }
            return (channel(b.0, s.0, m), ab.0, ab.1)
        case .screen, .linearDodge, .colorDodge:
            let ab = each { u(n + ($0 - n) * (1 - u(s.0)) + ($1 - n) * (1 - u(b.0))) }
            return (channel(b.0, s.0, m), ab.0, ab.1)
        default:
            let ab = each { u($0 + $1 - n) }
            return (channel(b.0, s.0, m), ab.0, ab.1)
        }
    }
}

enum LabKernels {
    static let source = """
    #include <CoreImage/CoreImage.h>
    using namespace metal;
    constant float labN = 128.0 / 255.0;
    static float labF(float t) { return t > 216.0 / 24389.0 ? pow(t, 1.0 / 3.0) : (24389.0 / 27.0 * t + 16.0) / 116.0; }
    static float labG(float t) { float c = t * t * t; return c > 216.0 / 24389.0 ? c : (116.0 * t - 16.0) * 27.0 / 24389.0; }

    // Lab numbers (premultiplied) as light, and back.
    [[stitchable]] float4 labLook(coreimage::sample_t s) {
        if (s.a <= 0.0) { return float4(0.0); }
        float3 n = s.rgb / s.a;
        float fy = (n.r * 100.0 + 16.0) / 116.0, fx = fy + (n.g * 255.0 - 128.0) / 500.0, fz = fy - (n.b * 255.0 - 128.0) / 200.0;
        float x = labG(fx) * 0.96422, y = labG(fy), z = labG(fz) * 0.82521;
        return float4(float3(3.1338561 * x - 1.6168667 * y - 0.4906146 * z, -0.9787684 * x + 1.9161415 * y + 0.0334540 * z,
                             0.0719453 * x - 0.2289914 * y + 1.4052427 * z) * s.a, s.a);
    }
    [[stitchable]] float4 labNumbers(coreimage::sample_t s, float plane) {
        if (s.a <= 0.0) { return float4(0.0); }
        if (plane > 0.5) { return float4(s.a); }
        float3 c = s.rgb / s.a;
        float fx = labF(dot(c, float3(0.4360747, 0.3850649, 0.1430804)) / 0.96422);
        float fy = labF(dot(c, float3(0.2225045, 0.7168786, 0.0606169)));
        float fz = labF(dot(c, float3(0.0139322, 0.0971045, 0.7141733)) / 0.82521);
        float3 n = float3((116.0 * fy - 16.0) / 100.0, (500.0 * (fx - fy) + 128.0) / 255.0, (200.0 * (fy - fz) + 128.0) / 255.0);
        return float4(clamp(n, 0.0, 1.0) * s.a, s.a);
    }
    [[stitchable]] float4 labGrey(coreimage::sample_t s) { return float4(s.r, s.r, s.r, s.a); }
    [[stitchable]] float4 labTakeL(coreimage::sample_t l, coreimage::sample_t s, float neutral) {
        return float4(l.r, neutral > 0.5 ? float2(labN * s.a) : s.gb, s.a);
    }
    [[stitchable]] float4 labInvert(coreimage::sample_t s) {
        return float4(s.a - s.r, clamp(2.0 * labN * s.a - s.gb, 0.0, s.a), s.a);
    }
    [[stitchable]] float4 labClip(coreimage::sample_t s) { return float4(clamp(s.rgb, 0.0, s.a), s.a); }
    // `s` moved by as much as `after` differs from `before`.
    [[stitchable]] float4 labMoved(coreimage::sample_t s, coreimage::sample_t after, coreimage::sample_t before) {
        return float4(clamp(s.rgb + after.rgb - before.rgb, 0.0, s.a), s.a);
    }
    // The compositor's docToWork and docFromWork.
    [[stitchable]] float4 docWork(coreimage::sample_t s) { return s.a <= 0.0 ? float4(0.0) : float4(pow(max(s.rgb / s.a, 0.0), float3(2.2)), s.a); }
    [[stitchable]] float4 docUnwork(coreimage::sample_t s) { return float4(pow(max(s.rgb, 0.0), float3(1.0 / 2.2)) * s.a, s.a); }

    // A new Lightness; a and b move out from neutral with it by `e` (0: they stay).
    [[stitchable]] float4 labTone(coreimage::sample_t s, coreimage::sample_t l, float e) {
        if (s.a <= 0.0 || e == 0.0) { return float4(l.r, s.gb, s.a); }
        float r = (l.r / s.a + 1e-3) / (s.r / s.a + 1e-3), n = labN * s.a;
        return float4(l.r, clamp(n + (s.gb - n) * pow(max(r, 1e-3), r >= 1.0 ? e : -e), 0.0, s.a), s.a);
    }

    // Only some channels showing: Lightness hidden is a middle grey, a or b hidden is neutral.
    [[stitchable]] float4 labKeep(coreimage::sample_t s, float3 on) { return float4(mix(float3(0.5, labN, labN) * s.a, s.rgb, on), s.a); }
    // Painting with some channels selected (docOnlyChannels); where there was nothing the others are white.
    [[stitchable]] float4 labOnlyChannels(coreimage::sample_t before, coreimage::sample_t after, float3 ch) {
        float3 kept = after.a >= before.a ? before.rgb + (after.a - before.a) * float3(1.0, labN, labN) : before.rgb * (after.a / before.a);
        return float4(mix(kept, after.rgb, ch), after.a);
    }

    static float soft1(float b, float s) { return s <= 0.5 ? b - (1.0 - 2.0 * s) * b * (1.0 - b) : b + (2.0 * s - 1.0) * (sqrt(b) - b); }
    static float hard1(float b, float s) { return s <= 0.5 ? 2.0 * b * s : 1.0 - 2.0 * (1.0 - b) * (1.0 - s); }
    static float dodge1(float b, float s) { return b <= 0.0 ? 0.0 : (s >= 1.0 ? 1.0 : min(1.0, b / (1.0 - s))); }
    static float burn1(float b, float s) { return b >= 1.0 ? 1.0 : (s <= 0.0 ? 0.0 : 1.0 - min(1.0, (1.0 - b) / s)); }
    static float one(float b, float s, int m) {
        b = clamp(b, 0.0, 1.0); s = clamp(s, 0.0, 1.0);
        switch (m) {
            case 1: return b * s;
            case 2: return b + s - b * s;
            case 3: return hard1(s, b);
            case 4: return soft1(b, s);
            case 5: return hard1(b, s);
            case 6: return dodge1(b, s);
            case 7: return burn1(b, s);
            case 10: return abs(b - s);
            case 11: return b + s - 2.0 * b * s;
            case 18: return max(b + s - 1.0, 0.0);
            case 20: return min(b + s, 1.0);
            case 21: return s <= 0.5 ? burn1(b, 2.0 * s) : dodge1(b, 2.0 * s - 1.0);
            case 22: return clamp(b + 2.0 * s - 1.0, 0.0, 1.0);
            case 23: return s <= 0.5 ? min(b, 2.0 * s) : max(b, 2.0 * s - 1.0);
            case 24: return b + s >= 1.0 ? 1.0 : 0.0;
            case 25: return max(b - s, 0.0);
            case 26: return s <= 0.0 ? (b <= 0.0 ? 0.0 : 1.0) : min(1.0, b / s);
        }
        return s;
    }
    // Lightness goes through the mode. a and b: the modes around a middle grey bend them around
    // neutral; darkening and lightening ones add them, fading as the other colour nears black or white,
    // so Multiply with black is black and with white changes nothing; Hue, Saturation, Color and
    // Luminosity take their part of L, a and b. The mode numbers are BlendMode.index.
    static float3 labBlendRGB(float3 b, float3 s, int m) {
        const float shift = 0.5 - labN;
        float L = one(b.r, s.r, m);
        float2 bc = b.gb - labN, sc = s.gb - labN;
        switch (m) {
            case 0: case 16: return s;
            case 8: case 17: return s.r < b.r ? s : b;
            case 9: case 19: return s.r > b.r ? s : b;
            case 15: return float3(s.r, b.gb);
            case 14: return float3(b.r, s.gb);
            case 12: case 13: {
                float2 from = m == 12 ? sc : bc;
                float h = length(from), c = length(m == 12 ? bc : sc);
                if (h <= 1e-4) { return float3(b.r, labN, labN); }
                return float3(b.r, clamp(labN + from * c / h, 0.0, 1.0));
            }
            case 3: case 4: case 5: case 21: case 22: case 23: case 24: {
                int k = m == 24 ? 22 : m;            // Hard Mix is all or nothing in Lightness only: its a and b would tint greys
                return float3(L, clamp(one(b.g + shift, s.g + shift, k) - shift, 0.0, 1.0), clamp(one(b.b + shift, s.b + shift, k) - shift, 0.0, 1.0));
            }
            case 1: case 18: case 7: return float3(L, clamp(labN + bc * clamp(s.r, 0.0, 1.0) + sc * clamp(b.r, 0.0, 1.0), 0.0, 1.0));
            case 2: case 20: case 6: return float3(L, clamp(labN + bc * (1.0 - clamp(s.r, 0.0, 1.0)) + sc * (1.0 - clamp(b.r, 0.0, 1.0)), 0.0, 1.0));
        }
        return float3(L, clamp(labN + bc + sc, 0.0, 1.0));
    }

    // docBlend on Lab numbers. Fill below 1 (the modes that take it inside their formula) goes from
    // what is below towards the blended colour.
    [[stitchable]] float4 labBlend(coreimage::sample_t dst, coreimage::sample_t src, coreimage::sample_t mask, float opacity, float mode, float fill) {
        float as = src.a * clamp(mask.r * opacity, 0.0, 1.0);
        if (as <= 0.0) { return dst; }
        float ab = dst.a, af = as * fill;
        float3 Cs = src.rgb / max(src.a, 1e-6), Cb = ab > 0.0 ? dst.rgb / ab : float3(0.0);
        float3 B = mix(Cb, labBlendRGB(Cb, Cs, int(mode + 0.5)), fill);
        return float4(af * (1.0 - ab) * Cs + ab * (1.0 - as) * Cb + as * ab * B, af * (1.0 - ab) + ab);
    }
    [[stitchable]] float4 labAdjustMix(coreimage::sample_t below, coreimage::sample_t adj, coreimage::sample_t mask, float opacity, float mode) {
        float a = below.a;
        if (a <= 0.0) { return below; }
        float3 Cb = below.rgb / a, Cs = adj.rgb / max(adj.a, 1e-6);
        return float4(mix(Cb, labBlendRGB(Cb, Cs, int(mode + 0.5)), clamp(mask.r * opacity, 0.0, 1.0)) * a, a);
    }
    """
    nonisolated(unsafe) private static var compiled: [String: CIColorKernel] = [:]
    private static let lock = NSLock()
    static func color(_ name: String) -> CIColorKernel {
        lock.lock(); defer { lock.unlock() }
        if let k = compiled[name] { return k }
        guard let k = (try? CIKernel.kernels(withMetalString: "// photon lab kernel: \(name)\n" + source))?.first(where: { $0.name == name }) as? CIColorKernel else {
            fatalError("Lab kernel \(name) failed to compile")
        }
        compiled[name] = k
        return k
    }
}
