import Testing
import CoreImage
import Foundation
@testable import PhotonCore

private let linear = CGColorSpace(name: CGColorSpace.linearSRGB)!

/// A flat patch whose gamma-2.2 value is (r, g, b).
private func patch(_ r: Double, _ g: Double, _ b: Double, size: CGFloat = 8) -> CIImage {
    CIImage(color: CIColor(red: pow(r, 2.2), green: pow(g, 2.2), blue: pow(b, 2.2), alpha: 1, colorSpace: linear)!)
        .cropped(to: CGRect(x: 0, y: 0, width: size, height: size))
}

private func grey(_ v: Double) -> CIImage { patch(v, v, v) }

/// Gamma-2.2 RGB of the first pixel.
private func value(_ img: CIImage) -> (Double, Double, Double) {
    let px = TestImages.pixels(img)
    func e(_ v: Float) -> Double { pow(max(Double(v), 0), 1 / 2.2) }
    return (e(px.p[0]), e(px.p[1]), e(px.p[2]))
}

/// Linear luminance of the first pixel.
private func luminance(_ img: CIImage) -> Double {
    let px = TestImages.pixels(img)
    return 0.2126 * Double(px.p[0]) + 0.7152 * Double(px.p[1]) + 0.0722 * Double(px.p[2])
}

/// Spread between the largest and smallest channel (0 for a grey).
private func chroma(_ v: (Double, Double, Double)) -> Double { max(v.0, v.1, v.2) - min(v.0, v.1, v.2) }

private func grade(_ img: CIImage, _ edit: (inout ColorGradingParams) -> Void) -> CIImage {
    var p = ColorGradingParams()
    edit(&p)
    return ColorGrading.apply(img, p)
}

@Test func colorGradingNeutralIsIdentity() {
    let img = patch(0.3, 0.6, 0.2)
    #expect(ColorGrading.apply(img, ColorGradingParams()) === img)
    // blending and balance alone do nothing
    var p = ColorGradingParams(); p.blending = 90; p.balance = -40
    #expect(p.isNeutral && ColorGrading.apply(img, p) === img)
    // a hue with no saturation does nothing either
    p.shadows.hue = 210
    #expect(ColorGrading.apply(img, p) === img)
}

