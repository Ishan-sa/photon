import CoreGraphics
import CoreImage
import Foundation

// Layer styles (fx) for the document compositor.
//
// Every style is computed from the layer's masked content alpha (content × layer mask × vector
// mask, before Fill), at the render scale, as Photoshop does by default. The results come back in
// three groups that composite in Photoshop's order (bottom to top):
//
//   behind:   Drop Shadow, Outer Glow, an outside Stroke   (under the content)
//   content:  the layer's pixels at Fill, in its blend mode (Blend If applies here)
//   interior: Gradient Overlay, Color Overlay, Inner Glow, Inner Shadow (inside its shape)
//   top:      Stroke (inside/centre), Bevel & Emboss
//
// and then Opacity fades the whole stack (Fill only fades the content). Each style's image is
// cached per (content, masks, style, scale, global light), so editing one style re-renders only
// that one, and moving Opacity, Fill or the layer's blend mode re-renders none.
//
// Shapes are built from Core Image morphology (circular maximum/minimum), blurs and small Metal
// kernels; masks are images with the value in every channel (premultiplied white).

enum FXKernels {
    static let source = """
    #include <CoreImage/CoreImage.h>
    using namespace metal;

    [[stitchable]] float4 fxAlpha(coreimage::sample_t s) { return float4(clamp(s.a, 0.0, 1.0)); }
    [[stitchable]] float4 fxInvert(coreimage::sample_t m) { return float4(clamp(1.0 - m.a, 0.0, 1.0)); }
    [[stitchable]] float4 fxMul(coreimage::sample_t a, coreimage::sample_t b) { return float4(clamp(a.a * b.a, 0.0, 1.0)); }
    // An effect's or a layer's pixels as they are where the shape is in full: their cover as a part of the shape's.
    [[stitchable]] float4 fxWithin(coreimage::sample_t s, coreimage::sample_t shape) {
        if (shape.a <= 1e-4) { return float4(0.0); }
        return s / max(shape.a, s.a);
    }
    // The other way round: what `after` was in full, before the shape's cover faded it into `before`.
    [[stitchable]] float4 fxUnfade(coreimage::sample_t before, coreimage::sample_t after, coreimage::sample_t shape) {
        float k = clamp(shape.a, 0.0, 1.0);
        if (k <= 1e-3) { return after; }
        float4 v = max((after - before * (1.0 - k)) / k, 0.0);
        float a = min(v.a, 1.0);
        return float4(min(v.rgb, a), a);
    }
    // a × (1 − b)
    [[stitchable]] float4 fxCut(coreimage::sample_t a, coreimage::sample_t b) { return float4(clamp(a.a * (1.0 - b.a), 0.0, 1.0)); }
    [[stitchable]] float4 fxLerp(coreimage::sample_t a, coreimage::sample_t b, float t) { return float4(clamp(mix(a.a, b.a, t), 0.0, 1.0)); }
    [[stitchable]] float4 fxAdd(coreimage::sample_t a, coreimage::sample_t b) { return float4(a.a + b.a); }
    // v·k + b, clamped; pillow folds around 0.5 first.
    [[stitchable]] float4 fxRemap(coreimage::sample_t m, float k, float b, float pillow) {
        float v = m.a;
        if (pillow > 0.5) { v = abs(2.0 * v - 1.0); }
        return float4(clamp(v * k + b, 0.0, 1.0));
    }
    // Jump flooding (distance fields) for grows, shrinks and linear fall-offs.
    // A seed keeps how much of its pixel the shape covers (z), so the edge is placed within the pixel. Under half,
    // a pixel counts only as the soft edge of a full one beside it, not in a feather, whose edge is where it is half.
    [[stitchable]] float4 fxJFAInit(coreimage::sampler m, float inside, coreimage::destination dest) {
        float2 p = dest.coord();
        float c = m.sample(m.transform(p)).a;
        if (inside > 0.5) { c = 1.0 - c; }
        bool seed = c >= 0.5;
        if (!seed && c > 0.004) {
            for (int j = -1; j <= 1; j++) {
                for (int i = -1; i <= 1; i++) {
                    float n = m.sample(m.transform(p + float2(float(i), float(j)))).a;
                    if ((inside > 0.5 ? 1.0 - n : n) >= 0.98) { seed = true; }
                }
            }
        }
        return float4(0.0, 0.0, seed ? clamp(c, 0.0, 1.0) : 0.0, 1.0);
    }
    [[stitchable]] float4 fxJFAStep(coreimage::sampler m, float step, coreimage::destination dest) {
        float2 p = dest.coord();
        float best = 1e12; float2 bo = float2(0.0); float found = 0.0;
        for (int j = -1; j <= 1; j++) {
            for (int i = -1; i <= 1; i++) {
                float2 q = p + float2(float(i), float(j)) * step;
                float4 v = m.sample(m.transform(q));
                if (v.z > 0.0) {
                    float2 o = q + v.xy - p;
                    float d = length(o) - v.z;
                    if (d < best) { best = d; bo = o; found = v.z; }
                }
            }
        }
        return float4(bo, found, 1.0);
    }
    // From a distance field f over content m: mode 0 grow by r, 1 shrink by r, 2 outward linear
    // fall-off over r (1 at the edge), 3 inward rise over r (0 at the edge).
    [[stitchable]] float4 fxJFAShape(coreimage::sample_t f, coreimage::sample_t m, float r, float mode) {
        float d = f.z > 0.0 ? length(f.xy) + 1.0 - f.z : 1e6;    // as from a pixel covered in full
        int md = int(mode + 0.5);
        float v;
        if (md == 0) { v = max(clamp(r - d + 1.0, 0.0, 1.0), m.a); }
        else if (md == 1) { v = min(clamp(d - r, 0.0, 1.0), m.a); }
        else if (md == 2) { v = max(clamp(1.0 - (d - 0.5) / r, 0.0, 1.0), m.a); }
        else { v = min(clamp((d - 0.5) / r, 0.0, 1.0), m.a); }
        return float4(clamp(v, 0.0, 1.0));
    }
    [[stitchable]] float4 fxRange(coreimage::sample_t m, float g) { return float4(pow(clamp(m.a, 0.0, 1.0), g)); }
    [[stitchable]] float4 fxNoise(coreimage::sample_t m, coreimage::sample_t n, float amount) {
        return float4(clamp(m.a * (1.0 - amount * n.r), 0.0, 1.0));
    }

    // A gradient glow: the glow's strength picks the colour (outer: 1 = at the edge = gradient start).
    [[stitchable]] float4 fxGradientMap(coreimage::sampler m, coreimage::sampler lut, float flip) {
        float a = clamp(m.sample(m.coord()).a, 0.0, 1.0);
        float t = flip > 0.5 ? 1.0 - a : a;
        float n = lut.size().x;
        float4 c = lut.sample(lut.transform(float2(t * (n - 1.0) + 0.5, 0.5)));
        return c * a;
    }

    // Bevel shading from a height map h (0…1, ×k px). light = (x, y, z) unit vector (y up).
    // which 0 = highlight amount, 1 = shadow amount.
    [[stitchable]] float4 fxBevel(coreimage::sampler h, float3 light, float k, float which, coreimage::destination dest) {
        float2 p = dest.coord();
        float l = h.sample(h.transform(p + float2(-1.0, 0.0))).a;
        float r = h.sample(h.transform(p + float2(1.0, 0.0))).a;
        float d = h.sample(h.transform(p + float2(0.0, -1.0))).a;
        float u = h.sample(h.transform(p + float2(0.0, 1.0))).a;
        float3 n = normalize(float3(-(r - l) * 0.5 * k, -(u - d) * 0.5 * k, 1.0));
        float flat = light.z;
        float v = dot(n, light);
        float hi = clamp((v - flat) / max(1.0 - flat, 1e-3), 0.0, 1.0);
        float sh = clamp((flat - v) / max(flat, 1e-3), 0.0, 1.0);
        return float4(which < 0.5 ? hi : sh);
    }

    // A contour: the mask's value through a 256-entry curve. `support` keeps it 0 where the
    // effect never reached (else a contour starting high would fill the whole region).
    [[stitchable]] float4 fxContour(coreimage::sampler m, coreimage::sampler lut, float support) {
        float a = clamp(m.sample(m.coord()).a, 0.0, 1.0);
        float n = lut.size().x;
        float v = lut.sample(lut.transform(float2(a * (n - 1.0) + 0.5, 0.5))).r;
        if (support > 0.5) { v *= smoothstep(0.0, 0.004, a); }
        return float4(clamp(v, 0.0, 1.0));
    }
    // Satin: the difference of two offset copies.
    [[stitchable]] float4 fxAbsDiff(coreimage::sample_t a, coreimage::sample_t b) { return float4(clamp(abs(a.a - b.a), 0.0, 1.0)); }
    // A bump texture added to a height map: (luminance − ½) × amount.
    [[stitchable]] float4 fxTexAdd(coreimage::sample_t h, coreimage::sample_t t, float amount) {
        float l = t.a > 0.0 ? dot(t.rgb / t.a, float3(0.3, 0.59, 0.11)) : 0.5;
        return float4(h.a + (l - 0.5) * amount);
    }
    // Shape Burst: a gradient across a stroke's width from distance fields outside (fo) and
    // inside (fi) the shape. mode 0 outside, 1 inside, 2 centre. The colour is premultiplied.
    [[stitchable]] float4 fxShapeBurst(coreimage::sampler fo, coreimage::sampler fi, coreimage::sampler lut, float w, float mode, float reverse) {
        float4 a = fo.sample(fo.coord()), b = fi.sample(fi.coord());
        float dOut = a.z > 0.0 ? length(a.xy) : 0.0;
        float dIn = b.z > 0.0 ? length(b.xy) : 0.0;
        int md = int(mode + 0.5);
        float t;
        if (md == 0) { t = dOut / max(w, 1e-3); }
        else if (md == 1) { t = dIn / max(w, 1e-3); }
        else { t = max(dOut, dIn) / max(w * 0.5, 1e-3); }
        t = clamp(t, 0.0, 1.0);
        if (reverse > 0.5) { t = 1.0 - t; }
        float n = lut.size().x;
        return lut.sample(lut.transform(float2(t * (n - 1.0) + 0.5, 0.5)));
    }
    // Bevel shading with a Gloss Contour: the light's angle to the surface goes through the curve.
    [[stitchable]] float4 fxBevelGloss(coreimage::sampler h, coreimage::sampler lut, float3 light, float k, float which, coreimage::destination dest) {
        float2 p = dest.coord();
        float l = h.sample(h.transform(p + float2(-1.0, 0.0))).a;
        float r = h.sample(h.transform(p + float2(1.0, 0.0))).a;
        float d = h.sample(h.transform(p + float2(0.0, -1.0))).a;
        float u = h.sample(h.transform(p + float2(0.0, 1.0))).a;
        float3 n = normalize(float3(-(r - l) * 0.5 * k, -(u - d) * 0.5 * k, 1.0));
        float nn = lut.size().x;
        float v = lut.sample(lut.transform(float2(clamp(dot(n, light), 0.0, 1.0) * (nn - 1.0) + 0.5, 0.5))).r;
        float flat = lut.sample(lut.transform(float2(clamp(light.z, 0.0, 1.0) * (nn - 1.0) + 0.5, 0.5))).r;
        float hi = clamp((v - flat) / max(1.0 - flat, 1e-3), 0.0, 1.0);
        float sh = clamp((flat - v) / max(flat, 1e-3), 0.0, 1.0);
        return float4(which < 0.5 ? hi : sh);
    }

    // Blend If: the weight of each pixel from this layer's and the underlying sRGB numbers.
    // Each range is (black low, black high, white low, white high), 0…1.
    static float bifW(float v, float4 r) {
        if (v < r.x) { return 0.0; }
        if (v < r.y) { return (v - r.x) / max(r.y - r.x, 1e-6); }
        if (v <= r.z) { return 1.0; }
        if (v < r.w) { return (r.w - v) / max(r.w - r.z, 1e-6); }
        return 0.0;
    }
    [[stitchable]] float4 fxBlendIf(coreimage::sample_t src, coreimage::sample_t dst,
                                    float4 gt, float4 gu, float4 rt, float4 ru, float4 grt, float4 gru, float4 bt, float4 bu) {
        float3 t = src.a > 0.0 ? src.rgb / src.a : float3(0.0);
        float3 u = dst.a > 0.0 ? dst.rgb / dst.a : float3(0.0);
        float gT = dot(t, float3(0.3, 0.59, 0.11)), gU = dot(u, float3(0.3, 0.59, 0.11));
        float w = bifW(gT, gt) * bifW(gU, gu) * bifW(t.r, rt) * bifW(u.r, ru) * bifW(t.g, grt) * bifW(u.g, gru) * bifW(t.b, bt) * bifW(u.b, bu);
        return float4(w, w, w, 1.0);
    }
    """

