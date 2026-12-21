import Testing
import CoreImage
import Foundation
@testable import PhotonCore

/// A w×h image from a per-pixel closure of gamma-2.2 values (top-left origin).
private func image(_ w: Int, _ h: Int, _ f: (Int, Int) -> (Double, Double, Double)) -> CIImage {
    let cg = TestImages.cgImage(w, h) { x, y in
        let (r, g, b) = f(x, y)
        func q(_ v: Double) -> UInt8 { UInt8(max(0, min(255, (v * 255).rounded()))) }
        return (q(r), q(g), q(b))
    }
    return CIImage(cgImage: cg)
}

/// Gamma-2.2 RGBA of every pixel, top-left origin.
private struct Pixels {
    let w: Int, h: Int, p: [Float]
    init(_ img: CIImage) { let px = TestImages.pixels(img); w = px.w; h = px.h; p = px.p }
    func rgb(_ x: Int, _ y: Int) -> (Double, Double, Double) {
        let i = (y * w + x) * 4
        func e(_ v: Float) -> Double { pow(max(Double(v), 0), 1 / 2.2) }
        return (e(p[i]), e(p[i + 1]), e(p[i + 2]))
    }
    func alpha(_ x: Int, _ y: Int) -> Double { Double(p[(y * w + x) * 4 + 3]) }
    func luma(_ x: Int, _ y: Int) -> Double { let c = rgb(x, y); return 0.2126 * c.0 + 0.7152 * c.1 + 0.0722 * c.2 }
    /// Brightness-weighted row of a bright line in column x.
    func lineRow(_ x: Int) -> Double {
        var s = 0.0, ws = 0.0
        for y in 0..<h { let l = luma(x, y); s += Double(y) * l; ws += l }
        return s / ws
    }
}

private func saturation(_ c: (Double, Double, Double)) -> Double {
    let mx = max(c.0, c.1, c.2), mn = min(c.0, c.1, c.2)
    return mx > 0 ? (mx - mn) / mx : 0
}

private func lens(_ f: (inout LensParams) -> Void) -> LensParams { var p = LensParams(); f(&p); return p }

/// Black with a bright horizontal line near the top.
private func topLine(_ w: Int, _ h: Int) -> CIImage {
    let y0 = h / 8
    return image(w, h) { _, y in y >= y0 && y < y0 + max(1, h / 32) ? (1, 1, 1) : (0, 0, 0) }
}

@Test func lensDefaultsAreIdentity() {
    let img = image(32, 32) { x, y in (Double(x) / 32, Double(y) / 32, 0.5) }
    #expect(LensParams().isDefault)
    #expect(Lens.apply(img, LensParams()) === img)
    // RAW profile alone is the decoder's job: nothing to do here
    #expect(Lens.apply(img, lens { $0.profile = true }) === img)
    // a midpoint on its own changes nothing visible
    let mid = Pixels(Lens.apply(img, lens { $0.vignettingMidpoint = 80 }))
    let ref = Pixels(img)
    #expect(abs(mid.rgb(3, 3).0 - ref.rgb(3, 3).0) < 1e-3)
}

@Test func distortionZeroAtCentreAndKeepsSize() {
    let img = topLine(96, 64)
    for d in [-100.0, -30, 30, 100] {
        let out = Lens.apply(img, lens { $0.distortion = d })
        #expect(out.extent == img.extent)
    }
    #expect(Lens.coefficient(0) == 0 && Lens.fillScale(k: 0, width: 96, height: 64) == 1)
}

@Test func distortionBendsLinesTheRightWay() {
    let img = topLine(96, 64)
    let before = Pixels(img)
    #expect(abs(before.lineRow(6) - before.lineRow(48)) < 0.01)
    // + fixes barrel: the corners are pulled outwards, so the line's ends rise above its middle
    let plus = Pixels(Lens.apply(img, lens { $0.distortion = 60 }))
    #expect(plus.lineRow(6) < plus.lineRow(48) - 1)
    // − fixes pincushion: the ends drop below the middle
    let minus = Pixels(Lens.apply(img, lens { $0.distortion = -60 }))
    #expect(minus.lineRow(6) > minus.lineRow(48) + 1)
}

