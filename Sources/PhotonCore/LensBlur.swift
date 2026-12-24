import CoreImage
import Foundation

/// Lens Blur's bokeh shapes, in the panel's order.
public enum BokehShape: String, Codable, CaseIterable, Hashable, Sendable {
    case circle, bubble, blade, ring, catEye

    public var label: String {
        switch self {
        case .circle: "Circle"
        case .bubble: "Bubble"
        case .blade: "5-blade"
        case .ring: "Ring"
        case .catEye: "Cat Eye"
        }
    }

    /// What the shape is like, for its tooltip.
    public var help: String {
        switch self {
        case .circle: "A modern lens wide open: even discs"
        case .bubble: "Over-corrected spherical aberration: discs with a bright rim"
        case .blade: "A stopped-down lens with five straight blades"
        case .ring: "A mirror (reflex) lens: rings"
        case .catEye: "Discs cut to cat's eyes towards the corners, as fast lenses do: the background swirls"
        }
    }

    public static func named(_ s: String) -> BokehShape? {
        let k = s.lowercased().filter { $0.isLetter || $0.isNumber }
        return allCases.first { $0.rawValue.lowercased() == k || $0.label.lowercased().filter { $0.isLetter || $0.isNumber } == k }
            ?? ["5blades": .blade, "blades": .blade, "pentagon": .blade, "geometric": .blade, "cateyes": .catEye, "swirl": .catEye, "donut": .ring][k]
    }
}

/// What's in focus, in depth from 0 (the nearest thing in the photo) to 100 (the farthest): sharp from
/// `near` to `far`, then blurring more and more out to `nearEdge` and `farEdge`, where the blur is full.
/// The edges may lie past 0 and 100, as in Lightroom's files ("-20 10 40 90").
public struct FocalRange: Codable, Equatable, Hashable, Sendable {
    public var nearEdge, near, far, farEdge: Double

    /// Puts the four in order; a number that isn't one becomes the range's middle.
    public init(nearEdge: Double, near: Double, far: Double, farEdge: Double) {
        func ok(_ v: Double, _ d: Double) -> Double { v.isFinite ? min(max(v, -200), 300) : d }
        let n = min(max(ok(near, 0), 0), 100), f = min(max(ok(far, 100), n), 100)
        self.near = n; self.far = f
        self.nearEdge = min(ok(nearEdge, n), n); self.farEdge = max(ok(farEdge, f), f)
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        func v(_ k: CodingKeys, _ d: Double) -> Double { (try? c.decodeIfPresent(Double.self, forKey: k)) ?? d }
        let n = v(.near, 0), f = v(.far, 100)
        self.init(nearEdge: v(.nearEdge, n), near: n, far: f, farEdge: v(.farEdge, f))
    }

    /// How far past the sharp part the blur takes to be full, when Photon sets the range itself.
    public static let falloff = 30.0

    /// The range that keeps depths `lo`…`hi` sharp.
    public init(sharp lo: Double, _ hi: Double, falloff: Double = FocalRange.falloff) {
        self.init(nearEdge: lo - falloff, near: lo, far: hi, farEdge: hi + falloff)
    }

    /// Moved as a whole; the sharp part stays within 0…100.
    public func moved(by d: Double) -> FocalRange {
        let k = min(max(d, -near), 100 - far)
        return FocalRange(nearEdge: nearEdge + k, near: near + k, far: far + k, farEdge: farEdge + k)
    }

    /// −1 (full blur in front) … 0 (sharp) … 1 (full blur behind) for a depth; what the kernel does.
    public func blur(at z: Double) -> Double {
        if z < near { return near - nearEdge > 1e-6 ? -min(1, (near - z) / (near - nearEdge)) : -1 }
        if z > far { return farEdge - far > 1e-6 ? min(1, (z - far) / (farEdge - far)) : 1 }
        return 0
    }

    /// Lightroom's text: "nearEdge near far farEdge".
    public var text: String { [nearEdge, near, far, farEdge].map { $0 == $0.rounded() ? String(Int($0)) : String(format: "%.2f", $0) }.joined(separator: " ") }
    public init?(text: String) {
        let v = text.split(whereSeparator: { $0 == " " || $0 == "," }).compactMap { Double($0) }
        guard v.count == 4, v.allSatisfy(\.isFinite), v[1] <= v[2] else { return nil }
        self.init(nearEdge: v[0], near: v[1], far: v[2], farEdge: v[3])
    }
}