    nonisolated(unsafe) private static var compiled: [String: CIKernel] = [:]
    private static let lock = NSLock()

    /// Each kernel from its own tagged copy of the source (see `DocKernels.kernel`).
    static func kernel(_ name: String) -> CIKernel {
        lock.lock(); defer { lock.unlock() }
        if let k = compiled[name] { return k }
        do {
            let ks = try CIKernel.kernels(withMetalString: "// photon fx kernel: \(name)\n" + source)
            guard let k = ks.first(where: { $0.name == name }) else { fatalError("No kernel named \(name)") }
            compiled[name] = k
            return k
        } catch {
            fatalError("Layer style kernels failed to compile: \(error)")
        }
    }

    static func color(_ name: String) -> CIColorKernel { kernel(name) as! CIColorKernel }

    static func apply(_ name: String, _ ext: CGRect, _ args: [Any]) -> CIImage {
        color(name).apply(extent: ext, arguments: args) ?? CIImage.empty()
    }
}

/// A layer's styles, rendered, in their compositing groups.
struct StyleStack {
    var behind: [DocumentRenderPass.StyleImage] = []
    var interior: [DocumentRenderPass.StyleImage] = []
    var top: [DocumentRenderPass.StyleImage] = []
    var isEmpty: Bool { behind.isEmpty && interior.isEmpty && top.isEmpty }
    var overContent: [DocumentRenderPass.StyleImage] { interior + top }

