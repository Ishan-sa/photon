import Foundation

/// Lightroom's Targeted Adjustment Tool: drag up or down on the photo and the sliders for what is
/// under the pointer move: the Tone Curve region of its brightness, or the HSL (or B&W Mix) bands
/// of its colour, shared between the two nearest bands as Lightroom does.
public enum TargetedAdjustment: String, CaseIterable, Sendable {
    case toneCurve, hue, saturation, luminance, bwMix

    public var label: String {
        switch self {
        case .toneCurve: "Tone Curve"
        case .hue: "Hue"
        case .saturation: "Saturation"
        case .luminance: "Luminance"
        case .bwMix: "B&W Mix"
        }
    }

    /// How much a slider moves per point of vertical drag (up is more).
    public static let perPoint = 0.5

    /// What a drag started on `color` (display-encoded RGB 0…1) moves, and by how much per unit.
    public struct Target: Equatable, Sendable {
        /// HSL / B&W: weight per colour band (sums to 1). Tone curve: nil.
        public var bands: [Double]?
        /// Tone curve: the parametric region (0 shadows, 1 darks, 2 lights, 3 highlights).
        public var region: Int?
    }

    /// The bands or region a colour picks.
    public func target(for color: RGB, in e: EditSettings) -> Target {
        switch self {
        case .toneCurve:
            let l = Self.luma(color) * 100
            let s = e.toneCurve
            let region = l < s.shadowSplit ? 0 : l < s.midSplit ? 1 : l < s.highlightSplit ? 2 : 3
            return Target(bands: nil, region: region)
        default:
            return Target(bands: Self.bandWeights(hue: Self.hue(color)), region: nil)
        }
    }

    /// The settings after dragging `dy` points (down positive, as on screen) from `start`.
    public func apply(_ t: Target, to start: EditSettings, dy: Double) -> EditSettings {
        var e = start
        let amount = -dy * Self.perPoint
        func clamp(_ v: Double) -> Double { min(100, max(-100, v.rounded())) }
        switch self {
        case .toneCurve:
            guard let r = t.region else { return e }
            let key: WritableKeyPath<ToneCurveParams, Double> = [\.shadows, \.darks, \.lights, \.highlights][r]
            e.toneCurve[keyPath: key] = clamp(start.toneCurve[keyPath: key] + amount)
        case .hue, .saturation, .luminance, .bwMix:
            guard let w = t.bands else { return e }
            for i in 0..<8 where w[i] > 0 {
                switch self {
                case .hue: e.hsl.hue[i] = clamp(start.hsl.hue[i] + amount * w[i])
                case .saturation: e.hsl.saturation[i] = clamp(start.hsl.saturation[i] + amount * w[i])
                case .luminance: e.hsl.luminance[i] = clamp(start.hsl.luminance[i] + amount * w[i])
                default: e.light.treatment.mix[i] = clamp(start.light.treatment.mix[i] + amount * w[i])
                }
            }
        }
        return e
    }

    // MARK: Colour

    /// Rec. 709 luma of display-encoded RGB, 0…1.
    public static func luma(_ c: RGB) -> Double { 0.2126 * c.r + 0.7152 * c.g + 0.0722 * c.b }

    /// Hue in degrees (0…360).
    public static func hue(_ c: RGB) -> Double {
        let mx = max(c.r, c.g, c.b), mn = min(c.r, c.g, c.b), d = mx - mn
        guard d > 1e-9 else { return 0 }
        var h: Double
        if mx == c.r { h = (c.g - c.b) / d } else if mx == c.g { h = 2 + (c.b - c.r) / d } else { h = 4 + (c.r - c.g) / d }
        h *= 60
        return h < 0 ? h + 360 : h
    }

    /// Weights for the eight bands: the hue sits between two band centres and is shared between
    /// them by how near it is to each.
    public static func bandWeights(hue: Double) -> [Double] {
        let centres = ColorBand.allCases.map(\.hue)
        var w = [Double](repeating: 0, count: 8)
        let h = (hue.truncatingRemainder(dividingBy: 360) + 360).truncatingRemainder(dividingBy: 360)
        for i in 0..<8 {
            let a = centres[i], b = i == 7 ? centres[0] + 360 : centres[i + 1]
            let x = h < a ? h + 360 : h
            if x >= a, x <= b {
                let t = (x - a) / (b - a)
                w[i] = 1 - t
                w[(i + 1) % 8] += t
                return w
            }
        }
        w[0] = 1
        return w
    }
}