@Test func distortionMatchesBetweenProxyAndFullSize() {
    let small = Pixels(Lens.apply(topLine(96, 64), lens { $0.distortion = 70 }))
    let big = Pixels(Lens.apply(topLine(192, 128), lens { $0.distortion = 70 }))
    for x in [6, 24, 48] {
        // the same relative position lands on the same relative row (± a proxy pixel)
        #expect(abs((big.lineRow(x * 2) + 0.5) / 2 - (small.lineRow(x) + 0.5)) < 0.75)
    }
    #expect(abs(Lens.fillScale(k: -0.2, width: 600, height: 400) - Lens.fillScale(k: -0.2, width: 6000, height: 4000)) < 0.01)
}

@Test func distortionFillsTheFrame() {
    // every output pixel centre must read from inside the photo at both extremes
    for (w, h) in [(96.0, 64.0), (64.0, 96.0), (50.0, 50.0), (6000.0, 4000.0)] {
        for amount in [-100.0, -40, 40, 100] {
            let k = Lens.coefficient(amount)
            let s = Lens.fillScale(k: k, width: w, height: h)
            let ax = w / 2 - 0.5, ay = h / 2 - 0.5, invR2 = 4 / (w * w + h * h)
            var worst = 0.0
            for j in 0...40 { for i in 0...40 {
                let x = ax * (Double(i) / 20 - 1), y = ay * (Double(j) / 20 - 1)
                let f = s * (1 + k * (x * x + y * y) * invR2)
                worst = max(worst, abs(x * f) / ax, abs(y * f) / ay)
            } }
            #expect(worst <= 1.0001)
            #expect(worst > 0.99)        // and no more zoom than needed
        }
    }
    // rendered: corners are opaque and carry the photo's own colour
    let flat = image(64, 48) { _, _ in (0.8, 0.6, 0.4) }
    for d in [-100.0, 100] {
        let px = Pixels(Lens.apply(flat, lens { $0.distortion = d }))
        for (x, y) in [(0, 0), (63, 0), (0, 47), (63, 47)] {
            #expect(px.alpha(x, y) > 0.999)
            #expect(abs(px.rgb(x, y).0 - 0.8) < 0.01 && abs(px.rgb(x, y).2 - 0.4) < 0.01)
        }
    }
}

@Test func distortionDoesNotRingOnHardEdges() {
    // a hard black/white edge stays inside 0…1 after bicubic resampling
    let img = image(64, 64) { x, _ in x < 30 ? (0, 0, 0) : (1, 1, 1) }
    let px = Pixels(Lens.apply(img, lens { $0.distortion = -50 }))
    for y in stride(from: 0, to: 64, by: 7) { for x in 0..<64 {
        let v = px.rgb(x, y).0
        #expect(v >= -0.001 && v <= 1.001)
    } }
}

@Test func vignettingBrightensCornersNotCentre() {
    let flat = image(96, 64) { _, _ in (0.4, 0.4, 0.4) }
    let up = Pixels(Lens.apply(flat, lens { $0.vignetting = 60 }))
    #expect(up.luma(0, 0) > 0.48 && up.luma(95, 63) > 0.48)
    #expect(abs(up.luma(48, 32) - 0.4) < 0.005)
    let rgb = up.rgb(0, 0)
    #expect(abs(rgb.0 - rgb.2) < 0.005)                         // neutral stays neutral
    let down = Pixels(Lens.apply(flat, lens { $0.vignetting = -60 }))
    #expect(down.luma(0, 0) < 0.33)
    #expect(abs(down.luma(48, 32) - 0.4) < 0.005)
    // higher midpoint keeps the correction nearer the corners
    let wide = Pixels(Lens.apply(flat, lens { $0.vignetting = 60; $0.vignettingMidpoint = 0 }))
    let tight = Pixels(Lens.apply(flat, lens { $0.vignetting = 60; $0.vignettingMidpoint = 100 }))
    #expect(wide.luma(24, 32) > tight.luma(24, 32) + 0.01)
    #expect(abs(wide.luma(0, 0) - tight.luma(0, 0)) < 0.02)    // corners get (nearly) the full amount either way
}