    /// Every style image × a grey mask (Layer / Vector Mask Hides Effects).
    func masked(by m: CIImage) -> StyleStack {
        func f(_ l: [DocumentRenderPass.StyleImage]) -> [DocumentRenderPass.StyleImage] {
            l.map { .init(image: DocKernels.scale($0.image, by: m), blend: $0.blend, opacity: $0.opacity) }
        }
        return StyleStack(behind: f(behind), interior: f(interior), top: f(top))
    }

    /// The interior effects as they are where the layer is fully opaque. They colour the layer's pixels whole, and the
    /// layer's transparency then fades both together: laid over an already faded layer, its own colour showed through.
    func interior(within shape: CIImage) -> [DocumentRenderPass.StyleImage] {
        interior.map { .init(image: FXKernels.apply("fxWithin", $0.image.extent, [$0.image, shape]), blend: $0.blend, opacity: $0.opacity) }
    }
}

extension DocumentRenderPass {
    // MARK: Compositing a layer with its styles

    /// Composites styles onto `a` at their own blend and opacity (× `k`), a text layer's Normal ones in the text's gamma.
    func applyStyles(_ list: [StyleImage], onto a: CIImage, opacity k: Double = 1, asText: Bool = false) -> CIImage {
        var out = a
        for st in list where st.opacity * k > 0 {
            if asText, st.blend == .normal {
                out = DocKernels.blendText(st.image, onto: out, opacity: st.opacity * k, mask: nil, gamma: blending.textGamma, extent: canvas)
                continue
            }
            out = DocKernels.blend(st.image, onto: out, mode: st.blend, opacity: st.opacity * k, lab: isLab, light: isLight, extent: canvas)
        }
        return out
    }

