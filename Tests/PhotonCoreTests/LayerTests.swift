import Testing
import CoreImage
import Foundation
@testable import PhotonCore

private let linear = CGColorSpace(name: CGColorSpace.linearSRGB)!

/// A flat 16×16 patch whose gamma-2.2 value is `p` (what Photoshop would show as p×255).
private func patch(_ r: Double, _ g: Double, _ b: Double, size: CGFloat = 16) -> CIImage {
    CIImage(color: CIColor(red: pow(r, 2.2), green: pow(g, 2.2), blue: pow(b, 2.2), alpha: 1, colorSpace: linear)!)
        .cropped(to: CGRect(x: 0, y: 0, width: size, height: size))
}

/// Gamma-2.2 RGB of the pixel at (x, y) (top-left origin).
private func value(_ img: CIImage, _ x: Int = 0, _ y: Int = 0) -> (Double, Double, Double) {
    let px = TestImages.pixels(img)
    let i = (y * px.w + x) * 4
    func e(_ v: Float) -> Double { pow(max(Double(v), 0), 1 / 2.2) }
    return (e(px.p[i]), e(px.p[i + 1]), e(px.p[i + 2]))
}

private func close(_ a: Double, _ b: Double, _ tol: Double = 0.01) -> Bool { abs(a - b) <= tol }

@Test func curvesIdentityAndLift() {
    let img = patch(0.5, 0.5, 0.5)
    #expect(close(value(Adjustment.curves(Curves()).apply(to: img)).0, 0.5))
    var c = Curves(); c.rgb = [CurvePoint(0, 0), CurvePoint(128, 192), CurvePoint(255, 255)]
    #expect(close(value(Adjustment.curves(c).apply(to: img)).0, 192.0 / 255, 0.015))
    var r = Curves(); r.red = [CurvePoint(0, 0), CurvePoint(255, 128)]
    let v = value(Adjustment.curves(r).apply(to: patch(1, 1, 1)))
    #expect(close(v.0, 128.0 / 255, 0.015) && close(v.1, 1))
}