@Test func removeChromaticAberrationKillsFringesKeepsPurpleThings() {
    // dark | purple fringe (3 px) | bright highlight
    let fringe = (0.45, 0.2, 0.62)
    let edge = image(64, 32) { x, _ in x < 29 ? (0.06, 0.06, 0.06) : x < 32 ? fringe : (0.97, 0.97, 0.97) }
    let fixed = Pixels(Lens.apply(edge, lens { $0.removeChromaticAberration = true }))
    let before = saturation(fringe)
    for x in 29...31 { #expect(saturation(fixed.rgb(x, 16)) < before * 0.35) }
    let orig = Pixels(edge)
    #expect(abs(fixed.luma(10, 16) - orig.luma(10, 16)) < 0.005 && abs(fixed.luma(50, 16) - orig.luma(50, 16)) < 0.005)

    // green fringe the same
    let g = (0.35, 0.6, 0.25)
    let gEdge = image(64, 32) { x, _ in x < 30 ? (0.97, 0.97, 0.97) : x < 32 ? g : (0.05, 0.05, 0.05) }
    let gFixed = Pixels(Lens.apply(gEdge, lens { $0.removeChromaticAberration = true }))
    #expect(saturation(gFixed.rgb(30, 16)) < saturation(g) * 0.35)

    // a big purple flower on a dark background keeps its colour inside
    let purple = (0.55, 0.25, 0.7)
    let patch = image(64, 64) { x, y in (8..<56).contains(x) && (8..<56).contains(y) ? purple : (0.03, 0.03, 0.03) }
    let kept = Pixels(Lens.apply(patch, lens { $0.removeChromaticAberration = true }))
    for (x, y) in [(32, 32), (20, 40), (16, 16)] {
        #expect(abs(saturation(kept.rgb(x, y)) - saturation(purple)) < 0.02)
    }
    // …and right up to its edge, because the purple is one side of that edge
    for (x, y) in [(8, 32), (55, 20), (30, 8)] {
        #expect(saturation(kept.rgb(x, y)) > saturation(purple) * 0.9)
    }

    // lateral CA: an orange fringe on one side of a dark branch and a cyan one on the other
    let branch = image(64, 32) { x, _ in
        x == 28 ? (0.75, 0.5, 0.3) : (29...33).contains(x) ? (0.08, 0.08, 0.08) : x == 34 ? (0.45, 0.7, 0.8) : (0.92, 0.92, 0.92)
    }
    let unfringed = Pixels(Lens.apply(branch, lens { $0.removeChromaticAberration = true }))
    #expect(saturation(unfringed.rgb(28, 16)) < 0.12)
    #expect(saturation(unfringed.rgb(34, 16)) < 0.12)
    // blue sky against dark branches is not a fringe colour
    let sky = (0.35, 0.55, 0.92)
    let skyEdge = image(64, 32) { x, _ in x < 32 ? (0.05, 0.05, 0.05) : sky }
    let skyOut = Pixels(Lens.apply(skyEdge, lens { $0.removeChromaticAberration = true }))
    #expect(abs(saturation(skyOut.rgb(32, 16)) - saturation(sky)) < 0.02)
}

@Test func lensParamsRoundTrip() throws {
    let p = lens { $0.profile = true; $0.removeChromaticAberration = true; $0.distortion = -37; $0.vignetting = 22; $0.vignettingMidpoint = 70 }
    let back = try JSONDecoder().decode(LensParams.self, from: JSONEncoder().encode(p))
    #expect(back == p && !back.isDefault)
    let partial = try JSONDecoder().decode(LensParams.self, from: Data(#"{"distortion":30}"#.utf8))
    #expect(partial.distortion == 30 && partial.vignettingMidpoint == 50 && partial.profile)   // profile defaults on
    var e = EditSettings()
    e.lens = p
    let eBack = try JSONDecoder().decode(EditSettings.self, from: JSONEncoder().encode(e))
    #expect(eBack.lens == p && !eBack.isDefault)
}

@Test func rasterPhotosHaveNoLensProfile() throws {
    let dir = TestImages.dir()
    defer { try? FileManager.default.removeItem(at: dir) }
    let url = dir.appendingPathComponent("a.png")
    TestImages.write(TestImages.cgImage(16, 16) { _, _ in (128, 128, 128) }, to: url)
    let src = try SourceImage(url: url, isRAW: false)
    #expect(!src.lensCorrectionSupported)
    // the profile flag is ignored for raster images
    let a = src.image(light: LightParams(), maxDimension: nil, lensProfile: true)
    #expect(a.extent.size == CGSize(width: 16, height: 16))
}

@Test func lensOutputDoesNotLeakWhenPlacedInAView() {
    // like the app's preview: scale the result down, move it into a bigger canvas, composite
    let photo = image(300, 200) { x, y in (Double(x % 17) / 17, Double(y % 13) / 13, 0.5) }
    for p in [LensParams(), lens { $0.removeChromaticAberration = true }, lens { $0.distortion = 30 }, lens { $0.vignetting = 50 }] {
        let out = Lens.apply(photo, p)
        let t = CGAffineTransform(scaleX: 0.7, y: 0.7).concatenating(CGAffineTransform(translationX: 40, y: 30))
        let bg = CIImage(color: CIColor(red: 0, green: 0, blue: 1)).cropped(to: CGRect(x: 0, y: 0, width: 300, height: 220))
        let comp = out.transformed(by: t).composited(over: bg).cropped(to: bg.extent)
        let px = Pixels(comp)
        // rows above (top-left origin: y < 220-30-140) and columns left of the photo stay background
        for (x, y) in [(10, 10), (100, 20), (20, 100), (150, 45), (35, 120), (290, 215)] {
            let c = px.rgb(x, y)
            #expect(c.0 < 0.01 && c.1 < 0.01 && c.2 > 0.99, "leak \(p) at \(x),\(y): \(c)")
        }
    }
}

// MARK: Manual ▸ Defringe and Chromatic Aberration

/// Dark | 4 px of `fringe` | bright, and a big disc of the same colour further right.
private func fringed(_ fringe: (Double, Double, Double)) -> CIImage {
    image(260, 120) { x, y in
        if (x - 190) * (x - 190) + (y - 60) * (y - 60) < 40 * 40 { return fringe }
        return x < 50 ? (0.06, 0.06, 0.06) : x < 54 ? fringe : (0.92, 0.92, 0.92)
    }
}

@Test func manualDefringeTakesItsOwnColourOnly() {
    let purple = (0.50, 0.24, 0.72), green = (0.30, 0.62, 0.26)
    for (colour, other, set) in [(purple, green, \LensParams.purpleAmount), (green, purple, \LensParams.greenAmount)] {
        func sat(_ c: (Double, Double, Double), _ amount: Double) -> (edge: Double, disc: Double, rim: Double) {
            let p = Pixels(Lens.apply(fringed(c), lens { $0[keyPath: set] = amount }))
            return (saturation(p.rgb(51, 20)), saturation(p.rgb(190, 60)), saturation(p.rgb(152, 60)))
        }
        let none = sat(colour, 0), some = sat(colour, 5), full = sat(colour, 20)
        #expect(full.edge < none.edge * 0.15, "full strength leaves no colour: \(full.edge)")
        #expect(some.edge < none.edge * 0.7 && some.edge > full.edge, "a low amount takes some")
        #expect(abs(full.disc - none.disc) < 0.01 && full.rim > none.rim * 0.95, "a thing of that colour keeps it, to its rim: \(full.rim)")
        #expect(abs(sat(other, 20).edge - sat(other, 0).edge) < 0.01, "the other colour is left alone")
    }
}

@Test func manualDefringeKeepsToItsHues() {
    let violet = (0.45, 0.24, 0.72)                         // about 266°
    let edge = fringed(violet)
    let before = saturation(Pixels(edge).rgb(51, 20))
    let away = Pixels(Lens.apply(edge, lens { $0.purpleAmount = 20; $0.purpleHueLow = 80; $0.purpleHueHigh = 100 }))
    #expect(abs(saturation(away.rgb(51, 20)) - before) < 0.02)
    let on = Pixels(Lens.apply(edge, lens { $0.purpleAmount = 20; $0.purpleHueLow = 20; $0.purpleHueHigh = 45 }))
    #expect(saturation(on.rgb(51, 20)) < before * 0.2)
}

@Test func redAndBlueLineUpWithGreen() {
    // a white square whose red channel the lens drew a little bigger: an orange-red rim outside
    let w = 600, h = 400, grow = 1.003
    let img = image(w, h) { x, y in
        func inside(_ s: Double) -> Double {
            // a soft edge, as a lens draws it: a hard one could only move by whole pixels
            let d = min(250 * s - abs(Double(x) + 0.5 - 300), 150 * s - abs(Double(y) + 0.5 - 200))
            return 0.1 + 0.8 * min(1, max(0, d / 5 + 0.5))
        }
        return (inside(grow), inside(1), inside(1))
    }
    func rim(_ v: Double) -> Double {
        let p = Pixels(Lens.apply(img, lens { $0.redCyan = v }))
        return (546...554).map { let c = p.rgb($0, 200); return abs(c.0 - c.1) }.reduce(0, +)
    }
    let right = (grow - 1) / LensCorrection.maxFringe * 100
    #expect(rim(right) < rim(0) * 0.35, "\(rim(right)) of \(rim(0))")
    #expect(rim(-right) > rim(0), "the other way makes it worse")
    let p = Pixels(Lens.apply(img, lens { $0.blueYellow = 60; $0.redCyan = -60 }))
    #expect(p.w == w && p.h == h && p.alpha(0, 0) == 1 && p.alpha(w - 1, h - 1) == 1)
}

@Test func theFringeSelectorFindsTheColour() throws {
    let url = TestImages.dir().appendingPathComponent("fringe-\(UUID().uuidString).png")
    let green = (0.30, 0.62, 0.26)
    TestImages.write(CIContext().createCGImage(fringed(green), from: CGRect(x: 0, y: 0, width: 260, height: 120))!, to: url)
    let src = try SourceImage(url: url, isRAW: false)
    var e = EditSettings(); e.lens.distortion = 3
    let found = try #require(LensFringe.picked(src, e, at: CGPoint(x: 53.0 / 260, y: 20.0 / 120)))
    #expect(found.greenAmount > 0 && found.purpleAmount == 0 && found.distortion == 3)
    let at = try #require(LensFringe.position(ofHue: 113)).position
    #expect(found.greenHueLow < at && at < found.greenHueHigh && found.greenHueHigh - found.greenHueLow >= LensFringe.minimumSpan)
    #expect(LensFringe.picked(src, e, at: CGPoint(x: 0.3, y: 0.9)) == nil, "grey isn't a fringe")
}

@Test func lightroomDefringeSettingsAreRead() throws {
    let e = try #require(XMPDevelop.settings(["AutoLateralCA": "1", "DefringePurpleAmount": "7", "DefringePurpleHueLo": "25",
                                              "DefringePurpleHueHi": "80", "DefringeGreenAmount": "3"], isRAW: true))
    #expect(e.lens.removeChromaticAberration && e.lens.purpleAmount == 7 && e.lens.purpleHueLow == 25 && e.lens.purpleHueHigh == 80)
    #expect(e.lens.greenAmount == 3 && e.lens.greenHueLow == 40)
    let back = try JSONDecoder().decode(EditSettings.self, from: JSONEncoder().encode(e))
    #expect(back.lens == e.lens)
}