    /// Blend If's weight for a layer's content over `below` (grey, canvas extent), nil when off.
    func blendIfMask(_ l: DocLayer, _ content: CIImage, below: CIImage) -> CIImage? {
        guard let b = l.blendIf, !b.isDefault else { return nil }
        return plane != nil ? inkBlendIf(l, b, content, below) : blendIfWeight(b, content, below: below)
    }

    func blendIfWeight(_ b: BlendIf, _ content: CIImage, below: CIImage) -> CIImage? {
        func v(_ r: BlendIfRange) -> CIVector {
            CIVector(x: r.blackLow / 255, y: r.blackHigh / 255, z: r.whiteLow / 255, w: r.whiteHigh / 255)
        }
        return FXKernels.apply("fxBlendIf", canvas, [content, below, v(b.gray.this), v(b.gray.underlying), v(b.red.this), v(b.red.underlying),
                                                     v(b.green.this), v(b.green.underlying), v(b.blue.this), v(b.blue.underlying)])
    }

    // MARK: Rendering the styles

    /// The layer's active styles from its masked content (encoded premultiplied, canvas extent).
    /// `footprint` bounds the content's pixels (canvas at scale, y up).
    func styleStack(_ l: DocLayer, _ masked: CIImage, footprint: CGRect, below acc: CIImage) -> StyleStack {
        var stack = StyleStack()
        let active = l.activeStyles
        guard !active.isEmpty else { return stack }
        let fp = footprint.intersection(canvas)
        guard !fp.isNull, !fp.isEmpty else { return stack }

        // what the alpha depends on, for the cache (nil: a mask reads the composite below)
        var alphaKey: Int?
        let readsBelow = l.mask.map { $0.enabled && DocumentMasks.readsImage($0.mask) && !(isImageLayer(l) && $0.linked) } ?? false
        if !readsBelow {
            var h = Hasher()
            cache.hashContent(l, into: &h)
            h.combine(l.mask); h.combine(l.vectorMask); h.combine(s); h.combine(doc.canvas); h.combine(l.fill >= 1)   // outside stroke and knockout differ below 100%
            h.combine(l.advancedBlending)   // Transparency Shapes Layer, masks that hide effects
            alphaKey = h.finalize()
        }

        let box = styleBox(l)
        let strokeReach = active.filter { $0.kind == .stroke }.map(\.reach).max() ?? 0
        for st in active.sorted(by: { $0.kind.stackOrder < $1.kind.stackOrder }).map(numbers) {
            var reach = st.reach
            if case .bevel(let b) = st, b.style == .strokeEmboss { reach += strokeReach + b.size + b.soften }
            let roi = fp.insetBy(dx: -CGFloat(reach) * s - 2, dy: -CGFloat(reach) * s - 2).intersection(canvas).integral
            guard !roi.isEmpty else { continue }
            // over the whole region (not just the content's bounds), so grows have room to grow
            let A = FXKernels.apply("fxAlpha", roi, [masked.cropped(to: fp)])
            var key: NSString?
            if let alphaKey {
                var h = Hasher()
                h.combine("fx"); h.combine(alphaKey); h.combine(st); h.combine(roi.minX); h.combine(roi.minY)
                h.combine(roi.width); h.combine(roi.height); h.combine(box.minX); h.combine(box.minY); h.combine(box.width); h.combine(box.height)
                h.combine(doc.globalLightAngle); h.combine(doc.globalLightAltitude)
                // Stroke Emboss embosses the layer's stroke
                if case .bevel(let b) = st, b.style == .strokeEmboss { h.combine(active.filter { $0.kind == .stroke }) }
                key = "fx-\(h.finalize())" as NSString
            }
            for (i, part) in render(st, A, l: l, roi: roi, box: box).enumerated() {
                var img = part.image
                if let key {
                    let k = "\(key)-\(i)" as NSString
                    if let hit = cache.drawn.object(forKey: k) { img = hit.image } else {
                        let (m, cost) = DocumentRenderCache.materialize(img.cropped(to: roi), context: DocumentRenderer.context)
                        if cost > 0 { cache.drawn.setObject(.init(m), forKey: k, cost: cost); cache.countDraw() }
                        img = m
                    }
                }
                let out = StyleImage(image: img.cropped(to: roi), blend: part.blend, opacity: part.opacity)
                switch part.group {
                case .behind: stack.behind.append(out)
                case .interior: stack.interior.append(out)
                case .top: stack.top.append(out)
                }
            }
        }
        return stack
    }

    // Blend If and the styles (Photoshop): Blend If belongs to the blend of the layer's own
    // pixels, like its blend mode, so it never reaches the exterior effects (Drop Shadow, Outer
    // Glow) or Stroke and Bevel; the interior effects follow it only when Blend Interior Effects
    // as Group merges them into the pixels first (`DocumentRenderPass.place`). This Layer always
    // tests the layer's own pixels, Underlying what the layer blends onto.

    private func isImageLayer(_ l: DocLayer) -> Bool { if case .image = l.content { return true }; return false }

