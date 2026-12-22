import CoreGraphics
import CoreImage
import Foundation
import Testing
@testable import PhotonCore

/// Flat photos of one colour, and every stage of Photos mode's pipeline with its controls set, for
/// measuring what a stage does to a colour outside sRGB, to light above white and to a grey.
enum PhotoColours {
    static let proPhoto = CGColorSpace(name: CGColorSpace.rommrgb)!
    static let linear = CGColorSpace(name: CGColorSpace.extendedLinearSRGB)!

    /// A flat 16-bit TIFF of these numbers in `space`.
    static func flat(_ c: [Double], in space: CGColorSpace = proPhoto, w: Int = 96, h: Int = 64, dir: URL) throws -> SourceImage {
        try picture(w, h, in: space, dir: dir) { _, _ in c }
    }

    static func picture(_ w: Int, _ h: Int, in space: CGColorSpace = proPhoto, dir: URL, _ px: (Int, Int) -> [Double]) throws -> SourceImage {
        var data = [UInt16](repeating: 65535, count: w * h * 4)
        for y in 0..<h { for x in 0..<w { for (k, v) in px(x, y).enumerated() { data[(y * w + x) * 4 + k] = UInt16((min(1, max(0, v)) * 65535).rounded()) } } }
        let cg = CGImage(width: w, height: h, bitsPerComponent: 16, bitsPerPixel: 64, bytesPerRow: w * 8, space: space,
                         bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipLast.rawValue | CGBitmapInfo.byteOrder16Little.rawValue),
                         provider: CGDataProvider(data: data.withUnsafeBytes { Data($0) } as CFData)!, decode: nil, shouldInterpolate: false, intent: .defaultIntent)!
        let url = dir.appendingPathComponent(UUID().uuidString + ".tif")
        TestImages.write(cg, to: url, type: .tiff)
        return try SourceImage(url: url, isRAW: false)
    }

    /// Linear extended sRGB in the middle of `img`, as floats: nothing clips on the way.
    static func middle(_ img: CIImage) -> [Double] {
        var px = [Float](repeating: 0, count: 4)
        let r = CGRect(x: img.extent.midX.rounded(.down), y: img.extent.midY.rounded(.down), width: 1, height: 1)
        TestImages.ctx.render(img, toBitmap: &px, rowBytes: 16, bounds: r, format: .RGBAf, colorSpace: linear)
        return px.prefix(3).map(Double.init)
    }

    /// Lab (D65) of linear extended sRGB, and the plain distance between two colours in it.
    static func lab(_ c: [Double]) -> [Double] {
        let x = (0.4124564 * c[0] + 0.3575761 * c[1] + 0.1804375 * c[2]) / 0.95047
        let y = 0.2126729 * c[0] + 0.7151522 * c[1] + 0.0721750 * c[2]
        let z = (0.0193339 * c[0] + 0.1191920 * c[1] + 0.9503041 * c[2]) / 1.08883
        func f(_ t: Double) -> Double { t > 216.0 / 24389 ? cbrt(t) : (24389.0 / 27 * t + 16) / 116 }
        return [116 * f(y) - 16, 500 * (f(x) - f(y)), 200 * (f(y) - f(z))]
    }
    static func deltaE(_ a: [Double], _ b: [Double]) -> Double {
        zip(lab(a), lab(b)).map { ($0 - $1) * ($0 - $1) }.reduce(0, +).squareRoot()
    }
    static func chroma(_ c: [Double]) -> Double { let l = lab(c); return hypot(l[1], l[2]) }

    struct Stage: Sendable, CustomTestStringConvertible {
        var name: String
        var set: @Sendable (inout EditSettings) -> Void
        /// Makes everything grey or a fixed colour, so there is no colour to keep.
        var replacesColour = false
        /// Its controls colour a grey on purpose.
        var tints = false
        /// Takes white itself somewhere else, so what is above it goes there too, as in Photoshop.
        var movesWhite = false
        var testDescription: String { name }
    }

    static func layer(_ a: Adjustment, _ change: (inout Layer) -> Void = { _ in }) -> Layer { var l = Layer(a); change(&l); return l }
    static func curve(_ a: Double, _ b: Double) -> [CurvePoint] { [CurvePoint(0, 0), CurvePoint(64, a), CurvePoint(192, b), CurvePoint(255, 255)] }

    /// Every stage at its neutral setting where that isn't simply skipped.
    static let neutral: [Stage] = [Stage(name: "nothing set", set: { _ in }),
                                   Stage(name: "90° turn", set: { $0.quarterTurns = 1 }),
                                   Stage(name: "crop", set: { $0.crop = CropRect(x: 0.1, y: 0.1, w: 0.7, h: 0.7) }),
                                   Stage(name: "Transform rotate", set: { $0.transform.rotate = 3 }),
                                   Stage(name: "Transform vertical", set: { $0.transform.vertical = 30 }),
                                   Stage(name: "Distortion", set: { $0.lens.distortion = 40 }),
                                   Stage(name: "Remove CA", set: { $0.lens.removeChromaticAberration = true }),
                                   Stage(name: "Defringe", set: { $0.lens.purpleAmount = 10; $0.lens.greenAmount = 10 }),
                                   Stage(name: "Red/Cyan align", set: { $0.lens.redCyan = 40; $0.lens.blueYellow = 40 }),
                                   Stage(name: "Noise reduction", set: { $0.detail.noiseLuminance = 60; $0.detail.noiseColor = 60 }),
                                   Stage(name: "Sharpening", set: { $0.detail.sharpenAmount = 80 })]
        + Adjustment.Kind.allCases.filter { ![.blackWhite, .invert, .posterize, .threshold, .gradientMap, .solidColor, .photoFilter].contains($0) }.map { k in
            Stage(name: "layer \(k), untouched", set: { $0.layers = [Layer(k.defaultAdjustment)] })
        }
        + [Stage(name: "layer retouch, clone", set: { $0.layers = [layer(.retouch(Retouch(strokes: [stroke(heal: false)])))] }),
           Stage(name: "layer retouch, heal", set: { $0.layers = [layer(.retouch(Retouch(strokes: [stroke(heal: true)])))] })]

    static func stroke(heal: Bool) -> RetouchStroke {
        RetouchStroke(heal: heal, stroke: BrushStroke(points: [CurvePoint(0.5, 0.5)], size: 0.2), dx: 0.2, dy: 0)
    }

    static let develop: [Stage] = [
        Stage(name: "Temp/Tint", set: { $0.light.temperature = 15; $0.light.tint = 10 }, tints: true),
        Stage(name: "Exposure", set: { $0.light.exposure = 0.3 }),
        Stage(name: "Contrast", set: { $0.light.contrast = 30 }),
        Stage(name: "Highlights/Shadows", set: { $0.light.highlights = -40; $0.light.shadows = 30 }),
        Stage(name: "Whites/Blacks", set: { $0.light.whites = 20; $0.light.blacks = -10 }),
        Stage(name: "Vibrance/Saturation", set: { $0.light.vibrance = 10; $0.light.saturation = 5 }),
        Stage(name: "Texture", set: { $0.light.texture = 40 }),
        Stage(name: "Texture −", set: { $0.light.texture = -40 }),
        Stage(name: "Clarity", set: { $0.light.clarity = 40 }),
        Stage(name: "Clarity −", set: { $0.light.clarity = -40 }),
        Stage(name: "Dehaze", set: { $0.light.dehaze = 25 }),
        Stage(name: "Dehaze −", set: { $0.light.dehaze = -25 }),
        Stage(name: "Profile Vivid", set: { $0.light.profile = ProfileSetting(name: "vivid") }),
        Stage(name: "Profile Neutral", set: { $0.light.profile = ProfileSetting(name: "neutral") }),
        Stage(name: "Black & White", set: { $0.light.setTreatment(monochrome: true) }, replacesColour: true),
        Stage(name: "Tone Curve", set: { $0.toneCurve.rgb = curve(56, 200) }),
        Stage(name: "HSL (another band)", set: { $0.hsl.luminance[ColorBand.magenta.rawValue] = 20 }),
        Stage(name: "HSL (its own band)", set: { $0.hsl.luminance = [10, 10, 10, 10, 10, 10, 10, 10]; $0.hsl.saturation = [5, 5, 5, 5, 5, 5, 5, 5] }),
        Stage(name: "Point Color", set: { var s = PointColorSwatch(color: RGB(0.2, 0.8, 0.3)); s.luminanceShift = 15; s.range = 100; $0.pointColor.swatches = [s] }),
        Stage(name: "Color Grading", set: { $0.colorGrading.shadows = GradeWheel(hue: 210, saturation: 10); $0.colorGrading.highlights = GradeWheel(hue: 40, saturation: 10) }, tints: true),
        Stage(name: "Calibration", set: { $0.calibration.blueSaturation = 15; $0.calibration.redHue = 5 }),
        Stage(name: "Lens vignetting", set: { $0.lens.vignetting = 40 }),
        Stage(name: "Post-crop vignette −", set: { $0.effects.vignetteAmount = -30; $0.effects.vignetteMidpoint = 0; $0.effects.vignetteFeather = 100 }),
        Stage(name: "Post-crop vignette +", set: { $0.effects.vignetteAmount = 15; $0.effects.vignetteMidpoint = 0; $0.effects.vignetteFeather = 100 }),
        Stage(name: "Grain", set: { $0.effects.grainAmount = 10 }),
    ]

    static let layers: [Stage] = [
        Stage(name: "layer Brightness/Contrast", set: { var p = BrightnessContrast(); p.brightness = 12; p.contrast = 15; $0.layers = [layer(.brightnessContrast(p))] }),
        Stage(name: "layer Levels", set: { var p = Levels(); p.rgb.gamma = 1.15; $0.layers = [layer(.levels(p))] }),
        Stage(name: "layer Curves", set: { var p = Curves(); p.rgb = curve(60, 200); $0.layers = [layer(.curves(p))] }),
        Stage(name: "layer Exposure", set: { var p = ExposureAdjust(); p.exposure = 0.2; $0.layers = [layer(.exposure(p))] }),
        Stage(name: "layer Vibrance", set: { var p = VibranceAdjust(); p.vibrance = 10; $0.layers = [layer(.vibrance(p))] }),
        Stage(name: "layer Hue/Saturation", set: { var p = HueSaturation(); p.master.lightness = -8; $0.layers = [layer(.hueSaturation(p))] }, movesWhite: true),
        Stage(name: "layer Color Balance", set: { var p = ColorBalance(); p.midtones = [8, 0, -5]; $0.layers = [layer(.colorBalance(p))] }, tints: true),
        Stage(name: "layer Photo Filter", set: { var p = PhotoFilter(); p.density = 10; $0.layers = [layer(.photoFilter(p))] }, tints: true, movesWhite: true),
        Stage(name: "layer Channel Mixer", set: { var p = ChannelMixer(); p.red = [95, 5, 0, 0]; $0.layers = [layer(.channelMixer(p))] }),
        Stage(name: "layer Selective Color", set: { var p = SelectiveColor(); p.cmyk[2] = [0, 0, 0, 10]; $0.layers = [layer(.selectiveColor(p))] }),
        Stage(name: "layer Black & White", set: { $0.layers = [layer(.blackWhite(BlackWhite()))] }, replacesColour: true),
        Stage(name: "layer Light & Color", set: { var p = LocalDevelop(); p.light.exposure = 0.2; p.light.clarity = 20; $0.layers = [layer(.develop(p))] }),
        Stage(name: "half-masked Light & Color", set: {
            var p = LocalDevelop(); p.light.exposure = 0.4
            $0.layers = [layer(.develop(p)) { $0.mask = Mask(base: 0.5) }]
        }),
    ]

    /// `c` (numbers in `space`) after `stage`.
    static func through(_ s: Stage, _ c: [Double], in space: CGColorSpace = proPhoto, dir: URL, before: (inout EditSettings) -> Void = { _ in }) throws -> [Double] {
        var e = EditSettings(); before(&e); s.set(&e)
        return middle(Pipeline.render(try flat(c, in: space, dir: dir), e, maxDimension: nil))
    }
}

