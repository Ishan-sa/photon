import CoreImage
import Foundation

/// What layers and adjustments do in a 32 Bits/Channel document. Its numbers are light itself (1 is white, brighter is more),
/// so nothing here stops at white. Premultiplied in and out, as `DocKernels`.
enum FloatKernels {
    static let source = """
    #include <CoreImage/CoreImage.h>
    using namespace metal;

    static float lum3(float3 c) { return dot(c, float3(0.3, 0.59, 0.11)); }
    static float sat3(float3 c) { return max(c.r, max(c.g, c.b)) - min(c.r, min(c.g, c.b)); }
    // Only black is an end: a colour that goes under it is pulled towards its own grey.
    static float3 setLum(float3 c, float l) {
        c += l - lum3(c);
        float n = min(c.r, min(c.g, c.b));
        if (n < 0.0 && l > 0.0) { c = l + (c - l) * l / max(l - n, 1e-6); }
        return c;
    }
    static float3 setSat(float3 c, float s) {
        float mx = max(c.r, max(c.g, c.b)), mn = min(c.r, min(c.g, c.b));
        return mx <= mn ? float3(0.0) : (c - mn) * s / (mx - mn);
    }

    // The modes a 32-bit document has (BlendMode.inFloat); any other paints as Normal. `f` is Fill, inside the formula for Add and Difference.
    static float3 blend(float3 b, float3 s, int m, float f) {
        switch (m) {
            case 1: return b * s;
            case 8: return min(b, s);
            case 9: return max(b, s);
            case 10: return abs(b - f * s);
            case 12: return setLum(setSat(s, sat3(b)), lum3(b));
            case 13: return setLum(setSat(b, sat3(s)), lum3(b));
            case 14: return setLum(s, lum3(b));
            case 15: return setLum(b, lum3(s));
            case 17: return (s.r + s.g + s.b) < (b.r + b.g + b.b) ? s : b;
            case 19: return (s.r + s.g + s.b) > (b.r + b.g + b.b) ? s : b;
            case 20: return b + f * s;
            case 25: return max(b - s, 0.0);
            case 26: return select(b / max(s, 1e-6), float3(0.0), b <= 0.0);
        }
        return s;
    }

    [[stitchable]] float4 floatBlend(coreimage::sample_t dst, coreimage::sample_t src, coreimage::sample_t mask, float opacity, float mode, float fill) {
        float as = src.a * clamp(mask.r * opacity, 0.0, 1.0);
        if (as <= 0.0) { return dst; }
        float ab = dst.a, f = clamp(fill, 0.0, 1.0);
        float3 Cs = src.rgb / max(src.a, 1e-6), Cb = ab > 0.0 ? dst.rgb / ab : float3(0.0);
        float3 B = blend(Cb, Cs, int(mode + 0.5), f);
        float af = as * f;
        return float4(af * (1.0 - ab) * Cs + ab * (1.0 - as) * Cb + as * ab * B, af * (1.0 - ab) + ab);
    }

    [[stitchable]] float4 floatAdjustMix(coreimage::sample_t below, coreimage::sample_t adj, coreimage::sample_t mask, float opacity, float mode) {
        float a = below.a;
        if (a <= 0.0) { return below; }
        float3 Cb = below.rgb / a, Cs = adj.rgb / max(adj.a, 1e-6);
        return float4(mix(Cb, blend(Cb, Cs, int(mode + 0.5), 1.0), clamp(mask.r * opacity, 0.0, 1.0)) * a, a);
    }

    // Levels, unclipped at the top: straight on past the white slider. x: black in, y: 1 / (white − black), z: 1 / gamma.
    static float level1(float v, float3 i, float2 o) {
        float t = max((v - i.x) * i.y, 0.0);
        t = t <= 1.0 ? pow(t, i.z) : 1.0 + (t - 1.0) * i.z;                 // (the curve's own slope at white)
        return o.x + t * (o.y - o.x);
    }
    [[stitchable]] float4 floatLevels(coreimage::sample_t s, float3 rI, float2 rO, float3 gI, float2 gO, float3 bI, float2 bO, float3 mI, float2 mO) {
        if (s.a <= 0.0) { return s; }
        float3 c = s.rgb / s.a;
        c = float3(level1(c.r, rI, rO), level1(c.g, gI, gO), level1(c.b, bI, bO));
        return float4(float3(level1(c.r, mI, mO), level1(c.g, mI, mO), level1(c.b, mI, mO)) * s.a, s.a);
    }

    [[stitchable]] float4 floatMixer(coreimage::sample_t s, float4 r, float4 g, float4 b) {
        if (s.a <= 0.0) { return s; }
        float3 p = s.rgb / s.a;
        return float4(max(float3(dot(r.rgb, p) + r.a, dot(g.rgb, p) + g.a, dot(b.rgb, p) + b.a), 0.0) * s.a, s.a);
    }

    [[stitchable]] float4 floatFilter(coreimage::sample_t s, float3 color, float density, float preserve) {
        if (s.a <= 0.0) { return s; }
        float3 p = s.rgb / s.a, q = p * mix(float3(1.0), color, density);
        const float3 LUM = float3(0.2126, 0.7152, 0.0722);
        float Lq = dot(q, LUM);
        if (preserve > 0.5 && Lq > 1e-6) { q *= dot(p, LUM) / Lq; }
        return float4(q * s.a, s.a);
    }

    // A pixel brighter than white, brought down to it for an adjustment that needs 0…1 and back up after.
    [[stitchable]] float4 floatDown(coreimage::sample_t s) {
        if (s.a <= 0.0) { return s; }
        float3 c = max(s.rgb / s.a, 0.0);
        return float4(c / max(1.0, max(c.r, max(c.g, c.b))) * s.a, s.a);
    }
    [[stitchable]] float4 floatUp(coreimage::sample_t s, coreimage::sample_t from) {
        if (from.a <= 0.0) { return s; }
        float3 c = max(from.rgb / from.a, 0.0);
        return float4(s.rgb * max(1.0, max(c.r, max(c.g, c.b))), s.a);
    }
    """

