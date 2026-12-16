import CoreImage

/// One Point Color swatch: a picked colour and how to shift colours near it.
public struct PointColorSwatch: Codable, Equatable, Hashable, Sendable, Identifiable {
    public var id = UUID()
    /// The picked colour, sRGB display values 0…1.
    public var color: RGB
    /// Shifts, −100…100.
    public var hueShift: Double = 0
    public var saturationShift: Double = 0
    public var luminanceShift: Double = 0
    /// 0…100: how far from the picked colour the change reaches (default 50).
    public var range: Double = 50
    public init(color: RGB) { self.color = color }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = (try? c.decodeIfPresent(UUID.self, forKey: .id)) ?? UUID()
        color = (try? c.decodeIfPresent(RGB.self, forKey: .color)) ?? RGB(0.5, 0.5, 0.5)
        hueShift = (try? c.decodeIfPresent(Double.self, forKey: .hueShift)) ?? 0
        saturationShift = (try? c.decodeIfPresent(Double.self, forKey: .saturationShift)) ?? 0
        luminanceShift = (try? c.decodeIfPresent(Double.self, forKey: .luminanceShift)) ?? 0
        range = (try? c.decodeIfPresent(Double.self, forKey: .range)) ?? 50
    }
}

/// Lightroom's Point Color: up to 8 picked colours, each with its own shifts.
public struct PointColorParams: Codable, Equatable, Hashable, Sendable {
    public static let maxSwatches = 8
    public var swatches: [PointColorSwatch] = []
    public init() {}

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        swatches = Array(((try? c.decodeIfPresent([PointColorSwatch].self, forKey: .swatches)) ?? []).prefix(Self.maxSwatches))
    }

    public var isDefault: Bool { swatches.isEmpty }
}

/// STUB: returns the image unchanged until implemented. Runs after HSL.
public enum PointColor {
    public static func apply(_ img: CIImage, _ p: PointColorParams) -> CIImage { img }
}