/// One stroke of Refine: the Focus brush makes what it passes over sharp, the Blur brush blurs it.
/// Its points are on the upright photo before Transform and crop, so it stays on what it was painted
/// over when those change.
public struct LensBlurStroke: Codable, Equatable, Hashable, Sendable {
    public enum Kind: String, Codable, CaseIterable, Hashable, Sendable {
        case focus, blur
        public var label: String { self == .focus ? "Focus" : "Blur" }
    }
    public var kind: Kind
    /// Amount, 0…100: how much of the way it goes.
    public var amount: Double
    public var stroke: BrushStroke
    public init(kind: Kind, amount: Double = 100, stroke: BrushStroke) { self.kind = kind; self.amount = amount; self.stroke = stroke }
}

/// Develop's Lens Blur panel.
public struct LensBlurParams: Codable, Equatable, Hashable, Sendable {
    /// Apply.
    public var active = false
    /// Blur Amount, 0…100.
    public var amount: Double = 50
    public var shape: BokehShape = .circle
    /// Boost, 0…100: how much bright points stand out in the blur.
    public var boost: Double = 50
    /// Focal Range; nil is Subject Focus, worked out for each photo from its own subject.
    public var range: FocalRange?
    /// Refine's strokes, in the order they were painted.
    public var strokes: [LensBlurStroke] = []
    public init() {}

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        func v(_ k: CodingKeys, _ d: Double) -> Double {
            guard let n = (try? c.decodeIfPresent(Double.self, forKey: k)) ?? nil, n.isFinite else { return d }
            return min(max(n, 0), 100)
        }
        active = (try? c.decodeIfPresent(Bool.self, forKey: .active)) ?? false
        amount = v(.amount, 50); boost = v(.boost, 50)
        shape = (try? c.decodeIfPresent(BokehShape.self, forKey: .shape)) ?? .circle
        range = (try? c.decodeIfPresent(FocalRange.self, forKey: .range)) ?? nil
        strokes = (try? c.decodeIfPresent(LossyArray<LensBlurStroke>.self, forKey: .strokes))?.values ?? []
    }

    public var isDefault: Bool { self == LensBlurParams() }
    /// It changes the picture (when the photo has depth).
    public var isOn: Bool { active && (amount > 0) }

    /// Without what belongs to one photo: a focal range set by hand and the strokes. Subject Focus travels.
    public var forOtherPhotos: LensBlurParams { var p = self; p.strokes = []; return p }

    func turned(_ q: QuarterTurn) -> LensBlurParams {
        var p = self
        p.strokes = strokes.map { var s = $0; s.stroke = s.stroke.turned(q); return s }
        return p
    }
}

/// Lens Blur: a photo blurred by its depth the way a lens would. It works on the photo's light, before
/// the tone controls, so a lamp in the background spreads its light into a bright disc and not a grey one.
///
/// The blur is gathered at several sizes (each circle of confusion at the picture size where it is a few
/// pixels wide) in two parts. What's behind the focal range takes its colour only from what is behind
/// it: the sharp subject never bleeds into the background, which would show as a halo. What's in front
/// spreads over what is behind it with soft, see-through edges, and where it lets the background
/// through, the background's own colours are filled in.
public enum LensBlur {
    /// The blur's radius at Blur Amount 100, as a share of the photo's long edge.
    public static let maxRadius = 0.022

    /// The radius of a fully blurred point, in pixels of a picture with this long edge.
    public static func radius(amount: Double, longEdge: CGFloat) -> Double { min(max(amount, 0), 100) / 100 * maxRadius * Double(longEdge) }

    /// Each size takes circles up to this radius in its own pixels.
    static let reach = 8

