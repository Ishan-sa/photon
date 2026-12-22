import CoreImage
import Foundation

/// Basic panel's Presence sliders: Texture, Clarity, Dehaze (LightParams, −100…100).
///
/// Every radius is a fraction of the image's long edge, and the coarse estimates (clarity's
/// edge-aware base, dehaze's haze map) are made on a copy scaled to a fixed size, so a 2560 px
/// preview proxy and a full-resolution export get the same look.
public enum Presence {
    /// Texture: blur radius as a fraction of the long edge (≈ 3.8 px on a 2560 preview).
    static let textureRadius = 0.0015
    /// Clarity: blur radius as a fraction of the long edge (≈ 31 px on a 2560 preview).
    static let clarityRadius = 0.012
    /// Dehaze: dark-channel patch radius and haze-map smoothing, fractions of the long edge.
    static let hazePatch = 0.012
    static let hazeSmooth = 0.025
    static let hazeGainSmooth = 0.06
    /// Long edge of the low-resolution copies the coarse estimates are made on.
    static let clarityWorkSize: CGFloat = 640
    static let hazeWorkSize: CGFloat = 512

    /// Dehaze runs before tone (on the decoded photo).
    ///
    /// Dark-channel-prior haze removal: the airlight (haze colour) comes from the haziest bright
    /// area, a transmission map is estimated and smoothed with a guided filter on a small copy,
    /// and its coefficients are upsampled and applied against the full-resolution brightness, so
    /// the map follows the photo's own edges (no halos at skylines). Negative values add haze.
    public static func dehaze(_ img: CIImage, _ l: LightParams) -> CIImage {
        let amount = max(-1, min(1, l.dehaze / 100))
        guard amount != 0, usable(img.extent) else { return img }
        return WideColour.keeping(img) { dehaze($0, amount) }
    }

    private static func dehaze(_ img: CIImage, _ amount: Double) -> CIImage {
        let ext = img.extent
        let (small, s) = downsample(img, to: hazeWorkSize)
        let se = small.extent
        let L = Double(max(se.width, se.height))
        let patch = max(1, hazePatch * L)

        // airlight: average colour of the pixels with the highest dark channel
        let dark = minimum(PresenceKernels.color("phMinRGB").apply(extent: se, arguments: [small])!, radius: patch, ext: se)
        let maxDark = dark.applyingFilter("CIAreaMaximum", parameters: [kCIInputExtentKey: CIVector(cgRect: se)])
            .cropped(to: CGRect(x: se.minX, y: se.minY, width: 1, height: 1)).clampedToExtent()
        let weigh = PresenceKernels.color("phAirWeight")
        let iw = weigh.apply(extent: se, arguments: [small, dark, maxDark, 0.0])!
        let w = weigh.apply(extent: se, arguments: [small, dark, maxDark, 1.0])!
        let air = PresenceKernels.color("phAirlight")
            .apply(extent: CGRect(x: 0, y: 0, width: 1, height: 1), arguments: [average(iw, se), average(w, se)])!
            .clampedToExtent()

        // transmission from the dark channel of the airlight-normalised photo, refined by a
        // guided filter on its brightness
        let darkN = minimum(PresenceKernels.color("phMinNorm").apply(extent: se, arguments: [small, air])!, radius: patch, ext: se)
        let pair = PresenceKernels.color("phHazePair").apply(extent: se, arguments: [small, darkN])!
        let coeffs = guided(pair, sigma: max(1, hazeSmooth * L), eps: 0.003, ext: se)
        var lowRes = coeffs
        if amount > 0 {
            // Clearing haze darkens: give back part of the large-scale brightness (a smooth gain
            // map from the small copy) so local contrast rises without the photo sinking.
            let cleared = PresenceKernels.color("phDehaze").apply(extent: se, arguments: [small, coeffs, air, amount, 0.0])!
            let wide = max(2, hazeGainSmooth * L)
            let before = blur(PresenceKernels.color("phLuma").apply(extent: se, arguments: [small])!, sigma: wide, ext: se)
            let after = blur(PresenceKernels.color("phLuma").apply(extent: se, arguments: [cleared])!, sigma: wide, ext: se)
            lowRes = PresenceKernels.color("phHazeGain").apply(extent: se, arguments: [coeffs, before, after, amount])!
        }
        let up = upsample(lowRes, scale: s, to: ext)
        let out = PresenceKernels.color("phDehaze").apply(extent: ext, arguments: [img, up, air, amount, amount > 0 ? 1.0 : 0.0]) ?? img
        return out.cropped(to: ext)
    }