    /// What "Align with Layer" spans: the layer's bounds (canvas at scale, y up), or the canvas.
    func styleBox(_ l: DocLayer) -> CGRect {
        guard let b = DocumentRenderer.bounds(of: l, in: doc) else { return canvas }
        let H = CGFloat(doc.canvas.height)
        return CGRect(x: b.minX * s, y: (H - b.maxY) * s, width: b.width * s, height: b.height * s)
    }

    enum FXGroup { case behind, interior, top }
    struct FXPart { var image: CIImage; var blend: BlendMode; var opacity: Double; var group: FXGroup }

    /// One style's images (most styles have one; Bevel has its highlight and its shadow).
    func render(_ st: LayerStyle, _ A: CIImage, l: DocLayer, roi: CGRect, box: CGRect) -> [FXPart] {
        let k = Double(s)
        switch st {
        case .dropShadow(let d):
            let ang = (d.useGlobalLight ? doc.globalLightAngle : d.angle) * .pi / 180
            // light comes from `angle`, so the shadow falls the other way (y up)
            let dx = -cos(ang) * d.distance * k, dy = -sin(ang) * d.distance * k
            var m = spreadBlur(A, size: d.size * k, spread: d.spread, roi: roi)
            m = contoured(m, d.contour, antiAlias: d.antiAlias, roi: roi)
            m = m.transformed(by: CGAffineTransform(translationX: dx, y: dy)).cropped(to: roi)
            if d.noise > 0 { m = noise(m, d.noise, roi) }
            if d.knocksOut, l.fill < 1 { m = FXKernels.apply("fxCut", roi, [m, A]) }
            return [FXPart(image: DocKernels.tint(m, d.color), blend: d.blend, opacity: d.opacity, group: .behind)]

        case .innerShadow(let d):
            let ang = (d.useGlobalLight ? doc.globalLightAngle : d.angle) * .pi / 180
            let dx = -cos(ang) * d.distance * k, dy = -sin(ang) * d.distance * k
            // the inverted alpha (1 all around the content: the region reaches size + distance past it)
            let inv = FXKernels.apply("fxInvert", roi, [A])
            var m = spreadBlur(inv, size: d.size * k, spread: d.spread, roi: roi)
            m = contoured(m, d.contour, antiAlias: d.antiAlias, roi: roi)
            m = m.transformed(by: CGAffineTransform(translationX: dx, y: dy)).cropped(to: roi)
            if d.noise > 0 { m = noise(m, d.noise, roi) }
            m = FXKernels.apply("fxMul", roi, [m, A])
            return [FXPart(image: DocKernels.tint(m, d.color), blend: d.blend, opacity: d.opacity, group: .interior)]

        case .outerGlow(let g):
            var m = glow(A, g, size: g.size * k, roi: roi)
            m = FXKernels.apply("fxCut", roi, [m, A])
            if g.noise > 0 { m = noise(m, g.noise, roi) }
            return [FXPart(image: glowColor(m, g, outer: true, roi: roi), blend: g.blend, opacity: g.opacity, group: .behind)]

        case .innerGlow(let g):
            let inv = FXKernels.apply("fxInvert", roi, [A])
            var m = glow(inv, g, size: g.size * k, roi: roi)
            if g.source == .center { m = FXKernels.apply("fxInvert", roi, [m]) }
            m = FXKernels.apply("fxMul", roi, [m, A])
            if g.noise > 0 { m = noise(m, g.noise, roi) }
            return [FXPart(image: glowColor(m, g, outer: false, roi: roi), blend: g.blend, opacity: g.opacity, group: .interior)]

        case .stroke(let st):
            let w = st.width * k
            guard w > 0 else { return [] }
            let ring: CIImage
            let group: FXGroup
            switch st.position {
            case .outside:
                // under the content: at Fill 100% the ring runs right under its anti-aliased edge,
                // so no seam of what's below shows between them
                let grown = morph(A, w, max: true, roi: roi)
                ring = l.fill >= 1 ? grown : FXKernels.apply("fxCut", roi, [grown, A])
                group = .behind
            case .inside:
                ring = FXKernels.apply("fxCut", roi, [A, morph(A, w, max: false, roi: roi)])
                group = .top
            case .center:
                ring = FXKernels.apply("fxCut", roi, [morph(A, w / 2, max: true, roi: roi), morph(A, w / 2, max: false, roi: roi)])
                group = .top
            }
            let img: CIImage
            switch st.fillType {
            case .gradient where st.shapeBurst:
                let g = st.gradient ?? GradientFill()
                let lut = LayerRaster.gradientLUT(g)
                let reach = w + 2
                let fo = distance(A, inside: false, reach: reach, roi: roi), fi = distance(A, inside: true, reach: reach, roi: roi)
                let mode: Double = switch st.position { case .outside: 0; case .inside: 1; case .center: 2 }
                let burst = FXKernels.kernel("fxShapeBurst").apply(extent: roi, roiCallback: { i, r in i == 2 ? lut.extent : r },
                                                                   arguments: [fo, fi, lut, w, mode, g.reverse ? 1.0 : 0.0]) ?? CIImage.empty()
                img = DocKernels.scale(burst, by: ring)
            case .gradient:
                let g = st.gradient ?? GradientFill()
                img = DocKernels.scale(LayerRaster.gradient(g, box: st.alignWithLayer ? box : canvas, extent: roi), by: ring)
            case .pattern:
                guard let p = st.pattern, let pat = patternImage(p, box: box, roi: roi) else { return [] }
                img = DocKernels.scale(pat, by: ring)
            case .color:
                img = DocKernels.tint(ring, st.color)
            }
            return [FXPart(image: img, blend: st.blend, opacity: st.opacity, group: group)]

        case .colorOverlay(let o):
            return [FXPart(image: DocKernels.tint(A, o.color), blend: o.blend, opacity: o.opacity, group: .interior)]

        case .gradientOverlay(let o):
            let g = LayerRaster.gradient(o.gradient, box: o.alignWithLayer ? box : canvas, extent: roi)
            return [FXPart(image: DocKernels.scale(g, by: A), blend: o.blend, opacity: o.opacity, group: .interior)]

        case .bevel(let b):
            if b.style == .strokeEmboss {
                // embosses the stroke's ring (nothing without a stroke, as in Photoshop)
                guard let sx = l.activeStyles.lazy.compactMap({ if case .stroke(let x) = $0 { x } else { nil } }).first, sx.width > 0 else { return [] }
                let w = sx.width * k
                let shape: CIImage = switch sx.position {
                case .outside: morph(A, w, max: true, roi: roi)
                case .inside: A
                case .center: morph(A, w / 2, max: true, roi: roi)
                }
                let core: CIImage = switch sx.position {
                case .outside: A
                case .inside: morph(A, w, max: false, roi: roi)
                case .center: morph(A, w / 2, max: false, roi: roi)
                }
                let ring = FXKernels.apply("fxCut", roi, [shape, core])
                return bevel(b, shape, roi: roi, box: box, area: ring)
            }
            return bevel(b, A, roi: roi, box: box)

        case .satin(let x):
            let ang = x.angle * .pi / 180
            let dx = cos(ang) * x.distance * k, dy = sin(ang) * x.distance * k
            var b = A.cropped(to: roi)
            let sigma = x.size * k / 2
            if sigma > 0.01 { b = b.clampedToExtent().applyingGaussianBlur(sigma: sigma).cropped(to: roi) }
            let a1 = b.transformed(by: CGAffineTransform(translationX: dx, y: dy)).cropped(to: roi)
            let a2 = b.transformed(by: CGAffineTransform(translationX: -dx, y: -dy)).cropped(to: roi)
            var m = FXKernels.apply("fxAbsDiff", roi, [a1, a2])
            m = contoured(m, x.contour, antiAlias: x.antiAlias, roi: roi, support: false)
            if x.invert { m = FXKernels.apply("fxInvert", roi, [m]) }
            m = FXKernels.apply("fxMul", roi, [m, A])
            return [FXPart(image: DocKernels.tint(m, x.color), blend: x.blend, opacity: x.opacity, group: .interior)]

        case .patternOverlay(let o):
            guard let pat = patternImage(o.pattern, box: box, roi: roi) else { return [] }
            return [FXPart(image: DocKernels.scale(pat, by: A), blend: o.blend, opacity: o.opacity, group: .interior)]
        }
    }