@Test func shadowWheelTintsDarkTonesNotBrightOnes() {
    let teal = { (p: inout ColorGradingParams) in p.shadows.hue = 200; p.shadows.saturation = 60 }
    let dark = value(grade(grey(0.18), teal))
    let bright = value(grade(grey(0.85), teal))
    #expect(chroma(dark) > 0.04)
    #expect(chroma(bright) < 0.01)
    #expect(dark.2 > dark.0)                               // towards blue/teal, away from red

    let warm = { (p: inout ColorGradingParams) in p.highlights.hue = 40; p.highlights.saturation = 60 }
    let hiDark = value(grade(grey(0.18), warm))
    let hiBright = value(grade(grey(0.85), warm))
    #expect(chroma(hiBright) > 0.04)
    #expect(chroma(hiDark) < 0.01)
    #expect(hiBright.0 > hiBright.2)                       // warm

    let mids = { (p: inout ColorGradingParams) in p.midtones.hue = 120; p.midtones.saturation = 60 }
    #expect(chroma(value(grade(grey(0.5), mids))) > 0.04)
    #expect(chroma(value(grade(grey(0.03), mids))) < 0.01)

    // global reaches everything but pure black and white
    let all = { (p: inout ColorGradingParams) in p.global.hue = 300; p.global.saturation = 40 }
    for v in [0.15, 0.5, 0.85] { #expect(chroma(value(grade(grey(v), all))) > 0.02) }
    #expect(chroma(value(grade(grey(0), all))) < 0.002)
    #expect(chroma(value(grade(grey(1), all))) < 0.002)
}

@Test func lowSaturationIsSubtle() {
    func amount(_ s: Double) -> Double {
        chroma(value(grade(grey(0.2)) { $0.shadows.hue = 30; $0.shadows.saturation = s }))
    }
    let a10 = amount(10), a50 = amount(50), a100 = amount(100)
    #expect(a10 > 0 && a10 < 0.03, "\(a10) \(a50) \(a100)")
    #expect(a50 > a10 * 4 && a100 > a50)
}

@Test func blendingAndBalanceMoveTheEffect() {
    // a shadow tint reaching a light-mid grey: more with more blending
    func tintAt(_ v: Double, blending: Double = 50, balance: Double = 0) -> Double {
        chroma(value(grade(grey(v)) {
            $0.shadows.hue = 220; $0.shadows.saturation = 70; $0.blending = blending; $0.balance = balance
        }))
    }
    #expect(tintAt(0.55, blending: 100) > tintAt(0.55, blending: 50) + 0.01)
    #expect(tintAt(0.55, blending: 0) < 0.005)
    // negative balance gives the shadows more of the range
    #expect(tintAt(0.45, balance: -100) > tintAt(0.45, balance: 0) + 0.01)
    #expect(tintAt(0.45, balance: 100) < tintAt(0.45, balance: 0))

    let w = ColorGrading.weights(lightness: 0.1)
    #expect(w.0 > 0.9 && w.2 < 0.05)
    let h = ColorGrading.weights(lightness: 0.95)
    #expect(h.2 > 0.9 && h.0 < 0.05)
}

@Test func gradingPreservesLuminanceUntilTheLuminanceSliderMoves() {
    let busy = { (p: inout ColorGradingParams) in
        p.shadows = GradeWheel(hue: 200, saturation: 80)
        p.midtones = GradeWheel(hue: 90, saturation: 60)
        p.highlights = GradeWheel(hue: 35, saturation: 80)
        p.global = GradeWheel(hue: 320, saturation: 30)
    }
    let swatches = [grey(0.1), grey(0.4), grey(0.7), patch(0.8, 0.5, 0.35), patch(0.2, 0.4, 0.8), patch(0.3, 0.6, 0.2)]
    for img in swatches {
        let before = luminance(img), after = luminance(grade(img, busy))
        #expect(abs(after - before) / before < 0.03, "luminance \(before) → \(after)")
    }
    // the luminance sliders move their own ranges only
    let liftShadows = { (p: inout ColorGradingParams) in p.shadows.luminance = 60 }
    #expect(luminance(grade(grey(0.2), liftShadows)) > luminance(grey(0.2)) * 1.15)
    #expect(abs(luminance(grade(grey(0.9), liftShadows)) - luminance(grey(0.9))) < 0.01)
    let darkenHighs = { (p: inout ColorGradingParams) in p.highlights.luminance = -60 }
    #expect(luminance(grade(grey(0.85), darkenHighs)) < luminance(grey(0.85)) * 0.9)
    // black and white points stay put
    let g = { (p: inout ColorGradingParams) in p.global.luminance = 100 }
    #expect(luminance(grade(grey(0), g)) < 0.001)
    #expect(abs(luminance(grade(grey(1), g)) - 1) < 0.01)
}

@Test func gradingNeverClips() {
    // a saturated colour pushed hard stays in range
    let hard = { (p: inout ColorGradingParams) in
        p.highlights = GradeWheel(hue: 240, saturation: 100); p.global = GradeWheel(hue: 240, saturation: 100)
    }
    let v = value(grade(patch(0.95, 0.9, 0.2), hard))
    for c in [v.0, v.1, v.2] { #expect(c >= -0.001 && c <= 1.001) }
    let img = patch(0.4, 0.4, 0.4, size: 12)
    #expect(grade(img, hard).extent == img.extent)
}

@Test func colorGradingRoundTrips() throws {
    var e = EditSettings()
    e.colorGrading.shadows = GradeWheel(hue: 205, saturation: 32, luminance: -10)
    e.colorGrading.highlights = GradeWheel(hue: 42, saturation: 25)
    e.colorGrading.blending = 70
    e.colorGrading.balance = -20
    e.calibration.blueSaturation = 40
    e.calibration.redHue = -15
    e.calibration.shadowsTint = 8
    let data = try JSONEncoder().encode(e)
    let back = try JSONDecoder().decode(EditSettings.self, from: data)
    #expect(back.colorGrading == e.colorGrading)
    #expect(back.calibration == e.calibration)
    #expect(!back.colorGrading.isDefault && !back.calibration.isDefault)
    // missing keys fall back to defaults
    let empty = try JSONDecoder().decode(ColorGradingParams.self, from: Data("{}".utf8))
    #expect(empty.isDefault && empty.blending == 50)
}
