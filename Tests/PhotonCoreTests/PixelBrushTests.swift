import CoreGraphics
import Foundation
import Testing
@testable import PhotonCore

/// Blur / Sharpen / Smudge and the Mixer Brush: the pixel work, and the stroke that paints a
/// worked-out patch back into a paint layer.
struct PixelBrushTests {
    /// Left half black, right half white, `w`×`h`.
    static func halves(_ w: Int = 60, _ h: Int = 40) -> PixelPatch {
        var px = [Float](repeating: 1, count: w * h * 4)
        for y in 0..<h { for x in 0..<(w / 2) { let i = (y * w + x) * 4; px[i] = 0; px[i + 1] = 0; px[i + 2] = 0 } }
        return PixelPatch(width: w, height: h, px: px)
    }

    /// The image's pixels (the test fails on nil).
    func pp(_ img: CGImage?) -> PixelPatch {
        guard let img, let p = PixelPatch(cgImage: img) else { Issue.record("no image"); return PixelPatch(width: 1, height: 1, px: [0, 0, 0, 0]) }
        return p
    }

    func grey(_ p: PixelPatch, _ x: Int, _ y: Int) -> Float { p.px[(y * p.width + x) * 4] }

    @Test func patchesRoundTripThroughImages() throws {
        let p = Self.halves()
        let img = try #require(p.cgImage())
        let back = try #require(PixelPatch(cgImage: img))
        #expect(back == p)
        // a crop is the patch's pixels there
        let crop = try #require(p.cgImage(CGRect(x: 25, y: 0, width: 10, height: 5)))
        let c = try #require(PixelPatch(cgImage: crop))
        #expect(c.width == 10 && grey(c, 0, 0) == 0 && grey(c, 9, 0) == 1)
    }

    @Test func falloffIsFullInsideHardnessAndNothingAtTheEdge() {
        #expect(PixelBrush.falloff(0, hardness: 0) == 1)
        #expect(PixelBrush.falloff(0.5, hardness: 0.6) == 1)
        #expect(abs(PixelBrush.falloff(0.8, hardness: 0.6) - 0.5) < 1e-5)
        #expect(PixelBrush.falloff(1, hardness: 1) == 0)
    }

    @Test func blurSoftensAndSharpenHardensTheEdge() throws {
        let img = try #require(Self.halves().cgImage())
        let blurred = pp(PixelBrush.focus(img, .blur, strength: 100, protectDetail: true))
        // next to the edge: no longer pure black / white
        #expect(grey(blurred, 29, 20) > 0.05 && grey(blurred, 30, 20) < 0.95)
        // far from it: unchanged
        #expect(grey(blurred, 2, 20) < 0.01 && grey(blurred, 57, 20) > 0.99)
        // stronger blurs more
        let weak = pp(PixelBrush.focus(img, .blur, strength: 10, protectDetail: true))
        #expect(grey(weak, 29, 20) < grey(blurred, 29, 20))
        // sharpening a soft edge steepens it
        let soft = try #require(PixelBrush.focus(img, .blur, strength: 100, protectDetail: true))
        let sharp = pp(PixelBrush.focus(soft, .sharpen, strength: 100, protectDetail: false))
        let before = try #require(PixelPatch(cgImage: soft))
        #expect(grey(sharp, 30, 20) - grey(sharp, 29, 20) > grey(before, 30, 20) - grey(before, 29, 20))
    }

    @Test func modesAreBakedIntoThePatch() throws {
        let base = try #require(Self.halves().cgImage())
        let grey50 = try #require(PixelPatch(width: 60, height: 40, color: RGB(0.5, 0.5, 0.5)).cgImage())
        // Darken: the white half darkens to grey, the black stays black
        let d = pp(PixelBrush.apply(.darken, result: grey50, over: base))
        #expect(grey(d, 5, 5) < 0.01 && abs(grey(d, 50, 5) - 0.5) < 0.02)
        let l = pp(PixelBrush.apply(.lighten, result: grey50, over: base))
        #expect(abs(grey(l, 5, 5) - 0.5) < 0.02 && grey(l, 50, 5) > 0.99)
        #expect(PixelBrush.apply(.normal, result: grey50, over: base) === grey50)
    }

    @Test func smudgeDragsColourAlong() {
        var p = Self.halves()
        // from inside the black half out into the white, Strength 100: black all the way
        let dabs = PixelBrush.dabs([CGPoint(x: 20, y: 20), CGPoint(x: 50, y: 20)], spacing: 1)
        PixelBrush.smudge(&p, dabs: dabs, radius: 4, hardness: 100, strength: 1, finger: nil)
        #expect(grey(p, 45, 20) < 0.05)
        // outside the brush's path: untouched
        #expect(grey(p, 45, 30) > 0.99)
        // Strength 50: the black fades out along the way
        var q = Self.halves()
        PixelBrush.smudge(&q, dabs: dabs, radius: 4, hardness: 100, strength: 0.5, finger: nil)
        #expect(grey(q, 33, 20) < grey(q, 48, 20))
        #expect(grey(q, 48, 20) > 0.5)
        // Finger Painting: the foreground colour goes on first
        var f = Self.halves()
        PixelBrush.smudge(&f, dabs: PixelBrush.dabs([CGPoint(x: 40, y: 20), CGPoint(x: 50, y: 20)], spacing: 1),
                          radius: 3, hardness: 100, strength: 1, finger: RGB(0, 0, 0))
        #expect(grey(f, 40, 20) < 0.05)
    }

