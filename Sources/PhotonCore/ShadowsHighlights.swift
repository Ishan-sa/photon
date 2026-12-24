import CoreImage
import Foundation

// Image ▸ Adjustments ▸ Shadows/Highlights: brightens dark areas and darkens bright ones by what
// surrounds each pixel, not by the pixel alone, so detail inside the shadows keeps its contrast.
//
// Every pixel's surroundings are its tone smoothed over Radius with a guided filter (He et al.),
// which stops at edges: a dark roof against a bright sky is judged by the roof on one side and the
// sky on the other, so no light rim appears along it (a plain blur there is what makes halos).
// Tone sets how far up from black (down from white) the change reaches, Amount how strong it is.
// It's a smart filter kind (SmartFilterModel.swift), so on a smart object it stays editable.
//
// Adobe doesn't publish its formula. The strength curve, what Color does to saturation and how
// the clips anchor the ends are Photon's; the controls, ranges and defaults are Photoshop's.

public enum ShadowsHighlights {
    /// Photoshop's fields, in its dialog's order. The first and fourth are all it shows before
    /// Show More Options.
    static let params: [SmartFilterParam] = {
        typealias P = SmartFilterParam
        return [P("shadows", "Shadows Amount", 0, 100, 35, unit: "%", section: "Shadows"),
                P("shadowtone", "Shadows Tone", 0, 100, 50, unit: "%", section: "Shadows"),
                P("shadowradius", "Shadows Radius", 0, 2500, 30, unit: "px", px: true, section: "Shadows"),
                P("highlights", "Highlights Amount", 0, 100, 0, unit: "%", section: "Highlights"),
                P("highlighttone", "Highlights Tone", 0, 100, 50, unit: "%", section: "Highlights"),
                P("highlightradius", "Highlights Radius", 0, 2500, 30, unit: "px", px: true, section: "Highlights"),
                P("color", "Color", -100, 100, 20, section: "Adjustments"),
                P("midtone", "Midtone", -100, 100, 0, section: "Adjustments"),
                P("blackclip", "Black Clip", 0, 50, 0.01, unit: "%", decimals: 2, section: "Adjustments"),
                P("whiteclip", "White Clip", 0, 50, 0.01, unit: "%", decimals: 2, section: "Adjustments")]
    }()

    /// The two settings the short dialog shows.
    public static let basicKeys = ["shadows", "highlights"]

    static let source = """
    #include <CoreImage/CoreImage.h>
    using namespace metal;

    static float3 unpre(float4 c) { return c.a > 0.0 ? c.rgb / c.a : float3(0.0); }
    static float tone(float3 c) { return clamp(dot(c, float3(0.2126, 0.7152, 0.0722)), 0.0, 1.0); }

    // Guided filter, self-guided on tone and weighted by alpha: means first…
    [[stitchable]] float4 shStats(coreimage::sample_t s) {
        float y = tone(unpre(s));
        return float4(y * s.a, y * y * s.a, s.a, 1.0);
    }
    // …then the local line (tone × A + B) around each pixel.
    [[stitchable]] float4 shLine(coreimage::sample_t m, float eps) {
        float w = max(m.b, 1e-4);
        float mean = m.r / w, var = max(m.g / w - mean * mean, 0.0);
        float A = var / (var + eps);
        return float4(A * m.b, mean * (1.0 - A) * m.b, m.b, 1.0);
    }

    static float around(float y, float4 l) { float w = max(l.b, 1e-4); return clamp((y * l.r + l.g) / w, 0.0, 1.0); }

    // How much brighter a tone `b` gets: a power curve towards white, eased near black so noise
    // isn't blown up without end. Black stays black.
    static float lift(float b, float k) {
        const float toe = 0.02;
        float x = (b + toe) / (1.0 + toe);
        return pow(x, 1.0 / (1.0 + 1.5 * k) - 1.0);
    }

    // sh, hi = (amount, tone width); adj = (colour, midtone); ends = (black, white, their targets)
    [[stitchable]] float4 shApply(coreimage::sample_t s, coreimage::sample_t ls, coreimage::sample_t lh,
                                  float2 sh, float2 hi, float2 adj, float4 ends) {
        if (s.a <= 0.0) { return s; }
        float3 c = unpre(s);
        float y = tone(c);
        float bs = around(y, ls), bh = around(y, lh);
        float ks = sh.x * (1.0 - smoothstep(0.0, max(sh.y, 0.02), bs));
        float kh = hi.x * (1.0 - smoothstep(0.0, max(hi.y, 0.02), 1.0 - bh));
        float t = y * lift(bs, ks);
        t = 1.0 - (1.0 - min(t, 1.0)) * lift(1.0 - bh, kh);
        t = clamp(t, 0.0, 1.0);
        t += adj.y * 0.45 * (t - 0.5) * 4.0 * t * (1.0 - t);
        // Colour: at its default (+20) saturation is kept as the tone moves; more adds, less takes away
        float r = (t + 1e-3) / (y + 1e-3);
        float e = r >= 1.0 ? 0.8 + adj.x : 1.2 - adj.x;
        float3 o = t + (c - y) * pow(r, e);
        o = ends.z + (o - ends.x) * (ends.w - ends.z) / max(ends.y - ends.x, 1e-3);
        // never further out of range than it came in (wide-gamut colours keep what they had)
        o = clamp(o, min(c, 0.0), max(c, 1.0));
        return float4(o * s.a, s.a);
    }
    """

