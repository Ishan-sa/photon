import CoreGraphics
import Foundation

/// Lightroom's Quick Develop: a step up or down on each photo from where it is, so a selection keeps
/// its differences (Auto Sync and Sync give every photo the same value instead).
public enum QuickDevelop {
    public enum Control: String, CaseIterable, Sendable {
        case temperature, tint, exposure, contrast, highlights, shadows, whites, blacks, texture, clarity, dehaze, vibrance, saturation, sharpening

        public var label: String { self == .temperature ? "Temperature" : rawValue.prefix(1).uppercased() + rawValue.dropFirst() }

        var path: WritableKeyPath<EditSettings, Double> {
            switch self {
            // on a RAW these two shift its Kelvin and tint, whatever they are (LightParams.effectiveWhiteBalance)
            case .temperature: \.light.temperature
            case .tint: \.light.tint
            case .exposure: \.light.exposure
            case .contrast: \.light.contrast
            case .highlights: \.light.highlights
            case .shadows: \.light.shadows
            case .whites: \.light.whites
            case .blacks: \.light.blacks
            case .texture: \.light.texture
            case .clarity: \.light.clarity
            case .dehaze: \.light.dehaze
            case .vibrance: \.light.vibrance
            case .saturation: \.light.saturation
            case .sharpening: \.detail.sharpenAmount
            }
        }

        public var range: ClosedRange<Double> {
            switch self {
            case .exposure: HDRSource.exposureRange       // ±5 on all but merged HDR photos: EditSettings.fitting
            case .sharpening: 0...150
            default: -100...100
            }
        }

        /// The single arrow and the double arrow.
        public var step: Double { self == .exposure ? 1.0 / 3 : 5 }
        public var bigStep: Double { self == .exposure ? 1 : 20 }
    }

    public static func value(_ e: EditSettings, _ c: Control) -> Double { e[keyPath: c.path] }

    /// `c` moved by `by` from where it is, kept in its range.
    public static func nudge(_ e: EditSettings, _ c: Control, by: Double) -> EditSettings {
        guard by.isFinite else { return e }
        var out = e
        var v = e[keyPath: c.path] + by
        if c == .exposure {
            // thirds of a stop stay thirds: 0.33, 0.67, 1.00
            let third = (v * 3).rounded() / 3
            if abs(third - v) < 0.011 { v = third }
        }
        v = (v * 100).rounded() / 100
        out[keyPath: c.path] = min(max(v, c.range.lowerBound), c.range.upperBound)
        return out
    }

    /// A white balance from the menu but Auto and Custom. Light sources are for RAWs: other photos stay.
    public static func whiteBalance(_ e: EditSettings, _ mode: WhiteBalanceMode, isRAW: Bool) -> EditSettings {
        var out = e
        if mode == .asShot { out.light.resetWhiteBalance() }
        else if isRAW, let p = mode.preset { out.light.setRAWWhiteBalance(kelvin: p.kelvin, tint: p.tint, mode: mode) }
        return out
    }

    /// The Basic panel's Auto: the tone sliders only, from an estimate made for this photo.
    public static func tone(_ e: EditSettings, from auto: LightParams) -> EditSettings {
        var out = e
        out.light.exposure = auto.exposure; out.light.contrast = auto.contrast
        out.light.highlights = auto.highlights; out.light.shadows = auto.shadows
        out.light.whites = auto.whites; out.light.blacks = auto.blacks
        return out
    }

    /// Crop Ratio, on a photo of this size (before its quarter turns).
    public static func crop(_ e: EditSettings, _ ratio: CropRatio, sourceSize: CGSize) -> EditSettings {
        var out = e
        out.crop = CropKeys.applyRatio(e.crop, ratio: ratio, imageSize: e.workingSize(sourceSize))
        return out
    }
}
