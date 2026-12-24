import Foundation
import CoreGraphics

/// Lightroom "Basic" panel values. Exposure in EV (±5); everything else ±100.
///
/// White balance: `temperature`/`tint` are relative (−100…100) and are all a JPEG/PNG/HEIC uses.
/// A RAW also has `whiteBalance`, absolute Kelvin and tint like Lightroom's (nil = the camera's
/// as-shot value); the relative values still apply on top of it, so older sidecars (relative only)
/// render exactly as before. `profile` and `treatment` are the top of Lightroom's Basic panel.
public struct LightParams: Codable, Equatable, Hashable, Sendable {
    public var exposure: Double = 0
    public var contrast: Double = 0
    public var highlights: Double = 0
    public var shadows: Double = 0
    public var whites: Double = 0
    public var blacks: Double = 0
    public var temperature: Double = 0
    public var tint: Double = 0
    public var vibrance: Double = 0
    public var saturation: Double = 0
    /// Presence (−100…100): fine local contrast, mid-size local contrast, haze removal.
    public var texture: Double = 0
    public var clarity: Double = 0
    public var dehaze: Double = 0
    /// RAW white balance in Kelvin and tint, and the White Balance menu's choice.
    public var whiteBalance = WhiteBalance()
    /// The base look (Color, Neutral, Vivid…, Monochrome) and its amount.
    public var profile = ProfileSetting()
    /// Color or Black & White, and the B&W mix.
    public var treatment = Treatment()
    public init() {}

    private enum CodingKeys: String, CodingKey {
        case exposure, contrast, highlights, shadows, whites, blacks, temperature, tint, vibrance, saturation
        case texture, clarity, dehaze, whiteBalance, profile, treatment
        // flat aliases accepted when reading (light.kelvin=3200 from the harness or a hand-written patch)
        case kelvin, kelvinTint
    }

    // Missing keys fall back to defaults, so older or newer sidecars still load.
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        func v(_ k: CodingKeys) -> Double { (try? c.decodeIfPresent(Double.self, forKey: k)) ?? 0 }
        exposure = v(.exposure); contrast = v(.contrast); highlights = v(.highlights); shadows = v(.shadows)
        whites = v(.whites); blacks = v(.blacks); temperature = v(.temperature); tint = v(.tint)
        vibrance = v(.vibrance); saturation = v(.saturation)
        texture = v(.texture); clarity = v(.clarity); dehaze = v(.dehaze)
        whiteBalance = (try? c.decodeIfPresent(WhiteBalance.self, forKey: .whiteBalance)) ?? WhiteBalance()
        if let k = try? c.decodeIfPresent(Double.self, forKey: .kelvin) { whiteBalance.kelvin = WhiteBalance.clampKelvin(k); whiteBalance.mode = nil }
        if let t = try? c.decodeIfPresent(Double.self, forKey: .kelvinTint) { whiteBalance.tint = WhiteBalance.clampTint(t); whiteBalance.mode = nil }
        profile = (try? c.decodeIfPresent(ProfileSetting.self, forKey: .profile)) ?? ProfileSetting()
        treatment = (try? c.decodeIfPresent(Treatment.self, forKey: .treatment)) ?? Treatment()
    }

    /// The new groups are only written when set, so an untouched photo's sidecar stays as it was.
    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(exposure, forKey: .exposure); try c.encode(contrast, forKey: .contrast)
        try c.encode(highlights, forKey: .highlights); try c.encode(shadows, forKey: .shadows)
        try c.encode(whites, forKey: .whites); try c.encode(blacks, forKey: .blacks)
        try c.encode(temperature, forKey: .temperature); try c.encode(tint, forKey: .tint)
        try c.encode(vibrance, forKey: .vibrance); try c.encode(saturation, forKey: .saturation)
        try c.encode(texture, forKey: .texture); try c.encode(clarity, forKey: .clarity); try c.encode(dehaze, forKey: .dehaze)
        if !whiteBalance.isDefault { try c.encode(whiteBalance, forKey: .whiteBalance) }
        if !profile.isDefault { try c.encode(profile, forKey: .profile) }
        if !treatment.isDefault { try c.encode(treatment, forKey: .treatment) }
    }

    public var isDefault: Bool { self == LightParams() }
    /// Values handled by the tone kernel (everything except white balance).
    public var toneIsDefault: Bool {
        exposure == 0 && contrast == 0 && highlights == 0 && shadows == 0 && whites == 0 && blacks == 0
            && vibrance == 0 && saturation == 0
    }
}

