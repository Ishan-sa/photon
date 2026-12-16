import CoreImage

/// Basic panel's Presence sliders: Texture, Clarity, Dehaze (LightParams, −100…100).
/// Radii are a fraction of the image's long edge, so a preview proxy matches the export.
/// STUB: returns the image unchanged until implemented.
public enum Presence {
    /// Dehaze runs before tone (on the decoded photo).
    public static func dehaze(_ img: CIImage, _ l: LightParams) -> CIImage { img }
    /// Texture and Clarity run after tone.
    public static func localContrast(_ img: CIImage, _ l: LightParams) -> CIImage { img }
}
