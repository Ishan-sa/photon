import Testing
import CoreImage
import Foundation
@testable import PhotonCore

private let linear = CGColorSpace(name: CGColorSpace.linearSRGB)!

/// A flat patch whose gamma-2.2 value is (r, g, b), like a picked swatch colour.
private func patch(_ c: RGB, size: CGFloat = 8) -> CIImage {
    CIImage(color: CIColor(red: pow(c.r, 2.2), green: pow(c.g, 2.2), blue: pow(c.b, 2.2), alpha: 1, colorSpace: linear)!)
        .cropped(to: CGRect(x: 0, y: 0, width: size, height: size))
}

/// Gamma-2.2 RGB of the first pixel.
private func value(_ img: CIImage) -> RGB {
    let px = TestImages.pixels(img)
    func e(_ v: Float) -> Double { pow(max(Double(v), 0), 1 / 2.2) }
    return RGB(e(px.p[0]), e(px.p[1]), e(px.p[2]))
}

private func distance(_ a: RGB, _ b: RGB) -> Double {
    max(abs(a.r - b.r), abs(a.g - b.g), abs(a.b - b.b))
}

/// Hue in degrees (HSV) of a gamma-2.2 colour.
private func hue(_ c: RGB) -> Double {
    let mx = max(c.r, c.g, c.b), mn = min(c.r, c.g, c.b), d = mx - mn
    guard d > 1e-5 else { return 0 }
    var h: Double
    if mx == c.r { h = (c.g - c.b) / d } else if mx == c.g { h = (c.b - c.r) / d + 2 } else { h = (c.r - c.g) / d + 4 }
    h *= 60
    return h < 0 ? h + 360 : h
}

/// Circular difference of two hues in degrees.
private func hueDelta(_ a: RGB, _ b: RGB) -> Double {
    let d = abs(hue(a) - hue(b)).truncatingRemainder(dividingBy: 360)
    return min(d, 360 - d)
}

private func saturation(_ c: RGB) -> Double {
    let mx = max(c.r, c.g, c.b)
    return mx > 0 ? (mx - min(c.r, c.g, c.b)) / mx : 0
}

private func params(_ swatches: PointColorSwatch...) -> PointColorParams {
    var p = PointColorParams()
    p.swatches = swatches
    return p
}

private func swatch(_ c: RGB, hue: Double = 0, sat: Double = 0, lum: Double = 0, range: Double = 50) -> PointColorSwatch {
    var s = PointColorSwatch(color: c)
    s.hueShift = hue; s.saturationShift = sat; s.luminanceShift = lum; s.range = range
    return s
}

private let blue = RGB(0.15, 0.3, 0.75)
private let red = RGB(0.8, 0.15, 0.12)
private let green = RGB(0.25, 0.65, 0.2)

@Test func pointColorShiftsThePickedColourAndLeavesFarColoursAlone() {
    let p = params(swatch(blue, sat: -100))
    let out = value(PointColor.apply(patch(blue), p))
    #expect(saturation(out) < 0.05)                                       // the blue went grey

    let hp = params(swatch(blue, hue: 100))
    let turned = value(PointColor.apply(patch(blue), hp))
    #expect(hue(turned) > hue(blue) + 15)                                 // towards purple

    let lp = params(swatch(blue, lum: -100))
    let darker = value(PointColor.apply(patch(blue), lp))
    #expect(darker.b < blue.b - 0.1)
    #expect(hueDelta(darker, blue) < 6)                             // darker, same colour

    for far in [red, green, RGB(0.5, 0.5, 0.5), RGB(0.95, 0.85, 0.3)] {
        for q in [p, hp, lp] {
            #expect(distance(value(PointColor.apply(patch(far), q)), far) < 0.004)
        }
    }
}

@Test func pointColorRangeWidensTheEffect() {
    // a blue a fair way from the picked one (more cyan, lighter)
    let near = RGB(0.2, 0.5, 0.8)
    func change(_ range: Double) -> Double {
        distance(value(PointColor.apply(patch(near), params(swatch(blue, sat: -100, range: range)))), near)
    }
    let narrow = change(0), mid = change(50), wide = change(100)
    #expect(narrow < 0.01)
    #expect(mid > narrow)
    #expect(wide > mid + 0.05)
    // the picked colour itself gets the full change at any range
    for r in [0.0, 50, 100] {
        #expect(saturation(value(PointColor.apply(patch(blue), params(swatch(blue, sat: -100, range: r))))) < 0.05)
    }
}