public enum CropRatio: String, Codable, CaseIterable, Sendable {
    case free, original, r3x2, r4x3, r16x9, r1x1

    public var label: String {
        switch self {
        case .free: "Free"
        case .original: "Original"
        case .r3x2: "3 : 2"
        case .r4x3: "4 : 3"
        case .r16x9: "16 : 9"
        case .r1x1: "1 : 1"
        }
    }

    /// Width / height, or nil for free. `original` uses the image's own ratio.
    public func value(imageAspect: Double) -> Double? {
        switch self {
        case .free: nil
        case .original: imageAspect
        case .r3x2: imageAspect >= 1 ? 3.0 / 2 : 2.0 / 3
        case .r4x3: imageAspect >= 1 ? 4.0 / 3 : 3.0 / 4
        case .r16x9: imageAspect >= 1 ? 16.0 / 9 : 9.0 / 16
        case .r1x1: 1
        }
    }
}

/// Crop in normalised coordinates of the transformed output (top-left origin).
public struct CropRect: Codable, Equatable, Hashable, Sendable {
    public var x: Double = 0
    public var y: Double = 0
    public var w: Double = 1
    public var h: Double = 1
    public var ratio: CropRatio = .original
    public init() {}
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        x = (try? c.decodeIfPresent(Double.self, forKey: .x)) ?? 0
        y = (try? c.decodeIfPresent(Double.self, forKey: .y)) ?? 0
        w = (try? c.decodeIfPresent(Double.self, forKey: .w)) ?? 1
        h = (try? c.decodeIfPresent(Double.self, forKey: .h)) ?? 1
        ratio = (try? c.decodeIfPresent(CropRatio.self, forKey: .ratio)) ?? .original
    }
    public init(x: Double, y: Double, w: Double, h: Double, ratio: CropRatio = .free) {
        self.x = x; self.y = y; self.w = w; self.h = h; self.ratio = ratio
    }
    public var isFull: Bool { x <= 0 && y <= 0 && w >= 1 && h >= 1 }
}

public struct EditSettings: Codable, Equatable, Sendable {
    public var version: Int = 1
    public var light = LightParams()
    /// HSL / Color mixer.
    public var hsl = HSLParams()
    /// Sharpening and noise reduction.
    public var detail = DetailParams()
    /// Tone Curve (parametric + point curves).
    public var toneCurve = ToneCurveParams()
    /// Point Color swatches.
    public var pointColor = PointColorParams()
    /// Color Grading wheels.
    public var colorGrading = ColorGradingParams()
    /// Calibration: shadow tint and primaries.
    public var calibration = CalibrationParams()
    /// Lens Corrections: profile, chromatic aberration, distortion, vignetting.
    public var lens = LensParams()
    /// Effects: post-crop vignette and grain.
    public var effects = EffectsParams()
    /// Lens Blur: a background blurred by the photo's depth.
    public var lensBlur = LensBlurParams()
    /// HDR editing, and how the photo looks on a screen without it.
    public var hdr = HDRParams()
    public var transform = TransformParams()
    public var guides: [Guide] = []
    public var crop = CropRect()
    /// 90° clockwise turns applied to the photo before everything else (0–3).
    public var quarterTurns: Int = 0
    /// Adjustment layers above Develop, bottom first.
    public var layers: [Layer] = []
    /// A clip's trim and poster frame; nil for a photo, and then not written (see `clip`).
    public var video: VideoEdits?
    public init() {}

