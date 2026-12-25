import Foundation
import ImageIO

/// Develop settings as Lightroom and Camera Raw keep them (`crs:`), written: `XMPDevelop` and
/// `LightroomDevelop` the other way round. A value that's where Photon starts is written only over one
/// that's there already, so what a file doesn't say stays Lightroom's own default.
///
/// Masks, healing, Remove and Point Color aren't written, and the ones a file has stay in it.
enum XMPDevelopWriter {
    static let bands = ["Red", "Orange", "Yellow", "Green", "Aqua", "Blue", "Purple", "Magenta"]
    /// The process version Lightroom gives a photo that has none (without one it reads 2003's sliders).
    static let process = "15.4"

    /// Puts `e` into `meta`; gives back what Lightroom has no place for, or Photon can't say its way.
    static func put(_ e: EditSettings, into meta: CGMutableImageMetadata, photo: LightroomDevelop.Photo) -> [String] {
        let ns = XMPDevelop.namespace as CFString, crs = "crs" as CFString
        CGImageMetadataRegisterNamespaceForPrefix(meta, ns, crs, nil)
        let was = XMPDevelop.tree(meta)
        guard !e.isDefault || !was.isEmpty else { return [] }
        var left: [String] = []

        func remove(_ k: String) { CGImageMetadataRemoveTagWithPath(meta, nil, "crs:\(k)" as CFString) }
        func text(_ k: String, _ v: String) {
            guard let t = CGImageMetadataTagCreate(ns, crs, k as CFString, .string, v as CFString) else { return }
            CGImageMetadataSetTagWithPath(meta, nil, "crs:\(k)" as CFString, t)
        }
        /// `places`: the digits after the point (Lightroom's sliders are whole numbers but a few).
        func number(_ k: String, _ v: Double, from start: Double = 0, places: Int = 0, signed: Bool = true, always: Bool = false) {
            guard v.isFinite, always || was[k] != nil || abs(v - start) > 0.5 * pow(10, Double(-places)) - 1e-9 else { return }
            var s = String(format: "%.\(places)f", locale: Locale(identifier: "en_US_POSIX"), v)
            if Double(s) == 0 { s = s.replacingOccurrences(of: "-", with: "") }
            text(k, signed && (Double(s) ?? 0) > 0 ? "+" + s : s)
        }
        func flag(_ k: String, _ on: Bool, from start: Bool = false) { if was[k] != nil || on != start { text(k, on ? "True" : "False") } }

        remove("AlreadyApplied")
        if (was["ProcessVersion"]?.string).flatMap(Double.init) ?? 0 < 6.7 { text("ProcessVersion", process) }
        text("HasSettings", "True")

        // MARK: Light and colour
        let l = e.light
        number("Exposure2012", l.exposure, places: 2)
        for (k, v) in [("Contrast2012", l.contrast), ("Highlights2012", l.highlights), ("Shadows2012", l.shadows), ("Whites2012", l.whites), ("Blacks2012", l.blacks),
                       ("Texture", l.texture), ("Clarity2012", l.clarity), ("Dehaze", l.dehaze), ("Vibrance", l.vibrance), ("Saturation", l.saturation)] { number(k, v) }
        if photo.isRAW {
            if let k = l.whiteBalance.kelvin, let t = l.whiteBalance.tint {
                let w = AdobeWhiteBalance.adobe(kelvin: k, tint: t)
                text("WhiteBalance", "Custom")
                number("Temperature", w.kelvin, signed: false, always: true); number("Tint", w.tint, always: true)
            } else {
                if was["WhiteBalance"] != nil { text("WhiteBalance", "As Shot"); remove("Temperature"); remove("Tint") }
                if !l.whiteBalance.isDefault { left.append("White balance") }
            }
            if l.temperature != 0 || l.tint != 0 { left.append("Warmth and tint on top of the white balance") }
        } else {
            if l.temperature != 0 || l.tint != 0 || was["WhiteBalance"] != nil { text("WhiteBalance", l.temperature != 0 || l.tint != 0 ? "Custom" : "As Shot") }
            number("IncrementalTemperature", l.temperature); number("IncrementalTint", l.tint)
        }
        flag("ConvertToGrayscale", l.treatment.monochrome)
        for (i, b) in bands.enumerated() {
            number("HueAdjustment" + b, e.hsl.hue[i]); number("SaturationAdjustment" + b, e.hsl.saturation[i]); number("LuminanceAdjustment" + b, e.hsl.luminance[i])
            if l.treatment.monochrome { number("GrayMixer" + b, l.treatment.mix[i]) }
        }

        // MARK: Curves, grading, calibration
        let c = e.toneCurve, curve = ToneCurveParams()
        number("ParametricShadows", c.shadows); number("ParametricDarks", c.darks); number("ParametricLights", c.lights); number("ParametricHighlights", c.highlights)
        number("ParametricShadowSplit", c.shadowSplit, from: curve.shadowSplit, signed: false)
        number("ParametricMidtoneSplit", c.midSplit, from: curve.midSplit, signed: false)
        number("ParametricHighlightSplit", c.highlightSplit, from: curve.highlightSplit, signed: false)
        for (k, points) in [("ToneCurvePV2012", c.rgb), ("ToneCurvePV2012Red", c.red), ("ToneCurvePV2012Green", c.green), ("ToneCurvePV2012Blue", c.blue)]
        where was[k] != nil || points != ToneCurveParams.identity {
            let list = points.map { "\(Int(min(max($0.x, 0), 255).rounded())), \(Int(min(max($0.y, 0), 255).rounded()))" }
            guard let t = CGImageMetadataTagCreate(ns, crs, k as CFString, .arrayOrdered, list as CFArray) else { continue }
            CGImageMetadataSetTagWithPath(meta, nil, "crs:\(k)" as CFString, t)
            if k == "ToneCurvePV2012" { text("ToneCurveName2012", points == ToneCurveParams.identity ? "Linear" : "Custom") }
        }
        let g = e.colorGrading
        func wheel(_ w: GradeWheel, _ hue: String, _ sat: String, _ lum: String) { number(hue, w.hue, signed: false); number(sat, w.saturation, signed: false); number(lum, w.luminance) }
        wheel(g.shadows, "SplitToningShadowHue", "SplitToningShadowSaturation", "ColorGradeShadowLum")
        wheel(g.highlights, "SplitToningHighlightHue", "SplitToningHighlightSaturation", "ColorGradeHighlightLum")
        wheel(g.midtones, "ColorGradeMidtoneHue", "ColorGradeMidtoneSat", "ColorGradeMidtoneLum")
        wheel(g.global, "ColorGradeGlobalHue", "ColorGradeGlobalSat", "ColorGradeGlobalLum")
        number("SplitToningBalance", g.balance)
        // (without one Lightroom takes the wheels for Split Toning, a full blend)
        if !g.isNeutral || was["ColorGradeBlending"] != nil { number("ColorGradeBlending", g.blending, signed: false, always: true) }
        let a = e.calibration
        for (k, v) in [("ShadowTint", a.shadowsTint), ("RedHue", a.redHue), ("RedSaturation", a.redSaturation), ("GreenHue", a.greenHue), ("GreenSaturation", a.greenSaturation),
                       ("BlueHue", a.blueHue), ("BlueSaturation", a.blueSaturation)] { number(k, v) }

        // MARK: Detail, lens, effects
        let d = e.detail, plain = DetailParams()
        number("Sharpness", d.sharpenAmount, signed: false); number("SharpenRadius", d.sharpenRadius, from: plain.sharpenRadius, places: 1)
        number("SharpenDetail", d.sharpenDetail, from: plain.sharpenDetail, signed: false); number("SharpenEdgeMasking", d.sharpenMasking, signed: false)
        number("LuminanceSmoothing", d.noiseLuminance, signed: false); number("ColorNoiseReduction", d.noiseColor, signed: false)
        let n = e.lens, lens = LensParams()
        // (off in Lightroom until somebody turns it on, on in Photon)
        if photo.isRAW { text("LensProfileEnable", n.profile ? "1" : "0") }
        number("LensProfileVignettingScale", n.profileVignetting, from: lens.profileVignetting, signed: false)
        if was["AutoLateralCA"] != nil || n.removeChromaticAberration { text("AutoLateralCA", n.removeChromaticAberration ? "1" : "0") }
        for (k, v, s) in [("DefringePurpleAmount", n.purpleAmount, lens.purpleAmount), ("DefringePurpleHueLo", n.purpleHueLow, lens.purpleHueLow), ("DefringePurpleHueHi", n.purpleHueHigh, lens.purpleHueHigh),
                          ("DefringeGreenAmount", n.greenAmount, lens.greenAmount), ("DefringeGreenHueLo", n.greenHueLow, lens.greenHueLow), ("DefringeGreenHueHi", n.greenHueHigh, lens.greenHueHigh),
                          ("VignetteMidpoint", n.vignettingMidpoint, lens.vignettingMidpoint)] { number(k, v, from: s, signed: false) }
        number("LensManualDistortionAmount", n.distortion); number("VignetteAmount", n.vignetting)
        let f = e.effects, effects = EffectsParams()
        number("PostCropVignetteAmount", f.vignetteAmount); number("PostCropVignetteRoundness", f.vignetteRoundness)
        for (k, v, s) in [("PostCropVignetteMidpoint", f.vignetteMidpoint, effects.vignetteMidpoint), ("PostCropVignetteFeather", f.vignetteFeather, effects.vignetteFeather),
                          ("PostCropVignetteHighlightContrast", f.vignetteHighlights, effects.vignetteHighlights), ("GrainAmount", f.grainAmount, effects.grainAmount),
                          ("GrainSize", f.grainSize, effects.grainSize), ("GrainFrequency", f.grainRoughness, effects.grainRoughness)] { number(k, v, from: s, signed: false) }
        if f.vignetteAmount != 0, was["PostCropVignetteStyle"] == nil { text("PostCropVignetteStyle", "1") }

        XMPLensBlurHDR.put(e, into: meta)
        geometry(e, photo, was: was, number: { number($0, $1, from: $2, places: $3, signed: $4) }, text: text, remove: remove)
        if e.quarterTurns % 4 != 0 || CGImageMetadataCopyTagWithPath(meta, nil, "tiff:Orientation" as CFString) != nil {
            let o = (1...8).first { LightroomDevelop.turns(from: photo.file, to: $0) == ((e.quarterTurns % 4) + 4) % 4 } ?? photo.file
            CGImageMetadataSetValueWithPath(meta, nil, "tiff:Orientation" as CFString, String(o) as CFString)
        }

        // MARK: What doesn't go
        let now = LightroomDevelop.convert(XMPDevelop.tree(meta), photo: photo)?.settings ?? EditSettings()
        if now.light.profile != l.profile { left.append("Profile") }
        if !e.layers.isEmpty { left.append("Masks, healing and Remove") }
        if !e.pointColor.isDefault { left.append("Point Color") }
        if e.transform.upright.mode == .guided { left.append("Upright: Guided") }
        if !e.lensBlur.strokes.isEmpty { left.append("Lens Blur's Refine strokes") }
        return left
    }