@Test func pointColorFallsOffSmoothly() {
    // sweep the hue away from the pick: the change must fade without jumps
    let p = params(swatch(blue, lum: -100))
    var last: Double?
    for i in 0...40 {
        let g = 0.3 + 0.5 * Double(i) / 40           // blue → cyan-ish
        let c = RGB(0.15, g, 0.75)
        let d = distance(value(PointColor.apply(patch(c), p)), c)
        if let l = last { #expect(abs(d - l) < 0.04) }
        last = d
    }
}

@Test func pointColorTwoSwatchesCombine() {
    let p = params(swatch(blue, sat: -100), swatch(red, lum: 60))
    let b = value(PointColor.apply(patch(blue), p))
    #expect(saturation(b) < 0.05)
    let r = value(PointColor.apply(patch(red), p))
    #expect(r.r > red.r + 0.03 || (r.r + r.g + r.b) > (red.r + red.g + red.b) + 0.08)
    #expect(hueDelta(r, red) < 8)
    #expect(distance(value(PointColor.apply(patch(green), p)), green) < 0.004)
}

@Test func pointColorGreyPickSelectsNeutralsByLightness() {
    let grey = RGB(0.5, 0.5, 0.5)
    let p = params(swatch(grey, lum: 80))
    let g = value(PointColor.apply(patch(grey), p))
    #expect(g.r > 0.58)
    #expect(saturation(g) < 0.02)                                         // stays neutral
    // a slightly warm grey still counts
    let warm = RGB(0.53, 0.5, 0.47)
    #expect(value(PointColor.apply(patch(warm), p)).g > 0.56)
    // saturated colours and far-off greys don't
    for c in [blue, red, green, RGB(0.08, 0.08, 0.08), RGB(0.97, 0.97, 0.97)] {
        #expect(distance(value(PointColor.apply(patch(c), p)), c) < 0.01)
    }
    // hue/saturation shifts on a grey pick don't tint the greys
    let h = value(PointColor.apply(patch(grey), params(swatch(grey, hue: 100, sat: 100))))
    #expect(saturation(h) < 0.03)
}

@Test func pointColorDefaultsReturnTheInput() {
    let img = patch(blue)
    #expect(PointColor.apply(img, PointColorParams()) === img)
    #expect(PointColor.apply(img, params(swatch(blue))) === img)          // a swatch with no shifts
    let out = PointColor.apply(img.cropped(to: CGRect(x: 2, y: 3, width: 5, height: 4)), params(swatch(blue, hue: 40)))
    #expect(out.extent == CGRect(x: 2, y: 3, width: 5, height: 4))
}

@Test func pointColorRoundTrips() throws {
    var e = EditSettings()
    var s = swatch(blue, hue: 20, sat: -30, lum: 15, range: 70)
    s.color = RGB(0.1, 0.2, 0.3)
    e.pointColor.swatches = [s, swatch(red, sat: 40)]
    let data = try JSONEncoder().encode(e)
    let back = try JSONDecoder().decode(EditSettings.self, from: data)
    #expect(back.pointColor == e.pointColor)
    #expect(!back.isDefault)

    // a hand-written sidecar fragment (no ids) decodes, and more than 8 swatches are trimmed
    let json = #"{"swatches":[{"color":{"r":0.2,"g":0.3,"b":0.8},"hueShift":10}]}"#
    let p = try JSONDecoder().decode(PointColorParams.self, from: Data(json.utf8))
    #expect(p.swatches.count == 1 && p.swatches[0].hueShift == 10 && p.swatches[0].range == 50)
    let many = "{\"swatches\":[" + Array(repeating: #"{"color":{"r":0.5,"g":0.5,"b":0.5}}"#, count: 10).joined(separator: ",") + "]}"
    #expect(try JSONDecoder().decode(PointColorParams.self, from: Data(many.utf8)).swatches.count == 8)
}

@Test func pointColorSampleMatchesWhatTheStageSees() throws {
    // a photo split blue | red; with an HSL change before Point Color, the sampled colour must
    // be the post-HSL colour so the swatch selects itself
    let cg = TestImages.cgImage(64, 32) { x, _ in x < 32 ? (40, 80, 190) : (200, 40, 30) }
    let dir = TestImages.dir()
    let url = dir.appendingPathComponent("split.png")
    TestImages.write(cg, to: url)
    let src = try SourceImage(url: url, isRAW: false)
    var e = EditSettings()
    e.hsl.hue[ColorBand.blue.rawValue] = 60
    let c = PointColor.sampleColor(src, e, at: CGPoint(x: 0.25, y: 0.5))
    let before = e
    e.pointColor.swatches = [swatch(c, sat: -100, range: 0)]
    let staged = Pipeline.develop(src, before, maxDimension: nil)
    let pixel = value(staged.cropped(to: CGRect(x: 10, y: 10, width: 1, height: 1)))
    #expect(distance(c, pixel) < 0.02)
    let out = Pipeline.develop(src, e, maxDimension: nil)
    #expect(saturation(value(out.cropped(to: CGRect(x: 10, y: 10, width: 1, height: 1)))) < 0.06)
    let other = value(out.cropped(to: CGRect(x: 50, y: 10, width: 1, height: 1)))
    #expect(saturation(other) > 0.7)
}
