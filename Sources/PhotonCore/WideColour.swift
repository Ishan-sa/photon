import CoreImage

/// Photos mode's pixels are extended linear sRGB: a colour outside sRGB (a RAW's, a ProPhoto or
/// Display P3 file's) has a negative channel, and light above white has channels over 1. Most of
/// the develop kernels bend display values between 0 and 1, where neither exists.
///
/// `keeping` gives such a kernel the nearest colour it can work on (the same light and hue, less
/// saturated until no channel is below 0) and puts the taken-off saturation back on what comes
/// out. Grey made from a colour is still grey, black still black, a turned hue is turned; a kernel
/// that changes nothing gives back the colour exactly; a pixel inside sRGB isn't touched at all.
enum WideColour {
    /// - Parameter headroom: `body` stops at white: light above it is brought down to white first
    ///   and raised again afterwards. Leave it off for a body that handles such light itself, or
    ///   that takes white somewhere else.
    static func keeping(_ img: CIImage, headroom: Bool = false, _ body: (CIImage) -> CIImage) -> CIImage {
        let ext = img.extent, h = headroom ? 1.0 : 0.0
        guard let fit = WideColourKernels.color("wideFit").apply(extent: ext, arguments: [img, h]) else { return body(img) }
        return WideColourKernels.color("wideRestore").apply(extent: ext, arguments: [body(fit), img, h]) ?? img
    }

    /// `body` on the picture's sRGB numbers, as the adjustment kernels read them (number^2.2: they
    /// take the 2.2nd root). Levels' 20 is the histogram's 20; on plain linear light it is 27.
    static func onNumbers(_ img: CIImage, _ body: (CIImage) -> CIImage) -> CIImage {
        let ext = img.extent
        guard let n = WideColourKernels.color("wideToNumbers").apply(extent: ext, arguments: [img]) else { return body(img) }
        return WideColourKernels.color("wideFromNumbers").apply(extent: ext, arguments: [body(n)]) ?? img
    }

    /// An adjustment layer's picture: `top` over `below` in `mode`, through `mask` at `opacity`,
    /// mixed as Photoshop mixes: on the picture's numbers, not on its light.
    static func mix(_ top: CIImage, over below: CIImage, mode: BlendMode, mask: CIImage, opacity: Double, extent: CGRect) -> CIImage {
        WideColourKernels.color("wideMix").apply(extent: extent, arguments: [below, top, mask, opacity, Double(mode.index)]) ?? below
    }
}

enum WideColourKernels {
    /// Goes after the compositor's kernels: `wideMix` uses their blend formulas.
    static let source = """

    constant float3 WLUM = float3(0.2126, 0.7152, 0.0722);

    static float3 encS(float3 c) { return float3(encC(c.r), encC(c.g), encC(c.b)); }
    static float3 decS(float3 c) { return float3(decC(c.r), decC(c.g), decC(c.b)); }

    // How much of the colour's saturation fits in sRGB (1 = all of it). Its light Y stays, so the
    // most saturated channel lands on 0. Below a quarter it isn't a colour anyone can see (the
    // noise under a RAW's black): that much is kept, and the rest is carried in `wideLeft`.
    static float wideShare(float3 c, float Y) {
        float mn = min(c.r, min(c.g, c.b));
        return mn >= 0.0 ? 1.0 : clamp(Y / max(Y - mn, 1e-9), 0.25, 1.0);
    }
    static float headroomOf(float3 c, float headroom) { return headroom > 0.5 ? max(1.0, max(c.r, max(c.g, c.b))) : 1.0; }
    static float3 fitted(float3 c, float Y, float t) { return t >= 1.0 ? c : max(Y + (c - Y) * t, 0.0); }

    [[stitchable]] float4 wideFit(coreimage::sample_t s, float headroom) {
        float3 c = s.rgb / headroomOf(s.rgb, headroom);
        float Y = dot(c, WLUM);
        return float4(fitted(c, Y, wideShare(c, Y)), s.a);
    }

    [[stitchable]] float4 wideRestore(coreimage::sample_t q, coreimage::sample_t s, float headroom) {
        float k = headroomOf(s.rgb, headroom);
        float3 c = s.rgb / k;
        float Y = dot(c, WLUM), t = wideShare(c, Y);
        if (t >= 1.0) return float4(q.rgb * k, q.a);
        float Yq = dot(q.rgb, WLUM);
        float3 left = c - (Y + (fitted(c, Y, t) - Y) / t);
        return float4((Yq + (q.rgb - Yq) / t + left) * k, q.a);
    }

    [[stitchable]] float4 wideToNumbers(coreimage::sample_t s) {
        float3 n = encS(s.rgb);
        return float4(sign(n) * pow(abs(n), float3(2.2)), s.a);
    }
    [[stitchable]] float4 wideFromNumbers(coreimage::sample_t s) {
        return float4(decS(sign(s.rgb) * pow(abs(s.rgb), float3(1.0 / 2.2))), s.a);
    }

    [[stitchable]] float4 wideMix(coreimage::sample_t below, coreimage::sample_t top, coreimage::sample_t mask, float opacity, float mode) {
        float k = clamp(mask.r * opacity, 0.0, 1.0);
        int m = int(mode + 0.5);
        if (k <= 0.0) return below;
        if (m == 0 && k >= 1.0) return top;
        float a = below.a;
        if (a <= 0.0) return below;
        float3 B = top.rgb / max(top.a, 1e-6), b = below.rgb / a;
        if (m != 0) {
            // the formulas run from 0 to 1: colours outside sRGB and light above white go in and
            // come out as in wideFit and wideRestore
            float hb = headroomOf(b, 1.0), hs = headroomOf(B, 1.0);
            float3 cb = b / hb, cs = B / hs;
            float Yb = dot(cb, WLUM), Ys = dot(cs, WLUM);
            float tb = wideShare(cb, Yb), ts = wideShare(cs, Ys);
            float3 fb = fitted(cb, Yb, tb), fs = fitted(cs, Ys, ts);
            float3 q = decS(blendRGB(encS(fb), encS(fs), m));
            // Hue and Color take their colour from the layer, everything else mostly from below
            bool fromTop = m == 12 || m == 14 || ((m == 17 || m == 19) && all(q == fs) && !all(q == fb));
            float t = fromTop ? ts : tb;
            float Yq = dot(q, WLUM);
            float3 left = fromTop ? cs - (Ys + (fs - Ys) / ts) : cb - (Yb + (fb - Yb) / tb);
            B = (t >= 1.0 ? q : Yq + (q - Yq) / t + left) * hb;
        }
        float3 o = k >= 1.0 ? B : decS(mix(encS(b), encS(B), k));
        return float4(o * a, a);
    }
    """

    /// Each kernel is compiled from its own tagged copy of the source (see `AdjustKernels`).
    nonisolated(unsafe) private static var compiled: [String: CIKernel] = [:]
    private static let lock = NSLock()

    static func color(_ name: String) -> CIColorKernel {
        lock.lock(); defer { lock.unlock() }
        if let k = compiled[name] as? CIColorKernel { return k }
        do {
            let ks = try CIKernel.kernels(withMetalString: "// photon wide colour kernel: \(name)\n" + DocKernels.source + source)
            guard let k = ks.first(where: { $0.name == name }) as? CIColorKernel else { fatalError("No kernel named \(name)") }
            compiled[name] = k
            return k
        } catch {
            fatalError("Wide colour kernels failed to compile: \(error)")
        }
    }
}
