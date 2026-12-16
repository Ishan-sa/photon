import CoreImage

/// One colour wheel: hue 0…360°, saturation 0…100, luminance −100…100.
public struct GradeWheel: Codable, Equatable, Hashable, Sendable {
    public var hue: Double = 0
    public var saturation: Double = 0
    public var luminance: Double = 0
    public init() {}
    public init(hue: Double, saturation: Double, luminance: Double = 0) {
        self.hue = hue; self.saturation = saturation; self.luminance = luminance
    }
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        hue = (try? c.decodeIfPresent(Double.self, forKey: .hue)) ?? 0
        saturation = (try? c.decodeIfPresent(Double.self, forKey: .saturation)) ?? 0
        luminance = (try? c.decodeIfPresent(Double.self, forKey: .luminance)) ?? 0
    }
    public var isDefault: Bool { saturation == 0 && luminance == 0 }
}

/// Lightroom's Color Grading: shadows, midtones, highlights and global wheels.
public struct ColorGradingParams: Codable, Equatable, Hashable, Sendable {
    public var shadows = GradeWheel()
    public var midtones = GradeWheel()
    public var highlights = GradeWheel()
    public var global = GradeWheel()
    /// 0…100: how much the three ranges overlap (default 50).
    public var blending: Double = 50
    /// −100…100: moves the split between shadows and highlights (default 0).
    public var balance: Double = 0
    public init() {}

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        func w(_ k: CodingKeys) -> GradeWheel { (try? c.decodeIfPresent(GradeWheel.self, forKey: k)) ?? GradeWheel() }
        shadows = w(.shadows); midtones = w(.midtones); highlights = w(.highlights); global = w(.global)
        blending = (try? c.decodeIfPresent(Double.self, forKey: .blending)) ?? 50
        balance = (try? c.decodeIfPresent(Double.self, forKey: .balance)) ?? 0
    }

    /// True when no wheel does anything (blending/balance alone change nothing).
    public var isNeutral: Bool { shadows.isDefault && midtones.isDefault && highlights.isDefault && global.isDefault }
    public var isDefault: Bool { self == ColorGradingParams() }
}

/// STUB: returns the image unchanged until implemented. Runs after HSL and Point Color.
public enum ColorGrading {
    public static func apply(_ img: CIImage, _ p: ColorGradingParams) -> CIImage { img }
}
