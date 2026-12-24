import Foundation

/// Lightroom-style Transform settings (ported from tools/perspective-fix).
public struct TransformParams: Codable, Equatable, Hashable, Sendable {
    public var vertical: Double = 0      // ±100
    public var horizontal: Double = 0    // ±100
    public var rotate: Double = 0        // ±10 degrees
    public var aspect: Double = 0        // ±50
    public var scale: Double = 100       // 50–150 %
    public var offsetX: Double = 0       // ±30 % of width
    public var offsetY: Double = 0       // ±30 % of height
    public var constrainCrop: Bool = true
    /// Lightroom's Upright: worked out from the photo's lines or the guides, under the sliders.
    public var upright = UprightCorrection()

    public init() {}

    /// Vertical as the slider shows it, Lightroom's way round: −100 widens the top. Files keep `vertical` as it always was.
    public var verticalSlider: Double {
        get { vertical == 0 ? 0 : -vertical }
        set { vertical = newValue == 0 ? 0 : -newValue }
    }

    private enum CodingKeys: String, CodingKey { case vertical, horizontal, rotate, aspect, scale, offsetX, offsetY, constrainCrop, upright }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        func v(_ k: CodingKeys, _ d: Double = 0) -> Double { (try? c.decodeIfPresent(Double.self, forKey: k)) ?? d }
        vertical = v(.vertical); horizontal = v(.horizontal); rotate = v(.rotate); aspect = v(.aspect)
        scale = v(.scale, 100); offsetX = v(.offsetX); offsetY = v(.offsetY)
        constrainCrop = (try? c.decodeIfPresent(Bool.self, forKey: .constrainCrop)) ?? true
        upright = (try? c.decodeIfPresent(UprightCorrection.self, forKey: .upright)) ?? UprightCorrection()
    }

    /// As synthesized, except that Upright is left out while it's off: the JSON names the photo's
    /// geometry for the subjects kept from cloud engines (`SubjectKey`), which must be found again.
    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(vertical, forKey: .vertical); try c.encode(horizontal, forKey: .horizontal)
        try c.encode(rotate, forKey: .rotate); try c.encode(aspect, forKey: .aspect)
        try c.encode(scale, forKey: .scale); try c.encode(offsetX, forKey: .offsetX); try c.encode(offsetY, forKey: .offsetY)
        try c.encode(constrainCrop, forKey: .constrainCrop)
        if upright != UprightCorrection() { try c.encode(upright, forKey: .upright) }
    }

    public static let ranges: [WritableKeyPath<TransformParams, Double>: ClosedRange<Double>] = [
        \.vertical: -100...100, \.horizontal: -100...100, \.rotate: -10...10, \.aspect: -50...50,
        \.scale: 50...150, \.offsetX: -30...30, \.offsetY: -30...30,
    ]

    /// True when the transform has no geometric effect.
    public var isIdentity: Bool {
        upright.isIdentity && vertical == 0 && horizontal == 0 && rotate == 0 && aspect == 0 && scale == 100 && offsetX == 0 && offsetY == 0
    }
}

/// Geometry in top-left pixel space of the (oriented) image being transformed.
public enum Geometry {
    /// Source → output homography for a given zoom `s`.
    public static func buildH(_ p: TransformParams, width W: Double, height H: Double, s: Double) -> Matrix3 {
        let cx = W / 2, cy = H / 2
        let gy = (p.vertical / 100) * 0.6 / (H / 2)
        let gx = -(p.horizontal / 100) * 0.6 / (W / 2)
        let P = Matrix3([1, 0, 0, 0, 1, 0, gx, gy, 1])
        let A = Matrix3.scale(1, 1 + p.aspect / 100)
        let t = p.rotate * .pi / 180
        let R = Matrix3([cos(t), -sin(t), 0, sin(t), cos(t), 0, 0, 0, 1])
        let off = Matrix3.translate(p.offsetX / 100 * W, p.offsetY / 100 * H)
        return Matrix3.translate(cx, cy) * Matrix3.scale(s, s) * off * R * A * P * p.upright.pixels(width: W, height: H) * Matrix3.translate(-cx, -cy)
    }

    /// Whether every output corner maps back inside the source (no empty corners).
    public static func fits(_ p: TransformParams, width W: Double, height H: Double, s: Double) -> Bool {
        let Hi = buildH(p, width: W, height: H, s: s).inverse()
        let e = 0.5
        for (x, y) in [(e, e), (W - e, e), (W - e, H - e), (e, H - e)] {
            let r = Hi.apply(x, y)
            if !(r.w > 0) || r.x < 0 || r.y < 0 || r.x > W || r.y > H { return false }
        }
        return true
    }

    /// Smallest zoom that leaves no empty corners.
    public static func autoScale(_ p: TransformParams, width W: Double, height H: Double) -> Double {
        var lo = 0.05, hi = 20.0
        if !fits(p, width: W, height: H, s: hi) { return hi }
        for _ in 0..<50 {
            let mid = (lo + hi) / 2
            if fits(p, width: W, height: H, s: mid) { hi = mid } else { lo = mid }
        }
        return hi
    }

    public static func effectiveScale(_ p: TransformParams, width W: Double, height H: Double) -> Double {
        if p.isIdentity { return 1 }
        if p.constrainCrop { return autoScale(p, width: W, height: H) * max(1, p.scale / 100) }
        return p.scale / 100
    }

    /// The homography actually used for rendering: source pixels → output pixels (same canvas size).
    public static func outputMatrix(_ p: TransformParams, width W: Double, height H: Double) -> Matrix3 {
        if p.isIdentity { return .identity }
        return buildH(p, width: W, height: H, s: effectiveScale(p, width: W, height: H))
    }
}