    /// Texture and Clarity run after tone.
    public static func localContrast(_ img: CIImage, _ l: LightParams) -> CIImage {
        guard usable(img.extent) else { return img }
        guard l.clarity != 0 || l.texture != 0 else { return img }
        return WideColour.keeping(img) { contrast($0, l) }
    }

    private static func contrast(_ img: CIImage, _ l: LightParams) -> CIImage {
        var out = img
        if l.clarity != 0 { out = clarity(out, max(-1, min(1, l.clarity / 100))) }
        if l.texture != 0 { out = texture(out, max(-1, min(1, l.texture / 100))) }
        return out
    }

    /// Clarity: midtone local contrast around an edge-aware base (a self-guided filter made on a
    /// small copy and applied at full resolution), so strong edges barely move and don't halo.
    /// Negative pulls towards a softened base for a glowy look.
    static func clarity(_ img: CIImage, _ amount: Double) -> CIImage {
        let ext = img.extent
        let (small, s) = downsample(img, to: clarityWorkSize)
        let se = small.extent
        let L = Double(max(se.width, se.height))
        let pair = PresenceKernels.color("phLumaPair").apply(extent: se, arguments: [small])!
        let coeffs = guided(pair, sigma: max(0.6, clarityRadius * L), eps: 0.012, ext: se)
        let up = upsample(coeffs, scale: s, to: ext)
        return (PresenceKernels.color("phClarity").apply(extent: ext, arguments: [img, up, amount]) ?? img).cropped(to: ext)
    }

    /// Texture: positive boosts a band of medium-fine detail (leaving pixel-level noise and
    /// strong edges alone); negative smooths small brightness variations but keeps edges.
    static func texture(_ img: CIImage, _ amount: Double) -> CIImage {
        let ext = img.extent
        let sigma = max(0.6, textureRadius * Double(max(ext.width, ext.height)))
        // the guide is the brightness lightly blurred, so pixel-level noise isn't treated as texture
        let pair = PresenceKernels.color("phLumaPair").apply(extent: ext, arguments: [img])!
        let fine = blur(pair, sigma: max(0.4, 0.33 * sigma), ext: ext)
        let coeffs = guided(fine, sigma: sigma, eps: 0.0025, ext: ext)
        return (PresenceKernels.color("phTexture").apply(extent: ext, arguments: [img, fine, coeffs, amount]) ?? img).cropped(to: ext)
    }

    // MARK: helpers

    private static func usable(_ r: CGRect) -> Bool {
        !r.isInfinite && !r.isNull && r.width >= 2 && r.height >= 2
    }

    /// A copy whose long edge is at most `size`, at the origin, and its scale (small / full).
    private static func downsample(_ img: CIImage, to size: CGFloat) -> (CIImage, CGFloat) {
        let ext = img.extent
        let moved = img.transformed(by: CGAffineTransform(translationX: -ext.minX, y: -ext.minY))
        let s = min(1, size / max(ext.width, ext.height))
        if s >= 1 { return (moved, 1) }
        let r = CGRect(x: 0, y: 0, width: (ext.width * s).rounded(.up), height: (ext.height * s).rounded(.up))
        let f = CIFilter(name: "CILanczosScaleTransform", parameters: [
            kCIInputImageKey: moved.clampedToExtent(), kCIInputScaleKey: s, kCIInputAspectRatioKey: 1.0])!
        return (f.outputImage!.cropped(to: r), s)
    }

