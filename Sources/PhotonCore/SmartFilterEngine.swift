import CoreGraphics
import CoreImage
import Foundation

// The smart filters themselves: each takes a layer's placed content (encoded premultiplied, the
// compositor's numbers, canvas extent at the render scale) and returns the filtered content over
// the same extent. Sizes in the settings are px at 100% and are multiplied by the render scale,
// so a preview at 25% looks like the export scaled down.
//
// Built from Core Image filters where one matches Photoshop's, and small Metal kernels for the
// rest (Unsharp Mask's threshold, High Pass, Surface Blur, Median, Add Noise, Emboss, Find Edges,
// Offset, spin blur, Ripple, Wave).

/// Where a filter runs: the render scale, the canvas extent (CI, y up) and the layer's bounds in
/// the same space (distortions and Radial Blur centre on it).
struct SmartFilterContext {
    var scale: CGFloat
    var extent: CGRect
    var bounds: CGRect
    /// The layer's bounds, not clipped to the canvas (Liquify's mesh spans them).
    var layerFrame: CGRect? = nil
    /// A picture in the document's assets, its numbers as they are (Displace's map).
    var picture: ((String) -> CIImage?)? = nil
    /// What a plug-in's filter made last, for one that can't run (Plugins/PlugInResults.swift).
    var lastResult: ((SmartFilter) -> CIImage?)? = nil
    /// What Neural Filters made of the layer (Neural/NeuralOutput.swift).
    var neural: ((SmartFilter) -> CIImage?)? = nil
    /// The numbers are a Lab document's (LabDocument.swift).
    var lab = false
    /// The numbers are a 32-bit document's: light, which doesn't end at white.
    var light = false
}

