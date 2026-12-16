import CoreImage

/// Lens Corrections, like Lightroom's panel.
public struct LensParams: Codable, Equatable, Hashable, Sendable {
    /// RAW only: let the RAW decoder apply the camera's lens correction, where it supports it.
    public var profile = false
    /// Remove colour fringes along high-contrast edges.
    public var removeChromaticAberration = false
    /// −100 (fix pincushion) … 100 (fix barrel).
    public var distortion: Double = 0
    /// −100 (darken corners) … 100 (brighten corners): undo lens vignetting before the crop.
    public var vignetting: Double = 0
    /// 0…100: how far the vignetting correction reaches in from the corners.
    public var vignettingMidpoint: Double = 50
    public init() {}

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        profile = (try? c.decodeIfPresent(Bool.self, forKey: .profile)) ?? false
        removeChromaticAberration = (try? c.decodeIfPresent(Bool.self, forKey: .removeChromaticAberration)) ?? false
        distortion = (try? c.decodeIfPresent(Double.self, forKey: .distortion)) ?? 0
        vignetting = (try? c.decodeIfPresent(Double.self, forKey: .vignetting)) ?? 0
        vignettingMidpoint = (try? c.decodeIfPresent(Double.self, forKey: .vignettingMidpoint)) ?? 50
    }

    public var isDefault: Bool { self == LensParams() }
}

/// STUB: returns the image unchanged until implemented. Runs right after the photo is decoded
/// and turned, before noise reduction and tone. (The RAW profile is applied in `SourceImage`.)
public enum Lens {
    public static func apply(_ img: CIImage, _ p: LensParams) -> CIImage { img }
}