/// Photoshop's curve is a natural cubic spline held to 0…255: pulled down hard it runs along black
/// before it rises (measured on a Photoshop file with these three points).
@Test func curvesAreNaturalSplinesHeldToTheRange() {
    let f = LUT.curve([CurvePoint(0, 0), CurvePoint(188, 67), CurvePoint(255, 255)])
    #expect(f(100.0 / 255) == 0 && f(140.0 / 255) == 0, "black until about 146")
    #expect(f(155.0 / 255) > 0)
    #expect(close(f(188.0 / 255) * 255, 67, 0.01) && close(f(1), 1, 1e-6))
    for i in 0...255 { let y = f(Double(i) / 255); #expect(y >= 0 && y <= 1) }
}

@Test func levelsBlackAndWhitePoints() {
    var l = Levels(); l.rgb.inBlack = 64; l.rgb.inWhite = 192
    let a = Adjustment.levels(l)
    #expect(close(value(a.apply(to: patch(0.25, 0.25, 0.25))).0, 0, 0.01))
    #expect(close(value(a.apply(to: patch(0.5, 0.5, 0.5))).0, (0.5 - 64.0 / 255) / (128.0 / 255), 0.015))
    #expect(close(value(a.apply(to: patch(0.8, 0.8, 0.8))).0, 1, 0.01))
}

@Test func invertPosterizeThreshold() {
    #expect(close(value(Adjustment.invert.apply(to: patch(0.25, 0.25, 0.25))).0, 0.75))
    #expect(close(value(Adjustment.threshold(level: 128).apply(to: patch(0.6, 0.6, 0.6))).0, 1))
    #expect(close(value(Adjustment.threshold(level: 128).apply(to: patch(0.4, 0.4, 0.4))).0, 0))
    let p = value(Adjustment.posterize(levels: 2).apply(to: patch(0.3, 0.7, 0.3)))
    #expect(close(p.0, 0) && close(p.1, 1))
}

@Test func hueSaturationDesaturatesAndShiftsRanges() {
    var h = HueSaturation(); h.master.saturation = -100
    let g = value(Adjustment.hueSaturation(h).apply(to: patch(0.8, 0.2, 0.2)))
    #expect(close(g.0, g.1, 0.005) && close(g.1, g.2, 0.005))
    // moving only Reds' hue by +120° turns red green and leaves blue alone
    var r = HueSaturation(); r.ranges[ColorRange.reds.rawValue].hue = 120
    let red = value(Adjustment.hueSaturation(r).apply(to: patch(0.8, 0.1, 0.1)))
    #expect(red.1 > red.0 + 0.4)
    let blue = value(Adjustment.hueSaturation(r).apply(to: patch(0.1, 0.1, 0.8)))
    #expect(close(blue.2, 0.8, 0.01) && close(blue.0, 0.1, 0.01))
}

@Test func blackWhiteUsesPhotoshopWeights() {
    let bw = Adjustment.blackWhite(BlackWhite())
    #expect(close(value(bw.apply(to: patch(1, 0, 0))).0, 0.40, 0.01))
    #expect(close(value(bw.apply(to: patch(1, 1, 0))).0, 0.60, 0.01))
    #expect(close(value(bw.apply(to: patch(0, 0, 1))).0, 0.20, 0.01))
    #expect(close(value(bw.apply(to: patch(0.5, 0.5, 0.5))).0, 0.5, 0.01))
}

@Test func otherColorAdjustmentsMoveTheRightWay() {
    let grey = patch(0.5, 0.5, 0.5)
    var cb = ColorBalance(); cb.midtones = [60, 0, 0]; cb.preserveLuminosity = false
    let c = value(Adjustment.colorBalance(cb).apply(to: grey))
    #expect(c.0 > 0.55 && close(c.1, 0.5, 0.01))
    let warm = value(Adjustment.photoFilter(PhotoFilter()).apply(to: grey))
    #expect(warm.0 > warm.2 + 0.05)
    var mix = ChannelMixer(); mix.red = [0, 100, 0, 0]
    #expect(close(value(Adjustment.channelMixer(mix).apply(to: patch(0.2, 0.7, 0.3))).0, 0.7))
    var ex = ExposureAdjust(); ex.exposure = 1
    let lin = TestImages.pixels(Adjustment.exposure(ex).apply(to: grey)).p[0]
    #expect(abs(Double(lin) - 2 * pow(0.5, 2.2)) < 0.01)
    var gm = GradientMap(); gm.stops = [GradientStop(0, RGB(0, 0, 1)), GradientStop(1, RGB(1, 0, 0))]
    let mapped = value(Adjustment.gradientMap(gm).apply(to: patch(0, 0, 0)))
    #expect(close(mapped.2, 1) && close(mapped.0, 0))
    var sc = SelectiveColor(); sc.cmyk[0] = [100, 0, 0, 0]; sc.absolute = true   // add cyan to reds
    let sel = value(Adjustment.selectiveColor(sc).apply(to: patch(0.9, 0.1, 0.1)))
    #expect(sel.0 < 0.8)
    #expect(close(value(Adjustment.solidColor(RGB(0.2, 0.4, 0.6)).apply(to: grey)).1, 0.4))
}

// MARK: Masks

private func maskValue(_ m: CIImage, _ x: Int, _ y: Int) -> Double {
    let px = TestImages.pixels(m)
    return Double(px.p[(y * px.w + x) * 4])
}

@Test func radialAndLinearMasks() {
    let base = patch(0.5, 0.5, 0.5, size: 100)
    let radial = Mask(base: 0, items: [MaskItem(.add, .radial(cx: 0.5, cy: 0.5, rx: 0.3, ry: 0.3, feather: 0))])
    let r = MaskRenderer.render(radial, base: base, subject: nil)
    #expect(maskValue(r, 50, 50) > 0.99 && maskValue(r, 5, 5) < 0.01)
    let linear = Mask(base: 0, items: [MaskItem(.add, .linear(x1: 0, y1: 0, x2: 0, y2: 1))])
    let l = MaskRenderer.render(linear, base: base, subject: nil)
    #expect(maskValue(l, 50, 1) > 0.95 && maskValue(l, 50, 98) < 0.05)   // top on, bottom off
    var inv = radial; inv.invert = true
    #expect(maskValue(MaskRenderer.render(inv, base: base, subject: nil), 5, 5) > 0.99)
}

@Test func brushPaintsAndEraserErases() {
    let base = patch(0.5, 0.5, 0.5, size: 100)
    let line = BrushStroke(points: [CurvePoint(0.1, 0.5), CurvePoint(0.9, 0.5)], size: 0.1, hardness: 1)
    var m = Mask(base: 0, items: [MaskItem(.add, .stroke(line))])
    var r = MaskRenderer.render(m, base: base, subject: nil)
    #expect(maskValue(r, 50, 50) > 0.95 && maskValue(r, 50, 10) < 0.01)
    let erase = BrushStroke(points: [CurvePoint(0.5, 0.3), CurvePoint(0.5, 0.7)], size: 0.1, hardness: 1)
    m.items.append(MaskItem(.subtract, .stroke(erase)))
    r = MaskRenderer.render(m, base: base, subject: nil)
    #expect(maskValue(r, 50, 50) < 0.05 && maskValue(r, 20, 50) > 0.95)
}

@Test func luminanceMaskPicksBrightAreas() {
    let base = patch(0.9, 0.9, 0.9, size: 8)
    let m = Mask(base: 0, items: [MaskItem(.add, .luminance(lo: 0.7, hi: 1, feather: 0.2))])
    #expect(maskValue(MaskRenderer.render(m, base: base, subject: nil), 2, 2) > 0.99)
    #expect(maskValue(MaskRenderer.render(m, base: patch(0.2, 0.2, 0.2, size: 8), subject: nil), 2, 2) < 0.01)
}

// MARK: Layers

@Test func layerOpacityVisibilityAndBlend() {
    let grey = patch(0.5, 0.5, 0.5)
    var l = Layer(.invert)
    l.opacity = 0.5
    let half = TestImages.pixels(Pipeline.applyLayers(grey, [l], subjectKey: "t")).p[0]
    #expect(abs(Double(half) - pow(0.5, 2.2)) < 0.005)   // half of invert on mid grey ≈ mid grey
    l.opacity = 1; l.visible = false
    #expect(close(value(Pipeline.applyLayers(patch(0.2, 0.2, 0.2), [l], subjectKey: "t")).0, 0.2))
    var fill = Layer(.solidColor(RGB(0.5, 0.5, 0.5))); fill.blend = .multiply
    let mult = TestImages.pixels(Pipeline.applyLayers(patch(1, 1, 1), [fill], subjectKey: "t")).p[0]
    #expect(abs(Double(mult) - pow(0.5, 2.2)) < 0.01)
}

@Test func maskedLayerOnlyChangesMaskedSide() {
    let base = patch(0.3, 0.3, 0.3, size: 100)
    var l = Layer(.invert)
    l.mask = Mask(base: 0, items: [MaskItem(.add, .linear(x1: 0.4, y1: 0, x2: 0.6, y2: 0))])  // left on, right off
    let out = Pipeline.applyLayers(base, [l], subjectKey: "t")
    #expect(close(value(out, 5, 50).0, 0.7, 0.02) && close(value(out, 95, 50).0, 0.3, 0.02))
}

@Test func layersRoundTripAndUnknownKindsAreSkipped() throws {
    var e = EditSettings()
    var l = Layer(.curves(Curves()))
    l.mask = Mask(base: 0, items: [MaskItem(.add, .stroke(BrushStroke(points: [CurvePoint(0.1, 0.2)], size: 0.05))), MaskItem(.subtract, .subject)])
    l.blend = .softLight; l.opacity = 0.4
    e.layers = [l, Layer(.hueSaturation(HueSaturation()))]
    let data = try JSONEncoder().encode(e)
    let back = try JSONDecoder().decode(EditSettings.self, from: data)
    #expect(back == e && !back.isDefault)
    // a layer type from a future version is dropped, the rest still loads
    var json = try JSONSerialization.jsonObject(with: data) as! [String: Any]
    var layers = json["layers"] as! [[String: Any]]
    layers.insert(["name": "Future", "adjustment": ["hologram": ["_0": 1]]], at: 0)
    json["layers"] = layers
    let mixed = try JSONDecoder().decode(EditSettings.self, from: JSONSerialization.data(withJSONObject: json))
    #expect(mixed.layers.count == 2 && mixed.light == e.light)
}

@Test func renderAppliesLayersBeforeCrop() throws {
    let url = TestImages.dir().appendingPathComponent("grey.png")
    TestImages.write(TestImages.cgImage(200, 100) { _, _ in (64, 64, 64) }, to: url)
    let src = try SourceImage(url: url, isRAW: false)
    var e = EditSettings()
    var l = Layer(.invert)
    l.mask = Mask(base: 0, items: [MaskItem(.add, .linear(x1: 0.45, y1: 0, x2: 0.55, y2: 0))])   // left half
    e.layers = [l]
    e.crop = CropRect(x: 0.5, y: 0, w: 0.5, h: 1)     // keep the right half: should be untouched
    let out = Pipeline.render(src, e, maxDimension: nil)
    #expect(out.extent.width == 100)
    #expect(close(value(out, 80, 50).0, 64.0 / 255, 0.03))
    e.crop = CropRect(x: 0, y: 0, w: 0.4, h: 1)
    #expect(value(Pipeline.render(src, e, maxDimension: nil), 10, 50).0 > 0.6)
}