enum SmartFilterKernels {
    static let source = """
    #include <CoreImage/CoreImage.h>
    using namespace metal;

    static float3 unpre(float4 c) { return c.a > 0.0 ? c.rgb / c.a : float3(0.0); }
    static float luma(float3 c) { return dot(c, float3(0.3, 0.59, 0.11)); }

    // Unsharp Mask: original + amount × (original − blurred) where the difference passes the
    // threshold (levels / 255).
    [[stitchable]] float4 sfUnsharp(coreimage::sample_t o, coreimage::sample_t b, float amount, float threshold) {
        float3 uo = unpre(o), ub = unpre(b);
        float3 d = uo - ub;
        float m = max(abs(d.r), max(abs(d.g), abs(d.b)));
        if (m * 255.0 < threshold) { return o; }
        float3 c = clamp(uo + amount * d, 0.0, TOP);
        return float4(c * o.a, o.a);
    }

    // Keeps a sharpened value within the neighbourhood's range plus `slack` of it (no halos).
    [[stitchable]] float4 sfLimit(coreimage::sample_t v, coreimage::sample_t lo, coreimage::sample_t hi, float slack) {
        float4 r = hi - lo;
        return clamp(v, lo - r * slack, hi + r * slack);
    }

    // High Pass: the detail around mid grey.
    [[stitchable]] float4 sfHighPass(coreimage::sample_t o, coreimage::sample_t b) {
        float3 c = clamp(unpre(o) - unpre(b) + 0.5, 0.0, TOP);
        return float4(c * o.a, o.a);
    }

    // Add Noise: uniform (n1) or roughly gaussian (n1 + n2 + n3), per channel or monochromatic.
    [[stitchable]] float4 sfNoise(coreimage::sample_t s, coreimage::sample_t n1, coreimage::sample_t n2, coreimage::sample_t n3,
                                  float amount, float mono, float gauss) {
        float3 v = gauss > 0.5 ? (n1.rgb + n2.rgb + n3.rgb - 1.5) * 1.6 : (n1.rgb - 0.5) * 2.0;
        if (mono > 0.5) { v = float3(v.r); }
        float3 c = clamp(s.rgb + v * amount * s.a, 0.0, s.a * TOP);
        return float4(c, s.a);
    }

    // Median over a disc of radius r (sampled every `step` px), per channel, by bisection.
    [[stitchable]] float4 sfMedian(coreimage::sampler src, float r, float step, coreimage::destination dest) {
        float2 p = dest.coord();
        int k = int(r / step + 0.5);
        float4 vals[121];
        int n = 0;
        float4 lo = float4(1e9), hi = float4(-1e9);
        float lim = (r / step) * (r / step) + r / step;
        for (int j = -k; j <= k; j++) {
            for (int i = -k; i <= k; i++) {
                if (float(i * i + j * j) > lim || n >= 121) { continue; }
                float4 v = src.sample(src.transform(p + float2(float(i), float(j)) * step));
                vals[n] = v; n++;
                lo = min(lo, v); hi = max(hi, v);
            }
        }
        float half_n = float(n) * 0.5;
        for (int it = 0; it < 12; it++) {
            float4 mid = (lo + hi) * 0.5;
            float4 cnt = float4(0.0);
            for (int q = 0; q < n; q++) { cnt += select(float4(0.0), float4(1.0), vals[q] <= mid); }
            bool4 le = cnt >= half_n;
            hi = select(hi, mid, le);
            lo = select(mid, lo, le);
        }
        return (lo + hi) * 0.5;
    }

    // Dust & Scratches: the median where it differs from the original by more than the threshold.
    [[stitchable]] float4 sfThresholdMix(coreimage::sample_t o, coreimage::sample_t m, float threshold) {
        float4 d = abs(o - m);
        float x = max(d.r, max(d.g, max(d.b, d.a)));
        return x * 255.0 > threshold ? m : o;
    }

    // Surface Blur: averages neighbours whose value is within the threshold (Photoshop's weight
    // 1 − |Δ| / 2.5t), so edges stay.
    [[stitchable]] float4 sfSurface(coreimage::sampler src, float r, float step, float t, coreimage::destination dest) {
        float2 p = dest.coord();
        float4 c0 = src.sample(src.transform(p));
        int k = int(r / step + 0.5);
        float lim = (r / step) * (r / step) + r / step;
        float4 acc = float4(0.0), ws = float4(0.0);
        for (int j = -k; j <= k; j++) {
            for (int i = -k; i <= k; i++) {
                if (float(i * i + j * j) > lim) { continue; }
                float4 v = src.sample(src.transform(p + float2(float(i), float(j)) * step));
                float4 w = max(float4(0.0), 1.0 - abs(v - c0) / (2.5 * t));
                acc += v * w; ws += w;
            }
        }
        return acc / max(ws, float4(1e-5));
    }

    // Radial Blur, Spin: `n` samples along an arc of `ang` radians around `c`.
    [[stitchable]] float4 sfSpin(coreimage::sampler src, float2 c, float ang, float n, coreimage::destination dest) {
        float2 p = dest.coord() - c;
        int N = max(int(n), 2);
        float4 acc = float4(0.0);
        for (int i = 0; i < N; i++) {
            float a = ang * (float(i) / float(N - 1) - 0.5);
            float cs = cos(a), sn = sin(a);
            acc += src.sample(src.transform(float2(p.x * cs - p.y * sn, p.x * sn + p.y * cs) + c));
        }
        return acc / float(N);
    }

    // Emboss: grey, lit from `d` (towards the light, px), amount × the difference across it.
    [[stitchable]] float4 sfEmboss(coreimage::sampler src, float2 d, float amount, coreimage::destination dest) {
        float2 p = dest.coord();
        float4 c = src.sample(src.transform(p));
        float3 lit = unpre(src.sample(src.transform(p - d)));
        float3 away = unpre(src.sample(src.transform(p + d)));
        float3 g = clamp(0.5 + (lit - away) * amount, 0.0, TOP);
        return float4(g * c.a, c.a);
    }

    // Find Edges: dark lines on white where the colour changes (Sobel, per channel).
    [[stitchable]] float4 sfEdges(coreimage::sampler src, coreimage::destination dest) {
        float2 p = dest.coord();
        float3 s[9];
        for (int j = 0; j < 3; j++) { for (int i = 0; i < 3; i++) {
            s[j * 3 + i] = unpre(src.sample(src.transform(p + float2(float(i - 1), float(j - 1)))));
        } }
        float3 gx = (s[2] + 2.0 * s[5] + s[8]) - (s[0] + 2.0 * s[3] + s[6]);
        float3 gy = (s[6] + 2.0 * s[7] + s[8]) - (s[0] + 2.0 * s[1] + s[2]);
        float3 g = clamp(1.0 - sqrt(gx * gx + gy * gy) * 0.5, 0.0, 1.0);
        float a = src.sample(src.transform(p)).a;
        return float4(g * a, a);
    }

    // Offset by `d` within `box` (x, y, w, h): 0 transparent, 1 repeat edge pixels, 2 wrap around.
    [[stitchable]] float4 sfOffset(coreimage::sampler src, float4 box, float2 d, float mode, coreimage::destination dest) {
        float2 p = dest.coord() - d;
        float2 o = box.xy, sz = box.zw;
        int m = int(mode + 0.5);
        if (m == 2) { p = o + (p - o) - sz * floor((p - o) / sz); }
        else if (m == 1) { p = clamp(p, o + 0.5, o + sz - 0.5); }
        else if (p.x < o.x || p.y < o.y || p.x > o.x + sz.x || p.y > o.y + sz.y) { return float4(0.0); }
        return src.sample(src.transform(p));
    }

    // Reduce Noise's colour part: the luminance of `den`, its colour moved towards `blur`'s by k.
    [[stitchable]] float4 sfChroma(coreimage::sample_t den, coreimage::sample_t blur, float k) {
        float3 a = unpre(den), b = unpre(blur);
        float ya = luma(a), yb = luma(b);
        float3 c = clamp(ya + mix(a - ya, b - yb, k), 0.0, 1.0);
        return float4(c * den.a, den.a);
    }

    // Lens Blur's specular highlights: brightens values at or above the threshold before blurring.
    [[stitchable]] float4 sfBoost(coreimage::sample_t s, float threshold, float gain) {
        float y = luma(unpre(s));
        return y * 255.0 >= threshold ? float4(s.rgb * gain, s.a) : s;
    }

    [[stitchable]] float4 sfClampPremul(coreimage::sample_t s) {
        float a = clamp(s.a, 0.0, 1.0);
        return float4(clamp(s.rgb, 0.0, a * TOP), a);
    }

    // An opaque result (halftone) put back on the original's alpha.
    [[stitchable]] float4 sfOnAlpha(coreimage::sample_t h, coreimage::sample_t o) {
        return float4(clamp(h.rgb, 0.0, 1.0) * o.a, o.a);
    }

    // Ripple and Wave: where each pixel reads from.
    [[stitchable]] float2 sfRipple(float amp, float wl, coreimage::destination dest) {
        float2 p = dest.coord();
        float k = 6.2831853 / wl;
        return p + amp * float2(sin(p.y * k), sin(p.x * k));
    }

    [[stitchable]] float2 sfWave(float amp, float wl, float type, coreimage::destination dest) {
        float2 p = dest.coord();
        float2 x = float2(p.y, p.x) * 6.2831853 / wl;
        float2 w = sin(x);
        int t = int(type + 0.5);
        if (t == 1) { w = asin(clamp(w, -1.0, 1.0)) * 0.63661977; }
        else if (t == 2) { w = sign(w); }
        return p + amp * w;
    }
    """

