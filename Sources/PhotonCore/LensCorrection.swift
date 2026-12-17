import CoreGraphics
import CoreImage
import Foundation

/// Filter ▸ Lens Correction, as a smart filter: Photoshop's Custom tab (Remove Distortion, the three
/// fringe fixes, Vignette, Vertical / Horizontal Perspective, Angle, Scale) and its Edge setting.
/// There is no lens-profile database, so the Auto Correction tab's profiles aren't offered.
///
/// One pass, read backwards from each output pixel: undo Scale, Angle and the perspective, then the
/// lens's own barrel / pincushion (the same radial model as Lightroom mode's Lens Corrections). The
/// red, green and blue channels are read at slightly different sizes (the fringe fixes), the
/// vignette is undone where the pixel sat on the sensor, and what falls outside the layer is
/// filled as Edge says. Positions are measured from the layer's centre in units of its
/// half-diagonal, so a preview proxy and the full-size export match.
public enum LensCorrection {
    /// Strongest perspective (at ±100): the projective term at the half-diagonal.
    static let maxPerspective = 0.6
    /// Strongest fringe fix (at ±100): how much one channel is resized, as a fraction.
    static let maxFringe = 0.004

    public enum Edge: Int { case extend = 0, transparent, black, white }

    /// The settings as the kernel takes them.
    struct Model {
        var k = 0.0                       // radial distortion (Lens.coefficient)
        var channels = SIMD3<Double>(1, 1, 1)
        var perspective = SIMD2<Double>(0, 0)   // x (horizontal), y (vertical)
        var angle = 0.0                   // radians, clockwise
        var scale = 1.0
        var vignette = 0.0                // stops at the corners
        var midpoint = 50.0
        var edge = Edge.transparent

        init(_ f: SmartFilter) {
            k = Lens.coefficient(f.value("distortion"))
            let m = maxFringe / 100
            channels = SIMD3(1 + f.value("redcyan") * m, 1 + f.value("greenmagenta") * m, 1 + f.value("blueyellow") * m)
            // negative Vertical straightens verticals that lean in at the top (a camera tilted up)
            perspective = SIMD2(f.value("horizontal") / 100 * maxPerspective, -f.value("vertical") / 100 * maxPerspective)
            angle = f.value("angle") * .pi / 180
            scale = max(f.value("scale"), 1) / 100
            vignette = min(100, max(-100, f.value("vignette"))) / 100 * Lens.maxStops
            midpoint = f.value("midpoint")
            edge = Edge(rawValue: Int(f.value("edge").rounded())) ?? .transparent
        }

        var isIdentity: Bool {
            k == 0 && channels == SIMD3(1, 1, 1) && perspective == .zero && angle.truncatingRemainder(dividingBy: 2 * .pi) == 0
                && scale == 1 && vignette == 0
        }

        /// Output position → where the lens put it (before the fringe fixes), both normalised.
        func source(_ u0: SIMD2<Double>) -> SIMD2<Double> {
            var u = u0 / scale
            let c = cos(angle), s = sin(angle)
            u = SIMD2(c * u.x - s * u.y, s * u.x + c * u.y)
            let w = max(1 + perspective.x * u.x + perspective.y * u.y, 0.05)
            u /= w
            return u * (1 + k * (u.x * u.x + u.y * u.y))
        }
    }

    static func apply(_ f: SmartFilter, _ img: CIImage, _ ctx: SmartFilterContext) -> CIImage {
        let m = Model(f)
        let b = ctx.bounds
        guard !m.isIdentity, b.width >= 2, b.height >= 2 else { return img }
        let centre = SIMD2(Double(b.midX), Double(b.midY))
        let R = hypot(Double(b.width), Double(b.height)) / 2
        let lo = m.channels.min(), hi = m.channels.max()
        let roi: CIKernelROICallback = { _, r in
            var box = CGRect.null
            let n = 8
            for j in 0...n {
                for i in 0...n {
                    let p = SIMD2(Double(r.minX) + Double(r.width) * Double(i) / Double(n),
                                  Double(r.minY) + Double(r.height) * Double(j) / Double(n))
                    let q = m.source((p - centre) / R)
                    for c in [lo, hi] {
                        let s = centre + q * c * R
                        box = box.union(CGRect(x: s.x, y: s.y, width: 0, height: 0))
                    }
                }
            }
            let margin = 4 + 0.03 * max(box.width, box.height)
            return box.insetBy(dx: -margin, dy: -margin).intersection(b.insetBy(dx: -4, dy: -4))
        }
        let rot = CIVector(x: CGFloat(cos(m.angle)), y: CGFloat(sin(m.angle)))
        let out = kernel.apply(extent: ctx.extent, roiCallback: roi, arguments: [
            img,
            CIVector(x: CGFloat(centre.x), y: CGFloat(centre.y)), Float(R), Float(m.k),
            CIVector(x: CGFloat(m.channels.x), y: CGFloat(m.channels.y), z: CGFloat(m.channels.z)),
            CIVector(x: CGFloat(m.perspective.x), y: CGFloat(m.perspective.y)), rot, Float(m.scale),
            CIVector(x: CGFloat(m.vignette), y: CGFloat(Lens.vignetteExponent(m.midpoint))),
            Float(m.edge.rawValue), CIVector(cgRect: b),
        ])
        return out?.cropped(to: ctx.extent) ?? img
    }