    /// A pattern tiled over `roi`, starting at the layer box's top-left when linked (else the
    /// canvas's), plus its offset, as `PatternTiles.image` lays it.
    func patternImage(_ p: PatternFill, box: CGRect, roi: CGRect) -> CIImage? {
        let own = ownTile(p)
        guard let tile = own ?? PatternTiles.tile(p, assets: r.package.assetsDirectory) else { return nil }
        let origin = p.linked ? box : canvas
        let th = CGFloat(tile.height)
        let q = CGFloat(p.scale / 100) * s
        let a = CGFloat(p.angle * .pi / 180)
        let M = CGAffineTransform(a: 1, b: 0, c: 0, d: -1, tx: 0, ty: th)
            .concatenating(CGAffineTransform(scaleX: q, y: q))
            .concatenating(CGAffineTransform(rotationAngle: -a))
            .concatenating(CGAffineTransform(translationX: CGFloat(p.offsetX) * s, y: CGFloat(p.offsetY) * s))
            .concatenating(CGAffineTransform(a: 1, b: 0, c: 0, d: -1, tx: origin.minX, ty: origin.maxY))
        let t = NSAffineTransform()
        t.transformStruct = NSAffineTransformStruct(m11: M.a, m12: M.b, m21: M.c, m22: M.d, tX: M.tx, tY: M.ty)
        let tiled = PatternTiles.encoded(tile).applyingFilter("CIAffineTile", parameters: [kCIInputTransformKey: t]).cropped(to: roi)
        return own == nil ? fromDrawn(tiled) : tiled
    }

    /// `m` through a contour (unchanged for Linear).
    func contoured(_ m: CIImage, _ c: StyleContour, antiAlias: Bool, roi: CGRect, support: Bool = true) -> CIImage {
        guard !c.isLinear else { return m }
        let lut = c.lut(antiAlias: antiAlias)
        return FXKernels.kernel("fxContour").apply(extent: roi, roiCallback: { i, r in i == 0 ? r : lut.extent },
                                                   arguments: [m, lut, support ? 1.0 : 0.0]) ?? m
    }

    // MARK: Building blocks