    /// `img` blurred.
    /// - Parameters:
    ///   - depth: grey, 0 near … 1 far, over the same extent as `img`.
    ///   - near: something lies nearer than the range (else the front part isn't worked out).
    public static func apply(_ img: CIImage, depth: CIImage, _ p: LensBlurParams, range: FocalRange, near: Bool = true) -> CIImage {
        let ext = img.extent
        guard p.isOn, !ext.isInfinite, ext.width >= 4, ext.height >= 4 else { return img }
        let R = radius(amount: p.amount, longEdge: max(ext.width, ext.height))
        guard R >= 0.3 else { return img }
        // at the origin: the smaller copies' pixels have to line up with it
        let home = CGAffineTransform(translationX: -ext.minX, y: -ext.minY)
        let src = img.transformed(by: home).insertingIntermediate(cache: true)
        let e = CGRect(origin: .zero, size: ext.size)
        let coc = circles(depth.transformed(by: home), p, range: range, radius: R, extent: e)

        // what each pixel gives: only from well inside its own depth, so the pixels a subject's edge
        // is mixed into give nothing
        let edge = max(1, Double(max(e.width, e.height)) / 1800)
        let give = LensBlurKernels.general("lbGive", e, reach: CGFloat(edge) + 1, [coc.clampedToExtent(), edge]).insertingIntermediate(cache: false)
        let gain = pow(p.boost / 100, 2) * 100
        var far = LensBlurKernels.color("lbFarPart", e, [src, give, gain])
        var close = LensBlurKernels.color("lbNearPart", e, [src, give, gain])
        var spread = LensBlurKernels.color("lbSpread", e, [give])
        var rest = LensBlurKernels.color("lbRest", e, [src, give])

        let shape = Double(BokehShape.allCases.firstIndex(of: p.shape) ?? 0), area = shapeArea(p.shape)
        var farSum: CIImage?, nearSum: CIImage?, holes: [CIImage] = [rest]
        var size = e.size, k = 0   // each level is half the one before
        let levels = max(1, Int(ceil(log2(max(R, 1) / Double(reach)))) + 1)
        while true {
            let scale = pow(2, Double(k)), box = CGRect(origin: .zero, size: size)
            // the circles this size takes: from `lo` to `hi` pixels of the full picture, faded into the next sizes'
            let lo = k == 0 ? 0 : Double(reach) * scale / 2, hi = k == levels - 1 ? 1e9 : Double(reach) * scale
            let n = Double(min(reach, Int(ceil(R / scale + 0.5))))
            let band = CIVector(x: lo * 0.75, y: lo, z: hi * 0.75, w: hi)
            // for Cat Eye: from the picture's middle, in half-diagonals
            let half = hypot(box.width, box.height) / 2
            let eye = CIVector(x: box.midX, y: box.midY, z: half, w: 0)
            let up = { (i: CIImage) -> CIImage in
                k == 0 ? i : i.clampedToExtent().transformed(by: CGAffineTransform(scaleX: scale, y: scale)).cropped(to: e)
            }
            let f = LensBlurKernels.general("lbFar", box, reach: CGFloat(reach) + 1,
                                            [far.clampedToExtent(), spread.clampedToExtent(), scale, n, band, CIVector(x: shape, y: area), eye])
            farSum = farSum.map { LensBlurKernels.color("lbAdd", e, [$0, up(f)]) } ?? up(f)
            if near {
                let c = LensBlurKernels.general("lbNear", box, reach: CGFloat(reach) + 1,
                                                [close.clampedToExtent(), spread.clampedToExtent(), scale, n, band, CIVector(x: shape, y: area), eye])
                nearSum = nearSum.map { LensBlurKernels.color("lbAdd", e, [$0, up(c)]) } ?? up(c)
            }
            k += 1
            guard k < levels, size.width > 2, size.height > 2 else { break }
            size = CGSize(width: ceil(size.width / 2), height: ceil(size.height / 2))
            far = halved(far, size); close = halved(close, size); spread = halved(spread, size)
            if near { rest = halved(rest, size); holes.append(rest) }
        }
        // the background to fill in reaches further than the blur does
        while near, holes.count < levels + 4, size.width > 2, size.height > 2 {
            size = CGSize(width: ceil(size.width / 2), height: ceil(size.height / 2))
            rest = halved(rest, size); holes.append(rest)
        }
        // the background behind what's in front: from the smallest copy up, each filling the holes of the next
        var fill: CIImage = src
        if near, var acc = holes.last {
            for h in holes.dropLast().reversed() {
                let big = acc.clampedToExtent().transformed(by: CGAffineTransform(scaleX: 2, y: 2)).cropped(to: h.extent)
                acc = LensBlurKernels.color("lbPull", h.extent, [h, big])
            }
            fill = acc
        }
        let none = CIImage(color: CIColor(red: 0, green: 0, blue: 0, alpha: 0)).cropped(to: e)
        let out = LensBlurKernels.color("lbPutTogether", e, [src, coc, farSum ?? none, nearSum ?? none, fill])
        // kept between frames: a tone slider's drag doesn't blur the photo again
        return out.cropped(to: e).insertingIntermediate(cache: true)
            .transformed(by: CGAffineTransform(translationX: ext.minX, y: ext.minY)).cropped(to: ext)
    }

