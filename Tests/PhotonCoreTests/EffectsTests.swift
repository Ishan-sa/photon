import Testing
import CoreImage
import Foundation
@testable import PhotonCore

private let linear = CGColorSpace(name: CGColorSpace.linearSRGB)!

/// A flat frame whose gamma-2.2 value is `v`, placed away from the origin like a real crop could be.
private func flat(_ v: Double, w: CGFloat = 96, h: CGFloat = 64, origin: CGPoint = CGPoint(x: 37, y: -11)) -> CIImage {
    CIImage(color: CIColor(red: pow(v, 2.2), green: pow(v, 2.2), blue: pow(v, 2.2), alpha: 1, colorSpace: linear)!)
        .cropped(to: CGRect(origin: origin, size: CGSize(width: w, height: h)))
}

/// Gamma-2.2 grey values (green channel), row-major, top-left origin.
private func grey(_ img: CIImage) -> (w: Int, h: Int, v: [Double]) {
    let px = TestImages.pixels(img)
    return (px.w, px.h, (0..<(px.w * px.h)).map { pow(max(Double(px.p[$0 * 4 + 1]), 0), 1 / 2.2) })
}

private func at(_ g: (w: Int, h: Int, v: [Double]), _ x: Int, _ y: Int) -> Double { g.v[y * g.w + x] }

private func mean(_ a: [Double]) -> Double { a.reduce(0, +) / Double(a.count) }

private func stddev(_ a: [Double]) -> Double {
    let m = mean(a)
    return (a.map { ($0 - m) * ($0 - m) }.reduce(0, +) / Double(a.count)).squareRoot()
}

/// Mean absolute difference between horizontal neighbours, relative to the spread:
/// high for fine (pixel-sized) grain, low for big soft grain.
private func roughness(_ g: (w: Int, h: Int, v: [Double])) -> Double {
    var d: [Double] = []
    for y in 0..<g.h { for x in 0..<(g.w - 1) { d.append(abs(at(g, x + 1, y) - at(g, x, y))) } }
    return mean(d) / stddev(g.v)
}

@Test func effectsAtDefaultsLeaveTheImageAlone() {
    let img = flat(0.4)
    #expect(EffectsParams().isDefault)
    #expect(Effects.apply(img, EffectsParams(), scale: 1) === img)
    var p = EffectsParams()
    p.vignetteMidpoint = 10; p.vignetteFeather = 90; p.grainSize = 80     // shape sliders alone do nothing
    #expect(Effects.apply(img, p, scale: 0.5) === img)
}

@Test func darkVignetteDarkensCornersButNotTheCentre() {
    let img = flat(0.5)
    var p = EffectsParams()
    p.vignetteAmount = -60
    let out = Effects.apply(img, p, scale: 1)
    #expect(out.extent == img.extent)
    let g = grey(out)
    #expect(abs(at(g, 48, 32) - 0.5) < 0.005)              // centre untouched
    #expect(at(g, 0, 0) < 0.35 && at(g, 95, 63) < 0.35)    // corners clearly darker
    #expect(at(g, 0, 32) < 0.48)                           // edges somewhat darker
    #expect(at(g, 0, 32) > at(g, 0, 0))                    // but less than the corners
    // stronger amount, darker corners; exposure-like, so it never hits pure black
    p.vignetteAmount = -100
    let full = grey(Effects.apply(img, p, scale: 1))
    #expect(at(full, 0, 0) < at(g, 0, 0) && at(full, 0, 0) > 0.1)
}

@Test func darkVignetteKeepsColours() {
    let c = CIImage(color: CIColor(red: 0.6, green: 0.2, blue: 0.05, alpha: 1, colorSpace: linear)!)
        .cropped(to: CGRect(x: 0, y: 0, width: 40, height: 40))
    var p = EffectsParams()
    p.vignetteAmount = -80
    let px = TestImages.pixels(Effects.apply(c, p, scale: 1)).p
    // exposure-like: channel ratios kept (no grey overlay)
    #expect(px[0] < 0.4)
    #expect(abs(px[1] / px[0] - 0.2 / 0.6) < 0.01 && abs(px[2] / px[0] - 0.05 / 0.6) < 0.01)
}

