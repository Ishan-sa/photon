import Testing
import CoreImage
import Foundation
@testable import PhotonCore

private let linear = CGColorSpace(name: CGColorSpace.linearSRGB)!

private func light(_ n: Double) -> Double { Double(PreciseInpaint.decode(Float(n))) }

/// A flat patch whose sRGB numbers are (r, g, b).
private func patch(_ r: Double, _ g: Double, _ b: Double, size: CGFloat = 8) -> CIImage {
    CIImage(color: CIColor(red: light(r), green: light(g), blue: light(b), alpha: 1, colorSpace: linear)!)
        .cropped(to: CGRect(x: 0, y: 0, width: size, height: size))
}

/// A flat patch of raw linear values (may be above 1 or below 0).
private func linearPatch(_ r: Double, _ g: Double, _ b: Double) -> CIImage {
    CIImage(color: CIColor(red: r, green: g, blue: b, alpha: 1, colorSpace: CGColorSpace(name: CGColorSpace.extendedLinearSRGB)!)!)
        .cropped(to: CGRect(x: 0, y: 0, width: 4, height: 4))
}

/// The first pixel's sRGB numbers.
private func value(_ img: CIImage) -> (Double, Double, Double) {
    let px = TestImages.pixels(img)
    func e(_ v: Float) -> Double { Double(PreciseInpaint.encode(max(v, 0))) }
    return (e(px.p[0]), e(px.p[1]), e(px.p[2]))
}

/// Grey `v` (display value) through the tone curve, as rendered.
private func grey(_ v: Double, _ p: ToneCurveParams) -> Double { value(ToneCurve.apply(patch(v, v, v), p)).0 }

private let centres = [0.125, 0.375, 0.625, 0.875]   // shadows, darks, lights, highlights at default splits
private let regions: [WritableKeyPath<ToneCurveParams, Double>] = [\.shadows, \.darks, \.lights, \.highlights]

@Test func toneCurveDefaultIsTheInputItself() {
    let img = patch(0.3, 0.5, 0.7)
    #expect(ToneCurve.apply(img, ToneCurveParams()) === img)
    var splitsOnly = ToneCurveParams()
    splitsOnly.shadowSplit = 40; splitsOnly.highlightSplit = 60
    #expect(ToneCurve.apply(img, splitsOnly) === img)                // splits alone bend nothing
    var diagonal = ToneCurveParams()
    diagonal.rgb = [CurvePoint(0, 0), CurvePoint(128, 128), CurvePoint(255, 255)]
    #expect(ToneCurve.apply(img, diagonal) === img)
    let f = ToneCurve.parametric(ToneCurveParams())
    #expect(f(0.42) == 0.42)
}

@Test func eachRegionSliderMovesItsOwnPartMost() {
    for (i, key) in regions.enumerated() {
        for amount in [60.0, -60.0] {
            var p = ToneCurveParams()
            p[keyPath: key] = amount
            let f = ToneCurve.parametric(p)
            let moves = centres.map { f($0) - $0 }
            let biggest = moves.indices.max { abs(moves[$0]) < abs(moves[$1]) }!
            #expect(biggest == i, "\(key) \(amount): \(moves)")
            #expect(amount > 0 ? moves[i] > 0.03 : moves[i] < -0.03)
            #expect(f(0) == 0 && f(1) == 1)                              // black and white stay put
            // and the same through the rendered image
            let rendered = grey(centres[i], p) - centres[i]
            #expect(abs(rendered - moves[i]) < 0.01)
        }
    }
    // a region slider leaves far-away tones (nearly) alone
    var p = ToneCurveParams()
    p.highlights = 100
    #expect(abs(ToneCurve.parametric(p)(0.2) - 0.2) < 1e-9)
    p = ToneCurveParams(); p.shadows = -100
    #expect(abs(ToneCurve.parametric(p)(0.8) - 0.8) < 1e-9)
}

@Test func splitPointsMoveTheEffect() {
    // Shadows reach further up when the shadow split moves up
    var low = ToneCurveParams(); low.shadows = 80; low.shadowSplit = 15
    var high = low; high.shadowSplit = 45
    #expect(ToneCurve.parametric(high)(0.3) - 0.3 > ToneCurve.parametric(low)(0.3) - 0.3 + 0.02)

    // Highlights start lower when the highlight split moves down
    var hl = ToneCurveParams(); hl.highlights = -80; hl.highlightSplit = 85
    var hl2 = hl; hl2.highlightSplit = 60
    #expect(ToneCurve.parametric(hl2)(0.7) < ToneCurve.parametric(hl)(0.7) - 0.02)

    // the peak of the Lights bump follows the mid/highlight splits
    func peak(_ p: ToneCurveParams) -> Double {
        let f = ToneCurve.parametric(p)
        return (0...200).map { Double($0) / 200 }.max { f($0) - $0 < f($1) - $1 }!
    }
    var lights = ToneCurveParams(); lights.lights = 70
    let p0 = peak(lights)
    lights.midSplit = 65; lights.highlightSplit = 90
    #expect(peak(lights) > p0 + 0.08)

    // out-of-order splits are kept in order rather than folding the curve
    var bad = ToneCurveParams(); bad.shadowSplit = 90; bad.midSplit = 10; bad.highlightSplit = 5; bad.darks = 100
    let s = bad.splits
    #expect(s.shadow < s.mid && s.mid < s.highlight && s.highlight < 1)
}

