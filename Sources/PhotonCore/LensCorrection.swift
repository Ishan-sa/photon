import CoreGraphics
import CoreImage
import Foundation

/// Filter ▸ Lens Correction, as a smart filter: Photoshop's Custom tab (Remove Distortion, the three
/// fringe fixes, Vignette, Vertical / Horizontal Perspective, Angle, Scale), its Edge setting and
/// the Auto Correction tab's lens profile (`SmartFilter.lensProfile`, see LensProfile.swift for the
/// Adobe Camera Model).
///
/// One pass, read backwards from each output pixel: undo Scale, Angle and the perspective, then the
/// Custom barrel / pincushion (the same radial model as Lightroom mode's Lens Corrections), then
/// the profile's corrections, which come first when the photo is corrected (Auto Scale, the lens's
/// distortion and its per-channel fringes). The red, green and blue channels are read at slightly
/// different places (the fringe fixes), the vignette is undone where the pixel sat on the sensor,
/// and what falls outside the layer is filled as Edge says. Custom positions are measured from the
/// layer's centre in units of its half-diagonal and the profile's from its optical centre in units
/// of its focal length, so a preview proxy and the full-size export match.
///
/// Angle: positive turns the image clockwise. Sources could not confirm the direction of
/// Photoshop's Lens Correction Angle field; clockwise-positive is Photoshop's Free Transform
/// convention and the Straighten tool follows it.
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
        /// The lens profile (Auto Correction).
        var profile: LensProfileCorrection?

        init(_ f: SmartFilter) {
            profile = f.lensProfile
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
                && scale == 1 && vignette == 0 && !(profile?.isActive ?? false)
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

    /// The Straighten tool: a line drawn on the preview (dx, dy with y down) becomes level or
    /// plumb, whichever is nearer. Angle is clockwise-positive, so a line falling to the right
    /// (turned clockwise) takes its own angle off. Returns the new Angle, 0…360.
    public static func straightened(_ angle: Double, dx: Double, dy: Double) -> Double {
        guard dx != 0 || dy != 0 else { return angle }
        var t = atan2(dy, dx) * 180 / .pi                // clockwise from level, on screen
        t = t.truncatingRemainder(dividingBy: 180)
        if t > 90 { t -= 180 } else if t <= -90 { t += 180 }
        if t > 45 { t -= 90 } else if t < -45 { t += 90 }
        var a = (angle - t).truncatingRemainder(dividingBy: 360)
        if a < 0 { a += 360 }
        return ((a * 100).rounded() / 100).truncatingRemainder(dividingBy: 360)
    }

    static func apply(_ f: SmartFilter, _ img: CIImage, _ ctx: SmartFilterContext) -> CIImage {
        let m = Model(f)
        let b = ctx.bounds
        guard !m.isIdentity, b.width >= 2, b.height >= 2 else { return img }
        let centre = SIMD2(Double(b.midX), Double(b.midY))
        let R = hypot(Double(b.width), Double(b.height)) / 2
        let lo = m.channels.min(), hi = m.channels.max()
        let pg = m.profile?.geometry(in: ctx.layerFrame ?? b)
        let roi: CIKernelROICallback = { _, r in
            var box = CGRect.null
            let n = 8
            for j in 0...n {
                for i in 0...n {
                    let p = SIMD2(Double(r.minX) + Double(r.width) * Double(i) / Double(n),
                                  Double(r.minY) + Double(r.height) * Double(j) / Double(n))
                    let q = m.source((p - centre) / R)
                    if let pg {
                        for c in 0..<3 {
                            let s = pg.source(centre + q * m.channels[c] * R, channel: c)
                            box = box.union(CGRect(x: s.x, y: s.y, width: 0, height: 0))
                        }
                    } else {
                        for c in [lo, hi] {
                            let s = centre + q * c * R
                            box = box.union(CGRect(x: s.x, y: s.y, width: 0, height: 0))
                        }
                    }
                }
            }
            let margin = 4 + 0.03 * max(box.width, box.height)
            return box.insetBy(dx: -margin, dy: -margin).intersection(b.insetBy(dx: -4, dy: -4))
        }
        let rot = CIVector(x: CGFloat(cos(m.angle)), y: CGFloat(sin(m.angle)))
        func v2(_ a: Double, _ b: Double) -> CIVector { CIVector(x: CGFloat(a), y: CGFloat(b)) }
        func v3(_ a: Double, _ b: Double, _ c: Double) -> CIVector { CIVector(x: CGFloat(a), y: CGFloat(b), z: CGFloat(c)) }
        func v4(_ v: SIMD4<Double>) -> CIVector { CIVector(x: CGFloat(v.x), y: CGFloat(v.y), z: CGFloat(v.z), w: CGFloat(v.w)) }
        let g = pg ?? LensProfileGeometry()
        let on = pg == nil ? SIMD4<Double>(0, 0, 0, 0) : SIMD4(g.autoScale, g.geo ? 1 : 0, g.ca ? 1 : 0, g.vig ? 1 : 0)
        let out = kernel.apply(extent: ctx.extent, roiCallback: roi, arguments: [
            img,
            CIVector(x: CGFloat(centre.x), y: CGFloat(centre.y)), Float(R), Float(m.k),
            CIVector(x: CGFloat(m.channels.x), y: CGFloat(m.channels.y), z: CGFloat(m.channels.z)),
            CIVector(x: CGFloat(m.perspective.x), y: CGFloat(m.perspective.y)), rot, Float(m.scale),
            CIVector(x: CGFloat(m.vignette), y: CGFloat(Lens.vignetteExponent(m.midpoint))),
            Float(m.edge.rawValue), CIVector(cgRect: b),
            v4(on), v4(g.main), v4(g.caCF), v4(g.vigCF),
            v3(g.lens.k1, g.lens.k2, g.lens.k3), v2(g.lens.p1, g.lens.p2),
            v3(g.green.k1, g.green.k2, g.green.k3), v2(g.green.p1, g.green.p2),
            v4(SIMD4(g.red.k1, g.red.k2, g.red.k3, g.red.scale)), v2(g.red.p1, g.red.p2),
            v4(SIMD4(g.blue.k1, g.blue.k2, g.blue.k3, g.blue.scale)), v2(g.blue.p1, g.blue.p2),
            v3(g.vignette.a1, g.vignette.a2, g.vignette.a3),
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

    // The Adobe Camera Model (LensProfile.swift): canvas px (y up) <-> normalised (y down), and
    // ideal -> distorted with radial k (k1, k2, k3) and tangential t (p1, p2).
    static float2 lpNorm(float2 p, float4 cf) { return float2((p.x - cf.x) / cf.z, (cf.y - p.y) / cf.w); }
    static float2 lpDenorm(float2 d, float4 cf) { return float2(cf.x + d.x * cf.z, cf.y - d.y * cf.w); }
    static float2 lpWarp(float2 d, float3 k, float2 t) {
        float r2 = dot(d, d);
        float l = 1.0 + r2 * (k.x + r2 * (k.y + r2 * k.z)) + 2.0 * (t.x * d.y + t.y * d.x);
        return d * l + float2(t.y, t.x) * r2;
    }

    // Where the lens put corrected point p for channel c (0 red, 1 green, 2 blue). on: (Auto Scale,
    // geometric, chromatic, vignette); no profile when on.x is 0.
    static float2 lpSource(float2 p, int c, float4 on, float4 mainCF, float4 caCF, float3 lk, float2 lt, float3 gk, float2 gt,
                           float4 rk, float2 rt, float4 bk, float2 bt) {
        if (on.x <= 0.0) return p;
        if (on.z > 0.5) {
            float2 d = lpNorm(p, caCF) / on.x;
            if (on.y > 0.5) d = lpWarp(d, gk, gt);
            if (c == 1) return lpDenorm(d, caCF);
            if (c == 0) return lpDenorm(lpWarp(d, rk.xyz, rt) * rk.w, caCF);
            return lpDenorm(lpWarp(d, bk.xyz, bt) * bk.w, caCF);
        }
        float2 d = lpNorm(p, mainCF) / on.x;
        if (on.y > 0.5) d = lpWarp(d, lk, lt);
        return lpDenorm(d, mainCF);
    }

    [[stitchable]] float4 lensCorrect(coreimage::sampler src, float2 centre, float R, float k, float3 ch,
                                      float2 persp, float2 rot, float scale, float2 vig, float mode, float4 bounds,
                                      float4 on, float4 mainCF, float4 caCF, float4 vigCF, float3 lk, float2 lt, float3 gk, float2 gt,
                                      float4 rk, float2 rt, float4 bk, float2 bt, float3 va,
                                      coreimage::destination dest) {
        float2 u = (dest.coord() - centre) / R / scale;
        u = float2(rot.x * u.x - rot.y * u.y, rot.y * u.x + rot.x * u.y);
        u /= max(1.0 + persp.x * u.x + persp.y * u.y, 0.05);
        u *= 1.0 + k * dot(u, u);
        float2 lo = bounds.xy + 0.5, hi = bounds.xy + bounds.zw - 0.5;
        bool extend = mode < 0.5;
        bool prof = on.x > 0.0;
        float2 qg = lpSource(centre + u * ch.g * R, 1, on, mainCF, caCF, lk, lt, gk, gt, rk, rt, bk, bt);
        float4 g = lcTap(src, qg, lo, hi, extend);
        float4 c = g;
        if (ch.r != ch.g || (prof && on.z > 0.5))
            c.r = lcTap(src, lpSource(centre + u * ch.r * R, 0, on, mainCF, caCF, lk, lt, gk, gt, rk, rt, bk, bt), lo, hi, extend).r;
        if (ch.b != ch.g || (prof && on.z > 0.5))
            c.b = lcTap(src, lpSource(centre + u * ch.b * R, 2, on, mainCF, caCF, lk, lt, gk, gt, rk, rt, bk, bt), lo, hi, extend).b;
        c.rgb = min(c.rgb, float3(c.a));
        // vignette: an exposure change growing towards the corners of the sensor, in linear light;
        // the profile's gain is divided out where the pixel sat on the sensor
        bool pv = prof && on.w > 0.5;
        if ((vig.x != 0.0 || pv) && c.a > 0.0) {
            float r = min(length(u), 1.0);
            float3 lin = pow(c.rgb / c.a, float3(2.2)) * exp2(vig.x * pow(r, vig.y));
            if (pv) {
                float2 d = lpNorm(qg, vigCF);
                float r2 = dot(d, d);
                lin /= max(1.0 + r2 * (va.x + r2 * (va.y + r2 * va.z)), 0.05);
            }
            c.rgb = clamp(pow(lin, float3(1.0 / 2.2)), 0.0, 1.0) * c.a;
        }
        // Black / White Color: fill what lies outside the layer
        if (mode > 1.5) {
            float2 q = prof ? qg : centre + u * R;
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