    nonisolated(unsafe) private static var compiled: [String: CIKernel] = [:]
    private static let lock = NSLock()

    /// `name + open` is the same kernel for a 32-bit document's numbers: where the others end at white (TOP), it goes on.
    static let open = ".light"
    static func top(_ name: String) -> String { "#define TOP \(name.hasSuffix(open) ? "65504.0" : "1.0")\n" }
    static func plain(_ name: String) -> String { name.hasSuffix(open) ? String(name.dropLast(open.count)) : name }

    static func kernel(_ name: String) -> CIKernel {
        lock.lock(); defer { lock.unlock() }
        if let k = compiled[name] { return k }
        do {
            let ks = try CIKernel.kernels(withMetalString: "// photon smart filter kernel: \(name)\n" + top(name) + source)
            let function = plain(name)
            guard let k = ks.first(where: { $0.name == function }) else { fatalError("No kernel named \(name)") }
            compiled[name] = k
            return k
        } catch {
            fatalError("Smart filter kernels failed to compile: \(error)")
        }
    }

    static func color(_ name: String, _ extent: CGRect, _ args: [Any]) -> CIImage? {
        (kernel(name) as? CIColorKernel)?.apply(extent: extent, arguments: args)
    }

    /// A sampler kernel reading up to `reach` px around each output pixel.
    static func general(_ name: String, _ extent: CGRect, reach: CGFloat, _ args: [Any]) -> CIImage? {
        kernel(name).apply(extent: extent, roiCallback: { _, r in r.insetBy(dx: -reach - 1, dy: -reach - 1) }, arguments: args)
    }