    nonisolated(unsafe) private static var compiled: CIKernel?
    private static let lock = NSLock()

    static var kernel: CIKernel {
        lock.lock(); defer { lock.unlock() }
        if let k = compiled { return k }
        do {
            let ks = try CIKernel.kernels(withMetalString: source)
            guard let k = ks.first(where: { $0.name == "lensCorrect" }) else { fatalError("No lensCorrect kernel") }
            compiled = k
            return k
        } catch {
            fatalError("Lens Correction kernel failed to compile: \(error)")
        }
    }

    static let source = """
    // photon lens correction kernel
    #include <CoreImage/CoreImage.h>
    using namespace metal;

    static float4 lcCatmull(float t) {
        float t2 = t * t, t3 = t2 * t;
        return float4(-0.5 * t3 + t2 - 0.5 * t, 1.5 * t3 - 2.5 * t2 + 1.0, -1.5 * t3 + 2.0 * t2 + 0.5 * t, 0.5 * t3 - 0.5 * t2);
    }

    // Catmull-Rom bicubic at q, kept within its 2×2 neighbours so edges don't ring. With `extend`
    // the position and its neighbours stay inside the layer (Edge Extension); otherwise outside
    // reads transparent.
    static float4 lcTap(coreimage::sampler src, float2 q, float2 lo, float2 hi, bool extend) {
        if (extend) q = clamp(q, lo, hi);
        float2 p = q - 0.5;
        float2 f = fract(p);
        float2 base = floor(p) + 0.5;
        float4 wx = lcCatmull(f.x), wy = lcCatmull(f.y);
        float4 acc = float4(0.0), mn = float4(1e9), mx = float4(-1e9);
        for (int j = 0; j < 4; j++) {
            float4 row = float4(0.0);
            for (int i = 0; i < 4; i++) {
                float2 t = base + float2(float(i - 1), float(j - 1));
                if (extend) t = clamp(t, lo, hi);
                float4 c = (t.x < lo.x - 0.5 || t.y < lo.y - 0.5 || t.x > hi.x + 0.5 || t.y > hi.y + 0.5)
                    ? float4(0.0) : src.sample(src.transform(t));
                row += c * wx[i];
                if ((i == 1 || i == 2) && (j == 1 || j == 2)) { mn = min(mn, c); mx = max(mx, c); }
            }
            acc += row * wy[j];
        }
        return clamp(acc, mn, mx);
    }

    [[stitchable]] float4 lensCorrect(coreimage::sampler src, float2 centre, float R, float k, float3 ch,
                                      float2 persp, float2 rot, float scale, float2 vig, float mode, float4 bounds,
                                      coreimage::destination dest) {
        float2 u = (dest.coord() - centre) / R / scale;
        u = float2(rot.x * u.x - rot.y * u.y, rot.y * u.x + rot.x * u.y);
        u /= max(1.0 + persp.x * u.x + persp.y * u.y, 0.05);
        u *= 1.0 + k * dot(u, u);
        float2 lo = bounds.xy + 0.5, hi = bounds.xy + bounds.zw - 0.5;
        bool extend = mode < 0.5;
        float4 g = lcTap(src, centre + u * ch.g * R, lo, hi, extend);
        float4 c = g;
        if (ch.r != ch.g) c.r = lcTap(src, centre + u * ch.r * R, lo, hi, extend).r;
        if (ch.b != ch.g) c.b = lcTap(src, centre + u * ch.b * R, lo, hi, extend).b;
        c.rgb = min(c.rgb, float3(c.a));
        // vignette: an exposure change growing towards the corners of the sensor, in linear light
        if (vig.x != 0.0 && c.a > 0.0) {
            float r = min(length(u), 1.0);
            float3 lin = pow(c.rgb / c.a, float3(2.2)) * exp2(vig.x * pow(r, vig.y));
            c.rgb = clamp(pow(lin, float3(1.0 / 2.2)), 0.0, 1.0) * c.a;
        }
        // Black / White Color: fill what lies outside the layer
        if (mode > 1.5) {
            float2 q = centre + u * R;
            float2 inside = smoothstep(bounds.xy - 0.5, bounds.xy + 0.5, q) * (1.0 - smoothstep(bounds.xy + bounds.zw - 0.5, bounds.xy + bounds.zw + 0.5, q));
            float outside = 1.0 - inside.x * inside.y;
            float fill = mode > 2.5 ? 1.0 : 0.0;
            float cover = (1.0 - c.a) * outside;
            c = float4(c.rgb + fill * cover, c.a + cover);
        }
        return c;
    }
    """
}