@Test func lightVignetteLightensCorners() {
    let img = flat(0.4)
    var p = EffectsParams()
    p.vignetteAmount = 70
    let g = grey(Effects.apply(img, p, scale: 1))
    #expect(abs(at(g, 48, 32) - 0.4) < 0.005)
    #expect(at(g, 0, 0) > 0.6 && at(g, 0, 0) <= 1.0)
}

@Test func highlightsProtectBrightCorners() {
    let bright = flat(0.95), mid = flat(0.45)
    var p = EffectsParams()
    p.vignetteAmount = -80
    let plain = at(grey(Effects.apply(bright, p, scale: 1)), 0, 0)
    p.vignetteHighlights = 100
    let kept = at(grey(Effects.apply(bright, p, scale: 1)), 0, 0)
    #expect(plain < 0.75)
    #expect(kept > 0.88)
    // midtones still darken with Highlights up
    #expect(at(grey(Effects.apply(mid, p, scale: 1)), 0, 0) < 0.35)
    // Highlights does nothing to a lightening vignette
    var l = EffectsParams()
    l.vignetteAmount = 50
    let a = grey(Effects.apply(mid, l, scale: 1)).v
    l.vignetteHighlights = 100
    #expect(grey(Effects.apply(mid, l, scale: 1)).v == a)
}

@Test func roundnessChangesTheShape() {
    // a wide 2:1 frame: compare the middle of the left edge with the middle of the top edge
    let img = flat(0.5, w: 128, h: 64)
    var p = EffectsParams()
    p.vignetteAmount = -100
    func edges(_ r: Double) -> (left: Double, top: Double, corner: Double) {
        p.vignetteRoundness = r
        let g = grey(Effects.apply(img, p, scale: 1))
        return (at(g, 0, 32), at(g, 64, 0), at(g, 0, 0))
    }
    let ellipse = edges(0), circle = edges(100), rect = edges(-100)
    #expect(abs(ellipse.left - ellipse.top) < 0.02)            // fits the frame: edges alike
    #expect(circle.left < circle.top - 0.05)                   // circle: the far sides darken more
    #expect(rect.left < ellipse.left - 0.03 && rect.top < ellipse.top - 0.03)   // rectangle: edges reach the corner's darkness
    #expect(abs(rect.left - rect.corner) < abs(ellipse.left - ellipse.corner))
}

@Test func midpointAndFeatherReachIntoTheFrame() {
    let img = flat(0.5)
    var p = EffectsParams()
    p.vignetteAmount = -100
    p.vignetteMidpoint = 0
    let wide = grey(Effects.apply(img, p, scale: 1))
    p.vignetteMidpoint = 100
    let tight = grey(Effects.apply(img, p, scale: 1))
    #expect(at(wide, 24, 16) < at(tight, 24, 16) - 0.05)
    // hard edge with Feather 0: a sharp step between untouched and dark
    p.vignetteMidpoint = 50; p.vignetteFeather = 0
    let hard = grey(Effects.apply(img, p, scale: 1))
    p.vignetteFeather = 100
    let soft = grey(Effects.apply(img, p, scale: 1))
    let rowH = (0..<48).map { at(hard, $0, 32) }, rowS = (0..<48).map { at(soft, $0, 32) }
    let stepH = zip(rowH.dropFirst(), rowH).map { abs($0 - $1) }.max()!
    let stepS = zip(rowS.dropFirst(), rowS).map { abs($0 - $1) }.max()!
    #expect(stepH > stepS * 3)
}

@Test func vignetteGeometryFollowsTheFrameNotThePixels() {
    // a half-size preview of the same frame shows the same vignette
    var p = EffectsParams()
    p.vignetteAmount = -70; p.vignetteRoundness = 30
    let big = grey(Effects.apply(flat(0.5, w: 120, h: 80), p, scale: 1))
    let small = grey(Effects.apply(flat(0.5, w: 60, h: 40, origin: .zero), p, scale: 0.5))
    for (x, y) in [(0, 0), (10, 10), (30, 5), (5, 20), (59, 39)] {
        #expect(abs(at(small, x, y) - at(big, x * 2 + 1, y * 2 + 1)) < 0.02)
    }
}