    static func warp(_ name: String, _ image: CIImage, _ extent: CGRect, reach: CGFloat, _ args: [Any]) -> CIImage? {
        (kernel(name) as? CIWarpKernel)?.apply(extent: extent, roiCallback: { _, r in r.insetBy(dx: -reach - 1, dy: -reach - 1) },
                                               image: image, arguments: args)
    }
}

public enum SmartFilterEngine {
    private static let lock = NSLock()
    nonisolated(unsafe) private static var _runs = 0
    /// How many filter stacks were computed (cache misses), for tests.
    public static var runs: Int { lock.lock(); defer { lock.unlock() }; return _runs }
    static func countRun() { lock.lock(); _runs += 1; lock.unlock() }

    /// One filter, then its blending options (mode and opacity against what it received).
    static func apply(_ f: SmartFilter, to input: CIImage, _ ctx: SmartFilterContext) -> CIImage {
        let ext = ctx.extent
        // the whole canvas, transparent where the layer has no pixels
        let img = input.extent == ext ? input : input.composited(over: CIImage(color: CIColor(red: 0, green: 0, blue: 0, alpha: 0)).cropped(to: ext))
        let out = run(f, img, ctx).cropped(to: ext)
        guard f.opacity > 0 else { return img }
        if f.blend == .normal {
            return f.opacity >= 1 ? out : DocKernels.mix(img, out, mask: nil, opacity: f.opacity, extent: ext)
        }
        return DocKernels.blend(out, onto: img, mode: f.blend, opacity: f.opacity, lab: ctx.lab, light: ctx.light, extent: ext)
    }

    // MARK: Kinds