    /// The circle of confusion at each pixel, in pixels: red behind the range, green in front of it.
    static func circles(_ depth: CIImage, _ p: LensBlurParams, range: FocalRange, radius R: Double, extent e: CGRect) -> CIImage {
        var c = LensBlurKernels.color("lbCircles", e, [depth, CIVector(x: range.nearEdge / 100, y: range.near / 100, z: range.far / 100, w: range.farEdge / 100), R])
        var run: [LensBlurStroke] = []
        func flush() {
            guard let f = run.first else { return }
            let m = MaskRenderer.vector(run.map { MaskItem(.add, .stroke($0.stroke)) }, extent: e)
            c = LensBlurKernels.color("lbRefine", e, [c, m, f.kind == .focus ? 0.0 : 1.0, min(max(f.amount, 0), 100) / 100, R])
            run = []
        }
        for s in p.strokes {
            if let f = run.first, f.kind != s.kind || f.amount != s.amount { flush() }
            run.append(s)
        }
        flush()
        return c.insertingIntermediate(cache: false)
    }

    private static func halved(_ i: CIImage, _ size: CGSize) -> CIImage {
        LensBlurKernels.kernel("lbHalf").apply(extent: CGRect(origin: .zero, size: size),
                                               roiCallback: { _, r in CGRect(x: r.minX * 2 - 1, y: r.minY * 2 - 1, width: r.width * 2 + 2, height: r.height * 2 + 2) },
                                               arguments: [i.clampedToExtent()])!
    }

    /// The share of a disc of radius 1 the shape's light fills (Cat Eye: in the middle of the picture).
    static func shapeArea(_ s: BokehShape) -> Double {
        switch s {
        case .circle, .catEye: return 1
        case .blade: return 5 / (2 * Double.pi) * sin(2 * .pi / 5)
        case .ring: return 1 - 0.55 * 0.55
        case .bubble:
            // ∫ (0.35 + 1.3·smoothstep(0.55, 1, x)) 2x dx
            var a = 0.0
            let n = 400
            for i in 0..<n {
                let x = (Double(i) + 0.5) / Double(n), t = min(max((x - 0.55) / 0.45, 0), 1)
                a += (0.35 + 1.3 * t * t * (3 - 2 * t)) * 2 * x / Double(n)
            }
            return a
        }
    }

    /// Visualize Depth: near things warm, far things cool over the photo in grey; with `focus`, what's in
    /// focus white (while the Focal Range is dragged).
    public static func visualize(_ img: CIImage, depth: CIImage, _ p: LensBlurParams, range: FocalRange, focus: Bool) -> CIImage {
        let e = img.extent
        return LensBlurKernels.color("lbVisualize", e, [img, depth, CIVector(x: range.nearEdge / 100, y: range.near / 100, z: range.far / 100, w: range.farEdge / 100),
                                                        focus ? 1.0 : 0.0]).cropped(to: e)
    }
}

extension LensBlur {
    /// Compiles the kernels, off the main thread: done while a photo's depth is worked out, so the first
    /// blurred picture doesn't wait for them.
    static func warmUp() { _ = warmed }
    private static let warmed: Void = {
        let r = CGRect(x: 0, y: 0, width: 64, height: 64), c = CIContext(options: [.workingFormat: CIFormat.RGBAh])
        let img = CIImage(color: CIColor(red: 0.5, green: 0.6, blue: 0.4)).cropped(to: r)
        let depth = CIImage(color: CIColor(red: 0.6, green: 0.6, blue: 0.6)).cropped(to: r)
        for s in BokehShape.allCases {
            var p = LensBlurParams(); p.active = true; p.amount = 100; p.shape = s
            _ = c.createCGImage(apply(img, depth: depth, p, range: FocalRange(sharp: 0, 10)), from: r)
        }
    }()
}