    /// A shape's blur, in place on every macOS. On macOS 26 a small blur that meets its own unblurred
    /// shape in one kernel (a shadow cut out by its layer, a Softer glow, a Smooth outer bevel) came out
    /// a few pixels off while the shape ended at its region; over endless transparency it doesn't.
    private func blur(_ m: CIImage, _ sigma: Double, roi: CGRect) -> CIImage {
        m.cropped(to: roi).composited(over: CIImage(color: CIColor(red: 0, green: 0, blue: 0, alpha: 0)))
            .applyingGaussianBlur(sigma: sigma).cropped(to: roi)
    }

    /// Photoshop's Spread/Choke + Size: a hard grow of size × spread, then a blur over the rest.
    private func spreadBlur(_ m: CIImage, size: Double, spread: Double, roi: CGRect) -> CIImage {
        let sp = min(max(spread, 0), 100) / 100
        var out = m.cropped(to: roi)
        if size * sp > 0.01 { out = morph(out, size * sp, max: true, roi: roi) }
        let sigma = size * (1 - sp) / 2
        if sigma > 0.01 { out = blur(out, sigma, roi: roi) }
        return out
    }

    /// Glow strength around (outer) or inside (inner, from the inverted alpha) the edge.
    private func glow(_ m: CIImage, _ g: StyleGlow, size: Double, roi: CGRect) -> CIImage {
        var out: CIImage
        if g.technique == .precise {
            // a linear fall-off over the distance from the edge (crisp at corners): the average of
            // several grows of the grown shape
            let sp = min(max(g.spread, 0), 100) / 100
            let base = size * sp > 0.01 ? morph(m.cropped(to: roi), size * sp, max: true, roi: roi) : m.cropped(to: roi)
            out = ramp(base, length: size * (1 - sp), outward: true, roi: roi)
        } else {
            out = spreadBlur(m, size: size, spread: g.spread, roi: roi)
            // the blurred edge sits at 50%; a glow starts full at the edge
            out = FXKernels.apply("fxRemap", roi, [out, 2.0, 0.0, 0.0])
        }
        if abs(g.range - 50) > 0.5 {
            out = FXKernels.apply("fxRange", roi, [out, 50 / max(g.range, 1)])
        }
        return contoured(out, g.contour, antiAlias: g.antiAlias, roi: roi)
    }

    private func glowColor(_ m: CIImage, _ g: StyleGlow, outer: Bool, roi: CGRect) -> CIImage {
        guard let grad = g.gradient else { return DocKernels.tint(m, g.color) }
        let lut = LayerRaster.gradientLUT(grad)
        return FXKernels.kernel("fxGradientMap").apply(extent: roi, roiCallback: { i, r in i == 0 ? r : lut.extent },
                                                        arguments: [m, lut, outer ? 1.0 : 0.0]) ?? m
    }

    /// The average of `n` grows (or shrinks) of `m` by length·i/n: 1 at the edge falling
    /// linearly to 0 at `length` away from it.
    private func ramp(_ m: CIImage, length: Double, outward: Bool, roi: CGRect) -> CIImage {
        guard length > 0.5 else { return m }
        let field = distance(m, inside: !outward, reach: length + 2, roi: roi)
        return FXKernels.apply("fxJFAShape", roi, [field, m, length, outward ? 2.0 : 3.0])
    }

    /// Circular grow or shrink by `r` px, smooth and anti-aliased: from a distance field (jump
    /// flooding), so it's exact at any radius. Outside `roi` counts as empty.
    func morph(_ m: CIImage, _ r: Double, max grow: Bool, roi: CGRect) -> CIImage {
        guard r > 0.01 else { return m }
        let field = distance(m, inside: !grow, reach: r + 2, roi: roi)
        return FXKernels.apply("fxJFAShape", roi, [field, m, r, grow ? 0.0 : 1.0])
    }

    /// Jump flooding: each pixel's offset to the pixel of `m`'s shape whose edge is nearest
    /// (`inside`: of what's outside it), for distances up to `reach`.
    /// (offset x, offset y, that pixel's cover or 0 for none, 1) in pixels.
    func distance(_ m: CIImage, inside: Bool, reach: Double, roi: CGRect) -> CIImage {
        // worked out over a padded box at the origin: samples past an image's edge read its edge
        // pixels, so the flood needs room around the region
        let pad = CGFloat(reach).rounded(.up) * 2
        let o = CGAffineTransform(translationX: -roi.minX + pad, y: -roi.minY + pad)
        let box = CGRect(origin: .zero, size: CGSize(width: roi.width + 2 * pad, height: roi.height + 2 * pad))
        var f = FXKernels.kernel("fxJFAInit").apply(extent: box, roiCallback: { _, r in r.insetBy(dx: -1, dy: -1) },
                                                    arguments: [m.transformed(by: o), inside ? 1.0 : 0.0]) ?? CIImage.empty()
        var step = 1.0
        while step * 2 < reach { step *= 2 }
        let k = FXKernels.kernel("fxJFAStep")
        var steps: [Double] = []
        while step >= 1 { steps.append(step); step /= 2 }
        steps.append(1)                                   // JFA+1: mends the odd wrong pick
        for st in steps {
            let src = f
            f = k.apply(extent: box, roiCallback: { _, r in r.insetBy(dx: -CGFloat(st), dy: -CGFloat(st)) }, arguments: [src, st]) ?? f
        }
        return f.transformed(by: o.inverted()).cropped(to: roi)
    }