    static func run(_ f: SmartFilter, _ img: CIImage, _ ctx: SmartFilterContext) -> CIImage {
        let s = ctx.scale, ext = ctx.extent
        let clamped = edge(img, ext), open = ctx.light ? SmartFilterKernels.open : ""
        func px(_ key: String) -> CGFloat { CGFloat(f.value(key)) * s }
        switch f.kind {
        case .plugIn:
            return PlugInEngine.run(f, img, ctx) ?? ctx.lastResult?(f) ?? img

        case .neural:
            return ctx.neural?(f) ?? img

        case .gaussianBlur:
            return gaussian(img, sigma: px("radius"))

        case .boxBlur:
            let r = px("radius")
            guard r >= 0.5 || !f.hasOldLook else { return img }
            if f.hasOldLook { return clamped.applyingFilter("CIBoxBlur", parameters: [kCIInputRadiusKey: r]) }
            return ExactBlurs.box(clamped, radius: CGFloat(f.value("radius")), scale: s, extent: ext)

        case .motionBlur:
            let d = px("distance")
            guard d >= 1 else { return img }
            guard f.hasOldLook else { return ExactBlurs.motion(clamped, distance: d, angle: CGFloat(f.value("angle") * .pi / 180), extent: ext) }
            return clamped.applyingFilter("CIMotionBlur", parameters: [kCIInputRadiusKey: d / 2,
                                                                     kCIInputAngleKey: f.value("angle") * .pi / 180])

        case .radialBlur:
            let b = ctx.bounds
            let c = CGPoint(x: b.minX + b.width * f.value("centerx") / 100, y: b.maxY - b.height * f.value("centery") / 100)
            let amount = f.value("amount")
            let diag = hypot(b.width, b.height)
            if f.value("method") >= 0.5 {
                return clamped.applyingFilter("CIZoomBlur", parameters: [kCIInputCenterKey: CIVector(cgPoint: c),
                                                                         kCIInputAmountKey: amount / 100 * 0.25 * diag])
            }
            let ang = amount * .pi / 180
            let n = min(max(ang * diag / 2 / 1.5, 8), 96)
            return SmartFilterKernels.general("sfSpin", ext, reach: diag, [clamped, CIVector(cgPoint: c), ang, n]) ?? img

        case .surfaceBlur:
            let r = px("radius")
            guard r >= 0.5 else { return img }
            let step = max(1, r / 7)
            return SmartFilterKernels.general("sfSurface", ext, reach: r, [clamped, r, step, f.value("threshold") / 255]) ?? img

        case .lensBlur:
            let r = px("radius")
            guard r >= 0.5 else { return img }
            var src = clamped
            let bright = f.value("brightness")
            if bright > 0 {
                src = SmartFilterKernels.color("sfBoost", .infinite, [clamped, f.value("threshold"), 1 + bright / 100 * 8]) ?? clamped
            }
            let blurred = src.applyingFilter("CIBokehBlur", parameters: [kCIInputRadiusKey: r, "inputRingAmount": 0,
                                                                        "inputRingSize": 0.1, "inputSoftness": 1])
            return SmartFilterKernels.color("sfClampPremul", ext, [blurred.cropped(to: ext)]) ?? blurred

        case .unsharpMask:
            let r = px("radius")
            guard r >= 0.05 else { return img }
            let blur = gaussian(img, sigma: r)
            return SmartFilterKernels.color("sfUnsharp" + open, ext, [img, blur, f.value("amount") / 100, f.value("threshold")]) ?? img

        case .smartSharpen:
            let r = px("radius")
            var base = img
            let nr = f.value("noise")
            if nr > 0 {
                base = clamped.applyingFilter("CINoiseReduction", parameters: ["inputNoiseLevel": nr / 100 * 0.05, "inputSharpness": 0])
                    .cropped(to: ext)
            }
            guard r >= 0.05 else { return base }
            let blur = gaussian(base, sigma: r * 0.85)
            let sharp = SmartFilterKernels.color("sfUnsharp" + open, ext, [base, blur, f.value("amount") / 100, 0.0]) ?? base
            // Smart Sharpen's halo control: overshoot stays within a quarter of the local range
            let reach = max(1, r.rounded(.up))
            let lo = edge(base, ext).applyingFilter("CIMorphologyMinimum", parameters: [kCIInputRadiusKey: reach]).cropped(to: ext)
            let hi = edge(base, ext).applyingFilter("CIMorphologyMaximum", parameters: [kCIInputRadiusKey: reach]).cropped(to: ext)
            return SmartFilterKernels.color("sfLimit", ext, [sharp, lo, hi, 0.25]) ?? sharp

        case .addNoise:
            return addNoise(f, img, ctx)

        case .median:
            return median(clamped, r: px("radius"), ext: ext) ?? img

        case .reduceNoise where ctx.lab:                 // Strength is Lightness's, Reduce Color Noise a's and b's
            var own = ctx, l = f, c = f
            own.lab = false
            l.values["color"] = 0
            c.values["strength"] = 0
            let grey = LabKernels.color("labGrey").apply(extent: ext, arguments: [img]) ?? img
            let k = f.value("color") / 100
            let soft = k > 0 ? gaussian(img, sigma: (1 + 5 * k) * s) : img
            return ColorChannels.red.only(run(l, grey, own), over: DocKernels.mix(img, soft, mask: nil, opacity: k, extent: ext), lab: true, extent: ext)

        case .reduceNoise:
            let strength = f.value("strength") / 10
            var den = img
            if strength > 0 {
                let level = strength * 0.06 * (1 - f.value("details") / 100 * 0.6)
                den = clamped.applyingFilter("CINoiseReduction", parameters: ["inputNoiseLevel": level,
                                                                             "inputSharpness": f.value("sharpen") / 100 * 1.5]).cropped(to: ext)
            }
            let k = f.value("color") / 100
            guard k > 0 else { return den }
            let blur = gaussian(den, sigma: (1 + 5 * k) * s)
            return SmartFilterKernels.color("sfChroma", ext, [den, blur, k]) ?? den

        case .dustAndScratches:
            guard let m = median(clamped, r: px("radius"), ext: ext) else { return img }
            return SmartFilterKernels.color("sfThresholdMix", ext, [img, m, f.value("threshold")]) ?? m

        case .highPass:
            let blur = gaussian(img, sigma: max(px("radius"), 0.05))
            return SmartFilterKernels.color("sfHighPass" + open, ext, [img, blur]) ?? img

        case .minimum, .maximum:
            let r = px("radius")
            guard r >= 0.5 else { return img }
            let round = f.value("preserve") >= 0.5
            let maxi = f.kind == .maximum
            if round {
                return clamped.applyingFilter(maxi ? "CIMorphologyMaximum" : "CIMorphologyMinimum", parameters: [kCIInputRadiusKey: r])
            }
            let w = (r * 2 + 1).rounded()
            return clamped.applyingFilter(maxi ? "CIMorphologyRectangleMaximum" : "CIMorphologyRectangleMinimum",
                                          parameters: ["inputWidth": w, "inputHeight": w])

        case .offset:
            let d = CIVector(x: px("horizontal"), y: -px("vertical"))
            let box = CIVector(x: ext.minX, y: ext.minY, z: ext.width, w: ext.height)
            return SmartFilterKernels.kernel("sfOffset").apply(extent: ext, roiCallback: { _, _ in ext },
                                                               arguments: [img, box, d, f.value("undefined")]) ?? img

        case .emboss:
            let a = f.value("angle") * .pi / 180, h = px("height")
            let d = CIVector(x: cos(a) * h, y: sin(a) * h)
            return SmartFilterKernels.general("sfEmboss" + open, ext, reach: h, [clamped, d, f.value("amount") / 100]) ?? img

        case .findEdges:
            return SmartFilterKernels.general("sfEdges", ext, reach: 1, [clamped]) ?? img

        case .pinch, .spherize:
            let b = ctx.bounds
            let c = CIVector(x: b.midX, y: b.midY), radius = min(b.width, b.height) / 2
            guard radius > 1 else { return img }
            var amount = f.value("amount") / 100
            if f.kind == .pinch { amount = -amount }               // pinch squeezes in: the opposite of a bulge
            if amount < 0 {
                return clamped.applyingFilter("CIPinchDistortion", parameters: [kCIInputCenterKey: c, kCIInputRadiusKey: radius,
                                                                               kCIInputScaleKey: min(-amount, 1)])
            }
            return clamped.applyingFilter("CIBumpDistortion", parameters: [kCIInputCenterKey: c, kCIInputRadiusKey: radius,
                                                                          kCIInputScaleKey: amount * 0.6])

        case .twirl:
            let b = ctx.bounds
            let radius = min(b.width, b.height) / 2
            guard radius > 1 else { return img }
            return clamped.applyingFilter("CITwirlDistortion", parameters: [kCIInputCenterKey: CIVector(x: b.midX, y: b.midY),
                                                                           kCIInputRadiusKey: radius,
                                                                           kCIInputAngleKey: -f.value("angle") * .pi / 180])

        case .ripple:
            let wl = [10.0, 20.0, 40.0][Int(f.value("size"))] * s
            let amp = f.value("amount") / 100 * wl * 0.2
            return SmartFilterKernels.warp("sfRipple", clamped, ext, reach: abs(amp), [amp, wl]) ?? img

        case .wave:
            let wl = max(px("wavelength"), 1), amp = px("amplitude")
            return SmartFilterKernels.warp("sfWave", clamped, ext, reach: amp, [amp, wl, f.value("type")]) ?? img

        case .mosaic:
            let cell = px("cell")
            guard cell >= 1.5 else { return img }
            let b = ctx.bounds
            // each cell is its pixels' mean
            guard f.hasOldLook else { return ExactBlurs.mosaic(img, cell: cell, corner: CGPoint(x: b.minX, y: b.maxY), extent: ext) }
            let avg = clamped.applyingFilter("CIBoxBlur", parameters: [kCIInputRadiusKey: cell / 2])
            return avg.applyingFilter("CIPixellate", parameters: [kCIInputCenterKey: CIVector(x: b.minX, y: b.maxY),
                                                                  kCIInputScaleKey: cell])

        case .colorHalftone:
            let b = ctx.bounds
            let flat = img.composited(over: CIImage(color: .white).cropped(to: ext))
            let h = edge(flat, ext).applyingFilter("CICMYKHalftone", parameters: [
                kCIInputCenterKey: CIVector(x: b.minX, y: b.maxY), kCIInputWidthKey: max(px("radius") * 2, 2),
                kCIInputAngleKey: f.value("angle") * .pi / 180, kCIInputSharpnessKey: 0.7,
                "inputGCR": 1, "inputUCR": 0.5]).cropped(to: ext)
            return SmartFilterKernels.color("sfOnAlpha", ext, [h, img]) ?? img

        case .liquify:
            return liquify(f, img, ctx)

        case .puppetWarp:
            return puppet(f, img, ctx)

        case .perspectiveWarp:
            return perspectiveWarp(f, img, ctx)

        case .lensCorrection:
            return LensCorrection.apply(f, img, ctx)

        case .shadowsHighlights:
            return ShadowsHighlights.apply(f, img, ctx)

        case .blurGallery:
            return BlurGalleryRender.apply(f, img, ctx)

        case .adaptiveWideAngle:
            return WideAngleRender.apply(f, to: img, frame: ctx.layerFrame ?? ctx.bounds, extent: ctx.extent)

        default:
            return MoreFilters.run(f, img, clamped, ctx) ?? img
        }
    }

