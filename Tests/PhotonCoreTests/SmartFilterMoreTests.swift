import CoreGraphics
import CoreImage
import Foundation
import Testing
@testable import PhotonCore

/// Render, Oil Paint and the small filters: what each does to known pixels, and that a preview
/// looks like the export.
struct SmartFilterMoreTests {
    let t: SmartFilterTests
    init() throws { t = try SmartFilterTests() }

    static let kinds: [SmartFilterKind] = [.average, .blurOnce, .blurMore, .sharpenOnce, .sharpenEdges, .sharpenMore, .despeckle, .polarCoordinates, .zigZag,
                                           .crystallize, .facet, .fragment, .mezzotint, .pointillize, .clouds, .differenceClouds, .fibers, .lensFlare,
                                           .diffuse, .oilPaint, .solarize, .tiles, .traceContour, .wind, .custom, .displace, .shear, .extrude]

    func render(_ f: SmartFilter, _ l: DocLayer? = nil, scale: CGFloat = 1) throws -> CIImage {
        var l = try l ?? t.split((40, 90, 160), (230, 200, 120))
        l.filters = [f]
        return t.renderer.render(t.doc([l]), scale: scale)
    }

    /// A 200 × 200 layer with a picture of its own.
    func layer(_ f: @escaping (Int, Int) -> (UInt8, UInt8, UInt8)) throws -> DocLayer {
        let id = try t.package.addAsset(image: TestImages.cgImage(200, 200, f), format: .legacy)
        return DocLayer(.image(ImageContent(assetID: id, pixelWidth: 200, pixelHeight: 200, transform: LayerTransform(x: 100, y: 100))))
    }