    private func noise(_ m: CIImage, _ amount: Double, _ roi: CGRect) -> CIImage {
        guard let rnd = CIFilter(name: "CIRandomGenerator")?.outputImage else { return m }
        return FXKernels.apply("fxNoise", roi, [m, rnd.cropped(to: roi), min(max(amount, 0), 1)])
    }

    // MARK: Bevel & Emboss

    /// `area`: where the shading shows (Stroke Emboss: the stroke's ring), nil = by style.
    private func bevel(_ b: StyleBevel, _ A: CIImage, roi: CGRect, box: CGRect, area: CIImage? = nil) -> [FXPart] {
        let k = Double(s)
        let size = max(b.size * k, 0.5)
        // g: 0.5 at the edge, 1 at `size` inside, 0 at `size` outside
        var g: CIImage
        switch b.technique {
        case .smooth:
            g = blur(A, size / 2, roi: roi)
        case .chiselHard, .chiselSoft:
            let inner = ramp(A, length: size, outward: false, roi: roi)
            let outer = ramp(A, length: size, outward: true, roi: roi)
            // inner shrink average: 0 at the edge rising to 1 at `size` inside; outer grow
            // average: 1 at the edge falling to 0 at `size` outside. Their mean is g.
            g = FXKernels.apply("fxRemap", roi, [FXKernels.apply("fxAdd", roi, [inner, outer]), 0.5, 0.0, 0.0])
            if b.technique == .chiselSoft { g = blur(g, max(size / 8, 0.5), roi: roi) }
        }
        // height map 0…1 per style
        var h: CIImage
        switch b.style {
        case .innerBevel, .strokeEmboss: h = FXKernels.apply("fxRemap", roi, [g, 2.0, -1.0, 0.0])
        case .outerBevel: h = FXKernels.apply("fxRemap", roi, [g, 2.0, 0.0, 0.0])
        case .emboss: h = g
        case .pillowEmboss: h = FXKernels.apply("fxRemap", roi, [g, 1.0, 0.0, 1.0])
        }
        // Elements ▸ Contour: the profile across the bevel; Range stretches (low) or squeezes it
        if b.contourEnabled, !b.contour.isLinear || abs(b.contourRange - 50) > 0.5 {
            let r = min(max(b.contourRange, 1), 100) / 100
            if abs(r - 0.5) > 0.005 { h = FXKernels.apply("fxRemap", roi, [h, 0.5 / r, 0.0, 0.0]) }
            h = contoured(h, b.contour, antiAlias: b.contourAntiAlias, roi: roi, support: false)
        }
        let span: Double = b.style == .emboss ? 2 * size : size
        let depth = min(max(b.depth, 1), 1000) / 100
        let kz = span * depth * (b.up ? 1 : -1)
        // Elements ▸ Texture: the pattern's brightness bumps the surface, a few px at 100%
        if b.textureEnabled, abs(b.textureDepth) > 0.5, abs(kz) > 1e-3, let tex = patternImage(b.texture, box: box, roi: roi) {
            let bump = 4 * k * b.textureDepth / 100 * (b.textureInvert ? -1 : 1) * (b.up ? 1 : -1)
            h = FXKernels.apply("fxTexAdd", roi, [h, tex, bump / kz])
        }
        let ang = (b.useGlobalLight ? doc.globalLightAngle : b.angle) * .pi / 180
        let alt = min(max(b.useGlobalLight ? doc.globalLightAltitude : b.altitude, 0), 90) * .pi / 180
        let light = CIVector(x: cos(ang) * cos(alt), y: sin(ang) * cos(alt), z: sin(alt))
        let hm = h.clampedToExtent()
        let gloss = b.glossContour.isLinear ? nil : b.glossContour.lut(antiAlias: b.glossAntiAlias)
        func shade(_ which: Double) -> CIImage {
            var m: CIImage
            if let gloss {
                m = FXKernels.kernel("fxBevelGloss").apply(extent: roi, roiCallback: { i, r in i == 1 ? gloss.extent : r.insetBy(dx: -2, dy: -2) },
                                                          arguments: [hm, gloss, light, kz, which]) ?? CIImage.empty()
            } else {
                m = FXKernels.kernel("fxBevel").apply(extent: roi, roiCallback: { _, r in r.insetBy(dx: -2, dy: -2) },
                                                     arguments: [hm, light, kz, which]) ?? CIImage.empty()
            }
            if b.soften > 0 { m = m.clampedToExtent().applyingGaussianBlur(sigma: b.soften * k / 2).cropped(to: roi) }
            if let area { return FXKernels.apply("fxMul", roi, [m, area]) }
            switch b.style {
            case .innerBevel, .strokeEmboss: m = FXKernels.apply("fxMul", roi, [m, A])
            case .outerBevel: m = FXKernels.apply("fxCut", roi, [m, A])
            case .emboss, .pillowEmboss: break
            }
            return m
        }
        return [
            FXPart(image: DocKernels.tint(shade(1), b.shadowColor), blend: b.shadowBlend, opacity: b.shadowOpacity, group: .top),
            FXPart(image: DocKernels.tint(shade(0), b.highlightColor), blend: b.highlightBlend, opacity: b.highlightOpacity, group: .top),
        ]
    }
}