    /// `file`'s settings, with what the photo has that `put` has no place for and the file (`tree`) says nothing about:
    /// saving and reading back never takes a mask or a swatch away.
    static func reading(_ file: EditSettings, _ tree: [String: LuaValue], over own: EditSettings, isRAW: Bool) -> EditSettings {
        var e = file
        if e.layers.isEmpty { e.layers = own.layers }
        if (tree["PointColors"]?.array ?? []).isEmpty { e.pointColor = own.pointColor }
        if tree["CameraProfile"] == nil, tree["Look"] == nil, !e.light.treatment.monochrome || own.light.treatment.monochrome { e.light.profile = own.light.profile }
        if isRAW {
            e.light.temperature = own.light.temperature; e.light.tint = own.light.tint
            if tree["WhiteBalance"] == nil { e.light.whiteBalance = own.light.whiteBalance }
            // Lightroom's numbers are whole ones: the same white balance is the one the photo has, menu choice and all
            if let k = own.light.whiteBalance.kelvin, let t = own.light.whiteBalance.tint, let fk = e.light.whiteBalance.kelvin, let ft = e.light.whiteBalance.tint,
               AdobeWhiteBalance.adobe(kelvin: k, tint: t) == AdobeWhiteBalance.adobe(kelvin: fk, tint: ft) { e.light.whiteBalance = own.light.whiteBalance }
        }
        if e.transform.upright.mode == own.transform.upright.mode || (tree["PerspectiveUpright"] == nil && own.transform.upright.mode == .guided) {
            e.transform.upright = own.transform.upright; e.guides = own.guides
        }
        if e.lensBlur.strokes.isEmpty, e.lensBlur.active == own.lensBlur.active { e.lensBlur.strokes = own.lensBlur.strokes }
        e.transform.constrainCrop = own.transform.constrainCrop
        if e.crop.isFull == own.crop.isFull { e.crop.ratio = own.crop.ratio }
        e.video = own.video
        return e
    }

