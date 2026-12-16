import CoreImage

/// Lightroom's Calibration panel: shadow tint and the red/green/blue primaries, −100…100 each.
public struct CalibrationParams: Codable, Equatable, Hashable, Sendable {
    public var shadowsTint: Double = 0
    public var redHue: Double = 0
    public var redSaturation: Double = 0
    public var greenHue: Double = 0
    public var greenSaturation: Double = 0
    public var blueHue: Double = 0
    public var blueSaturation: Double = 0
    public init() {}

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        func v(_ k: CodingKeys) -> Double { (try? c.decodeIfPresent(Double.self, forKey: k)) ?? 0 }
        shadowsTint = v(.shadowsTint); redHue = v(.redHue); redSaturation = v(.redSaturation)
        greenHue = v(.greenHue); greenSaturation = v(.greenSaturation); blueHue = v(.blueHue); blueSaturation = v(.blueSaturation)
    }

    public var isDefault: Bool { self == CalibrationParams() }
}

/// STUB: returns the image unchanged until implemented. Runs early, right after noise
/// reduction (before dehaze and tone), like a camera profile tweak.
public enum Calibration {
    public static func apply(_ img: CIImage, _ p: CalibrationParams) -> CIImage { img }
}