    /// Scales a small-copy result back over `ext` (bilinear; the inputs are smooth).
    private static func upsample(_ small: CIImage, scale s: CGFloat, to ext: CGRect) -> CIImage {
        small.clampedToExtent()
            .transformed(by: CGAffineTransform(scaleX: 1 / s, y: 1 / s).concatenating(CGAffineTransform(translationX: ext.minX, y: ext.minY)))
            .cropped(to: ext)
    }

    private static func blur(_ img: CIImage, sigma: Double, ext: CGRect) -> CIImage {
        img.clampedToExtent().applyingGaussianBlur(sigma: sigma).cropped(to: ext)
    }

    private static func minimum(_ img: CIImage, radius: Double, ext: CGRect) -> CIImage {
        img.clampedToExtent().applyingFilter("CIMorphologyMinimum", parameters: [kCIInputRadiusKey: radius]).cropped(to: ext)
    }

    /// 1×1 average of `img` over `ext`, as a constant (infinite) image.
    private static func average(_ img: CIImage, _ ext: CGRect) -> CIImage {
        img.applyingFilter("CIAreaAverage", parameters: [kCIInputExtentKey: CIVector(cgRect: ext)])
            .cropped(to: CGRect(x: ext.minX, y: ext.minY, width: 1, height: 1)).clampedToExtent()
    }

    /// Guided filter of p (green) guided by I (red). Returns the smoothed linear coefficients
    /// (a, b) in red/green, so q = a·I + b can be evaluated against a full-resolution guide;
    /// blue carries the doubly blurred p. Products are taken around 0.5 so half-float
    /// intermediates keep E[I²] − E[I]² accurate.
    static func guided(_ pair: CIImage, sigma: Double, eps: Double, ext: CGRect) -> CIImage {
        let m = blur(pair, sigma: sigma, ext: ext)
        let products = PresenceKernels.color("phGuideProducts").apply(extent: ext, arguments: [pair])!
        let v = blur(products, sigma: sigma, ext: ext)
        let ab = PresenceKernels.color("phGuideAB").apply(extent: ext, arguments: [m, v, eps])!
        return blur(ab, sigma: sigma, ext: ext)
    }
}