    private enum CodingKeys: String, CodingKey {
        case version, light, hsl, detail, toneCurve, pointColor, colorGrading, calibration, lens, effects, lensBlur, hdr
        case transform, guides, crop, quarterTurns, layers, video
    }

    /// In an encoder's `userInfo`: write the parts a file leaves out while they're untouched, too
    /// (History's step names and photon-cli look settings up by their paths).
    static let writesAll = CodingUserInfoKey(rawValue: "photon.settings.all")!

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(version, forKey: .version)
        try c.encode(light, forKey: .light)
        try c.encode(hsl, forKey: .hsl)
        try c.encode(detail, forKey: .detail)
        try c.encode(toneCurve, forKey: .toneCurve)
        try c.encode(pointColor, forKey: .pointColor)
        try c.encode(colorGrading, forKey: .colorGrading)
        try c.encode(calibration, forKey: .calibration)
        try c.encode(lens, forKey: .lens)
        try c.encode(effects, forKey: .effects)
        // a photo that doesn't use these is saved as it was before they came
        let all = encoder.userInfo[Self.writesAll] != nil
        if all || !lensBlur.isDefault { try c.encode(lensBlur, forKey: .lensBlur) }
        if all || !hdr.isDefault { try c.encode(hdr, forKey: .hdr) }
        try c.encode(transform, forKey: .transform)
        try c.encode(guides, forKey: .guides)
        try c.encode(crop, forKey: .crop)
        try c.encode(quarterTurns, forKey: .quarterTurns)
        try c.encode(layers, forKey: .layers)
        try c.encodeIfPresent(video, forKey: .video)
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        version = (try? c.decodeIfPresent(Int.self, forKey: .version)) ?? 1
        light = try c.decodeIfPresent(LightParams.self, forKey: .light) ?? LightParams()
        hsl = (try? c.decodeIfPresent(HSLParams.self, forKey: .hsl)) ?? HSLParams()
        detail = (try? c.decodeIfPresent(DetailParams.self, forKey: .detail)) ?? DetailParams()
        toneCurve = (try? c.decodeIfPresent(ToneCurveParams.self, forKey: .toneCurve)) ?? ToneCurveParams()
        pointColor = (try? c.decodeIfPresent(PointColorParams.self, forKey: .pointColor)) ?? PointColorParams()
        colorGrading = (try? c.decodeIfPresent(ColorGradingParams.self, forKey: .colorGrading)) ?? ColorGradingParams()
        calibration = (try? c.decodeIfPresent(CalibrationParams.self, forKey: .calibration)) ?? CalibrationParams()
        lens = (try? c.decodeIfPresent(LensParams.self, forKey: .lens)) ?? LensParams()
        effects = (try? c.decodeIfPresent(EffectsParams.self, forKey: .effects)) ?? EffectsParams()
        lensBlur = (try? c.decodeIfPresent(LensBlurParams.self, forKey: .lensBlur)) ?? LensBlurParams()
        hdr = (try? c.decodeIfPresent(HDRParams.self, forKey: .hdr)) ?? HDRParams()
        transform = try c.decodeIfPresent(TransformParams.self, forKey: .transform) ?? TransformParams()
        guides = try c.decodeIfPresent([Guide].self, forKey: .guides) ?? []
        crop = try c.decodeIfPresent(CropRect.self, forKey: .crop) ?? CropRect()
        quarterTurns = (((try? c.decodeIfPresent(Int.self, forKey: .quarterTurns)) ?? 0) % 4 + 4) % 4
        layers = (try? c.decodeIfPresent(LossyArray<Layer>.self, forKey: .layers))?.values ?? []
        video = ((try? c.decodeIfPresent(VideoEdits.self, forKey: .video)) ?? nil).flatMap { $0.isDefault ? nil : $0 }
    }

    public var isDefault: Bool {
        light.isDefault && hsl.isDefault && detail.isDefault && toneCurve.isDefault && pointColor.isDefault
            && colorGrading.isDefault && calibration.isDefault && lens.isDefault && effects.isDefault && lensBlur.isDefault && hdr.isDefault && transform == TransformParams() && guides.isEmpty && crop.isFull && quarterTurns == 0 && layers.isEmpty && video?.isDefault != false
    }

    /// The photo's size after its quarter turns.
    public func workingSize(_ sourceSize: CGSize) -> CGSize {
        quarterTurns % 2 == 0 ? sourceSize : CGSize(width: sourceSize.height, height: sourceSize.width)
    }

    /// Turns the photo 90°. Guides turn with it; Transform and crop start over, since they were
    /// measured against the old orientation (the crop keeps its ratio choice).
    public func rotated(clockwise: Bool, sourceSize: CGSize) -> EditSettings {
        var e = self
        let s = workingSize(sourceSize)
        e.quarterTurns = ((quarterTurns + (clockwise ? 1 : -1)) % 4 + 4) % 4
        e.guides = guides.map { g in
            clockwise
                ? Guide(x1: s.height - g.y1, y1: g.x1, x2: s.height - g.y2, y2: g.x2)
                : Guide(x1: g.y1, y1: s.width - g.x1, x2: g.y2, y2: s.width - g.x2)
        }
        e.transform = TransformParams()
        // turned because it lay on its side: its plumb lines are other ones now, found again
        e.transform.upright = UprightCorrection(mode: transform.upright.mode)
        var c = CropRect(); c.ratio = crop.ratio
        e.crop = c
        let q = QuarterTurn(clockwise: clockwise, W: Double(s.width), H: Double(s.height))
        e.layers = layers.map { $0.turned(q) }
        e.lensBlur = lensBlur.turned(q)
        return e
    }

    /// Settings that copy/paste between photos (guides, crop and rotation are photo-specific).
    /// Layers come along with fresh ids, so each photo's layers stay independent.
    public func pasting(onto target: EditSettings) -> EditSettings {
        var t = target
        t.light = light
        t.hsl = hsl
        t.detail = detail
        t.toneCurve = toneCurve
        t.pointColor = pointColor
        t.colorGrading = colorGrading
        t.calibration = calibration
        t.lens = lens
        t.effects = effects
        // the Focus and Blur brushes were painted on one photo's content
        t.lensBlur = lensBlur
        t.lensBlur.strokes = target.lensBlur.strokes
        t.hdr = hdr
        t.transform = transform
        // Upright's mode travels, and is worked out for the target from its own lines (Lightroom's
        // "Upright Mode"); its own correction stays when it's the same mode. Guides stay with their
        // photo, and Guided with them.
        let u = transform.upright.mode
        t.transform.upright = u == target.transform.upright.mode || u == .guided ? target.transform.upright : UprightCorrection(mode: u)
        // Fill images belong to the photo they were made on, so Remove fills don't travel, and the
        // target keeps its own; its Clone and Heal strokes too, unless the source brings some.
        // A Retouch layer left with nothing on it is dropped.
        let strokesTravel = layers.contains { if case .retouch(let r) = $0.adjustment { !r.strokes.isEmpty } else { false } }
        let own = target.layers.filter {
            if case .retouch(let r) = $0.adjustment { !r.fills.isEmpty || (!strokesTravel && !r.strokes.isEmpty) } else { false }
        }
        t.layers = own + layers.compactMap { src in
            var l = src
            l.id = UUID()
            if case .retouch(var r) = l.adjustment {
                r.fills = []
                if r.strokes.isEmpty { return nil }
                l.adjustment = .retouch(r)
            }
            return l.movedSpots(onto: target.layers)
        }
        return t
    }
}