enum LensBlurKernels {
    static let source = """
    #include <CoreImage/CoreImage.h>
    using namespace metal;

    constant float3 LUM = float3(0.2126, 0.7152, 0.0722);

    // How far out of focus a depth is: < 0 in front of the range, > 0 behind it (FocalRange.blur).
    static float defocus(float z, float4 r) {
        if (z < r.y) return r.y - r.x > 1e-6 ? -min(1.0, (r.y - z) / (r.y - r.x)) : -1.0;
        if (z > r.z) return r.w - r.z > 1e-6 ? min(1.0, (z - r.z) / (r.w - r.z)) : 1.0;
        return 0.0;
    }

    [[stitchable]] float4 lbCircles(coreimage::sample_t d, float4 range, float R) {
        float b = defocus(clamp(d.r, 0.0, 1.0), range) * R;
        return float4(max(b, 0.0), max(-b, 0.0), 0.0, 1.0);
    }

    [[stitchable]] float4 lbRefine(coreimage::sample_t c, coreimage::sample_t mask, float kind, float amount, float R) {
        float m = clamp(mask.r * amount, 0.0, 1.0);
        if (kind < 0.5) return float4(c.rg * (1.0 - m), 0.0, 1.0);
        return c.g > 0.0 ? float4(c.r, max(c.g, m * R), 0.0, 1.0) : float4(max(c.r, m * R), 0.0, 0.0, 1.0);
    }

    // The least circle behind the range for `r` px around, and the pixel's own in front of it.
    [[stitchable]] float4 lbGive(coreimage::sampler c, float r, coreimage::destination dest) {
        float2 p = dest.coord();
        float4 s = c.sample(c.transform(p));
        float f = s.r;
        for (int j = -1; j <= 1; j++) { for (int i = -1; i <= 1; i++) {
            f = min(f, c.sample(c.transform(p + float2(float(i), float(j)) * r)).r);
        } }
        return float4(f, s.g, 0.0, 1.0);
    }

    static float shown(float circle) { return smoothstep(0.3, 1.0, circle); }

    // Boost: a bright point counts for more in its disc, so it isn't lost among darker ones. As a
    // weight, not as added light: an evenly bright wall stays as bright as it is.
    static float weight(float3 c, float gain) {
        float s = smoothstep(0.55, 1.0, max(dot(c, LUM), max(c.r, max(c.g, c.b)) * 0.8));
        return 1.0 + gain * s * s;
    }

    [[stitchable]] float4 lbFarPart(coreimage::sample_t s, coreimage::sample_t give, float gain) {
        float w = shown(give.r) * weight(s.rgb, gain) * (1.0 / 16.0);
        return float4(s.rgb * w, w);
    }
    [[stitchable]] float4 lbNearPart(coreimage::sample_t s, coreimage::sample_t give, float gain) {
        float w = shown(give.g) * weight(s.rgb, gain) * (1.0 / 16.0);
        return float4(s.rgb * w, w);
    }
    // circles and how much of the pixel is there, behind and in front
    [[stitchable]] float4 lbSpread(coreimage::sample_t give) {
        float f = shown(give.r), n = shown(give.g);
        return float4(give.r * f, f, give.g * n, n);
    }
    [[stitchable]] float4 lbRest(coreimage::sample_t s, coreimage::sample_t give) {
        float w = 1.0 - shown(give.g);
        return float4(s.rgb * w, w);
    }

    [[stitchable]] float4 lbHalf(coreimage::sampler s, coreimage::destination dest) {
        float2 p = dest.coord() * 2.0;
        return 0.25 * (s.sample(s.transform(p + float2(-0.5, -0.5))) + s.sample(s.transform(p + float2(0.5, -0.5)))
                     + s.sample(s.transform(p + float2(-0.5, 0.5))) + s.sample(s.transform(p + float2(0.5, 0.5))));
    }

    [[stitchable]] float4 lbAdd(coreimage::sample_t a, coreimage::sample_t b) { return a + b; }
    [[stitchable]] float4 lbPull(coreimage::sample_t fine, coreimage::sample_t coarse) { return fine + (1.0 - clamp(fine.a, 0.0, 1.0)) * coarse; }

    // The part of the circles of `c` px one size takes; the sizes' parts add up to 1.
    static float part(float c, float4 band) {
        float up = band.y > 0.0 ? smoothstep(band.x, band.y, c) : 1.0;
        return up * (1.0 - smoothstep(band.z, band.w, c));
    }

    // How much light a point of radius `r` puts at `d` from it (0…1).
    static float bokeh(float2 d, float r, int shape, float2 eye) {
        float len = length(d);
        float in = clamp(r + 0.5 - len, 0.0, 1.0);
        if (in <= 0.0 || r < 1.5) return in;
        if (shape == 1) return in * (0.35 + 1.3 * smoothstep(0.55, 1.0, len / r));
        if (shape == 2) {
            const float step = 1.25663706;
            float a = atan2(d.x, d.y);
            a = a - step * floor(a / step + 0.5);
            return clamp((r * 0.80901699 + 0.5) - len * cos(0.62831853 - abs(a)), 0.0, 1.0);
        }
        if (shape == 3) return in * clamp(len - r * 0.55 + 0.5, 0.0, 1.0);
        if (shape == 4) {
            float2 o = eye * r * 0.55;
            return clamp(r + 0.5 - length(d - o), 0.0, 1.0) * clamp(r + 0.5 - length(d + o), 0.0, 1.0);
        }
        return in;
    }

    // eye = the picture's middle and half its diagonal
    static float2 fromMiddle(float2 p, float4 eye) { return (p - eye.xy) / max(eye.z, 1.0); }

    // the share of a disc Cat Eye leaves: two discs of radius 1 whose centres are 2o apart
    static float eyeArea(float2 e) {
        float o = min(length(e) * 0.55, 0.99);
        return (2.0 / M_PI_F) * (acos(o) - o * sqrt(1.0 - o * o));
    }

    [[stitchable]] float4 lbFar(coreimage::sampler colour, coreimage::sampler spread, float scale, float n, float4 band, float2 shape, float4 eye,
                                coreimage::destination dest) {
        float2 p = dest.coord();
        float4 own = spread.sample(spread.transform(p));
        // light from further behind stops at this pixel's own circle: it is hidden by what is here
        float limit = own.g > 0.02 ? (own.r / own.g) * 1.25 + 1.0 : 1e6;
        float2 ey = fromMiddle(p, eye);
        int kind = int(shape.x + 0.5), N = int(n);
        float4 sum = float4(0.0);
        for (int j = -N; j <= N; j++) { for (int i = -N; i <= N; i++) {
            float2 d = float2(float(i), float(j));
            if (dot(d, d) > (n + 0.5) * (n + 0.5)) continue;
            float4 c = spread.sample(spread.transform(p - d));
            if (c.g <= 0.001) continue;
            float px = c.r / c.g, b = part(px, band);
            if (b <= 0.0) continue;
            float r = max(px / scale, 0.5);
            float k = bokeh(d, max(min(px, limit) / scale, 0.5), kind, ey);
            if (k <= 0.0) continue;
            sum += colour.sample(colour.transform(p - d)) * (b * k / (r * r + 0.0833));
        } }
        return sum;
    }

    [[stitchable]] float4 lbNear(coreimage::sampler colour, coreimage::sampler spread, float scale, float n, float4 band, float2 shape, float4 eye,
                                 coreimage::destination dest) {
        float2 p = dest.coord();
        float2 ey = fromMiddle(p, eye);
        int kind = int(shape.x + 0.5), N = int(n);
        float whole = shape.y * (kind == 4 ? eyeArea(ey) : 1.0);
        float4 sum = float4(0.0);
        float there = 0.0;
        for (int j = -N; j <= N; j++) { for (int i = -N; i <= N; i++) {
            float2 d = float2(float(i), float(j));
            if (dot(d, d) > (n + 0.5) * (n + 0.5)) continue;
            float4 c = spread.sample(spread.transform(p - d));
            if (c.a <= 0.001) continue;
            float px = c.b / c.a, b = part(px, band);
            if (b <= 0.0) continue;
            float r = max(px / scale, 0.5);
            float k = bokeh(d, r, kind, ey);
            if (k <= 0.0) continue;
            float w = b * k / (M_PI_F * (r * r + 0.0833) * (r < 1.5 ? 1.0 : whole));
            sum += colour.sample(colour.transform(p - d)) * w;
            there += c.a * w;
        } }
        if (sum.a <= 0.0) return float4(0.0);
        return float4(sum.rgb / sum.a * there, there);
    }

    [[stitchable]] float4 lbPutTogether(coreimage::sample_t s, coreimage::sample_t c, coreimage::sample_t far, coreimage::sample_t near, coreimage::sample_t fill) {
        if (s.a <= 0.0) return float4(0.0);          // Core Image runs this past the photo's edge too: nothing there
        float3 o = s.rgb;
        if (c.g > 0.0 && fill.a > 0.001) {
            // behind something in front: the blurred background while it reaches, then the filled in one
            float3 b = fill.rgb / fill.a;
            if (far.a > 1e-6) b = mix(b, far.rgb / far.a, smoothstep(0.0, 0.25, far.a * (16.0 / M_PI_F)));
            o = mix(o, b, shown(c.g));
        }
        if (c.r > 0.0 && far.a > 1e-6) o = mix(o, far.rgb / far.a, smoothstep(0.25, 1.0, c.r));
        if (near.a > 0.0) o = mix(o, near.rgb / near.a, clamp(near.a, 0.0, 1.0));
        return float4(o, s.a);
    }

    // A small depth map at the photo's size, its edges on the photo's own. `k` = the map's pixels per
    // photo pixel, `far` = how unlike a colour may be and still count.
    [[stitchable]] float4 lbFitDepth(coreimage::sampler depth, coreimage::sampler small, coreimage::sampler photo, float2 k, float spread, coreimage::destination dest) {
        float2 p = dest.coord(), q = p * k;
        float3 me = photo.sample(photo.transform(p)).rgb;
        float2 c = floor(q) + 0.5;
        float s = 0.0, w = 0.0;
        for (int j = -2; j <= 2; j++) { for (int i = -2; i <= 2; i++) {
            float2 a = c + float2(float(i), float(j));
            float3 d = small.sample(small.transform(a)).rgb - me;
            float2 o = a - q;
            float g = exp(-dot(o, o) / 2.0 - dot(d, d) / (2.0 * spread * spread)) + 1e-6 * exp(-dot(o, o));
            s += depth.sample(depth.transform(a)).r * g; w += g;
        } }
        return float4(float3(s / max(w, 1e-12)), 1.0);
    }

    [[stitchable]] float4 lbVisualize(coreimage::sample_t s, coreimage::sample_t depth, float4 range, float focus) {
        float z = clamp(depth.r, 0.0, 1.0);
        // near warm yellow, through orange and violet, to far cool blue (linear light)
        const float3 a = float3(1.0, 0.72, 0.06), b = float3(0.86, 0.12, 0.10), c = float3(0.26, 0.05, 0.45), d = float3(0.01, 0.05, 0.42);
        float3 col = z < 0.33 ? mix(a, b, z / 0.33) : z < 0.66 ? mix(b, c, (z - 0.33) / 0.33) : mix(c, d, (z - 0.66) / 0.34);
        float y = pow(clamp(dot(s.rgb, LUM), 0.0, 1.0), 1.0 / 2.2);
        col *= 0.35 + 0.9 * y;
        if (focus > 0.5) col = mix(col, float3(0.35 + 0.65 * y), 1.0 - abs(defocus(z, range)));
        return float4(clamp(col, 0.0, 1.0) * s.a, s.a);
    }
    """

    /// Each kernel is compiled from its own tagged copy of the source (see `AdjustKernels`).
    nonisolated(unsafe) private static var compiled: [String: CIKernel] = [:]
    private static let lock = NSLock()

    static func kernel(_ name: String) -> CIKernel {
        lock.lock(); defer { lock.unlock() }
        if let k = compiled[name] { return k }
        do {
            let ks = try CIKernel.kernels(withMetalString: "// photon lens blur kernel: \(name)\n" + source)
            guard let k = ks.first(where: { $0.name == name }) else { fatalError("No kernel named \(name)") }
            compiled[name] = k
            return k
        } catch {
            fatalError("Lens blur kernels failed to compile: \(error)")
        }
    }

    static func color(_ name: String, _ extent: CGRect, _ args: [Any]) -> CIImage {
        (kernel(name) as! CIColorKernel).apply(extent: extent, arguments: args)!
    }

    /// A sampler kernel reading up to `reach` px around each output pixel.
    static func general(_ name: String, _ extent: CGRect, reach: CGFloat, _ args: [Any]) -> CIImage {
        kernel(name).apply(extent: extent, roiCallback: { _, r in r.insetBy(dx: -reach - 1, dy: -reach - 1) }, arguments: args)!
    }
}