enum PresenceKernels {
    static let source = """
    #include <CoreImage/CoreImage.h>
    using namespace metal;

    constant float3 LUM = float3(0.2126, 0.7152, 0.0722);
    static float3 enc(float3 c) { return pow(max(c, 0.0), float3(1.0 / 2.2)); }
    static float3 dec(float3 p) { return pow(max(p, 0.0), float3(2.2)); }

    // Moves a display-referred pixel's brightness from Y to Yn, keeping its colour: half a
    // ratio change (keeps saturation), half an offset (keeps bright colours from clipping).
    static float3 setLuma(float3 p, float Y, float Yn) {
        float3 add = p + (Yn - Y);
        float3 mul = Y > 1e-3 ? p * clamp(Yn / Y, 0.0, 4.0) : add;
        return max(mix(add, mul, 0.5), 0.0);
    }

    // Moves Y by d, easing into black and white instead of crossing them, so local contrast
    // never crushes shadows or blows highlights.
    static float push(float Y, float d) {
        if (d < 0.0) return Y * exp(d / max(Y, 1e-4));
        float h = 1.0 - Y;
        if (h <= 0.0) return Y;
        return 1.0 - h * exp(-d / h);
    }

    [[stitchable]] float4 phLuma(coreimage::sample_t s) {
        float y = dot(enc(s.rgb), LUM);
        return float4(y, y, y, 1.0);
    }

    // Guided filter input: guide and signal are both the brightness (a self-guided filter).
    [[stitchable]] float4 phLumaPair(coreimage::sample_t s) {
        float y = dot(enc(s.rgb), LUM);
        return float4(y, y, 0.0, 1.0);
    }

    [[stitchable]] float4 phGuideProducts(coreimage::sample_t x) {
        float i = x.r - 0.5, p = x.g - 0.5;
        return float4(i * i, i * p, 0.0, 1.0);
    }

    [[stitchable]] float4 phGuideAB(coreimage::sample_t m, coreimage::sample_t v, float eps) {
        float mi = m.r - 0.5, mp = m.g - 0.5;
        float var = max(v.r - mi * mi, 0.0), cov = v.g - mi * mp;
        float a = cov / (var + eps);
        return float4(a, m.g - a * m.r, m.g, 1.0);
    }

    // Clarity. g = smoothed guided-filter coefficients (a, b) and a soft blurred base.
    [[stitchable]] float4 phClarity(coreimage::sample_t s, coreimage::sample_t g, float amount) {
        float3 p = enc(s.rgb);
        float Y = dot(p, LUM);
        float base = g.r * Y + g.g;
        float Yn;
        if (amount > 0.0) {
            // strongest in the midtones of the surrounding area
            float mid = 0.35 + 0.65 * smoothstep(0.02, 0.3, base) * (1.0 - smoothstep(0.7, 1.0, base));
            float d = Y - base;
            // coring keeps flat skies clean; areas dominated by one strong edge (a near 1) are
            // left alone so the edge doesn't grow a rim
            d = sign(d) * max(abs(d) - 0.003, 0.0) * amount * 1.5 * mid * (1.0 - smoothstep(0.6, 0.95, g.r));
            d = 0.3 * tanh(d / 0.3);
            Yn = push(Y, d);
        } else {
            // soft and glowy: towards a mix of the edge-aware base and a plain blur
            float soft = mix(base, g.b, 0.35);
            Yn = mix(Y, soft, -amount * 0.7);
        }
        return float4(dec(setLuma(p, Y, Yn)), s.a);
    }

    // Texture. fine = brightness lightly blurred; g = guided-filter coefficients (a, b) of an
    // edge-aware base at the texture radius. Near strong edges the base hugs the photo, so
    // neither the boost nor the smoothing makes halos.
    [[stitchable]] float4 phTexture(coreimage::sample_t s, coreimage::sample_t fine, coreimage::sample_t g,
                                    float amount) {
        float3 p = enc(s.rgb);
        float Y = dot(p, LUM);
        float Yn;
        if (amount > 0.0) {
            // a = how edge-like the area is: texture (low a) gets the boost, the sky beside a
            // branch (high a) gets none
            float d = (fine.r - (g.r * fine.r + g.g)) * (1.0 - smoothstep(0.25, 0.65, g.r));
            // coring leaves flat areas' faint mottle (sky, JPEG blocks) alone; brightening is
            // capped lower than darkening, since halos show as light rims
            d = sign(d) * max(abs(d) - 0.003, 0.0) * amount * 2.2;
            d = d > 0.0 ? 0.06 * tanh(d / 0.06) : 0.15 * tanh(d / 0.15);
            Yn = push(Y, d);
        } else {
            Yn = mix(Y, g.r * Y + g.g, -amount * 0.75);
        }
        return float4(dec(setLuma(p, Y, Yn)), s.a);
    }

    // Dark channel (linear values).
    [[stitchable]] float4 phMinRGB(coreimage::sample_t s) {
        float m = max(min(s.r, min(s.g, s.b)), 0.0);
        return float4(m, m, m, 1.0);
    }

    // Airlight weights favour the haziest (highest dark channel) pixels.
    // mode 0: colour × weight; mode 1: the weight.
    [[stitchable]] float4 phAirWeight(coreimage::sample_t s, coreimage::sample_t dark, coreimage::sample_t mx, float mode) {
        float w = pow(clamp(dark.r / max(mx.r, 1e-4), 0.0, 1.0), 24.0);
        return mode > 0.5 ? float4(w, w, w, 1.0) : float4(max(s.rgb, 0.0) * w, 1.0);
    }

    // Airlight from the weighted averages, with its tint toned down so removing the haze
    // doesn't swing the photo's colour.
    [[stitchable]] float4 phAirlight(coreimage::sample_t iw, coreimage::sample_t w) {
        float3 A = iw.rgb / max(w.r, 1e-6);
        float y = dot(A, LUM);
        A = max(mix(float3(y), A, 0.5), 0.02);
        return float4(A, 1.0);
    }

    [[stitchable]] float4 phMinNorm(coreimage::sample_t s, coreimage::sample_t air) {
        float3 n = max(s.rgb, 0.0) / air.rgb;
        float m = min(n.r, min(n.g, n.b));
        return float4(m, m, m, 1.0);
    }

    // Guide (brightness) and raw transmission for the haze map.
    [[stitchable]] float4 phHazePair(coreimage::sample_t s, coreimage::sample_t darkN) {
        float y = dot(enc(s.rgb), LUM);
        return float4(y, clamp(1.0 - 0.95 * darkN.r, 0.0, 1.0), 0.0, 1.0);
    }

    // Brightness given back after clearing haze: half the large-scale loss (in display
    // terms), as a linear gain in blue next to the haze-map coefficients.
    [[stitchable]] float4 phHazeGain(coreimage::sample_t g, coreimage::sample_t before, coreimage::sample_t after, float amount) {
        float r = clamp(before.r / max(after.r, 1e-3), 1.0, 1.6);
        float gain = pow(pow(r, 0.5), 2.2);
        return float4(g.r, g.g, gain, 1.0);
    }

    // Recovers (amount > 0) or adds (amount < 0) haze. Linear values. g = haze-map
    // coefficients (a, b) and, when gainOn, a brightness gain in blue.
    [[stitchable]] float4 phDehaze(coreimage::sample_t s, coreimage::sample_t g, coreimage::sample_t air, float amount,
                                   float gainOn) {
        float3 I = max(s.rgb, 0.0);
        float Y = dot(enc(I), LUM);
        float t = clamp(g.r * Y + g.g, 0.0, 1.0);
        float3 A = air.rgb;
        float3 J;
        if (amount > 0.0) {
            // pixels close to the haze colour (sky, white walls) are not hazy dark objects:
            // raise their transmission so they don't sink to black or turn noisy
            float near = length(enc(I) - enc(A));
            t = min(1.0, t * max(1.0, 0.15 / max(near, 1e-3)));
            // never take away more than most of what the pixel itself holds above black, so
            // bright neutral surfaces the dark channel mistakes for haze keep their tone
            float3 n = I / A;
            t = max(t, 1.0 - 0.8 * min(n.r, min(n.g, n.b)));
            float tt = max(1.0 - pow(amount, 0.8) * (1.0 - t), 0.3);
            J = (I - A) / tt + A;
            // a soft toe instead of clipping at black
            const float k = 0.01;
            J = select(J, k * exp(J / k - 1.0), J < k);
            if (gainOn > 0.5) J *= g.b;
            // colour may grow only so much, so faint tints (an overcast sky's blue) don't bloom
            float3 pI = enc(I), pJ = enc(J);
            float YJ = dot(pJ, LUM);
            float cI = length(pI - Y), cJ = length(pJ - YJ);
            float cMax = cI / max(Y, 0.02) * max(YJ, 0.0) * (1.0 + 0.6 * amount) + 0.01;
            if (cJ > cMax) J = dec(YJ + (pJ - YJ) * (cMax / cJ));
        } else {
            float tt = 1.0 + amount * (0.15 + 0.4 * (1.0 - t));
            J = I * tt + A * (1.0 - tt);
        }
        return float4(J, s.a);
    }
    """

    /// Each kernel is compiled from its own tagged copy of the source (see `AdjustKernels`).
    nonisolated(unsafe) private static var compiled: [String: CIKernel] = [:]
    private static let lock = NSLock()

    static func kernel(_ name: String) -> CIKernel {
        lock.lock(); defer { lock.unlock() }
        if let k = compiled[name] { return k }
        do {
            let ks = try CIKernel.kernels(withMetalString: "// photon presence kernel: \(name)\n" + source)
            guard let k = ks.first(where: { $0.name == name }) else { fatalError("No kernel named \(name)") }
            compiled[name] = k
            return k
        } catch {
            fatalError("Presence kernels failed to compile: \(error)")
        }
    }

    static func color(_ name: String) -> CIColorKernel { kernel(name) as! CIColorKernel }
}