@Test func grainIsDeterministicAndKeepsBrightness() {
    let img = flat(0.5, w: 160, h: 160)
    var p = EffectsParams()
    p.grainAmount = 50
    let a = grey(Effects.apply(img, p, scale: 1)), b = grey(Effects.apply(img, p, scale: 1))
    #expect(a.v == b.v)                                         // same render, same grain
    #expect(abs(mean(a.v) - 0.5) < 0.004)
    #expect(stddev(a.v) > 0.02)
    // monochrome: all three channels move together
    let px = TestImages.pixels(Effects.apply(img, p, scale: 1)).p
    for i in stride(from: 0, to: 400, by: 37) {
        #expect(abs(px[i * 4] - px[i * 4 + 1]) < 1e-4 && abs(px[i * 4 + 2] - px[i * 4 + 1]) < 1e-4)
    }
}

@Test func moreGrainAmountMeansMoreVariance() {
    let img = flat(0.5, w: 128, h: 128)
    var p = EffectsParams()
    var last = 0.0
    for amount in [15.0, 40, 70, 100] {
        p.grainAmount = amount
        let s = stddev(grey(Effects.apply(img, p, scale: 1)).v)
        #expect(s > last * 1.3)
        last = s
    }
    #expect(last > 0.05 && last < 0.16)
}

@Test func grainIsStrongestInTheMidtones() {
    var p = EffectsParams()
    p.grainAmount = 60
    func spread(_ v: Double) -> Double { stddev(grey(Effects.apply(flat(v, w: 96, h: 96), p, scale: 1)).v) }
    let shadow = spread(0.04), midtone = spread(0.5), highlight = spread(0.96)
    #expect(shadow < midtone * 0.6 && highlight < midtone * 0.6)
    #expect(shadow > 0 && highlight > 0)
}

@Test func biggerGrainSizeIsLowerFrequency() {
    let img = flat(0.5, w: 160, h: 160)
    var p = EffectsParams()
    p.grainAmount = 60
    p.grainRoughness = 0
    p.grainSize = 0
    let fine = roughness(grey(Effects.apply(img, p, scale: 1)))
    p.grainSize = 50
    let medium = roughness(grey(Effects.apply(img, p, scale: 1)))
    p.grainSize = 100
    let coarse = roughness(grey(Effects.apply(img, p, scale: 1)))
    #expect(fine > medium * 1.2 && medium > coarse * 1.2)
}

@Test func roughnessMakesGrainClumpier() {
    let img = flat(0.5, w: 192, h: 192)
    var p = EffectsParams()
    p.grainAmount = 60
    p.grainRoughness = 0
    let smooth = grey(Effects.apply(img, p, scale: 1))
    p.grainRoughness = 100
    let rough = grey(Effects.apply(img, p, scale: 1))
    // clumps put more of the grain's energy into lower frequencies
    #expect(roughness(rough) < roughness(smooth) * 0.85)
    // and roughness doesn't change how strong the grain is overall by much
    #expect(abs(stddev(rough.v) / stddev(smooth.v) - 1) < 0.35)
}

@Test func grainSizeIsInFullResolutionPixels() {
    // the same grain seen on a half-size preview is finer per preview pixel, not a different size
    var p = EffectsParams()
    p.grainAmount = 60; p.grainSize = 100; p.grainRoughness = 0
    let full = roughness(grey(Effects.apply(flat(0.5, w: 160, h: 160), p, scale: 1)))
    let half = roughness(grey(Effects.apply(flat(0.5, w: 160, h: 160), p, scale: 0.5)))
    #expect(half > full * 1.2)
}

@Test func effectsRoundTripThroughSidecars() throws {
    var e = EditSettings()
    e.effects.vignetteAmount = -35; e.effects.vignetteHighlights = 60; e.effects.grainAmount = 25
    let back = try JSONDecoder().decode(EditSettings.self, from: JSONEncoder().encode(e))
    #expect(back.effects == e.effects)
    let partial = try JSONDecoder().decode(EffectsParams.self, from: Data(#"{"grainAmount":30}"#.utf8))
    #expect(partial.grainAmount == 30 && partial.grainSize == 25 && partial.vignetteMidpoint == 50)
}