    // MARK: Helpers

    /// `img` (canvas extent, transparent outside the layer) extended past the canvas by repeating
    /// the pixels one in from its border: a layer that reaches the canvas edge stays opaque there
    /// (the outermost row can be partly covered after resampling), one inside it stays surrounded
    /// by transparency.
    static func edge(_ img: CIImage, _ ext: CGRect) -> CIImage {
        let r = ext.width > 4 && ext.height > 4 ? ext.insetBy(dx: 1, dy: 1) : ext
        return img.cropped(to: r).clampedToExtent()
    }

    static func gaussian(_ img: CIImage, sigma: CGFloat) -> CIImage {
        guard sigma >= 0.05 else { return img }
        return edge(img, img.extent).applyingGaussianBlur(sigma: Double(sigma)).cropped(to: img.extent)
    }

    static func median(_ clamped: CIImage, r: CGFloat, ext: CGRect) -> CIImage? {
        guard r >= 0.5 else { return clamped.cropped(to: ext) }
        let step = max(1, r / 5)
        return SmartFilterKernels.general("sfMedian", ext, reach: r, [clamped, r, step])
    }

    static func addNoise(_ f: SmartFilter, _ img: CIImage, _ ctx: SmartFilterContext) -> CIImage {
        let s = ctx.scale, ext = ctx.extent
        // one noise value per document pixel (export); smaller previews average it out, so the
        // grain is quieter there, as the export would look scaled down
        let seed = f.id.uuid
        let ox = CGFloat(Int(seed.0) << 8 | Int(seed.1)), oy = CGFloat(Int(seed.2) << 8 | Int(seed.3))
        func noise(_ k: CGFloat) -> CIImage {
            var n = CIFilter(name: "CIRandomGenerator")!.outputImage!.transformed(by: CGAffineTransform(translationX: ox + k * 517, y: oy + k * 911))
            if s > 1 { n = n.samplingNearest().transformed(by: CGAffineTransform(scaleX: s, y: s)) }
            return n.cropped(to: ext)
        }
        let amount = f.value("amount") / 100 * 0.5 * Double(min(s, 1))
        return SmartFilterKernels.color("sfNoise" + (ctx.light ? SmartFilterKernels.open : ""), ext, [img, noise(0), noise(1), noise(2), amount,
                                                         f.value("mono"), f.value("distribution")]) ?? img
    }
}