    nonisolated(unsafe) private static var compiled: [String: CIColorKernel] = [:]
    private static let lock = NSLock()

    static func color(_ name: String) -> CIColorKernel {
        lock.lock(); defer { lock.unlock() }
        if let k = compiled[name] { return k }
        do {
            let ks = try CIKernel.kernels(withMetalString: "// photon float kernel: \(name)\n" + source)
            guard let k = ks.first(where: { $0.name == name }) as? CIColorKernel else { fatalError("No kernel named \(name)") }
            compiled[name] = k
            return k
        } catch {
            fatalError("Float kernels failed to compile: \(error)")
        }
    }

    // MARK: Adjustments

    /// `a` on a 32-bit document's numbers (premultiplied). nil for one these documents don't have (`Adjustment.inFloat`).
    static func adjusted(_ a: Adjustment, _ i: CIImage) -> CIImage? {
        let ext = i.extent
        func run(_ name: String, _ args: [Any]) -> CIImage { color(name).apply(extent: ext, arguments: args) ?? i }
        switch a {
        case .levels(let p):
            func ends(_ c: LevelsChannel) -> [Any] {
                let lo = c.inBlack / 255, hi = max(c.inWhite / 255, lo + 1e-3)
                return [CIVector(x: lo, y: 1 / (hi - lo), z: 1 / max(c.gamma, 0.01)), CIVector(x: c.outBlack / 255, y: c.outWhite / 255)]
            }
            return run("floatLevels", [i] + ends(p.red) + ends(p.green) + ends(p.blue) + ends(p.rgb))
        case .channelMixer(let p):
            func row(_ v: [Double]) -> CIVector { let a = v + [0, 0, 0, 0]; return CIVector(x: a[0] / 100, y: a[1] / 100, z: a[2] / 100, w: a[3] / 100) }
            let r = row(p.red)
            return run("floatMixer", [i, r, p.monochrome ? r : row(p.green), p.monochrome ? r : row(p.blue)])
        case .photoFilter(let p):
            return run("floatFilter", [i, CIVector(x: p.color.r, y: p.color.g, z: p.color.b), p.density / 100, p.preserveLuminosity ? 1.0 : 0.0])
        case .hueSaturation:
            let down = run("floatDown", [i])
            let work = DocKernels.color("docToWork").apply(extent: ext, arguments: [down]) ?? down
            let out = DocKernels.color("docFromWork").apply(extent: ext, arguments: [a.apply(to: work).cropped(to: ext)]) ?? down
            return run("floatUp", [out, i])
        default:
            return nil
        }
    }
}