    @Test func aDryMixerBrushPaintsItsLoadUntilItRunsOut() {
        var p = PixelPatch(width: 200, height: 20, color: RGB(1, 1, 1))
        var brush = PixelBrush.MixerBrushLoad.color(RGB(1, 0, 0))
        let dabs = PixelBrush.dabs([CGPoint(x: 5, y: 10), CGPoint(x: 195, y: 10)], spacing: 1)
        PixelBrush.mix(&p, dabs: dabs, radius: 3, hardness: 100, settings: .init(wet: 0, load: 0.05, mix: 0, flow: 1),
                       brush: &brush, spacing: 1)
        // red at the start, fading, nothing (white) by the end
        #expect(p.px[(10 * 200 + 8) * 4 + 1] < 0.05)
        #expect(p.px[(10 * 200 + 190) * 4 + 1] > 0.95)
        #expect(brush.amount == 0)
        // a full load never runs out
        var q = PixelPatch(width: 200, height: 20, color: RGB(1, 1, 1))
        var full = PixelBrush.MixerBrushLoad.color(RGB(1, 0, 0))
        PixelBrush.mix(&q, dabs: dabs, radius: 3, hardness: 100, settings: .init(wet: 0, load: 1, mix: 0, flow: 1), brush: &full, spacing: 1)
        #expect(q.px[(10 * 200 + 190) * 4 + 1] < 0.05 && full.amount == 1)
    }

    @Test func aWetMixerBrushMixesWithTheCanvas() {
        // red from the black half into the white: a wet brush carries the black along, a dry one doesn't
        let dabs = PixelBrush.dabs([CGPoint(x: 40, y: 10), CGPoint(x: 60, y: 10)], spacing: 1)
        var p = Self.halves(100, 20)
        var brush = PixelBrush.MixerBrushLoad.color(RGB(1, 0, 0))
        PixelBrush.mix(&p, dabs: dabs, radius: 3, hardness: 100, settings: .init(wet: 1, load: 1, mix: 0.5, flow: 1), brush: &brush, spacing: 1)
        var dry = Self.halves(100, 20)
        var dryBrush = PixelBrush.MixerBrushLoad.color(RGB(1, 0, 0))
        PixelBrush.mix(&dry, dabs: dabs, radius: 3, hardness: 100, settings: .init(wet: 0, load: 1, mix: 0.5, flow: 1), brush: &dryBrush, spacing: 1)
        let i = (10 * 100 + 53) * 4
        #expect(dry.px[i] > 0.99 && dry.px[i + 1] < 0.01)                   // dry: the reservoir's red
        #expect(p.px[i] < dry.px[i] - 0.05, "wet \(p.px[i])")               // wet: darkened by the black it picked up
        // it picked up canvas paint: the brush isn't clean any more
        #expect(brush.pickup != nil)
        // an empty, clean brush on a wet canvas only smears what's there
        var q = Self.halves(100, 20)
        var empty = PixelBrush.MixerBrushLoad()
        PixelBrush.mix(&q, dabs: PixelBrush.dabs([CGPoint(x: 40, y: 10), CGPoint(x: 60, y: 10)], spacing: 1), radius: 3, hardness: 100,
                       settings: .init(wet: 1, load: 1, mix: 1, flow: 1), brush: &empty, spacing: 1)
        #expect(q.px[(10 * 100 + 52) * 4] < 0.9)                     // black carried into the white
        #expect(abs(q.px[(10 * 100 + 52) * 4] - q.px[(10 * 100 + 52) * 4 + 1]) < 1e-4)   // and only grey: no colour from nowhere
    }

    @Test func loadingFromTheCanvas() {
        let p = Self.halves()
        let s = PixelBrush.sample(p, at: CGPoint(x: 30, y: 20), radius: 5, solid: false)
        #expect(s.width == 11 && grey(s, 0, 5) == 0 && grey(s, 10, 5) == 1)
        let solid = PixelBrush.sample(p, at: CGPoint(x: 30, y: 20), radius: 5, solid: true)
        #expect(solid.width == 1 && abs(solid.px[0] - 6.0 / 11) < 0.01)
    }

    /// The stroke that paints a patch back covers only its rect, at the right place.
    @Test func aPatchStrokePaintsItsRect() throws {
        let w = 40, h = 30
        let doc = PhotonDocument(canvas: DocCanvas(width: w, height: h))
        var l = DocumentLayerOps.makePixelLayer(in: doc)
        l.name = "Layer"
        // a red 10×10 patch for the rect (10,5)-(20,15)
        let red = try #require(PixelPatch(width: 10, height: 10, color: RGB(1, 0, 0)).cgImage())
        var s = PaintOps.stroke([CGPoint(x: 15, y: 10)], layer: l, in: doc, color: .black, diameter: 30, hardness: 1, opacity: 1, flow: 1,
                                spacing: nil, aliased: false, erase: false, clip: nil)
        s.sourceAssetID = "red"
        s.sourceRect = [10.0 / 40, 5.0 / 30, 10.0 / 40, 10.0 / 30]
        let ctx = try #require(LayerRaster.rgbaContext(w, h))
        PaintRaster.draw([.stroke(s)], in: ctx, w: w, h: h, source: { $0 == "red" ? red : nil }) { _ in nil }
        let out = pp(ctx.makeImage())
        func px(_ x: Int, _ y: Int) -> (Float, Float) { (out.px[(y * w + x) * 4], out.px[(y * w + x) * 4 + 3]) }
        #expect(px(15, 10) == (1, 1))                // inside the rect: red
        #expect(px(12, 6).1 == 1)
        #expect(px(25, 10).1 == 0)                   // under the dab but outside the patch: nothing
        #expect(px(15, 20).1 == 0)
    }
}
