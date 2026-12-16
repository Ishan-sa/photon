import CoreImage

/// Develop's Tone Curve, like Lightroom's: a parametric curve (four regions with three split
/// points) followed by point curves for RGB and each channel. Values in 0…255.
public struct ToneCurveParams: Codable, Equatable, Hashable, Sendable {
    public static let identity = [CurvePoint(0, 0), CurvePoint(255, 255)]
    /// Parametric regions, −100…100.
    public var highlights: Double = 0
    public var lights: Double = 0
    public var darks: Double = 0
    public var shadows: Double = 0
    /// Split points between the regions, 0…100 (Lightroom's defaults 25 / 50 / 75).
    public var shadowSplit: Double = 25
    public var midSplit: Double = 50
    public var highlightSplit: Double = 75
    /// Point curves (0…255 in display values), applied after the parametric curve.
    public var rgb = ToneCurveParams.identity
    public var red = ToneCurveParams.identity
    public var green = ToneCurveParams.identity
    public var blue = ToneCurveParams.identity
    public init() {}

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        func v(_ k: CodingKeys, _ d: Double) -> Double { (try? c.decodeIfPresent(Double.self, forKey: k)) ?? d }
        func pts(_ k: CodingKeys) -> [CurvePoint] {
            let a = (try? c.decodeIfPresent([CurvePoint].self, forKey: k)) ?? []
            return a.count >= 2 ? a : ToneCurveParams.identity
        }
        highlights = v(.highlights, 0); lights = v(.lights, 0); darks = v(.darks, 0); shadows = v(.shadows, 0)
        shadowSplit = v(.shadowSplit, 25); midSplit = v(.midSplit, 50); highlightSplit = v(.highlightSplit, 75)
        rgb = pts(.rgb); red = pts(.red); green = pts(.green); blue = pts(.blue)
    }

    public var isDefault: Bool { self == ToneCurveParams() }
}

/// STUB: returns the image unchanged until implemented. Runs after Basic tone and presence.
public enum ToneCurve {
    public static func apply(_ img: CIImage, _ p: ToneCurveParams) -> CIImage { img }
}
