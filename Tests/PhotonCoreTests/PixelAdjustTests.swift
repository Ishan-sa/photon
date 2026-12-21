import CoreGraphics
import CoreImage
import Foundation
import Testing
@testable import PhotonCore

/// Replace Color, Match Color and Equalize on pixel layers.
struct PixelAdjustTests {
    let package: DocumentPackage
    let renderer: DocumentRenderer

    init() throws {
        package = DocumentPackage(directory: TestImages.dir().appendingPathComponent("PA.photon", isDirectory: true))
        try package.ensureFolders()
        renderer = DocumentRenderer(package: package)
    }

    func document(_ w: Int, _ h: Int, space: DocColorSpace = .sRGB, bits: Int = 8, alpha: ((Int, Int) -> Float)? = nil,
                  _ f: (Int, Int) -> (Float, Float, Float)) throws -> PhotonDocument {
        let canvas = DocCanvas(width: w, height: h, colorSpace: space, bitDepth: bits)
        var im = CAImage(width: w, height: h)
        for y in 0..<h { for x in 0..<w {
            let v = f(x, y), i = y * w + x
            im.rgb[i * 3] = v.0; im.rgb[i * 3 + 1] = v.1; im.rgb[i * 3 + 2] = v.2
            if let alpha { im.alpha[i] = alpha(x, y) }
        } }
        let id = try package.addAsset(image: try #require(im.cgImage(format: canvas.pixelFormat)), format: canvas.pixelFormat)
        return PhotonDocument(canvas: canvas, layers: [DocLayer(.paint(PaintContent(width: w, height: h, transform: .centred(in: canvas), bitmapAssetID: id)), name: "Pixels")])
    }

    func numbers(_ d: PhotonDocument) -> CAImage {
        let img = renderer.render(d, scale: 1)
        return CAImage(ciImage: img, rect: img.extent, format: DocPixelFormat(space: d.canvas.colorSpace, bits: 16))
    }

    func run(_ op: PixelAdjust.Operation, _ d: PhotonDocument, _ sel: Mask? = nil) throws -> PhotonDocument {
        var o = d
        try PixelAdjust.apply(op, to: d.layers[0].id, selection: sel, in: &o, renderer: renderer)
        return o
    }

    // MARK: Equalize

    @Test func equalizeSpreadsTheTonesFromBlackToWhite() throws {
        // levels 100…139, evenly used
        let d = try document(40, 10) { x, _ in let v = Float(100 + x) / 255; return (v, v, v) }
        let o = numbers(try run(.equalize(.selectedAreaOnly), d))
        #expect(o.pixel(0, 5).0 < 0.003 && o.pixel(39, 5).0 > 0.997)
        for x in 0..<40 { #expect(abs(o.pixel(x, 5).0 - Float(x) / 39) < 0.004) }
    }

    @Test func equalizeUsesOneCurveForAllChannels() throws {
        let d = try document(40, 10) { x, _ in (Float(100 + x) / 255, Float(100 + x) / 255, 100.0 / 255) }
        let o = numbers(try run(.equalize(.selectedAreaOnly), d))
        #expect(abs(o.pixel(30, 5).0 - o.pixel(30, 5).1) < 0.002)
        #expect(o.pixel(30, 5).2 < 0.003)
    }

    @Test func equalizeWithASelection() throws {
        let d = try document(80, 20) { x, _ in let v: Float = x < 40 ? Float(100 + x) / 255 : 0.9; return (v, v, v) }
        let left = DocumentSelection.rect(CGRect(x: 0, y: 0, width: 40, height: 20), canvas: d.size)
        let only = numbers(try run(.equalize(.selectedAreaOnly), d, left))
        #expect(only.pixel(38, 10).0 > 0.95 && abs(only.pixel(60, 10).0 - 0.9) < 0.003)
        let whole = numbers(try run(.equalize(.entireImage), d, left))
        #expect(whole.pixel(38, 10).0 > 0.95 && whole.pixel(60, 10).0 > 0.997)       // above the area's lightest: white
    }

    @Test func equalizeKeepsSixteenBitSteps() throws {
        let d = try document(512, 4, bits: 16) { x, _ in let v = 0.4 + Float(x) / 511 * 4 / 255; return (v, v, v) }   // four 8-bit levels
        let o = numbers(try run(.equalize(.selectedAreaOnly), d))
        #expect(Set((0..<512).map { Int((o.pixel($0, 2).0 * 4095).rounded()) }).count > 50)          // 8 bits would leave 5
        // flat and empty layers are left alone
        let flat = try document(8, 8) { _, _ in (0.5, 0.5, 0.5) }
        #expect(abs(numbers(try run(.equalize(.selectedAreaOnly), flat)).pixel(3, 3).0 - 0.5) < 0.003)
    }

    // MARK: Replace Color

    @Test func replaceColorMovesOnlyTheSampledColour() throws {
        // red, green, grey
        let d = try document(90, 20) { x, _ in x < 30 ? (0.8, 0.15, 0.15) : x < 60 ? (0.15, 0.6, 0.2) : (0.5, 0.5, 0.5) }
        var r = ReplaceColor()
        r.samples = [RGB(0.8, 0.15, 0.15)]; r.hue = 120
        let o = numbers(try run(.replaceColor(r), d))
        #expect(gap(SIMD3(o.pixel(10, 5).0, o.pixel(10, 5).1, o.pixel(10, 5).2), SIMD3(0.15, 0.8, 0.15)) < 0.006, "\(o.pixel(10, 5))")
        let b = numbers(d)
        for x in [45, 75] { #expect(o.pixel(x, 5) == b.pixel(x, 5)) }
        // the Result swatch says the same
        let sw = r.replaced(r.samples[0], space: .sRGB)
        #expect(abs(sw.r - 0.15) < 0.01 && abs(sw.g - 0.8) < 0.01)
        // saturation and lightness
        r.hue = 0; r.saturation = -100
        let grey = numbers(try run(.replaceColor(r), d)).pixel(10, 5)
        #expect(abs(grey.0 - grey.1) < 0.005 && abs(grey.0 - 0.475) < 0.01)
        r.saturation = 0; r.lightness = 50
        #expect(abs(numbers(try run(.replaceColor(r), d)).pixel(10, 5).1 - 0.575) < 0.01)
    }

    @Test func fuzzinessSubtractAndLocalizedClusters() throws {
        let d = try document(100, 20) { x, _ in (0.7, 0.2 + Float(x) / 99 * 0.4, 0.2) }           // red to orange
        let p = PixelAdjust.read(d.layers[0], in: d, renderer: renderer)
        var r = ReplaceColor()
        r.samples = [p.sample(2, 10)]
        r.fuzziness = 20; let tight = r.selection(p).reduce(0, +)
        r.fuzziness = 120; let loose = r.selection(p).reduce(0, +)
        #expect(tight > 0 && loose > tight * 2)
        r.subtract = [p.sample(60, 10)]
        #expect(r.selection(p)[10 * 100 + 60] < 0.01)
        // two red squares; only the one that was clicked
        let two = try document(100, 20) { x, _ in x < 20 || x >= 80 ? (0.8, 0.1, 0.1) : (0.5, 0.5, 0.5) }
        let q = PixelAdjust.read(two.layers[0], in: two, renderer: renderer)
        var c = ReplaceColor()
        c.samples = [q.sample(10, 10)]; c.points = [CurvePoint(0.1, 0.5)]; c.localized = true; c.range = 30
        let s = c.selection(q)
        #expect(s[10 * 100 + 10] > 0.99 && s[10 * 100 + 90] < 0.01)
    }

    @Test func featheredSelectionAndTransparencyAreRespected() throws {
        let d = try document(60, 20, bits: 16, alpha: { x, _ in x < 20 ? 0 : x < 40 ? 0.5 : 1 }) { _, _ in (0.8, 0.1, 0.1) }
        var r = ReplaceColor(); r.samples = [RGB(0.8, 0.1, 0.1)]; r.hue = 180
        let fade = Mask(base: 0, items: [MaskItem(.add, .linear(x1: 0, y1: 0, x2: 1, y2: 0))])          // all of it on the left, half in the middle
        let o = numbers(try run(.replaceColor(r), d, fade))
        #expect(o.alpha[5 * 60 + 5] == 0 && abs(o.alpha[5 * 60 + 30] - 0.5) < 0.005 && o.alpha[5 * 60 + 50] == 1)
        // half selected: half way, in the document's numbers
        #expect(abs(o.pixel(30, 5).0 - 0.45) < 0.02 && abs(o.pixel(30, 5).1 - 0.45) < 0.02 && o.pixel(58, 5).0 > 0.77, "\(o.pixel(30, 5)) \(o.pixel(58, 5))")
    }

    // MARK: Match Color

    @Test func matchColorTakesTheSourcesStatistics() throws {
        var g = PatternRNG(seed: 3)
        func noise(_ v: Float, _ k: Float) -> Float { min(max(v + (Float(g.unit()) - 0.5) * k, 0), 1) }
        let cool = try document(80, 80) { _, _ in (noise(0.35, 0.2), noise(0.45, 0.2), noise(0.6, 0.2)) }
        let warm = try document(80, 80) { _, _ in (noise(0.7, 0.3), noise(0.55, 0.3), noise(0.4, 0.3)) }
        let src = try #require(ColorStatistics(PixelAdjust.readMerged(warm, renderer: renderer)))
        var m = MatchColor(); m.source = src
        let after = try run(.matchColor(m), cool)
        let got = try #require(ColorStatistics(PixelAdjust.readMerged(after, renderer: renderer)))
        for c in 0..<3 {
            #expect(abs(got.mean[c] - src.mean[c]) < 1.2, "mean \(c): \(got.mean[c]) \(src.mean[c])")
            #expect(abs(got.deviation[c] - src.deviation[c]) < 1.2, "spread \(c): \(got.deviation[c]) \(src.deviation[c])")
        }
        // Fade 100: nothing changes
        m.fade = 100
        let same = numbers(try run(.matchColor(m), cool)), b = numbers(cool)
        #expect(zip(same.rgb, b.rgb).allSatisfy { abs($0 - $1) < 0.006 })
    }

    @Test func matchColorWithNoSource() throws {
        let d = try document(40, 40) { x, _ in (0.55, 0.45, 0.3 + Float(x) / 400) }
        let same = numbers(try run(.matchColor(MatchColor()), d)), b = numbers(d)
        #expect(zip(same.rgb, b.rgb).allSatisfy { abs($0 - $1) < 0.006 })
        var m = MatchColor(); m.neutralize = true
        let st = try #require(ColorStatistics(PixelAdjust.readMerged(try run(.matchColor(m), d), renderer: renderer)))
        #expect(abs(st.mean[1]) < 1 && abs(st.mean[2]) < 1)
        m = MatchColor(); m.luminance = 160
        #expect(numbers(try run(.matchColor(m), d)).pixel(20, 20).1 > b.pixel(20, 20).1 + 0.05)
        m = MatchColor(); m.intensity = 200
        let sat = numbers(try run(.matchColor(m), d)).pixel(20, 20), sb = b.pixel(20, 20)
        #expect(sat.0 - sat.2 > (sb.0 - sb.2) * 1.4)
        #expect(throws: (any Error).self) { try JSONDecoder().decode(ColorStatistics.self, from: Data("{\"mean\":[1,2],\"deviation\":[1,1,1]}".utf8)) }
    }

    // MARK: Documents

    @Test func smartObjectsAreRefusedOrRasterized() throws {
        let canvas = DocCanvas(width: 40, height: 40)
        let id = try package.addAsset(image: TestImages.cgImage(40, 40) { x, _ in (UInt8(100 + x), 90, 80) }, format: .legacy)
        let l = DocLayer(.image(ImageContent(assetID: id, pixelWidth: 40, pixelHeight: 40, transform: .centred(in: canvas))), name: "Photo")
        var d = PhotonDocument(canvas: canvas, layers: [l])
        #expect(throws: PixelAdjustError.smartObject("Photo")) { try PixelAdjust.apply(.equalize(.selectedAreaOnly), to: l.id, in: &d, renderer: renderer) }
        try PixelAdjust.apply(.equalize(.selectedAreaOnly), to: l.id, rasterize: true, in: &d, renderer: renderer)
        guard case .paint = d.layers[0].content else { Issue.record("not pixels"); return }
        #expect(numbers(d).pixel(39, 20).0 > 0.99)
        d.layers[0].locks.pixels = true
        #expect(throws: PixelAdjustError.locked("Photo")) { try PixelAdjust.apply(.equalize(.selectedAreaOnly), to: l.id, in: &d, renderer: renderer) }
        let adj = DocLayer(.adjustment(.invert))
        #expect(PixelAdjust.blocker(adj) == .noPixels(adj.name))
    }

    @Test func theLayersOtherSettingsStay() throws {
        var d = try document(40, 40) { x, _ in (Float(100 + x) / 255, 0.4, 0.4) }
        d.layers[0].opacity = 0.7; d.layers[0].blend = .multiply
        d.layers[0].mask = LayerMask(Mask(base: 0, items: [MaskItem(.add, .linear(x1: 0, y1: 0, x2: 1, y2: 0))]))
        d.layers[0].filters = [SmartFilter(.gaussianBlur, ["radius": 2])]
        let o = try run(.equalize(.selectedAreaOnly), d)
        #expect(o.layers[0].opacity == 0.7 && o.layers[0].blend == .multiply && o.layers[0].filters == d.layers[0].filters && o.layers[0].id == d.layers[0].id)
        let a = TestImages.pixels(renderer.maskImage(d.layers[0].id, in: d, scale: 1)!).p, b = TestImages.pixels(renderer.maskImage(o.layers[0].id, in: o, scale: 1)!).p
        #expect(zip(a, b).allSatisfy { abs($0 - $1) < 0.01 })
    }

    /// Reading a 16-bit sRGB layer's pixels keeps 16 bits (they used to go through an 8-bit raster:
    /// moving selected pixels in such a document lost its steps too).
    @Test func layerPixelsKeepSixteenBitsInSRGB() throws {
        let d = try document(512, 4, bits: 16) { x, _ in let v = 0.5 + Float(x) / 511 * 2 / 255; return (v, v, v) }
        let p = PixelAdjust.read(d.layers[0], in: d, renderer: renderer)
        #expect(Set((0..<512).map { p.px[(2 * 512 + $0) * 4] }).count > 12)            // two 8-bit levels
        // a wide-gamut colour survives a command
        let w = try document(8, 8, space: .proPhotoRGB, bits: 16) { _, _ in (0.1, 0.9, 0.1) }
        var m = MatchColor(); m.intensity = 101
        let o = numbers(try run(.matchColor(m), w)).pixel(4, 4)
        #expect(gap(SIMD3(o.0, o.1, o.2), SIMD3(0.1, 0.9, 0.1)) < 0.03, "\(o)")
    }
}