extension BlendMode {
    /// The blending modes a 32 Bits/Channel document has, in the menu's order.
    public static let inFloat: Set<BlendMode> = [.normal, .dissolve, .darken, .multiply, .darkerColor, .lighten, .linearDodge, .lighterColor, .difference,
                                                 .subtract, .divide, .hue, .saturation, .color, .luminosity]
    public func available(in canvas: DocCanvas) -> Bool { available(in: canvas.colorSpace) && (!canvas.isFloat || Self.inFloat.contains(self)) }
}

extension Adjustment {
    /// The adjustments a 32 Bits/Channel document has: Levels, Exposure, Hue/Saturation, Channel Mixer, Photo Filter.
    public var inFloat: Bool { kind.inFloat }
}

extension Adjustment.Kind {
    public var inFloat: Bool { [.levels, .exposure, .hueSaturation, .channelMixer, .photoFilter].contains(self) }
}

extension SmartFilterKind {
    /// The filters a 32 Bits/Channel document has.
    public var inFloat: Bool { Self.floats.contains(self) }
    private static let floats: Set<SmartFilterKind> = [.average, .boxBlur, .gaussianBlur, .motionBlur, .radialBlur, .surfaceBlur, .addNoise, .clouds, .differenceClouds,
                                                       .lensFlare, .smartSharpen, .unsharpMask, .emboss, .highPass, .maximum, .minimum, .offset]
    public func available(in canvas: DocCanvas) -> Bool { available(in: canvas.colorSpace) && (!canvas.isFloat || inFloat) }
}

/// What Compose's menus have for a 32 Bits/Channel document: the rest is dimmed.
enum FloatCommands {
    private static let without: Set<String> = [
        "image.bitmap", "image.duotone", "image.indexed", "image.cmykColor", "image.labColor", "image.multichannel", "image.colorTable",
        "image.curves", "image.colorBalance", "image.blackWhite", "image.colorLookup", "image.invert", "image.shadowsHighlights", "image.desaturate",
        "image.matchColor", "image.replaceColor", "image.equalize", "image.autoTone", "image.autoContrast", "image.autoColor", "image.applyImage", "image.calculations",
        "edit.contentAwareScale", "edit.puppetWarp", "edit.perspectiveWarp", "edit.skyReplacement", "edit.generativeFill", "edit.generateImage", "selection.contentAwareFill",
        "filter.neuralFilters", "filter.adaptiveWideAngle", "filter.cameraRaw", "filter.lensCorrection", "filter.liquify", "filter.vanishingPoint", "filter.plugIns",
    ]
    static func allows(_ id: String) -> Bool {
        if without.contains(id) || id.hasPrefix("blurGallery.") { return false }
        let parts = id.split(separator: ".", maxSplits: 1).map(String.init)
        guard parts.count == 2 else { return true }
        if parts[0] == "adjustmentLayer" || parts[0] == "image", let k = Adjustment.Kind(rawValue: parts[1]) { return k.inFloat }
        if parts[0] == "filter", let k = SmartFilterKind(rawValue: parts[1]) { return k.inFloat }
        return true
    }
}

/// A command the document's mode doesn't have, in words: a 32-bit document's depth is why before its colours are.
public enum ModeLimit {
    public static func adjustment(_ k: Adjustment.Kind, _ c: DocCanvas) -> Error { c.isFloat && !k.inFloat ? FloatDocumentError.adjustment(k.label) : NeedsColor(k.label, in: c.colorSpace) }
    public static func blend(_ m: BlendMode, _ c: DocCanvas) -> Error { c.isFloat && !BlendMode.inFloat.contains(m) ? FloatDocumentError.blend(m.label) : NeedsColor(m.label, in: c.colorSpace) }
    public static func filter(_ k: SmartFilterKind, _ c: DocCanvas) -> Error { c.isFloat && !k.inFloat ? FloatDocumentError.filter(k.label) : NeedsColor(k.label, in: c.colorSpace) }
}