    nonisolated(unsafe) private static var compiled: [String: CIKernel] = [:]
    private static let lock = NSLock()

    static func kernel(_ name: String) -> CIColorKernel {
        lock.lock(); defer { lock.unlock() }
        if let k = compiled[name] { return k as! CIColorKernel }
        do {
            let ks = try CIKernel.kernels(withMetalString: "// photon shadows highlights kernel: \(name)\n" + source)
            guard let k = ks.first(where: { $0.name == name }) as? CIColorKernel else { fatalError("No kernel named \(name)") }
            compiled[name] = k
            return k
        } catch { fatalError("Shadows/Highlights kernels failed to compile: \(error)") }
    }

    /// The local line maps (A, B, weight) for a radius of `r` px: worked out on a copy reduced so
    /// the radius is about 12 px there, which is what they need (they are smooth) and keeps a
    /// 2500 px radius quick.
    static func surroundings(_ img: CIImage, radius r: CGFloat, extent: CGRect) -> CIImage {
        let stats = kernel("shStats").apply(extent: extent, arguments: [img]) ?? img
        let k = max(1, (r / 12).rounded(.down)), rr = max(r / k, 0.5)
        func box(_ i: CIImage, _ r: CGFloat, _ e: CGRect) -> CIImage {
            r < 0.5 ? i : i.cropped(to: e).clampedToExtent().applyingFilter("CIBoxBlur", parameters: [kCIInputRadiusKey: r * 2 + 1]).cropped(to: e)
        }
        var small = stats, ext = extent
        if k > 1 {
            ext = CGRect(x: 0, y: 0, width: max(1, (extent.width / k).rounded(.up)), height: max(1, (extent.height / k).rounded(.up)))
            small = box(stats, k / 2, extent).clampedToExtent()
                .transformed(by: CGAffineTransform(translationX: -extent.minX, y: -extent.minY).concatenating(CGAffineTransform(scaleX: 1 / k, y: 1 / k)))
                .cropped(to: ext)
        }
        let lines = kernel("shLine").apply(extent: ext, arguments: [box(small, rr, ext), 0.0012]) ?? small
        let out = box(lines, rr, ext)
        guard k > 1 else { return out }
        return out.clampedToExtent()
            .transformed(by: CGAffineTransform(scaleX: k, y: k).concatenating(CGAffineTransform(translationX: extent.minX, y: extent.minY)))
            .cropped(to: extent)
    }

    /// Where the result's darkest and brightest tones sit and where they go (Black / White Clip).
    struct Ends: Equatable {
        var black = 0.0, white = 1.0, blackTo = 0.0, whiteTo = 1.0
        var vector: CIVector { CIVector(x: black, y: white, z: blackTo, w: whiteTo) }
    }

    static func adjusted(_ f: SmartFilter, _ img: CIImage, scale s: CGFloat, extent: CGRect, ends: Ends) -> CIImage {
        let rs = CGFloat(f.value("shadowradius")) * s, rh = CGFloat(f.value("highlightradius")) * s
        let ls = surroundings(img, radius: rs, extent: extent)
        let lh = rh == rs ? ls : surroundings(img, radius: rh, extent: extent)
        func p(_ a: String, _ b: String) -> CIVector { CIVector(x: f.value(a) / 100, y: f.value(b) / 100) }
        return kernel("shApply").apply(extent: extent, arguments: [img, ls, lh, p("shadows", "shadowtone"), p("highlights", "highlighttone"),
                                                                   p("color", "midtone"), ends.vector]) ?? img
    }

