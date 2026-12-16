import CoreImage

/// Lightroom's Auto (tone): picks Exposure, Contrast, Highlights, Shadows, Whites and Blacks
/// for this photo. STUB: returns the current values until implemented.
public enum AutoTone {
    /// The photo's Light with the tone sliders set automatically; white balance, presence and
    /// colour sliders are kept as they are.
    public static func estimate(_ src: SourceImage, _ e: EditSettings) -> LightParams { e.light }
}
