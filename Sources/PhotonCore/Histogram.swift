import CoreImage

/// RGB + luminance histogram of a rendered image, for the Develop panel.
public struct Histogram: Equatable, Sendable {
    public static let bins = 128
    /// Counts per bin (0 = black … bins−1 = white), in display (sRGB) values.
    public var red: [Float] = []
    public var green: [Float] = []
    public var blue: [Float] = []
    public var luminance: [Float] = []
    /// Share of pixels clipped to pure black / pure white in any channel.
    public var shadowClipping: Float = 0
    public var highlightClipping: Float = 0
    public init() {}

    /// STUB: returns an empty histogram until implemented.
    public static func compute(_ img: CIImage, context: CIContext) -> Histogram { Histogram() }
}

/// Lightroom's clipping warning: blown highlights in red, crushed shadows in blue.
/// STUB: returns the image unchanged until implemented.
public enum ClippingOverlay {
    public static func apply(_ img: CIImage) -> CIImage { img }
}