    /// Changes nothing: both Amounts and Midtone at 0 and the clips at their defaults.
    static func isIdentity(_ f: SmartFilter) -> Bool {
        f.value("shadows") == 0 && f.value("highlights") == 0 && f.value("midtone") == 0
            && f.value("blackclip") <= 0.01 && f.value("whiteclip") <= 0.01
    }

    /// The filter, on a layer's placed content (encoded premultiplied).
    static func apply(_ f: SmartFilter, _ img: CIImage, _ ctx: SmartFilterContext) -> CIImage {
        guard !isIdentity(f) else { return img }
        if ctx.lab {                                    // Lightness is the tone; Color, from its default, is what a and b do
            var own = ctx
            own.lab = false
            let grey = LabKernels.color("labGrey").apply(extent: ctx.extent, arguments: [img]) ?? img
            return LabKernels.color("labTone").apply(extent: ctx.extent, arguments: [img, apply(f, grey, own), f.value("color") / 100 - 0.2]) ?? img
        }
        return adjusted(f, img, scale: ctx.scale, extent: ctx.extent, ends: ends(f, img, ctx))
    }

    /// Black Clip and White Clip: the share of the result's pixels that goes to pure black and
    /// white. At the default 0.01 % a picture that reaches black or white still does (lifting the
    /// shadows mustn't grey the blacks), and one that doesn't is left alone: holding its darkest
    /// tone would undo the change and darken everything above it. From 0.1 % on the ends go all
    /// the way. Measured on a small copy, so a preview and the export agree.
    static func ends(_ f: SmartFilter, _ img: CIImage, _ ctx: SmartFilterContext) -> Ends {
        let b = ctx.bounds.intersection(ctx.extent)
        let k = min(1, 384 / max(b.width, b.height, 1))
        let ext = CGRect(x: 0, y: 0, width: max(1, (b.width * k).rounded(.down)), height: max(1, (b.height * k).rounded(.down)))
        var small = img.cropped(to: b)
        if k < 1 { small = small.clampedToExtent().applyingFilter("CIBoxBlur", parameters: [kCIInputRadiusKey: 1 / k]) }
        small = small.transformed(by: CGAffineTransform(translationX: -b.minX, y: -b.minY).concatenating(CGAffineTransform(scaleX: k, y: k))).cropped(to: ext)
        let out = adjusted(f, small, scale: ctx.scale * k, extent: ext, ends: Ends())
        guard let before = Tones(small, ext), let after = Tones(out, ext) else { return Ends() }
        let pb = f.value("blackclip") / 100, pw = f.value("whiteclip") / 100
        func share(_ p: Double) -> Double { let t = min(max((p - 0.0001) / 0.0009, 0), 1); return t * t * (3 - 2 * t) }
        var e = Ends()
        e.black = after.level(pb); e.white = after.level(1 - pw)
        func smooth(_ x: Double) -> Double { let t = min(max(x, 0), 1); return t * t * (3 - 2 * t) }
        let low = before.level(min(pb, 0.0001)), high = before.level(1 - min(pw, 0.0001))
        let bottom = min(low, e.black) + (e.black - min(low, e.black)) * smooth(low / 0.08)
        let top = max(high, e.white) + (e.white - max(high, e.white)) * smooth((1 - high) / 0.08)
        e.blackTo = bottom * (1 - share(pb))
        e.whiteTo = top + (1 - top) * share(pw)
        if e.white - e.black < 0.02 { return Ends() }                  // a flat picture has no ends to anchor
        return e
    }

    /// The channel values of a small picture, sorted into bins.
    struct Tones {
        private var bins = [Int](repeating: 0, count: 4096)
        private var total = 0
        init?(_ img: CIImage, _ ext: CGRect) {
            let w = Int(ext.width), h = Int(ext.height)
            var px = [Float](repeating: 0, count: w * h * 4)
            DocumentRenderer.context.render(img, toBitmap: &px, rowBytes: w * 16, bounds: ext, format: .RGBAf, colorSpace: nil)
            for i in 0..<(w * h) where px[i * 4 + 3] > 0.5 {
                for c in 0..<3 { bins[Int(min(max(px[i * 4 + c] / px[i * 4 + 3], 0), 1) * 4095)] += 1; total += 1 }
            }
            guard total > 0 else { return nil }
        }
        /// The value `share` (0…1) of the pixels are at or below.
        func level(_ share: Double) -> Double {
            let want = share * Double(total)
            var n = 0
            for (i, b) in bins.enumerated() { n += b; if Double(n) > want { return Double(i) / 4095 } }
            return 1
        }
    }
}