@Test func pointCurvesWorkPerChannel() {
    let lift = [CurvePoint(0, 0), CurvePoint(128, 180), CurvePoint(255, 255)]
    let base = patch(0.5, 0.5, 0.5)
    let target = LUT.curve(lift)(0.5)
    #expect(target > 0.65)
    let channels: [WritableKeyPath<ToneCurveParams, [CurvePoint]>] = [\.red, \.green, \.blue]
    for (i, key) in channels.enumerated() {
        var p = ToneCurveParams()
        p[keyPath: key] = lift
        let v = value(ToneCurve.apply(base, p))
        let a = [v.0, v.1, v.2]
        for c in 0..<3 {
            #expect(abs(a[c] - (c == i ? target : 0.5)) < 0.01, "\(key) channel \(c): \(a)")
        }
    }
    // RGB moves all three; a channel curve then works on the RGB result
    var p = ToneCurveParams()
    p.rgb = lift
    let all = value(ToneCurve.apply(base, p))
    #expect(abs(all.0 - target) < 0.01 && abs(all.1 - target) < 0.01 && abs(all.2 - target) < 0.01)
    p.blue = [CurvePoint(0, 0), CurvePoint(255, 128)]                  // halve blue after RGB
    let warm = value(ToneCurve.apply(base, p))
    #expect(abs(warm.2 - target / 2) < 0.01 && abs(warm.0 - target) < 0.01)
    // parametric runs before the RGB point curve
    var q = ToneCurveParams(); q.darks = 60; q.rgb = [CurvePoint(0, 255), CurvePoint(255, 0)]   // invert
    let f = ToneCurve.channels(q).r
    #expect(abs(f(0.375) - (1 - ToneCurve.parametric(q)(0.375))) < 1e-9)
}

@Test func toneCurveStaysMonotonic() {
    let values = [-100.0, 0, 100]
    let splitSets: [(Double, Double, Double)] = [(25, 50, 75), (5, 10, 15), (85, 90, 95), (10, 50, 90), (40, 45, 50)]
    for (s, m, h) in splitSets {
        for a in values { for b in values { for c in values { for d in values {
            var p = ToneCurveParams()
            p.shadows = a; p.darks = b; p.lights = c; p.highlights = d
            p.shadowSplit = s; p.midSplit = m; p.highlightSplit = h
            let f = ToneCurve.parametric(p)
            var last = f(0)
            var ok = last == 0 && f(1) == 1
            for i in 1...512 {
                let v = f(Double(i) / 512)
                if v < last + 1e-6 { ok = false }
                last = v
            }
            #expect(ok, "not rising: \(a) \(b) \(c) \(d) splits \(s) \(m) \(h)")
        } } } }
    }
    // and through the image, a grey ramp stays in order
    var p = ToneCurveParams(); p.shadows = 100; p.darks = -100; p.lights = 100; p.highlights = -100
    var last = -1.0
    for i in 0...20 {
        let v = grey(Double(i) / 20, p)
        #expect(v >= last - 1e-4)
        last = v
    }
}

@Test func toneCurveRoundTripsAndKeepsTheFrame() throws {
    var p = ToneCurveParams()
    p.highlights = -40; p.lights = 25; p.darks = -10; p.shadows = 35
    p.shadowSplit = 20; p.midSplit = 55; p.highlightSplit = 80
    p.rgb = [CurvePoint(0, 10), CurvePoint(120, 140), CurvePoint(255, 245)]
    p.red = [CurvePoint(0, 0), CurvePoint(200, 210), CurvePoint(255, 255)]
    let data = try JSONEncoder().encode(p)
    #expect(try JSONDecoder().decode(ToneCurveParams.self, from: data) == p)
    var e = EditSettings(); e.toneCurve = p
    #expect(try JSONDecoder().decode(EditSettings.self, from: JSONEncoder().encode(e)).toneCurve == p)
    // missing keys and broken point lists fall back to defaults
    let partial = try JSONDecoder().decode(ToneCurveParams.self, from: Data(#"{"lights": 30, "rgb": [{"x": 4, "y": 4}]}"#.utf8))
    #expect(partial.lights == 30 && partial.rgb == ToneCurveParams.identity && partial.midSplit == 50)

    // the output covers exactly the input's extent, even away from the origin
    let moved = patch(0.4, 0.5, 0.6, size: 10).transformed(by: CGAffineTransform(translationX: 7, y: -3))
    #expect(ToneCurve.apply(moved, p).extent == moved.extent)

    // a curve and its mirror image bring a value back
    var up = ToneCurveParams(); up.rgb = [CurvePoint(0, 0), CurvePoint(64, 128), CurvePoint(255, 255)]
    var down = ToneCurveParams(); down.rgb = [CurvePoint(0, 0), CurvePoint(128, 64), CurvePoint(255, 255)]
    let back = value(ToneCurve.apply(ToneCurve.apply(patch(0.25, 0.25, 0.25), up), down))
    #expect(abs(back.0 - 0.25) < 0.01)
}

@Test func toneCurveKeepsValuesPastWhiteAndBlack() {
    // a midtone-only change must not clip extended highlights or out-of-gamut colour
    var p = ToneCurveParams(); p.darks = 40
    let px = TestImages.pixels(ToneCurve.apply(linearPatch(2.0, 0.5, -0.05), p))
    #expect(abs(Double(px.p[0]) - 2.0) < 0.02)
    #expect(px.p[2] < 0)
    // a lowered white point pulls super-whites down too
    var fade = ToneCurveParams(); fade.rgb = [CurvePoint(0, 0), CurvePoint(255, 200)]
    let f = TestImages.pixels(ToneCurve.apply(linearPatch(1.5, 1.5, 1.5), fade))
    #expect(Double(f.p[0]) < 1)
}
