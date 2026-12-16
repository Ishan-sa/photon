import CoreImage

/// Effects panel: post-crop vignette and film grain.
public struct EffectsParams: Codable, Equatable, Hashable, Sendable {
    public var vignetteAmount: Double = 0       // −100 (darken) … 100 (lighten)
    public var vignetteMidpoint: Double = 50    // 0…100
    public var vignetteRoundness: Double = 0    // −100 (rectangular) … 100 (circular)
    public var vignetteFeather: Double = 50     // 0…100
    public var vignetteHighlights: Double = 0   // 0…100: keep bright areas bright under a dark vignette
    public var grainAmount: Double = 0          // 0…100
    public var grainSize: Double = 25           // 0…100
    public var grainRoughness: Double = 50      // 0…100
    public init() {}

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        func v(_ k: CodingKeys, _ d: Double) -> Double { (try? c.decodeIfPresent(Double.self, forKey: k)) ?? d }
        vignetteAmount = v(.vignetteAmount, 0); vignetteMidpoint = v(.vignetteMidpoint, 50)
        vignetteRoundness = v(.vignetteRoundness, 0); vignetteFeather = v(.vignetteFeather, 50)
        vignetteHighlights = v(.vignetteHighlights, 0)
        grainAmount = v(.grainAmount, 0); grainSize = v(.grainSize, 25); grainRoughness = v(.grainRoughness, 50)
    }

    public var isDefault: Bool { self == EffectsParams() }
}

/// STUB: returns the image unchanged until implemented. Runs last, on the cropped frame.
/// `scale` = this image's pixels per full-resolution pixel (preview proxies are below 1).
public enum Effects {
    public static func apply(_ img: CIImage, _ p: EffectsParams, scale: CGFloat) -> CIImage { img }
}
