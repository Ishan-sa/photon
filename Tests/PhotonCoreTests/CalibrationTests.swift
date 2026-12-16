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

private func calibrate(_ img: CIImage, _ edit: (inout CalibrationParams) -> Void) -> CIImage {
    var p = CalibrationParams()
    edit(&p)
    return Calibration.apply(img, p)
}

/// HSV-style saturation of a gamma-space value.
private func saturation(_ v: (Double, Double, Double)) -> Double {
    let mx = max(v.0, v.1, v.2)
    return mx > 0 ? (mx - min(v.0, v.1, v.2)) / mx : 0
}

@Test func calibrationDefaultIsIdentity() {
    let img = patch(0.3, 0.6, 0.2)
    #expect(Calibration.apply(img, CalibrationParams()) === img)
    #expect(Calibration.matrix(CalibrationParams()) == .identity)
}

@Test func calibrationKeepsGreysNeutral() {
    let busy = { (p: inout CalibrationParams) in
        p.redHue = 60; p.redSaturation = -40; p.greenHue = -50; p.greenSaturation = 70; p.blueHue = 30; p.blueSaturation = 100
    }
    for v in [0.1, 0.5, 0.9] {
        let out = value(calibrate(grey(v), busy))
        #expect(chroma(out) < 0.005)
        #expect(abs(out.0 - v) < 0.005)
    }
}

@Test func calibrationPrimariesMoveTheRightColours() {
    // Blue Saturation +: blues and oranges both get richer ("teal/orange pop")
    let pop = { (p: inout CalibrationParams) in p.blueSaturation = 80 }
    let skin = patch(0.85, 0.6, 0.45), sky = patch(0.35, 0.55, 0.85)
    #expect(saturation(value(calibrate(skin, pop))) > saturation(value(skin)) + 0.03)
    #expect(saturation(value(calibrate(sky, pop))) > saturation(value(sky)) + 0.03)

    // Red Saturation −: reds lose colour, greens are left nearly alone
    let mute = { (p: inout CalibrationParams) in p.redSaturation = -100 }
    let red = patch(0.8, 0.15, 0.1), green = patch(0.2, 0.7, 0.25)
    #expect(saturation(value(calibrate(red, mute))) < saturation(value(red)) - 0.1)

    // Red Hue +: reds lean orange (green rises); Red Hue −: towards magenta (blue rises)
    let toOrange = value(calibrate(red) { $0.redHue = 100 })
    let toMagenta = value(calibrate(red) { $0.redHue = -100 })
    #expect(toOrange.1 > value(red).1 + 0.05)
    #expect(toMagenta.2 > value(red).2 + 0.05)

    // Green Hue + pushes greens towards cyan (blue rises)
    let g = value(calibrate(green) { $0.greenHue = 100 })
    #expect(g.2 > value(green).2 + 0.05)

    // Blue Hue + pushes blues towards purple (red rises)
    let blue = patch(0.15, 0.25, 0.85)
    let b = value(calibrate(blue) { $0.blueHue = 100 })
    #expect(b.0 > value(blue).0 + 0.05)

    // brightness held, nothing negative
    for (img, f) in [(skin, pop), (red, mute)] {
        let before = luminance(img), after = luminance(calibrate(img, f))
        #expect(abs(after - before) / before < 0.02)
    }
    let extreme = TestImages.pixels(calibrate(patch(0.1, 0.1, 0.9)) { $0.blueSaturation = 100; $0.blueHue = -100 })
    #expect(extreme.p[0] >= -1e-4 && extreme.p[1] >= -1e-4 && extreme.p[2] >= -1e-4, "\(extreme.p[0..<3])")
}

@Test func shadowsTintTintsShadowsOnly() {
    let magenta = { (p: inout CalibrationParams) in p.shadowsTint = 80 }
    let dark = value(calibrate(grey(0.15), magenta))
    #expect(dark.0 > dark.1 + 0.01 && dark.2 > dark.1 + 0.01)
    #expect(chroma(value(calibrate(grey(0.85), magenta))) < 0.005)
    let green = value(calibrate(grey(0.15)) { $0.shadowsTint = -80 })
    #expect(green.1 > green.0 + 0.01)
    #expect(abs(luminance(calibrate(grey(0.15), magenta)) - luminance(grey(0.15))) / luminance(grey(0.15)) < 0.03)
}

@Test func calibrationNeverWorsensColoursAtTheGamutEdge() {
    // a sky already at the blue ceiling must not lose saturation under Blue Saturation +
    let sky = patch(140 / 255, 196 / 255, 254 / 255)
    let out = value(calibrate(sky) { $0.blueSaturation = 70 })
    #expect(saturation(out) >= saturation(value(sky)) - 0.005)
    #expect(out.2 <= 1.001)
}

@Test func redHueLeavesCyansAlone() {
    // Red Hue moves colours that lean red, not the cyan/blue on the other side of the axis
    let sky = patch(0.35, 0.6, 0.85)
    let out = value(calibrate(sky) { $0.redHue = 100 })
    #expect(abs(out.0 - 0.35) < 0.02 && abs(out.1 - 0.6) < 0.02 && abs(out.2 - 0.85) < 0.02)
    let skin = patch(0.85, 0.6, 0.45)
    #expect(value(calibrate(skin) { $0.redHue = 100 }).1 > 0.62)    // skin leans yellow
}