    /// The crop with its angle, and Transform: `LightroomDevelop`'s `geometry`, backwards.
    private static func geometry(_ e: EditSettings, _ photo: LightroomDevelop.Photo, was: [String: LuaValue],
                                 number: (String, Double, Double, Int, Bool) -> Void, text: (String, String) -> Void, remove: (String) -> Void) {
        let shown = (1...8).first { LightroomDevelop.turns(from: photo.file, to: $0) == ((e.quarterTurns % 4) + 4) % 4 } ?? photo.shown
        let sideways = shown >= 5, W = max(sideways ? photo.height : photo.width, 1), H = max(sideways ? photo.width : photo.height, 1)
        let t = e.transform, short = min(W, H), k = 0.43 / 0.6
        number("PerspectiveVertical", min(max(-t.vertical * short / (k * H), -100), 100), 0, 0, true)
        number("PerspectiveHorizontal", min(max(t.horizontal * short / (k * W), -100), 100), 0, 0, true)
        number("PerspectiveAspect", t.aspect, 0, 0, true)
        number("PerspectiveScale", t.scale, 100, 0, false)
        let modes: [UprightMode: Int] = [.off: 0, .auto: 1, .full: 2, .level: 3, .vertical: 4]
        // (guided is told by its guides, which aren't written: nothing said, reading leaves them be)
        if t.upright.mode == .guided { remove("PerspectiveUpright") } else { number("PerspectiveUpright", Double(modes[t.upright.mode] ?? 0), 0, 0, false) }
        // all of the straightening is the crop's angle, as Lightroom's Straighten tool leaves it
        number("PerspectiveRotate", 0, 0, 1, true)
        let angle = -t.rotate, q = angle * .pi / 180
        let ox = t.offsetX / 100 * W, oy = t.offsetY / 100 * H
        number("PerspectiveX", (ox * cos(q) - oy * sin(q)) / W * 100, 0, 1, true)
        number("PerspectiveY", (ox * sin(q) + oy * cos(q)) / H * 100, 0, 1, true)

        guard !e.crop.isFull || angle != 0 else {
            if was["HasCrop"] != nil { text("HasCrop", "False") }
            for k in ["CropLeft", "CropTop", "CropRight", "CropBottom", "CropAngle"] { remove(k) }
            return
        }
        /// One of the crop's corners (each 0 or 1), on the stored picture.
        func corner(_ x: Double, _ y: Double) -> (x: Double, y: Double) {
            let p = LightroomDevelop.shown(x, y, shown)           // which corner of the picture as it's shown that is
            let X = (e.crop.x + p.x * e.crop.w - 0.5) * W, Y = (e.crop.y + p.y * e.crop.h - 0.5) * H
            let back = [6: 8, 8: 6][shown] ?? shown
            return LightroomDevelop.shown((X * cos(q) - Y * sin(q)) / W + 0.5, (X * sin(q) + Y * cos(q)) / H + 0.5, back)
        }
        let a = corner(0, 0), b = corner(1, 1)
        func f(_ v: Double) -> String { String(format: "%.6f", locale: Locale(identifier: "en_US_POSIX"), min(max(v, 0), 1)) }
        text("HasCrop", "True")
        text("CropLeft", f(a.x)); text("CropTop", f(a.y)); text("CropRight", f(b.x)); text("CropBottom", f(b.y))
        text("CropAngle", String(format: "%.4f", locale: Locale(identifier: "en_US_POSIX"), angle * ([2, 4, 5, 7].contains(shown) ? -1 : 1)))
        text("CropConstrainToWarp", "0")
    }
}

extension AdobeWhiteBalance {
    /// `decoder`, backwards: what Lightroom calls a white balance of Photon's.
    static func adobe(kelvin: Double, tint: Double) -> (kelvin: Double, tint: Double) {
        guard kelvin.isFinite, tint.isFinite, kelvin > 0 else { return (kelvin, tint) }
        let a = 1e6 / kelvin - 7.22, b = tint + 29.84, det = 0.933 * 1.353 + 0.152 * 0.077
        let m = (1.353 * a + 0.152 * b) / det, t = (0.933 * b - 0.077 * a) / det
        return (min(max(1e6 / max(m, 1), 2000), 50000).rounded(), min(max(t, -150), 150).rounded())
    }
}
