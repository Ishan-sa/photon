import Foundation

/// The labelled groups inside Lightroom's Develop panels (Basic's Tone and Presence, HSL's Hue,
/// Detail's Sharpening…). Holding ⌥ turns each label into "Reset <group>", and a double-click on
/// the label resets it too; photon-cli's reset-group does the same from the command line.
public enum DevelopGroup: String, CaseIterable, Sendable {
    case whiteBalance, tone, presence
    case hue, saturation, luminance, bwMix
    case sharpening, noiseReduction
    case vignette, grain
    case region

    /// The label as the panel shows it.
    public var label: String {
        switch self {
        case .whiteBalance: "White Balance"
        case .tone: "Tone"
        case .presence: "Presence"
        case .hue: "Hue"
        case .saturation: "Saturation"
        case .luminance: "Luminance"
        case .bwMix: "B&W Mix"
        case .sharpening: "Sharpening"
        case .noiseReduction: "Noise Reduction"
        case .vignette: "Post-Crop Vignetting"
        case .grain: "Grain"
        case .region: "Region"
        }
    }

    /// What ⌥ turns the label into, and the History step's name.
    public var resetTitle: String { "Reset \(label)" }

    /// Puts the group's values back to their defaults; everything else stays.
    public func reset(_ e: inout EditSettings) {
        let d = EditSettings()
        switch self {
        case .whiteBalance: e.light.resetWhiteBalance()
        case .tone:
            e.light.exposure = 0; e.light.contrast = 0; e.light.highlights = 0
            e.light.shadows = 0; e.light.whites = 0; e.light.blacks = 0
        case .presence:
            e.light.texture = 0; e.light.clarity = 0; e.light.dehaze = 0
            e.light.vibrance = 0; e.light.saturation = 0
        case .hue: e.hsl.hue = d.hsl.hue
        case .saturation: e.hsl.saturation = d.hsl.saturation
        case .luminance: e.hsl.luminance = d.hsl.luminance
        case .bwMix: e.light.treatment.mix = d.light.treatment.mix
        case .sharpening:
            e.detail.sharpenAmount = d.detail.sharpenAmount; e.detail.sharpenRadius = d.detail.sharpenRadius
            e.detail.sharpenDetail = d.detail.sharpenDetail; e.detail.sharpenMasking = d.detail.sharpenMasking
        case .noiseReduction:
            e.detail.noiseLuminance = d.detail.noiseLuminance; e.detail.noiseColor = d.detail.noiseColor
        case .vignette:
            let g = (e.effects.grainAmount, e.effects.grainSize, e.effects.grainRoughness)
            e.effects = d.effects
            (e.effects.grainAmount, e.effects.grainSize, e.effects.grainRoughness) = g
        case .grain:
            e.effects.grainAmount = d.effects.grainAmount; e.effects.grainSize = d.effects.grainSize
            e.effects.grainRoughness = d.effects.grainRoughness
        case .region:
            // the parametric curve and its splits; the point curves stay
            let points = (e.toneCurve.rgb, e.toneCurve.red, e.toneCurve.green, e.toneCurve.blue)
            e.toneCurve = d.toneCurve
            (e.toneCurve.rgb, e.toneCurve.red, e.toneCurve.green, e.toneCurve.blue) = points
        }
    }

    /// The settings with this group reset.
    public func resetting(_ e: EditSettings) -> EditSettings {
        var out = e
        reset(&out)
        return out
    }

    /// True when the group is already at its defaults (its Reset does nothing).
    public func isDefault(_ e: EditSettings) -> Bool { resetting(e) == e }

    /// A group by its raw value or its label, any case ("tone", "Noise Reduction", "noise-reduction").
    public static func named(_ s: String) -> DevelopGroup? {
        let k = s.lowercased().filter { $0.isLetter }
        return allCases.first { $0.rawValue.lowercased() == k || $0.label.lowercased().filter(\.isLetter) == k }
            ?? (k == "wb" ? .whiteBalance : k == "postcropvignette" ? .vignette : nil)
    }
}