    @Test func theMenuHasThem() {
        let listed = SmartFilterKind.menus.flatMap(\.1)
        #expect(Self.kinds.allSatisfy(listed.contains) && Set(listed).count == listed.count)
        for (title, kinds) in SmartFilterKind.menus { #expect(kinds.allSatisfy { $0.menu == title }, "\(title)") }
        #expect(SmartFilterKind.named("blur") == .gaussianBlur && SmartFilterKind.named("sharpen") == .smartSharpen)
        #expect(SmartFilterKind.named("Oil Paint") == .oilPaint && SmartFilterKind.named("flare") == .lensFlare)
        #expect(!SmartFilterKind.clouds.hasDialog && !SmartFilterKind.solarize.hasDialog && SmartFilterKind.fibers.hasDialog)
    }

    @Test func colourOnes() throws {
        #expect(t.px(try render(SmartFilter(.solarize)), 50, 100) == (40, 90, 95, 255))
        #expect(t.px(try render(SmartFilter(.solarize)), 150, 100) == (25, 55, 120, 255))
        let mean = t.px(try render(SmartFilter(.average)), 20, 180)
        #expect(abs(mean.0 - 135) <= 1 && abs(mean.1 - 145) <= 1 && abs(mean.2 - 140) <= 1, "\(mean)")
        let line = try render(SmartFilter(.traceContour, ["level": 128, "edge": 1]))
        #expect(t.px(line, 100, 100).0 == 0 && t.px(line, 99, 100).0 == 255 && t.px(line, 102, 100).0 == 255 && t.px(line, 100, 100).2 == 255)
        #expect(t.px(try render(SmartFilter(.traceContour, ["level": 128, "edge": 0])), 99, 100).0 == 0)
    }

    @Test func cloudsTakeTheirColoursAndSeed() throws {
        var f = SmartFilter(.clouds)
        f.foreground = RGB(1, 0, 0); f.background = RGB(0, 0, 1); f.seed = 5
        let a = try render(f)
        var lo = 255, hi = 0
        for x in stride(from: 3, to: 200, by: 13) { for y in stride(from: 3, to: 200, by: 13) {
            let p = t.px(a, x, y)
            #expect(p.1 == 0 && abs(p.0 + p.2 - 255) <= 2 && p.3 == 255); lo = min(lo, p.0); hi = max(hi, p.0)
        } }
        #expect(hi - lo > 60, "\(lo)…\(hi)")
        var g = f; g.id = UUID()
        #expect(t.row(try render(g), y: 60) == t.row(a, y: 60), "the same seed, the same clouds")
        g.seed = 6
        #expect(t.row(try render(g), y: 60) != t.row(a, y: 60))
        // Difference Clouds is the picture's difference from the same clouds
        f = SmartFilter(.differenceClouds); f.foreground = RGB(1, 0, 0); f.background = RGB(0, 0, 1); f.seed = 5
        let d = t.px(try render(f), 50, 60), c = t.px(a, 50, 60)
        #expect(abs(d.0 - abs(40 - c.0)) <= 1 && d.1 == 90 && abs(d.2 - abs(160 - c.2)) <= 1)
    }

    /// Photoshop's Clouds fill an empty layer.
    @Test func cloudsFillAnEmptyLayer() throws {
        let l = DocLayer(.paint(PaintContent(width: 200, height: 200, transform: LayerTransform(x: 100, y: 100))), name: "Layer 1")
        #expect(t.px(try render(SmartFilter(.clouds), l), 30, 170).3 == 255)
        #expect(t.px(try render(SmartFilter(.fibers), l), 30, 170).3 == 255)
        // and a new document's white Background
        var bg = DocLayer(.fill(FillContent(.solid(.white))), name: "Background")
        bg.isBackground = true
        var clouds = SmartFilter(.clouds)
        clouds.seed = 5                                     // some patterns are soft along one row
        let row = t.row(try render(clouds, bg), y: 90)
        #expect(row.max()! - row.min()! > 60)
    }

    @Test func theFlareIsWhereItsCentreSays() throws {
        let dark = try layer { _, _ in (10, 10, 10) }
        for lens in 0..<4 {
            let out = try render(SmartFilter(.lensFlare, ["centerx": 25, "centery": 70, "lens": Double(lens)]), dark)
            #expect(t.px(out, 50, 140).0 > 225, "lens \(lens): \(t.px(out, 50, 140))")
            #expect(t.px(out, 195, 5).0 < 60, "lens \(lens): \(t.px(out, 195, 5))")
        }
        let weak = t.px(try render(SmartFilter(.lensFlare, ["centerx": 50, "centery": 50, "brightness": 30]), dark), 80, 90).0
        let strong = t.px(try render(SmartFilter(.lensFlare, ["centerx": 50, "centery": 50, "brightness": 200]), dark), 80, 90).0
        #expect(strong > weak + 20, "\(weak) \(strong)")
    }

    /// The top edge goes to the middle and its left end to 12 o'clock, going round anticlockwise;
    /// Polar to Rectangular undoes it.
    @Test func polarAndBack() throws {
        let l = try layer { x, y in (UInt8(x), UInt8(y), 60) }
        let polar = try render(SmartFilter(.polarCoordinates), l)
        #expect(t.px(polar, 100, 100).1 < 6)
        #expect(abs(t.px(polar, 50, 100).0 - 50) <= 3 && abs(t.px(polar, 50, 100).1 - 100) <= 3, "\(t.px(polar, 50, 100))")
        #expect(abs(t.px(polar, 150, 100).0 - 150) <= 3)
        var both = l
        both.filters = [SmartFilter(.polarCoordinates), SmartFilter(.polarCoordinates, ["method": 1])]
        let back = t.px(t.renderer.render(t.doc([both]), scale: 1), 60, 150)
        #expect(abs(back.0 - 60) <= 4 && abs(back.1 - 150) <= 4, "\(back)")
    }

    @Test func piecesKeepThePictureAndFillTheGaps() throws {
        var f = SmartFilter(.tiles, ["number": 5, "offset": 30])
        f.background = RGB(0, 1, 0); f.seed = 3
        let tiles = t.row(try render(f), y: 100)
        #expect(tiles.contains(0) && tiles.contains(40) && tiles.contains(230), "background, and both halves")
        // one colour a crystal, and only the picture's colours
        let c = try render({ var f = SmartFilter(.crystallize, ["cell": 30]); f.seed = 1; return f }())
        #expect(t.px(c, 5, 5).0 == 40 && t.px(c, 195, 195).0 == 230)
        var p = SmartFilter(.pointillize, ["cell": 12]); p.background = RGB(0, 1, 0); p.seed = 1
        let dots = t.row(try render(p), y: 40)
        #expect(dots.contains { $0 < 10 } && dots.contains { abs($0 - 40) < 3 })
        let m = Set(t.row(try render(SmartFilter(.mezzotint)), y: 40))
        #expect(m.isSubset(of: [0, 255]) && m.count == 2)
    }

    @Test func windBlowsOneWay() throws {
        let l = try layer { x, _ in x >= 100 && x < 104 ? (255, 255, 255) : (0, 0, 0) }
        func side(_ dir: Double, _ x: ClosedRange<Int>) throws -> Int {
            let out = try render(SmartFilter(.wind, ["method": 1, "direction": dir]), l)
            return stride(from: 5, to: 200, by: 17).map { y in x.map { t.px(out, $0, y).0 }.max()! }.max()!
        }
        #expect(try side(0, 85...95) > 60 && side(0, 108...118) == 0)
        #expect(try side(1, 85...95) == 0 && side(1, 108...118) > 60)
    }

    @Test func oilPaintSmoothsAlongEdgesAndShines() throws {
        let noisy = try layer { x, y in let n = UInt8((x &* 7919 &+ y &* 104_729 &+ x &* y &* 31) % 60); return x < 100 ? (30 + n, 30 + n, 30 + n) : (170 + n, 170 + n, 170 + n) }
        func spread(_ r: ArraySlice<Int>) -> Int { r.max()! - r.min()! }
        let flat = t.row(try render(SmartFilter(.oilPaint, ["lighting": 0]), noisy), y: 100), lit = t.row(try render(SmartFilter(.oilPaint, ["shine": 8]), noisy), y: 100)
        #expect(spread(flat[20..<80]) < 35, "\(spread(flat[20..<80]))")
        #expect(flat[106] - flat[93] > 90, "the edge stays: \(flat[93]) \(flat[106])")
        #expect(spread(lit[20..<80]) > spread(flat[20..<80]) + 10, "bristles: \(spread(lit[20..<80]))")
    }

    /// Alpha: none spills past the layer or thins it, but for the ones that move pixels or fill.
    @Test func transparencyHolds() throws {
        let id = try t.package.addAsset(image: TestImages.cgImage(80, 80) { x, y in (UInt8(x * 3), UInt8(y * 3), 90) }, format: .legacy)
        let l = DocLayer(.image(ImageContent(assetID: id, pixelWidth: 80, pixelHeight: 80, transform: LayerTransform(x: 100, y: 100))))
        for k in Self.kinds {
            let out = try render(SmartFilter(k), l)
            #expect(t.px(out, 100, 100).3 == 255, "\(k)")
            if ![.clouds, .fibers].contains(k) { #expect(t.px(out, 8, 8).3 == 0, "\(k): \(t.px(out, 8, 8))") }
        }
    }

    /// Tiles shifts them within the layer: none is smeared on to the canvas's edge, whatever the
    /// seed, and whether the layer lies on whole pixels or between them.
    @Test func tilesStayOnTheLayer() throws {
        let id = try t.package.addAsset(image: TestImages.cgImage(80, 80) { x, y in (UInt8(x * 3), UInt8(y * 3), 90) }, format: .legacy)
        for at in [100, 100.3] {
            var l = DocLayer(.image(ImageContent(assetID: id, pixelWidth: 80, pixelHeight: 80, transform: LayerTransform(x: at, y: at))))
            for seed in [5, 1134, 2331] {
                var f = SmartFilter(.tiles); f.seed = seed
                l.filters = [f]
                let p = TestImages.pixels(t.renderer.render(t.doc([l]), scale: 1))
                var outside = 0, inside = 0
                for y in 0..<200 { for x in 0..<200 {
                    let a = p.p[(y * p.w + x) * 4 + 3]
                    if (59...140).contains(x), (59...140).contains(y) { if a > 0.9 { inside += 1 } } else if a > 0 { outside += 1 }
                } }
                #expect(outside == 0, "at \(at), seed \(seed): \(outside) px outside")
                #expect(inside > 6000, "at \(at), seed \(seed): \(inside) px of 6400")
            }
        }
    }

    /// At half size each looks like the export made half as big (in the mean of a patch).
    @Test func previewsLookLikeTheExport() throws {
        func encoded(_ v: Float) -> Double { let c = Double(max(v, 0)); return c <= 0.0031308 ? c * 12.92 : 1.055 * pow(c, 1 / 2.4) - 0.055 }
        let l = try layer { x, y in (UInt8(40 + x / 2), UInt8(200 - y / 2), UInt8((x / 20 + y / 20) % 2 == 0 ? 60 : 180)) }
        for k in Self.kinds where k != .average {
            var f = SmartFilter(k); f.seed = 9
            for p in k.params where p.key == "cell" { f[p.key] = 14 }
            let a = TestImages.pixels(try render(f, l)), b = TestImages.pixels(try render(f, l, scale: 0.5))
            for (cx, cy) in [(40, 40), (100, 120), (160, 60)] {
                for ch in 0..<3 {
                    var m = 0.0, n = 0.0
                    for y in 0..<40 { for x in 0..<40 { m += encoded(a.p[((cy - 20 + y) * a.w + cx - 20 + x) * 4 + ch]) / 1600 } }
                    for y in 0..<20 { for x in 0..<20 { n += encoded(b.p[((cy / 2 - 10 + y) * b.w + cx / 2 - 10 + x) * 4 + ch]) / 400 } }
                    #expect(abs(m - n) < 0.06, "\(k) at \(cx), \(cy), channel \(ch): \(m) \(n)")
                }
            }
        }
    }

    /// Clouds, tiles and the rest stay put on the layer when it moves.
    @Test func patternsMoveWithTheLayer() throws {
        var f = SmartFilter(.mezzotint); f.seed = 2
        var l = try layer { x, y in (UInt8(x), UInt8(y), 120) }
        l.filters = [f]
        let a = t.renderer.render(t.doc([l]), scale: 1)
        l.content.transform?.x = 117
        let b = t.renderer.render(t.doc([l]), scale: 1)
        #expect((0..<20).allSatisfy { t.px(a, 40 + $0, 80) == t.px(b, 57 + $0, 80) })
    }

    @Test func settingsByName() throws {
        func set(_ k: SmartFilterKind, _ s: String...) throws -> SmartFilter { try SmartFilterParams.apply(try SmartFilterParams.pairs(s), to: SmartFilter(k)) }
        #expect(try set(.lensFlare, "lens=1").value("lens") == 1)
        #expect(try set(.lensFlare, "lens=105mm").value("lens") == 2 && set(.lensFlare, "lens=movie-prime").value("lens") == 3)
        let c = try set(.clouds, "foreground=#ff8000", "background=#123", "seed=77", "stark=on")
        #expect(c.foreground == RGB(1, 128.0 / 255, 0) && c.seed == 77 && SmartFilterParams.describe(c)["background"] == "#112233" && SmartFilterParams.describe(c)["stark"] == "on")
        #expect(throws: SmartFilterParams.BadValue.self) { try set(.lensFlare, "foreground=#ffffff") }
        #expect(throws: SmartFilterParams.BadValue.self) { try set(.clouds, "foreground=blue") }
        #expect(try JSONDecoder().decode(SmartFilter.self, from: JSONEncoder().encode(c)) == c)
    }
}