struct PhotoColourTable {
    /// `PHOTON_COLOUR_TABLE=1 swift test --filter PhotoColourTable` prints the numbers for each stage.
    @Test(.enabled(if: ProcessInfo.processInfo.environment["PHOTON_COLOUR_TABLE"] != nil, "prints a table; set PHOTON_COLOUR_TABLE"))
    func table() throws {
        let dir = TestImages.dir(); defer { try? FileManager.default.removeItem(at: dir) }
        func f(_ v: [Double]) -> String { v.map { String(format: "%7.4f", $0) }.joined(separator: " ") }
        let greens = [0.25, 0.75, 0.25], reds = [0.75, 0.2, 0.1]
        let cut = { (c: [Double]) in c.map { min(1, max(0, $0)) } }
        let sRGBLinear = CGColorSpace(name: CGColorSpace.linearSRGB)!
        print("TABLE stage | lost chroma green | lost chroma red | wide vs its sRGB twin dE | headroom | grey spread")
        for (group, stages) in [("neutral", PhotoColours.neutral), ("develop", PhotoColours.develop), ("layers", PhotoColours.layers)] {
            for s in stages {
                let g = try PhotoColours.through(s, greens, dir: dir), r = try PhotoColours.through(s, reds, dir: dir)
                let g0 = try PhotoColours.through(PhotoColours.neutral[0], greens, dir: dir), r0 = try PhotoColours.through(PhotoColours.neutral[0], reds, dir: dir)
                let gTwin = try PhotoColours.through(s, cut(g0), in: sRGBLinear, dir: dir)
                let grey = try PhotoColours.through(s, [0.45, 0.45, 0.45], dir: dir)
                let hi1 = try PhotoColours.through(s, [0.8, 0.8, 0.8], dir: dir) { $0.layers = []; $0.light.exposure = 1 }
                let hi2 = try PhotoColours.through(s, [0.9, 0.9, 0.9], dir: dir) { $0.layers = []; $0.light.exposure = 1 }
                print(String(format: "TABLE %@ | %@ | %6.1f | %6.1f | %6.1f of %.1f | %.3f→%.3f | %.5f | G %@ R %@", group, s.name,
                             PhotoColours.chroma(g0) - PhotoColours.chroma(g), PhotoColours.chroma(r0) - PhotoColours.chroma(r),
                             PhotoColours.deltaE(g, gTwin), PhotoColours.deltaE(g0, cut(g0)), hi1[1], hi2[1], (grey.max()! - grey.min()!), f(g), f(r)))
            }
        }
    }
}
